# GitHub Actions signs in to Azure without a secret (docs/staging-runs.md): each identity here is a
# user-assigned managed identity with a federated credential per token subject it accepts, e.g.
# repo:valxel-platform@<org id>/agentic-sdlc@<repo id>:ref:refs/heads/main. Entra ID checks GitHub's signature, the
# issuer, the audience and the exact subject before it issues a token.

terraform {
  required_version = ">= 1.11"
  required_providers {
    azurerm = { source = "hashicorp/azurerm", version = "~> 4.40" }
  }
}

resource "azurerm_user_assigned_identity" "identities" {
  for_each            = var.identities
  name                = "gh-${each.key}"
  location            = var.location
  resource_group_name = var.resource_group_name
  tags                = merge(var.tags, { "valxel:for" = each.value.description })
}

resource "azurerm_federated_identity_credential" "subjects" {
  for_each = merge([for k, v in var.identities : { for i, s in v.subjects : "${k}-${i}" => { identity = k, subject = s } }]...)

  name                      = each.key
  user_assigned_identity_id = azurerm_user_assigned_identity.identities[each.value.identity].id
  issuer                    = "https://token.actions.githubusercontent.com"
  subject                   = each.value.subject
  audience                  = ["api://AzureADTokenExchange"]
}
