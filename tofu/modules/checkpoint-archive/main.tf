# The SDLC tool's checkpoint archive: before the tool prunes a regulated lane's checkpoints (PHI,
# payments), it writes their whole history here (agentic-sdlc: valxel_sdlc/checkpoint_archive.py),
# one gzipped JSON Lines file per run, under S3 Object Lock in compliance mode: no one can delete or
# change a file before its retention date, the tool included. It is the forensic record of what an
# agent saw at each step. The tool may only write; reading is for whoever investigates, by hand.
#
# Each file belongs to a workspace and a product: checkpoints/<workspace>/<product>/..., tagged
# workspace and product, with both in its KMS encryption context. Readers are scoped by workspace:
# a principal tagged valxel-workspace=<workspace> (an SSO permission set's or a role's tag) with the
# reader policy below opens that workspace's files only, and the bucket refuses anyone else's read
# of a file, whatever their other permissions.

terraform {
  required_version = ">= 1.10"
  required_providers {
    aws = { source = "hashicorp/aws", version = "~> 6.0" }
  }
}

data "aws_caller_identity" "current" {}

locals {
  bucket = "${var.name}-checkpoints-${data.aws_caller_identity.current.account_id}"
}

resource "aws_s3_bucket" "checkpoints" {
  bucket              = local.bucket
  object_lock_enabled = true # each file's retention is set by the tool as it writes it
  force_destroy       = false
  tags                = var.tags
}

resource "aws_s3_bucket_versioning" "checkpoints" {
  bucket = aws_s3_bucket.checkpoints.id
  versioning_configuration {
    status = "Enabled"
  }
}

resource "aws_s3_bucket_server_side_encryption_configuration" "checkpoints" {
  bucket = aws_s3_bucket.checkpoints.id
  rule {
    apply_server_side_encryption_by_default {
      sse_algorithm     = "aws:kms"
      kms_master_key_id = var.kms_key_arn
    }
    bucket_key_enabled = true
  }
}

# Files are kept by Object Lock; once their retention ends, they go after the same time again.
resource "aws_s3_bucket_lifecycle_configuration" "checkpoints" {
  bucket = aws_s3_bucket.checkpoints.id
  rule {
    id     = "expire"
    status = "Enabled"
    filter {}
    expiration {
      days = var.retention_days + 1
    }
    noncurrent_version_expiration {
      noncurrent_days = 1
    }
    abort_incomplete_multipart_upload {
      days_after_initiation = 2
    }
  }
}

resource "aws_s3_bucket_public_access_block" "checkpoints" {
  bucket                  = aws_s3_bucket.checkpoints.id
  block_public_acls       = true
  block_public_policy     = true
  ignore_public_acls      = true
  restrict_public_buckets = true
}

resource "aws_s3_bucket_policy" "checkpoints" {
  bucket = aws_s3_bucket.checkpoints.id
  policy = jsonencode({
    Version = "2012-10-17"
    Statement = [
      {
        Sid       = "TlsOnly"
        Effect    = "Deny"
        Principal = "*"
        Action    = "s3:*"
        Resource  = [aws_s3_bucket.checkpoints.arn, "${aws_s3_bucket.checkpoints.arn}/*"]
        Condition = { Bool = { "aws:SecureTransport" = "false" } }
      },
      {
        # A file is read only by a principal tagged with the file's own workspace. Admins included:
        # an investigation of one workspace's agents doesn't open another's.
        Sid       = "ReadOwnWorkspaceOnly"
        Effect    = "Deny"
        Principal = "*"
        Action    = ["s3:GetObject", "s3:GetObjectVersion", "s3:GetObjectAttributes", "s3:GetObjectTagging"]
        Resource  = "${aws_s3_bucket.checkpoints.arn}/*"
        Condition = {
          StringNotEqualsIfExists = { "s3:ExistingObjectTag/workspace" = "$${aws:PrincipalTag/valxel-workspace}" }
        }
      },
      {
        # A principal without a workspace tag reads nothing here (the rule above can't match it).
        Sid       = "NoReadsWithoutWorkspace"
        Effect    = "Deny"
        Principal = "*"
        Action    = ["s3:GetObject", "s3:GetObjectVersion", "s3:GetObjectAttributes", "s3:GetObjectTagging"]
        Resource  = "${aws_s3_bucket.checkpoints.arn}/*"
        Condition = { Null = { "aws:PrincipalTag/valxel-workspace" = "true" } }
      },
      {
        # And files without a workspace tag aren't read at all.
        Sid       = "NoUntaggedReads"
        Effect    = "Deny"
        Principal = "*"
        Action    = ["s3:GetObject", "s3:GetObjectVersion"]
        Resource  = "${aws_s3_bucket.checkpoints.arn}/*"
        Condition = { Null = { "s3:ExistingObjectTag/workspace" = "true" } }
      },
      {
        # Every file is written with its workspace and product tags.
        Sid       = "TaggedWritesOnly"
        Effect    = "Deny"
        Principal = "*"
        Action    = "s3:PutObject"
        Resource  = "${aws_s3_bucket.checkpoints.arn}/*"
        Condition = { Null = { "s3:RequestObjectTag/workspace" = "true" } }
      },
      {
        # Every file is encrypted with the platform's key, whatever a writer asks for.
        Sid       = "KmsOnly"
        Effect    = "Deny"
        Principal = "*"
        Action    = "s3:PutObject"
        Resource  = "${aws_s3_bucket.checkpoints.arn}/*"
        Condition = { StringNotEquals = { "s3:x-amz-server-side-encryption" = "aws:kms" } }
      },
    ]
  })
  depends_on = [aws_s3_bucket_public_access_block.checkpoints]
}

# What an investigator's role or permission set attaches to read one workspace's files: the bucket
# and the key both check the principal's valxel-workspace tag against the file's.
resource "aws_iam_policy" "reader" {
  name        = "${var.name}-checkpoint-reader"
  description = "Read the checkpoint archive's files of the workspace in the principal's valxel-workspace tag"
  policy = jsonencode({
    Version = "2012-10-17"
    Statement = [
      {
        Effect    = "Allow"
        Action    = "s3:ListBucket"
        Resource  = aws_s3_bucket.checkpoints.arn
        Condition = { StringLike = { "s3:prefix" = "checkpoints/$${aws:PrincipalTag/valxel-workspace}/*" } }
      },
      {
        Effect    = "Allow"
        Action    = ["s3:GetObject", "s3:GetObjectVersion", "s3:GetObjectTagging"]
        Resource  = "${aws_s3_bucket.checkpoints.arn}/checkpoints/$${aws:PrincipalTag/valxel-workspace}/*"
        Condition = { StringEquals = { "s3:ExistingObjectTag/workspace" = "$${aws:PrincipalTag/valxel-workspace}" } }
      },
      {
        Effect    = "Allow"
        Action    = "kms:Decrypt"
        Resource  = var.kms_key_arn
        Condition = { StringEquals = { "kms:EncryptionContext:valxel:workspace" = "$${aws:PrincipalTag/valxel-workspace}" } }
      },
    ]
  })
  tags = var.tags
}
