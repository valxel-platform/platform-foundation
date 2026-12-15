variable "subscription" {
  description = "The staging plane's subscription."
  type        = string
}

variable "location" {
  description = "The staging plane's region."
  type        = string
  default     = "eastus2"
}

variable "domain" {
  description = "The staging tool's DNS name."
  type        = string
}

variable "admin_cidrs" {
  description = "Who may reach the cluster's API server and the Key Vaults."
  type        = map(string)
}

variable "admin_group_object_id" {
  description = "The Entra ID group that administers the staging plane."
  type        = string
}

variable "foundry_resource_id" {
  description = "The Microsoft Foundry resource with the Claude deployments; empty until it exists."
  type        = string
  default     = ""
}

variable "github_app_key_versions" {
  description = "The imported GitHub App keys' versions (second apply, docs/azure-staging.md step 4)."
  type        = object({ delivery = optional(string, ""), provisioner = optional(string, "") })
  default     = {}
}

variable "mode" {
  description = "up, idle or down (tofu/modules: var.mode). scripts/staging.sh sets it; don't apply this stack any other way between runs."
  type        = string
  default     = "up"
}

variable "node_zones" {
  description = "Availability zones for the cluster's nodes: the ones the subscription allows for the node size (some subscriptions get fewer than three)."
  type        = list(string)
  default     = ["1", "2", "3"]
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

variable "release_principal_id" {
  description = "The release identity's principal id (tofu/live/azure-sandbox): the release pipeline signs in as it and reads the corpus evals' reports."
  type        = string
  default     = ""
}

variable "operator_emails" {
  description = "Who hears when a platform component's heartbeat stops (docs/heartbeats.md): addresses, or a PagerDuty service's email integration address."
  type        = list(string)
  default     = []
}
