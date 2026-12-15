variable "location" {
  description = "Region for everything the plane holds, e.g. eastus."
  type        = string
}

variable "name" {
  description = "Prefix for what this creates (and the resource group's name), e.g. valxel-staging."
  type        = string
}

variable "domain" {
  description = "The plane's DNS zone; a public zone is made for it. A staging plane's tool is at its apex (e.g. sdlc.staging-gcp.valxel.dev); a tools plane's at sdlc.<domain>, beside OpenChoreo's api., console. and thunder. (e.g. gcp.valxel.dev)."
  type        = string
}

variable "network_cidrs" {
  description = "The VNet and its subnets, and the pod overlay range."
  type = object({
    vnet      = string
    nodes     = string
    endpoints = string
    postgres  = string
    pods      = string
    services  = string
    dns       = string
  })
  default = {
    vnet      = "10.60.0.0/16"
    nodes     = "10.60.0.0/20"
    endpoints = "10.60.16.0/24"
    postgres  = "10.60.17.0/24"
    pods      = "10.244.0.0/16"
    services  = "10.61.0.0/20"
    dns       = "10.61.0.10"
  }
}

variable "admin_cidrs" {
  description = "Who may reach the cluster's API server and the Key Vaults (authorized IP ranges): IPv4 CIDRs, as Key Vault firewalls take no IPv6."
  type        = map(string)
  validation {
    condition     = alltrue([for c in values(var.admin_cidrs) : can(cidrhost(c, 0)) && !strcontains(c, ":")])
    error_message = "admin_cidrs takes IPv4 CIDRs such as 203.0.113.7/32 (Key Vault firewalls refuse IPv6): curl -4 ifconfig.me gives this machine's."
  }
}

variable "admin_group_object_id" {
  description = "The Entra ID group whose members administer the cluster and the database (Entra RBAC; no local accounts)."
  type        = string
}

variable "kubernetes_version" {
  description = "AKS minor version. Empty (the default): AKS's default for new clusters, and the stable channel upgrades it, so a pinned minor never ages into one AKS offers only with LTS."
  type        = string
  default     = null
}

variable "node_vm_size" {
  description = "VM size of the system pool (the tool, gateway, sink, Kafka, egress proxy)."
  type        = string
  default     = "Standard_D4ds_v5"
}

variable "sandbox_vm_size" {
  description = "VM size of the Pod Sandboxing pool that runs agent sessions: a Generation 2 size with nested virtualization."
  type        = string
  default     = "Standard_D8ds_v5"
}

variable "sandbox_max_nodes" {
  description = "Most sandbox nodes: how many agent sessions can run at once."
  type        = number
  default     = 3
}

variable "acns" {
  description = "Advanced Container Networking Services (a priced AKS feature): Cilium FQDN policy as defence in depth on the egress proxy. Off: the proxy's allowlist is the only FQDN control."
  type        = bool
  default     = false
}

variable "database_sku" {
  description = "PostgreSQL flexible server SKU."
  type        = string
  default     = "GP_Standard_D2ds_v5"
}

variable "database_ha" {
  description = "Zone-redundant high availability: on in production."
  type        = bool
  default     = false
}

variable "retention_days" {
  description = "Days the archive and anchor blobs stay locked. The tool sets each blob's lock from VALXEL_CHECKPOINT_ARCHIVE_RETENTION_DAYS and VALXEL_AUDIT_ANCHOR_RETENTION_DAYS, and the sink from AUDIT_SINK_ARCHIVE_RETENTION_DAYS: change them together."
  type        = number
  default     = 2190
}

variable "namespace" {
  description = "The Kubernetes namespace the chart installs into."
  type        = string
  default     = "valxel"
}

variable "release" {
  description = "The Helm release name: the chart's service accounts are <release>, <release>-provisioner, <release>-audit-sink and <release>-llm-gateway."
  type        = string
  default     = "valxel"
}

variable "tags" {
  description = "Tags on everything this creates."
  type        = map(string)
  default     = {}
}

variable "foundry_resource_id" {
  description = "The Microsoft Foundry (AI Services) resource the gateway calls Claude through; empty: no grant (set when the deployment exists)."
  type        = string
  default     = ""
}

variable "github_app_key_versions" {
  description = "The imported GitHub App keys' versions (32 hex characters each), set after the import: until then helm_values leaves the key IDs empty."
  type        = object({ delivery = optional(string, ""), provisioner = optional(string, "") })
  default     = {}
}

variable "log_retention_days" {
  description = "Days the Log Analytics workspace keeps app logs and Application Insights traces (docs/retention.md). 30 to 730."
  type        = number
  default     = 90
  validation {
    condition     = var.log_retention_days >= 30 && var.log_retention_days <= 730
    error_message = "Log Analytics keeps 30 to 730 days."
  }
}

variable "mode" {
  description = "up or idle: everything exists (idle is the cluster and the database stopped, by scripts/staging.sh: Azure has no switch for it here). down: the NAT gateway, the cluster and the file share are gone; the database (stopped), network, Key Vaults, archives, identities, DNS and the egress address stay. A production plane stays up."
  type        = string
  default     = "up"
  validation {
    condition     = contains(["up", "idle", "down"], var.mode)
    error_message = "up, idle or down."
  }
}

variable "sku_tier" {
  description = "AKS tier: Standard (uptime SLA, about $73 a month) or Free (staging)."
  type        = string
  default     = "Standard"
  validation {
    condition     = contains(["Free", "Standard"], var.sku_tier)
    error_message = "Free or Standard."
  }
}

variable "files_quota_gb" {
  description = "The artifacts share's provisioned size (premium Files bills on it; 100 is the minimum)."
  type        = number
  default     = 1024
}

variable "deletion_protection" {
  description = "A delete lock on the database. Off for staging, whose plane is rebuilt around it."
  type        = bool
  default     = true
}

variable "gitops" {
  description = "Flux runs this plane's cluster (tofu/modules/flux, gitops/clusters/tools/azure): managed identities for its External Secrets (the tool's Key Vault's secrets) and its cert-manager and external-dns (the tool's DNS zone)."
  type        = bool
  default     = false
}

variable "node_zones" {
  description = "Availability zones for the node pools. A subscription may offer a VM size in fewer than the region's three (az vm list-skus --location <region> --size <size> --query \"[].restrictions\"): give it the zones it allows."
  type        = list(string)
  default     = ["1", "2", "3"]
  validation {
    condition     = length(var.node_zones) > 0 && alltrue([for z in var.node_zones : contains(["1", "2", "3"], z)])
    error_message = "node_zones: one or more of \"1\", \"2\", \"3\"."
  }
}

variable "report_readers" {
  description = "Principal ids that read the reports in the rehearsal container (with gitops): a release PR check's identity, or a staging plane's release identity."
  type        = list(string)
  default     = []
}

variable "operator_emails" {
  description = "Who hears when a platform component's heartbeat stops (docs/heartbeats.md): addresses, or a PagerDuty service's email integration address."
  type        = list(string)
  default     = []
}
