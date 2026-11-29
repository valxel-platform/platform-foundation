data "azurerm_client_config" "current" {}

output "agentic_sdlc_variables" {
  description = "agentic-sdlc's repository variables for the nightly job: gh variable set <NAME> -R valxel-platform/agentic-sdlc -b <value>"
  value = merge(module.conformance.variables, {
    AZURE_CLIENT_ID       = module.github.identities["nightly"].client_id
    AZURE_TENANT_ID       = data.azurerm_client_config.current.tenant_id
    AZURE_SUBSCRIPTION_ID = var.sandbox_subscriptions.nonprod
  })
}

output "platform_foundation_variables" {
  description = "platform-foundation's repository variables for release runs."
  value = {
    AZURE_RELEASE_CLIENT_ID     = module.github.identities["release"].client_id
    AZURE_TENANT_ID             = data.azurerm_client_config.current.tenant_id
    AZURE_STAGING_SUBSCRIPTION  = var.staging_subscription
    AZURE_SANDBOX_SUBSCRIPTIONS = "${var.sandbox_subscriptions.nonprod},${var.sandbox_subscriptions.prod}"
  }
}
