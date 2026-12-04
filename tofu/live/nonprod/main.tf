# The nonprod account (docs/bootstrap.md). Sizes and names are in terraform.tfvars.

terraform {
  required_version = ">= 1.10"
  backend "s3" {}
  required_providers {
    aws        = { source = "hashicorp/aws", version = "~> 6.0" }
    helm       = { source = "hashicorp/helm", version = "~> 3.0" }
    kubernetes = { source = "hashicorp/kubernetes", version = "~> 2.38" }
  }
}

provider "aws" {
  region = var.region
  default_tags {
    tags = { "valxel:managed-by" = "platform-foundation", "valxel:stack" = "nonprod" }
  }
}

# The disaster-recovery region (database backups are replicated there when dr_kms_key_arn is set).
provider "aws" {
  alias  = "dr"
  region = var.dr_region
}

# Helm and Kubernetes reach the cluster this stack creates, with a short-lived EKS token.
provider "helm" {
  kubernetes = {
    host                   = module.env.cluster_endpoint
    cluster_ca_certificate = base64decode(module.env.cluster_ca)
    exec = {
      api_version = "client.authentication.k8s.io/v1beta1"
      command     = "aws"
      args        = ["eks", "get-token", "--cluster-name", "valxel-nonprod", "--region", var.region]
    }
  }
}

provider "kubernetes" {
  host                   = module.env.cluster_endpoint
  cluster_ca_certificate = base64decode(module.env.cluster_ca)
  exec {
    api_version = "client.authentication.k8s.io/v1beta1"
    command     = "aws"
    args        = ["eks", "get-token", "--cluster-name", "valxel-nonprod", "--region", var.region]
  }
}

module "env" {
  source = "../../modules/environment"
  providers = {
    aws    = aws
    aws.dr = aws.dr
  }
  env                   = "nonprod"
  production            = var.production
  data_plane            = var.data_plane
  data_class            = var.data_class
  products              = var.products
  domain                = var.domain
  vpc_cidr              = var.vpc_cidr
  kubernetes_version    = var.kubernetes_version
  api_allowed_cidrs     = var.api_allowed_cidrs
  admin_role_arns       = var.admin_role_arns
  system_instance_types = var.system_instance_types
  system_nodes          = var.system_nodes
  databases             = var.databases
  dr_kms_key_arn        = var.dr_kms_key_arn
  monthly_budget_usd    = var.monthly_budget_usd
  tool_signals_url      = var.tool_signals_url
  tool_role_arn         = var.tool_role_arn
  grafana_role_arn      = var.grafana_role_arn
  extra_pod_roles       = local.extra_pod_roles
  cluster_vars          = var.cluster_vars
}

# MLflow's database, bucket and identity now come from the platform catalog, as on every cloud
# (gitops/apps/mlflow, docs/mlflow.md). Its old bucket and pod role stay in the account, no longer
# managed here: empty and delete the bucket <name>-mlflow-<account> and the role by hand.
removed {
  from = module.mlflow
  lifecycle {
    destroy = false
  }
}

output "cluster_name" {
  value = module.env.cluster_name
}

output "zone_name_servers" {
  value = module.env.zone_name_servers
}

output "pod_role_arns" {
  value = module.env.pod_role_arns
}

output "tool_inventory_role_arn" {
  value = module.env.tool_inventory_role_arn
}

output "budget_topic_arn" {
  value = module.env.budget_topic_arn
}
