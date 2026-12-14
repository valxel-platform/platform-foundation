# The tools cluster's heartbeats (docs/heartbeats.md): an alert per platform component, to the
# operator. Container Insights (the cluster's oms_agent) writes every container's logs to the
# workspace, the heartbeat lines among them.
module "heartbeats" {
  count           = local.run
  source          = "../heartbeats-azure"
  name            = var.name
  resource_group  = azurerm_resource_group.plane.name
  location        = var.location
  workspace_id    = azurerm_log_analytics_workspace.plane.id
  overlay         = "tools"
  operator_emails = var.operator_emails
  tags            = local.tags
}
