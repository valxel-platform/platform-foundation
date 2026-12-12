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

# The plane's signals token (agentic-sdlc ops/signal_tokens.py: its account's, project's or
# subscription's), for the alarms this plane sends the tool. Passed in the environment
# (TF_VAR_signals_token), never in a variables file. Empty: the plane's alarms go nowhere.
variable "signals_token" {
  type      = string
  sensitive = true
  default   = ""
}
