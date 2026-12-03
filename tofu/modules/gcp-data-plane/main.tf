# A product's data plane on Google Cloud: one GKE cluster in one environment project, where the
# product's components run and the catalog builds their managed services (agentic-sdlc
# environments.py: <pid>-nonprod, <pid>-prod). The SDLC tool applies it at the product gate through
# the deploy service account the customer's connect template made (deploy/gcp-connect), with a
# 15-minute token: constitution VX-20. It never holds a key to the project.
#
#   network.tf   a VPC with pod and service ranges, Cloud NAT, private service access (Cloud SQL)
#   gke.tf       a regional GKE Standard cluster: Dataplane V2, Workload Identity, private nodes
#   keys.tf      Cloud KMS: the cluster's secrets key and the product's key (every catalog service
#                encrypts with it, CMEK), each usable only by the service agents that need it
#   identity.tf  Workload Identity bindings for the platform's service accounts, which the connect
#                template made with their roles: Crossplane, db-logins, cert-manager, External Secrets
#   secrets.tf   what OpenChoreo's observability plane and MLflow's sign-in present (Secret Manager)
#   dns.tf       the plane's public zone (<component>.apps.<domain>), delegated by the customer
#   flux.tf      Flux, the cluster-vars it substitutes, and the sync to gitops/clusters/product-plane
#
# What runs on the cluster (Crossplane and the catalog, the db-logins controller, OpenChoreo's data
# plane agent) comes from Git through Flux, the same on every cloud.

terraform {
  required_version = ">= 1.10"
  required_providers {
    google     = { source = "hashicorp/google", version = "~> 7.0" }
    helm       = { source = "hashicorp/helm", version = "~> 3.0" }
    kubernetes = { source = "hashicorp/kubernetes", version = "~> 2.38" }
    random     = { source = "hashicorp/random", version = "~> 3.6" }
  }
}

locals {
  labels = merge(var.labels, {
    "valxel-managed-by" = "platform-foundation", "valxel-plane" = var.name, "valxel-product" = var.product,
    "valxel-env"        = var.env
  })
}

data "google_project" "this" {
  project_id = var.project
}

# The connect template turns these on with the rest; listed here too so a project connected before
# data planes existed gets them on the first apply (the deploy account may use them, not enable them:
# a missing one fails the plan, saying which).
data "google_project_service" "required" {
  for_each = toset([
    "compute.googleapis.com", "container.googleapis.com", "sqladmin.googleapis.com",
    "servicenetworking.googleapis.com", "cloudkms.googleapis.com", "dns.googleapis.com",
    "binaryauthorization.googleapis.com",
  ])
  project = var.project
  service = each.value
}

check "apis_enabled" {
  assert {
    condition     = alltrue([for s in data.google_project_service.required : s.state == "ENABLED"])
    error_message = "Turn on ${join(", ", [for k, s in data.google_project_service.required : k if s.state != "ENABLED"])} in ${var.project}: run the connect template again (deploy/gcp-connect)."
  }
}
