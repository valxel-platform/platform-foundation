# Where this plane's alerts go: an action group that publishes them (common alert schema) to an event
# hub in the subscription, which the SDLC tool reads with its own identity (the workspace's
# valxel-agents, given Data Receiver on this hub only). No credential of ours is kept anywhere: the
# namespace takes no keys, only Entra ID. An alert raised while the tool is down waits in the hub
# (7 days: Standard). The catalog's Compositions attach every metric alert to the action group
# (valxel-azure's alarmActionGroup, from cluster_vars.alarm_action_group).
resource "azurerm_eventhub_namespace" "alarms" {
  #checkov:skip=CKV2_AZURE_32:Only Entra ID reaches it (local_authentication_enabled = false); the tool reads it from outside the plane's network
  name                          = substr("vx-${var.name}-alarms", 0, 50)
  location                      = var.location
  resource_group_name           = azurerm_resource_group.plane.name
  sku                           = "Standard"
  capacity                      = 1
  local_authentication_enabled  = false
  minimum_tls_version           = "1.2"
  public_network_access_enabled = true
  tags                          = local.tags
}

resource "azurerm_eventhub" "alarms" {
  name              = "valxel-sdlc-alarms"
  namespace_id      = azurerm_eventhub_namespace.alarms.id
  partition_count   = 1
  message_retention = 7
}

resource "azurerm_monitor_action_group" "tool" {
  name                = "valxel-sdlc-${var.name}"
  resource_group_name = azurerm_resource_group.plane.name
  short_name          = "valxel-sdlc"
  tags                = local.tags

  event_hub_receiver {
    name                    = "valxel-sdlc"
    event_hub_namespace     = azurerm_eventhub_namespace.alarms.name
    event_hub_name          = azurerm_eventhub.alarms.name
    subscription_id         = data.azurerm_client_config.current.subscription_id
    use_common_alert_schema = true
  }
}

# The tool reads with the workspace's valxel-agents identity: this hub only, receive only.
resource "azurerm_role_assignment" "tool_reads_alarms" {
  count                = var.alarm_reader_principal_id == "" ? 0 : 1
  scope                = azurerm_eventhub.alarms.id
  role_definition_name = "Azure Event Hubs Data Receiver"
  principal_id         = var.alarm_reader_principal_id
  principal_type       = "ServicePrincipal"
}
