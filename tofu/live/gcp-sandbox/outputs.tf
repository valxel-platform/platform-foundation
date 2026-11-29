output "agentic_sdlc_variables" {
  description = "agentic-sdlc's repository variables for the nightly job: gh variable set <NAME> -R valxel-platform/agentic-sdlc -b <value>"
  value = merge(module.conformance.variables, {
    GCP_WIF_PROVIDER    = module.github.provider
    GCP_SERVICE_ACCOUNT = module.github.service_accounts["nightly"]
    GCP_BILLING_DATASET = module.billing_export.dataset
  })
}

output "platform_foundation_variables" {
  description = "platform-foundation's repository variables for release runs."
  value = {
    GCP_WIF_PROVIDER            = module.github.provider
    GCP_RELEASE_SERVICE_ACCOUNT = module.github.service_accounts["release"]
    GCP_STAGING_PROJECT         = var.staging_project
    GCP_SANDBOX_PROJECTS        = "${var.sandbox_projects.nonprod},${var.sandbox_projects.prod}"
  }
}
