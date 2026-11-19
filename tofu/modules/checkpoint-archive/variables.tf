variable "name" {
  description = "Prefix for what this creates, e.g. valxel-platform."
  type        = string
}

variable "kms_key_arn" {
  description = "The account's platform key: the bucket is encrypted with it."
  type        = string
}

variable "retention_days" {
  description = "Days each file is locked. The tool sets each file's lock from VALXEL_CHECKPOINT_ARCHIVE_RETENTION_DAYS (default 2190, gitops/apps/sdlc-tool): change both together."
  type        = number
  default     = 2190
}

variable "tags" {
  type    = map(string)
  default = {}
}
