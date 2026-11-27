# MLflow for a product environment plane (docs/mlflow.md): where its agents' traces go, stage 1 of
# the agent-observability plan (Langfuse for a product once it needs more). The server runs in the
# cluster (gitops/apps/mlflow); its runs, experiments and trace spans are in the cluster's RDS
# (databases.mlflow), and its artifacts in the bucket below. The pod role is an output; the stack
# passes it to the cluster as an extra pod role.

terraform {
  required_version = ">= 1.10"
  required_providers {
    aws = { source = "hashicorp/aws", version = "~> 6.0" }
  }
}

data "aws_caller_identity" "current" {}

locals {
  bucket = "${var.name}-mlflow-${data.aws_caller_identity.current.account_id}"
  pod_roles = {
    # The MLflow server, and its nightly retention job (same service account): the bucket only.
    "mlflow" = {
      namespace       = "mlflow"
      service_account = "mlflow"
      managed         = []
      inline = jsonencode({ Version = "2012-10-17", Statement = [
        { Effect = "Allow", Action = ["s3:ListBucket"], Resource = aws_s3_bucket.mlflow.arn },
        { Effect = "Allow", Action = ["s3:GetObject", "s3:PutObject", "s3:DeleteObject"], Resource = "${aws_s3_bucket.mlflow.arn}/*" },
        { Effect = "Allow", Action = ["kms:Decrypt", "kms:GenerateDataKey"], Resource = var.kms_key_arn },
      ] })
    }
  }
}

resource "aws_s3_bucket" "mlflow" {
  bucket        = local.bucket
  force_destroy = false
  tags          = var.tags
}

resource "aws_s3_bucket_versioning" "mlflow" {
  bucket = aws_s3_bucket.mlflow.id
  versioning_configuration {
    status = "Enabled"
  }
}

resource "aws_s3_bucket_server_side_encryption_configuration" "mlflow" {
  bucket = aws_s3_bucket.mlflow.id
  rule {
    apply_server_side_encryption_by_default {
      sse_algorithm     = "aws:kms"
      kms_master_key_id = var.kms_key_arn
    }
    bucket_key_enabled = true
  }
}

# Trace artifacts follow the traces' retention (docs/retention.md); the nightly job deletes the
# traces themselves, and this catches anything it leaves.
resource "aws_s3_bucket_lifecycle_configuration" "mlflow" {
  bucket = aws_s3_bucket.mlflow.id
  rule {
    id     = "traces"
    status = "Enabled"
    filter {
      prefix = "traces/"
    }
    expiration {
      days = var.trace_days + 7
    }
    noncurrent_version_expiration {
      noncurrent_days = 1
    }
  }
  rule {
    id     = "versions"
    status = "Enabled"
    filter {}
    noncurrent_version_expiration {
      noncurrent_days = 30
    }
    abort_incomplete_multipart_upload {
      days_after_initiation = 2
    }
  }
}

resource "aws_s3_bucket_public_access_block" "mlflow" {
  bucket                  = aws_s3_bucket.mlflow.id
  block_public_acls       = true
  block_public_policy     = true
  ignore_public_acls      = true
  restrict_public_buckets = true
}

resource "aws_s3_bucket_policy" "mlflow" {
  bucket = aws_s3_bucket.mlflow.id
  policy = jsonencode({
    Version = "2012-10-17"
    Statement = [{
      Sid       = "TlsOnly"
      Effect    = "Deny"
      Principal = "*"
      Action    = "s3:*"
      Resource  = [aws_s3_bucket.mlflow.arn, "${aws_s3_bucket.mlflow.arn}/*"]
      Condition = { Bool = { "aws:SecureTransport" = "false" } }
    }]
  })
}
