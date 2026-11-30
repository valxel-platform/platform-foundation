output "secrets" {
  description = "agentic-sdlc's Actions secrets for the nightly job's AWS run."
  value = {
    AWS_CONFORMANCE_ROLE_ARN = aws_iam_role.nightly.arn
    AWS_CONFORMANCE_REGION   = local.region
    AWS_CONFORMANCE_KEY      = aws_kms_key.signing.arn
    AWS_CONFORMANCE_BUCKET   = aws_s3_bucket.locked.bucket
    AWS_SANDBOX_ACCOUNT      = local.account
  }
}
