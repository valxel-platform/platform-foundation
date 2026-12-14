variable "subscription" {
  description = "The tools subscription (tofu/live/azure-org)."
  type        = string
}

variable "location" {
  description = "The production plane's region."
  type        = string
  default     = "eastus2"
}

variable "domain" {
  description = "The production tool's DNS name."
  type        = string
}

variable "admin_cidrs" {
  description = "Who may reach the cluster's API server and the Key Vaults."
  type        = map(string)
}

variable "admin_group_object_id" {
  description = "The Entra ID group that administers the production plane."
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
  description = "The chart's values this installation sets on top of the plane's (gitops/apps/valxel): sign-in (auth.*), the GitHub Apps' ids and slugs, gateway.toolKeySha256, the agent collector's image... Nothing secret: the chart's Secrets come from the tool's Key Vault (docs/tools-clusters.md)."
  type        = any
  default     = {}
}

variable "node_zones" {
  description = "Availability zones for the cluster's nodes: the ones the subscription allows for the node size (some subscriptions get fewer than three)."
  type        = list(string)
  default     = ["1", "2", "3"]
}

variable "operator_emails" {
  description = "Who hears when a platform component's heartbeat stops (docs/heartbeats.md): addresses, or a PagerDuty service's email integration address."
  type        = list(string)
  default     = []
}
