# Where a Google Cloud billing account's cost data lands, for the SDLC tool's cost reviews
# (agentic-sdlc CostSource on GCP; tracker CP-114, CP-203): a BigQuery dataset, and read access to it
# for the tool's service account.
#
# Google has no API or OpenTofu resource that turns the export on: a billing account administrator
# does it once in the console (Billing, Billing export, BigQuery export, "Standard usage cost" and
# "Detailed usage cost", this project and dataset). The tool checks that the export tables exist and
# says what to do while they don't. Data starts from the day the export is turned on, and the first
# rows take up to a day to appear.

terraform {
  required_version = ">= 1.10"
  required_providers {
    google = { source = "hashicorp/google", version = "~> 7.0" }
  }
}

resource "google_project_service" "bigquery" {
  for_each           = toset(["bigquery.googleapis.com", "bigquerydatatransfer.googleapis.com"])
  project            = var.project
  service            = each.value
  disable_on_destroy = false
}

resource "google_bigquery_dataset" "billing" {
  project                    = var.project
  dataset_id                 = var.dataset_id
  location                   = var.location
  description                = "Cloud Billing export: standard and detailed usage cost (turned on in the console)"
  delete_contents_on_destroy = false
  labels                     = merge(var.labels, { "valxel-managed-by" = "platform-foundation" })
  default_encryption_configuration {
    kms_key_name = var.kms_key
  }
  depends_on = [google_project_service.bigquery]
}

resource "google_bigquery_dataset_iam_member" "readers" {
  for_each   = toset(var.readers)
  project    = var.project
  dataset_id = google_bigquery_dataset.billing.dataset_id
  role       = "roles/bigquery.dataViewer"
  member     = each.value
}

resource "google_project_iam_member" "job_users" {
  for_each = toset(var.readers)
  project  = var.project
  role     = "roles/bigquery.jobUser"
  member   = each.value
}
