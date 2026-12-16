# Key Vaults, all RBAC-authorised, purge-protected, Premium (HSM-backed keys), private endpoints
# only from the plane plus var.admin_cidrs for the people who import keys:
#
#   plane        the platform's own keys: etcd (AKS KMS), the database's and the storage account's
#                customer-managed keys. Only the cluster, database and storage identities use them.
#   tool         the tool's secrets (VALXEL_AZURE_KEY_VAULT; read by the tool) and the Delivery App's
#                signing key, imported (BYOK) after the first apply: helm_values.github.appKmsKeyId.
#   provisioner  the Provisioning App's signing key alone, so only the provisioner can sign for it.
#
# The GitHub Apps' keys are RSA keys GitHub generates; they are imported, never created here, so no
# private key is ever in state (docs/runbooks/github-app-keys.md: az keyvault key import --hsm).
locals {
  vaults = {
    plane       = "the platform's encryption keys"
    tool        = "the tool's secrets and the Delivery App's key"
    provisioner = "the Provisioning App's key"
  }
  # products: the data plane's key (valxel-azure keyVaultKeyId) for Cosmos DB, Blob Storage and
  # PostgreSQL made by Crossplane, used through the products-cmk identity.
  plane_keys = toset(["etcd", "database", "storage", "products"])
}

resource "azurerm_key_vault" "vaults" {
  for_each                      = local.vaults
  name                          = "${substr(local.short, 0, 10)}-${substr(each.key, 0, 4)}-${local.suffix}"
  location                      = var.location
  resource_group_name           = azurerm_resource_group.plane.name
  tenant_id                     = data.azurerm_client_config.current.tenant_id
  sku_name                      = "premium"
  rbac_authorization_enabled    = true
  purge_protection_enabled      = true
  soft_delete_retention_days    = 90
  public_network_access_enabled = true
  tags                          = merge(local.tags, { "valxel:holds" = each.value })

  # The plane vault stays reachable from Azure's network (RBAC still decides who may use a key): AKS
  # reaches its KMS key over the public endpoint unless the API server is VNet-integrated.
  network_acls {
    default_action = each.key == "plane" ? "Allow" : "Deny"
    bypass         = "AzureServices"
    ip_rules       = values(var.admin_cidrs)
  }
}

# The endpoints serve the cluster only, and each is billed by the hour: they go with it (var.mode down).
resource "azurerm_private_endpoint" "vaults" {
  for_each            = local.run == 1 ? local.vaults : {}
  name                = "${var.name}-vault-${each.key}"
  location            = var.location
  resource_group_name = azurerm_resource_group.plane.name
  subnet_id           = azurerm_subnet.endpoints.id
  tags                = local.tags
  private_service_connection {
    name                           = "vault"
    private_connection_resource_id = azurerm_key_vault.vaults[each.key].id
    subresource_names              = ["vault"]
    is_manual_connection           = false
  }
  private_dns_zone_group {
    name                 = "vault"
    private_dns_zone_ids = [azurerm_private_dns_zone.zones["vault"].id]
  }
}

# Whoever applies this manages the plane vault's keys (the first apply creates them).
resource "azurerm_role_assignment" "applier_keys" {
  scope                = azurerm_key_vault.vaults["plane"].id
  role_definition_name = "Key Vault Crypto Officer"
  principal_id         = data.azurerm_client_config.current.object_id
}

# The admins import the Apps' keys and set the tool's secrets.
resource "azurerm_role_assignment" "admins" {
  for_each = {
    "tool/keys"           = { vault = "tool", role = "Key Vault Crypto Officer" }
    "tool/secrets"        = { vault = "tool", role = "Key Vault Secrets Officer" }
    "provisioner/keys"    = { vault = "provisioner", role = "Key Vault Crypto Officer" }
    "plane/keys-readonly" = { vault = "plane", role = "Key Vault Reader" }
  }
  scope                = azurerm_key_vault.vaults[each.value.vault].id
  role_definition_name = each.value.role
  principal_id         = var.admin_group_object_id
}

