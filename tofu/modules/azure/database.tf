# One PostgreSQL flexible server with a database each for the tool, the gateway and the audit sink
# (the chart README's "Postgres"). Private access only, through the delegated subnet. The
# administrator is the Entra ID admin group: the password login's password is generated here and
# never stored (write-only), so it is in no state file; the bootstrap job makes the logins.
resource "azurerm_user_assigned_identity" "database" {
  name                = "${var.name}-database"
  location            = var.location
  resource_group_name = azurerm_resource_group.plane.name
  tags                = local.tags
}

resource "azurerm_role_assignment" "database_key" {
  scope                = azurerm_key_vault.vaults["plane"].id
  role_definition_name = "Key Vault Crypto Service Encryption User"
  principal_id         = azurerm_user_assigned_identity.database.principal_id
}

ephemeral "random_password" "database" {
  length  = 40
  special = false
}

resource "azurerm_postgresql_flexible_server" "plane" {
  name                              = "${var.name}-${local.suffix}"
  location                          = var.location
  resource_group_name               = azurerm_resource_group.plane.name
  version                           = "17"
  sku_name                          = var.database_sku
  storage_mb                        = 65536
  auto_grow_enabled                 = true
  backup_retention_days             = 35
  geo_redundant_backup_enabled      = var.database_ha
  zone                              = "1"
  delegated_subnet_id               = azurerm_subnet.postgres.id
  private_dns_zone_id               = azurerm_private_dns_zone.zones["postgres"].id
  public_network_access_enabled     = false
  administrator_login               = "valxeladmin"
  administrator_password_wo         = ephemeral.random_password.database.result
  administrator_password_wo_version = 1
  tags                              = local.tags

  authentication {
    active_directory_auth_enabled = true
    password_auth_enabled         = true
    tenant_id                     = data.azurerm_client_config.current.tenant_id
  }

  identity {
    type         = "UserAssigned"
    identity_ids = [azurerm_user_assigned_identity.database.id]
  }

  customer_managed_key {
    key_vault_key_id                  = azurerm_key_vault_key.keys["database"].versionless_id
    primary_user_assigned_identity_id = azurerm_user_assigned_identity.database.id
  }

  dynamic "high_availability" {
    for_each = var.database_ha ? [1] : []
    content {
      mode                      = "ZoneRedundant"
      standby_availability_zone = "2"
    }
  }

  depends_on = [azurerm_private_dns_zone_virtual_network_link.zones, azurerm_role_assignment.database_key]
}

resource "azurerm_postgresql_flexible_server_active_directory_administrator" "admins" {
  server_name         = azurerm_postgresql_flexible_server.plane.name
  resource_group_name = azurerm_resource_group.plane.name
  tenant_id           = data.azurerm_client_config.current.tenant_id
  object_id           = var.admin_group_object_id
  principal_name      = "${var.name}-admins"
  principal_type      = "Group"
}

resource "azurerm_postgresql_flexible_server_configuration" "settings" {
  for_each = {
    "require_secure_transport" = "on"
    "log_checkpoints"          = "on"
    "log_connections"          = "on"
    "log_disconnections"       = "on"
  }
  name      = each.key
  server_id = azurerm_postgresql_flexible_server.plane.id
  value     = each.value
}

resource "azurerm_postgresql_flexible_server_database" "dbs" {
  for_each  = toset(concat(["valxel", "llm_gateway", "audit"], var.gitops ? ["grafana", "langfuse", "estate_mapper"] : [])) # Grafana, Langfuse and Estate Mapper: a tools plane (gitops)
  name      = each.value
  server_id = azurerm_postgresql_flexible_server.plane.id
  charset   = "UTF8"
  collation = "en_US.utf8"
}

# What prevent_destroy did, as a lock a staging plane can do without. A staging plane keeps its
# database between runs too (stopped: scripts/staging.sh), so its logins and secrets carry over.
resource "azurerm_management_lock" "database" {
  count      = var.deletion_protection ? 1 : 0
  name       = "${var.name}-database"
  scope      = azurerm_postgresql_flexible_server.plane.id
  lock_level = "CanNotDelete"
  notes      = "The tool's records. Lift this lock on purpose (var.deletion_protection) before deleting."
}
