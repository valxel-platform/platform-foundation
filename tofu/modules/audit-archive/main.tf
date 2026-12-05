# The tools cluster's audit archive: ss-audit-sink's backup copy of the platform's audit records
# (the LLM gateway's, the chart's audit sink, gitops/apps/valxel), gzipped files under S3 Object Lock that no one can delete
# before their retention date. The queryable copy is in the cluster's `audit` database.
# The sink's pod role is an output; the stack passes it to the cluster as an extra pod role.

terraform {
  required_version = ">= 1.10"
  required_providers {
    aws = { source = "hashicorp/aws", version = "~> 6.0" }
  }
}

data "aws_caller_identity" "current" {}

locals {
  bucket = "${var.name}-audit-${data.aws_caller_identity.current.account_id}"
}

resource "aws_s3_bucket" "audit" {
  bucket              = local.bucket
  object_lock_enabled = true # each file's retention is set by the sink as it writes it
  force_destroy       = false
  tags                = var.tags
}

resource "aws_s3_bucket_versioning" "audit" {
  bucket = aws_s3_bucket.audit.id
  versioning_configuration {
    status = "Enabled"
  }
}

resource "aws_s3_bucket_server_side_encryption_configuration" "audit" {
  bucket = aws_s3_bucket.audit.id
  rule {
    apply_server_side_encryption_by_default {
      sse_algorithm     = "aws:kms"
      kms_master_key_id = var.kms_key_arn
    }
    bucket_key_enabled = true
  }
}

# Files are kept by Object Lock; once their retention ends, they go after the same time again.
resource "aws_s3_bucket_lifecycle_configuration" "audit" {
  bucket = aws_s3_bucket.audit.id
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

resource "aws_s3_bucket_public_access_block" "audit" {
  bucket                  = aws_s3_bucket.audit.id
  block_public_acls       = true
  block_public_policy     = true
  ignore_public_acls      = true
  restrict_public_buckets = true
}

resource "aws_s3_bucket_policy" "audit" {
  bucket = aws_s3_bucket.audit.id
  policy = jsonencode({
    Version = "2012-10-17"
    Statement = [{
      Sid       = "TlsOnly"
      Effect    = "Deny"
      Principal = "*"
      Action    = "s3:*"
      Resource  = [aws_s3_bucket.audit.arn, "${aws_s3_bucket.audit.arn}/*"]
      Condition = { Bool = { "aws:SecureTransport" = "false" } }
    }]
  })
  depends_on = [aws_s3_bucket_public_access_block.audit]
}

locals {
  pod_roles = {
    # The sink writes files with their retention and reads them back to restore; it can't delete.
    "audit-sink" = {
      namespace       = "valxel" # the chart's audit sink (gitops/apps/valxel)
      service_account = "valxel-audit-sink"
      managed         = []
      inline = jsonencode({ Version = "2012-10-17", Statement = [
        { Effect = "Allow", Action = ["s3:ListBucket", "s3:GetBucketObjectLockConfiguration"], Resource = aws_s3_bucket.audit.arn },
        { Effect = "Allow", Action = ["s3:GetObject", "s3:PutObject", "s3:PutObjectRetention"], Resource = "${aws_s3_bucket.audit.arn}/*" },
        { Effect = "Allow", Action = ["kms:Decrypt", "kms:GenerateDataKey"], Resource = var.kms_key_arn },
      ] })
    }
  }
}
