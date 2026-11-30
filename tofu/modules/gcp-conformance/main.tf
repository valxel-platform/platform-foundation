# What agentic-sdlc's nightly cloud-conformance job (tests/live/test_gcp_conformance.py) works on, in
# the sandbox non-production project: a bucket with per-object retention, an RSA signing key, and
# rights to make its own short-lived secrets (named conformance-*), read the asset inventory and
# query the billing export. Nothing here runs; it costs cents a month.

terraform {
  required_version = ">= 1.10"
  required_providers {
    google = { source = "hashicorp/google", version = "~> 7.0" }
    time   = { source = "hashicorp/time", version = "~> 0.12" }
  }
}

locals {
  labels = merge(var.labels, { "valxel-managed-by" = "platform-foundation", "valxel-kind" = "conformance" })
  member = "serviceAccount:${var.service_account}"
}

resource "google_project_service" "apis" {
  for_each = toset(["secretmanager.googleapis.com", "cloudkms.googleapis.com", "cloudasset.googleapis.com",
  "storage.googleapis.com", "bigquery.googleapis.com"])
  project            = var.project
  service            = each.value
  disable_on_destroy = false
}

# An API answers a minute or two after it's turned on in a new project ("has not been used in
# project ... before or it is disabled"): everything else waits for this.
resource "time_sleep" "apis" {
  create_duration = "90s"
  triggers        = { apis = join(",", sort(keys(google_project_service.apis))) }
}

data "google_project" "this" {
  project_id = var.project
}

# The tests lock each object for a day; the lifecycle rule removes it once the lock lapses.
resource "google_storage_bucket" "locked" {
  #checkov:skip=CKV_GCP_62:Test objects only, made and checked by the nightly job; no access log needed
  #checkov:skip=CKV_GCP_78:Per-object retention is what's under test; versions would keep deleted test objects
  project                     = var.project
  name                        = "${var.project}-conformance"
  location                    = var.location
  uniform_bucket_level_access = true
  public_access_prevention    = "enforced"
  force_destroy               = false
  labels                      = local.labels

  enable_object_retention = true

  lifecycle_rule {
    condition {
      age = 3
    }
    action {
      type = "Delete"
    }
  }
  depends_on = [time_sleep.apis]
}

resource "google_storage_bucket_iam_member" "locked" {
  bucket = google_storage_bucket.locked.name
  role   = "roles/storage.objectAdmin"
  member = local.member
}

resource "google_kms_key_ring" "conformance" {
  project    = var.project
  name       = "valxel-conformance"
  location   = var.kms_location
  depends_on = [time_sleep.apis]
}

resource "google_kms_crypto_key" "signing" {
  #checkov:skip=CKV_GCP_82:An asymmetric signing key can't rotate automatically
  name     = "signing"
  key_ring = google_kms_key_ring.conformance.id
  purpose  = "ASYMMETRIC_SIGN"
  labels   = local.labels
  version_template {
    algorithm        = "RSA_SIGN_PKCS1_2048_SHA256"
    protection_level = "SOFTWARE"
  }
  lifecycle {
    prevent_destroy = true
  }
}

resource "google_kms_crypto_key_iam_member" "signing" {
  crypto_key_id = google_kms_crypto_key.signing.id
  role          = "roles/cloudkms.signerVerifier"
  member        = local.member
}

# Secrets: only those the job names conformance-*.
resource "google_project_iam_member" "secrets" {
  project = var.project
  role    = "roles/secretmanager.admin"
  member  = local.member
  condition {
    title      = "conformance secrets only"
    expression = "resource.name.startsWith(\"projects/${data.google_project.this.number}/secrets/conformance-\")"
  }
}

resource "google_project_iam_member" "read" {
  for_each = toset(["roles/cloudasset.viewer", "roles/bigquery.jobUser"])
  project  = var.project
  role     = each.value
  member   = local.member
}
