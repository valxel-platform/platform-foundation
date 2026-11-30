output "agentic_sdlc_secrets" {
  description = "agentic-sdlc's Actions secrets for the nightly job (secrets: the repository and its run logs are public): gh secret set <NAME> -R valxel-platform/agentic-sdlc -b <value>"
  value       = module.conformance.secrets
}
