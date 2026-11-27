output "plane" {
  description = "What the SDLC tool records and registers with OpenChoreo's control plane."
  value = {
    cloud          = "azure"
    name           = azurerm_kubernetes_cluster.plane.name
    plane_id       = var.name
    subscription   = data.azurerm_client_config.current.subscription_id
    location       = var.location
    resource_group = azurerm_resource_group.plane.name
    oidc_issuer    = azurerm_kubernetes_cluster.plane.oidc_issuer_url
    endpoint       = "https://${azurerm_kubernetes_cluster.plane.fqdn}:443"
    # The API's CA (public): the tool checks it when it reads the agent's CA to register the plane.
    ca_certificate = nonsensitive(azurerm_kubernetes_cluster.plane.kube_config[0].cluster_ca_certificate)
    key_vault_key  = azurerm_key_vault_key.keys["product"].versionless_id
    domain         = var.domain
    name_servers   = azurerm_dns_zone.plane.name_servers
    egress_ip      = azurerm_public_ip.egress.ip_address
  }
}

output "cluster" {
  description = "For the stack's kubernetes and helm providers (Entra sign-in: no credentials here)."
  value = {
    host           = "https://${azurerm_kubernetes_cluster.plane.fqdn}:443"
    ca_certificate = nonsensitive(azurerm_kubernetes_cluster.plane.kube_config[0].cluster_ca_certificate)
  }
}
