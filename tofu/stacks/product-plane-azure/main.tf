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
    azapi      = { source = "Azure/azapi", version = "~> 2.0" }
    helm       = { source = "hashicorp/helm", version = "~> 3.0" }
    random     = { source = "hashicorp/random", version = "~> 3.6" }
    kubernetes = { source = "hashicorp/kubernetes", version = "~> 2.38" }
  }
}

provider "azurerm" {
  features {}
  use_oidc                        = true
  resource_provider_registrations = "none" # the connect template registers what's needed
}

provider "azapi" {
  use_oidc = true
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

# The connect template's identities (deploy/azure-connect, full mode), in its `valxel` resource group.
data "azurerm_user_assigned_identity" "platform" {
  for_each            = toset(["aks", "crossplane", "db-logins", "cert-manager", "external-secrets", "observability", "telemetry"])
  name                = "valxel-${each.value}"
  resource_group_name = "valxel"
}

locals {
  id = { for k, v in data.azurerm_user_assigned_identity.platform : replace(k, "-", "_") => v }
  identities = {
    aks              = { id = local.id.aks.id }
    crossplane       = { id = local.id.crossplane.id, client_id = local.id.crossplane.client_id }
    db_logins        = { id = local.id.db_logins.id, client_id = local.id.db_logins.client_id, name = local.id.db_logins.name, principal_id = local.id.db_logins.principal_id }
    cert_manager     = { id = local.id.cert_manager.id, client_id = local.id.cert_manager.client_id }
    external_secrets = { id = local.id.external_secrets.id, client_id = local.id.external_secrets.client_id }
    observability    = { id = local.id.observability.id, client_id = local.id.observability.client_id }
    telemetry        = { id = local.id.telemetry.id, client_id = local.id.telemetry.client_id }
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
  identities             = local.identities
  admin_group_object_ids = var.admin_group_object_ids
  admin_cidrs            = var.admin_cidrs
  nodes                  = var.nodes
  acme_email             = var.acme_email
  cluster_vars           = var.cluster_vars
  gitops_branch          = var.gitops_branch

  observer_client_secret      = var.observer_client_secret
  mlflow_signin_client_secret = var.mlflow_signin_client_secret
  alarm_reader_principal_id   = var.alarm_reader_principal_id
  hsm_keys                    = var.hsm_keys
  operator_emails             = var.operator_emails

  security_findings              = var.security_findings
  defender_exporter_principal_id = var.defender_exporter_principal_id
}

output "plane" {
  value = module.plane.plane
}
