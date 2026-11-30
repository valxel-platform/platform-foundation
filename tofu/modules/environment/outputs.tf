output "cluster_name" {
  value = try(module.cluster[0].name, null)
}

output "cluster_endpoint" {
  value = try(module.cluster[0].endpoint, null)
}

output "cluster_ca" {
  value = try(module.cluster[0].certificate_authority_data, null)
}

output "zone_name_servers" {
  description = "Delegate the account's subdomain to these from the parent zone."
  value       = module.baseline.zone_name_servers
}

output "pod_role_arns" {
  value = try(module.cluster[0].pod_role_arns, {})
}

output "budget_topic_arn" {
  value = module.baseline.budget_topic_arn
}

output "tool_inventory_role_arn" {
  value = module.baseline.tool_inventory_role_arn
}

output "ci_role_arns" {
  value = module.baseline.ci_role_arns
}

output "platform_kms_key_arn" {
  value = module.baseline.platform_kms_key_arn
}

output "shared_files_id" {
  value = local.shared_files ? aws_efs_file_system.shared[0].id : ""
}
