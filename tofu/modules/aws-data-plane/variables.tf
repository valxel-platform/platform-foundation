variable "name" {
  description = "The cluster, and OpenChoreo's plane ID: the workspace's (or a product's own) <id>-nonprod or <id>-prod (agentic-sdlc dataplanes.plane_name)."
  type        = string
  validation {
    condition     = can(regex("^[a-z][a-z0-9-]{2,30}$", var.name))
    error_message = "name is lowercase letters, digits and dashes, 3 to 31 characters, starting with a letter."
  }
}

variable "workspace" {
  description = "The Valxel workspace: every resource is tagged valxel:workspace with it, the only resources the connect stack's deploy role may create or change."
  type        = string
}

variable "product" {
  description = "The workspace (a shared plane) or the product's id, lower-cased: the valxel:product tag."
  type        = string
}

variable "env" {
  description = "nonprod (dev, staging and change-set environments) or prod."
  type        = string
  validation {
    condition     = contains(["nonprod", "prod"], var.env)
    error_message = "env is nonprod or prod."
  }
}

variable "domain" {
  description = "The plane's public domain: components answer at <component>.apps.<domain>."
  type        = string
}

variable "control_plane_domain" {
  description = "The SDLC tool's OpenChoreo control plane domain: the plane's agent dials cluster-gateway.<this>."
  type        = string
}

variable "vpc_cidr" {
  description = "The plane's VPC: a /16 that doesn't overlap networks it must reach."
  type        = string
  default     = "10.40.0.0/16"
}

variable "kubernetes_version" {
  type    = string
  default = "1.35"
}

variable "roles" {
  description = "The connect stack's roles (deploy/customer-stack.yaml, full mode, its `PlaneRoles` output): ARNs."
  type = object({
    deploy           = string # the role this apply runs as: the cluster's admin, to register the plane
    cluster          = string
    nodes            = string
    flow_logs        = string
    ebs_csi          = string
    crossplane       = string
    db_logins        = string
    cert_manager     = string # cert-manager and external-dns: this plane's zone only
    external_secrets = string
    observability    = string
    telemetry        = string
  })
}

variable "workload_boundary_arn" {
  description = "The connect stack's permissions boundary for roles Crossplane makes for products' components."
  type        = string
}

variable "admin_role_arns" {
  description = "The customer's own administrators' roles, given cluster admin besides the deploy role."
  type        = map(string)
  default     = {}
}

variable "nodes" {
  type = object({
    min            = number
    max            = number
    spot           = bool
    instance_types = optional(list(string), ["m7i.large", "m6i.large"])
  })
}

variable "admin_cidrs" {
  description = "Addresses allowed to reach the cluster's API: the tool's egress, the customer's. Empty: the VPC only."
  type        = map(string)
}

variable "acme_email" { type = string }

variable "cluster_vars" {
  type    = map(string)
  default = {}
}

variable "gitops_repo_url" {
  type    = string
  default = "https://github.com/valxel-platform/platform-foundation"
}

variable "gitops_branch" {
  type    = string
  default = "main"
}

variable "flux_chart_version" {
  type    = string
  default = "2.20.0"
}

variable "flux_sync_chart_version" {
  type    = string
  default = "1.16.0"
}

variable "observer_client_secret" {
  type      = string
  sensitive = true
  default   = ""
}

variable "mlflow_signin_client_secret" {
  type      = string
  sensitive = true
  default   = ""
}

variable "tags" {
  type    = map(string)
  default = {}
}

variable "signals_token" {
  description = "The plane's signals token (its account's, project's or subscription's), for the alarms it sends the tool at cluster_vars.signals_url. Empty: they go nowhere."
  type        = string
  sensitive   = true
  default     = ""
}
