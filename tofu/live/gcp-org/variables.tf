variable "org_id" {
  description = "The organization's numeric ID: gcloud organizations list"
  type        = string
}

variable "admin_project" {
  description = "The project holding this stack's state and paying for organization-level API quota (scripts/bootstrap-gcp-org.sh makes it)."
  type        = string
}

variable "billing_account" {
  description = "The billing account the projects are on."
  type        = string
}

variable "billed_projects" {
  description = "Projects linked to the billing account; a new billing account takes only a few projects until Google raises its quota."
  type        = list(string)
  default     = ["security", "tools", "nonprod", "prod"]
}

variable "suffix" {
  description = "Project IDs are global: valxel-<project>-<suffix>."
  type        = string
}

variable "monthly_budgets_usd" {
  description = "Monthly budget alert per project (security, tools, nonprod, prod); 50 if not given."
  type        = map(number)
  default     = {}
}

variable "allowed_locations" {
  type    = list(string)
  default = ["in:us-locations"]
}

variable "allowed_customer_ids" {
  description = "Cloud Identity or Workspace customer IDs whose identities may be granted roles; empty leaves the policy off."
  type        = list(string)
  default     = []
}

variable "lock_audit_bucket" {
  description = "Lock the audit log bucket's retention for good."
  type        = bool
  default     = false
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

variable "github_subject_ref" {
  description = "GitHub subject format for platform-foundation's environment runs (fix 1, D1): default (GitHub's), ref (repo, context and ref: the branch is in the subject), or both while switching."
  type        = string
  default     = "both"
  validation {
    condition     = contains(["default", "both", "ref"], var.github_subject_ref)
    error_message = "github_subject_ref is default, both or ref."
  }
}
