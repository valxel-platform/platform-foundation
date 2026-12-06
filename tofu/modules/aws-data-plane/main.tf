# A workspace's data plane on AWS: one EKS cluster in one environment account (non-production or
# production), shared by the workspace's products (agentic-sdlc dataplanes.py, D11). The SDLC tool
# applies it at the product gate as the account's deploy role, which the customer's connect stack
# made (agentic-sdlc deploy/customer-stack.yaml, full mode): constitution VX-20. The deploy role
# creates no IAM: every role here (the cluster's, the nodes', the platform's pods') is the connect
# stack's, passed in by ARN, as on Google Cloud and Azure.
#
#   keys.tf      KMS: the cluster's secrets key and the workspace's key (every catalog service
#                encrypts with it), usable by the account's own services only
#   network.tf   a VPC (modules/network): private nodes, database subnets with no route out
#   eks.tf       EKS with API authentication, encrypted secrets, audit logs, a managed node group
#                (spot outside production), and Pod Identity for every AWS caller
#   dns.tf       the plane's public zone (<component>.apps.<domain>), delegated by the customer
#   secrets.tf   what OpenChoreo's observability plane and MLflow's sign-in present (Secrets Manager)
#   flux.tf      Flux, the cluster-vars it substitutes, and the sync to gitops/clusters/product-plane
#
# What runs on the cluster (Crossplane and the catalog, the db-logins controller, OpenChoreo's data
# plane agent) comes from Git through Flux, the same on every cloud.

terraform {
  required_version = ">= 1.10"
  required_providers {
    aws        = { source = "hashicorp/aws", version = "~> 6.0" }
    helm       = { source = "hashicorp/helm", version = "~> 3.0" }
    kubernetes = { source = "hashicorp/kubernetes", version = "~> 2.38" }
    random     = { source = "hashicorp/random", version = "~> 3.6" }
  }
}

data "aws_caller_identity" "me" {}
data "aws_region" "here" {}

locals {
  account = data.aws_caller_identity.me.account_id
  region  = data.aws_region.here.region
  prod    = var.env == "prod"
  # Every resource carries the workspace: the deploy role may create and change only what does.
  tags = merge(var.tags, {
    "valxel:workspace" = var.workspace, "valxel:managed-by" = "platform-foundation", "valxel:plane" = var.name,
    "valxel:product"   = var.product, "valxel:env" = var.env
  })
}
