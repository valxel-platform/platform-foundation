output "management_groups" {
  value = module.org.management_groups
}

output "platform_foundation_secrets" {
  description = "Actions secrets for platform-foundation (scripts/bootstrap-azure-org.sh sets them)."
  value = {
    AZURE_PRODUCTION_CLIENT_ID = module.github.identities["production"].client_id
    AZURE_TENANT_ID            = data.azurerm_client_config.current.tenant_id
    AZURE_TOOLS_SUBSCRIPTION   = var.subscriptions.tools
    AZURE_TOOLS_STATE_ACCOUNT  = azurerm_storage_account.tools_state.name
  }
}
