# An EKS cluster ready for OpenChoreo: encrypted secrets, audit logs, a small system node group,
# Karpenter for everything else, EKS Pod Identity for every AWS caller, and Flux pointed at this
# repo's gitops/clusters/<name>, which installs the rest (gitops/README.md).
#
# Networking: the AWS VPC CNI gives pods VPC addresses (prefix delegation for density); Cilium runs
# chained on top for OpenChoreo's network policies and Hubble metrics; Istio ambient adds mTLS and
# who-may-call-whom (valxel-platform/platform-security). Chaining keeps EKS's own networking, so nodes
# come up Ready before anything else is installed.

terraform {
  required_version = ">= 1.10"
  required_providers {
    aws        = { source = "hashicorp/aws", version = "~> 6.0" }
    helm       = { source = "hashicorp/helm", version = "~> 3.0" }
    kubernetes = { source = "hashicorp/kubernetes", version = "~> 2.38" }
  }
}

data "aws_caller_identity" "me" {}
data "aws_region" "here" {}

locals {
  account = data.aws_caller_identity.me.account_id
  region  = data.aws_region.here.region
  tags    = merge(var.tags, { "valxel:cluster" = var.name })
}

module "eks" {
  source = "git::https://github.com/terraform-aws-modules/terraform-aws-eks.git?ref=v21.29.0"

  name               = var.name
  kubernetes_version = var.kubernetes_version

  vpc_id                   = var.vpc_id
  subnet_ids               = var.private_subnets
  control_plane_subnet_ids = var.private_subnets

  endpoint_private_access      = true
  endpoint_public_access       = length(var.api_allowed_cidrs) > 0
  endpoint_public_access_cidrs = var.api_allowed_cidrs

  # Secrets encrypted with the account's platform key; audit and authenticator logs kept.
  create_kms_key                         = false
  encryption_config                      = { provider_key_arn = var.kms_key_arn, resources = ["secrets"] }
  enabled_log_types                      = ["api", "audit", "authenticator"]
  cloudwatch_log_group_retention_in_days = var.log_retention_days
  cloudwatch_log_group_kms_key_id        = var.kms_key_arn

  deletion_protection = var.deletion_protection
  upgrade_policy      = { support_type = "STANDARD" } # never drift into paid extended support

  # People and CI reach the cluster through access entries; nobody keeps the creator's admin.
  authentication_mode                      = "API"
  enable_cluster_creator_admin_permissions = false
  access_entries = { for name, arn in var.admin_role_arns : name => {
    principal_arn = arn
    policy_associations = {
      admin = {
        policy_arn   = "arn:aws:eks::aws:cluster-access-policy/AmazonEKSClusterAdminPolicy"
        access_scope = { type = "cluster" }
      }
    }
  } }

  addons = merge({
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
      pod_identity_association = [{
        role_arn        = aws_iam_role.pod["ebs-csi"].arn
        service_account = "ebs-csi-controller-sa"
      }]
    }
    }, var.efs_csi_driver ? {
    # Shared file systems (a cluster with shared_files: the environment module's EFS).
    aws-efs-csi-driver = {
      pod_identity_association = [{
        role_arn        = try(aws_iam_role.pod["efs-csi"].arn, "")
        service_account = "efs-csi-controller-sa"
      }]
    }
    } : {}, length(var.log_namespaces) > 0 ? {
    # Container logs of the listed namespaces to CloudWatch (/aws/containerinsights/<cluster>/application):
    # a cluster with no OpenChoreo observability plane to ship them, the tools cluster's heartbeats
    # among them (docs/heartbeats.md). The add-on also turns on Container Insights' metrics.
    amazon-cloudwatch-observability = {
      pod_identity_association = [{
        role_arn        = try(aws_iam_role.pod["cloudwatch-agent"].arn, "")
        service_account = "cloudwatch-agent"
      }]
      configuration_values = jsonencode({ containerLogs = { enabled = true, includeNamespaces = var.log_namespaces } })
    }
  } : {})

  # A small, steady pool for the platform's own controllers; Karpenter adds nodes for workloads.
  eks_managed_node_groups = {
    system = {
      ami_type       = "AL2023_x86_64_STANDARD"
      instance_types = var.system_instance_types
      min_size       = var.system_nodes
      max_size       = var.system_nodes + 1
      desired_size   = var.system_nodes
      labels         = { "valxel.dev/pool" = "system" }
      # Nodes keep instance metadata to themselves: pods use Pod Identity, not the node's role.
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
            encrypted   = true
            kms_key_id  = var.kms_key_arn
          }
        }
      }
    }
  }

  node_security_group_tags = { "karpenter.sh/discovery" = var.name }
  tags                     = local.tags
}

