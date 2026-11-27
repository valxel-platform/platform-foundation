# One product data plane on Azure, as the SDLC tool applies it at the product gate (agentic-sdlc
# environments.py, dataplanes.py). The tool writes terraform.tfvars.json from the product's
# runtime.cloud and the subscription's connection, and runs:
#
#   tofu init -backend-config="storage_account_name=<connection's state account>" \
#     -backend-config="container_name=tfstate" -backend-config="key=<plane>.tfstate"
#   tofu apply -var-file=terraform.tfvars.json
#
# signed in as the subscription's valxel-deploy identity through workload identity federation
# (ARM_USE_OIDC, ARM_OIDC_TOKEN_FILE_PATH, ARM_CLIENT_ID, ARM_TENANT_ID, ARM_SUBSCRIPTION_ID): no
# secret. The state lives in the customer's subscription, in the account the connect template made.
# Kubernetes is reached with kubelogin's workload identity login, as the same identity.

terraform {
  required_version = ">= 1.11"
  backend "azurerm" {
    use_oidc         = true
    use_azuread_auth = true
  }
  required_providers {
    azurerm    = { source = "hashicorp/azurerm", version = "~> 4.40" }
    helm       = { source = "hashicorp/helm", version = "~> 3.0" }
    kubernetes = { source = "hashicorp/kubernetes", version = "~> 2.38" }
  }
}

provider "azurerm" {
  features {}
  use_oidc                        = true
  resource_provider_registrations = "none" # the connect template registers what's needed
}

locals {
  # AKS's Entra server application, the audience of every AKS token.
  aks_server_app = "6dae42f8-4368-4678-94ff-3960e28e3630"
  kube_exec = {
    api_version = "client.authentication.k8s.io/v1beta1"
    command     = "kubelogin"
    args        = ["get-token", "--login", "workloadidentity", "--server-id", local.aks_server_app]
  }
}

provider "kubernetes" {
  host                   = module.plane.cluster.host
  cluster_ca_certificate = base64decode(module.plane.cluster.ca_certificate)
  exec {
    api_version = local.kube_exec.api_version
    command     = local.kube_exec.command
    args        = local.kube_exec.args
  }
}

provider "helm" {
  kubernetes = {
    host                   = module.plane.cluster.host
    cluster_ca_certificate = base64decode(module.plane.cluster.ca_certificate)
    exec                   = local.kube_exec
  }
}

module "plane" {
  source                 = "../../modules/azure-data-plane"
  location               = var.location
  zones                  = var.zones
  name                   = var.name
  product                = var.product
  env                    = var.env
  domain                 = var.domain
  control_plane_domain   = var.control_plane_domain
  identities             = var.identities
  admin_group_object_ids = var.admin_group_object_ids
  admin_cidrs            = var.admin_cidrs
  nodes                  = var.nodes
  acme_email             = var.acme_email
  cluster_vars           = var.cluster_vars
  gitops_branch          = var.gitops_branch
}

output "plane" {
  value = module.plane.plane
}
