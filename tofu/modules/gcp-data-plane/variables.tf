variable "project" {
  description = "The environment's project (product.yaml runtime.cloud.accounts.<environment>), connected with deploy/gcp-connect in full mode."
  type        = string
}

variable "region" {
  description = "product.yaml runtime.cloud.region."
  type        = string
}

variable "zone_count" {
  description = "How many of the region's zones the nodes run in: 1 for non-production, 3 for production."
  type        = number
  validation {
    condition     = var.zone_count >= 1 && var.zone_count <= 3
    error_message = "zone_count is 1, 2 or 3."
  }
}

variable "name" {
  description = "The cluster, and OpenChoreo's plane ID: <pid>-nonprod or <pid>-prod (agentic-sdlc environments.names)."
  type        = string
  validation {
    condition     = can(regex("^[a-z][a-z0-9-]{2,30}$", var.name))
    error_message = "name is lowercase letters, digits and dashes, 3 to 31 characters, starting with a letter."
  }
}

variable "product" {
  description = "The product's id, lower-cased."
  type        = string
}

variable "env" {
  description = "nonprod (dev, staging and change-set environments) or prod."
  type        = string
  validation {
    condition     = contains(["nonprod", "prod"], var.env)
    error_message = "env is nonprod or prod."
  }
}

variable "domain" {
  description = "The plane's public domain: components answer at <component>.apps.<domain>."
  type        = string
}

variable "control_plane_domain" {
  description = "The SDLC tool's OpenChoreo control plane domain: the plane's agent dials cluster-gateway.<this>."
  type        = string
}

variable "service_accounts" {
  description = "The platform's service accounts the connect template made (its `platform` output): emails."
  type = object({
    nodes            = string
    crossplane       = string
    db_logins        = string
    cert_manager     = string
    external_secrets = string
    observability    = string # reads logs, traces and metrics for OpenChoreo's observer
    telemetry        = string # writes the products' traces and metrics
  })
}

variable "nodes" {
  description = "The workload pool: environments.cluster_files' bounds; spot off production."
  type = object({
    min          = number
    max          = number
    spot         = bool
    machine_type = optional(string, "e2-standard-4")
  })
  default = { min = 1, max = 10, spot = true }
}

variable "system_machine_type" {
  type    = string
  default = "e2-standard-2"
}

variable "network_cidrs" {
  description = "Each plane has its own VPC, so these may repeat across products."
  type = object({
    nodes         = string
    pods          = string
    services      = string
    control_plane = string
  })
  default = {
    nodes         = "10.10.0.0/20"
    pods          = "10.12.0.0/14"
    services      = "10.16.0.0/20"
    control_plane = "172.16.0.0/28"
  }
}

variable "admin_cidrs" {
  description = "Who may reach the cluster's API: the SDLC tool's egress addresses, and the customer's admins."
  type        = map(string)
}

variable "release_channel" {
  type    = string
  default = "REGULAR"
}

variable "firestore_location" {
  description = "Firestore's location: empty for the region, or a multi-region (nam5, eur3)."
  type        = string
  default     = ""
}

variable "acme_email" {
  description = "Let's Encrypt's contact for the plane's certificates."
  type        = string
}

variable "labels" {
  type    = map(string)
  default = {}
}

variable "cluster_vars" {
  description = "More values for gitops' substitutions (for example code_runner_image)."
  type        = map(string)
  default     = {}
}

variable "gitops_repo_url" {
  type    = string
  default = "https://github.com/valxel-platform/platform-foundation"
}

variable "gitops_branch" {
  type    = string
  default = "main"
}

variable "flux_chart_version" {
  description = "fluxcd-community/flux2 chart."
  type        = string
  default     = "2.20.0"
}

variable "flux_sync_chart_version" {
  description = "fluxcd-community/flux2-sync chart."
  type        = string
  default     = "1.16.0"
}

variable "observer_client_secret" {
  description = "The observability plane's client secret at OpenChoreo's identity provider (the tool registers one client per plane)."
  type        = string
  sensitive   = true
  default     = "" # until the tool registers the plane's client: the observer then can't name callers
}

variable "mlflow_signin_client_secret" {
  description = "MLflow's sign-in client secret at the tool's OpenID Connect provider (the tool registers mlflow-<cluster> per plane)."
  type        = string
  sensitive   = true
  default     = "" # until the tool registers the plane's client: MLflow's sign-in then refuses everyone
}

variable "operator_emails" {
  description = "Who hears when a platform component's heartbeat stops (docs/heartbeats.md): addresses, or a PagerDuty service's email integration address."
  type        = list(string)
  default     = []
}

variable "security_findings" {
  description = "Send Security Command Center's high and critical findings in the project to the tool's alarm topic (alarms.tf). Needs Security Command Center on in the project."
  type        = bool
  default     = false
}
