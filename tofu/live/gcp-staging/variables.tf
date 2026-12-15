variable "project" {
  description = "The staging plane's project."
  type        = string
}

variable "region" {
  description = "The staging plane's region."
  type        = string
  default     = "us-central1"
}

variable "domain" {
  description = "The staging tool's DNS name."
  type        = string
}

variable "admin_cidrs" {
  description = "Who may reach the cluster's control plane (the release run's runner reaches it through the GKE DNS endpoint or an allowed range)."
  type        = map(string)
}

variable "mode" {
  description = "up, idle or down (tofu/modules: var.mode). scripts/staging.sh sets it; don't apply this stack any other way between runs."
  type        = string
  default     = "up"
}

variable "gitops_branch" {
  description = "The branch Flux syncs: the release branch, so each run installs the proposed release (the release pipeline, .github/workflows/rehearsal.yml)."
  type        = string
  default     = "release/valxel-images"
}

variable "acme_email" {
  description = "Let's Encrypt's contact for the staging tool's certificate."
  type        = string
  default     = ""
}

variable "chart_values" {
  description = "The chart's values this staging installation sets on top of the plane's (gitops/apps/valxel): sign-in, the GitHub Apps' ids, the gateway's key hashes (gateway.eval for the corpus evals). Nothing secret."
  type        = any
  default     = {}
}

variable "operator_emails" {
  description = "Who hears when a platform component's heartbeat stops (docs/heartbeats.md): addresses, or a PagerDuty service's email integration address."
  type        = list(string)
  default     = []
}
