# What agentic-sdlc's nightly cloud-conformance job (tests/live/test_aws_conformance.py) works on, in
# the sandbox non-production account, and the job's keyless way in (docs/staging-runs.md): GitHub's
# OIDC provider, a role only the agentic-sdlc repository's main branch may assume, an RSA signing
# key, a bucket with Object Lock, and rights to make its own short-lived secrets (conformance-*),
# read the account's tagged resources and its costs. Nothing here runs.

terraform {
  required_version = ">= 1.10"
  required_providers {
    aws = { source = "hashicorp/aws", version = "~> 6.0" }
  }
}

data "aws_caller_identity" "this" {}
data "aws_region" "this" {}

locals {
  account = data.aws_caller_identity.this.account_id
  region  = data.aws_region.this.region
  tags    = merge(var.tags, { "valxel:managed-by" = "platform-foundation", "valxel:kind" = "conformance" })
}

# GitHub's token issuer. AWS checks its signature against GitHub's published keys; no thumbprint is
# needed for it any more.
resource "aws_iam_openid_connect_provider" "github" {
  count          = var.create_oidc_provider ? 1 : 0
  url            = "https://token.actions.githubusercontent.com"
  client_id_list = ["sts.amazonaws.com"]
  tags           = local.tags
}

data "aws_iam_openid_connect_provider" "github" {
  count = var.create_oidc_provider ? 0 : 1
  url   = "https://token.actions.githubusercontent.com"
}

locals {
  oidc_arn = var.create_oidc_provider ? aws_iam_openid_connect_provider.github[0].arn : data.aws_iam_openid_connect_provider.github[0].arn
}

data "aws_iam_policy_document" "trust" {
  statement {
    actions = ["sts:AssumeRoleWithWebIdentity"]
    principals {
      type        = "Federated"
      identifiers = [local.oidc_arn]
    }
    condition {
      test     = "StringEquals"
      variable = "token.actions.githubusercontent.com:aud"
      values   = ["sts.amazonaws.com"]
    }
    condition {
      test     = "StringEquals"
      variable = "token.actions.githubusercontent.com:sub"
      values   = var.subjects
    }
  }
}

resource "aws_iam_role" "nightly" {
  name                 = "gh-nightly"
  description          = "GitHub: agentic-sdlc's nightly cloud checks"
  assume_role_policy   = data.aws_iam_policy_document.trust.json
  max_session_duration = 3600
  tags                 = local.tags
}

resource "aws_kms_key" "signing" {
  #checkov:skip=CKV_AWS_7:An asymmetric signing key can't rotate automatically
  description              = "valxel conformance: RS256 signing under test"
  customer_master_key_spec = "RSA_2048"
  key_usage                = "SIGN_VERIFY"
  deletion_window_in_days  = 7
  policy                   = data.aws_iam_policy_document.key.json
  tags                     = local.tags
}

# AWS's default key policy: the account's own IAM decides who uses the key (the nightly role's
# policy grants it Sign and GetPublicKey only).
data "aws_iam_policy_document" "key" {
  #checkov:skip=CKV_AWS_111:A key policy's "*" is the key itself; the account's IAM policies constrain use
  #checkov:skip=CKV_AWS_356:As above: in a key policy the resource is always the key
  #checkov:skip=CKV_AWS_109:The account root, as AWS's default key policy; IAM grants the nightly role Sign only
  statement {
    sid       = "Account"
    actions   = ["kms:*"]
    resources = ["*"]
    principals {
      type        = "AWS"
      identifiers = ["arn:aws:iam::${local.account}:root"]
    }
  }
}

resource "aws_kms_alias" "signing" {
  name          = "alias/valxel-conformance-signing"
  target_key_id = aws_kms_key.signing.key_id
}

# The tests lock each object for a day (COMPLIANCE); the lifecycle rule removes it once that lapses.
resource "aws_s3_bucket" "locked" {
  #checkov:skip=CKV_AWS_144:Test objects only; no second region
  #checkov:skip=CKV_AWS_18:Test objects only, written and checked by the nightly job; no access log
  #checkov:skip=CKV2_AWS_62:Nothing listens for this bucket's events
  #checkov:skip=CKV_AWS_145:Encrypted with the account's S3 KMS key (the adapter asks for aws:kms on each write)
  bucket              = "valxel-conformance-${local.account}"
  object_lock_enabled = true
  force_destroy       = false
  tags                = local.tags
}

resource "aws_s3_bucket_versioning" "locked" {
  bucket = aws_s3_bucket.locked.id
  versioning_configuration {
    status = "Enabled"
  }
}

resource "aws_s3_bucket_public_access_block" "locked" {
  bucket                  = aws_s3_bucket.locked.id
  block_public_acls       = true
  block_public_policy     = true
  ignore_public_acls      = true
  restrict_public_buckets = true
}

resource "aws_s3_bucket_server_side_encryption_configuration" "locked" {
  bucket = aws_s3_bucket.locked.id
  rule {
    apply_server_side_encryption_by_default {
      sse_algorithm = "aws:kms"
    }
  }
}

resource "aws_s3_bucket_lifecycle_configuration" "locked" {
  bucket = aws_s3_bucket.locked.id
  rule {
    id     = "expire"
    status = "Enabled"
    filter {}
    expiration {
      days = 3
    }
    noncurrent_version_expiration {
      noncurrent_days = 3
    }
    abort_incomplete_multipart_upload {
      days_after_initiation = 1
    }
  }
  depends_on = [aws_s3_bucket_versioning.locked]
}

data "aws_iam_policy_document" "tls_only" {
  statement {
    sid     = "TLSOnly"
    effect  = "Deny"
    actions = ["s3:*"]
    principals {
      type        = "*"
      identifiers = ["*"]
    }
    resources = [aws_s3_bucket.locked.arn, "${aws_s3_bucket.locked.arn}/*"]
    condition {
      test     = "Bool"
      variable = "aws:SecureTransport"
      values   = ["false"]
    }
  }
}

resource "aws_s3_bucket_policy" "locked" {
  bucket = aws_s3_bucket.locked.id
  policy = data.aws_iam_policy_document.tls_only.json
}

data "aws_iam_policy_document" "nightly" {
  statement {
    sid       = "OwnSecrets"
    actions   = ["secretsmanager:CreateSecret", "secretsmanager:PutSecretValue", "secretsmanager:GetSecretValue", "secretsmanager:DescribeSecret", "secretsmanager:DeleteSecret", "secretsmanager:TagResource"]
    resources = ["arn:aws:secretsmanager:${local.region}:${local.account}:secret:conformance-*"]
  }
  statement {
    sid       = "Sign"
    actions   = ["kms:Sign", "kms:GetPublicKey", "kms:DescribeKey"]
    resources = [aws_kms_key.signing.arn]
  }
  statement {
    sid       = "LockedObjects"
    actions   = ["s3:PutObject", "s3:GetObject", "s3:GetObjectRetention", "s3:PutObjectRetention", "s3:PutObjectTagging", "s3:ListBucket", "s3:GetBucketObjectLockConfiguration"]
    resources = [aws_s3_bucket.locked.arn, "${aws_s3_bucket.locked.arn}/*"]
  }
  statement {
    sid       = "ReadInventoryAndCosts"
    actions   = ["tag:GetResources", "ce:GetCostAndUsage"]
    resources = ["*"]
  }
}

resource "aws_iam_role_policy" "nightly" {
  name   = "conformance"
  role   = aws_iam_role.nightly.id
  policy = data.aws_iam_policy_document.nightly.json
}
