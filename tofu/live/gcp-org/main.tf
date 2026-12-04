# Valxel's Google Cloud organization (docs/bootstrap-gcp.md): folders, the four projects, the
# guardrails, the audit log sink, and GitHub's way into the production tool project for promotion.
# Applied by hand by an organization administrator, from scripts/bootstrap-gcp-org.sh; the state
# and the quota for organization-level APIs live in the admin project the script makes.

terraform {
  required_version = ">= 1.10"
  backend "gcs" {}
  required_providers {
    google = { source = "hashicorp/google", version = "~> 7.0" }
  }
}

provider "google" {
  project               = var.admin_project
  billing_project       = var.admin_project
  user_project_override = true
  default_labels        = { "valxel-managed-by" = "platform-foundation", "valxel-stack" = "gcp-org" }
}

module "org" {
  source               = "../../modules/gcp-org"
  org_id               = var.org_id
  billing_account      = var.billing_account
  billed_projects      = var.billed_projects
  suffix               = var.suffix
  monthly_budgets_usd  = var.monthly_budgets_usd
  allowed_locations    = var.allowed_locations
  allowed_customer_ids = var.allowed_customer_ids
  lock_audit_bucket    = var.lock_audit_bucket
}

locals {
  org = var.github_org
  # GitHub's token subject (docs/staging-runs.md): with the organization's and repository's IDs
  # when the organization uses immutable subject claims.
  platform_foundation = var.github_subject_ids ? "repo:${local.org}@${var.github_owner_id}/platform-foundation@${var.repository_ids["platform-foundation"]}" : "repo:${local.org}/platform-foundation"
}

# Promotion's way in: only platform-foundation's protected gcp-tools environment (a named approver,
# after the staging-pass check) may act as gh-production, Owner of the tools project only. The pool
# lives in the tools project, apart from staging's.
module "github" {
  source          = "../../modules/gcp-github-oidc"
  project         = module.org.projects["tools"]
  github_owner    = local.org
  github_owner_id = var.github_owner_id
  repository_ids  = { platform-foundation = var.repository_ids["platform-foundation"] }
  identities = {
    production = {
      description = "platform-foundation's promotions to the production tool"
      subjects    = concat(var.github_subject_ref == "ref" ? [] : ["${local.platform_foundation}:environment:gcp-tools"], var.github_subject_ref == "default" ? [] : ["${local.platform_foundation}:environment:gcp-tools:ref:refs/heads/main"])
    }
  }
}

resource "google_project_iam_member" "production_tools" {
  #checkov:skip=CKV_GCP_117:Promotion applies the whole production tool stack in this one project, as release does on staging
  #checkov:skip=CKV_GCP_49:Same: the stack makes and binds the plane's service accounts
  project = module.org.projects["tools"]
  role    = "roles/owner"
  member  = "serviceAccount:${module.github.service_accounts["production"]}"
}

# gcp-tools' state, in the tools project: gh-production (Owner there) can reach it, and nothing of
# the organization's own state.
resource "google_storage_bucket" "tools_state" {
  count = contains(var.billed_projects, "tools") ? 1 : 0 # Cloud Storage needs billing
  #checkov:skip=CKV_GCP_62:A state bucket; its access is in the organization's audit logs
  project                     = module.org.projects["tools"]
  name                        = "${module.org.projects["tools"]}-tfstate"
  location                    = "US"
  uniform_bucket_level_access = true
  public_access_prevention    = "enforced"
  force_destroy               = false
  versioning {
    enabled = true
  }
  lifecycle_rule {
    condition {
      num_newer_versions = 20
      with_state         = "ARCHIVED"
    }
    action {
      type = "Delete"
    }
  }
}
