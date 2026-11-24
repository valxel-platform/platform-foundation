# The SDLC tool's internal staging plane on Google Cloud (agentic-sdlc ADR 0010; tracker CP-109,
# CP-114): where gate 1 is checked (the tool installs on GKE and passes strict mode), and a sandbox
# "customer" project whose billing export the cost work reads (CP-114, phase 2).
#
# Not in apply.yml's matrix yet: applied by hand from a workstation, docs/gcp-staging.md.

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
  database_ha       = false
  labels            = { "valxel-environment" = "staging" }
  sandbox_max_nodes = 2
}

# The sandbox customer's billing data, made early: the export only collects from the day it is turned
# on, and phase 2's cost checks need some history (CP-114).
resource "google_kms_key_ring" "billing" {
  project  = var.customer_project
  name     = "valxel-billing"
  location = "us"
}

resource "google_kms_crypto_key" "billing" {
  name            = "billing-export"
  key_ring        = google_kms_key_ring.billing.id
  rotation_period = "7776000s"
  lifecycle {
    prevent_destroy = true
  }
}

data "google_project" "customer" {
  project_id = var.customer_project
}

resource "google_kms_crypto_key_iam_member" "bigquery" {
  crypto_key_id = google_kms_crypto_key.billing.id
  role          = "roles/cloudkms.cryptoKeyEncrypterDecrypter"
  member        = "serviceAccount:bq-${data.google_project.customer.number}@bigquery-encryption.iam.gserviceaccount.com"
}

module "billing_export" {
  source     = "../../modules/gcp-billing-export"
  project    = var.customer_project
  location   = "US"
  kms_key    = google_kms_crypto_key.billing.id
  readers    = ["serviceAccount:${module.plane.tool_service_account}"]
  depends_on = [google_kms_crypto_key_iam_member.bigquery]
}
