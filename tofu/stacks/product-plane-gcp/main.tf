# One product data plane on Google Cloud, as the SDLC tool applies it at the product gate
# (agentic-sdlc environments.py, dataplanes.py). The tool writes terraform.tfvars.json from the
# product's runtime.cloud and the project's connection, and runs:
#
#   tofu init -backend-config="bucket=<connection's state bucket>" -backend-config="prefix=<plane>"
#   tofu apply -var-file=terraform.tfvars.json
#
# signed in as the project's valxel-deploy service account (GOOGLE_OAUTH_ACCESS_TOKEN, a 15-minute
# impersonated token): the state lives in the customer's own project, in the bucket the connect
# template made. To run it by hand, `gcloud auth application-default login` as someone who may act as
# valxel-deploy and set GOOGLE_IMPERSONATE_SERVICE_ACCOUNT to it.

terraform {
  required_version = ">= 1.10"
  backend "gcs" {}
  required_providers {
    google     = { source = "hashicorp/google", version = "~> 7.0" }
    helm       = { source = "hashicorp/helm", version = "~> 3.0" }
    kubernetes = { source = "hashicorp/kubernetes", version = "~> 2.38" }
    random     = { source = "hashicorp/random", version = "~> 3.6" }
  }
}

provider "google" {
  project = var.project
  region  = var.region
}

data "google_client_config" "me" {}

provider "kubernetes" {
  host                   = "https://${module.plane.cluster.endpoint}"
  cluster_ca_certificate = base64decode(module.plane.cluster.ca_certificate)
  token                  = data.google_client_config.me.access_token
}

provider "helm" {
  kubernetes = {
    host                   = "https://${module.plane.cluster.endpoint}"
    cluster_ca_certificate = base64decode(module.plane.cluster.ca_certificate)
    token                  = data.google_client_config.me.access_token
  }
}

# The connect template's accounts (deploy/gcp-connect, full mode), named the same in every project.
locals {
  # observability and telemetry came later: a project connected before them needs connect re-run.
  service_accounts = { for k in ["nodes", "crossplane", "db-logins", "cert-manager", "external-secrets",
    "observability", "telemetry"] :
  replace(k, "-", "_") => "valxel-${k}@${var.project}.iam.gserviceaccount.com" }
}

module "plane" {
  source               = "../../modules/gcp-data-plane"
  project              = var.project
  region               = var.region
  zone_count           = var.zone_count
  name                 = var.name
  product              = var.product
  env                  = var.env
  domain               = var.domain
  control_plane_domain = var.control_plane_domain
  service_accounts     = local.service_accounts
  nodes                = var.nodes
  admin_cidrs          = var.admin_cidrs
  acme_email           = var.acme_email
  cluster_vars         = var.cluster_vars
  gitops_branch        = var.gitops_branch

  observer_client_secret      = var.observer_client_secret
  mlflow_signin_client_secret = var.mlflow_signin_client_secret
  operator_emails             = var.operator_emails
  security_findings           = var.security_findings
}

output "plane" {
  value = module.plane.plane
}
