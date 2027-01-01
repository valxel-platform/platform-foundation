# When Flux runs this plane (var.gitops; docs/tools-clusters.md): the controllers it installs act as
# managed identities of their own, federated through AKS Workload Identity, each with only what it needs.
#
#   external-secrets  Key Vault Secrets User on the tool's vault: its secrets, not its keys (the
#                     GitHub Apps' signing keys stay the tool's and the provisioner's alone)
#   certs             DNS Zone Contributor on the tool's zone only: cert-manager's DNS-01 proofs and
#                     external-dns's records
locals {
  gitops_accounts = var.gitops ? {
    external-secrets = { about = "External Secrets: the tool's Key Vault secrets", ksas = ["external-secrets/external-secrets"] }
    certs            = { about = "cert-manager and external-dns: the tool's DNS zone", ksas = ["cert-manager/cert-manager", "external-dns/external-dns"] }
  } : {}
  gitops_bindings = var.mode == "down" ? {} : merge([
    for k, a in local.gitops_accounts : { for ksa in a.ksas : "${k}/${ksa}" => { account = k, ksa = ksa } }
  ]...)
}

resource "azurerm_user_assigned_identity" "gitops" {
  for_each            = local.gitops_accounts
  name                = "${var.name}-${each.key}"
  location            = var.location
  resource_group_name = azurerm_resource_group.plane.name
  tags                = merge(local.tags, { "valxel:for" = each.value.about })
}

resource "azurerm_federated_identity_credential" "gitops" {
  for_each                  = local.gitops_bindings
  name                      = replace(each.value.ksa, "/", "-")
  user_assigned_identity_id = azurerm_user_assigned_identity.gitops[each.value.account].id
  issuer                    = azurerm_kubernetes_cluster.plane[0].oidc_issuer_url
  subject                   = "system:serviceaccount:${replace(each.value.ksa, "/", ":")}"
  audience                  = ["api://AzureADTokenExchange"]
}

resource "azurerm_role_assignment" "gitops_secrets" {
  count                = var.gitops ? 1 : 0
  scope                = azurerm_key_vault.vaults["tool"].id
  role_definition_name = "Key Vault Secrets User"
  principal_id         = azurerm_user_assigned_identity.gitops["external-secrets"].principal_id
}

resource "azurerm_role_assignment" "gitops_dns" {
  count                = var.gitops ? 1 : 0
  scope                = azurerm_dns_zone.tool.id
  role_definition_name = "DNS Zone Contributor"
  principal_id         = azurerm_user_assigned_identity.gitops["certs"].principal_id
}

# The release rehearsal (gitops/apps/release-rehearsal, docs/runbooks/upgrades.md): each proposed
# release run against a point-in-time restore of the tool's server. Its pods act as <name>-rehearsal:
# a role on the plane's resource group to read the tool's server and to restore, change and delete
# servers (the job only names valxel-rehearsal-*), and Storage Blob Data Contributor on the report
# container.
resource "azurerm_storage_container" "rehearsal" {
  count                 = var.gitops ? 1 : 0
  name                  = "rehearsals"
  storage_account_id    = azurerm_storage_account.archives.id
  container_access_type = "private"
}

# Who reads the reports there: the release PR's check, or for a staging plane the release pipeline's
# identity (the corpus evals' result, gitops/apps/release-evals). Reading blobs is a data role, which
# Owner doesn't include.
resource "azurerm_role_assignment" "report_readers" {
  for_each             = var.gitops ? toset(var.report_readers) : toset([])
  scope                = azurerm_storage_container.rehearsal[0].id
  role_definition_name = "Storage Blob Data Reader"
  principal_id         = each.value
}

resource "azurerm_user_assigned_identity" "rehearsal" {
  count               = var.gitops ? 1 : 0
  name                = "${var.name}-rehearsal"
  location            = var.location
  resource_group_name = azurerm_resource_group.plane.name
  tags                = merge(local.tags, { "valxel:for" = "the release rehearsal" })
}

resource "azurerm_federated_identity_credential" "rehearsal" {
  count                     = var.gitops && var.mode != "down" ? 1 : 0
  name                      = "valxel-rehearsal-release-rehearsal"
  user_assigned_identity_id = azurerm_user_assigned_identity.rehearsal[0].id
  issuer                    = azurerm_kubernetes_cluster.plane[0].oidc_issuer_url
  subject                   = "system:serviceaccount:valxel-rehearsal:release-rehearsal"
  audience                  = ["api://AzureADTokenExchange"]
}

resource "azurerm_role_definition" "rehearsal" {
  count       = var.gitops ? 1 : 0
  name        = "${var.name}-release-rehearsal"
  scope       = azurerm_resource_group.plane.id
  description = "Restore the tool's PostgreSQL server to a copy, change and delete copies; nothing else."
  permissions {
    actions = [
      "Microsoft.DBforPostgreSQL/flexibleServers/read",
      "Microsoft.DBforPostgreSQL/flexibleServers/write",
      "Microsoft.DBforPostgreSQL/flexibleServers/delete",
      "Microsoft.DBforPostgreSQL/flexibleServers/databases/read",
      "Microsoft.DBforPostgreSQL/flexibleServers/firewallRules/*",
      "Microsoft.DBforPostgreSQL/flexibleServers/administrators/*",
      "Microsoft.Network/virtualNetworks/subnets/join/action",
      "Microsoft.Network/privateDnsZones/join/action",
      "Microsoft.Resources/deployments/*",
    ]
  }
  assignable_scopes = [azurerm_resource_group.plane.id]
}

