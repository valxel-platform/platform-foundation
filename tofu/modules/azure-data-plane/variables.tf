variable "location" {
  description = "product.yaml runtime.cloud.region."
  type        = string
}

variable "zones" {
  description = "Availability zones for the nodes: one for non-production, three for production."
  type        = list(string)
}

variable "name" {
  description = "The cluster, its resource group, and OpenChoreo's plane ID: <pid>-nonprod or <pid>-prod."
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

variable "identities" {
  description = "The platform's managed identities the connect template made (its `platform` output)."
  type = object({
    aks              = object({ id = string })
    crossplane       = object({ id = string, client_id = string })
    db_logins        = object({ id = string, client_id = string, name = string, principal_id = string })
    cert_manager     = object({ id = string, client_id = string })
    external_secrets = object({ id = string, client_id = string })
    observability    = object({ id = string, client_id = string }) # reads logs, traces and metrics for OpenChoreo's observer
    telemetry        = object({ id = string, client_id = string }) # writes the products' metrics
  })
}

variable "admin_group_object_ids" {
  description = "Entra groups whose members administer the cluster (the customer's admins)."
  type        = list(string)
  default     = []
}

variable "admin_cidrs" {
  description = "Who may reach the cluster's API: the SDLC tool's egress addresses, and the customer's admins."
  type        = map(string)
}

variable "nodes" {
  description = "The workload pool: environments.cluster_files' bounds; spot off production."
  type = object({
    min     = number
    max     = number
    spot    = bool
    vm_size = optional(string, "Standard_D4ds_v5")
  })
  default = { min = 1, max = 10, spot = true }
}

variable "system_vm_size" {
  type    = string
  default = "Standard_D2ds_v5"
}

variable "kubernetes_version" {
  description = "Empty: AKS's default; the stable channel upgrades it."
  type        = string
  default     = null
}

variable "network_cidrs" {
  description = "Each plane has its own VNet, so these may repeat across products."
  type = object({
    vnet      = string
    nodes     = string
    endpoints = string
    postgres  = string
    pods      = string
    services  = string
    dns       = string
  })
  default = {
    vnet      = "10.20.0.0/16"
    nodes     = "10.20.0.0/20"
    endpoints = "10.20.16.0/24"
    postgres  = "10.20.17.0/24"
    pods      = "192.168.0.0/16"
    services  = "10.21.0.0/20"
    dns       = "10.21.0.10"
  }
}

variable "acme_email" {
  description = "Let's Encrypt's contact for the plane's certificates."
  type        = string
}

variable "tags" {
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

variable "hsm_keys" {
  description = "Keep the plane's keys (etcd, the product's) in Key Vault's HSM: the SDLC tool sets it for a production plane of a PHI or payments product. Otherwise software-protected keys, billed only per request."
  type        = bool
  default     = false
}

variable "alarm_reader_principal_id" {
  description = "The workspace's valxel-agents identity (principal ID): reads the plane's alarm event hub. Empty: nothing reads it yet."
  type        = string
  default     = ""
}

variable "operator_emails" {
  description = "Who hears when a platform component's heartbeat stops (docs/heartbeats.md): addresses, or a PagerDuty service's email integration address."
  type        = list(string)
  default     = []
}

variable "security_findings" {
  description = "Send Defender for Cloud's high-severity alerts and image findings in the subscription to the tool's alarm event hub (alarms.tf)."
  type        = bool
  default     = true
}

variable "defender_exporter_principal_id" {
  description = "Object ID of the tenant's \"Windows Azure Security Resource Provider\" principal, which Defender exports as; the connect template records it. Empty: no export."
  type        = string
  default     = ""
}

