# The tool's shared artifacts (ReadWriteMany: artifacts.storageClassName). The chart's PVC uses a
# StorageClass of the Filestore CSI driver that names this instance's network; or this instance
# directly, through a PersistentVolume, when its size should stay fixed.
resource "google_filestore_instance" "artifacts" {
  count    = local.run
  project  = var.project
  name     = "${var.name}-artifacts"
  location = var.filestore_tier == "BASIC_HDD" || var.filestore_tier == "BASIC_SSD" ? "${var.region}-a" : var.region
  tier     = var.filestore_tier
  labels   = local.labels

  file_shares {
    name        = "artifacts"
    capacity_gb = 1024
  }
  networks {
    network      = google_compute_network.plane.id
    modes        = ["MODE_IPV4"]
    connect_mode = "PRIVATE_SERVICE_ACCESS"
  }
  kms_key_name = var.filestore_tier == "BASIC_HDD" || var.filestore_tier == "BASIC_SSD" ? null : google_kms_crypto_key.keys["files"].id

  depends_on = [google_service_networking_connection.services]
}
