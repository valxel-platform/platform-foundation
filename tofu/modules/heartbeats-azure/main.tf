terraform {
  required_version = ">= 1.10"
  required_providers {
    azurerm = { source = "hashicorp/azurerm", version = "~> 4.40" }
  }
}

# One Log Analytics alert per platform component: its heartbeat line (gitops/apps/valxel-watchdog,
# docs/heartbeats.md) hasn't reached the cluster's workspace for 10 minutes. Each notifies the
# operator's action group by email (or a PagerDuty service's email integration address), never the
# tool. Container Insights writes ContainerLogV2, or ContainerLog on the older schema: both are read.

variable "name" {
  type        = string
  description = "The cluster's name: in the alerts' and the action group's names."
}

variable "resource_group" {
  type = string
}

variable "location" {
  type = string
}

variable "workspace_id" {
  type        = string
  description = "The Log Analytics workspace the cluster's Container Insights writes to."
}

variable "overlay" {
  type        = string
  description = "The cluster's heartbeats overlay (gitops/apps/valxel-watchdog/<overlay>): tools or plane."
}

locals {
  # The components the overlay checks, read from it: one list for both.
  overlay    = yamldecode(file("${path.module}/../../../gitops/apps/valxel-watchdog/${var.overlay}/kustomization.yaml"))
  components = keys(jsondecode(trimprefix(local.overlay.configMapGenerator[0].literals[0], "HEARTBEATS=")))
}

variable "operator_emails" {
  type    = list(string)
  default = []
}

variable "tags" {
  type    = map(string)
  default = {}
}

resource "azurerm_monitor_action_group" "operator" {
  name                = "valxel-${var.name}-operator"
  resource_group_name = var.resource_group
  short_name          = "vxoperator"
  tags                = var.tags
  dynamic "email_receiver" {
    for_each = toset(var.operator_emails)
    content {
      name                    = replace(email_receiver.key, "/[^a-zA-Z0-9]/", "-")
      email_address           = email_receiver.key
      use_common_alert_schema = true
    }
  }
}

resource "azurerm_monitor_scheduled_query_rules_alert_v2" "missing" {
  for_each             = toset(local.components)
  name                 = "valxel-${var.name}-heartbeat-${each.key}"
  resource_group_name  = var.resource_group
  location             = var.location
  scopes               = [var.workspace_id]
  description          = "${each.key} on ${var.name} hasn't answered its health check for 10 minutes, or the cluster's logs stopped reaching Log Analytics (every heartbeat missing at once). docs/heartbeats.md"
  severity             = 1
  evaluation_frequency = "PT5M"
  window_duration      = "PT10M"
  criteria {
    query                   = <<-KQL
      union isfuzzy=true
        (ContainerLogV2 | extend line = tostring(LogMessage)),
        (ContainerLog | extend line = LogEntry)
      | where line contains "heartbeat=${each.key}"
    KQL
    time_aggregation_method = "Count"
    operator                = "LessThan"
    threshold               = 1
  }
  auto_mitigation_enabled = true
  action {
    action_groups = [azurerm_monitor_action_group.operator.id]
  }
  tags = var.tags
}

# Events: a line that should never appear (event=<name>), from a job rather than the watchdog. Only the
# tools cluster has any: the eval drift job prints event=eval-drift-below-bar when the running release
# graded below its stored scores (ADR 0018). The alert says so; a person opens the tracker item.
locals {
  events = var.overlay == "tools" ? {
    "eval-drift-below-bar" = "The running release graded below its own stored scores in the eval drift job (agentic-sdlc ADR 0018): kubectl -n valxel-rehearsal logs job/<the drift job> --all-containers, then open a tracker item."
    # The Platform organization's alerts in Grafana (the tool's own SLOs, its overdue work and the
    # platform's metrics pipeline), relayed by the watchdog (docs/platform-metrics.md).
    "platform-alert" = "A Platform alert fired in Grafana (the SDLC tool's SLOs, overdue runs or audit records, or the platform's metrics pipeline): open Grafana's Platform organization, Alerting; kubectl -n valxel-watchdog logs deploy/valxel-watchdog | grep platform-alert names it."
  } : {}
}

resource "azurerm_monitor_scheduled_query_rules_alert_v2" "event" {
  for_each             = local.events
  name                 = "valxel-${var.name}-event-${each.key}"
  resource_group_name  = var.resource_group
  location             = var.location
  scopes               = [var.workspace_id]
  description          = each.value
  severity             = 2
  evaluation_frequency = "PT5M"
  window_duration      = "PT5M"
  criteria {
    query                   = <<-KQL
      union isfuzzy=true
        (ContainerLogV2 | extend line = tostring(LogMessage)),
        (ContainerLog | extend line = LogEntry)
      | where line contains "event=${each.key}"
    KQL
    time_aggregation_method = "Count"
    operator                = "GreaterThan"
    threshold               = 0
  }
  auto_mitigation_enabled = false
  action {
    action_groups = [azurerm_monitor_action_group.operator.id]
  }
  tags = var.tags
}
