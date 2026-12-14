# What every account gets: encryption by default, no public storage, a key per product, a budget
# that tells the SDLC tool, a DNS zone, an image cache, and the role CI uses to plan and apply.

terraform {
  required_version = ">= 1.10"
  required_providers {
    aws = { source = "hashicorp/aws", version = "~> 6.0" }
  }
}

data "aws_caller_identity" "me" {}
data "aws_region" "here" {}

locals {
  account = data.aws_caller_identity.me.account_id
  tags    = { "valxel:env" = var.env, "valxel:data-class" = var.data_class, "valxel:product" = "platform" }
}

resource "aws_ebs_encryption_by_default" "on" {
  enabled = true
}

resource "aws_s3_account_public_access_block" "all" {
  block_public_acls       = true
  block_public_policy     = true
  ignore_public_acls      = true
  restrict_public_buckets = true
}

resource "aws_accessanalyzer_analyzer" "account" {
  analyzer_name = "valxel-${var.env}"
  type          = "ACCOUNT"
}

# ---------------------------------------------------------------- keys: the platform's, and one per product

resource "aws_kms_key" "platform" {
  description             = "valxel ${var.env}: the platform's own data (clusters, databases, logs)"
  enable_key_rotation     = true
  deletion_window_in_days = 30
  tags                    = local.tags
}

resource "aws_kms_alias" "platform" {
  name          = "alias/valxel-${var.env}-platform"
  target_key_id = aws_kms_key.platform.key_id
}

# platform-resources' Compositions encrypt each product's resources with `alias/valxel-<product>`.
resource "aws_kms_key" "product" {
  for_each                = toset(var.products)
  description             = "valxel ${var.env}: ${each.key}'s data"
  enable_key_rotation     = true
  deletion_window_in_days = 30
  # The account's IAM decides who uses it (the catalog's component roles, Crossplane's providers),
  # as with AWS's default key policy, stated here so it is reviewed rather than implied.
  policy = jsonencode({ Version = "2012-10-17", Statement = [{
    Sid       = "AccountIAM", Effect = "Allow", Action = "kms:*", Resource = "*",
    Principal = { AWS = "arn:aws:iam::${local.account}:root" }
  }] })
  tags = merge(local.tags, { "valxel:product" = each.key })
}

resource "aws_kms_alias" "product" {
  for_each      = aws_kms_key.product
  name          = "alias/valxel-${each.key}"
  target_key_id = each.value.key_id
}

# ---------------------------------------------------------------- DNS

# A delegated subdomain per account (e.g. nonprod.valxel.com). The parent zone delegates to its
# name servers (output `zone_name_servers`).
resource "aws_route53_zone" "env" {
  count = var.zone_name == "" ? 0 : 1
  name  = var.zone_name
  tags  = local.tags
}

# ---------------------------------------------------------------- image cache

# Pulls of public images go through ECR, so clusters don't hit upstream rate limits and images
# stay available when an upstream registry is down. Products' own images are built by
# OpenChoreo's workflow plane into ECR repositories it creates.
resource "aws_ecr_pull_through_cache_rule" "upstream" {
  for_each              = var.pull_through_registries
  ecr_repository_prefix = each.key
  upstream_registry_url = each.value
}

resource "aws_ecr_registry_scanning_configuration" "scan" {
  scan_type = "ENHANCED"
  rule {
    scan_frequency = "CONTINUOUS_SCAN"
    repository_filter {
      filter      = "*"
      filter_type = "WILDCARD"
    }
  }
}

# ---------------------------------------------------------------- budget -> the SDLC tool

resource "aws_sns_topic" "budget" {
  name              = "valxel-${var.env}-budget"
  kms_master_key_id = aws_kms_key.platform.arn
  tags              = local.tags
}

resource "aws_sns_topic_policy" "budget" {
  arn = aws_sns_topic.budget.arn
  policy = jsonencode({
    Version = "2012-10-17"
    Statement = [{
      Sid       = "Budgets"
      Effect    = "Allow"
      Principal = { Service = "budgets.amazonaws.com" }
      Action    = "SNS:Publish"
      Resource  = aws_sns_topic.budget.arn
      Condition = { StringEquals = { "aws:SourceAccount" = local.account } }
    }]
  })
}

