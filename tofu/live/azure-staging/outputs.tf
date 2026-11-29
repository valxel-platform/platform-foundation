output "helm_values" {
  description = "Merge into the staging chart values (docs/azure-staging.md)."
  value       = module.plane.helm_values
}

output "data_plane" {
  description = "The staging data plane's valxel-azure EnvironmentConfig fields."
  value       = module.plane.data_plane
}

output "github_app_keys" {
  description = "Where to import the GitHub Apps' keys."
  value       = module.plane.github_app_keys
}

output "files" {
  description = "The artifacts NFS share."
  value       = module.plane.files
}

output "name_servers" {
  description = "Delegate the staging domain to these."
  value       = module.plane.name_servers
}

output "egress_ip" {
  description = "The plane's fixed egress address."
  value       = module.plane.egress_ip
}

output "names" {
  description = "What scripts/staging.sh starts and stops."
  value = {
    resource_group = "valxel-staging"
    cluster        = "valxel-staging"
    database       = split(".", module.plane.database)[0]
    subscription   = var.subscription
  }
}
