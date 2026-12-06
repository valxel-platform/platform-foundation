variable "name" {
  type = string
}

variable "cluster_name" {
  description = "The EKS cluster that runs in this VPC (Karpenter finds its subnets by this tag)."
  type        = string
}

variable "cidr" {
  description = "The VPC's range; give every account its own so they can be peered later."
  type        = string
}

variable "nat_per_zone" {
  description = "One NAT gateway per zone (production) instead of one (cheaper)."
  type        = bool
  default     = false
}

variable "interface_endpoints" {
  description = "Private endpoints for ECR, STS, Secrets Manager, CloudWatch Logs and KMS."
  type        = bool
  default     = false
}

variable "kms_key_arn" {
  description = "Encrypts the flow logs."
  type        = string
}

variable "flow_log_retention_days" {
  type    = number
  default = 90
}

variable "tags" {
  type    = map(string)
  default = {}
}

variable "flow_log_role_arn" {
  description = "An existing role for the flow logs to write with (a customer's connect stack's). Empty: the module makes one."
  type        = string
  default     = ""
}
