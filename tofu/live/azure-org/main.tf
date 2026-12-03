# Valxel's Azure organization (docs/bootstrap-azure.md): management groups, the four subscriptions'
# placement, the guardrails, activity logs and budgets, and GitHub's way into the production tool
# subscription for promotion. Applied by hand by a tenant administrator, from
# scripts/bootstrap-azure-org.sh; its state lives in the security subscription.

terraform {
  required_version = ">= 1.11"
  backend "azurerm" {}
  required_providers {
    azurerm = { source = "hashicorp/azurerm", version = "~> 4.40" }
  }
}

provider "azurerm" {
  subscription_id                 = var.subscriptions.security
  storage_use_azuread             = true
  resource_provider_registrations = "none" # the script registers what each subscription needs
  features {}
}

provider "azurerm" {
  alias                           = "tools"
  subscription_id                 = var.subscriptions.tools
  storage_use_azuread             = true
  resource_provider_registrations = "none"
  features {}
}

locals {
  tags = { "valxel:managed-by" = "platform-foundation", "valxel:stack" = "azure-org" }
  # GitHub's token subject (docs/staging-runs.md): with the organization's and repository's IDs
  # when the organization uses immutable subject claims.
  platform_foundation = var.github_subject_ids ? "repo:${var.github_org}@${var.github_owner_id}/platform-foundation@${var.repository_ids["platform-foundation"]}" : "repo:${var.github_org}/platform-foundation"
}

module "org" {
  source                = "../../modules/azure-org"
  subscriptions         = var.subscriptions
  sandbox_subscriptions = var.sandbox_subscriptions
  location              = var.location
  monthly_budgets_usd   = var.monthly_budgets_usd
  budget_email          = var.budget_email
  tags                  = local.tags
}

# Promotion's way in: only platform-foundation's protected azure-tools environment (a named
# approver, after the staging-pass check) may act as gh-production, Owner of the tools subscription
# only.
resource "azurerm_resource_group" "github" {
  provider = azurerm.tools
  name     = "valxel-github"
  location = var.location
  tags     = local.tags
}

module "github" {
  source              = "../../modules/azure-github-oidc"
  providers           = { azurerm = azurerm.tools }
  resource_group_name = azurerm_resource_group.github.name
  location            = var.location
  tags                = local.tags
  identities = {
    production = {
      description = "platform-foundation's promotions to the production tool"
      subjects    = concat(var.github_subject_ref == "ref" ? [] : ["${local.platform_foundation}:environment:azure-tools"], var.github_subject_ref == "default" ? [] : ["${local.platform_foundation}:environment:azure-tools:ref:refs/heads/main"])
    }
  }
}

resource "azurerm_role_assignment" "production_tools" {
  provider             = azurerm.tools
  scope                = "/subscriptions/${var.subscriptions.tools}"
  role_definition_name = "Owner"
  principal_id         = module.github.identities["production"].principal_id
}

# azure-tools' state, in the tools subscription: gh-production can reach it, and nothing of the
# organization's own state. Entra ID only, versioned.
resource "azurerm_resource_group" "tools_state" {
  provider = azurerm.tools
  name     = "valxel-tfstate"
  location = var.location
  tags     = local.tags
}

resource "azurerm_storage_account" "tools_state" {
  #checkov:skip=CKV_AZURE_33:No queues
  #checkov:skip=CKV_AZURE_59:Public endpoint with Entra ID only and no shared keys, so CI can reach it; OpenTofu's state, not data
  #checkov:skip=CKV_AZURE_206:LRS: a state file, versioned, rebuilt from the clouds if lost
  #checkov:skip=CKV2_AZURE_1:Microsoft-managed keys for a state file
  #checkov:skip=CKV2_AZURE_33:No private endpoint: see CKV_AZURE_59
  #checkov:skip=CKV2_AZURE_47:Blob anonymous access is off (allow_nested_items_to_be_public)
  provider                        = azurerm.tools
  name                            = "vxtools${substr(sha1(var.subscriptions.tools), 0, 10)}"
  resource_group_name             = azurerm_resource_group.tools_state.name
  location                        = var.location
  account_tier                    = "Standard"
  account_replication_type        = "LRS"
  min_tls_version                 = "TLS1_2"
  shared_access_key_enabled       = false
  allow_nested_items_to_be_public = false
  default_to_oauth_authentication = true
  blob_properties {
    versioning_enabled = true
    delete_retention_policy {
      days = 30
    }
    container_delete_retention_policy {
      days = 30
    }
  }
  tags = local.tags
}

resource "azurerm_storage_container" "tools_state" {
  #checkov:skip=CKV2_AZURE_21:Access is in the subscription's activity log (module org)
  provider              = azurerm.tools
  name                  = "tfstate"
  storage_account_id    = azurerm_storage_account.tools_state.id
  container_access_type = "private"
}

resource "azurerm_role_assignment" "tools_state" {
  provider             = azurerm.tools
  for_each             = { production = module.github.identities["production"].principal_id, you = data.azurerm_client_config.current.object_id }
  scope                = azurerm_storage_account.tools_state.id
  role_definition_name = "Storage Blob Data Owner"
  principal_id         = each.value
}

data "azurerm_client_config" "current" {}
