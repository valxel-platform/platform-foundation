variable "accounts" {
  description = "The sandbox OU's accounts (tofu/live/aws-org's account_ids: staging, sandbox-nonprod, sandbox-prod)."
  type = object({
    staging = string
    nonprod = string
    prod    = string
  })
}

variable "region" {
  type    = string
  default = "us-east-1"
}

variable "github_org" {
  type    = string
  default = "valxel-platform"
}

variable "budget_email" {
  description = "Who the budget alerts go to."
  type        = string
}

variable "monthly_budget_usd" {
  type    = number
  default = 150
}

variable "github_owner_id" {
  description = "The GitHub organization's numeric ID: gh api orgs/<org> --jq .id"
  type        = string
}

variable "repository_ids" {
  description = "agentic-sdlc's and platform-foundation's numeric IDs: gh api repos/<org>/<repo> --jq .id"
  type = object({
    agentic-sdlc        = string
    platform-foundation = string
  })
}

variable "github_subject_ids" {
  description = "Whether the GitHub organization's OIDC subjects carry IDs, repo:<org>@<org id>/<repo>@<repo id>:..., as valxel-platform's do (GitHub's immutable subject claims); false for the plain repo:<org>/<repo>:... ."
  type        = bool
  default     = true
}
