# The plane's public names: <component>.apps.<domain>. The customer delegates the domain to
# name_servers; cert-manager proves it to Let's Encrypt with DNS-01 (DNS Zone Contributor on the
# subscription, from the connect template).
resource "azurerm_dns_zone" "plane" {
  name                = var.domain
  resource_group_name = azurerm_resource_group.plane.name
  tags                = local.tags
}
