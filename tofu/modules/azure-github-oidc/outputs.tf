output "identities" {
  description = "Each identity's client ID (GitHub's AZURE_CLIENT_ID for it) and principal ID (for role assignments)."
  value = {
    for k, id in azurerm_user_assigned_identity.identities : k => {
      client_id    = id.client_id
      principal_id = id.principal_id
    }
  }
}
