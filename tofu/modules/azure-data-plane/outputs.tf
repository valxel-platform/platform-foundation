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
    key_vault_key  = azurerm_key_vault_key.keys["product"].versionless_id
    domain         = var.domain
    name_servers   = azurerm_dns_zone.plane.name_servers
    egress_ip      = azurerm_public_ip.egress.ip_address
  }
}

output "cluster" {
  description = "For the stack's kubernetes and helm providers (Entra sign-in: no credentials here)."
  value = {
    host           = azurerm_kubernetes_cluster.plane.kube_config[0].host
    ca_certificate = azurerm_kubernetes_cluster.plane.kube_config[0].cluster_ca_certificate
  }
}
