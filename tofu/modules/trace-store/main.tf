# Where traces of agents' work are kept (the SDLC tool's sessions; valxel-platform/agentic-sdlc,
# valxel_sdlc/telemetry.py). The OTel collector (gitops/apps/agent-observability) routes them:
#   - structure (spans without content) to X-Ray, events to the log group below;
#   - everything the data class allows to the self-hosted Langfuse, whose blobs live in the bucket below
#     (its traces themselves are in ClickHouse on the cluster, its projects and datasets in RDS).
# Both pod roles are outputs; the stack passes them to the cluster as extra pod roles.

terraform {
  required_version = ">= 1.10"
  required_providers {
    aws = { source = "hashicorp/aws", version = "~> 6.0" }
  }
}

data "aws_caller_identity" "current" {}

locals {
  account = data.aws_caller_identity.current.account_id
  bucket  = "${var.name}-langfuse-${local.account}"
}

# ---------------------------------------------------------------- Langfuse's blobs (events, media, exports)

resource "aws_s3_bucket" "langfuse" {
  bucket        = local.bucket
  force_destroy = false
  tags          = var.tags
}

resource "aws_s3_bucket_versioning" "langfuse" {
  bucket = aws_s3_bucket.langfuse.id
  versioning_configuration {
    status = "Enabled"
  }
}

resource "aws_s3_bucket_server_side_encryption_configuration" "langfuse" {
  bucket = aws_s3_bucket.langfuse.id
  rule {
    apply_server_side_encryption_by_default {
      sse_algorithm     = "aws:kms"
      kms_master_key_id = var.kms_key_arn
    }
    bucket_key_enabled = true
  }
}

# Content is kept briefly; what people curate into eval datasets lives in Langfuse's database.
resource "aws_s3_bucket_lifecycle_configuration" "langfuse" {
  bucket = aws_s3_bucket.langfuse.id
  rule {
    id     = "events"
    status = "Enabled"
    filter {
      prefix = "events/"
    }
    expiration {
      days = var.content_days
    }
    noncurrent_version_expiration {
      noncurrent_days = 1
    }
  }
  rule {
    id     = "media"
    status = "Enabled"
    filter {
      prefix = "media/"
    }
    expiration {
      days = var.content_days
    }
    noncurrent_version_expiration {
      noncurrent_days = 1
    }
  }
  rule {
    id     = "exports"
    status = "Enabled"
    filter {
      prefix = "exports/"
    }
    expiration {
      days = var.export_days
    }
    noncurrent_version_expiration {
      noncurrent_days = 1
    }
  }
  rule {
    id     = "uploads"
    status = "Enabled"
    filter {}
    abort_incomplete_multipart_upload {
      days_after_initiation = 2
    }
  }
}

resource "aws_s3_bucket_public_access_block" "langfuse" {
  bucket                  = aws_s3_bucket.langfuse.id
  block_public_acls       = true
  block_public_policy     = true
  ignore_public_acls      = true
  restrict_public_buckets = true
}

resource "aws_s3_bucket_policy" "langfuse" {
  bucket = aws_s3_bucket.langfuse.id
  policy = jsonencode({
    Version = "2012-10-17"
    Statement = [{
      Sid       = "TlsOnly"
      Effect    = "Deny"
      Principal = "*"
      Action    = "s3:*"
      Resource  = [aws_s3_bucket.langfuse.arn, "${aws_s3_bucket.langfuse.arn}/*"]
      Condition = { Bool = { "aws:SecureTransport" = "false" } }
    }]
  })
  depends_on = [aws_s3_bucket_public_access_block.langfuse]
}

# ---------------------------------------------------------------- agent events (structure only)

resource "aws_cloudwatch_log_group" "agent_events" {
  name              = "/valxel/${var.name}/agent-events"
  retention_in_days = var.structure_days
  kms_key_id        = var.kms_key_arn
  tags              = var.tags
}

# ---------------------------------------------------------------- pod roles

locals {
  pod_roles = {
    # Langfuse's web and worker read and write the bucket.
    "langfuse" = {
      namespace       = "langfuse"
      service_account = "langfuse"
      managed         = []
      inline = jsonencode({ Version = "2012-10-17", Statement = [
        { Effect = "Allow", Action = ["s3:ListBucket"], Resource = aws_s3_bucket.langfuse.arn },
        { Effect = "Allow", Action = ["s3:GetObject", "s3:PutObject", "s3:DeleteObject"], Resource = "${aws_s3_bucket.langfuse.arn}/*" },
        { Effect = "Allow", Action = ["kms:Decrypt", "kms:GenerateDataKey"], Resource = var.kms_key_arn },
      ] })
    }
    # The collector sends spans to X-Ray's OTLP endpoint and events to the log group.
    "otel-collector" = {
      namespace       = "agent-observability"
      service_account = "otel-collector"
      managed         = []
      inline = jsonencode({ Version = "2012-10-17", Statement = [
        { Effect = "Allow", Action = ["xray:PutSpans", "xray:PutSpansForIndexing", "xray:PutTraceSegments", "xray:PutTelemetryRecords"], Resource = "*" },
        { Effect = "Allow", Action = ["logs:CreateLogStream", "logs:PutLogEvents", "logs:DescribeLogStreams"],
        Resource = [aws_cloudwatch_log_group.agent_events.arn, "${aws_cloudwatch_log_group.agent_events.arn}:*"] },
        # The platform's own metrics over CloudWatch's OTLP endpoint (ADR 0013, O1), which also covers
        # the ValxelAgents namespace this used to be pinned to. OTLP metrics carry no CloudWatch
        # namespace for a condition to pin, and PutMetricData has no resource to name, so nothing
        # narrower works; this account holds only the platform's metrics.
        { Effect = "Allow", Action = ["cloudwatch:PutMetricData"], Resource = "*" },
      ] })
    }
  }
}
