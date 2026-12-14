# One Cloud SQL instance with a database each for the tool, the gateway and the audit sink (the chart
# README's "Postgres"). Private IP only; the logins are made by the bootstrap job, not here, so their
# passwords never enter OpenTofu state.
resource "google_sql_database_instance" "plane" {
  project             = var.project
  name                = var.name
  region              = var.region
  database_version    = "POSTGRES_17"
  encryption_key_name = google_kms_crypto_key.keys["database"].id
  deletion_protection = var.deletion_protection

  settings {
    tier              = var.database_tier
    availability_type = var.database_ha ? "REGIONAL" : "ZONAL"
    edition           = "ENTERPRISE"
    disk_autoresize   = true
    user_labels       = local.labels

    ip_configuration {
      ipv4_enabled                                  = false
      private_network                               = google_compute_network.plane.id
      ssl_mode                                      = "ENCRYPTED_ONLY"
      enable_private_path_for_google_cloud_services = true
    }
    backup_configuration {
      enabled                        = true
      point_in_time_recovery_enabled = true
      start_time                     = "03:00"
      backup_retention_settings {
        retained_backups = 30
      }
    }
    insights_config {
      query_insights_enabled = true
    }
    database_flags {
      name  = "log_checkpoints"
      value = "on"
    }
    database_flags {
      name  = "log_connections"
      value = "on"
    }
    database_flags {
      name  = "log_disconnections"
      value = "on"
    }
    database_flags {
      name  = "log_lock_waits"
      value = "on"
    }
    database_flags {
      name  = "log_min_error_statement"
      value = "error"
    }
    database_flags {
      name  = "log_error_verbosity"
      value = "default" # Postgres's own default, stated so checkov (CKV_GCP_137) can see it
    }
    database_flags {
      name  = "log_temp_files"
      value = "0"
    }
    database_flags {
      name  = "log_min_duration_statement"
      value = "-1"
    }
    database_flags {
      name  = "log_hostname"
      value = "on"
    }
    database_flags {
      name  = "log_duration"
      value = "on"
    }
    database_flags {
      name  = "log_statement"
      value = "ddl"
    }
    database_flags {
      name  = "cloudsql.enable_pgaudit"
      value = "on"
    }
  }

  # A staging plane's database is stopped between runs (activation policy NEVER) by
  # scripts/staging.sh, outside OpenTofu, which only ever sees it running.
  lifecycle {
    ignore_changes = [settings[0].activation_policy]
  }

  depends_on = [google_service_networking_connection.services, google_kms_crypto_key_iam_member.cloudsql]
}

resource "google_sql_database" "databases" {
  for_each = toset(concat(["valxel", "llm_gateway", "audit_sink"], var.gitops ? ["grafana", "langfuse", "estate_mapper"] : [])) # Grafana, Langfuse and Estate Mapper: a tools plane (gitops)
  project  = var.project
  instance = google_sql_database_instance.plane.name
  name     = each.value
}
