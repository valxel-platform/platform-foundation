# The SDLC tool's internal staging plane on Azure (agentic-sdlc ADR 0010; tracker CP-408): the tool
# on AKS, where a release proves itself before production (docs/staging-runs.md). Up for a release
# run only (scripts/staging.sh azure up|down): between runs, by default, the NAT gateway, the
# cluster, the file share and the private endpoints are destroyed and the database is stopped; the
# resource group, network, Key Vaults, archives, identities, DNS and the egress address stay (var.mode).
#
# GitHub's trust and the nightly checks' resources are tofu/live/azure-sandbox, applied once by hand.

terraform {
  required_version = ">= 1.11"
  backend "azurerm" {}
  required_providers {
    azurerm    = { source = "hashicorp/azurerm", version = "~> 4.40" }
    random     = { source = "hashicorp/random", version = "~> 3.7" }
    helm       = { source = "hashicorp/helm", version = "~> 3.0" }
    kubernetes = { source = "hashicorp/kubernetes", version = "~> 2.38" }
  }
}

locals {
  # Flux, which installs the proposed release (gitops/clusters/staging/azure), reaches the cluster as
  # the identity applying this stack, signed in through Entra (kubelogin, from the Azure CLI's
  # sign-in); its address must be in admin_cidrs. AKS's Entra server application is the audience of
  # every AKS token.
  kube_exec = {
    api_version = "client.authentication.k8s.io/v1beta1"
    command     = "kubelogin"
    args        = ["get-token", "--login", "azurecli", "--server-id", "6dae42f8-4368-4678-94ff-3960e28e3630"]
  }
}

# With the plane down there's no cluster, and no Flux in the state (scripts/staging.sh).
provider "kubernetes" {
  host                   = try(module.plane.cluster.host, null)
  cluster_ca_certificate = try(base64decode(module.plane.cluster.ca_certificate), null)
  exec {
    api_version = local.kube_exec.api_version
    command     = local.kube_exec.command
    args        = local.kube_exec.args
  }
}

provider "helm" {
  kubernetes = {
    host                   = try(module.plane.cluster.host, null)
    cluster_ca_certificate = try(base64decode(module.plane.cluster.ca_certificate), null)
    exec                   = local.kube_exec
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

  # Flux installs the release (below), with the identities and the report container gitops makes,
  # which the corpus evals write to (gitops/apps/release-evals) and the release pipeline reads.
  gitops          = true
  report_readers  = var.release_principal_id == "" ? [] : [var.release_principal_id]
  operator_emails = var.operator_emails
}

# Flux syncs gitops/clusters/staging/azure from the release branch: the proposed release, installed
# as the tools clusters install theirs (docs/staging-runs.md). Only while the plane has a cluster.
module "flux" {
  count               = var.mode == "down" ? 0 : 1
  source              = "../../modules/flux"
  path                = "staging/azure"
  gitops_branch       = var.gitops_branch
  cluster_vars        = merge(module.plane.gitops_vars == null ? {} : module.plane.gitops_vars, { acme_email = var.acme_email })
  chart_values        = module.plane.chart_values
  installation_values = var.chart_values
}
