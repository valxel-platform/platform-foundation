output "bucket" {
  value = aws_s3_bucket.langfuse.bucket
}

output "agent_events_log_group" {
  value = aws_cloudwatch_log_group.agent_events.name
}

output "pod_roles" {
  description = "Extra pod roles for the cluster module: Langfuse and the OTel collector."
  value       = local.pod_roles
}

output "cluster_vars" {
  description = "What the gitops manifests substitute."
  value = {
    langfuse_bucket        = aws_s3_bucket.langfuse.bucket
    agent_events_log_group = aws_cloudwatch_log_group.agent_events.name
  }
}
