output "cluster" {
  description = "The GKE cluster: name, location, endpoint and its API's CA (public: for the stack's kubernetes and helm providers)."
  value = var.mode != "down" ? {
    name           = one(google_container_cluster.plane[*].name)
    location       = one(google_container_cluster.plane[*].location)
    endpoint       = one(google_container_cluster.plane[*].endpoint)
    ca_certificate = one(google_container_cluster.plane[*].master_auth[0].cluster_ca_certificate)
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

output "chart_values" {
  description = "The chart's values this plane decides, in the chart's own shape: tofu/modules/flux writes them to the valxel-values ConfigMap the tools cluster's HelmRelease reads (gitops/apps/valxel)."
  value = {
    cloud = {
      provider       = "gcp"
      region         = var.region
      project        = var.project
      serviceAccount = google_service_account.workloads["tool"].email
      # Each workspace's own account lives here (ADR 0014); "" until set.
      workspaceProject = var.workspace_project
    }
    archives = {
      checkpointBucket   = "gs://${google_storage_bucket.locked["checkpoints"].name}"
      auditAnchorBucket  = "gs://${google_storage_bucket.locked["anchors"].name}"
      auditArchiveBucket = "gs://${google_storage_bucket.locked["audit"].name}"
    }
    github = {
      appKmsKeyId         = "${google_kms_crypto_key.github_apps["github-app-delivery"].id}/cryptoKeyVersions/1"
      provisionerKmsKeyId = "${google_kms_crypto_key.github_apps["github-app-provisioner"].id}/cryptoKeyVersions/1"
    }
    tool = {
      serviceAccountAnnotations            = { "iam.gke.io/gcp-service-account" = google_service_account.workloads["tool"].email }
      provisionerServiceAccountAnnotations = { "iam.gke.io/gcp-service-account" = google_service_account.workloads["provisioner"].email }
    }
    auditSink = {
      serviceAccountAnnotations = { "iam.gke.io/gcp-service-account" = google_service_account.workloads["audit-sink"].email }
    }
    # The collector's destination and identity; the stack turns it on with its image (chart_values).
    agentTelemetry = {
      project                   = var.project
      serviceAccountAnnotations = { "iam.gke.io/gcp-service-account" = google_service_account.workloads["collector"].email }
    }
  }
}

output "gitops_vars" {
  description = "What gitops/tools-plane/gcp and gitops/apps/valxel/gcp substitute (cluster-vars), when Flux runs this plane."
  value = var.gitops && var.mode != "down" ? {
    cloud_provider      = "gcp"
    cluster_name        = one(google_container_cluster.plane[*].name)
    project             = var.project
    region              = local.location # Workload Identity's clusterLocation: the cluster's location
    domain              = var.domain
    external_secrets_sa = google_service_account.gitops["eso"].email
    cert_manager_sa     = google_service_account.gitops["certs"].email
    filestore_ip        = one(google_filestore_instance.artifacts[*].networks[0].ip_addresses[0])
    filestore_share     = one(google_filestore_instance.artifacts[*].file_shares[0].name)
    # Secret Manager's spelling of valxel/<cluster>/<app>/<name> (no slashes in its names).
    secret_prefix = "valxel__${one(google_container_cluster.plane[*].name)}__"
    secret_sep    = "__"
    # The release rehearsal (gitops.tf): a Cloud SQL clone of the tool's instance.
    rehearsal_identity       = google_service_account.rehearsal[0].email
    rehearsal_database_cidr  = "${google_compute_global_address.services.address}/${google_compute_global_address.services.prefix_length}"
    rehearsal_bucket         = google_storage_bucket.rehearsal[0].name
    rehearsal_source         = google_sql_database_instance.plane.name
    rehearsal_instance_class = var.database_tier
    # Agent traces and products' metrics (gitops.tf).
    database_host     = google_sql_database_instance.plane.private_ip_address
    langfuse_sa       = google_service_account.observability["langfuse"].email
    langfuse_bucket   = google_storage_bucket.langfuse[0].name
    otel_collector_sa = google_service_account.observability["otel"].email
    grafana_sa        = google_service_account.observability["grafana"].email
  } : null
}
