output "bucket" {
  value = aws_s3_bucket.mlflow.bucket
}

output "pod_roles" {
  description = "Extra pod roles for the cluster module: the MLflow server and its retention job."
  value       = local.pod_roles
}

output "cluster_vars" {
  description = "What the gitops manifests substitute."
  value       = { mlflow_bucket = aws_s3_bucket.mlflow.bucket }
}
