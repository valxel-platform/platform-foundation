# The SDLC tool's internal staging plane on Azure (agentic-sdlc ADR 0010; tracker CP-408): where
# gate 4 is checked (the tool installs on AKS and passes strict mode).
#
# Not in apply.yml's matrix yet: applied by hand from a workstation, docs/azure-staging.md.

terraform {
  required_version = ">= 1.11"
  backend "azurerm" {}
  required_providers {
    azurerm = { source = "hashicorp/azurerm", version = "~> 4.40" }
    random  = { source = "hashicorp/random", version = "~> 3.7" }
  }
}

provider "azurerm" {
  subscription_id     = var.subscription
  storage_use_azuread = true
  features {
    key_vault {
      purge_soft_delete_on_destroy = false
    }
    resource_group {
      prevent_deletion_if_contains_resources = true
    }
  }
}

module "plane" {
  source                  = "../../modules/azure"
  location                = var.location
  name                    = "valxel-staging"
  domain                  = var.domain
  admin_cidrs             = var.admin_cidrs
  admin_group_object_id   = var.admin_group_object_id
  database_ha             = false
  sandbox_max_nodes       = 2
  foundry_resource_id     = var.foundry_resource_id
  github_app_key_versions = var.github_app_key_versions
  tags                    = { "valxel:environment" = "staging" }
}
