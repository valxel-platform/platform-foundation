# Where this plane's alerts go: a Pub/Sub topic in the project, as Cloud Monitoring's notification
# channel, and a subscription the SDLC tool pulls with its own account (the connect template lets the
# project's valxel-agents account consume this subscription and no other). No credential of ours is
# kept anywhere: Cloud Monitoring publishes as its own service agent, and an alert raised while the
# tool is down waits in the subscription (7 days). The catalog's Compositions attach every alert
# policy to the channel (valxel-gcp's alarmChannel, from cluster_vars.alarm_channel).
data "google_project" "plane" {
  project_id = var.project
}

resource "google_pubsub_topic" "alarms" {
  #checkov:skip=CKV_GCP_83:Alarm state changes only (names, descriptions, states), no product data; Google-managed encryption
  project = var.project
  name    = "valxel-sdlc-alarms"
  labels  = { valxel_managed-by = "opentofu", valxel_plane = var.name }
}

resource "google_pubsub_subscription" "alarms" {
  project                    = var.project
  name                       = "valxel-sdlc-alarms"
  topic                      = google_pubsub_topic.alarms.id
  ack_deadline_seconds       = 60
  message_retention_duration = "604800s"
  expiration_policy {
    ttl = "" # never expires, however long the tool is away
  }
  labels = { valxel_managed-by = "opentofu", valxel_plane = var.name }
}

resource "google_monitoring_notification_channel" "tool" {
  project      = var.project
  display_name = "valxel-sdlc (${var.name})"
  type         = "pubsub"
  labels = {
    topic = google_pubsub_topic.alarms.id
  }
  user_labels = { valxel_managed-by = "opentofu", valxel_plane = var.name }
}

# Cloud Monitoring's notification service agent publishes the alerts; it exists once the project has
# a notification channel.
resource "google_pubsub_topic_iam_member" "monitoring_publishes" {
  project    = var.project
  topic      = google_pubsub_topic.alarms.name
  role       = "roles/pubsub.publisher"
  member     = "serviceAccount:service-${data.google_project.plane.number}@gcp-sa-monitoring-notification.iam.gserviceaccount.com"
  depends_on = [google_monitoring_notification_channel.tool]
}
