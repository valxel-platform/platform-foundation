output "projects" {
  description = "Project IDs by role: security, tools, nonprod, prod."
  value       = module.org.projects
}

output "folders" {
  value = module.org.folders
}

output "platform_foundation_secrets" {
  description = "Actions secrets for platform-foundation (scripts/bootstrap-gcp-org.sh sets them)."
  value = {
    GCP_PRODUCTION_WIF_PROVIDER    = module.github.provider
    GCP_PRODUCTION_SERVICE_ACCOUNT = module.github.service_accounts["production"]
    GCP_TOOLS_PROJECT              = module.org.projects["tools"]
    GCP_TOOLS_STATE_BUCKET         = one(google_storage_bucket.tools_state[*].name)
  }
}
