variable "region" { type = string }
variable "name" { type = string }
variable "workspace" { type = string }
variable "product" { type = string }
variable "env" { type = string }
variable "domain" { type = string }
variable "control_plane_domain" { type = string }
variable "acme_email" { type = string }

# The workspace's external ID: the deploy role trusts the tool's role only with it. Not a secret (the
# trust also names the tool's one role), but it stays out of logs.
variable "external_id" {
  type      = string
  sensitive = true
}

variable "vpc_cidr" {
  type    = string
  default = "10.40.0.0/16"
}

variable "roles" {
  type = object({
    deploy           = string
    cluster          = string
    nodes            = string
    flow_logs        = string
    ebs_csi          = string
    crossplane       = string
    db_logins        = string
    cert_manager     = string
    external_secrets = string
    observability    = string
    telemetry        = string
  })
}

variable "workload_boundary_arn" { type = string }

variable "nodes" {
  type = object({
    min            = number
    max            = number
    spot           = bool
    instance_types = optional(list(string), ["m7i.large", "m6i.large"])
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
