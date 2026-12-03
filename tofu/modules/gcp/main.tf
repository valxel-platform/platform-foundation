# The SDLC tool's plane on Google Cloud (agentic-sdlc ADR 0010; tracker CP-109): what the Helm chart
# (deploy/helm/valxel, cloud.provider=gcp) runs on, in one project and region.
#
#   network.tf   a VPC with ranges for pods and services, Cloud NAT for egress, private service access
#   gke.tf       a regional GKE Standard cluster: Dataplane V2, Workload Identity, private nodes, and a
#                GKE Sandbox (gVisor) node pool for agent sessions
#   database.tf  Cloud SQL for PostgreSQL, private IP only, CMEK, PITR (the tool, the gateway, the sink)
#   storage.tf   Cloud KMS keys; three buckets with per-object retention (checkpoints, anchors, audit)
#   files.tf     Filestore: the tool's shared artifacts (ReadWriteMany)
#   identity.tf  a Google service account per Kubernetes service account, bound through Workload
#                Identity, with only what each needs
#   dns.tf       the tool's public zone
#
# Egress: GKE Dataplane V2 enforces Kubernetes NetworkPolicy but not CiliumNetworkPolicy, so the chart
# runs with networkPolicy.flavor=kubernetes: sessions reach only the egress proxy and the gateway, and
# the proxy enforces the allowlist (docs/gcp-egress.md).

terraform {
  required_version = ">= 1.10"
  required_providers {
    google      = { source = "hashicorp/google", version = "~> 7.0" }
    google-beta = { source = "hashicorp/google-beta", version = "~> 7.0" }
  }
}

locals {
  run      = var.mode == "down" ? 0 : 1
  location = var.zonal ? "${var.region}-a" : var.region
  labels   = merge(var.labels, { "valxel-managed-by" = "platform-foundation", "valxel-plane" = var.name })
  apis = [
    "compute.googleapis.com", "container.googleapis.com", "sqladmin.googleapis.com",
    "servicenetworking.googleapis.com", "cloudkms.googleapis.com", "secretmanager.googleapis.com",
    "storage.googleapis.com", "file.googleapis.com", "dns.googleapis.com", "iamcredentials.googleapis.com",
    "aiplatform.googleapis.com", "cloudtrace.googleapis.com", "logging.googleapis.com",
  ]
}

resource "google_project_service" "apis" {
  for_each           = toset(local.apis)
  project            = var.project
  service            = each.value
  disable_on_destroy = false
}

# App logs: Cloud Logging's _Default bucket keeps 30 days unless told otherwise (docs/retention.md).
resource "google_logging_project_bucket_config" "default" {
  project        = var.project
  location       = "global"
  bucket_id      = "_Default"
  retention_days = var.log_retention_days
}
