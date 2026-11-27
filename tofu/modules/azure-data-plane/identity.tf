# Each platform identity (made by the connect template in its `valxel` resource group, with its
# roles) trusts this cluster's service account for it, and nothing else in the cluster.
locals {
  bound = {
    crossplane       = { id = var.identities.crossplane.id, ksa = "crossplane-system:provider-azure" }
    db_logins        = { id = var.identities.db_logins.id, ksa = "valxel-db-logins:db-logins" }
    cert_manager     = { id = var.identities.cert_manager.id, ksa = "cert-manager:cert-manager" }
    external_secrets = { id = var.identities.external_secrets.id, ksa = "external-secrets:external-secrets" }
  }
}

resource "azurerm_federated_identity_credential" "platform" {
  for_each                  = local.bound
  name                      = var.name
  user_assigned_identity_id = each.value.id
  issuer                    = azurerm_kubernetes_cluster.plane.oidc_issuer_url
  subject                   = "system:serviceaccount:${each.value.ksa}"
  audience                  = ["api://AzureADTokenExchange"]
}
