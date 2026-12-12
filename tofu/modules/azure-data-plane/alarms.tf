# Where this plane's alerts go: an action group calling the tool
# (cluster_vars.signals_url + /api/signals/azure-monitor) in the common alert schema, with the
# subscription's signals token (agentic-sdlc ops/signal_tokens.py, passed in by the build) in the URL:
# action groups send no header of ours. The catalog's Compositions attach every metric alert to it
# (valxel-azure's alarmActionGroup, from cluster_vars.alarm_action_group); without it they make none.
# The token lets its holder raise or resolve signals for this subscription's resources and nothing
# else.
locals {
  signals_url  = trimsuffix(lookup(var.cluster_vars, "signals_url", ""), "/")
  route_alarms = local.signals_url != "" && nonsensitive(var.signals_token != "")
}

resource "azurerm_monitor_action_group" "tool" {
  count               = local.route_alarms ? 1 : 0
  name                = "valxel-sdlc-${var.name}"
  resource_group_name = azurerm_resource_group.plane.name
  short_name          = "valxel-sdlc"
  tags                = local.tags

  webhook_receiver {
    name                    = "valxel-sdlc"
    service_uri             = "${local.signals_url}/api/signals/azure-monitor?token=${var.signals_token}"
    use_common_alert_schema = true
  }
}
