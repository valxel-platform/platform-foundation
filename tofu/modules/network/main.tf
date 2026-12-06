# One VPC per cluster: three zones, public subnets for load balancers only, private subnets for
# nodes, database subnets for RDS and ElastiCache (no route to the internet at all).

terraform {
  required_version = ">= 1.10"
  required_providers {
    aws = { source = "hashicorp/aws", version = "~> 6.0" }
  }
}

data "aws_availability_zones" "here" {
  state = "available"
}

locals {
  azs = slice(data.aws_availability_zones.here.names, 0, 3)
  # /16 split: private /19s (room for many pods with prefix delegation), public and database /24s.
  private  = [for i in range(3) : cidrsubnet(var.cidr, 3, i)]
  public   = [for i in range(3) : cidrsubnet(var.cidr, 8, 200 + i)]
  database = [for i in range(3) : cidrsubnet(var.cidr, 8, 210 + i)]
}

module "vpc" {
  source = "git::https://github.com/terraform-aws-modules/terraform-aws-vpc.git?ref=v6.7.3"

  name = var.name
  cidr = var.cidr
  azs  = local.azs

  private_subnets  = local.private
  public_subnets   = local.public
  database_subnets = local.database

  create_database_subnet_group       = true
  create_elasticache_subnet_group    = false # aws_elasticache_subnet_group.data below
  create_database_subnet_route_table = true  # no NAT route: databases never reach the internet

  # Cost: one NAT gateway for non-production, one per zone where a zone outage must not cut egress.
  enable_nat_gateway     = true
  single_nat_gateway     = !var.nat_per_zone
  one_nat_gateway_per_az = var.nat_per_zone

  enable_dns_hostnames = true
  enable_dns_support   = true

  enable_flow_log                      = true
  create_flow_log_cloudwatch_log_group = true
  # A customer's account gives the deploy role no IAM: its connect stack made the flow logs' role.
  create_flow_log_cloudwatch_iam_role             = var.flow_log_role_arn == ""
  flow_log_cloudwatch_iam_role_arn                = var.flow_log_role_arn
  flow_log_cloudwatch_log_group_retention_in_days = var.flow_log_retention_days
  flow_log_cloudwatch_log_group_kms_key_id        = var.kms_key_arn
  flow_log_max_aggregation_interval               = 600

  manage_default_security_group  = true
  default_security_group_ingress = []
  default_security_group_egress  = []

  public_subnet_tags = {
    "kubernetes.io/role/elb" = "1"
  }
  private_subnet_tags = {
    "kubernetes.io/role/internal-elb" = "1"
    "karpenter.sh/discovery"          = var.cluster_name # Karpenter launches nodes here
  }

  tags = var.tags
}

# S3 through a gateway endpoint: free, and image layers from ECR don't pay NAT charges.
module "endpoints" {
  source = "git::https://github.com/terraform-aws-modules/terraform-aws-vpc.git//modules/vpc-endpoints?ref=v6.7.3"

  vpc_id = module.vpc.vpc_id
  endpoints = merge(
    {
      s3 = {
        service         = "s3"
        service_type    = "Gateway"
        route_table_ids = concat(module.vpc.private_route_table_ids, module.vpc.database_route_table_ids)
        tags            = { Name = "${var.name}-s3" }
      }
    },
    # Interface endpoints cost about $7 a month each per zone: production only, for the services
    # nodes call most (images, credentials, secrets, logs).
    { for svc in(var.interface_endpoints ? ["ecr.api", "ecr.dkr", "sts", "secretsmanager", "logs", "kms"] : []) :
      replace(svc, ".", "_") => {
        service             = svc
        private_dns_enabled = true
        subnet_ids          = module.vpc.private_subnets
        security_group_ids  = [aws_security_group.endpoints.id]
        tags                = { Name = "${var.name}-${svc}" }
      }
    }
  )
  tags = var.tags
}

resource "aws_security_group" "endpoints" {
  name        = "${var.name}-endpoints"
  description = "HTTPS from inside the VPC to the AWS service endpoints"
  vpc_id      = module.vpc.vpc_id
  ingress {
    description = "HTTPS from the VPC"
    from_port   = 443
    to_port     = 443
    protocol    = "tcp"
    cidr_blocks = [var.cidr]
  }
  tags = var.tags
}

# Valkey (ElastiCache) from the catalog shares the database subnets: no route to the internet.
resource "aws_elasticache_subnet_group" "data" {
  name       = "${var.name}-cache"
  subnet_ids = module.vpc.database_subnets
  tags       = var.tags
}
