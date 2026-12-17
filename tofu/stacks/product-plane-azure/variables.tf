variable "location" { type = string }
variable "zones" { type = list(string) }
variable "name" { type = string }
variable "product" { type = string }
variable "env" { type = string }
variable "domain" { type = string }
variable "control_plane_domain" { type = string }
variable "acme_email" { type = string }


variable "admin_group_object_ids" {
  type    = list(string)
  default = []
}

variable "admin_cidrs" { type = map(string) }

variable "nodes" {
  type = object({
    min     = number
    max     = number
    spot    = bool
    vm_size = optional(string, "Standard_D4ds_v5")
  })
}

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

variable "hsm_keys" {
  description = "HSM-protected keys: set by the SDLC tool for a production plane of a PHI or payments product."
  type        = bool
  default     = false
}

# The workspace's valxel-agents identity, which reads the plane's alarms from its event hub (the tool
# passes it from the connection).
variable "alarm_reader_principal_id" {
  type    = string
  default = ""
}

variable "operator_emails" {
  description = "Who hears when a platform component's heartbeat stops (docs/heartbeats.md): addresses, or a PagerDuty service's email integration address."
  type        = list(string)
  default     = []
}

variable "security_findings" {
  description = "Send Defender for Cloud's findings to the tool through the plane's alarm event hub."
  type        = bool
  default     = true
}

variable "defender_exporter_principal_id" {
  description = "Object ID of the tenant's \"Windows Azure Security Resource Provider\" principal (the tool passes what the connect template recorded)."
  type        = string
  default     = ""
}

