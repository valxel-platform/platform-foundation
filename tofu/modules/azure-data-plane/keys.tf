# One Key Vault (RBAC, purge protection, no public secrets): the etcd key and the product's key, which
# Cosmos DB, Blob Storage and PostgreSQL encrypt with (keyVaultKeyId in the EnvironmentConfig). The
# deploy identity creates the keys (Key Vault Crypto Officer, from the connect template); the services
# reach the product key through their own identity, given only Key Vault Crypto Service Encryption User.
resource "azurerm_key_vault" "plane" {
  #checkov:skip=CKV_AZURE_189:The plane-builder Job (outside this VNet) creates the keys and AKS's KMS plugin reads them over the public endpoint; the vault holds keys only, and Entra RBAC guards it
  name                          = "vx${local.short}${local.suffix}"
  location                      = var.location
  resource_group_name           = azurerm_resource_group.plane.name
  tenant_id                     = data.azurerm_client_config.current.tenant_id
  sku_name                      = var.hsm_keys ? "premium" : "standard"
  rbac_authorization_enabled    = true
  purge_protection_enabled      = true
  soft_delete_retention_days    = 90
  public_network_access_enabled = true # AKS's KMS plugin and the tool reach it; data in it is keys only
  network_acls {
    bypass         = "AzureServices"
    default_action = "Allow"
  }
  tags = local.tags
}

# HSM keys only where a regulated product's production data is (var.hsm_keys): Key Vault bills an
# HSM key of this size every month per key and per version in use; software keys only per request.
# The name follows the key type, so changing it makes the new key before its users move off the old.
resource "azurerm_key_vault_key" "keys" {
  #checkov:skip=CKV_AZURE_112:HSM is var.hsm_keys: on for a PHI or payments product's production plane, software elsewhere to avoid a monthly fee per key and version
  for_each     = toset(["etcd", "product"])
  name         = var.hsm_keys ? "${each.value}-hsm" : each.value
  key_vault_id = azurerm_key_vault.plane.id
  key_type     = var.hsm_keys ? "RSA-HSM" : "RSA"
  key_size     = 3072
  key_opts     = ["wrapKey", "unwrapKey", "encrypt", "decrypt"]
  # Rotated yearly by the policy below; the first version's own expiry is a backstop.
  expiration_date = timeadd(plantimestamp(), "17520h")
  rotation_policy {
    automatic {
      time_before_expiry = "P30D"
    }
    expire_after         = "P1Y"
    notify_before_expiry = "P29D"
  }
  tags = local.tags
  lifecycle {
    ignore_changes        = [expiration_date]
    create_before_destroy = true
  }
}

# What the catalog's services use to reach the product key (cmkIdentityId).
resource "azurerm_user_assigned_identity" "cmk" {
  name                = "${var.name}-cmk"
  location            = var.location
  resource_group_name = azurerm_resource_group.plane.name
  tags                = local.tags
}

resource "azurerm_role_assignment" "cmk" {
  scope                = azurerm_key_vault.plane.id
  role_definition_name = "Key Vault Crypto Service Encryption User"
  principal_id         = azurerm_user_assigned_identity.cmk.principal_id
}