# Budgets' SNS needs the key policy to let the service use the platform key.
resource "aws_kms_key_policy" "platform" {
  key_id = aws_kms_key.platform.id
  policy = jsonencode({
    Version = "2012-10-17"
    Statement = concat([
      {
        Sid       = "Account"
        Effect    = "Allow"
        Principal = { AWS = "arn:aws:iam::${local.account}:root" }
        Action    = "kms:*"
        Resource  = "*"
      },
      {
        Sid       = "BudgetsToSns"
        Effect    = "Allow"
        Principal = { Service = "budgets.amazonaws.com" }
        Action    = ["kms:GenerateDataKey*", "kms:Decrypt"]
        Resource  = "*"
      },
      {
        Sid       = "CloudWatchLogs"
        Effect    = "Allow"
        Principal = { Service = "logs.${data.aws_region.here.region}.amazonaws.com" }
        Action    = ["kms:Encrypt*", "kms:Decrypt*", "kms:ReEncrypt*", "kms:GenerateDataKey*", "kms:Describe*"]
        Resource  = "*"
      },
      ], var.trail_for_organization == "" ? [] : [{
        # The organization trail encrypts with this key (security account only).
        Sid       = "OrganizationTrail"
        Effect    = "Allow"
        Principal = { Service = "cloudtrail.amazonaws.com" }
        Action    = ["kms:GenerateDataKey*", "kms:DescribeKey"]
        Resource  = "*"
        Condition = { StringEquals = { "aws:SourceOrgID" = var.trail_for_organization } }
    }])
  })
}

resource "aws_budgets_budget" "monthly" {
  name         = "valxel-${var.env}-monthly"
  budget_type  = "COST"
  limit_amount = tostring(var.monthly_budget_usd)
  limit_unit   = "USD"
  time_unit    = "MONTHLY"

  dynamic "notification" {
    for_each = [80, 100]
    content {
      comparison_operator       = "GREATER_THAN"
      threshold                 = notification.value
      threshold_type            = "PERCENTAGE"
      notification_type         = notification.value == 100 ? "FORECASTED" : "ACTUAL"
      subscriber_sns_topic_arns = [aws_sns_topic.budget.arn]
    }
  }
}

# The SDLC tool hears the budget through its signals endpoint (VALXEL_AWS_BUDGET_TOPICS).
resource "aws_sns_topic_subscription" "tool" {
  count                  = var.tool_signals_url == "" ? 0 : 1
  topic_arn              = aws_sns_topic.budget.arn
  protocol               = "https"
  endpoint               = var.tool_signals_url
  endpoint_auto_confirms = true
}

# ---------------------------------------------------------------- CI: GitHub Actions plans and applies

resource "aws_iam_openid_connect_provider" "github" {
  url            = "https://token.actions.githubusercontent.com"
  client_id_list = ["sts.amazonaws.com"]
}

locals {
  # GitHub's token subject for the repository: with IDs when the organization uses immutable
  # subject claims (valxel-platform does), else repo:<org>/<repo>.
  github_subject = var.github_repo_ids == null ? "repo:${var.github_repo}" : format("repo:%s@%s/%s@%s",
  split("/", var.github_repo)[0], var.github_repo_ids.owner, split("/", var.github_repo)[1], var.github_repo_ids.repository)
  github_environment = var.github_environment != "" ? var.github_environment : var.env
  # GitHub's default subject names the environment, not the branch; with the repository's subject
  # template ["repo", "context", "ref"] (scripts/github-settings.sh) every subject ends with the ref.
  ci_subjects = {
    plan = concat(
      var.github_subject_ref == "ref" ? [] : ["${local.github_subject}:pull_request", "${local.github_subject}:ref:refs/heads/main"],
      var.github_subject_ref == "default" ? [] : ["${local.github_subject}:pull_request:ref:refs/pull/*", "${local.github_subject}:ref:refs/heads/main:ref:refs/heads/main"],
    )
    apply = concat(
      var.github_subject_ref == "ref" ? [] : ["${local.github_subject}:environment:${local.github_environment}"],
      var.github_subject_ref == "default" ? [] : ["${local.github_subject}:environment:${local.github_environment}:ref:refs/heads/main"],
    )
  }
}

