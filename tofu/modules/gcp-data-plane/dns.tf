# The plane's public names: <component>.apps.<domain>. The customer delegates the domain to
# name_servers (the tool shows them); cert-manager proves it to Let's Encrypt with DNS-01.
resource "google_dns_managed_zone" "plane" {
  project     = var.project
  name        = var.name
  dns_name    = "${var.domain}."
  description = "Valxel data plane ${var.name}"
  labels      = local.labels
  dnssec_config {
    state = "on"
  }
}
