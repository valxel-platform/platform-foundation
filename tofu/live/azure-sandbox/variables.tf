variable "staging_subscription" {
  description = "The staging plane's subscription: GitHub's identities live here."
  type        = string
}

variable "sandbox_subscriptions" {
  description = "The sandbox customer's two subscriptions, standing in for a workspace's shared accounts."
  type = object({
    nonprod = string
    prod    = string
  })
}

variable "location" {
  type    = string
  default = "eastus2"
}
