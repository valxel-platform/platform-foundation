terraform {
  required_version = ">= 1.10"
  required_providers {
    aws = { source = "hashicorp/aws", version = "~> 6.0" }
  }
}

# One CloudWatch alarm per platform component: its heartbeat line (gitops/apps/valxel-watchdog,
# docs/heartbeats.md) hasn't reached the cluster's log group for 10 minutes. Every alarm notifies
# the operator's topic (email, or a PagerDuty service's email integration address), never the
# tool: these say the tool or what feeds it may be down. Names don't start vx-, which the planes'
# alarm routing sends to the tool.

variable "name" {
  type        = string
  description = "The cluster's name: in the alarms', the metrics' and the topic's names."
}

variable "log_group" {
  type        = string
  description = "Where the cluster's container logs arrive (the heartbeat lines among them). Made here, so its filters exist from the cluster's first apply; the shipper writes into it."
}

variable "retention_days" {
  type    = number
  default = 30
}

variable "kms_key_arn" {
  type        = string
  description = "A key CloudWatch Logs may use (the account baseline's platform key)."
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
  type        = list(string)
  default     = []
  description = "Who hears: addresses, each confirmed once by SNS."
}

variable "tags" {
  type    = map(string)
  default = {}
}

resource "aws_sns_topic" "operator" {
  #checkov:skip=CKV_AWS_26:alarm states only, no data; CloudWatch can't publish to a topic encrypted with aws/sns
  name = "valxel-${var.name}-operator"
  tags = var.tags
}

resource "aws_sns_topic_subscription" "email" {
  for_each  = toset(var.operator_emails)
  topic_arn = aws_sns_topic.operator.arn
  protocol  = "email"
  endpoint  = each.key
}

resource "aws_cloudwatch_log_group" "containers" {
  name              = var.log_group
  retention_in_days = var.retention_days
  kms_key_id        = var.kms_key_arn
  tags              = var.tags
}

resource "aws_cloudwatch_log_metric_filter" "beat" {
  for_each       = toset(local.components)
  name           = "valxel-heartbeat-${each.key}"
  log_group_name = aws_cloudwatch_log_group.containers.name
  pattern        = "\"heartbeat=${each.key}\""
  metric_transformation {
    name      = each.key
    namespace = "Valxel/Heartbeats/${var.name}"
    value     = "1"
  }
}

resource "aws_cloudwatch_metric_alarm" "missing" {
  for_each            = toset(local.components)
  alarm_name          = "valxel-${var.name}-heartbeat-${each.key}"
  alarm_description   = "${each.key} on ${var.name} hasn't answered its health check for 10 minutes, or the cluster's logs stopped reaching CloudWatch (every heartbeat missing at once). docs/heartbeats.md"
  namespace           = "Valxel/Heartbeats/${var.name}"
  metric_name         = each.key
  statistic           = "Sum"
  period              = 300
  evaluation_periods  = 2
  comparison_operator = "LessThanThreshold"
  threshold           = 1
  treat_missing_data  = "breaching" # no line is the failure
  alarm_actions       = [aws_sns_topic.operator.arn]
  ok_actions          = [aws_sns_topic.operator.arn]
  tags                = var.tags
  depends_on          = [aws_cloudwatch_log_metric_filter.beat]
}

# Events: a line that should never appear (event=<name>), from a job rather than the watchdog. Only the
# tools cluster has any: the weekly or on-demand eval drift job prints event=eval-drift-below-bar when the
# running release graded below its stored scores (ADR 0018). The alarm says so; a person opens the
# tracker item.
locals {
  events = var.overlay == "tools" ? {
    "eval-drift-below-bar" = "The running release graded below its own stored scores in the eval drift job (agentic-sdlc ADR 0018): kubectl -n valxel-rehearsal logs job/<the drift job> --all-containers, then open a tracker item."
    # The Platform organization's alerts in Grafana (the tool's own SLOs, its overdue work and the
    # platform's metrics pipeline), relayed by the watchdog (docs/platform-metrics.md).
    "platform-alert" = "A Platform alert fired in Grafana (the SDLC tool's SLOs, overdue runs or audit records, or the platform's metrics pipeline): open Grafana's Platform organization, Alerting; kubectl -n valxel-watchdog logs deploy/valxel-watchdog | grep platform-alert names it."
  } : {}
}

resource "aws_cloudwatch_log_metric_filter" "event" {
  for_each       = local.events
  name           = "valxel-event-${each.key}"
  log_group_name = aws_cloudwatch_log_group.containers.name
  pattern        = "\"event=${each.key}\""
  metric_transformation {
    name      = each.key
    namespace = "Valxel/Events/${var.name}"
    value     = "1"
  }
}

resource "aws_cloudwatch_metric_alarm" "event" {
  for_each            = local.events
  alarm_name          = "valxel-${var.name}-event-${each.key}"
  alarm_description   = each.value
  namespace           = "Valxel/Events/${var.name}"
  metric_name         = each.key
  statistic           = "Sum"
  period              = 300
  evaluation_periods  = 1
  comparison_operator = "GreaterThanOrEqualToThreshold"
  threshold           = 1
  treat_missing_data  = "notBreaching" # no line is the normal case
  alarm_actions       = [aws_sns_topic.operator.arn]
  tags                = var.tags
  depends_on          = [aws_cloudwatch_log_metric_filter.event]
}

output "topic_arn" {
  value       = aws_sns_topic.operator.arn
  description = "The operator's topic: the account's other platform alarms (the tools databases') notify it too."
}
