variable "project" {
  description = "The project that holds the billing data (a FinOps project, or the customer's own)."
  type        = string
}

variable "dataset_id" {
  description = "The dataset's id."
  type        = string
  default     = "valxel_billing"
}

variable "location" {
  description = "BigQuery location: a multi-region (US, EU) keeps the most history."
  type        = string
  default     = "US"
}

variable "kms_key" {
  description = "Cloud KMS key the dataset encrypts with (its BigQuery service agent needs encrypter-decrypter on it)."
  type        = string
}

variable "readers" {
  description = "Members that read the cost data, e.g. serviceAccount:<the tool's>."
  type        = list(string)
  default     = []
}

variable "labels" {
  description = "Labels on the dataset."
  type        = map(string)
  default     = {}
}
