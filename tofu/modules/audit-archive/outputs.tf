output "bucket" {
  value = aws_s3_bucket.audit.bucket
}

output "pod_roles" {
  description = "Extra pod roles for the cluster module: the audit sink."
  value       = local.pod_roles
}

output "cluster_vars" {
  description = "What the gitops manifests substitute."
  value = {
    audit_archive_bucket = aws_s3_bucket.audit.bucket
  }
}
