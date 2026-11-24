resource "azurerm_dns_zone" "tool" {
  name                = var.domain
  resource_group_name = azurerm_resource_group.plane.name
  tags                = local.tags
}
