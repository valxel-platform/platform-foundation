# The production SDLC tool on Azure (docs/bootstrap-azure.md): the same plane as
# tofu/live/azure-staging, at production sizes, always up, in the tools subscription
# tofu/live/azure-org placed.
#
# Not applied yet, and locked: only .github/workflows/apply.yml's azure-tools job applies it, from
# platform-foundation's protected azure-tools environment (a named approver), acting as
# gh-production, once AZURE_TOOLS_CI is on (docs/clouds.md, the production lock) and the release
# has passed its staging run (docs/staging-runs.md). The first apply is by hand, like staging's,
# for the GitHub Apps' key import (docs/azure-staging.md).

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
  name                    = "valxel-tools"
  domain                  = var.domain
  admin_cidrs             = var.admin_cidrs
  admin_group_object_id   = var.admin_group_object_id
  foundry_resource_id     = var.foundry_resource_id
  github_app_key_versions = var.github_app_key_versions
  sandbox_max_nodes       = var.sandbox_max_nodes
  tags                    = { "valxel:environment" = "production" }

  # Production sizes, where staging trims (tofu/live/azure-staging): the Standard tier (an SLA),
  # PostgreSQL with a standby in another zone, the module's full share, a delete lock on the
  # database, archives kept six years (the module's default), and always up: no var.mode here.
  mode                = "up"
  sku_tier            = "Standard"
  database_ha         = true
  deletion_protection = true
}
