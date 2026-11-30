output "agentic_sdlc_secrets" {
  description = "agentic-sdlc's Actions secrets for the nightly job (secrets: the repository and its run logs are public): gh secret set <NAME> -R valxel-platform/agentic-sdlc -b <value>"
  value       = module.conformance.secrets
}

output "platform_foundation_secrets" {
  description = "Actions secrets for platform-foundation's staging workflows (scripts/bootstrap-aws-sandbox.sh sets them)."
  value = {
    AWS_STAGING_RELEASE_ROLE_ARN = "arn:aws:iam::${var.accounts.staging}:role/valxel-foundation-apply"
    AWS_STAGING_REGION           = var.region
    AWS_SANDBOX_RELEASE_ROLES    = join(",", [aws_iam_role.release_nonprod.arn, aws_iam_role.release_prod.arn])
  }
}
