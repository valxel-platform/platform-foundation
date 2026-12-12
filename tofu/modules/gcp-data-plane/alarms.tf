# Where this plane's alerts go: a Cloud Monitoring webhook channel to the tool
# (cluster_vars.signals_url + /api/signals/cloud-monitoring), with the project's signals token
# (agentic-sdlc ops/signal_tokens.py, passed in by the build) as its basic-auth password. The
# catalog's Compositions attach every alert policy to it (valxel-gcp's alarmChannel, from
# cluster_vars.alarm_channel); without it they make none. The token lets its holder raise or resolve
# signals for this project's resources and nothing else.
locals {
  signals_url  = trimsuffix(lookup(var.cluster_vars, "signals_url", ""), "/")
  route_alarms = local.signals_url != "" && nonsensitive(var.signals_token != "")
}

resource "google_monitoring_notification_channel" "tool" {
  count        = local.route_alarms ? 1 : 0
  project      = var.project
  display_name = "valxel-sdlc (${var.name})"
  type         = "webhook_basicauth"
  labels = {
    url      = "${local.signals_url}/api/signals/cloud-monitoring"
    username = "valxel"
  }
  sensitive_labels {
    password = var.signals_token
  }
  user_labels = { valxel_managed-by = "opentofu", valxel_plane = var.name }
}
