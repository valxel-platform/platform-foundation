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
  description = "Who may reach the cluster's control plane (the release run's runner reaches it through the GKE DNS endpoint or an allowed range)."
  type        = map(string)
}

variable "mode" {
  description = "up, idle or down (tofu/modules: var.mode). scripts/staging.sh sets it; don't apply this stack any other way between runs."
  type        = string
  default     = "up"
}
