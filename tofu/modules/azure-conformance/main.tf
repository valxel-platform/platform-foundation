# What agentic-sdlc's nightly cloud-conformance job (tests/live/test_azure_conformance.py) works on,
# in the sandbox non-production subscription: a Key Vault with an RSA signing key and room for its
# own short-lived secrets, a storage account with version-level immutability, and read access to
# the subscription's inventory (Resource Graph) and costs. Nothing here runs.
#
# GitHub's hosted runners have no fixed addresses, so these two take public traffic; access is
# Entra ID only (RBAC, no access policies, no shared keys), and they hold test data only.

terraform {
  required_version = ">= 1.11"
  required_providers {
    azurerm = { source = "hashicorp/azurerm", version = "~> 4.40" }
  }
}

data "azurerm_client_config" "current" {}

locals {
  tags   = merge(var.tags, { "valxel:managed-by" = "platform-foundation", "valxel:kind" = "conformance" })
  suffix = substr(sha256(data.azurerm_client_config.current.subscription_id), 0, 8)
}

resource "azurerm_resource_group" "conformance" {
  name     = "valxel-conformance"
  location = var.location
  tags     = local.tags
}

resource "azurerm_key_vault" "conformance" {
  #checkov:skip=CKV_AZURE_109:GitHub-hosted runners have no fixed addresses; RBAC only, test data only
  #checkov:skip=CKV_AZURE_189:As above: the nightly job reaches it from GitHub's runners
  #checkov:skip=CKV2_AZURE_32:No private endpoint for the same reason
  name                          = "vxconf${local.suffix}"
  location                      = var.location
  resource_group_name           = azurerm_resource_group.conformance.name
  tenant_id                     = data.azurerm_client_config.current.tenant_id
  sku_name                      = "standard"
  rbac_authorization_enabled    = true
  purge_protection_enabled      = true
  soft_delete_retention_days    = 7
  public_network_access_enabled = true
  network_acls {
    default_action = "Allow"
    bypass         = "AzureServices"
  }
  tags = local.tags
}

resource "azurerm_role_assignment" "vault" {
  for_each             = toset(["Key Vault Crypto User", "Key Vault Secrets Officer"])
  scope                = azurerm_key_vault.conformance.id
  role_definition_name = each.value
  principal_id         = var.principal_id
}

# Whoever applies this makes the key; the nightly identity only signs with it.
resource "azurerm_role_assignment" "applier" {
  scope                = azurerm_key_vault.conformance.id
  role_definition_name = "Key Vault Crypto Officer"
  principal_id         = data.azurerm_client_config.current.object_id
}

resource "azurerm_key_vault_key" "signing" {
  #checkov:skip=CKV_AZURE_112:Test signing only; a software key is enough
  #checkov:skip=CKV_AZURE_40:A test key with no expiry, so the nightly job doesn't start failing on a date
  name         = "signing"
  key_vault_id = azurerm_key_vault.conformance.id
  key_type     = "RSA"
  key_size     = 2048
  key_opts     = ["sign", "verify"]
  depends_on   = [azurerm_role_assignment.applier]
}

resource "azurerm_storage_account" "locked" {
  #checkov:skip=CKV_AZURE_59:GitHub-hosted runners have no fixed addresses; Entra ID only, test data only
  #checkov:skip=CKV2_AZURE_33:No private endpoint for the same reason
  #checkov:skip=CKV2_AZURE_1:Test objects only; Microsoft-managed keys
  #checkov:skip=CKV_AZURE_206:Test objects only; locally redundant is enough
  #checkov:skip=CKV2_AZURE_40:Shared keys are off (shared_access_key_enabled = false)
  #checkov:skip=CKV_AZURE_33:No queues here
  #checkov:skip=CKV2_AZURE_38:Soft delete would keep deleted test objects
  #checkov:skip=CKV_AZURE_43:The name is vxconf + 8 hex characters (lowercase, 14 long); checkov can't read the expression
  name                            = "vxconf${local.suffix}"
  location                        = var.location
  resource_group_name             = azurerm_resource_group.conformance.name
  account_tier                    = "Standard"
  account_replication_type        = "LRS"
  min_tls_version                 = "TLS1_2"
  shared_access_key_enabled       = false
  allow_nested_items_to_be_public = false
  default_to_oauth_authentication = true
  public_network_access_enabled   = true
  tags                            = local.tags

  immutability_policy {
    allow_protected_append_writes = false
    state                         = "Unlocked"
    period_since_creation_in_days = 1
  }
  blob_properties {
    versioning_enabled = true
  }
  sas_policy {
    expiration_period = "00.01:00:00"
  }
}

resource "azurerm_storage_container" "locked" {
  #checkov:skip=CKV2_AZURE_21:Test objects only; no read logging
  name                  = "conformance"
  storage_account_id    = azurerm_storage_account.locked.id
  container_access_type = "private"
}

resource "azurerm_storage_management_policy" "expire" {
  storage_account_id = azurerm_storage_account.locked.id
  rule {
    name    = "expire"
    enabled = true
    filters {
      blob_types = ["blockBlob"]
    }
    actions {
      base_blob {
        delete_after_days_since_creation_greater_than = 3
      }
      version {
        delete_after_days_since_creation = 3
      }
    }
  }
}

# Writing a locked blob needs the immutability action (runAsSuperUser), which Storage Blob Data
# Contributor lacks (only Storage Blob Data Owner has it, with much more); tags as the tool's
# archive role has them. No delete: the locks forbid it, and the lifecycle rule clears the blobs.
resource "azurerm_role_definition" "locked_writer" {
  name        = "valxel conformance locked writer ${azurerm_storage_account.locked.name}"
  scope       = azurerm_storage_account.locked.id
  description = "Write, read and list blobs, set their tags and their immutability policies; no delete."
  permissions {
    actions = ["Microsoft.Storage/storageAccounts/blobServices/containers/read"]
    data_actions = [
      "Microsoft.Storage/storageAccounts/blobServices/containers/blobs/read",
      "Microsoft.Storage/storageAccounts/blobServices/containers/blobs/write",
      "Microsoft.Storage/storageAccounts/blobServices/containers/blobs/add/action",
      "Microsoft.Storage/storageAccounts/blobServices/containers/blobs/tags/read",
      "Microsoft.Storage/storageAccounts/blobServices/containers/blobs/tags/write",
      "Microsoft.Storage/storageAccounts/blobServices/containers/blobs/immutableStorage/runAsSuperUser/action",
    ]
  }
  assignable_scopes = [azurerm_storage_account.locked.id]
}

resource "azurerm_role_assignment" "storage" {
  scope              = azurerm_storage_account.locked.id
  role_definition_id = azurerm_role_definition.locked_writer.role_definition_resource_id
  principal_id       = var.principal_id
}

resource "azurerm_role_assignment" "read" {
  for_each             = toset(["Reader", "Cost Management Reader"])
  scope                = "/subscriptions/${data.azurerm_client_config.current.subscription_id}"
  role_definition_name = each.value
  principal_id         = var.principal_id
}
