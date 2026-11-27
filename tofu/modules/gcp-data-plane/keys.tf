# Two keys, rotated every 90 days: the cluster's Secrets at rest, and the product's key, which every
# database, topic, table and bucket the catalog builds encrypts with (kmsKeyName in the
# EnvironmentConfig). Each is usable only by the Google service agents that encrypt with it.
resource "google_kms_key_ring" "plane" {
  project  = var.project
  name     = var.name
  location = var.region
}

resource "google_kms_crypto_key" "keys" {
  for_each        = toset(["gke-secrets", "product"])
  name            = each.value
  key_ring        = google_kms_key_ring.plane.id
  purpose         = "ENCRYPT_DECRYPT"
  rotation_period = "7776000s"
  labels          = local.labels
  lifecycle {
    prevent_destroy = true
  }
}

data "google_storage_project_service_account" "gcs" {
  project = var.project
}

locals {
  number = data.google_project.this.number
  # The service agents that encrypt the catalog's services with the product key.
  product_key_users = {
    cloudsql  = "serviceAccount:service-${local.number}@gcp-sa-cloud-sql.iam.gserviceaccount.com"
    pubsub    = "serviceAccount:service-${local.number}@gcp-sa-pubsub.iam.gserviceaccount.com"
    firestore = "serviceAccount:service-${local.number}@gcp-sa-firestore.iam.gserviceaccount.com"
    storage   = "serviceAccount:${data.google_storage_project_service_account.gcs.email_address}"
  }
}

resource "google_kms_crypto_key_iam_member" "gke_secrets" {
  crypto_key_id = google_kms_crypto_key.keys["gke-secrets"].id
  role          = "roles/cloudkms.cryptoKeyEncrypterDecrypter"
  member        = "serviceAccount:service-${local.number}@container-engine-robot.iam.gserviceaccount.com"
}

resource "google_kms_crypto_key_iam_member" "product" {
  for_each      = local.product_key_users
  crypto_key_id = google_kms_crypto_key.keys["product"].id
  role          = "roles/cloudkms.cryptoKeyEncrypterDecrypter"
  member        = each.value
}
