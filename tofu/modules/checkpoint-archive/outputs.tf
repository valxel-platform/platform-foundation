output "bucket" {
  value = aws_s3_bucket.checkpoints.bucket
}

output "tool_statements" {
  description = "What the SDLC tool's pod role adds: write files with their retention, nothing else."
  value = [
    { Effect = "Allow", Action = ["s3:PutObject", "s3:PutObjectRetention"], Resource = "${aws_s3_bucket.checkpoints.arn}/*" },
    { Effect = "Allow", Action = ["kms:GenerateDataKey"], Resource = var.kms_key_arn },
  ]
}

output "cluster_vars" {
  description = "What the gitops manifests substitute."
  value = {
    checkpoint_archive_bucket         = aws_s3_bucket.checkpoints.bucket
    checkpoint_archive_retention_days = tostring(var.retention_days)
  }
}
