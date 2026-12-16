# The corpus evals of a proposed release (gitops/apps/release-evals; docs/runbooks/upgrades.md, "The
# evals"): their report, evals/<key>-corpus.json, which the release pipeline reads as staging's result
# before it promotes the release to production's rehearsal. The pod acts as release-rehearsal in
# valxel-rehearsal (the rehearsal setup's identity) and may only write that prefix.

data "aws_caller_identity" "current" {}

locals {
  evals_bucket = "valxel-staging-evals-${data.aws_caller_identity.current.account_id}"
  evals_pod_role = {
    "release-rehearsal" = {
      namespace       = "valxel-rehearsal"
      service_account = "release-rehearsal"
      managed         = []
      inline = jsonencode({ Version = "2012-10-17", Statement = [
        # Reports, and the release evals' stored scores (evals/scores/), read back by the next release.
        { Effect = "Allow", Action = ["s3:PutObject", "s3:GetObject"], Resource = "arn:aws:s3:::${local.evals_bucket}/evals/*" },
      ] })
    }
  }
}

# Reports: scores and the steps' results, no documents. The release identity reads them.
resource "aws_s3_bucket" "evals" {
  #checkov:skip=CKV_AWS_145:reports hold no data; S3's key keeps them readable by the release identity
  #checkov:skip=CKV2_AWS_62:nothing consumes events; the release pipeline polls for its report
  #checkov:skip=CKV_AWS_144:reports last 30 days and are made again by the next run
  bucket        = local.evals_bucket
  force_destroy = true
}

resource "aws_s3_bucket_versioning" "evals" {
  bucket = aws_s3_bucket.evals.id
  versioning_configuration {
    status = "Enabled"
  }
}

resource "aws_s3_bucket_server_side_encryption_configuration" "evals" {
  bucket = aws_s3_bucket.evals.id
  rule {
    apply_server_side_encryption_by_default {
      sse_algorithm = "AES256"
    }
  }
}

resource "aws_s3_bucket_lifecycle_configuration" "evals" {
  bucket = aws_s3_bucket.evals.id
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

resource "aws_s3_bucket_public_access_block" "evals" {
  bucket                  = aws_s3_bucket.evals.id
  block_public_acls       = true
  block_public_policy     = true
  ignore_public_acls      = true
  restrict_public_buckets = true
}

resource "aws_s3_bucket_policy" "evals" {
  bucket = aws_s3_bucket.evals.id
  policy = jsonencode({
    Version = "2012-10-17"
    Statement = [{
      Sid       = "TlsOnly"
      Effect    = "Deny"
      Principal = "*"
      Action    = "s3:*"
      Resource  = [aws_s3_bucket.evals.arn, "${aws_s3_bucket.evals.arn}/*"]
      Condition = { Bool = { "aws:SecureTransport" = "false" } }
    }]
  })
  depends_on = [aws_s3_bucket_public_access_block.evals]
}

output "evals_bucket" {
  description = "Where the corpus evals' reports land (STAGING_REPORT_BUCKET for the release pipeline)."
  value       = aws_s3_bucket.evals.bucket
}
