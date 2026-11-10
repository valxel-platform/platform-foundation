output "name" {
  value = module.eks.cluster_name
}

output "endpoint" {
  value = module.eks.cluster_endpoint
}

output "certificate_authority_data" {
  value = module.eks.cluster_certificate_authority_data
}

output "node_security_group_id" {
  value = module.eks.node_security_group_id
}

output "pod_role_arns" {
  value = { for k, r in aws_iam_role.pod : k => r.arn }
}

output "workload_boundary_arn" {
  value = aws_iam_policy.workload_boundary.arn
}

output "data_security_group_id" {
  value = aws_security_group.data.id
}
