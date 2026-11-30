output "agentic_sdlc_secrets" {
  description = "agentic-sdlc's Actions secrets for the nightly job (secrets: the repository and its run logs are public): gh secret set <NAME> -R valxel-platform/agentic-sdlc -b <value>"
  value = merge(module.conformance.variables, {
    GCP_WIF_PROVIDER    = module.github.provider
    GCP_SERVICE_ACCOUNT = module.github.service_accounts["nightly"]
    GCP_BILLING_DATASET = module.billing_export.dataset
  })
}

output "platform_foundation_secrets" {
  description = "platform-foundation's Actions secrets for release runs: gh secret set <NAME> -R valxel-platform/platform-foundation -b <value>"
  value = {
    GCP_WIF_PROVIDER            = module.github.provider
    GCP_RELEASE_SERVICE_ACCOUNT = module.github.service_accounts["release"]
    GCP_STAGING_PROJECT         = var.staging_project
    GCP_SANDBOX_PROJECTS        = "${var.sandbox_projects.nonprod},${var.sandbox_projects.prod}"
  }
}
