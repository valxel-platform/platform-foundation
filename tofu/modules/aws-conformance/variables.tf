variable "subjects" {
  description = "GitHub token subjects that may assume the nightly role, e.g. repo:valxel-platform@<org id>/agentic-sdlc@<repo id>:ref:refs/heads/main."
  type        = list(string)
}

variable "create_oidc_provider" {
  description = "Make GitHub's OIDC provider here (one per account); false if the account already has it."
  type        = bool
  default     = true
}

variable "tags" {
  type    = map(string)
  default = {}
}
