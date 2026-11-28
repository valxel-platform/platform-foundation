data "google_compute_zones" "up" {
  project = var.project
  region  = var.region
  status  = "UP"
}

locals {
  zones = slice(sort(data.google_compute_zones.up.names), 0, var.zone_count)
  # Non-production in one zone is a zonal cluster: its control plane in that zone, and the cluster
  # fee covered by GKE's free tier (one zonal cluster per billing account). Production is regional:
  # a control plane in every zone, the regional SLA.
  zonal = var.env == "nonprod" && var.zone_count == 1
  where = local.zonal ? local.zones[0] : var.region
}

resource "google_container_cluster" "plane" {
  project  = var.project
  name     = var.name
  location = local.where
  # The zones the nodes run in (a zonal cluster's are its own zone).
  node_locations = local.zonal ? null : local.zones

  network         = google_compute_network.plane.id
  subnetwork      = google_compute_subnetwork.nodes.id
  networking_mode = "VPC_NATIVE"
  ip_allocation_policy {
    cluster_secondary_range_name  = "pods"
    services_secondary_range_name = "services"
  }

  # Dataplane V2 (Cilium) enforces Kubernetes NetworkPolicy (docs/gcp-egress.md).
  datapath_provider = "ADVANCED_DATAPATH"

  private_cluster_config {
    enable_private_nodes    = true
    enable_private_endpoint = false
    master_ipv4_cidr_block  = var.network_cidrs.control_plane
  }
  # The control plane answers only the listed ranges: the SDLC tool's egress (it applies this stack
  # and the catalog's first install) and the customer's own admins.
  master_authorized_networks_config {
    dynamic "cidr_blocks" {
      for_each = var.admin_cidrs
      content {
        display_name = cidr_blocks.key
        cidr_block   = cidr_blocks.value
      }
    }
  }

  workload_identity_config {
    workload_pool = "${var.project}.svc.id.goog"
  }
  release_channel {
    channel = var.release_channel
  }
  addons_config {
    gce_persistent_disk_csi_driver_config {
      enabled = true
    }
  }
  database_encryption {
    state    = "ENCRYPTED"
    key_name = google_kms_crypto_key.keys["gke-secrets"].id
  }
  enable_shielded_nodes       = true
  enable_intranode_visibility = true
  enable_legacy_abac          = false
  # The project's Binary Authorization policy decides which images run (the default allows all;
  # the customer can require the platform's signatures).
  binary_authorization {
    evaluation_mode = "PROJECT_SINGLETON_POLICY_ENFORCE"
  }
  master_auth {
    client_certificate_config {
      issue_client_certificate = false
    }
  }
  resource_labels = local.labels

  node_config {
    workload_metadata_config {
      mode = "GKE_METADATA"
    }
    shielded_instance_config {
      enable_secure_boot          = true
      enable_integrity_monitoring = true
    }
  }
  remove_default_node_pool = true
  initial_node_count       = 1
  deletion_protection      = var.env == "prod"

  depends_on = [google_kms_crypto_key_iam_member.gke_secrets, google_service_networking_connection.services]
}

# The platform's own pods (Flux, Crossplane, db-logins, the OpenChoreo agent): never spot.
resource "google_container_node_pool" "system" {
  project  = var.project
  name     = "system"
  location = local.where
  cluster  = google_container_cluster.plane.name
  autoscaling {
    min_node_count = 1
    max_node_count = 3
  }
  management {
    auto_repair  = true
    auto_upgrade = true
  }
  node_config {
    machine_type    = var.system_machine_type
    service_account = var.service_accounts.nodes
    oauth_scopes    = ["https://www.googleapis.com/auth/cloud-platform"]
    image_type      = "COS_CONTAINERD"
    labels          = merge(local.labels, { "valxel.dev/pool" = "system" })
    workload_metadata_config {
      mode = "GKE_METADATA"
    }
    shielded_instance_config {
      enable_secure_boot          = true
      enable_integrity_monitoring = true
    }
  }
}

# The product's components: autoscaled between the template's bounds, on spot VMs off production.
resource "google_container_node_pool" "workloads" {
  project  = var.project
  name     = "workloads"
  location = local.where
  cluster  = google_container_cluster.plane.name
  autoscaling {
    min_node_count = var.nodes.min
    max_node_count = var.nodes.max
  }
  management {
    auto_repair  = true
    auto_upgrade = true
  }
  node_config {
    machine_type    = var.nodes.machine_type
    spot            = var.nodes.spot
    service_account = var.service_accounts.nodes
    oauth_scopes    = ["https://www.googleapis.com/auth/cloud-platform"]
    image_type      = "COS_CONTAINERD"
    labels          = merge(local.labels, { "valxel.dev/pool" = "workloads" })
    workload_metadata_config {
      mode = "GKE_METADATA"
    }
    shielded_instance_config {
      enable_secure_boot          = true
      enable_integrity_monitoring = true
    }
  }
}
