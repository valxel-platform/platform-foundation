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
