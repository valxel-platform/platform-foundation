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
  cluster = "vrixel-${var.env}"
  tags    = { "vrixel:env" = var.env, "vrixel:data-class" = var.data_class }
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
  system_nodes          = var.system_nodes
  zone_id               = module.baseline.zone_id
  domain                = var.domain
  crossplane            = var.data_plane
  extra_pod_roles       = var.extra_pod_roles
  gitops_cluster_dir    = var.env
  cluster_vars = merge({
    # Karpenter: production stays on-demand; the other clusters run spot first.
    capacity_types     = var.production ? "[\"on-demand\"]" : "[\"spot\", \"on-demand\"]"
    node_cpu_limit     = tostring(var.node_cpu_limit)
    cache_subnet_group = module.network.cache_subnet_group
    keycloak_instances = var.production ? "3" : "1"
    }, var.cluster_vars, {
    for name, db in module.database : "db_${replace(name, "-", "_")}_host" => db.endpoint
    }, {
    for name, db in module.database : "db_${replace(name, "-", "_")}_secret" => db.master_secret_arn
  })
  tags = local.tags
}

# Platform databases (Keycloak, the SDLC tool). Products' databases come from the catalog.
module "database" {
  source   = "../database"
  for_each = var.databases
  providers = {
    aws    = aws
    aws.dr = aws.dr
  }
  name                      = "vrixel-${var.env}-${each.key}"
  database                  = each.value.database
  instance_class            = each.value.instance_class
  multi_az                  = var.production
  backup_days               = var.production ? 14 : 7
  vpc_id                    = module.network.vpc_id
  subnet_group              = module.network.database_subnet_group
  client_security_group_ids = [module.cluster.node_security_group_id]
  kms_key_arn               = module.baseline.platform_kms_key_arn
  dr_kms_key_arn            = var.dr_kms_key_arn
  tags                      = local.tags
}
