# One account's runtime: its baseline, a VPC, an EKS cluster synced by Flux, and the platform
# databases its shared services need. The live stacks (tools, nonprod, prod) are this with
# different sizes.

terraform {
  required_version = ">= 1.10"
  required_providers {
    aws        = { source = "hashicorp/aws", version = "~> 6.0", configuration_aliases = [aws.dr] }
    helm       = { source = "hashicorp/helm", version = "~> 3.0" }
    kubernetes = { source = "hashicorp/kubernetes", version = "~> 2.38" }
  }
}

locals {
  cluster = "valxel-${var.env}"
  tags    = { "valxel:env" = var.env, "valxel:data-class" = var.data_class }
  # var.mode (staging's lifecycle, docs/staging-runs.md): down removes the cluster and the shared
  # file system; idle keeps the cluster with no system nodes. The baseline, network, databases
  # (stopped by scripts/staging.sh) and keys stay. tools, nonprod and prod are always up.
  run          = var.mode == "down" ? 0 : 1
  system_nodes = var.mode == "idle" ? 0 : var.system_nodes
  shared_files = var.shared_files && var.mode != "down"
}

# The cluster became optional (var.mode): the always-up stacks keep the one they have.
moved {
  from = module.cluster
  to   = module.cluster[0]
}

module "baseline" {
  source             = "../account-baseline"
  env                = var.env
  data_class         = var.data_class
  products           = var.products
  zone_name          = var.domain
  monthly_budget_usd = var.monthly_budget_usd
  tool_signals_url   = var.tool_signals_url
  tool_role_arn      = var.tool_role_arn
  grafana_role_arn   = var.grafana_role_arn
  # Which runs may apply here (fix 1): the GitHub environment, and the subject format (D1).
  github_environment = var.github_environment
  github_subject_ref = var.github_subject_ref
}

module "network" {
  source              = "../network"
  name                = local.cluster
  cluster_name        = local.cluster
  cidr                = var.vpc_cidr
  nat_per_zone        = var.production
  interface_endpoints = var.production
  kms_key_arn         = module.baseline.platform_kms_key_arn
  tags                = local.tags
}

module "cluster" {
  count                 = local.run
  source                = "../cluster"
  name                  = local.cluster
  env                   = var.env
  kubernetes_version    = var.kubernetes_version
  vpc_id                = module.network.vpc_id
  vpc_cidr              = module.network.vpc_cidr
  private_subnets       = module.network.private_subnets
  database_subnet_group = module.network.database_subnet_group
  api_allowed_cidrs     = var.api_allowed_cidrs
  admin_role_arns       = merge(var.admin_role_arns, { ci = module.baseline.ci_role_arns["apply"] })
  kms_key_arn           = module.baseline.platform_kms_key_arn
  deletion_protection   = var.production
  system_instance_types = var.system_instance_types
  system_nodes          = local.system_nodes
  zone_id               = module.baseline.zone_id
  domain                = var.domain
  crossplane            = var.data_plane
  extra_pod_roles       = var.extra_pod_roles
  efs_csi_driver        = local.shared_files
  log_namespaces        = local.platform_log_namespaces
  gitops_cluster_dir    = contains(["tools", "staging"], var.env) ? "${var.env}/aws" : var.env # tools and staging: a folder per cloud
  gitops_branch         = var.gitops_branch
  cluster_vars = merge({
    # Karpenter: production stays on-demand; the other clusters run spot first.
    capacity_types                            = var.production ? "[\"on-demand\"]" : "[\"spot\", \"on-demand\"]"
    node_cpu_limit                            = tostring(var.node_cpu_limit)
    cache_subnet_group                        = module.network.cache_subnet_group
    keycloak_instances                        = var.production ? "3" : "1"
    }, local.shared_files ? { shared_files_id = aws_efs_file_system.shared[0].id } : {}, var.cluster_vars, {
    for name, db in module.database : "db_${replace(name, "-", "_")}_host" => db.endpoint
    }, {
    for name, db in module.database : "db_${replace(name, "-", "_")}_secret" => db.master_secret_arn
  })
  tags = local.tags
}

# The platform components' heartbeats (docs/heartbeats.md): an alarm per component, to the
# operator. This module builds the tools clusters (tools, staging); their platform namespaces'
# container logs reach CloudWatch through the CloudWatch add-on (log_namespaces above).
locals {
  platform_log_namespaces = ["valxel-watchdog", "grafana", "agent-observability", "langfuse"]
}

module "heartbeats" {
  count           = local.run
  source          = "../heartbeats-aws"
  name            = local.cluster
  overlay         = "tools"
  log_group       = "/aws/containerinsights/${local.cluster}/application"
  retention_days  = var.production ? 90 : 30
  kms_key_arn     = module.baseline.platform_kms_key_arn
  operator_emails = var.operator_emails
  tags            = local.tags
}

