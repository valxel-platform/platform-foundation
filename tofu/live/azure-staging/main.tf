# The SDLC tool's internal staging plane on Azure (agentic-sdlc ADR 0010; tracker CP-408): the tool
# on AKS, where a release proves itself before production (docs/staging-runs.md). Up for a release
# run only (scripts/staging.sh azure up|down): between runs, by default, the NAT gateway, the
# cluster and the file share are destroyed and the database is stopped; the resource group, network,
# Key Vaults, archives, identities, DNS and the egress address stay (var.mode).
#
# GitHub's trust and the nightly checks' resources are tofu/live/azure-sandbox, applied once by hand.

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
  node_zones              = var.node_zones
  location                = var.location
  name                    = "valxel-staging"
  domain                  = var.domain
  admin_cidrs             = var.admin_cidrs
  admin_group_object_id   = var.admin_group_object_id
  mode                    = var.mode
  sandbox_max_nodes       = 2
  foundry_resource_id     = var.foundry_resource_id
  github_app_key_versions = var.github_app_key_versions
  tags                    = { "valxel:environment" = "staging" }

  # Staging sizes (docs/staging-runs.md, cost): the Free tier, no HA, the smallest premium share, no
  # delete lock on the database, and archives that keep test records for a day.
  sku_tier            = "Free"
  database_ha         = false
  files_quota_gb      = 100
  deletion_protection = false
  retention_days      = 1
}
