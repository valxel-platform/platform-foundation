# The SDLC tool's internal staging plane on AWS (docs/staging-runs.md; tracker CP-133): the tools
# stack's plane at staging sizes in the staging account, where a release proves itself before the
# tools account (production). Up for a release run only (scripts/staging.sh aws up|down): between
# runs, by default, the cluster and the shared file system are removed and the databases stopped;
# the account baseline, network, databases, keys, archives and DNS stay (var.mode).
#
# The release identity is this account's valxel-foundation-apply role (the account baseline),
# which only platform-foundation's protected `staging` environment may assume. GitHub's trust for
# the nightly checks and the budget are tofu/live/aws-sandbox.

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
  # From your laptop, signed in to the management account: OrganizationAccountAccessRole in the
  # staging account (scripts/bootstrap-aws-sandbox.sh sets it). In CI, empty: the release role is
  # already in the staging account.
  dynamic "assume_role" {
    for_each = var.assume_role_arn == "" ? [] : [1]
    content {
      role_arn     = var.assume_role_arn
      session_name = "aws-staging"
    }
  }
  default_tags {
    tags = { "valxel:managed-by" = "platform-foundation", "valxel:stack" = "aws-staging" }
  }
}

# The disaster-recovery region (database backups are replicated there when dr_kms_key_arn is set).
provider "aws" {
  alias  = "dr"
  region = var.dr_region
  dynamic "assume_role" {
    for_each = var.assume_role_arn == "" ? [] : [1]
    content {
      role_arn     = var.assume_role_arn
      session_name = "aws-staging"
    }
  }
}

# Helm and Kubernetes reach the cluster this stack creates, with a short-lived EKS token.
provider "helm" {
  kubernetes = {
    host                   = module.env.cluster_endpoint
    cluster_ca_certificate = base64decode(module.env.cluster_ca)
    exec = {
      api_version = "client.authentication.k8s.io/v1beta1"
      command     = "aws"
      args        = concat(["eks", "get-token", "--cluster-name", "valxel-staging", "--region", var.region], var.assume_role_arn == "" ? [] : ["--role-arn", var.assume_role_arn])
    }
  }
}

provider "kubernetes" {
  host                   = module.env.cluster_endpoint
  cluster_ca_certificate = base64decode(module.env.cluster_ca)
  exec {
    api_version = "client.authentication.k8s.io/v1beta1"
    command     = "aws"
    args        = concat(["eks", "get-token", "--cluster-name", "valxel-staging", "--region", var.region], var.assume_role_arn == "" ? [] : ["--role-arn", var.assume_role_arn])
  }
}

module "env" {
  source = "../../modules/environment"
  providers = {
    aws    = aws
    aws.dr = aws.dr
  }
  env                   = "staging"
  github_subject_ref    = var.github_subject_ref
  mode                  = var.mode
  production            = false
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
  dr_kms_key_arn        = ""
  monthly_budget_usd    = var.monthly_budget_usd
  tool_signals_url      = var.tool_signals_url
  tool_role_arn         = var.tool_role_arn
  grafana_role_arn      = var.grafana_role_arn
  # The SDLC tool's artifacts, shared by its API and worker pods (the chart, gitops/apps/valxel).
  shared_files = true
  # No release rehearsal here (it copies production's database, tofu/live/aws-tools); its namespace and
  # pod identity run the corpus evals instead (gitops/apps/release-evals), writing to evals.tf's bucket.
  extra_pod_roles = merge(local.extra_pod_roles, module.trace_store.pod_roles, module.audit_archive.pod_roles, local.evals_pod_role)
  cluster_vars    = merge(var.cluster_vars, module.trace_store.cluster_vars, module.audit_archive.cluster_vars, module.checkpoint_archive.cluster_vars, local.github_app_vars, { rehearsal_bucket = aws_s3_bucket.evals.bucket })
  # Flux syncs gitops/clusters/staging/aws from the release branch: staging installs the proposed release.
  gitops_branch   = var.gitops_branch
  operator_emails = var.operator_emails
}

# The delivery GitHub App's private key, as a sign-only KMS key the tool asks to sign its App JWTs:
# no process holds the key itself (docs/runbooks/github-app-key-in-kms.md). Created empty; the key
# material is imported by hand from GitHub's PEM, so it never passes through OpenTofu or its state.
resource "aws_kms_external_key" "github_app" {
  description             = "valxel-sdlc delivery GitHub App private key, staging (sign only)"
  key_spec                = "RSA_2048"
  key_usage               = "SIGN_VERIFY"
  deletion_window_in_days = 30
  tags                    = { purpose = "github-app-signing", app = "sdlc-tool" }
}

resource "aws_kms_alias" "github_app" {
  name          = "alias/valxel-staging-github-app"
  target_key_id = aws_kms_external_key.github_app.id
}

output "github_app_kms_key_arn" {
  value = aws_kms_external_key.github_app.arn
}

# Traces of agents' work: Langfuse's bucket, the agent-events log group and the pod roles of
# Langfuse and the OTel collector (gitops/apps/agent-observability).
module "trace_store" {
  source         = "../../modules/trace-store"
  name           = "valxel-staging"
  kms_key_arn    = module.env.platform_kms_key_arn
  content_days   = 3
  export_days    = 3
  structure_days = 7
}

# The archive of the platform's audit records (ss-audit-sink, the chart's audit sink, gitops/apps/valxel).
module "audit_archive" {
  source         = "../../modules/audit-archive"
  name           = "valxel-staging"
  kms_key_arn    = module.env.platform_kms_key_arn
  retention_days = 1 # test records, not six years
}

# Regulated lanes' checkpoint history, archived by the SDLC tool before it prunes it.
module "checkpoint_archive" {
  source         = "../../modules/checkpoint-archive"
  name           = "valxel-staging"
  kms_key_arn    = module.env.platform_kms_key_arn
  retention_days = 1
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

output "names" {
  description = "What scripts/staging.sh starts and stops."
  value = {
    cluster   = "valxel-staging"
    region    = var.region
    role      = var.assume_role_arn
    databases = [for name in keys(var.databases) : "valxel-staging-${name}"]
  }
}
