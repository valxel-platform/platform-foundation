variable "env" {
  description = "tools, nonprod, prod or staging: names the cluster (valxel-<env>) and its gitops directory (tools and staging: gitops/clusters/<env>/aws)."
  type        = string
}

variable "production" {
  description = "Production sizing: a NAT gateway per zone, private endpoints, Multi-AZ databases, longer backups, deletion protection."
  type        = bool
  default     = false
}

variable "data_plane" {
  description = "An OpenChoreo data plane (runs products; Crossplane builds their AWS resources)."
  type        = bool
  default     = true
}

variable "data_class" {
  type    = string
  default = "general"
}

variable "products" {
  description = "Products that run here; each gets a KMS key."
  type        = list(string)
  default     = []
}

variable "domain" {
  description = "The account's DNS subdomain, e.g. nonprod.valxel.com."
  type        = string
}

variable "vpc_cidr" {
  type = string
}

variable "kubernetes_version" {
  type    = string
  default = "1.35"
}

variable "api_allowed_cidrs" {
  type    = list(string)
  default = []
}

variable "admin_role_arns" {
  description = "Cluster admins (the IAM Identity Center administrator role in this account)."
  type        = map(string)
}

variable "system_instance_types" {
  type    = list(string)
  default = ["t3.large"]
}

variable "system_nodes" {
  type    = number
  default = 2
}

variable "databases" {
  description = "Platform databases: name -> database name and instance class."
  type = map(object({
    database       = string
    instance_class = string
  }))
  default = {}
}

variable "dr_kms_key_arn" {
  description = "A KMS key in the disaster-recovery region; set it to replicate database backups there."
  type        = string
  default     = ""
}

variable "monthly_budget_usd" {
  type = number
}

variable "tool_signals_url" {
  type      = string
  default   = ""
  sensitive = true
}

variable "tool_role_arn" {
  type    = string
  default = ""
}

variable "grafana_role_arn" {
  description = "The tools cluster's Grafana role, which may query this account's app metrics (docs/grafana.md)."
  type        = string
  default     = ""
}

variable "extra_pod_roles" {
  type = map(object({
    namespace       = string
    service_account = string
    managed         = list(string)
    inline          = string
  }))
  default = {}
}

variable "cluster_vars" {
  type    = map(string)
  default = {}
}

variable "node_cpu_limit" {
  description = "Most vCPUs Karpenter may run in this cluster (a cost ceiling)."
  type        = number
  default     = 64
}

variable "shared_files" {
  description = "A shared, encrypted, backed-up EFS file system and the EFS CSI driver (the tools cluster: the SDLC tool's artifacts)."
  type        = bool
  default     = false
}

variable "mode" {
  description = "up, idle or down (staging's lifecycle, docs/staging-runs.md): down removes the cluster and shared files, idle keeps the cluster with no system nodes. tools, nonprod and prod stay up."
  type        = string
  default     = "up"
  validation {
    condition     = contains(["up", "idle", "down"], var.mode)
    error_message = "mode is up, idle or down."
  }
}

variable "github_environment" {
  description = "The GitHub environment whose runs may apply this account (aws-tools for the tools account). Empty: env."
  type        = string
  default     = ""
}

variable "github_subject_ref" {
  description = "GitHub subject format for platform-foundation's runs (fix 1, D1): default, both while switching, or ref."
  type        = string
  default     = "both"
  validation {
    condition     = contains(["default", "both", "ref"], var.github_subject_ref)
    error_message = "github_subject_ref is default, both or ref."
  }
}

variable "gitops_branch" {
  description = "The branch of platform-foundation Flux syncs: main, or for a staging plane the release branch (release/valxel-images), so staging installs the proposed release."
  type        = string
  default     = "main"
}

variable "operator_emails" {
  description = "Who hears when a platform component stops (heartbeats) or a platform database alarms: addresses, or a PagerDuty service's email integration address. Each confirms SNS's first message."
  type        = list(string)
  default     = []
}
