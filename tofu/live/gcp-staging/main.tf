# The SDLC tool's internal staging plane on Google Cloud (agentic-sdlc ADR 0010; tracker CP-109): the
# tool on GKE, where a release proves itself before production (docs/staging-runs.md). Up for a
# release run only (scripts/staging.sh gcp up|down): between runs, by default, the cluster and the
# file share are destroyed and the database is stopped; the network, keys, archives, identities and
# DNS stay, so the next run is one apply and the database's logins carry over (var.mode).
#
# What outlives the plane in the sandbox projects (GitHub's trust, the nightly checks' resources,
# the billing export) is tofu/live/gcp-sandbox, applied once by hand.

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
  default_labels = { "valxel-managed-by" = "platform-foundation", "valxel-stack" = "gcp-staging" }
}

data "google_client_config" "me" {}

# Flux, which installs the proposed release (gitops/clusters/staging/gcp), reaches the cluster as the
# identity applying this stack (the release identity in the release pipeline); its address must be in
# admin_cidrs. With the plane down there's no cluster, and no Flux in the state (scripts/staging.sh).
provider "kubernetes" {
  host                   = try("https://${module.plane.cluster.endpoint}", null)
  cluster_ca_certificate = try(base64decode(module.plane.cluster.ca_certificate), null)
  token                  = data.google_client_config.me.access_token
}

provider "helm" {
  kubernetes = {
    host                   = try("https://${module.plane.cluster.endpoint}", null)
    cluster_ca_certificate = try(base64decode(module.plane.cluster.ca_certificate), null)
    token                  = data.google_client_config.me.access_token
  }
}

module "plane" {
  source            = "../../modules/gcp"
  project           = var.project
  region            = var.region
  name              = "valxel-staging"
  domain            = var.domain
  admin_cidrs       = var.admin_cidrs
  labels            = { "valxel-environment" = "staging" }
  mode              = var.mode
  sandbox_max_nodes = 2

  # Staging sizes (docs/staging-runs.md, cost): one zone, two system nodes, no HA, no deletion
  # protection. Archives keep test records for a day, not six years.
  zonal               = true
  system_nodes        = 2
  database_ha         = false
  deletion_protection = false
  retention_days      = 1

  # Flux installs the release (below), with the identities and the report bucket gitops makes, which
  # the corpus evals write to (gitops/apps/release-evals).
  gitops          = true
  operator_emails = var.operator_emails
}

# Flux syncs gitops/clusters/staging/gcp from the release branch: the proposed release, installed as
# the tools clusters install theirs (docs/staging-runs.md). Only while the plane has a cluster.
module "flux" {
  count               = var.mode == "down" ? 0 : 1
  source              = "../../modules/flux"
  path                = "staging/gcp"
  gitops_branch       = var.gitops_branch
  cluster_vars        = merge(module.plane.gitops_vars == null ? {} : module.plane.gitops_vars, { acme_email = var.acme_email })
  chart_values        = module.plane.chart_values
  installation_values = var.chart_values
}
