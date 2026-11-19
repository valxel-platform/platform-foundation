output "bucket" {
  value = aws_s3_bucket.checkpoints.bucket
}

output "tool_statements" {
  description = "What the SDLC tool's pod role adds: write files with their retention and tags, nothing else."
  value = [
    { Effect = "Allow", Action = ["s3:PutObject", "s3:PutObjectRetention", "s3:PutObjectTagging"], Resource = "${aws_s3_bucket.checkpoints.arn}/checkpoints/*" },
    # Only data keys that carry a workspace and a product: a file always says whose it is.
    {
      Effect   = "Allow"
      Action   = ["kms:GenerateDataKey"]
      Resource = var.kms_key_arn
      Condition = {
        Null = { "kms:EncryptionContext:valxel:workspace" = "false", "kms:EncryptionContext:valxel:product" = "false" }
      }
    },
  ]
}

output "cluster_vars" {
  description = "What the gitops manifests substitute."
  value = {
    checkpoint_archive_bucket = aws_s3_bucket.checkpoints.bucket
  }
}

output "reader_policy_arn" {
  description = "Attach to an investigator's role or permission set, tagged valxel-workspace=<workspace>."
  value       = aws_iam_policy.reader.arn
}