# ---------------------------------------------------------------- Karpenter

module "karpenter" {
  source = "git::https://github.com/terraform-aws-modules/terraform-aws-eks.git//modules/karpenter?ref=v21.29.0"

  cluster_name                    = module.eks.cluster_name
  namespace                       = "kube-system"
  create_pod_identity_association = true
  node_iam_role_additional_policies = {
    ssm = "arn:aws:iam::aws:policy/AmazonSSMManagedInstanceCore" # Session Manager instead of SSH
  }
  tags = local.tags
}

# ---------------------------------------------------------------- the platform's AWS callers (EKS Pod Identity)

data "aws_iam_policy_document" "pod_trust" {
  statement {
    actions = ["sts:AssumeRole", "sts:TagSession"]
    principals {
      type        = "Service"
      identifiers = ["pods.eks.amazonaws.com"]
    }
  }
}

locals {
  # name -> namespace, service account, AWS managed policies and an inline policy (JSON or "").
  pod_roles = merge(
    {
      "ebs-csi" = {
        namespace = "kube-system", service_account = "ebs-csi-controller-sa"
        managed   = ["arn:aws:iam::aws:policy/service-role/AmazonEBSCSIDriverPolicy"], inline = ""
      }
      # External Secrets reads only this cluster's secrets in Secrets Manager.
      "external-secrets" = {
        namespace = "external-secrets", service_account = "external-secrets", managed = []
        inline = jsonencode({ Version = "2012-10-17", Statement = [
          { Effect = "Allow", Action = ["secretsmanager:GetSecretValue", "secretsmanager:DescribeSecret", "secretsmanager:ListSecretVersionIds"],
          Resource = "arn:aws:secretsmanager:${local.region}:${local.account}:secret:valxel/${var.name}/*" },
          { Effect = "Allow", Action = ["secretsmanager:GetSecretValue", "secretsmanager:DescribeSecret"],
          Resource = "arn:aws:secretsmanager:${local.region}:${local.account}:secret:rds!*" },
          { Effect = "Allow", Action = ["kms:Decrypt"], Resource = var.kms_key_arn },
        ] })
      }
      # external-dns and cert-manager (DNS-01) change records in this account's zone only.
      "external-dns" = {
        namespace = "external-dns", service_account = "external-dns", managed = []
        inline    = local.route53_policy
      }
      "cert-manager" = {
        namespace = "cert-manager", service_account = "cert-manager", managed = []
        inline    = local.route53_policy
      }
      # OpenChoreo's AWS observability modules (logs and metrics in CloudWatch, traces in X-Ray):
      # one role for their service accounts (aws_eks_pod_identity_association.observability).
      "openchoreo-observability" = {
        namespace = "openchoreo-observability-plane", service_account = "cloudwatch-agent"
        managed   = ["arn:aws:iam::aws:policy/CloudWatchAgentServerPolicy", "arn:aws:iam::aws:policy/AWSXrayWriteOnlyAccess"]
        inline = jsonencode({ Version = "2012-10-17", Statement = [{ Effect = "Allow", Action = [
          "logs:CreateLogGroup", "logs:PutRetentionPolicy", "logs:StartQuery", "logs:StopQuery", "logs:GetQueryResults",
          "logs:FilterLogEvents", "logs:GetLogEvents", "logs:DescribeLogGroups", "logs:DescribeLogStreams",
          "logs:PutMetricFilter", "logs:DescribeMetricFilters", "logs:DeleteMetricFilter",
          "cloudwatch:GetMetricData", "cloudwatch:ListMetrics", "cloudwatch:PutMetricAlarm", "cloudwatch:DeleteAlarms", "cloudwatch:DescribeAlarms",
          "events:PutRule", "events:PutTargets", "events:DeleteRule", "events:RemoveTargets", "events:DescribeRule",
          "xray:GetTraceSummaries", "xray:BatchGetTraces", "xray:GetTraceGraph",
        ], Resource = "*" }] })
      }
      # Products' own metrics, scraped by gitops/apps/product-telemetry's per-node collector and
      # sent to CloudWatch's OTLP endpoint (OpenTelemetry metrics, queried with PromQL).
      "product-metrics" = {
        namespace = "observability", service_account = "otel-metrics", managed = []
        inline = jsonencode({ Version = "2012-10-17", Statement = [{
          Effect = "Allow", Action = ["cloudwatch:PutMetricData"], Resource = "*"
        }] })
      }
    },
    var.efs_csi_driver ? { "efs-csi" = {
      namespace = "kube-system", service_account = "efs-csi-controller-sa"
      managed   = ["arn:aws:iam::aws:policy/service-role/AmazonEFSCSIDriverPolicy"], inline = ""
    } } : {},
    length(var.log_namespaces) > 0 ? { "cloudwatch-agent" = {
      namespace = "amazon-cloudwatch", service_account = "cloudwatch-agent"
      managed   = ["arn:aws:iam::aws:policy/CloudWatchAgentServerPolicy"], inline = ""
    } } : {},
    var.crossplane ? local.crossplane_roles : {},
    var.crossplane ? { "db-logins" = {
      # The db-logins controller (platform-resources controllers/db-logins): signs in to the catalog's
      # RDS databases as its own role with IAM tokens, and reads an instance's RDS-managed master
      # secret only the first time, to make that role. Nothing else.
      namespace = "valxel-db-logins", service_account = "db-logins", managed = []
      inline = jsonencode({ Version = "2012-10-17", Statement = [
        { Sid = "SignIn", Effect = "Allow", Action = "rds-db:connect",
        Resource = "arn:aws:rds-db:${local.region}:${local.account}:dbuser:*/valxel_db_logins" },
        { Sid = "Bootstrap", Effect = "Allow", Action = "secretsmanager:GetSecretValue",
        Resource = "arn:aws:secretsmanager:${local.region}:${local.account}:secret:rds!db-*" },
        { Sid = "BootstrapKey", Effect = "Allow", Action = "kms:Decrypt", Resource = var.kms_key_arn,
        Condition = { StringEquals = { "kms:ViaService" = "secretsmanager.${local.region}.amazonaws.com" } } },
      ] })
    } } : {},
    var.extra_pod_roles,
  )

  route53_policy = var.zone_id == "" ? "" : jsonencode({ Version = "2012-10-17", Statement = [
    { Effect = "Allow", Action = ["route53:ChangeResourceRecordSets", "route53:ListResourceRecordSets", "route53:GetHostedZone"],
    Resource = "arn:aws:route53:::hostedzone/${var.zone_id}" },
    { Effect = "Allow", Action = ["route53:ListHostedZones", "route53:ListHostedZonesByName", "route53:GetChange"], Resource = "*" },
  ] })

  # Crossplane's AWS providers (valxel-platform/platform-resources aws/provider.yaml and OpenChoreo's
  # provisioner-crossplane): each manages one service in this account. The IAM provider may only
  # create roles under the workload permissions boundary, so nothing it makes can reach further.
  crossplane_services = {
    dynamodb         = ["arn:aws:iam::aws:policy/AmazonDynamoDBFullAccess"]
    kinesis          = ["arn:aws:iam::aws:policy/AmazonKinesisFullAccess"]
    sqs              = ["arn:aws:iam::aws:policy/AmazonSQSFullAccess"]
    s3               = ["arn:aws:iam::aws:policy/AmazonS3FullAccess"]
    sns              = ["arn:aws:iam::aws:policy/AmazonSNSFullAccess"]
    cloudwatch       = ["arn:aws:iam::aws:policy/CloudWatchFullAccessV2"]
    cloudwatchevents = ["arn:aws:iam::aws:policy/AmazonEventBridgeFullAccess"]
    rds              = ["arn:aws:iam::aws:policy/AmazonRDSFullAccess"]
    elasticache      = ["arn:aws:iam::aws:policy/AmazonElastiCacheFullAccess"]
    ec2              = ["arn:aws:iam::aws:policy/AmazonVPCFullAccess"]
    kms              = []
    iam              = []
    eks              = []
  }
  crossplane_inline = {
    kms = jsonencode({ Version = "2012-10-17", Statement = [{ Effect = "Allow", Action = ["kms:DescribeKey", "kms:ListAliases", "kms:CreateGrant", "kms:Decrypt", "kms:GenerateDataKey*"], Resource = "*" }] })
    iam = jsonencode({ Version = "2012-10-17", Statement = [
      { Sid = "CreateOnlyBounded", Effect = "Allow", Action = ["iam:CreateRole", "iam:PutRolePermissionsBoundary"], Resource = "arn:aws:iam::${local.account}:role/vx-*",
      Condition = { StringEquals = { "iam:PermissionsBoundary" = aws_iam_policy.workload_boundary.arn } } },
      { Sid = "ManageTheirOwn", Effect = "Allow", Action = ["iam:GetRole", "iam:DeleteRole", "iam:TagRole", "iam:UntagRole", "iam:UpdateRole", "iam:UpdateAssumeRolePolicy", "iam:ListRolePolicies", "iam:ListAttachedRolePolicies", "iam:GetRolePolicy", "iam:PutRolePolicy", "iam:DeleteRolePolicy", "iam:ListInstanceProfilesForRole"], Resource = "arn:aws:iam::${local.account}:role/vx-*" },
      { Sid = "PassToPods", Effect = "Allow", Action = "iam:PassRole", Resource = "arn:aws:iam::${local.account}:role/vx-*", Condition = { StringEquals = { "iam:PassedToService" = "pods.eks.amazonaws.com" } } },
      { Sid = "NoBoundaryEscape", Effect = "Deny", Action = ["iam:DeleteRolePermissionsBoundary", "iam:CreatePolicyVersion", "iam:DeletePolicy", "iam:SetDefaultPolicyVersion"], Resource = "*" },
    ] })
    eks = jsonencode({ Version = "2012-10-17", Statement = [{ Effect = "Allow", Action = ["eks:CreatePodIdentityAssociation", "eks:DeletePodIdentityAssociation", "eks:DescribePodIdentityAssociation", "eks:UpdatePodIdentityAssociation", "eks:ListPodIdentityAssociations", "eks:TagResource", "eks:UntagResource"], Resource = "*" }] })
  }
  crossplane_roles = { for svc, managed in local.crossplane_services : "crossplane-${svc}" => {
    namespace = "crossplane-system", service_account = "provider-aws-${svc}", managed = managed
    inline    = lookup(local.crossplane_inline, svc, "")
  } }
}

