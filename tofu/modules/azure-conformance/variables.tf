variable "location" {
  type    = string
  default = "eastus2"
}

variable "principal_id" {
  description = "The nightly job's managed identity (azure-github-oidc)."
  type        = string
}

variable "tags" {
  type    = map(string)
  default = {}
}
