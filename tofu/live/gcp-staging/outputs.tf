output "plane" {
  description = "The chart's values for the staging plane, the cluster, and the network (for the product data plane's valxel-gcp EnvironmentConfig)."
  value       = { helm_values = module.plane.helm_values, cluster = module.plane.cluster, name_servers = module.plane.name_servers, network = module.plane.network }
}

output "billing_dataset" {
  description = "Turn the billing export on into this dataset (docs/gcp-staging.md, step 5)."
  value       = module.billing_export.dataset
}