# What any role Crossplane creates for a product's component may ever do: its product's data
# services in this account, never IAM. Each role's own policy narrows it to its resources.
resource "aws_iam_policy" "workload_boundary" {
  name        = "valxel-${var.name}-workload-boundary"
  description = "Permissions boundary for component roles created by Crossplane"
  policy = jsonencode({ Version = "2012-10-17", Statement = [
    { Sid = "DataServices", Effect = "Allow", Action = ["dynamodb:*", "kinesis:*", "sqs:*", "s3:*", "sns:*", "kms:Decrypt", "kms:Encrypt", "kms:GenerateDataKey*", "kms:DescribeKey", "rds-db:connect", "elasticache:Connect"], Resource = "*",
    Condition = { StringEquals = { "aws:ResourceAccount" = local.account } } },
    { Sid = "NoIam", Effect = "Deny", Action = ["iam:*", "sts:AssumeRole", "organizations:*"], Resource = "*" },
  ] })
  tags = local.tags
}

resource "aws_iam_role" "pod" {
  for_each           = local.pod_roles
  name               = "valxel-${var.name}-${each.key}"
  assume_role_policy = data.aws_iam_policy_document.pod_trust.json
  tags               = local.tags
}

resource "aws_iam_role_policy_attachment" "pod" {
  for_each   = { for pair in flatten([for r, v in local.pod_roles : [for m in v.managed : { k = "${r}|${m}", role = r, arn = m }]]) : pair.k => pair }
  role       = aws_iam_role.pod[each.value.role].name
  policy_arn = each.value.arn
}

