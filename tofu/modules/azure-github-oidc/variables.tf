variable "resource_group_name" {
  description = "Where the identities live."
  type        = string
}

variable "location" {
  type = string
}

variable "identities" {
  description = "Managed identities (gh-<key>) and the token subjects each accepts (an identity takes up to 20)."
  type = map(object({
    description = string
    subjects    = list(string)
  }))
  validation {
    condition     = alltrue([for v in values(var.identities) : length(v.subjects) <= 20])
    error_message = "A managed identity takes at most 20 federated credentials."
  }
}

variable "tags" {
  type    = map(string)
  default = {}
}
