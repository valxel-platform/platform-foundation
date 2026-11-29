output "variables" {
  description = "agentic-sdlc's repository variables for the nightly job (with GCP_WIF_PROVIDER, GCP_SERVICE_ACCOUNT and GCP_BILLING_DATASET from elsewhere)."
  value = {
    GCP_PROJECT            = var.project
    GCP_CONFORMANCE_BUCKET = google_storage_bucket.locked.name
    GCP_CONFORMANCE_KEY    = "${google_kms_crypto_key.signing.id}/cryptoKeyVersions/1"
  }
}
