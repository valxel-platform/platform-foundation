# The plane's heartbeats (docs/heartbeats.md): an alert per platform component, to the operator.
# GKE sends every container's logs to Cloud Logging, the heartbeat lines among them.
module "heartbeats" {
  source          = "../heartbeats-gcp"
  name            = var.name
  project         = var.project
  overlay         = "plane"
  operator_emails = var.operator_emails
}
