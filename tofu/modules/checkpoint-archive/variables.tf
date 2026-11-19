variable "name" {
  description = "Prefix for what this creates, e.g. valxel-platform."
  type        = string
}

variable "kms_key_arn" {
  description = "The account's platform key: the bucket is encrypted with it."
  type        = string
}

variable "retention_days" {
  description = "Days each file is locked; the tool's VALXEL_CHECKPOINT_ARCHIVE_RETENTION_DAYS (gitops/apps/sdlc-tool) must match."
  type        = number
  default     = 2190
}

variable "tags" {
  type    = map(string)
  default = {}
}
