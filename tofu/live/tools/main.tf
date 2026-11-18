# The tools account (docs/bootstrap.md). Sizes and names are in terraform.tfvars.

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
    tags = { "valxel:managed-by" = "platform-foundation", "valxel:stack" = "tools" }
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
      args        = ["eks", "get-token", "--cluster-name", "valxel-platform", "--region", var.region]
    }
  }
}

provider "kubernetes" {
  host                   = module.env.cluster_endpoint
  cluster_ca_certificate = base64decode(module.env.cluster_ca)
  exec {
    api_version = "client.authentication.k8s.io/v1beta1"
    command     = "aws"
    args        = ["eks", "get-token", "--cluster-name", "valxel-platform", "--region", var.region]
  }
}

module "env" {
  source = "../../modules/environment"
  providers = {
    aws    = aws
    aws.dr = aws.dr
  }
  env                   = "tools"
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
  # The SDLC tool's artifacts, shared by its API and worker pods (gitops/apps/sdlc-tool).
  shared_files    = true
  extra_pod_roles = merge(local.extra_pod_roles, module.trace_store.pod_roles)
  cluster_vars    = merge(var.cluster_vars, module.trace_store.cluster_vars)
}

# Traces of agents' work: Langfuse's bucket, the agent-events log group and the pod roles of
# Langfuse and the OTel collector (gitops/apps/agent-observability).
module "trace_store" {
  source      = "../../modules/trace-store"
  name        = "valxel-platform"
  kms_key_arn = module.env.platform_kms_key_arn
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
