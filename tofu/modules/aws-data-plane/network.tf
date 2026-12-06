# One VPC per plane (modules/network): private subnets for nodes, public ones for load balancers
# only, database subnets with no route to the internet. One NAT gateway outside production, one per
# zone in it. The flow logs write with the connect stack's role.
module "network" {
  source              = "../network"
  name                = var.name
  cluster_name        = var.name
  cidr                = var.vpc_cidr
  nat_per_zone        = local.prod
  interface_endpoints = local.prod
  kms_key_arn         = aws_kms_key.keys["cluster"].arn
  flow_log_role_arn   = var.roles.flow_logs
  tags                = local.tags
}

# Data stores the catalog provisions (Postgres, Valkey) sit in this group: the cluster's nodes only.
resource "aws_security_group" "data" {
  name        = "valxel-${var.name}-data"
  description = "Catalog-provisioned databases and caches; cluster nodes only"
  vpc_id      = module.network.vpc_id
  tags        = merge(local.tags, { Name = "valxel-${var.name}-data" })
}

resource "aws_vpc_security_group_ingress_rule" "data" {
  for_each                     = { postgres = 5432, valkey = 6379 }
  security_group_id            = aws_security_group.data.id
  referenced_security_group_id = module.eks.node_security_group_id
  from_port                    = each.value
  to_port                      = each.value
  ip_protocol                  = "tcp"
  description                  = "${each.key} from the cluster"
  tags                         = local.tags
}
