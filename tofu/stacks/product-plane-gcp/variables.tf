variable "project" { type = string }
variable "region" { type = string }
variable "zone_count" { type = number }
variable "name" { type = string }
variable "product" { type = string }
variable "env" { type = string }
variable "domain" { type = string }
variable "control_plane_domain" { type = string }
variable "acme_email" { type = string }


variable "nodes" {
  type = object({
    min          = number
    max          = number
    spot         = bool
    machine_type = optional(string, "e2-standard-4")
  })
}

variable "admin_cidrs" { type = map(string) }

variable "cluster_vars" {
  type    = map(string)
  default = {}
}

variable "gitops_branch" {
  type    = string
  default = "main"
}

# Passed in the environment (TF_VAR_observer_client_secret), never in a variables file.
variable "observer_client_secret" {
  type      = string
  sensitive = true
  default   = ""
}

# Passed in the environment (TF_VAR_mlflow_signin_client_secret), never in a variables file.
variable "mlflow_signin_client_secret" {
  type      = string
  sensitive = true
  default   = ""
}

variable "operator_emails" {
  description = "Who hears when a platform component's heartbeat stops (docs/heartbeats.md): addresses, or a PagerDuty service's email integration address."
  type        = list(string)
  default     = []
}

variable "security_findings" {
  description = "Send Security Command Center's high and critical findings to the tool (the product's runtime.cloud.security_findings)."
  type        = bool
  default     = false
}
