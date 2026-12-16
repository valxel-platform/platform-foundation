# The release rehearsal (gitops/apps/release-rehearsal; docs/runbooks/upgrades.md): a pod that
# copies the tool's database, runs the current and the proposed release against the copy, deletes
# it, and leaves a report here for the PR's check to read.

data "aws_caller_identity" "current" {}

locals {
  rehearsal_bucket = "valxel-platform-rehearsals-${data.aws_caller_identity.current.account_id}"
  rehearsal_source = "valxel-tools-sdlc" # the tool's database (module database, valxel-<env>-sdlc)
  rehearsal_rds    = "arn:aws:rds:${var.region}:${data.aws_caller_identity.current.account_id}"

  rehearsal_pod_role = {
    "release-rehearsal" = {
      namespace       = "valxel-rehearsal"
      service_account = "release-rehearsal"
      managed         = []
      inline = jsonencode({ Version = "2012-10-17", Statement = [
        { Effect = "Allow", Action = ["rds:DescribeDBInstances"], Resource = "*" },
        # A point-in-time copy of the tool's database (valxel-tools-sdlc), named valxel-rehearsal-*,
        # in its subnet group, security group and parameter group.
        { Effect = "Allow", Action = ["rds:RestoreDBInstanceToPointInTime"], Resource = [
          "${local.rehearsal_rds}:db:${local.rehearsal_source}", "${local.rehearsal_rds}:db:valxel-rehearsal-*",
          "${local.rehearsal_rds}:subgrp:*", "${local.rehearsal_rds}:pg:*", "${local.rehearsal_rds}:og:*",
          "${local.rehearsal_rds}:secgrp:*",
        ] },
        # Only the copies: tag, set their password, delete them.
        { Effect = "Allow", Action = ["rds:AddTagsToResource", "rds:ModifyDBInstance", "rds:DeleteDBInstance"],
        Resource = "${local.rehearsal_rds}:db:valxel-rehearsal-*" },
        # The copy is encrypted with the platform key, like the database it comes from; RDS uses it
        # on the rehearsal's behalf.
        { Effect = "Allow", Action = ["kms:CreateGrant", "kms:DescribeKey", "kms:Decrypt", "kms:GenerateDataKey*"],
          Resource = "*", Condition = { StringEquals = { "kms:ViaService" = [
            "rds.${var.region}.amazonaws.com", "secretsmanager.${var.region}.amazonaws.com",
        ] } } },
        # If RDS keeps the source's managed password on the copy, turning it off deletes that secret.
        { Effect   = "Allow", Action = ["secretsmanager:DeleteSecret", "secretsmanager:DescribeSecret"],
          Resource = "arn:aws:secretsmanager:${var.region}:${data.aws_caller_identity.current.account_id}:secret:rds!*",
        Condition = { StringLike = { "secretsmanager:ResourceTag/aws:rds:primaryDBInstanceArn" = "${local.rehearsal_rds}:db:valxel-rehearsal-*" } } },
        # Reports, and the stored eval scores (rehearsals/scores/, rehearsals/drift/scores/), read back by
        # the next release and by the weekly drift job.
        { Effect = "Allow", Action = ["s3:PutObject", "s3:GetObject"], Resource = "arn:aws:s3:::${local.rehearsal_bucket}/rehearsals/*" },
      ] })
    }
  }
}

# Reports: each step's result and timing, the SQL that changed, no data from the copy (rehearsal.py
# keeps response bodies out). The PR's check reads them with valxel-foundation-plan (ReadOnlyAccess,
# no KMS), so they're encrypted with S3's key, not the platform's.
resource "aws_s3_bucket" "rehearsal" {
  #checkov:skip=CKV_AWS_145:reports hold no data; the PR check's read-only role has no KMS access
  #checkov:skip=CKV2_AWS_62:nothing consumes events; the PR check polls for its report
  #checkov:skip=CKV_AWS_144:reports last 30 days and are made again by the next rehearsal
  bucket        = local.rehearsal_bucket
  force_destroy = true
}

resource "aws_s3_bucket_versioning" "rehearsal" {
  bucket = aws_s3_bucket.rehearsal.id
  versioning_configuration {
    status = "Enabled"
  }
}

resource "aws_s3_bucket_server_side_encryption_configuration" "rehearsal" {
  bucket = aws_s3_bucket.rehearsal.id
  rule {
    apply_server_side_encryption_by_default {
      sse_algorithm = "AES256"
    }
  }
}

resource "aws_s3_bucket_lifecycle_configuration" "rehearsal" {
  bucket = aws_s3_bucket.rehearsal.id
  rule {
    id     = "reports"
    status = "Enabled"
    filter {}
    expiration {
      days = 30
    }
    noncurrent_version_expiration {
      noncurrent_days = 1
    }
    abort_incomplete_multipart_upload {
      days_after_initiation = 1
    }
  }
}

resource "aws_s3_bucket_public_access_block" "rehearsal" {
  bucket                  = aws_s3_bucket.rehearsal.id
  block_public_acls       = true
  block_public_policy     = true
  ignore_public_acls      = true
  restrict_public_buckets = true
}

resource "aws_s3_bucket_policy" "rehearsal" {
  bucket = aws_s3_bucket.rehearsal.id
  policy = jsonencode({
    Version = "2012-10-17"
    Statement = [{
      Sid       = "TlsOnly"
      Effect    = "Deny"
      Principal = "*"
      Action    = "s3:*"
      Resource  = [aws_s3_bucket.rehearsal.arn, "${aws_s3_bucket.rehearsal.arn}/*"]
      Condition = { Bool = { "aws:SecureTransport" = "false" } }
    }]
  })
  depends_on = [aws_s3_bucket_public_access_block.rehearsal]
}
