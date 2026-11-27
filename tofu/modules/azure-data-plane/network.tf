resource "azurerm_virtual_network" "plane" {
  name                = var.name
  location            = var.location
  resource_group_name = azurerm_resource_group.plane.name
  address_space       = [var.network_cidrs.vnet]
  tags                = local.tags
}

resource "azurerm_subnet" "nodes" {
  name                            = "nodes"
  resource_group_name             = azurerm_resource_group.plane.name
  virtual_network_name            = azurerm_virtual_network.plane.name
  address_prefixes                = [var.network_cidrs.nodes]
  default_outbound_access_enabled = false
}

# The catalog's private endpoints (Cosmos DB, Blob Storage, Event Hubs, Service Bus).
resource "azurerm_subnet" "endpoints" {
  name                              = "endpoints"
  resource_group_name               = azurerm_resource_group.plane.name
  virtual_network_name              = azurerm_virtual_network.plane.name
  address_prefixes                  = [var.network_cidrs.endpoints]
  private_endpoint_network_policies = "Enabled"
  default_outbound_access_enabled   = false
}

# The catalog's PostgreSQL flexible servers (private access, VNet-integrated).
resource "azurerm_subnet" "postgres" {
  name                            = "postgres"
  resource_group_name             = azurerm_resource_group.plane.name
  virtual_network_name            = azurerm_virtual_network.plane.name
  address_prefixes                = [var.network_cidrs.postgres]
  default_outbound_access_enabled = false
  delegation {
    name = "postgres"
    service_delegation {
      name    = "Microsoft.DBforPostgreSQL/flexibleServers"
      actions = ["Microsoft.Network/virtualNetworks/subnets/join/action"]
    }
  }
}

resource "azurerm_network_security_group" "subnets" {
  for_each            = toset(["nodes", "endpoints", "postgres"])
  name                = "${var.name}-${each.key}"
  location            = var.location
  resource_group_name = azurerm_resource_group.plane.name
  tags                = local.tags
}

resource "azurerm_subnet_network_security_group_association" "subnets" {
  for_each = {
    nodes     = azurerm_subnet.nodes.id
    endpoints = azurerm_subnet.endpoints.id
    postgres  = azurerm_subnet.postgres.id
  }
  subnet_id                 = each.value
  network_security_group_id = azurerm_network_security_group.subnets[each.key].id
}

# Nodes have no public addresses; their egress leaves through the NAT gateway.
resource "azurerm_public_ip" "egress" {
  name                = "${var.name}-egress"
  location            = var.location
  resource_group_name = azurerm_resource_group.plane.name
  allocation_method   = "Static"
  sku                 = "Standard"
  zones               = var.zones
  tags                = local.tags
}

resource "azurerm_nat_gateway" "egress" {
  name                = "${var.name}-egress"
  location            = var.location
  resource_group_name = azurerm_resource_group.plane.name
  sku_name            = "Standard"
  tags                = local.tags
}

resource "azurerm_nat_gateway_public_ip_association" "egress" {
  nat_gateway_id       = azurerm_nat_gateway.egress.id
  public_ip_address_id = azurerm_public_ip.egress.id
}

resource "azurerm_subnet_nat_gateway_association" "nodes" {
  subnet_id      = azurerm_subnet.nodes.id
  nat_gateway_id = azurerm_nat_gateway.egress.id
}

# The private DNS zones the catalog's Compositions name (EnvironmentConfig privateDnsZones,
# postgresDnsZoneId), each linked to this VNet.
locals {
  private_zones = {
    cosmos   = "privatelink.documents.azure.com"
    blob     = "privatelink.blob.core.windows.net"
    eventhub = "privatelink.servicebus.windows.net"
    postgres = "${local.short}.private.postgres.database.azure.com"
  }
}

resource "azurerm_private_dns_zone" "zones" {
  for_each            = local.private_zones
  name                = each.value
  resource_group_name = azurerm_resource_group.plane.name
  tags                = local.tags
}

resource "azurerm_private_dns_zone_virtual_network_link" "zones" {
  for_each              = local.private_zones
  name                  = var.name
  resource_group_name   = azurerm_resource_group.plane.name
  private_dns_zone_name = azurerm_private_dns_zone.zones[each.key].name
  virtual_network_id    = azurerm_virtual_network.plane.id
  tags                  = local.tags
}
