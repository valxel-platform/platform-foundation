# When Flux runs this plane (var.gitops; docs/tools-clusters.md): the controllers it installs act as
# Google service accounts of their own, through Workload Identity, each with only what it needs.
#
#   eso    External Secrets: reads this cluster's Secret Manager secrets (valxel__<cluster>__*), no others
#   certs  cert-manager (DNS-01 proofs) and external-dns (the tool's records): DNS Administrator on the
#          project, whose only zone is the tool's (dns.tf); both list zones, which a zone-level grant
#          doesn't allow
locals {
  gitops_accounts = var.gitops ? {
    eso   = { about = "External Secrets: this cluster's Secret Manager secrets", ksas = ["external-secrets/external-secrets"] }
    certs = { about = "cert-manager and external-dns: the tool's DNS zone", ksas = ["cert-manager/cert-manager", "external-dns/external-dns"] }
  } : {}
  gitops_bindings = var.mode == "down" ? {} : merge([
    for k, a in local.gitops_accounts : { for ksa in a.ksas : "${k}/${ksa}" => { account = k, ksa = ksa } }
  ]...)
}

resource "google_service_account" "gitops" {
  for_each     = local.gitops_accounts
  project      = var.project
  account_id   = "${var.name}-${each.key}"
  display_name = "${var.name}: ${each.value.about}"
}

resource "google_service_account_iam_member" "gitops_workload_identity" {
  for_each           = local.gitops_bindings
  service_account_id = google_service_account.gitops[each.value.account].name
  role               = "roles/iam.workloadIdentityUser"
  member             = "serviceAccount:${var.project}.svc.id.goog[${each.value.ksa}]"
  depends_on         = [google_container_cluster.plane]
}

resource "google_project_iam_member" "eso_secrets" {
  count   = var.gitops ? 1 : 0
  project = var.project
  role    = "roles/secretmanager.secretAccessor"
  member  = "serviceAccount:${google_service_account.gitops["eso"].email}"
  condition {
    title       = "this-clusters-secrets-only"
    description = "Only this cluster's secrets (valxel__<cluster>__*), not the rest of the project's."
    expression  = "resource.name.startsWith(\"projects/${data.google_project.this.number}/secrets/valxel__${var.name}__\")"
  }
}

resource "google_project_iam_member" "certs_dns" {
  count   = var.gitops ? 1 : 0
  project = var.project
  role    = "roles/dns.admin"
  member  = "serviceAccount:${google_service_account.gitops["certs"].email}"
}

# The release rehearsal (gitops/apps/release-rehearsal, docs/runbooks/upgrades.md): each proposed
# release run against a Cloud SQL clone of the tool's database. Its pods act as <name>-rehearsal:
# Cloud SQL Admin on the project (clone, set the copy's password, delete it; the project holds only
# this plane) and object creator on the report bucket.
resource "google_storage_bucket" "rehearsal" {
  count                       = var.gitops ? 1 : 0
  project                     = var.project
  name                        = "${var.name}-rehearsals-${data.google_project.this.number}"
  location                    = var.region
  uniform_bucket_level_access = true
  public_access_prevention    = "enforced"
  labels                      = local.labels
  encryption {
    default_kms_key_name = google_kms_crypto_key.keys["storage"].id
  }
  lifecycle_rule {
    condition { age = 90 }
    action { type = "Delete" }
  }
}

resource "google_service_account" "rehearsal" {
  count        = var.gitops ? 1 : 0
  project      = var.project
  account_id   = "${var.name}-rehearsal"
  display_name = "${var.name}: the release rehearsal"
}

resource "google_service_account_iam_member" "rehearsal_workload_identity" {
  count              = var.gitops && var.mode != "down" ? 1 : 0
  service_account_id = google_service_account.rehearsal[0].name
  role               = "roles/iam.workloadIdentityUser"
  member             = "serviceAccount:${var.project}.svc.id.goog[valxel-rehearsal/release-rehearsal]"
  depends_on         = [google_container_cluster.plane]
}

resource "google_project_iam_member" "rehearsal_sql" {
  count   = var.gitops ? 1 : 0
  project = var.project
  role    = "roles/cloudsql.admin"
  member  = "serviceAccount:${google_service_account.rehearsal[0].email}"
}

# objectUser, not objectCreator: the release evals read their stored scores back, and the weekly drift
# job overwrites the running release's (ADR 0018). Only on this bucket.
resource "google_storage_bucket_iam_member" "rehearsal_reports" {
  count  = var.gitops ? 1 : 0
  bucket = google_storage_bucket.rehearsal[0].name
  role   = "roles/storage.objectUser"
  member = "serviceAccount:${google_service_account.rehearsal[0].email}"
}

# Agent traces and products' metrics (gitops/apps/agent-observability, gitops/apps/grafana), each as
# a Google service account of its own through Workload Identity:
#
#   langfuse  reads and writes its bucket (events, exports, media), nothing else
#   otel      writes structure-only traces to Cloud Trace, Claude Code's events to Cloud Logging, and
#             the platform's own metrics to this project's Managed Prometheus (ADR 0013, O1)
#   grafana   reads products' metrics, where each product project grants it Monitoring Viewer when it
#             connects, and the platform's own here (the Platform organization)
locals {
  observability_accounts = var.gitops ? {
    langfuse = { about = "Langfuse: its bucket", ksa = "langfuse/langfuse" }
    otel     = { about = "the agent trace collector: Cloud Trace and Cloud Logging", ksa = "agent-observability/otel-collector" }
    grafana  = { about = "Grafana: products' metrics, where they grant it", ksa = "grafana/grafana" }
  } : {}
}

resource "google_service_account" "observability" {
  for_each     = local.observability_accounts
  project      = var.project
  account_id   = "${var.name}-${each.key}"
  display_name = "${var.name}: ${each.value.about}"
}

resource "google_service_account_iam_member" "observability_workload_identity" {
  for_each           = var.mode == "down" ? {} : local.observability_accounts
  service_account_id = google_service_account.observability[each.key].name
  role               = "roles/iam.workloadIdentityUser"
  member             = "serviceAccount:${var.project}.svc.id.goog[${each.value.ksa}]"
  depends_on         = [google_container_cluster.plane]
}

resource "google_storage_bucket" "langfuse" {
  count                       = var.gitops ? 1 : 0
  project                     = var.project
  name                        = "${var.name}-langfuse-${data.google_project.this.number}"
  location                    = var.region
  uniform_bucket_level_access = true
  public_access_prevention    = "enforced"
  labels                      = local.labels
  encryption {
    default_kms_key_name = google_kms_crypto_key.keys["storage"].id
  }
}

resource "google_storage_bucket_iam_member" "langfuse" {
  count  = var.gitops ? 1 : 0
  bucket = google_storage_bucket.langfuse[0].name
  role   = "roles/storage.objectAdmin"
  member = "serviceAccount:${google_service_account.observability["langfuse"].email}"
}

resource "google_project_iam_member" "otel" {
  for_each = var.gitops ? toset(["roles/cloudtrace.agent", "roles/logging.logWriter", "roles/monitoring.metricWriter"]) : toset([])
  project  = var.project
  role     = each.value
  member   = "serviceAccount:${google_service_account.observability["otel"].email}"
}

# The Platform organization's data source: the platform's own metrics in this project.
resource "google_project_iam_member" "grafana_platform" {
  count   = var.gitops ? 1 : 0
  project = var.project
  role    = "roles/monitoring.viewer"
  member  = "serviceAccount:${google_service_account.observability["grafana"].email}"
}