resource "aws_iam_role_policy" "pod" {
  for_each = { for r, v in local.pod_roles : r => v if v.inline != "" }
  name     = "inline"
  role     = aws_iam_role.pod[each.key].id
  policy   = each.value.inline
}

# The observability modules' other service accounts share the role.
resource "aws_eks_pod_identity_association" "observability" {
  for_each = toset([
    "logs-adapter-aws-cloudwatch", "cloudwatch-setup", "events-collector",
    "metrics-adapter-aws-cloudwatch", "metrics-aws-cloudwatch-retention", "metrics-opentelemetry-collector",
    "opentelemetry-collector", "tracing-adapter-aws-xray",
  ])
  cluster_name    = module.eks.cluster_name
  namespace       = "openchoreo-observability-plane"
  service_account = each.key
  role_arn        = aws_iam_role.pod["openchoreo-observability"].arn
  tags            = local.tags
}

resource "aws_eks_pod_identity_association" "pod" {
  for_each        = { for r, v in local.pod_roles : r => v if !contains(["ebs-csi", "efs-csi", "cloudwatch-agent"], r) } # the add-ons make their own
  cluster_name    = module.eks.cluster_name
  namespace       = each.value.namespace
  service_account = each.value.service_account
  role_arn        = aws_iam_role.pod[each.key].arn
  tags            = local.tags
}

