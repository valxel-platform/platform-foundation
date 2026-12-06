# Valxel's Google Cloud organization, the counterpart of tofu/modules/org on AWS (docs/bootstrap-gcp.md):
#
#   folders    security, platform (the sandbox folder already exists, made with staging:
#              docs/gcp-staging.md)
#   projects   security (the organization's audit logs) and tools (the production SDLC tool), each
#              on the billing account with a budget alert, and workspaces (customers' service
#              accounts). Nothing else (design D16): products, Valxel's own included, run in their
#              workspace's own projects, connected to the tool like any customer's
#   guardrails organization policies on the whole organization, the counterpart of the AWS
#              guardrail SCP; none of them changes what already runs
#   audit      an organization sink sending every project's audit logs (admin activity, system
#              events, policy denials) to a log bucket in the security project
#
# Applied by hand by an organization administrator; nothing here runs, and the projects are empty
# until a stack puts something in them.

terraform {
  required_version = ">= 1.10"
  required_providers {
    google = { source = "hashicorp/google", version = "~> 7.0" }
  }
}

locals {
  parent = "organizations/${var.org_id}"
  folders = {
    security = "The organization's audit logs; no workloads"
    platform = "Valxel's own platform: the production SDLC tool"
  }
  # Each project, in its folder.
  projects = {
    security = "security"
    tools    = "platform"
    # Each customer workspace's own service account, and nothing else (agentic-sdlc ADR 0014): the
    # tool may create accounts and make their tokens here, so nothing else may live here. IAM
    # needs no billing.
    workspaces = "platform"
  }
  labels = { "valxel-managed-by" = "platform-foundation", "valxel-stack" = "gcp-org" }
}

resource "google_folder" "folders" {
  for_each            = local.folders
  display_name        = "${var.name}-${each.key}"
  parent              = local.parent
  deletion_protection = true
}

resource "google_project" "projects" {
  #checkov:skip=CKV2_GCP_5:Admin activity, system event and policy audit logs are always on and go to the security project; data-access logs are turned on per service where a stack needs them (volume and cost)
  for_each   = local.projects
  project_id = "${var.name}-${each.key}-${var.suffix}"
  name       = "${var.name}-${each.key}"
  folder_id  = google_folder.folders[each.value].folder_id
  # A new billing account takes only a few projects (Google raises it on request): a project not
  # in var.billed_projects is made without billing, and joins once it's listed.
  billing_account     = contains(var.billed_projects, each.key) ? var.billing_account : null
  auto_create_network = false
  deletion_policy     = "PREVENT"
  labels              = merge(local.labels, { "valxel-account" = each.key })
}

# A monthly alert per project, to the billing account's administrators (50, 90 and 100%).
# Only for projects on the billing account: a budget can't watch one that isn't (400).
resource "google_billing_budget" "projects" {
  for_each        = { for k, v in local.projects : k => v if contains(var.billed_projects, k) }
  billing_account = var.billing_account
  display_name    = "${var.name}-${each.key}"
  budget_filter {
    projects = ["projects/${google_project.projects[each.key].number}"]
  }
  amount {
    specified_amount {
      currency_code = "USD"
      units         = tostring(lookup(var.monthly_budgets_usd, each.key, 50))
    }
  }
  dynamic "threshold_rules" {
    for_each = [0.5, 0.9, 1.0]
    content {
      threshold_percent = threshold_rules.value
    }
  }
}

# ---------------------------------------------------------------- audit logs
locals {
  # The audit log bucket and sink wait for the security project's billing.
  audit = contains(var.billed_projects, "security") ? 1 : 0
}

resource "google_project_service" "security" {
  for_each           = local.audit == 1 ? toset(["logging.googleapis.com"]) : toset([])
  project            = google_project.projects["security"].project_id
  service            = each.value
  disable_on_destroy = false
}

resource "google_logging_project_bucket_config" "audit" {
  count          = local.audit
  project        = google_project.projects["security"].project_id
  location       = var.log_location
  bucket_id      = "org-audit"
  retention_days = var.audit_retention_days
  # Locking is for good: no one can then shorten the retention or delete the bucket until every
  # entry has aged out. Turn it on once the retention is what you want (var.lock_audit_bucket).
  locked     = var.lock_audit_bucket
  depends_on = [google_project_service.security]
}

resource "google_logging_organization_sink" "audit" {
  count            = local.audit
  name             = "${var.name}-audit"
  org_id           = var.org_id
  include_children = true
  destination      = "logging.googleapis.com/${google_logging_project_bucket_config.audit[0].id}"
  # Admin activity, system events and policy denials: every change and every refusal. Data-access
  # logs stay where they are (volume, and cost).
  filter = join(" OR ", [
    "logName:\"/logs/cloudaudit.googleapis.com%2Factivity\"",
    "logName:\"/logs/cloudaudit.googleapis.com%2Fsystem_event\"",
    "logName:\"/logs/cloudaudit.googleapis.com%2Fpolicy\"",
  ])
}

resource "google_project_iam_member" "audit_writer" {
  count   = local.audit
  project = google_project.projects["security"].project_id
  role    = "roles/logging.bucketWriter"
  member  = google_logging_organization_sink.audit[0].writer_identity
  condition {
    title      = "org-audit only"
    expression = "resource.name.endsWith(\"locations/${var.log_location}/buckets/org-audit\")"
  }
}

# ---------------------------------------------------------------- guardrails
locals {
  boolean_policies = {
    "iam.disableServiceAccountKeyCreation"            = "No service account keys: GitHub and workloads sign in with federation"
    "iam.disableServiceAccountKeyUpload"              = "No service account keys brought in from outside"
    "iam.automaticIamGrantsForDefaultServiceAccounts" = "Default service accounts start with no roles (not Editor)"
    "storage.publicAccessPrevention"                  = "No bucket or object is public"
    "storage.uniformBucketLevelAccess"                = "Buckets use IAM only, no object ACLs"
    "compute.requireOsLogin"                          = "SSH to VMs through OS Login and IAM"
    "compute.skipDefaultNetworkCreation"              = "New projects start without the default network"
    "compute.disableSerialPortAccess"                 = "No interactive serial console"
    "sql.restrictPublicIp"                            = "Cloud SQL on private addresses only"
  }
}

resource "google_org_policy_policy" "boolean" {
  for_each = local.boolean_policies
  name     = "${local.parent}/policies/${each.key}"
  parent   = local.parent
  spec {
    rules {
      enforce = "TRUE"
    }
  }
}

# Where resources may be: the regions in var.allowed_locations (value groups such as
# in:us-locations, which includes the US multi-region and every US region).
resource "google_org_policy_policy" "locations" {
  name   = "${local.parent}/policies/gcp.resourceLocations"
  parent = local.parent
  spec {
    rules {
      values {
        allowed_values = var.allowed_locations
      }
    }
  }
}

# Who may be granted roles: only identities of these Cloud Identity or Workspace customers (plus
# Google's own service agents). Off until var.allowed_customer_ids is set, because it would refuse
# new grants to anyone outside them, such as a personal Gmail account.
resource "google_org_policy_policy" "domains" {
  count  = length(var.allowed_customer_ids) > 0 ? 1 : 0
  name   = "${local.parent}/policies/iam.allowedPolicyMemberDomains"
  parent = local.parent
  spec {
    rules {
      values {
        allowed_values = var.allowed_customer_ids
      }
    }
  }
}
