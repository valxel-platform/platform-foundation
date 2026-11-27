variable "env" {
  description = "The account's job: security, tools, nonprod, prod."
  type        = string
}

variable "data_class" {
  description = "The most sensitive data the account holds (general, phi, payments)."
  type        = string
  default     = "general"
  validation {
    condition     = contains(["general", "phi", "payments"], var.data_class)
    error_message = "data_class is general, phi or payments."
  }
}

variable "products" {
  description = "Products that run in this account; each gets its own KMS key (alias/valxel-<product>)."
  type        = list(string)
  default     = []
}

variable "zone_name" {
  description = "DNS subdomain this account owns (e.g. nonprod.valxel.com); empty for none."
  type        = string
  default     = ""
}

variable "pull_through_registries" {
  description = "ECR prefix -> upstream registry for the image cache."
  type        = map(string)
  default = {
    "quay"     = "quay.io"
    "k8s"      = "registry.k8s.io"
    "ecr-pub"  = "public.ecr.aws"
    "ghcr-pub" = "ghcr.io"
  }
}

variable "monthly_budget_usd" {
  description = "Monthly cost budget; 80% actual and 100% forecast tell the SDLC tool."
  type        = number
}

variable "tool_signals_url" {
  description = "The SDLC tool's budget signal URL (https://<tool>/api/signals/aws-budget?token=...); empty until the tool runs."
  type        = string
  default     = ""
  sensitive   = true
}

variable "github_repo" {
  description = "The repo whose GitHub Actions plan and apply this account."
  type        = string
  default     = "valxel-platform/platform-foundation"
}

variable "trail_for_organization" {
  description = "Security account only: the organization id whose trail this account keeps."
  type        = string
  default     = ""
}

variable "trail_retention_days" {
  description = "How long audit logs are kept (and locked)."
  type        = number
  default     = 2555 # seven years: HIPAA documentation retention is six
}

variable "tool_role_arn" {
  description = "The SDLC tool's role (tools account); it may assume valxel-sdlc-inventory here to read inventory and costs. Empty for none."
  type        = string
  default     = ""
}

variable "grafana_role_arn" {
  description = "The tools cluster's Grafana role; it may assume valxel-grafana-reader here to query app metrics with PromQL. Empty for none."
  type        = string
  default     = ""
}
