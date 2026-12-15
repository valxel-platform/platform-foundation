variable "name" {
  description = "Cluster name, e.g. valxel-nonprod."
  type        = string
}

variable "env" {
  description = "tools, nonprod or prod."
  type        = string
}

variable "kubernetes_version" {
  description = "EKS minor version. OpenChoreo needs 1.34 or later; upgrade twice a year (docs/runbooks/upgrades.md)."
  type        = string
  default     = "1.35"
}

variable "vpc_id" {
  type = string
}

variable "vpc_cidr" {
  type = string
}

variable "private_subnets" {
  type = list(string)
}

variable "database_subnet_group" {
  type    = string
  default = ""
}

variable "api_allowed_cidrs" {
  description = "Networks that may reach the Kubernetes API from outside the VPC (office, VPN, CI); empty keeps it private."
  type        = list(string)
  default     = []
}

variable "admin_role_arns" {
  description = "Name -> IAM role ARN with cluster admin (the IAM Identity Center admin role, the CI apply role)."
  type        = map(string)
}

variable "kms_key_arn" {
  description = "The account's platform key: Kubernetes secrets, node volumes, logs."
  type        = string
}

variable "deletion_protection" {
  type    = bool
  default = true
}

variable "log_retention_days" {
  type    = number
  default = 90
}

variable "system_instance_types" {
  type    = list(string)
  default = ["t3.large"]
}

variable "system_nodes" {
  description = "Nodes in the system group (Karpenter, CoreDNS, Flux, operators). Two survive a node replacement."
  type        = number
  default     = 2
}

variable "zone_id" {
  description = "The account's Route 53 zone (external-dns and cert-manager change records here)."
  type        = string
  default     = ""
}

variable "domain" {
  description = "The zone's name, e.g. nonprod.valxel.com."
  type        = string
  default     = ""
}

variable "crossplane" {
  description = "This cluster is an OpenChoreo data plane that builds AWS resources with Crossplane."
  type        = bool
  default     = true
}

variable "extra_pod_roles" {
  description = "More Pod Identity roles: name -> namespace, service_account, managed policy ARNs, inline JSON."
  type = map(object({
    namespace       = string
    service_account = string
    managed         = list(string)
    inline          = string
  }))
  default = {}
}

variable "cluster_vars" {
  description = "More values for the gitops manifests to substitute."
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

variable "gitops_cluster_dir" {
  description = "gitops/clusters/<dir> this cluster syncs."
  type        = string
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

variable "tags" {
  type    = map(string)
  default = {}
}

variable "efs_csi_driver" {
  description = "Install the EFS CSI driver, for a cluster with a shared file system (the environment module's shared_files)."
  type        = bool
  default     = false
}

variable "log_namespaces" {
  description = "Namespaces whose container logs go to CloudWatch through the CloudWatch observability add-on: for a cluster without OpenChoreo's observability plane (the tools cluster). Empty: no add-on."
  type        = list(string)
  default     = []
}
