variable "accounts" {
  description = "Accounts to create: key -> name, root email (a distribution list you own) and OU."
  type = map(object({
    name  = string
    email = string
    ou    = string
  }))
  validation {
    # The same list as local.ous in main.tf.
    condition     = alltrue([for a in values(var.accounts) : contains(["security", "platform", "sandbox"], a.ou)])
    error_message = "Each account's ou must be one of security, platform, sandbox (products run in their workspace's own accounts)."
  }
  validation {
    condition     = contains(keys(var.accounts), "security")
    error_message = "The organization needs a security account (the audit trail and threat detection live there)."
  }
}

variable "allowed_regions" {
  description = "Regions workloads may use: the platform catalog's regions (sdlc-governance platform/aws-resources.yaml)."
  type        = list(string)
  default     = ["us-east-1", "us-east-2", "us-west-2", "ap-south-1"]
}

variable "trail_bucket" {
  description = "The organization trail's bucket in the security account (live/aws-security); empty on the first apply."
  type        = string
  default     = ""
}

variable "trail_kms_key_arn" {
  description = "KMS key that encrypts the organization trail (live/aws-security); empty on the first apply."
  type        = string
  default     = ""
}
