# A product's data plane on Azure: one AKS cluster in one environment subscription, where the
# product's components run and the catalog builds their managed services (agentic-sdlc
# environments.py: <pid>-nonprod, <pid>-prod). The SDLC tool applies it at the product gate signed in
# as the deploy identity the customer's connect template made (deploy/azure-connect), through
# workload identity federation: no secret, and only what that identity may do (constitution VX-20).
#
#   network.tf   a resource group, a VNet (nodes, private endpoints, PostgreSQL), a NAT gateway, and
#                the private DNS zones the catalog's services use
#   aks.tf       AKS: Azure CNI overlay with Cilium, OIDC issuer and Workload Identity, Entra ID RBAC
#                only, etcd encrypted with a Key Vault key
#   keys.tf      Key Vault: the etcd key and the product's key (every catalog service encrypts with
#                it), and the identity those services use to reach it
#   identity.tf  federated credentials binding the platform's identities to their Kubernetes service
#                accounts: Crossplane, db-logins, cert-manager, External Secrets, observability
#   observability.tf  Application Insights, an Azure Monitor workspace and what OpenChoreo's
#                observability plane presents (the plane's vault)
#   dns.tf       the plane's public zone, delegated by the customer
#   flux.tf      Flux, cluster-vars, and the sync to gitops/clusters/product-plane
#
# The platform's identities, and the roles each holds, are the connect template's: the deploy
# identity may grant only the catalog's data roles, so nothing here gives a broader role.

terraform {
  required_version = ">= 1.11"
  required_providers {
    azurerm    = { source = "hashicorp/azurerm", version = "~> 4.40" }
    azapi      = { source = "Azure/azapi", version = "~> 2.0" }
    helm       = { source = "hashicorp/helm", version = "~> 3.0" }
    random     = { source = "hashicorp/random", version = "~> 3.6" }
    kubernetes = { source = "hashicorp/kubernetes", version = "~> 2.38" }
  }
}

data "azurerm_client_config" "current" {}

locals {
  tags = merge(var.tags, {
    "valxel:managed-by" = "platform-foundation", "valxel:plane" = var.name, "valxel:product" = var.product,
    "valxel:env"        = var.env
  })
  # Key Vault names are global: a short hash of the subscription and plane.
  suffix = substr(sha256("${data.azurerm_client_config.current.subscription_id}/${var.name}"), 0, 6)
  short  = substr(replace(lower(var.name), "/[^a-z0-9]/", ""), 0, 14)
}

resource "azurerm_resource_group" "plane" {
  name     = var.name
  location = var.location
  tags     = local.tags
}
