variable "staging_subscription" {
  description = "The staging plane's subscription: GitHub's identities live here."
  type        = string
}

variable "sandbox_subscriptions" {
  description = "The sandbox customer's two subscriptions, standing in for a workspace's shared accounts."
  type = object({
    nonprod = string
    prod    = string
  })
}

variable "location" {
  type    = string
  default = "eastus2"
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

variable "github_subject_ref" {
  description = "GitHub subject format for platform-foundation's environment runs (fix 1, D1): default (GitHub's), ref (repo, context and ref: the branch is in the subject), or both while switching."
  type        = string
  default     = "both"
  validation {
    condition     = contains(["default", "both", "ref"], var.github_subject_ref)
    error_message = "github_subject_ref is default, both or ref."
  }
}
