variable "name" {
  type = string
}

variable "database" {
  type = string
}

variable "engine_version" {
  type    = string
  default = "17"
}

variable "instance_class" {
  type    = string
  default = "db.t4g.micro"
}

variable "storage_gb" {
  type    = number
  default = 20
}

variable "multi_az" {
  type    = bool
  default = false
}

variable "backup_days" {
  type    = number
  default = 7
}

variable "vpc_id" {
  type = string
}

variable "subnet_group" {
  type = string
}

variable "client_security_group_ids" {
  description = "Security groups allowed to connect (the cluster's node group)."
  type        = list(string)
}

variable "kms_key_arn" {
  type = string
}

variable "dr_kms_key_arn" {
  description = "A key in the disaster-recovery region; set it to replicate backups there."
  type        = string
  default     = ""
}

variable "max_connections_alarm" {
  type    = number
  default = 80
}

variable "tags" {
  type    = map(string)
  default = {}
}

variable "alarm_actions" {
  description = "Where the database's alarms go: the operator's SNS topic."
  type        = list(string)
  default     = []
}
