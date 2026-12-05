variable "name" {
  description = "Prefix for what this creates, e.g. valxel-platform."
  type        = string
}

variable "kms_key_arn" {
  description = "The account's platform key: the bucket is encrypted with it."
  type        = string
}

variable "retention_days" {
  description = "Days each file is locked; the sink's AUDIT_SINK_ARCHIVE_RETENTION_DAYS (the chart's audit sink, gitops/apps/valxel) must match."
  type        = number
  default     = 2190
}

variable "tags" {
  type    = map(string)
  default = {}
}
