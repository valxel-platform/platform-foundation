variable "name" {
  description = "Prefix for the bucket: <name>-mlflow-<account>."
  type        = string
}

variable "kms_key_arn" {
  description = "The account's platform KMS key, for the bucket."
  type        = string
}

variable "tags" {
  type    = map(string)
  default = {}
}
