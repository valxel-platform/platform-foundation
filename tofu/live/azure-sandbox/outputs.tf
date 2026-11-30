data "azurerm_client_config" "current" {}

output "agentic_sdlc_secrets" {
  description = "agentic-sdlc's Actions secrets for the nightly job (secrets: the repository and its run logs are public): gh secret set <NAME> -R valxel-platform/agentic-sdlc -b <value>"
  value = merge(module.conformance.variables, {
    AZURE_CLIENT_ID       = module.github.identities["nightly"].client_id
    AZURE_TENANT_ID       = data.azurerm_client_config.current.tenant_id
    AZURE_SUBSCRIPTION_ID = var.sandbox_subscriptions.nonprod
  })
}

output "platform_foundation_secrets" {
  description = "platform-foundation's Actions secrets for release runs: gh secret set <NAME> -R valxel-platform/platform-foundation -b <value>"
  value = {
    AZURE_RELEASE_CLIENT_ID     = module.github.identities["release"].client_id
    AZURE_TENANT_ID             = data.azurerm_client_config.current.tenant_id
    AZURE_STAGING_SUBSCRIPTION  = var.staging_subscription
    AZURE_SANDBOX_SUBSCRIPTIONS = "${var.sandbox_subscriptions.nonprod},${var.sandbox_subscriptions.prod}"
  }
}
