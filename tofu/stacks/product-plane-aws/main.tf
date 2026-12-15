# One workspace data plane on AWS, as the SDLC tool applies it at the product gate (agentic-sdlc
# dataplanes.py). The tool writes terraform.tfvars.json from the product's runtime.cloud and the
# account's connection, and runs images/plane-builder:
#
#   tofu init -backend-config="bucket=<connection's state bucket>" -backend-config="key=<plane>.tfstate" \
#             -backend-config='assume_role={role_arn="<deploy role>",external_id="<workspace's>"}'
#   tofu apply -var-file=terraform.tfvars.json
#
# as the tool's own role, assuming the account's deploy role with the workspace's external ID: the
# state lives in the customer's own account, in the bucket the connect stack made. To run it by hand,
# sign in as someone who may assume the deploy role and pass the same.

terraform {
  required_version = ">= 1.10"
  backend "s3" {}
  required_providers {
    aws        = { source = "hashicorp/aws", version = "~> 6.0" }
    helm       = { source = "hashicorp/helm", version = "~> 3.0" }
    kubernetes = { source = "hashicorp/kubernetes", version = "~> 2.38" }
    random     = { source = "hashicorp/random", version = "~> 3.6" }
  }
}

provider "aws" {
  region = var.region
  assume_role {
    role_arn     = var.roles.deploy
    external_id  = var.external_id
    session_name = "valxel-plane-${var.name}"
  }
  default_tags {
    tags = { "valxel:workspace" = var.workspace }
  }
}

# A short-lived token for the cluster's API, as the deploy role (an EKS access entry, admin).
data "aws_eks_cluster_auth" "plane" {
  name = module.plane.cluster.name
}

provider "kubernetes" {
  host                   = module.plane.cluster.endpoint
  cluster_ca_certificate = base64decode(module.plane.cluster.ca_certificate)
  token                  = data.aws_eks_cluster_auth.plane.token
}

provider "helm" {
  kubernetes = {
    host                   = module.plane.cluster.endpoint
    cluster_ca_certificate = base64decode(module.plane.cluster.ca_certificate)
    token                  = data.aws_eks_cluster_auth.plane.token
  }
}

module "plane" {
  source                = "../../modules/aws-data-plane"
  name                  = var.name
  workspace             = var.workspace
  product               = var.product
  env                   = var.env
  domain                = var.domain
  control_plane_domain  = var.control_plane_domain
  vpc_cidr              = var.vpc_cidr
  roles                 = var.roles
  workload_boundary_arn = var.workload_boundary_arn
  nodes                 = var.nodes
  admin_cidrs           = var.admin_cidrs
  acme_email            = var.acme_email
  cluster_vars          = var.cluster_vars
  gitops_branch         = var.gitops_branch

  observer_client_secret      = var.observer_client_secret
  mlflow_signin_client_secret = var.mlflow_signin_client_secret
  operator_emails             = var.operator_emails
}

output "plane" {
  value = module.plane.plane
}
