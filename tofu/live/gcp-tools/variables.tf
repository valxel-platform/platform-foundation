variable "project" {
  description = "The tools project (tofu/live/gcp-org's projects.tools)."
  type        = string
}

variable "workspace_project" {
  description = "gcp-org's workspaces project (its projects output): each customer workspace's own service account lives there (agentic-sdlc ADR 0014)."
  type        = string
  default     = ""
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

variable "acme_email" {
  description = "Let's Encrypt's contact for the tool's certificate."
  type        = string
}

variable "chart_values" {
  description = "The chart's values this installation sets on top of the plane's (gitops/apps/valxel): sign-in (auth.*), the GitHub Apps' ids and slugs, gateway.toolKeySha256, the agent collector's image... Nothing secret: the chart's Secrets come from Secret Manager (docs/tools-clusters.md)."
  type        = any
  default     = {}
}

variable "operator_emails" {
  description = "Who hears when a platform component's heartbeat stops (docs/heartbeats.md): addresses, or a PagerDuty service's email integration address."
  type        = list(string)
  default     = []
}