resource "azurerm_role_assignment" "rehearsal_servers" {
  count              = var.gitops ? 1 : 0
  scope              = azurerm_resource_group.plane.id
  role_definition_id = azurerm_role_definition.rehearsal[0].role_definition_resource_id
  principal_id       = azurerm_user_assigned_identity.rehearsal[0].principal_id
}

resource "azurerm_role_assignment" "rehearsal_reports" {
  count                = var.gitops ? 1 : 0
  scope                = azurerm_storage_container.rehearsal[0].id
  role_definition_name = "Storage Blob Data Contributor"
  principal_id         = azurerm_user_assigned_identity.rehearsal[0].principal_id
}

# Products' metrics (gitops/apps/grafana): Grafana as a managed identity of its own, through
# Workload Identity. Each product grants it Monitoring Data Reader on its Azure Monitor workspace
# when it connects, so it has nothing here. Langfuse needs no identity: its files are in the
# cluster's own object store (gitops/apps/agent-observability/azure).
resource "azurerm_user_assigned_identity" "grafana" {
  count               = var.gitops ? 1 : 0
  name                = "${var.name}-grafana"
  location            = var.location
  resource_group_name = azurerm_resource_group.plane.name
  tags                = merge(local.tags, { "valxel:for" = "Grafana: products' metrics, where they grant it" })
}

resource "azurerm_federated_identity_credential" "grafana" {
  count                     = var.gitops && var.mode != "down" ? 1 : 0
  name                      = "grafana-grafana"
  user_assigned_identity_id = azurerm_user_assigned_identity.grafana[0].id
  issuer                    = azurerm_kubernetes_cluster.plane[0].oidc_issuer_url
  subject                   = "system:serviceaccount:grafana:grafana"
  audience                  = ["api://AzureADTokenExchange"]
}

# The platform's own metrics (ADR 0013, O1): the tool's /metrics and the agent-trace collector's own,
# scraped by that collector (gitops/apps/agent-observability) and written by remote write to an Azure
# Monitor workspace of this plane's, as products' go to theirs (azure-data-plane observability.tf).
# The collector signs in as <name>-platform-metrics, federated to its service account, with
# Monitoring Metrics Publisher on the rule only; Grafana reads the workspace for the Platform
# organization with Monitoring Data Reader.
resource "azurerm_monitor_workspace" "platform" {
  count               = var.gitops ? 1 : 0
  name                = "${var.name}-platform"
  location            = var.location
  resource_group_name = azurerm_resource_group.plane.name
  tags                = local.tags
}

resource "azurerm_monitor_data_collection_endpoint" "platform" {
  count               = var.gitops ? 1 : 0
  name                = "${var.name}-platform-metrics"
  location            = var.location
  resource_group_name = azurerm_resource_group.plane.name
  kind                = "Linux"
  tags                = local.tags
}

resource "azurerm_monitor_data_collection_rule" "platform" {
  count                       = var.gitops ? 1 : 0
  name                        = "${var.name}-platform-metrics"
  location                    = var.location
  resource_group_name         = azurerm_resource_group.plane.name
  data_collection_endpoint_id = azurerm_monitor_data_collection_endpoint.platform[0].id
  kind                        = "Linux"
  destinations {
    monitor_account {
      monitor_account_id = azurerm_monitor_workspace.platform[0].id
      name               = "workspace"
    }
  }
  data_flow {
    streams      = ["Microsoft-PrometheusMetrics"]
    destinations = ["workspace"]
  }
  tags = local.tags
}

resource "azurerm_user_assigned_identity" "platform_metrics" {
  count               = var.gitops ? 1 : 0
  name                = "${var.name}-platform-metrics"
  location            = var.location
  resource_group_name = azurerm_resource_group.plane.name
  tags                = merge(local.tags, { "valxel:for" = "the agent-trace collector: the platform's own metrics" })
}

resource "azurerm_federated_identity_credential" "platform_metrics" {
  count                     = var.gitops && var.mode != "down" ? 1 : 0
  name                      = "agent-observability-otel-collector"
  user_assigned_identity_id = azurerm_user_assigned_identity.platform_metrics[0].id
  issuer                    = azurerm_kubernetes_cluster.plane[0].oidc_issuer_url
  subject                   = "system:serviceaccount:agent-observability:otel-collector"
  audience                  = ["api://AzureADTokenExchange"]
}

resource "azurerm_role_assignment" "platform_metrics_publisher" {
  count                = var.gitops ? 1 : 0
  scope                = azurerm_monitor_data_collection_rule.platform[0].id
  role_definition_name = "Monitoring Metrics Publisher"
  principal_id         = azurerm_user_assigned_identity.platform_metrics[0].principal_id
}

resource "azurerm_role_assignment" "grafana_platform" {
  count                = var.gitops ? 1 : 0
  scope                = azurerm_monitor_workspace.platform[0].id
  role_definition_name = "Monitoring Data Reader"
  principal_id         = azurerm_user_assigned_identity.grafana[0].principal_id
}

locals {
  platform_metrics_write_url = var.gitops ? join("", [
    azurerm_monitor_data_collection_endpoint.platform[0].metrics_ingestion_endpoint,
    "/dataCollectionRules/", azurerm_monitor_data_collection_rule.platform[0].immutable_id,
    "/streams/Microsoft-PrometheusMetrics/api/v1/write?api-version=2023-04-24",
  ]) : ""
}