data "aws_iam_policy_document" "ci_trust" {
  for_each = { plan = "*", apply = "ref:refs/heads/main" }
  statement {
    actions = ["sts:AssumeRoleWithWebIdentity"]
    principals {
      type        = "Federated"
      identifiers = [aws_iam_openid_connect_provider.github.arn]
    }
    condition {
      test     = "StringEquals"
      variable = "token.actions.githubusercontent.com:aud"
      values   = ["sts.amazonaws.com"]
    }
    # Plans run on pull requests; applies only from main, in the protected environment.
    condition {
      test     = "StringLike"
      variable = "token.actions.githubusercontent.com:sub"
      values   = local.ci_subjects[each.key]
    }
  }
}

resource "aws_iam_role" "ci" {
  for_each             = data.aws_iam_policy_document.ci_trust
  name                 = "valxel-foundation-${each.key}"
  assume_role_policy   = each.value.json
  max_session_duration = 3600
  tags                 = local.tags
}

resource "aws_iam_role_policy_attachment" "ci_plan" {
  role       = aws_iam_role.ci["plan"].name
  policy_arn = "arn:aws:iam::aws:policy/ReadOnlyAccess"
}

# Applying builds accounts' foundations: administrator, limited to the main branch's protected
# environment (each change was reviewed in its pull request, with the plan attached).
resource "aws_iam_role_policy_attachment" "ci_apply" {
  role       = aws_iam_role.ci["apply"].name
  policy_arn = "arn:aws:iam::aws:policy/AdministratorAccess"
}

# ---------------------------------------------------------------- the organization trail's home (security account only)

resource "aws_s3_bucket" "trail" {
  count         = var.trail_for_organization == "" ? 0 : 1
  bucket        = "valxel-org-trail-${local.account}"
  force_destroy = false
  tags          = local.tags
}

resource "aws_s3_bucket_versioning" "trail" {
  count  = length(aws_s3_bucket.trail)
  bucket = aws_s3_bucket.trail[0].id
  versioning_configuration {
    status = "Enabled"
  }
}

resource "aws_s3_bucket_object_lock_configuration" "trail" {
  count  = length(aws_s3_bucket.trail)
  bucket = aws_s3_bucket.trail[0].id
  rule {
    default_retention {
      mode = "GOVERNANCE"
      days = var.trail_retention_days
    }
  }
  depends_on = [aws_s3_bucket_versioning.trail]
}

resource "aws_s3_bucket_server_side_encryption_configuration" "trail" {
  count  = length(aws_s3_bucket.trail)
  bucket = aws_s3_bucket.trail[0].id
  rule {
    apply_server_side_encryption_by_default {
      sse_algorithm     = "aws:kms"
      kms_master_key_id = aws_kms_key.platform.arn
    }
    bucket_key_enabled = true
  }
}

resource "aws_s3_bucket_lifecycle_configuration" "trail" {
  count  = length(aws_s3_bucket.trail)
  bucket = aws_s3_bucket.trail[0].id
  rule {
    id     = "archive"
    status = "Enabled"
    filter {}
    transition {
      days          = 90
      storage_class = "GLACIER_IR"
    }
    expiration {
      days = var.trail_retention_days
    }
    abort_incomplete_multipart_upload {
      days_after_initiation = 7
    }
  }
}

# The account blocks public access already; the bucket does too, in case that is ever relaxed.
resource "aws_s3_bucket_public_access_block" "trail" {
  count                   = length(aws_s3_bucket.trail)
  bucket                  = aws_s3_bucket.trail[0].id
  block_public_acls       = true
  block_public_policy     = true
  ignore_public_acls      = true
  restrict_public_buckets = true
}

