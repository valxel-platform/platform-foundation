variable "name" {
  description = "The prefix for management groups and resources."
  type        = string
  default     = "valxel"
}

variable "subscriptions" {
  description = "The four subscriptions by role (scripts/bootstrap-azure-org.sh finds or makes them)."
  type = object({
    security = string
    tools    = string
    nonprod  = string
    prod     = string
  })
}

variable "sandbox_subscriptions" {
  description = "Staging's and the sandbox customer's subscriptions (empty until Azure staging is set up)."
  type        = list(string)
  default     = []
}

variable "location" {
  description = "Where the audit workspace lives."
  type        = string
  default     = "eastus2"
}

variable "allowed_locations" {
  description = "Where resources may be (US regions by default)."
  type        = list(string)
  default     = ["eastus", "eastus2", "centralus", "northcentralus", "southcentralus", "westus", "westus2", "westus3", "westcentralus", "global"]
}

variable "audit_retention_days" {
  description = "How long the activity logs are kept in the workspace (30 to 730)."
  type        = number
  default     = 400
}

variable "monthly_budgets_usd" {
  description = "Monthly budget alert per subscription (security, tools, nonprod, prod); 50 if not given."
  type        = map(number)
  default     = {}
}

variable "budget_email" {
  description = "Who the budget alerts go to."
  type        = string
}

variable "tags" {
  type    = map(string)
  default = {}
}
