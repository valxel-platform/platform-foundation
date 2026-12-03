# What Valxel's Google Cloud sandbox keeps between release runs, outside the staging plane
# (docs/staging-runs.md): GitHub's keyless sign-in, the nightly checks' test resources, and the
# sandbox customer's billing export. Applied once by hand, by someone with Owner on the staging and
# sandbox projects; nothing here runs.
#
#   nightly   agentic-sdlc's cloud-conformance job, from main: the test resources in the sandbox
#             non-production project, and the billing export's dataset
#   release   platform-foundation's staging-run and staging-sweep jobs, in the protected `staging`
#             environment: Owner on the staging project (it applies tofu/live/gcp-staging), and
#             Editor on the sandbox projects (it removes what a failed run left there)

terraform {
  required_version = ">= 1.10"
  backend "gcs" {}
  required_providers {
    google = { source = "hashicorp/google", version = "~> 7.0" }
  }
}

provider "google" {
  project        = var.staging_project
  region         = var.region
  default_labels = { "valxel-managed-by" = "platform-foundation", "valxel-stack" = "gcp-sandbox" }
}

locals {
  # GitHub's token subject for each repository: repo:<org>@<org id>/<repo>@<repo id> when the
  # organization uses immutable subject claims (var.github_subject_ids), else repo:<org>/<repo>.
  repo = { for name, id in var.repository_ids : name => (var.github_subject_ids ?
  "repo:${local.org}@${var.github_owner_id}/${name}@${id}" : "repo:${local.org}/${name}") }
  org = "valxel-platform"
}

module "github" {
  source          = "../../modules/gcp-github-oidc"
  project         = var.staging_project
  github_owner    = local.org
  github_owner_id = var.github_owner_id
  repository_ids  = var.repository_ids
  identities = {
    nightly = {
      description = "agentic-sdlc's nightly cloud checks"
      subjects    = ["${local.repo["agentic-sdlc"]}:ref:refs/heads/main"]
    }
    release = {
      description = "platform-foundation's staging release runs"
      subjects    = concat(var.github_subject_ref == "ref" ? [] : ["${local.repo["platform-foundation"]}:environment:staging"], var.github_subject_ref == "default" ? [] : ["${local.repo["platform-foundation"]}:environment:staging:ref:refs/heads/main"])
    }
  }
}

# Cloud Asset Inventory bills its quota to the caller's own project, the staging project where
# gh-nightly lives, so the nightly inventory check needs the API on there too.
resource "google_project_service" "staging_cloudasset" {
  project            = var.staging_project
  service            = "cloudasset.googleapis.com"
  disable_on_destroy = false
}

resource "google_project_iam_member" "release_staging" {
  project = var.staging_project
  role    = "roles/owner"
  member  = "serviceAccount:${module.github.service_accounts["release"]}"
}

resource "google_project_iam_member" "release_sandboxes" {
  for_each = toset([var.sandbox_projects.nonprod, var.sandbox_projects.prod])
  project  = each.value
  role     = "roles/editor"
  member   = "serviceAccount:${module.github.service_accounts["release"]}"
}

module "conformance" {
  source          = "../../modules/gcp-conformance"
  project         = var.sandbox_projects.nonprod
  service_account = module.github.service_accounts["nightly"]
}

# The sandbox customer's billing data, made early: the export only collects from the day it is
# turned on, and the cost checks need some history (CP-114).
resource "google_kms_key_ring" "billing" {
  project    = var.sandbox_projects.nonprod
  name       = "valxel-billing"
  location   = "us"
  depends_on = [module.conformance.apis_ready] # turns on Cloud KMS in the project
}

resource "google_kms_crypto_key" "billing" {
  name            = "billing-export"
  key_ring        = google_kms_key_ring.billing.id
  rotation_period = "7776000s"
  lifecycle {
    prevent_destroy = true
  }
}

# BigQuery's encryption service agent only exists once something asks for it; this data source
# does, so the key grant doesn't fail with "does not exist" in a new project.
data "google_bigquery_default_service_account" "nonprod" {
  project    = var.sandbox_projects.nonprod
  depends_on = [module.conformance.apis_ready]
}

resource "google_kms_crypto_key_iam_member" "bigquery" {
  crypto_key_id = google_kms_crypto_key.billing.id
  role          = "roles/cloudkms.cryptoKeyEncrypterDecrypter"
  member        = data.google_bigquery_default_service_account.nonprod.member
}

module "billing_export" {
  source   = "../../modules/gcp-billing-export"
  project  = var.sandbox_projects.nonprod
  location = "US"
  kms_key  = google_kms_crypto_key.billing.id
  readers = [
    "serviceAccount:${var.staging_tool_service_account}",
    "serviceAccount:${module.github.service_accounts["nightly"]}",
  ]
  depends_on = [google_kms_crypto_key_iam_member.bigquery]
}