# ---------------------------------------------------------------- Flux: everything else comes from Git

resource "helm_release" "flux" {
  name             = "flux2"
  namespace        = "flux-system"
  create_namespace = true
  repository       = "https://fluxcd-community.github.io/helm-charts"
  chart            = "flux2"
  version          = var.flux_chart_version
  values = [yamlencode({
    imageAutomationController = { create = false }
    imageReflectionController = { create = false }
    policies                  = { create = true }
  })]
  depends_on = [module.eks]
}

# What the manifests in gitops/ substitute (${cluster_name}, ${region}, ...): the only place
# account-specific values cross from OpenTofu into the cluster.
resource "kubernetes_config_map_v1" "cluster_vars" {
  metadata {
    name      = "cluster-vars"
    namespace = "flux-system"
  }
  data = merge({
    cloud_provider         = "aws" # EKS; manifests that differ by cloud choose by it (release-rehearsal)
    cluster_name           = module.eks.cluster_name
    cluster_endpoint       = module.eks.cluster_endpoint
    region                 = local.region
    account_id             = local.account
    env                    = var.env
    domain                 = var.domain
    zone_id                = var.zone_id
    kms_key_arn            = var.kms_key_arn
    vpc_id                 = var.vpc_id
    vpc_cidr               = var.vpc_cidr
    karpenter_queue        = module.karpenter.queue_name
    karpenter_node_role    = module.karpenter.node_iam_role_name
    workload_boundary_arn  = aws_iam_policy.workload_boundary.arn
    database_subnet_group  = var.database_subnet_group
    node_security_group_id = module.eks.node_security_group_id
    data_security_group_id = aws_security_group.data.id
    # How this cloud's secret store spells valxel/<cluster>/<app>/<name>: manifests every cloud
    # shares write ${secret_prefix}<app>${secret_sep}<name> (docs/tools-clusters.md).
    # The tools cluster's Grafana role, which customers' connect stacks may let read metrics.
    grafana_role_arn = try(aws_iam_role.pod["grafana"].arn, "")
    secret_prefix    = "valxel/${module.eks.cluster_name}/"
    secret_sep       = "/"
  }, var.cluster_vars)
  depends_on = [helm_release.flux]
}

resource "helm_release" "flux_sync" {
  name       = "platform" # the GitRepository and root Kustomization are named after it
  namespace  = "flux-system"
  repository = "https://fluxcd-community.github.io/helm-charts"
  chart      = "flux2-sync"
  version    = var.flux_sync_chart_version
  values = [yamlencode({
    gitRepository = {
      spec = {
        url      = var.gitops_repo_url
        ref      = { branch = var.gitops_branch }
        interval = "5m"
      }
    }
    kustomization = {
      spec = {
        path     = "./gitops/clusters/${var.gitops_cluster_dir}"
        prune    = true
        interval = "10m"
        postBuild = {
          substituteFrom = [{ kind = "ConfigMap", name = "cluster-vars" }]
        }
      }
    }
  })]
  depends_on = [kubernetes_config_map_v1.cluster_vars]
}

# Data stores the catalog provisions (Postgres and Valkey through provisioner-crossplane) sit in
# this group: reachable from the cluster's nodes only.
resource "aws_security_group" "data" {
  name        = "valxel-${var.name}-data"
  description = "Catalog-provisioned databases and caches; cluster nodes only"
  vpc_id      = var.vpc_id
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
}
