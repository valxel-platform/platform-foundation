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

# Defender for Cloud's high-severity security alerts and its findings on container images, to the same
# hub (agentic-sdlc tracker S-16): the tool reads them with the alarms and opens incidents, never
# alarms. Defender sends as a trusted service, as itself (Microsoft's "Windows Azure Security Resource
# Provider" principal, whose object ID the connect template records), so the hub keeps refusing keys.
# azurerm's automation needs a connection string; azapi sets isTrustedServiceEnabled instead.
locals {
  defender_export = var.security_findings && var.defender_exporter_principal_id != ""
}

resource "azurerm_role_assignment" "defender_sends_findings" {
  count                = local.defender_export ? 1 : 0
  scope                = azurerm_eventhub.alarms.id
  role_definition_name = "Azure Event Hubs Data Sender"
  principal_id         = var.defender_exporter_principal_id
  principal_type       = "ServicePrincipal"
}

resource "azapi_resource" "defender_export" {
  count     = local.defender_export ? 1 : 0
  type      = "Microsoft.Security/automations@2023-12-01-preview"
  name      = "valxel-sdlc-${var.name}"
  parent_id = azurerm_resource_group.plane.id
  location  = azurerm_resource_group.plane.location
  tags      = local.tags

  body = {
    properties = {
      description = "Security findings for the Valxel SDLC tool"
      isEnabled   = true
      scopes = [{
        description = "The plane's subscription"
        scopePath   = "/subscriptions/${data.azurerm_client_config.current.subscription_id}"
      }]
      sources = [
        {
          eventSource = "Alerts"
          ruleSets = [{
            rules = [{ propertyJPath = "Severity", propertyType = "String", expectedValue = "High", operator = "Equals" }]
          }]
        },
        # Image vulnerabilities: the tool keeps the high and critical ones (signals.from_defender).
        { eventSource = "SubAssessments" },
      ]
      actions = [{
        actionType              = "EventHub"
        eventHubResourceId      = azurerm_eventhub.alarms.id
        isTrustedServiceEnabled = true
      }]
    }
  }

  depends_on = [azurerm_role_assignment.defender_sends_findings]
}

