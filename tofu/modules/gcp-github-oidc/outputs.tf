output "provider" {
  description = "GitHub's variable GCP_WIF_PROVIDER: projects/<number>/locations/global/workloadIdentityPools/<pool>/providers/github-actions"
  value       = google_iam_workload_identity_pool_provider.github.name
}

output "service_accounts" {
  description = "Each identity's service account (GitHub's variable for it, e.g. GCP_SERVICE_ACCOUNT)."
  value       = { for k, sa in google_service_account.identities : k => sa.email }
}
