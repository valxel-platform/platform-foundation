output "plane" {
  description = "What the SDLC tool records and registers with OpenChoreo's control plane."
  value = {
    cloud    = "gcp"
    name     = google_container_cluster.plane.name
    plane_id = var.name
    project  = var.project
    region   = var.region
    endpoint = google_container_cluster.plane.endpoint
    # The API's CA (public): the tool checks it when it reads the agent's CA to register the plane.
    ca_certificate = google_container_cluster.plane.master_auth[0].cluster_ca_certificate
    network        = google_compute_network.plane.id
    kms_key_name   = google_kms_crypto_key.keys["product"].id
    domain         = var.domain
    name_servers   = google_dns_managed_zone.plane.name_servers
  }
}

output "cluster" {
  description = "For the stack's kubernetes and helm providers."
  value = {
    endpoint       = google_container_cluster.plane.endpoint
    ca_certificate = google_container_cluster.plane.master_auth[0].cluster_ca_certificate
  }
}
