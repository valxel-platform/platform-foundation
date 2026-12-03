# A Google service account for each of the chart's Kubernetes service accounts, bound through Workload
# Identity (the chart's *.serviceAccountAnnotations: iam.gke.io/gcp-service-account), each with only
# what it needs. Only the provisioner may sign for the Provisioning App.
locals {
  accounts = {
    tool        = { ksa = var.release, about = "the tool's API and workers" }
    provisioner = { ksa = "${var.release}-provisioner", about = "the provisioning worker" }
    audit-sink  = { ksa = "${var.release}-audit-sink", about = "the audit sink" }
    gateway     = { ksa = "${var.release}-llm-gateway", about = "the LLM gateway (Claude on Vertex AI)" }
    collector   = { ksa = "${var.release}-otel-collector", about = "the collector for agents' traces and events" }
  }
}

resource "google_service_account" "workloads" {
  for_each     = local.accounts
  project      = var.project
  account_id   = "${var.name}-${each.key}"
  display_name = "${var.name}: ${each.value.about}"
}

# The project's workload pool (<project>.svc.id.goog) appears with its first GKE cluster, so these
# bindings belong to the run layer.
resource "google_service_account_iam_member" "workload_identity" {
  for_each           = var.mode == "down" ? {} : local.accounts
  service_account_id = google_service_account.workloads[each.key].name
  role               = "roles/iam.workloadIdentityUser"
  member             = "serviceAccount:${var.project}.svc.id.goog[${var.namespace}/${each.value.ksa}]"
  depends_on         = [google_container_cluster.plane]
}

resource "google_kms_crypto_key_iam_member" "signers" {
  for_each = {
    tool        = "github-app-delivery"
    provisioner = "github-app-provisioner"
  }
  crypto_key_id = google_kms_crypto_key.github_apps[each.value].id
  role          = "roles/cloudkms.signerVerifier"
  member        = "serviceAccount:${google_service_account.workloads[each.key].email}"
}

resource "google_storage_bucket_iam_member" "writers" {
  for_each = {
    "tool/checkpoints" = "checkpoints"
    "tool/anchors"     = "anchors"
    "audit-sink/audit" = "audit"
  }
  bucket = google_storage_bucket.locked[each.value].name
  role   = "roles/storage.objectCreator"
  member = "serviceAccount:${google_service_account.workloads[split("/", each.key)[0]].email}"
}

# The anchors are read back to verify the chains (valxel audit verify); the archives aren't, by the tool.
resource "google_storage_bucket_iam_member" "anchor_reader" {
  bucket = google_storage_bucket.locked["anchors"].name
  role   = "roles/storage.objectViewer"
  member = "serviceAccount:${google_service_account.workloads["tool"].email}"
}

resource "google_project_iam_member" "gateway_vertex" {
  project = var.project
  role    = "roles/aiplatform.user"
  member  = "serviceAccount:${google_service_account.workloads["gateway"].email}"
}

# The collector for the tool's and its agent sessions' traces and events (the chart's agent
# collector, agentic-sdlc T-174): structure only, to Cloud Trace and Cloud Logging, as X-Ray and
# CloudWatch Logs on AWS (gitops/apps/agent-observability).
resource "google_project_iam_member" "collector" {
  for_each = toset(["roles/cloudtrace.agent", "roles/logging.logWriter"])
  project  = var.project
  role     = each.value
  member   = "serviceAccount:${google_service_account.workloads["collector"].email}"
}
