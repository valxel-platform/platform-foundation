# The AWS organization: one account per job, guardrails that no account can switch off, and one
# audit trail. Applied from the management account, which runs nothing else.

terraform {
  required_version = ">= 1.10"
  required_providers {
    aws = { source = "hashicorp/aws", version = "~> 6.0" }
  }
}

resource "aws_organizations_organization" "this" {
  feature_set = "ALL"
  # OpenTofu switches off any trusted service not listed here, so this keeps what the console turns
  # on when it creates an organization (account-access, account, notifications, sso) as well as
  # what the platform needs.
  aws_service_access_principals = [
    "account-access.amazonaws.com",
    "notifications.amazonaws.com",
    "cloudtrail.amazonaws.com",
    "guardduty.amazonaws.com",
    "securityhub.amazonaws.com",
    "config.amazonaws.com",
    "member.org.stacksets.cloudformation.amazonaws.com",
    "sso.amazonaws.com",
    "account.amazonaws.com",
  ]
  # Resource control policies are on by default in new organizations; listing them keeps OpenTofu
  # from trying to turn them off (which also trips the provider's wait). None is attached yet.
  enabled_policy_types = ["SERVICE_CONTROL_POLICY", "RESOURCE_CONTROL_POLICY", "TAG_POLICY"]
}

locals {
  root = aws_organizations_organization.this.roots[0].id
  # Organizational units: security tooling, the platform's own tools, and the sandbox where a
  # release proves itself before production (docs/staging-runs.md): staging and the sandbox
  # customer's two accounts. Nothing else (design D16): products, Valxel's own included, run in
  # their workspace's accounts, connected to the tool like any customer's. The nonprod and prod OUs
  # an earlier version made are left as they are (scripts/bootstrap-org.sh forgets them). Keep
  # var.accounts' ou validation (variables.tf) in step.
  ous = ["security", "platform", "sandbox"]
}

resource "aws_organizations_organizational_unit" "ou" {
  for_each  = toset(local.ous)
  name      = each.key
  parent_id = local.root
}

# One account per job: security, tools, staging, and the sandbox customer's non-production and
# production.
resource "aws_organizations_account" "account" {
  for_each                   = var.accounts
  name                       = each.value.name
  email                      = each.value.email
  parent_id                  = aws_organizations_organizational_unit.ou[each.value.ou].id
  role_name                  = "OrganizationAccountAccessRole"
  iam_user_access_to_billing = "DENY"
  close_on_deletion          = false
  tags                       = { "valxel:account" = each.key }

  lifecycle {
    prevent_destroy = true
    ignore_changes  = [role_name, iam_user_access_to_billing]
  }
}

# ---------------------------------------------------------------- guardrails (service control policies)

data "aws_iam_policy_document" "guardrails" {
  # Only the regions the platform catalog allows (sdlc-governance platform/aws-resources.yaml).
  statement {
    sid    = "DenyOtherRegions"
    effect = "Deny"
    not_actions = [
      "iam:*", "organizations:*", "sts:*", "support:*", "budgets:*", "ce:*", "cur:*", "route53:*",
      "route53domains:*", "cloudfront:*", "waf:*", "wafv2:*", "health:*", "trustedadvisor:*",
      "account:*", "billing:*", "pricing:*", "sso:*", "identitystore:*", "kms:*", "ecr-public:*",
    ]
    resources = ["*"]
    condition {
      test     = "StringNotEquals"
      variable = "aws:RequestedRegion"
      values   = var.allowed_regions
    }
  }
  # Nobody turns off the audit trail, the threat detection or the config recorder.
  statement {
    sid    = "ProtectSecurityServices"
    effect = "Deny"
    actions = [
      "cloudtrail:StopLogging", "cloudtrail:DeleteTrail", "cloudtrail:UpdateTrail", "cloudtrail:PutEventSelectors",
      "guardduty:DeleteDetector", "guardduty:DisassociateFromMasterAccount", "guardduty:UpdateDetector",
      "guardduty:DisassociateFromAdministratorAccount",
      "securityhub:DisableSecurityHub", "config:StopConfigurationRecorder", "config:DeleteConfigurationRecorder",
    ]
    resources = ["*"]
  }
  statement {
    sid       = "StayInTheOrganization"
    effect    = "Deny"
    actions   = ["organizations:LeaveOrganization"]
    resources = ["*"]
  }
  # No account-wide root activity, and no long-lived IAM users with keys: people sign in through
  # IAM Identity Center, workloads through EKS Pod Identity, CI through GitHub OIDC.
  statement {
    sid       = "NoRootUser"
    effect    = "Deny"
    actions   = ["*"]
    resources = ["*"]
    condition {
      test     = "StringLike"
      variable = "aws:PrincipalArn"
      values   = ["arn:aws:iam::*:root"]
    }
  }
  statement {
    sid       = "NoAccessKeys"
    effect    = "Deny"
    actions   = ["iam:CreateAccessKey", "iam:CreateUser", "iam:CreateLoginProfile"]
    resources = ["*"]
  }
  # Storage is encrypted, and S3 never becomes public.
  statement {
    sid       = "NoUnencryptedVolumes"
    effect    = "Deny"
    actions   = ["ec2:CreateVolume"]
    resources = ["*"]
    condition {
      test     = "Bool"
      variable = "ec2:Encrypted"
      values   = ["false"]
    }
  }
  statement {
    sid       = "NoPublicS3"
    effect    = "Deny"
    actions   = ["s3:DeleteAccountPublicAccessBlock"]
    resources = ["*"]
  }
}

resource "aws_organizations_policy" "guardrails" {
  name        = "valxel-guardrails"
  description = "Regions, security services, root, access keys, encryption, public S3"
  content     = data.aws_iam_policy_document.guardrails.json
}

resource "aws_organizations_policy_attachment" "workloads" {
  for_each  = toset(["platform", "sandbox"])
  policy_id = aws_organizations_policy.guardrails.id
  target_id = aws_organizations_organizational_unit.ou[each.key].id
}

# Every resource carries who owns it, so costs and incidents land with the right product.
resource "aws_organizations_policy" "tags" {
  name = "valxel-tags"
  type = "TAG_POLICY"
  content = jsonencode({
    tags = {
      "valxel:product"    = { tag_key = { "@@assign" = "valxel:product" } }
      "valxel:data-class" = { tag_key = { "@@assign" = "valxel:data-class" }, tag_value = { "@@assign" = ["general", "phi", "payments"] } }
      "valxel:env"        = { tag_key = { "@@assign" = "valxel:env" } }
    }
  })
}

resource "aws_organizations_policy_attachment" "tags" {
  policy_id = aws_organizations_policy.tags.id
  target_id = local.root
}

# ---------------------------------------------------------------- one audit trail, kept in the security account

# Created on the second apply, once the security account holds the trail's bucket and key
# (docs/bootstrap.md).
resource "aws_cloudtrail" "org" {
  count                         = var.trail_bucket == "" ? 0 : 1
  name                          = "valxel-org"
  s3_bucket_name                = var.trail_bucket
  is_organization_trail         = true
  is_multi_region_trail         = true
  include_global_service_events = true
  enable_log_file_validation    = true
  kms_key_id                    = var.trail_kms_key_arn
  depends_on                    = [aws_organizations_organization.this]
}

# GuardDuty and Security Hub are run from the security account for every account.
resource "aws_guardduty_organization_admin_account" "security" {
  admin_account_id = aws_organizations_account.account["security"].id
}

resource "aws_securityhub_organization_admin_account" "security" {
  admin_account_id = aws_organizations_account.account["security"].id
}
