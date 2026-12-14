# The production SDLC tool on Google Cloud (docs/bootstrap-gcp.md): the same plane as
# tofu/live/gcp-staging, at production sizes, always up, in the tools project tofu/live/gcp-org made.
#
# Not applied yet, and locked until GCP_TOOLS_CI is on (docs/clouds.md, the production lock). Then
# only by promotion: .github/workflows/apply.yml's gcp-tools job, from
# platform-foundation's protected gcp-tools environment (a named approver), acting as gh-production,
# once the same release has passed its staging run (docs/staging-runs.md) and its rehearsal against
# a copy of this database (.github/workflows/rehearsal.yml). The first apply is by hand, like
# staging's, for the GitHub Apps' key import (docs/gcp-staging.md).

terraform {
  required_version = ">= 1.10"
  backend "gcs" {}
  required_providers {
    google     = { source = "hashicorp/google", version = "~> 7.0" }
    helm       = { source = "hashicorp/helm", version = "~> 3.0" }
    kubernetes = { source = "hashicorp/kubernetes", version = "~> 2.38" }
  }
}

provider "google" {
  project        = var.project
  region         = var.region
  default_labels = { "valxel-managed-by" = "platform-foundation", "valxel-stack" = "gcp-tools" }
}

data "google_client_config" "me" {}

# Flux, which installs the tool's chart and what it runs on (docs/tools-clusters.md), reaches the
# cluster as the identity applying this stack; its address must be in admin_cidrs.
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

module "plane" {
  source      = "../../modules/gcp"
  project     = var.project
  region      = var.region
  name        = "valxel-tools"
  domain      = var.domain
  admin_cidrs = var.admin_cidrs
  labels      = { "valxel-environment" = "production" }

  # Production sizes, where staging trims (tofu/live/gcp-staging): regional (a system node in each
  # of three zones), Cloud SQL with a standby in another zone, deletion protection, archives kept
  # six years (the module's default), and always up: no var.mode here.
  mode                = "up"
  zonal               = false
  system_nodes        = 1
  database_ha         = true
  database_tier       = var.database_tier
  deletion_protection = true
  sandbox_max_nodes   = var.sandbox_max_nodes
  gitops              = true
  workspace_project   = var.workspace_project
  operator_emails     = var.operator_emails
}

# Flux syncs gitops/clusters/tools/gcp: the chart, at the images releases.yaml pins, with the values
# this plane decides and the installation's own (var.chart_values).
module "flux" {
  source              = "../../modules/flux"
  path                = "tools/gcp"
  cluster_vars        = merge(module.plane.gitops_vars, { acme_email = var.acme_email })
  chart_values        = module.plane.chart_values
  installation_values = var.chart_values
}
