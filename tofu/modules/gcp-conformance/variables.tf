variable "project" {
  description = "The sandbox non-production project."
  type        = string
}

variable "service_account" {
  description = "The nightly job's service account (gcp-github-oidc's identity)."
  type        = string
}

variable "location" {
  description = "The bucket's location."
  type        = string
  default     = "US"
}

variable "kms_location" {
  description = "The key ring's location."
  type        = string
  default     = "us"
}

variable "labels" {
  type    = map(string)
  default = {}
}
