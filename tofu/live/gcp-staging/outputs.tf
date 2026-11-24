output "plane" {
  description = "The chart's values for the staging plane, and the cluster."
  value       = { helm_values = module.plane.helm_values, cluster = module.plane.cluster, name_servers = module.plane.name_servers }
}

output "billing_dataset" {
  description = "Turn the billing export on into this dataset (docs/gcp-staging.md, step 5)."
  value       = module.billing_export.dataset
}
