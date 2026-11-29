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

# Private endpoints: the plane's own (Key Vault, files) and products' (Cosmos DB, Blob Storage,
# Event Hubs) when this network is also a data plane's.
resource "azurerm_subnet" "endpoints" {
  name                              = "endpoints"
  resource_group_name               = azurerm_resource_group.plane.name
  virtual_network_name              = azurerm_virtual_network.plane.name
  address_prefixes                  = [var.network_cidrs.endpoints]
  private_endpoint_network_policies = "Enabled"
  default_outbound_access_enabled   = false
}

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

# Each subnet has its own NSG. Azure's defaults admit only the VNet and load balancers; AKS adds the
# rules its load balancers need to the nodes' group.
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

# Egress through a NAT gateway with a fixed address (customers can allowlist it). The address
# outlives a staging run; the gateway, billed by the hour, goes with the cluster (var.mode down).
resource "azurerm_public_ip" "egress" {
  name                = "${var.name}-egress"
  location            = var.location
  resource_group_name = azurerm_resource_group.plane.name
  allocation_method   = "Static"
  sku                 = "Standard"
  zones               = ["1", "2", "3"]
  tags                = local.tags
}

resource "azurerm_nat_gateway" "egress" {
  count               = local.run
  name                = var.name
  location            = var.location
  resource_group_name = azurerm_resource_group.plane.name
  sku_name            = "Standard"
  tags                = local.tags
}

resource "azurerm_nat_gateway_public_ip_association" "egress" {
  count                = local.run
  nat_gateway_id       = azurerm_nat_gateway.egress[0].id
  public_ip_address_id = azurerm_public_ip.egress.id
}

resource "azurerm_subnet_nat_gateway_association" "nodes" {
  count          = local.run
  subnet_id      = azurerm_subnet.nodes.id
  nat_gateway_id = azurerm_nat_gateway.egress[0].id
}

# Private DNS zones, linked to the VNet: the plane's PostgreSQL, Key Vault and files, and the
# zones products' private endpoints register in (platform-resources azure/, valxel-azure).
locals {
  private_zones = {
    postgres = "${var.name}.postgres.database.azure.com"
    vault    = "privatelink.vaultcore.azure.net"
    file     = "privatelink.file.core.windows.net"
    blob     = "privatelink.blob.core.windows.net"
    cosmos   = "privatelink.documents.azure.com"
    eventhub = "privatelink.servicebus.windows.net"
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
  name                  = "${var.name}-${each.key}"
  resource_group_name   = azurerm_resource_group.plane.name
  private_dns_zone_name = azurerm_private_dns_zone.zones[each.key].name
  virtual_network_id    = azurerm_virtual_network.plane.id
  tags                  = local.tags
}
