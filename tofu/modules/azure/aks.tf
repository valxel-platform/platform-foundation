# The cluster's own identity: it reads the etcd key and joins nodes to the subnet.
resource "azurerm_user_assigned_identity" "cluster" {
  name                = "${var.name}-cluster"
  location            = var.location
  resource_group_name = azurerm_resource_group.plane.name
  tags                = local.tags
}

resource "azurerm_role_assignment" "cluster_etcd_key" {
  scope                = azurerm_key_vault.vaults["plane"].id
  role_definition_name = "Key Vault Crypto User"
  principal_id         = azurerm_user_assigned_identity.cluster.principal_id
}

resource "azurerm_role_assignment" "cluster_network" {
  scope                = azurerm_virtual_network.plane.id
  role_definition_name = "Network Contributor"
  principal_id         = azurerm_user_assigned_identity.cluster.principal_id
}

resource "azurerm_kubernetes_cluster" "plane" {
  #checkov:skip=CKV_AZURE_170:Staging runs on the Free tier (no uptime SLA, no fee); var.sku_tier is Standard everywhere else
  count               = local.run
  name                = var.name
  location            = var.location
  resource_group_name = azurerm_resource_group.plane.name
  dns_prefix          = var.name
  kubernetes_version  = var.kubernetes_version
  sku_tier            = var.sku_tier
  tags                = local.tags

  automatic_upgrade_channel = "stable"
  node_os_upgrade_channel   = "NodeImage"

  identity {
    type         = "UserAssigned"
    identity_ids = [azurerm_user_assigned_identity.cluster.id]
  }

  # Entra ID only: no local accounts, no client certificates; admins are var.admin_group_object_id.
  local_account_disabled = true
  azure_active_directory_role_based_access_control {
    azure_rbac_enabled     = true
    tenant_id              = data.azurerm_client_config.current.tenant_id
    admin_group_object_ids = [var.admin_group_object_id]
  }
  role_based_access_control_enabled = true

  oidc_issuer_enabled       = true
  workload_identity_enabled = true

  api_server_access_profile {
    authorized_ip_ranges = values(var.admin_cidrs)
  }

  network_profile {
    network_plugin      = "azure"
    network_plugin_mode = "overlay"
    network_data_plane  = "cilium"
    network_policy      = "cilium"
    outbound_type       = "userAssignedNATGateway"
    pod_cidr            = var.network_cidrs.pods
    service_cidr        = var.network_cidrs.services
    dns_service_ip      = var.network_cidrs.dns
    dynamic "advanced_networking" {
      for_each = var.acns ? [1] : []
      content {
        observability_enabled = true
        security_enabled      = true
      }
    }
  }

  key_management_service {
    key_vault_key_id         = azurerm_key_vault_key.keys["etcd"].id
    key_vault_network_access = "Public"
  }

  default_node_pool {
    name                         = "system"
    vm_size                      = var.node_vm_size
    vnet_subnet_id               = azurerm_subnet.nodes.id
    auto_scaling_enabled         = true
    min_count                    = 2
    max_count                    = 6
    zones                        = ["1", "2", "3"]
    os_sku                       = "AzureLinux"
    os_disk_type                 = "Ephemeral"
    os_disk_size_gb              = 128
    host_encryption_enabled      = true
    only_critical_addons_enabled = false
    max_pods                     = 110
    upgrade_settings {
      max_surge = "33%"
    }
  }

  azure_policy_enabled = true
  oms_agent {
    log_analytics_workspace_id      = azurerm_log_analytics_workspace.plane.id
    msi_auth_for_monitoring_enabled = true
  }

  depends_on = [azurerm_role_assignment.cluster_etcd_key, azurerm_role_assignment.cluster_network,
  azurerm_subnet_nat_gateway_association.nodes]
}

# Agent sessions run in Kata VMs (Pod Sandboxing): each pod has its own kernel. Tainted, so only
# the sessions' SandboxTemplate (which tolerates it) lands here.
resource "azurerm_kubernetes_cluster_node_pool" "sandbox" {
  count                   = local.run
  name                    = "sandbox"
  kubernetes_cluster_id   = azurerm_kubernetes_cluster.plane[0].id
  vm_size                 = var.sandbox_vm_size
  vnet_subnet_id          = azurerm_subnet.nodes.id
  os_sku                  = "AzureLinux"
  os_disk_type            = "Ephemeral"
  os_disk_size_gb         = 128
  workload_runtime        = "KataVmIsolation"
  auto_scaling_enabled    = true
  min_count               = 0
  max_count               = var.sandbox_max_nodes
  zones                   = ["1", "2", "3"]
  host_encryption_enabled = true
  max_pods                = 50
  node_labels             = { "valxel.dev/pool" = "sessions" }
  node_taints             = ["valxel.dev/sessions=true:NoSchedule"]
  tags                    = local.tags
  upgrade_settings {
    max_surge = "33%"
  }
}

resource "azurerm_log_analytics_workspace" "plane" {
  name                = var.name
  location            = var.location
  resource_group_name = azurerm_resource_group.plane.name
  sku                 = "PerGB2018"
  retention_in_days   = var.log_retention_days # app logs, and traces: Application Insights keeps its data here
  tags                = local.tags
}

# Where the tool's and its agent sessions' traces and events go (the chart's agent collector,
# agentic-sdlc T-174): structure only, as X-Ray and CloudWatch Logs on AWS
# (gitops/apps/agent-observability). Workspace-based, so it keeps them as long as the workspace.
resource "azurerm_application_insights" "agents" {
  name                = "${var.name}-agents"
  location            = var.location
  resource_group_name = azurerm_resource_group.plane.name
  workspace_id        = azurerm_log_analytics_workspace.plane.id
  application_type    = "other"
  sampling_percentage = 100
  # The collector's Azure Monitor exporter signs in with the connection string, which Microsoft
  # doesn't count as a secret: it only lets a sender write here.
  local_authentication_disabled = false
  tags                          = local.tags
}
