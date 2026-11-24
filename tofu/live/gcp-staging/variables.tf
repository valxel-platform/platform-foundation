variable "project" {
  description = "The staging plane's project."
  type        = string
}

variable "region" {
  description = "The staging plane's region."
  type        = string
  default     = "us-central1"
}

variable "domain" {
  description = "The staging tool's DNS name."
  type        = string
}

variable "admin_cidrs" {
  description = "Who may reach the cluster's control plane."
  type        = map(string)
}

variable "customer_project" {
  description = "The sandbox customer project: its billing export and, in phase 2, the connect template's roles."
  type        = string
}
