output "variables" {
  description = "agentic-sdlc's repository variables for the nightly job's Azure resources."
  value = {
    AZURE_CONFORMANCE_VAULT     = azurerm_key_vault.conformance.vault_uri
    AZURE_CONFORMANCE_KEY       = azurerm_key_vault_key.signing.versionless_id
    AZURE_CONFORMANCE_CONTAINER = "https://${azurerm_storage_account.locked.name}.blob.core.windows.net/${azurerm_storage_container.locked.name}"
  }
}
