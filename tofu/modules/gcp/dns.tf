resource "google_dns_managed_zone" "tool" {
  project     = var.project
  name        = replace(var.name, ".", "-")
  dns_name    = "${var.domain}."
  description = "The SDLC tool's public name"
  labels      = local.labels
  dnssec_config {
    state = "on"
  }
  depends_on = [google_project_service.apis]
}
