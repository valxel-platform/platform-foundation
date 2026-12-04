variable "project" {
  description = "The project that holds the pool and the service accounts (they may be granted roles in other projects)."
  type        = string
}

variable "pool_id" {
  description = "The workload identity pool's ID."
  type        = string
  default     = "github"
}

variable "github_owner" {
  description = "The GitHub organization's name (for descriptions)."
  type        = string
  default     = "valxel-platform"
}

variable "github_owner_id" {
  description = "The organization's numeric ID: gh api orgs/<org> --jq .id"
  type        = string
}

variable "repository_ids" {
  description = "Repositories whose workflows may sign in, by name: their numeric IDs (gh api repos/<org>/<repo> --jq .id)."
  type        = map(string)
}

variable "identities" {
  description = "Service accounts (gh-<key>) and the token subjects that may act as each."
  type = map(object({
    description = string
    subjects    = list(string)
  }))
}

variable "refs" {
  description = "The only git refs whose runs may sign in (fix 1: a run on another branch is refused even in an environment that allowed it)."
  type        = list(string)
  default     = ["refs/heads/main"]
}
