# When Flux runs this plane (var.gitops; docs/tools-clusters.md): the controllers it installs act as
# managed identities of their own, federated through AKS Workload Identity, each with only what it needs.
#
#   external-secrets  Key Vault Secrets User on the tool's vault: its secrets, not its keys (the
#                     GitHub Apps' signing keys stay the tool's and the provisioner's alone)
#   certs             DNS Zone Contributor on the tool's zone only: cert-manager's DNS-01 proofs and
#                     external-dns's records
locals {
  gitops_accounts = var.gitops ? {
    external-secrets = { about = "External Secrets: the tool's Key Vault secrets", ksas = ["external-secrets/external-secrets"] }
    certs            = { about = "cert-manager and external-dns: the tool's DNS zone", ksas = ["cert-manager/cert-manager", "external-dns/external-dns"] }
  } : {}
  gitops_bindings = var.mode == "down" ? {} : merge([
    for k, a in local.gitops_accounts : { for ksa in a.ksas : "${k}/${ksa}" => { account = k, ksa = ksa } }
  ]...)
}

resource "azurerm_user_assigned_identity" "gitops" {
  for_each            = local.gitops_accounts
  name                = "${var.name}-${each.key}"
  location            = var.location
  resource_group_name = azurerm_resource_group.plane.name
  tags                = merge(local.tags, { "valxel:for" = each.value.about })
}

resource "azurerm_federated_identity_credential" "gitops" {
  for_each                  = local.gitops_bindings
  name                      = replace(each.value.ksa, "/", "-")
  user_assigned_identity_id = azurerm_user_assigned_identity.gitops[each.value.account].id
  issuer                    = azurerm_kubernetes_cluster.plane[0].oidc_issuer_url
  subject                   = "system:serviceaccount:${replace(each.value.ksa, "/", ":")}"
  audience                  = ["api://AzureADTokenExchange"]
}

resource "azurerm_role_assignment" "gitops_secrets" {
  count                = var.gitops ? 1 : 0
  scope                = azurerm_key_vault.vaults["tool"].id
  role_definition_name = "Key Vault Secrets User"
  principal_id         = azurerm_user_assigned_identity.gitops["external-secrets"].principal_id
}

resource "azurerm_role_assignment" "gitops_dns" {
  count                = var.gitops ? 1 : 0
  scope                = azurerm_dns_zone.tool.id
  role_definition_name = "DNS Zone Contributor"
  principal_id         = azurerm_user_assigned_identity.gitops["certs"].principal_id
}
