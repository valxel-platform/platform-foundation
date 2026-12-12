# EKS, as modules/cluster builds Valxel's own, but in the customer's account: no IAM made here. The
# cluster's and nodes' roles are the connect stack's; there's no IRSA provider (Pod Identity only);
# nodes come from a managed node group rather than Karpenter (whose controller would need its own
# IAM to launch instances).
module "eks" {
  source = "git::https://github.com/terraform-aws-modules/terraform-aws-eks.git?ref=v21.29.0"

  name               = var.name
  kubernetes_version = var.kubernetes_version

  vpc_id                   = module.network.vpc_id
  subnet_ids               = module.network.private_subnets
  control_plane_subnet_ids = module.network.private_subnets

  # The API answers only on the VPC and from the admin addresses (the tool's egress, the customer's).
  endpoint_private_access      = true
  endpoint_public_access       = length(var.admin_cidrs) > 0
  endpoint_public_access_cidrs = values(var.admin_cidrs)

  create_iam_role = false
  iam_role_arn    = var.roles.cluster
  enable_irsa     = false

  create_kms_key                         = false
  encryption_config                      = { provider_key_arn = aws_kms_key.keys["cluster"].arn, resources = ["secrets"] }
  enabled_log_types                      = ["api", "audit", "authenticator"]
  cloudwatch_log_group_retention_in_days = local.prod ? 365 : 30
  cloudwatch_log_group_kms_key_id        = aws_kms_key.keys["cluster"].arn

  deletion_protection = local.prod
  upgrade_policy      = { support_type = "STANDARD" } # never drift into paid extended support

  # Access through entries only; the creator keeps no admin. The deploy role is admin, so the tool
  # can read the agents' CAs to register the plane (dataplanes.read_agent_ca).
  authentication_mode                      = "API"
  enable_cluster_creator_admin_permissions = false
  access_entries = { for name, arn in merge({ deploy = var.roles.deploy }, var.admin_role_arns) : name => {
    principal_arn = arn
    policy_associations = {
      admin = {
        policy_arn   = "arn:aws:eks::aws:cluster-access-policy/AmazonEKSClusterAdminPolicy"
        access_scope = { type = "cluster" }
      }
    }
  } }

  addons = {
    vpc-cni = {
      before_compute = true
      configuration_values = jsonencode({
        env = { ENABLE_PREFIX_DELEGATION = "true", WARM_PREFIX_TARGET = "1" }
      })
    }
    eks-pod-identity-agent = { before_compute = true }
    kube-proxy             = {}
    coredns                = {}
    aws-ebs-csi-driver = {
      pod_identity_association = [{ role_arn = var.roles.ebs_csi, service_account = "ebs-csi-controller-sa" }]
    }
  }

  eks_managed_node_groups = {
    workloads = {
      create_iam_role = false
      iam_role_arn    = var.roles.nodes
      ami_type        = "AL2023_x86_64_STANDARD"
      instance_types  = var.nodes.instance_types
      capacity_type   = var.nodes.spot ? "SPOT" : "ON_DEMAND"
      min_size        = var.nodes.min
      max_size        = var.nodes.max
      desired_size    = var.nodes.min
      labels          = { "valxel.dev/pool" = "workloads" }
      # Pods use Pod Identity, never the node's role through instance metadata.
      metadata_options = {
        http_endpoint               = "enabled"
        http_tokens                 = "required"
        http_put_response_hop_limit = 1
      }
      block_device_mappings = {
        xvda = {
          device_name = "/dev/xvda"
          ebs = {
            volume_size = 50
            volume_type = "gp3"
            # EBS's own key: Auto Scaling, which launches the nodes, can't use a key this apply
            # makes before its service-linked role exists.
            encrypted = true
          }
        }
      }
    }
  }

  tags = local.tags
}

# The platform's AWS callers, each through EKS Pod Identity to the connect stack's role for its job.
locals {
  crossplane_providers = ["dynamodb", "kinesis", "sqs", "s3", "sns", "cloudwatch", "cloudwatchevents", "rds",
  "elasticache", "ec2", "kms", "iam", "eks", "route53"]
  observability_service_accounts = ["cloudwatch-agent", "logs-adapter-aws-cloudwatch", "cloudwatch-setup",
    "events-collector", "metrics-adapter-aws-cloudwatch", "metrics-aws-cloudwatch-retention",
  "metrics-opentelemetry-collector", "opentelemetry-collector", "tracing-adapter-aws-xray"]
  pod_identities = merge(
    { for p in local.crossplane_providers : "crossplane-${p}" => {
      namespace = "crossplane-system", service_account = "provider-aws-${p}", role = var.roles.crossplane
    } },
    { for sa in local.observability_service_accounts : "observability-${sa}" => {
      namespace = "openchoreo-observability-plane", service_account = sa, role = var.roles.observability
    } },
    {
      db-logins        = { namespace = "valxel-db-logins", service_account = "db-logins", role = var.roles.db_logins }
      cert-manager     = { namespace = "cert-manager", service_account = "cert-manager", role = var.roles.cert_manager }
      external-dns     = { namespace = "external-dns", service_account = "external-dns", role = var.roles.cert_manager }
      external-secrets = { namespace = "external-secrets", service_account = "external-secrets", role = var.roles.external_secrets }
      product-metrics  = { namespace = "observability", service_account = "otel-metrics", role = var.roles.telemetry }
    },
  )
}

resource "aws_eks_pod_identity_association" "platform" {
  for_each        = local.pod_identities
  cluster_name    = module.eks.cluster_name
  namespace       = each.value.namespace
  service_account = each.value.service_account
  role_arn        = each.value.role
  tags            = local.tags
}
