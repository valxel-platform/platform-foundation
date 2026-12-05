variable "path" {
  description = "gitops/clusters/<path> this cluster syncs, e.g. tools/gcp."
  type        = string
}

variable "cluster_vars" {
  description = "The cluster-vars ConfigMap: what the manifests in gitops/ substitute. Strings only; nothing secret."
  type        = map(string)
}

variable "chart_values" {
  description = "The chart's values the cloud module decides (its chart_values output), for a cluster that runs the tool's chart; null for none."
  type        = any
  default     = null
}

variable "installation_values" {
  description = "The chart's values this installation sets on top (sign-in, the GitHub Apps' ids, the gateway's key hash...): merged after chart_values. Nothing secret."
  type        = any
  default     = {}
}

variable "gitops_repo_url" {
  description = "The repository Flux syncs."
  type        = string
  default     = "https://github.com/valxel-platform/platform-foundation"
}

variable "gitops_branch" {
  type    = string
  default = "main"
}

variable "flux_chart_version" {
  description = "fluxcd-community/flux2 chart."
  type        = string
  default     = "2.20.0"
}

variable "flux_sync_chart_version" {
  description = "fluxcd-community/flux2-sync chart."
  type        = string
  default     = "1.16.0"
}
