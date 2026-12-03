output "cluster" {
  description = "The GKE cluster: name, location and endpoint."
  value = var.mode != "down" ? {
    name     = one(google_container_cluster.plane[*].name)
    location = one(google_container_cluster.plane[*].location)
    endpoint = one(google_container_cluster.plane[*].endpoint)
  } : null
}

output "database" {
  description = "Cloud SQL: the instance's connection name and private address."
  value = {
    connection_name = google_sql_database_instance.plane.connection_name
    private_ip      = google_sql_database_instance.plane.private_ip_address
  }
}

output "network" {
  description = "The VPC network, with private services access: a product data plane's valxel-gcp EnvironmentConfig `network` (platform-resources), where Cloud SQL instances get their private IP."
  value       = google_compute_network.plane.id
}

output "filestore" {
  description = "The artifacts share: address and share name."
  value = var.mode != "down" ? {
    ip    = one(google_filestore_instance.artifacts[*].networks[0].ip_addresses[0])
    share = one(google_filestore_instance.artifacts[*].file_shares[0].name)
  } : null
}

output "name_servers" {
  description = "Delegate the tool's domain to these."
  value       = google_dns_managed_zone.tool.name_servers
}

output "helm_values" {
  description = "What the chart needs from this plane (cloud.*, archives.*, github.*KmsKeyId with version 1 once imported, and the Workload Identity annotations)."
  value = {
    cloud = { provider = "gcp", region = var.region, project = var.project }
    archives = {
      checkpointBucket   = "gs://${google_storage_bucket.locked["checkpoints"].name}"
      auditAnchorBucket  = "gs://${google_storage_bucket.locked["anchors"].name}"
      auditArchiveBucket = "gs://${google_storage_bucket.locked["audit"].name}"
    }
    github = {
      appKmsKeyId         = "${google_kms_crypto_key.github_apps["github-app-delivery"].id}/cryptoKeyVersions/1"
      provisionerKmsKeyId = "${google_kms_crypto_key.github_apps["github-app-provisioner"].id}/cryptoKeyVersions/1"
    }
    serviceAccountAnnotations = {
      for k, sa in google_service_account.workloads : k => { "iam.gke.io/gcp-service-account" = sa.email }
    }
    # Where the agent collector sends the tool's traces and events (Cloud Trace, Cloud Logging).
    agentTelemetry = { traces = "cloudtrace", events = "cloudlogging", project = var.project }
  }
}

output "import_job" {
  description = "The KMS import job for the GitHub Apps' keys (gcloud kms keys versions import --import-job)."
  value       = google_kms_key_ring_import_job.github_apps.id
}

output "tool_service_account" {
  description = "The tool's Google service account (for grants made elsewhere, e.g. the billing dataset)."
  value       = google_service_account.workloads["tool"].email
}