# Software-protected keys: Key Vault charges only per request for them, where an HSM key of this size
# is billed every month per key and per version in use. The tools and staging clusters hold no
# customer's product data. The vault stays premium (no fee of its own) so a key can go back to HSM.
# The name changed with the key type: the HSM keys an earlier version made are deleted after their
# users have moved (soft-deleted under purge protection, and no longer billed once unused).
resource "azurerm_key_vault_key" "keys" {
  #checkov:skip=CKV_AZURE_112:Software-protected by choice: the tools and staging clusters hold no product's data, and an HSM key of this size is billed monthly per key and version
  for_each        = local.plane_keys
  name            = "${var.name}-${each.key}-sw"
  key_vault_id    = azurerm_key_vault.vaults["plane"].id
  key_type        = "RSA"
  key_size        = 3072
  key_opts        = ["wrapKey", "unwrapKey", "encrypt", "decrypt"]
  expiration_date = timeadd(plantimestamp(), "17520h")
  tags            = local.tags

  rotation_policy {
    automatic {
      time_before_expiry = "P30D"
    }
    expire_after         = "P2Y"
    notify_before_expiry = "P60D"
  }

  lifecycle {
    ignore_changes        = [expiration_date]
    create_before_destroy = true
  }

  depends_on = [azurerm_role_assignment.applier_keys]
}

# The archives: one storage account, Blob only, no shared keys, encrypted with the plane's key.
# Version-level immutability support is on, so the tool and the sink lock each blob as they write it
# (valxel_sdlc.cloud.azure.storage, ss-audit-sink azure_blob): Locked policies that no one, the
# account's owners included, can shorten or remove.
resource "azurerm_user_assigned_identity" "storage" {
  name                = "${var.name}-storage"
  location            = var.location
  resource_group_name = azurerm_resource_group.plane.name
  tags                = local.tags
}

resource "azurerm_role_assignment" "storage_key" {
  scope                = azurerm_key_vault.vaults["plane"].id
  role_definition_name = "Key Vault Crypto Service Encryption User"
  principal_id         = azurerm_user_assigned_identity.storage.principal_id
}

resource "azurerm_storage_account" "archives" {
  name                              = "${substr(local.short, 0, 12)}arch${local.suffix}"
  location                          = var.location
  resource_group_name               = azurerm_resource_group.plane.name
  account_kind                      = "StorageV2"
  account_tier                      = "Standard"
  account_replication_type          = "ZRS"
  min_tls_version                   = "TLS1_2"
  https_traffic_only_enabled        = true
  shared_access_key_enabled         = false
  default_to_oauth_authentication   = true
  allow_nested_items_to_be_public   = false
  public_network_access_enabled     = false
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

  immutability_policy {
    allow_protected_append_writes = false
    state                         = "Unlocked"
    period_since_creation_in_days = 1
  }

  blob_properties {
    versioning_enabled = true
    delete_retention_policy {
      days = 30
    }
    container_delete_retention_policy {
      days = 30
    }
  }

  sas_policy {
    expiration_period = "00.01:00:00"
  }

  lifecycle {
    prevent_destroy = true
  }

  depends_on = [azurerm_role_assignment.storage_key]
}

# The archives are written only through the private endpoint, from the cluster: it goes with it.
resource "azurerm_private_endpoint" "blob" {
  count               = local.run
  name                = "${var.name}-blob"
  location            = var.location
  resource_group_name = azurerm_resource_group.plane.name
  subnet_id           = azurerm_subnet.endpoints.id
  tags                = local.tags
  private_service_connection {
    name                           = "blob"
    private_connection_resource_id = azurerm_storage_account.archives.id
    subresource_names              = ["blob"]
    is_manual_connection           = false
  }
  private_dns_zone_group {
    name                 = "blob"
    private_dns_zone_ids = [azurerm_private_dns_zone.zones["blob"].id]
  }
}

resource "azurerm_storage_container" "locked" {
  for_each              = toset(["checkpoints", "anchors", "audit"])
  name                  = each.value
  storage_account_id    = azurerm_storage_account.archives.id
  container_access_type = "private"
}

# Nothing is deleted before its lock ends; afterwards, it goes.
resource "azurerm_storage_management_policy" "archives" {
  storage_account_id = azurerm_storage_account.archives.id
  rule {
    name    = "expire-after-retention"
    enabled = true
    filters {
      blob_types   = ["blockBlob"]
      prefix_match = [for c in azurerm_storage_container.locked : "${c.name}/"]
    }
    actions {
      base_blob {
        tier_to_cool_after_days_since_creation_greater_than = 30
        delete_after_days_since_creation_greater_than       = var.retention_days + 1
      }
      version {
        delete_after_days_since_creation = var.retention_days + 1
      }
    }
  }
}

resource "azurerm_monitor_diagnostic_setting" "archives" {
  name                       = "${var.name}-archives"
  target_resource_id         = "${azurerm_storage_account.archives.id}/blobServices/default"
  log_analytics_workspace_id = azurerm_log_analytics_workspace.plane.id
  enabled_log {
    category_group = "audit"
  }
}
