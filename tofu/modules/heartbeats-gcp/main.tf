terraform {
  required_version = ">= 1.10"
  required_providers {
    google = { source = "hashicorp/google", version = "~> 7.0" }
  }
}

# One Cloud Monitoring alert per platform component: its heartbeat line (gitops/apps/valxel-watchdog,
# docs/heartbeats.md) hasn't reached Cloud Logging for 10 minutes. Each notifies the operator by
# email (or a PagerDuty service's email integration address), never the tool. An absence condition
# watches a series that has reported once: a cluster whose heartbeats never arrived at all stays
# quiet until the first one does.

variable "name" {
  type        = string
  description = "The cluster's name, as GKE labels its logs."
}

variable "project" {
  type = string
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

resource "google_monitoring_notification_channel" "operator" {
  for_each     = toset(var.operator_emails)
  project      = var.project
  display_name = "Valxel operator ${each.key}"
  type         = "email"
  labels       = { email_address = each.key }
}

resource "google_logging_metric" "beat" {
  for_each = toset(local.components)
  project  = var.project
  name     = "valxel-heartbeat-${var.name}-${each.key}"
  filter   = "resource.type=\"k8s_container\" AND resource.labels.cluster_name=\"${var.name}\" AND resource.labels.namespace_name=\"valxel-watchdog\" AND textPayload:\"heartbeat=${each.key}\""
  metric_descriptor {
    metric_kind = "DELTA"
    value_type  = "INT64"
  }
}

resource "google_monitoring_alert_policy" "missing" {
  for_each     = toset(local.components)
  project      = var.project
  display_name = "valxel-${var.name}-heartbeat-${each.key}"
  combiner     = "OR"
  conditions {
    display_name = "${each.key} heartbeat missing for 10 minutes"
    condition_absent {
      filter   = "metric.type=\"logging.googleapis.com/user/${google_logging_metric.beat[each.key].name}\" AND resource.type=\"k8s_container\""
      duration = "600s"
      aggregations {
        alignment_period   = "300s"
        per_series_aligner = "ALIGN_SUM"
      }
    }
  }
  documentation {
    content = "${each.key} on ${var.name} hasn't answered its health check for 10 minutes, or the cluster's logs stopped reaching Cloud Logging (every heartbeat missing at once). platform-foundation docs/heartbeats.md"
  }
  notification_channels = [for c in google_monitoring_notification_channel.operator : c.id]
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

resource "google_logging_metric" "event" {
  for_each = local.events
  project  = var.project
  name     = "valxel-event-${var.name}-${each.key}"
  filter   = "resource.type=\"k8s_container\" AND resource.labels.cluster_name=\"${var.name}\" AND textPayload:\"event=${each.key}\""
  metric_descriptor {
    metric_kind = "DELTA"
    value_type  = "INT64"
  }
}

resource "google_monitoring_alert_policy" "event" {
  for_each     = local.events
  project      = var.project
  display_name = "valxel-${var.name}-event-${each.key}"
  combiner     = "OR"
  conditions {
    display_name = "${each.key} logged"
    condition_threshold {
      filter          = "metric.type=\"logging.googleapis.com/user/${google_logging_metric.event[each.key].name}\" AND resource.type=\"k8s_container\""
      comparison      = "COMPARISON_GT"
      threshold_value = 0
      duration        = "0s"
      aggregations {
        alignment_period   = "300s"
        per_series_aligner = "ALIGN_SUM"
      }
    }
  }
  documentation {
    content = each.value
  }
  notification_channels = [for c in google_monitoring_notification_channel.operator : c.id]
}
