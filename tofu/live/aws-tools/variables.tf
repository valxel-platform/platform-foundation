variable "region" {
  type    = string
  default = "us-east-1"
}

variable "dr_region" {
  type    = string
  default = "us-west-2"
}

variable "production" {
  type    = bool
  default = false
}

variable "data_plane" {
  type    = bool
  default = true
}

variable "data_class" {
  type    = string
  default = "general"
}

variable "products" {
  type    = list(string)
  default = []
}

variable "domain" {
  type = string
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
  type = map(string)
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
  type = map(object({
    database       = string
    instance_class = string
  }))
  default = {}
}

variable "dr_kms_key_arn" {
  type    = string
  default = ""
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
  description = "The tools cluster's Grafana role (valxel-<cluster>-grafana in the tools account), which may query this account's app metrics."
  type        = string
  default     = ""
}

variable "cluster_vars" {
  type    = map(string)
  default = {}
}

variable "chart_values" {
  description = "The chart's values this installation sets on top of the stack's (gitops/apps/valxel): sign-in (auth.*), the GitHub Apps' ids and slugs, gateway.toolKeySha256... Nothing secret: the chart's Secrets come from Secrets Manager (docs/tools-clusters.md)."
  type        = any
  default     = {}
}

variable "github_subject_ref" {
  description = "GitHub subject format for platform-foundation's runs (fix 1, D1, docs/clouds.md): default, both while switching, or ref."
  type        = string
  default     = "both"
}

variable "operator_emails" {
  description = "Who hears when a platform component stops or a platform database alarms (docs/heartbeats.md): addresses, or a PagerDuty service's email integration address."
  type        = list(string)
  default     = []
}
