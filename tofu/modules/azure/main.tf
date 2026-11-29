# The SDLC tool's plane on Azure (agentic-sdlc ADR 0010; tracker CP-408): what the Helm chart
# (deploy/helm/valxel, cloud.provider=azure) runs on, in one subscription and region.
#
#   network.tf   a resource group, a VNet with subnets for nodes, private endpoints and PostgreSQL,
#                a NAT gateway for egress, and the private DNS zones the plane and products use
#   aks.tf       an AKS cluster: Azure CNI overlay with Cilium, OIDC issuer and Workload Identity,
#                Entra ID RBAC only, etcd encrypted with a Key Vault key, and a Pod Sandboxing
#                (Kata) node pool for agent sessions
#   database.tf  PostgreSQL flexible server, private access only, customer-managed key, Entra
#                administrator (no password in state)
#   storage.tf   Key Vaults (the tool's secrets and keys; one per GitHub App), a storage account with
#                version-level immutability and three containers (checkpoints, anchors, audit)
#   files.tf     Azure Files (NFS, premium) for the tool's shared artifacts, behind a private endpoint
#   identity.tf  a managed identity per Kubernetes service account, federated through Workload
#                Identity, with only what each needs
#   dns.tf       the tool's public zone
#
# Egress: the chart runs with networkPolicy.flavor=kubernetes, as on GKE: sessions reach only the
# egress proxy and the gateway, and the proxy enforces the allowlist. Cilium's FQDN policies need
# Advanced Container Networking Services (a priced AKS feature), off by default (var.acns).

terraform {
  required_version = ">= 1.11"
  required_providers {
    azurerm = { source = "hashicorp/azurerm", version = "~> 4.40" }
    random  = { source = "hashicorp/random", version = "~> 3.7" }
  }
}

data "azurerm_client_config" "current" {}

locals {
  run  = var.mode == "down" ? 0 : 1
  tags = merge(var.tags, { "valxel:managed-by" = "platform-foundation", "valxel:plane" = var.name })
  # Globally unique names (Key Vault, storage) take a short hash of the subscription and name.
  suffix = substr(sha256("${data.azurerm_client_config.current.subscription_id}/${var.name}"), 0, 6)
  short  = substr(replace(lower(var.name), "/[^a-z0-9]/", ""), 0, 12)
}

resource "azurerm_resource_group" "plane" {
  name     = var.name
  location = var.location
  tags     = local.tags
}
