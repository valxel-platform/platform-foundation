variable "project" {
  description = "The tools project (tofu/live/gcp-org's projects.tools)."
  type        = string
}

variable "region" {
  type    = string
  default = "us-central1"
}

variable "domain" {
  description = "The production tool's DNS name."
  type        = string
}

variable "admin_cidrs" {
  description = "Who may reach the cluster's control plane besides the promotion job (GKE DNS endpoint)."
  type        = map(string)
}

variable "database_tier" {
  description = "Cloud SQL's machine; staging's default, db-custom-2-7680, to start."
  type        = string
  default     = "db-custom-2-7680"
}

variable "sandbox_max_nodes" {
  description = "Most nodes the agent sessions' pool grows to."
  type        = number
  default     = 3
}
