output "plane" {
  description = "The chart's values for the production plane, and the cluster."
  value       = { helm_values = module.plane.helm_values, cluster = module.plane.cluster, name_servers = module.plane.name_servers, network = module.plane.network }
}

output "import_job" {
  description = "Where to import the GitHub Apps' keys, once (docs/gcp-staging.md)."
  value       = module.plane.import_job
}
