variable "subscriptions" {
  description = "The four subscriptions by role (security, tools, nonprod, prod)."
  type = object({
    security = string
    tools    = string
    nonprod  = string
    prod     = string
  })
}

variable "sandbox_subscriptions" {
  description = "Staging's and the sandbox customer's subscriptions, once Azure staging is set up."
  type        = list(string)
  default     = []
}

variable "location" {
  type    = string
  default = "eastus2"
}

variable "monthly_budgets_usd" {
  type    = map(number)
  default = {}
}

variable "budget_email" {
  description = "Who the budget alerts go to."
  type        = string
}

variable "github_org" {
  type    = string
  default = "valxel-platform"
}

variable "github_owner_id" {
  description = "The GitHub organization's numeric ID: gh api orgs/<org> --jq .id"
  type        = string
}

variable "repository_ids" {
  description = "Repositories' numeric IDs: gh api repos/<org>/<repo> --jq .id"
  type        = map(string)
}

variable "github_subject_ids" {
  description = "Whether the GitHub organization's OIDC subjects carry IDs (immutable subject claims)."
  type        = bool
  default     = true
}
