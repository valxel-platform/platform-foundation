# Cloud KMS: one key ring for the plane. The GitHub Apps' keys are imported (import-only, no first
# version: the App's PEM is wrapped and imported by hand, docs/self-hosted.md "On Google Cloud"), so no
# process ever holds them. Symmetric keys rotate every 90 days.
resource "google_kms_key_ring" "plane" {
  project    = var.project
  name       = var.name
  location   = var.region
  depends_on = [google_project_service.apis]
}

locals {
  symmetric = toset(["gke-secrets", "database", "storage", "files"])
}

resource "google_kms_crypto_key" "keys" {
  for_each        = local.symmetric
  name            = each.value
  key_ring        = google_kms_key_ring.plane.id
  purpose         = "ENCRYPT_DECRYPT"
  rotation_period = "7776000s"
  labels          = local.labels
  lifecycle {
    prevent_destroy = true
  }
}

resource "google_kms_crypto_key" "github_apps" {
  for_each                      = toset(["github-app-delivery", "github-app-provisioner"])
  name                          = each.value
  key_ring                      = google_kms_key_ring.plane.id
  purpose                       = "ASYMMETRIC_SIGN"
  import_only                   = true
  skip_initial_version_creation = true
  labels                        = local.labels
  version_template {
    algorithm        = "RSA_SIGN_PKCS1_2048_SHA256"
    protection_level = "HSM"
  }
  lifecycle {
    prevent_destroy = true
  }
}

resource "google_kms_key_ring_import_job" "github_apps" {
  key_ring         = google_kms_key_ring.plane.id
  import_job_id    = "${var.name}-github-apps"
  import_method    = "RSA_OAEP_3072_SHA256_AES_256"
  protection_level = "HSM"
}

# Each Google service agent that encrypts with a key.
data "google_project" "this" {
  project_id = var.project
}

resource "google_kms_crypto_key_iam_member" "gke_secrets" {
  crypto_key_id = google_kms_crypto_key.keys["gke-secrets"].id
  role          = "roles/cloudkms.cryptoKeyEncrypterDecrypter"
  member        = "serviceAccount:service-${data.google_project.this.number}@container-engine-robot.iam.gserviceaccount.com"
}

# Cloud SQL's service agent only exists once something asks for it: in a new project, enabling the
# API isn't enough, and granting it the key fails with "does not exist". This makes it.
resource "google_project_service_identity" "cloudsql" {
  provider   = google-beta
  project    = var.project
  service    = "sqladmin.googleapis.com"
  depends_on = [google_project_service.apis]
}

resource "google_kms_crypto_key_iam_member" "cloudsql" {
  crypto_key_id = google_kms_crypto_key.keys["database"].id
  role          = "roles/cloudkms.cryptoKeyEncrypterDecrypter"
  member        = "serviceAccount:${google_project_service_identity.cloudsql.email}"
}

data "google_storage_project_service_account" "gcs" {
  project = var.project
}

resource "google_kms_crypto_key_iam_member" "storage" {
  crypto_key_id = google_kms_crypto_key.keys["storage"].id
  role          = "roles/cloudkms.cryptoKeyEncrypterDecrypter"
  member        = "serviceAccount:${data.google_storage_project_service_account.gcs.email_address}"
}

# The three locked buckets. Per-object retention is on, so the tool and the sink set each object's
# retention in Locked mode as they write it (valxel_sdlc.cloud.gcp.storage): no one can shorten it or
# delete the object until it ends, the project owner included.
locals {
  buckets = {
    checkpoints = "regulated lanes' checkpoint history"
    anchors     = "the audit hash chains' heads"
    audit       = "the audit sink's locked copy"
  }
}

resource "google_storage_bucket" "locked" {
  for_each                    = local.buckets
  project                     = var.project
  name                        = "${var.name}-${each.key}-${data.google_project.this.number}"
  location                    = var.region
  storage_class               = "STANDARD"
  uniform_bucket_level_access = true
  public_access_prevention    = "enforced"
  force_destroy               = false
  enable_object_retention     = true
  labels                      = merge(local.labels, { "valxel-holds" = each.key })

  versioning {
    enabled = true
  }
  encryption {
    default_kms_key_name = google_kms_crypto_key.keys["storage"].id
  }
  logging {
    log_bucket = google_storage_bucket.access_logs.name
  }
  # Nothing is deleted before its retention ends; afterwards, it goes.
  lifecycle_rule {
    condition {
      age = var.retention_days + 1
    }
    action {
      type = "Delete"
    }
  }

  depends_on = [google_kms_crypto_key_iam_member.storage]
}

resource "google_storage_bucket" "access_logs" {
  project                     = var.project
  name                        = "${var.name}-access-logs-${data.google_project.this.number}"
  location                    = var.region
  uniform_bucket_level_access = true
  public_access_prevention    = "enforced"
  labels                      = local.labels
  versioning {
    enabled = true
  }
  lifecycle_rule {
    condition {
      age = 365
    }
    action {
      type = "Delete"
    }
  }
}
