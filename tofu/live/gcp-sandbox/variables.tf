variable "staging_project" {
  description = "The staging plane's project: GitHub's pool and identities live here."
  type        = string
}

variable "sandbox_projects" {
  description = "The sandbox customer's two projects, standing in for a workspace's shared accounts."
  type = object({
    nonprod = string
    prod    = string
  })
}

variable "region" {
  type    = string
  default = "us-central1"
}

variable "github_owner_id" {
  description = "valxel-platform's numeric ID: gh api orgs/valxel-platform --jq .id"
  type        = string
}

variable "repository_ids" {
  description = "agentic-sdlc's and platform-foundation's numeric IDs: gh api repos/valxel-platform/<repo> --jq .id"
  type = object({
    agentic-sdlc        = string
    platform-foundation = string
  })
}

variable "staging_tool_service_account" {
  description = "The staging tool's service account (tofu/live/gcp-staging: valxel-staging-tool@<project>.iam.gserviceaccount.com), which reads the billing export."
  type        = string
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
