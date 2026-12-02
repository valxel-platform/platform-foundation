# A managed identity for each of the chart's Kubernetes service accounts, federated through AKS
# Workload Identity (the chart's *.serviceAccountAnnotations: azure.workload.identity/client-id),
# each with only what it needs. Only the provisioner may sign for the Provisioning App.
locals {
  accounts = {
    tool        = { ksa = var.release, about = "the tool's API and workers" }
    provisioner = { ksa = "${var.release}-provisioner", about = "the provisioning worker" }
    audit-sink  = { ksa = "${var.release}-audit-sink", about = "the audit sink" }
    gateway     = { ksa = "${var.release}-llm-gateway", about = "the LLM gateway (Claude in Microsoft Foundry)" }
  }
}

resource "azurerm_user_assigned_identity" "workloads" {
  for_each            = local.accounts
  name                = "${var.name}-${each.key}"
  location            = var.location
  resource_group_name = azurerm_resource_group.plane.name
  tags                = merge(local.tags, { "valxel:for" = each.value.about })
}

resource "azurerm_federated_identity_credential" "workloads" {
  for_each                  = var.mode == "down" ? {} : local.accounts
  name                      = "${var.namespace}-${each.value.ksa}"
  user_assigned_identity_id = azurerm_user_assigned_identity.workloads[each.key].id
  issuer                    = azurerm_kubernetes_cluster.plane[0].oidc_issuer_url
  subject                   = "system:serviceaccount:${var.namespace}:${each.value.ksa}"
  audience                  = ["api://AzureADTokenExchange"]
}

resource "azurerm_role_assignment" "vaults" {
  for_each = {
    "tool/secrets"     = { vault = "tool", role = "Key Vault Secrets User" }
    "tool/sign"        = { vault = "tool", role = "Key Vault Crypto User" }
    "provisioner/sign" = { vault = "provisioner", role = "Key Vault Crypto User" }
  }
  scope                = azurerm_key_vault.vaults[each.value.vault].id
  role_definition_name = each.value.role
  principal_id         = azurerm_user_assigned_identity.workloads[split("/", each.key)[0]].principal_id
}

# Writing an archive means writing a blob and locking it; nothing may delete or overwrite one
# (the locks forbid it anyway). Storage Blob Data Contributor would also grant delete, so this
# role has only what writing and locking need.
resource "azurerm_role_definition" "archive_writer" {
  name        = "${var.name} archive writer"
  scope       = azurerm_storage_account.archives.id
  description = "Write blobs, set their index tags and immutability policies in the plane's locked containers; no delete."
  permissions {
    actions = ["Microsoft.Storage/storageAccounts/blobServices/containers/read"]
    data_actions = [
      "Microsoft.Storage/storageAccounts/blobServices/containers/blobs/read",
      "Microsoft.Storage/storageAccounts/blobServices/containers/blobs/write",
      "Microsoft.Storage/storageAccounts/blobServices/containers/blobs/add/action",
      # The tool writes each record's scope (workspace, product) as blob index tags, which readers'
      # ABAC conditions match: setting them on upload needs tags/write.
      "Microsoft.Storage/storageAccounts/blobServices/containers/blobs/tags/write",
      "Microsoft.Storage/storageAccounts/blobServices/containers/blobs/immutableStorage/runAsSuperUser/action",
    ]
  }
  assignable_scopes = [azurerm_storage_account.archives.id]
}

resource "azurerm_role_assignment" "writers" {
  for_each = {
    "tool/checkpoints" = "checkpoints"
    "tool/anchors"     = "anchors"
    "audit-sink/audit" = "audit"
  }
  scope              = azurerm_storage_container.locked[each.value].id
  role_definition_id = azurerm_role_definition.archive_writer.role_definition_resource_id
  principal_id       = azurerm_user_assigned_identity.workloads[split("/", each.key)[0]].principal_id
}

# The gateway calls Claude in Microsoft Foundry with its Entra token (ss-llm-gateway foundry).
resource "azurerm_role_assignment" "gateway_foundry" {
  count                = var.foundry_resource_id == "" ? 0 : 1
  scope                = var.foundry_resource_id
  role_definition_name = "Cognitive Services User"
  principal_id         = azurerm_user_assigned_identity.workloads["gateway"].principal_id
}

# The data plane's customer-managed key: Crossplane's Cosmos DB, Blob Storage and PostgreSQL
# resources encrypt with keys["products"] through this identity (valxel-azure cmkIdentityId).
resource "azurerm_user_assigned_identity" "products_cmk" {
  name                = "${var.name}-products-cmk"
  location            = var.location
  resource_group_name = azurerm_resource_group.plane.name
  tags                = local.tags
}

resource "azurerm_role_assignment" "products_cmk" {
  scope                = "${azurerm_key_vault.vaults["plane"].id}/keys/${azurerm_key_vault_key.keys["products"].name}"
  role_definition_name = "Key Vault Crypto Service Encryption User"
  principal_id         = azurerm_user_assigned_identity.products_cmk.principal_id
}
