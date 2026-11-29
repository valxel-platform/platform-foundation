# The tool's shared artifacts (artifacts.* in the chart: ReadWriteMany, mounted by the API and the
# workers): a premium NFS share behind a private endpoint, no shared keys. NFS carries no TLS of its
# own; the share is reachable only inside the VNet. Mount it with a static PersistentVolume (Azure
# Files CSI, protocol nfs: docs/azure-staging.md).
resource "azurerm_storage_account" "files" {
  count                             = local.run
  name                              = "${substr(local.short, 0, 12)}file${local.suffix}"
  location                          = var.location
  resource_group_name               = azurerm_resource_group.plane.name
  account_kind                      = "FileStorage"
  account_tier                      = "Premium"
  account_replication_type          = "ZRS"
  min_tls_version                   = "TLS1_2"
  https_traffic_only_enabled        = false
  shared_access_key_enabled         = false
  public_network_access_enabled     = false
  allow_nested_items_to_be_public   = false
  infrastructure_encryption_enabled = true
  tags                              = local.tags

  identity {
    type         = "UserAssigned"
    identity_ids = [azurerm_user_assigned_identity.storage.id]
  }

  customer_managed_key {
    key_vault_key_id          = azurerm_key_vault_key.keys["storage"].versionless_id
    user_assigned_identity_id = azurerm_user_assigned_identity.storage.id
  }

  share_properties {
    retention_policy {
      days = 14
    }
  }

  sas_policy {
    expiration_period = "00.01:00:00"
  }

  depends_on = [azurerm_role_assignment.storage_key]
}

resource "azurerm_storage_share" "artifacts" {
  count              = local.run
  name               = "artifacts"
  storage_account_id = azurerm_storage_account.files[0].id
  quota              = var.files_quota_gb
  enabled_protocol   = "NFS"
}

resource "azurerm_private_endpoint" "files" {
  count               = local.run
  name                = "${var.name}-files"
  location            = var.location
  resource_group_name = azurerm_resource_group.plane.name
  subnet_id           = azurerm_subnet.endpoints.id
  tags                = local.tags
  private_service_connection {
    name                           = "file"
    private_connection_resource_id = azurerm_storage_account.files[0].id
    subresource_names              = ["file"]
    is_manual_connection           = false
  }
  private_dns_zone_group {
    name                 = "file"
    private_dns_zone_ids = [azurerm_private_dns_zone.zones["file"].id]
  }
}