resource "aws_s3_bucket_policy" "trail" {
  count  = length(aws_s3_bucket.trail)
  bucket = aws_s3_bucket.trail[0].id
  policy = jsonencode({
    Version = "2012-10-17"
    Statement = [
      {
        Sid       = "AclCheck"
        Effect    = "Allow"
        Principal = { Service = "cloudtrail.amazonaws.com" }
        Action    = "s3:GetBucketAcl"
        Resource  = aws_s3_bucket.trail[0].arn
      },
      {
        Sid       = "Write"
        Effect    = "Allow"
        Principal = { Service = "cloudtrail.amazonaws.com" }
        Action    = "s3:PutObject"
        Resource  = "${aws_s3_bucket.trail[0].arn}/AWSLogs/*"
        Condition = {
          StringEquals = { "s3:x-amz-acl" = "bucket-owner-full-control", "aws:SourceOrgID" = var.trail_for_organization }
        }
      },
      {
        Sid       = "TlsOnly"
        Effect    = "Deny"
        Principal = "*"
        Action    = "s3:*"
        Resource  = [aws_s3_bucket.trail[0].arn, "${aws_s3_bucket.trail[0].arn}/*"]
        Condition = { Bool = { "aws:SecureTransport" = "false" } }
      },
    ]
  })
}

# ---------------------------------------------------------------- the SDLC tool reads inventory and costs here
#
# Metadata only, never a product's data: the tool lists what is tagged for a product
# (tag:GetResources, all the inventory calls: agentic-sdlc cloud/aws/inventory.py), reads costs, and
# takes the plane's alarm state changes from the queue the plane's AlarmRouting fills
# (*sdlc-alarms: agentic-sdlc ops/alarm_queues.py), its own messages and no other queue's. AWS's
# ReadOnlyAccess would also read S3 objects, DynamoDB items and log events, which the platform must
# never reach.

resource "aws_iam_role" "tool_inventory" {
  count = var.tool_role_arn == "" ? 0 : 1
  name  = "valxel-sdlc-inventory"
  assume_role_policy = jsonencode({ Version = "2012-10-17", Statement = [{
    Effect = "Allow", Principal = { AWS = var.tool_role_arn }, Action = ["sts:AssumeRole", "sts:TagSession"]
  }] })
  tags = local.tags
}

resource "aws_iam_role_policy" "tool_inventory" {
  count = length(aws_iam_role.tool_inventory)
  name  = "inventory"
  role  = aws_iam_role.tool_inventory[0].id
  policy = jsonencode({ Version = "2012-10-17", Statement = [
    # ListQueues: names only, to find the plane's alarm queues (*sdlc-alarms) in each region.
    { Effect = "Allow", Action = ["tag:GetResources", "sqs:ListQueues"], Resource = "*" },
    {
      Effect   = "Allow", Action = ["sqs:ReceiveMessage", "sqs:DeleteMessage", "sqs:GetQueueUrl"],
      Resource = "arn:aws:sqs:*:${local.account}:*sdlc-alarms"
    },
  ] })
}

resource "aws_iam_role_policy" "tool_costs" {
  count = length(aws_iam_role.tool_inventory)
  name  = "costs"
  role  = aws_iam_role.tool_inventory[0].id
  policy = jsonencode({ Version = "2012-10-17", Statement = [{
    Effect = "Allow", Action = ["ce:GetCostAndUsage", "ce:GetCostForecast", "budgets:ViewBudget"], Resource = "*"
  }] })
}

# ---------------------------------------------------------------- Grafana reads this account's app metrics
#
# The tools cluster's Grafana (gitops/apps/grafana, docs/grafana.md) queries products' metrics here
# with PromQL. Metrics only: the two actions CloudWatch's PromQL API needs, nothing from logs,
# traces or any other service.

resource "aws_iam_role" "grafana_reader" {
  count = var.grafana_role_arn == "" ? 0 : 1
  name  = "valxel-${var.grafana_workspace}-grafana-reader" # as a customer's connect stack names it
  path  = "/valxel/"
  assume_role_policy = jsonencode({ Version = "2012-10-17", Statement = [{
    Effect = "Allow", Principal = { AWS = var.grafana_role_arn }, Action = ["sts:AssumeRole", "sts:TagSession"]
  }] })
  tags = local.tags
}

resource "aws_iam_role_policy" "grafana_reader" {
  count = length(aws_iam_role.grafana_reader)
  name  = "promql"
  role  = aws_iam_role.grafana_reader[0].id
  policy = jsonencode({ Version = "2012-10-17", Statement = [{
    Effect = "Allow", Action = ["cloudwatch:GetMetricData", "cloudwatch:ListMetrics"], Resource = "*"
  }] })
}
