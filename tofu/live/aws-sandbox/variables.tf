variable "accounts" {
  description = "The sandbox OU's accounts (tofu/live/org's account_ids: staging, sandbox-nonprod, sandbox-prod)."
  type = object({
    staging = string
    nonprod = string
    prod    = string
  })
}

variable "region" {
  type    = string
  default = "us-east-1"
}

variable "github_org" {
  type    = string
  default = "valxel-platform"
}

variable "budget_email" {
  description = "Who the budget alerts go to."
  type        = string
}

variable "monthly_budget_usd" {
  type    = number
  default = 150
}
