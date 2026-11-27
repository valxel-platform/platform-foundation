variable "location" { type = string }
variable "zones" { type = list(string) }
variable "name" { type = string }
variable "product" { type = string }
variable "env" { type = string }
variable "domain" { type = string }
variable "control_plane_domain" { type = string }
variable "acme_email" { type = string }

variable "identities" {
  type = object({
    aks              = object({ id = string })
    crossplane       = object({ id = string, client_id = string })
    db_logins        = object({ id = string, client_id = string, name = string, principal_id = string })
    cert_manager     = object({ id = string, client_id = string })
    external_secrets = object({ id = string, client_id = string })
  })
}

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
