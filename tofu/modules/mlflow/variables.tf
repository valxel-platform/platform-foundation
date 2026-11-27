variable "name" {
  description = "Prefix for the bucket: <name>-mlflow-<account>."
  type        = string
}

variable "kms_key_arn" {
  description = "The account's platform KMS key, for the bucket."
  type        = string
}

variable "trace_days" {
  description = "Days agent traces are kept (docs/retention.md); the bucket keeps trace artifacts a week longer, as a backstop to the nightly job."
  type        = number
  default     = 90
}

variable "tags" {
  type    = map(string)
  default = {}
}
