output "variables" {
  description = "agentic-sdlc's Actions secrets for the nightly job (with GCP_WIF_PROVIDER, GCP_SERVICE_ACCOUNT and GCP_BILLING_DATASET from elsewhere)."
  value = {
    GCP_PROJECT            = var.project
    GCP_CONFORMANCE_BUCKET = google_storage_bucket.locked.name
    GCP_CONFORMANCE_KEY    = "${google_kms_crypto_key.signing.id}/cryptoKeyVersions/1"
  }
}

output "apis_ready" {
  description = "Done once the project's APIs answer: depend on it for anything else in the project."
  value       = time_sleep.apis.id
}
