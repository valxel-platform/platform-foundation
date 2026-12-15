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
