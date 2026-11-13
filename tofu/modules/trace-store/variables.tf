variable "name" {
  description = "Prefix for what this creates, e.g. valxel-platform."
  type        = string
}

variable "kms_key_arn" {
  description = "The account's platform key: the bucket and the log group are encrypted with it."
  type        = string
}

variable "content_days" {
  description = "Days Langfuse's raw events and media (which may hold prompts and tool output) are kept."
  type        = number
  default     = 30
}

variable "export_days" {
  description = "Days batch exports from Langfuse are kept."
  type        = number
  default     = 30
}

variable "structure_days" {
  description = "Days agent events (structure only) are kept in CloudWatch Logs; a value CloudWatch accepts."
  type        = number
  default     = 400
}

variable "tags" {
  type    = map(string)
  default = {}
}
