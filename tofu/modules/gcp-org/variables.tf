variable "org_id" {
  description = "The organization's numeric ID: gcloud organizations list"
  type        = string
}

variable "billing_account" {
  description = "The billing account the projects are on, e.g. 011FCD-XXXXXX-XXXXXX."
  type        = string
}

variable "billed_projects" {
  description = "Projects linked to the billing account (security, tools, nonprod, prod). The security project needs it for its audit log bucket; the others until something runs in them don't."
  type        = list(string)
  default     = ["security", "tools", "nonprod", "prod"]
}

variable "name" {
  description = "The prefix for folders and projects."
  type        = string
  default     = "valxel"
}

variable "suffix" {
  description = "Project IDs are global: <name>-<project>-<suffix>, e.g. valxel-tools-6065af."
  type        = string
}

variable "monthly_budgets_usd" {
  description = "Monthly budget alert per project (security, tools, nonprod, prod); 50 if not given."
  type        = map(number)
  default     = {}
}

variable "allowed_locations" {
  description = "Where resources may be (gcp.resourceLocations)."
  type        = list(string)
  default     = ["in:us-locations"]
}

variable "allowed_customer_ids" {
  description = "Cloud Identity or Workspace customer IDs whose identities may be granted roles (iam.allowedPolicyMemberDomains), e.g. [\"C0xxxxxxx\"]; empty leaves it off."
  type        = list(string)
  default     = []
}

variable "log_location" {
  description = "The audit log bucket's location."
  type        = string
  default     = "us"
}

variable "audit_retention_days" {
  description = "How long the organization's audit logs are kept."
  type        = number
  default     = 400
}

variable "lock_audit_bucket" {
  description = "Lock the audit log bucket's retention for good (no shortening, no deleting)."
  type        = bool
  default     = false
}
