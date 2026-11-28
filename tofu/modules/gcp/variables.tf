variable "project" {
  description = "The Google Cloud project the plane runs in."
  type        = string
}

variable "region" {
  description = "Region for the cluster, the database, the buckets and the keys, e.g. us-central1."
  type        = string
}

variable "name" {
  description = "Prefix for what this creates, e.g. valxel-staging."
  type        = string
}

variable "domain" {
  description = "The tool's DNS name, e.g. sdlc.staging.valxel.dev. A public zone is made for it."
  type        = string
}

variable "network_cidrs" {
  description = "Node, pod and service ranges, and the cluster control plane's /28."
  type = object({
    nodes         = string
    pods          = string
    services      = string
    control_plane = string
  })
  default = {
    nodes         = "10.40.0.0/20"
    pods          = "10.44.0.0/14"
    services      = "10.48.0.0/20"
    control_plane = "172.16.40.0/28"
  }
}

variable "admin_cidrs" {
  description = "Who may reach the cluster's control plane (master authorized networks)."
  type        = map(string)
}

variable "release_channel" {
  description = "GKE release channel."
  type        = string
  default     = "REGULAR"
}

variable "node_machine_type" {
  description = "Machine type of the system pool (the tool, gateway, sink, Kafka, egress proxy)."
  type        = string
  default     = "e2-standard-4"
}

variable "sandbox_machine_type" {
  description = "Machine type of the GKE Sandbox pool that runs agent sessions. GKE Sandbox needs an x86 type other than e2-micro, e2-small or e2-medium."
  type        = string
  default     = "n2-standard-8"
}

variable "sandbox_max_nodes" {
  description = "Most sandbox nodes per zone: how many agent sessions can run at once."
  type        = number
  default     = 3
}

variable "fqdn_network_policy" {
  description = "Turn on GKE's FQDNNetworkPolicy (a priced GKE feature) for defence in depth on the egress proxy. Off: the proxy's allowlist is the only FQDN control (docs/gcp-egress.md)."
  type        = bool
  default     = false
}

variable "database_tier" {
  description = "Cloud SQL machine tier."
  type        = string
  default     = "db-custom-2-7680"
}

variable "database_ha" {
  description = "Regional (high availability) Cloud SQL: on in production."
  type        = bool
  default     = false
}

variable "filestore_tier" {
  description = "Filestore tier for the shared artifacts."
  type        = string
  default     = "BASIC_HDD"
}

variable "retention_days" {
  description = "Days the archive and anchor objects stay locked. The tool sets each object's lock from VALXEL_CHECKPOINT_ARCHIVE_RETENTION_DAYS and VALXEL_AUDIT_ANCHOR_RETENTION_DAYS, and the sink from AUDIT_SINK_ARCHIVE_RETENTION_DAYS: change them together."
  type        = number
  default     = 2190
}

variable "namespace" {
  description = "The Kubernetes namespace the chart installs into."
  type        = string
  default     = "valxel"
}

variable "release" {
  description = "The Helm release name: the chart's service accounts are <release>, <release>-provisioner and <release>-audit-sink."
  type        = string
  default     = "valxel"
}

variable "labels" {
  description = "Labels on everything this creates."
  type        = map(string)
  default     = {}
}

variable "log_retention_days" {
  description = "Days Cloud Logging's _Default bucket keeps app logs (docs/retention.md). 1 to 3650."
  type        = number
  default     = 90
  validation {
    condition     = var.log_retention_days >= 1 && var.log_retention_days <= 3650
    error_message = "Cloud Logging keeps 1 to 3650 days."
  }
}
