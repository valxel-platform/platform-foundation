# The cluster runs as the connect template's `valxel-aks` identity, which holds Network Contributor and
# Key Vault Crypto User on the subscription: it joins nodes to the subnet and reads the etcd key.
resource "azurerm_kubernetes_cluster" "plane" {
  #checkov:skip=CKV_AZURE_170:Non-production runs on the Free tier (no uptime SLA, no fee); production is Standard
  name                = var.name
  location            = var.location
  resource_group_name = azurerm_resource_group.plane.name
  dns_prefix          = var.name
  kubernetes_version  = var.kubernetes_version
  # Production pays for the API server's uptime SLA; non-production doesn't need one, so it has no fee.
  sku_tier = var.env == "prod" ? "Standard" : "Free"
  tags     = local.tags

  automatic_upgrade_channel = "stable"
  node_os_upgrade_channel   = "NodeImage"

  identity {
    type         = "UserAssigned"
    identity_ids = [var.identities.aks.id]
  }

  # Entra ID only: no local accounts. The deploy identity administers it through the subscription's
  # Azure Kubernetes Service RBAC Cluster Admin (connect template); var.admin_group_object_ids are the
  # customer's admins.
  local_account_disabled = true
  azure_active_directory_role_based_access_control {
    azure_rbac_enabled     = true
    tenant_id              = data.azurerm_client_config.current.tenant_id
    admin_group_object_ids = var.admin_group_object_ids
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
  }

  key_management_service {
    key_vault_key_id         = azurerm_key_vault_key.keys["etcd"].id
    key_vault_network_access = "Public"
  }

  # The platform's own pods (Flux, Crossplane, db-logins, the OpenChoreo agent): never spot.
  default_node_pool {
    name                         = "system"
    vm_size                      = var.system_vm_size
    vnet_subnet_id               = azurerm_subnet.nodes.id
    auto_scaling_enabled         = true
    min_count                    = 1
    max_count                    = 3
    zones                        = var.zones
    os_sku                       = "AzureLinux"
    os_disk_type                 = "Ephemeral"
    os_disk_size_gb              = 64
    host_encryption_enabled      = true
    only_critical_addons_enabled = false
    max_pods                     = 110
    node_labels                  = { "valxel.dev/pool" = "system" }
    upgrade_settings {
      max_surge = "33%"
    }
  }

  azure_policy_enabled = true
  oms_agent {
    log_analytics_workspace_id      = azurerm_log_analytics_workspace.plane.id
    msi_auth_for_monitoring_enabled = true
  }

  depends_on = [azurerm_subnet_nat_gateway_association.nodes]
}

# The product's components: autoscaled between the template's bounds, on spot VMs off production.
resource "azurerm_kubernetes_cluster_node_pool" "workloads" {
  name                    = "workloads"
  kubernetes_cluster_id   = azurerm_kubernetes_cluster.plane.id
  vm_size                 = var.nodes.vm_size
  vnet_subnet_id          = azurerm_subnet.nodes.id
  os_sku                  = "AzureLinux"
  os_disk_type            = "Ephemeral"
  os_disk_size_gb         = 64
  max_pods                = 110
  auto_scaling_enabled    = true
  min_count               = var.nodes.min
  max_count               = var.nodes.max
  zones                   = var.zones
  host_encryption_enabled = true
  priority                = var.nodes.spot ? "Spot" : "Regular"
  eviction_policy         = var.nodes.spot ? "Delete" : null
  spot_max_price          = var.nodes.spot ? -1 : null
  node_labels             = { "valxel.dev/pool" = "workloads" }
  # Azure taints spot nodes; the platform's component types tolerate it in non-production.
  node_taints = var.nodes.spot ? ["kubernetes.azure.com/scalesetpriority=spot:NoSchedule"] : []
  tags        = local.tags
}

# The cluster's logs and metrics (Container Insights), in the customer's subscription.
resource "azurerm_log_analytics_workspace" "plane" {
  name                = var.name
  location            = var.location
  resource_group_name = azurerm_resource_group.plane.name
  sku                 = "PerGB2018"
  retention_in_days   = 90
  tags                = local.tags
}