# Platform databases (Keycloak, the SDLC tool). Products' databases come from the catalog.
module "database" {
  source   = "../database"
  for_each = var.databases
  providers = {
    aws    = aws
    aws.dr = aws.dr
  }
  name           = "valxel-${var.env}-${each.key}"
  database       = each.value.database
  instance_class = each.value.instance_class
  multi_az       = var.production
  backup_days    = var.production ? 14 : 7
  vpc_id         = module.network.vpc_id
  subnet_group   = module.network.database_subnet_group
  # One output, not the whole module: the cluster's settings include the databases' endpoints.
  client_security_group_ids = compact([try(module.cluster[0].node_security_group_id, "")])
  kms_key_arn               = module.baseline.platform_kms_key_arn
  dr_kms_key_arn            = var.dr_kms_key_arn
  alarm_actions             = local.run == 1 ? [module.heartbeats[0].topic_arn] : []
  tags                      = local.tags
}

# ---------------------------------------------------------------- shared files (shared_files)

# A file system the cluster's pods mount read-write from any node (gitops/platform/storage: the
# efs StorageClass): the SDLC tool's artifacts, which its API and worker pods share. Encrypted with
# the platform key, backed up daily by AWS Backup, reachable over NFS from the cluster's nodes only.
resource "aws_efs_file_system" "shared" {
  count            = local.shared_files ? 1 : 0
  creation_token   = "${local.cluster}-shared"
  encrypted        = true
  kms_key_id       = module.baseline.platform_kms_key_arn
  performance_mode = "generalPurpose"
  throughput_mode  = "elastic"
  lifecycle_policy {
    transition_to_ia = "AFTER_30_DAYS"
  }
  lifecycle_policy {
    transition_to_primary_storage_class = "AFTER_1_ACCESS"
  }
  tags = merge(local.tags, { Name = "${local.cluster}-shared" })
}

resource "aws_efs_backup_policy" "shared" {
  count          = local.shared_files ? 1 : 0
  file_system_id = aws_efs_file_system.shared[0].id
  backup_policy {
    status = "ENABLED"
  }
}

# Only TLS, and only through an access point: nobody mounts the root of the file system.
resource "aws_efs_file_system_policy" "shared" {
  count          = local.shared_files ? 1 : 0
  file_system_id = aws_efs_file_system.shared[0].id
  policy = jsonencode({ Version = "2012-10-17", Statement = [
    { Sid = "TlsOnly", Effect = "Deny", Principal = { AWS = "*" }, Action = "*",
    Resource = aws_efs_file_system.shared[0].arn, Condition = { Bool = { "aws:SecureTransport" = "false" } } },
    { Sid      = "AccessPointsOnly", Effect = "Deny", Principal = { AWS = "*" }, Action = "elasticfilesystem:ClientMount",
      Resource = aws_efs_file_system.shared[0].arn,
    Condition = { Bool = { "elasticfilesystem:AccessedViaMountTarget" = "true" }, Null = { "elasticfilesystem:AccessPointArn" = "true" } } },
    { Sid      = "ClusterNodes", Effect = "Allow", Principal = { AWS = "*" },
      Action   = ["elasticfilesystem:ClientMount", "elasticfilesystem:ClientWrite", "elasticfilesystem:ClientRootAccess"],
      Resource = aws_efs_file_system.shared[0].arn,
    Condition = { Bool = { "elasticfilesystem:AccessedViaMountTarget" = "true" } } },
  ] })
}

resource "aws_security_group" "shared_files" {
  count       = local.shared_files ? 1 : 0
  name        = "${local.cluster}-shared-files"
  description = "The shared file system: NFS from the cluster's nodes only"
  vpc_id      = module.network.vpc_id
  tags        = merge(local.tags, { Name = "${local.cluster}-shared-files" })
}

resource "aws_vpc_security_group_ingress_rule" "shared_files" {
  count                        = local.shared_files ? 1 : 0
  security_group_id            = aws_security_group.shared_files[0].id
  referenced_security_group_id = module.cluster[0].node_security_group_id
  from_port                    = 2049
  to_port                      = 2049
  ip_protocol                  = "tcp"
  description                  = "NFS from the cluster"
}

resource "aws_efs_mount_target" "shared" {
  count           = local.shared_files ? length(module.network.private_subnets) : 0
  file_system_id  = aws_efs_file_system.shared[0].id
  subnet_id       = module.network.private_subnets[count.index]
  security_groups = [aws_security_group.shared_files[0].id]
}
