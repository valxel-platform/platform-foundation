# The SDLC tool's internal staging plane on Google Cloud (agentic-sdlc ADR 0010; tracker CP-109): the
# tool on GKE, where a release proves itself before production (docs/staging-runs.md). Up for a
# release run only (scripts/staging.sh gcp up|down): between runs, by default, the cluster and the
# file share are destroyed and the database is stopped; the network, keys, archives, identities and
# DNS stay, so the next run is one apply and the database's logins carry over (var.mode).
#
# What outlives the plane in the sandbox projects (GitHub's trust, the nightly checks' resources,
# the billing export) is tofu/live/gcp-sandbox, applied once by hand.

terraform {
  required_version = ">= 1.10"
  backend "gcs" {}
  required_providers {
    google = { source = "hashicorp/google", version = "~> 7.0" }
  }
}

provider "google" {
  project        = var.project
  region         = var.region
  default_labels = { "valxel-managed-by" = "platform-foundation", "valxel-stack" = "gcp-staging" }
}

module "plane" {
  source            = "../../modules/gcp"
  project           = var.project
  region            = var.region
  name              = "valxel-staging"
  domain            = var.domain
  admin_cidrs       = var.admin_cidrs
  labels            = { "valxel-environment" = "staging" }
  mode              = var.mode
  sandbox_max_nodes = 2

  # Staging sizes (docs/staging-runs.md, cost): one zone, two system nodes, no HA, no deletion
  # protection. Archives keep test records for a day, not six years.
  zonal               = true
  system_nodes        = 2
  database_ha         = false
  deletion_protection = false
  retention_days      = 1
}
