variable "project" { type = string }
variable "region" { type = string }
variable "zones" { type = list(string) }
variable "name" { type = string }
variable "product" { type = string }
variable "env" { type = string }
variable "domain" { type = string }
variable "control_plane_domain" { type = string }
variable "acme_email" { type = string }

variable "service_accounts" {
  type = object({
    nodes            = string
    crossplane       = string
    db_logins        = string
    cert_manager     = string
    external_secrets = string
  })
}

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
