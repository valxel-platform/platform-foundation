# The audit chains' heads: the SDLC tool writes each chain's latest hash here, under Object Lock, so
# a rewritten database can't also rewrite what it is checked against (the chart's
# archives.auditAnchorBucket; agentic-sdlc ADR 0008, "the record can't be quietly changed").
resource "aws_s3_bucket" "anchors" {
  bucket              = "${var.name}-anchors-${data.aws_caller_identity.current.account_id}"
  object_lock_enabled = true # each head's retention is set by the tool as it writes it
  force_destroy       = false
  tags                = var.tags
}

resource "aws_s3_bucket_versioning" "anchors" {
  bucket = aws_s3_bucket.anchors.id
  versioning_configuration {
    status = "Enabled"
  }
}

resource "aws_s3_bucket_server_side_encryption_configuration" "anchors" {
  bucket = aws_s3_bucket.anchors.id
  rule {
    apply_server_side_encryption_by_default {
      sse_algorithm     = "aws:kms"
      kms_master_key_id = var.kms_key_arn
    }
    bucket_key_enabled = true
  }
}

# Heads are kept by Object Lock; once their retention ends, they go after the same time again.
resource "aws_s3_bucket_lifecycle_configuration" "anchors" {
  bucket = aws_s3_bucket.anchors.id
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

resource "aws_s3_bucket_public_access_block" "anchors" {
  bucket                  = aws_s3_bucket.anchors.id
  block_public_acls       = true
  block_public_policy     = true
  ignore_public_acls      = true
  restrict_public_buckets = true
}

resource "aws_s3_bucket_policy" "anchors" {
  bucket = aws_s3_bucket.anchors.id
  policy = jsonencode({
    Version = "2012-10-17"
    Statement = [{
      Sid       = "TlsOnly"
      Effect    = "Deny"
      Principal = "*"
      Action    = "s3:*"
      Resource  = [aws_s3_bucket.anchors.arn, "${aws_s3_bucket.anchors.arn}/*"]
      Condition = { Bool = { "aws:SecureTransport" = "false" } }
    }]
  })
  depends_on = [aws_s3_bucket_public_access_block.anchors]
}

output "anchor_bucket" {
  value = aws_s3_bucket.anchors.bucket
}

output "tool_statements" {
  description = "What the SDLC tool's pod role adds: write and read the chains' heads with their retention; never delete."
  value = [
    { Effect = "Allow", Action = ["s3:ListBucket"], Resource = aws_s3_bucket.anchors.arn },
    { Effect = "Allow", Action = ["s3:PutObject", "s3:PutObjectRetention", "s3:GetObject"], Resource = "${aws_s3_bucket.anchors.arn}/*" },
    { Effect = "Allow", Action = ["kms:GenerateDataKey", "kms:Decrypt"], Resource = var.kms_key_arn },
  ]
}
