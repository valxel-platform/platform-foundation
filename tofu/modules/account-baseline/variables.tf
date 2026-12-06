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

variable "github_environment" {
  description = "The GitHub environment whose runs may use valxel-foundation-apply here (aws-tools for the tools account). Empty: the account's env."
  type        = string
  default     = ""
}

variable "github_repo_ids" {
  description = "The organization's and repository's numeric IDs (gh api orgs/<org> --jq .id; gh api repos/<org>/<repo> --jq .id), for GitHub's immutable subject claims: repo:<org>@<org id>/<repo>@<repo id>:... . null for an organization with plain subjects. GitHub's IDs aren't secret."
  type = object({
    owner      = string
    repository = string
  })
  default = { owner = "350815377", repository = "1452194669" } # valxel-platform/platform-foundation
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
  description = "The tools cluster's Grafana role; it may assume valxel/valxel-<grafana_workspace>-grafana-reader here to query app metrics with PromQL. Empty for none."
  type        = string
  default     = ""
}

variable "grafana_workspace" {
  description = "The workspace these accounts' products belong to, which names Grafana's reader role (as agentic-sdlc's connect stack does for a customer's). The platform's own: valxel."
  type        = string
  default     = "valxel"
}

variable "span_retention_days" {
  description = "How long aws/spans keeps the trace spans Transaction Search stores (X-Ray's own traces last 30 days)"
  type        = number
  default     = 30
  validation {
    condition     = contains([1, 3, 5, 7, 14, 30, 60, 90, 120, 150, 180, 365], var.span_retention_days)
    error_message = "span_retention_days must be a CloudWatch Logs retention period: 1, 3, 5, 7, 14, 30, 60, 90, 120, 150, 180 or 365."
  }
}

variable "span_indexing_percent" {
  description = "Share of the spans that arrive that Transaction Search indexes as trace summaries. The collectors already sample, so 100 keeps every kept trace openable by id; lower it to save cost (1 is free)."
  type        = number
  default     = 100
  validation {
    condition     = var.span_indexing_percent > 0 && var.span_indexing_percent <= 100
    error_message = "span_indexing_percent must be more than 0 and at most 100."
  }
}

variable "github_subject_ref" {
  description = "GitHub subject format for platform-foundation's runs (fix 1, D1): default (GitHub's), ref (repo, context and ref: the branch is in every subject), or both while switching."
  type        = string
  default     = "both"
  validation {
    condition     = contains(["default", "both", "ref"], var.github_subject_ref)
    error_message = "github_subject_ref is default, both or ref."
  }
}
