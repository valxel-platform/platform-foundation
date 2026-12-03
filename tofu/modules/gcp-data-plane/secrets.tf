# What this plane's OpenChoreo observability plane presents, in this project's Secret Manager, where
# gitops/product-plane/gcp/observability-plane's ExternalSecrets read it (the tool's spelling of
# valxel/<cluster>/openchoreo/clients):
#   observer       the observer's client secret at OpenChoreo's identity provider (it resolves who a
#                  caller is); the tool registers a client for each plane and passes its secret in
#   alert-webhook  the token the cloud's alert rules present to the adapters' webhook, made here
# and MLflow's sign-in (below).
resource "random_password" "alert_webhook" {
  length  = 48
  special = false
}

resource "google_secret_manager_secret" "openchoreo_clients" {
  project   = var.project
  secret_id = "valxel__${google_container_cluster.plane.name}__openchoreo__clients"
  labels    = local.labels
  replication {
    auto {}
  }
}

resource "google_secret_manager_secret_version" "openchoreo_clients" {
  secret = google_secret_manager_secret.openchoreo_clients.id
  secret_data = jsonencode({
    observer        = var.observer_client_secret
    "alert-webhook" = random_password.alert_webhook.result
  })
}

# MLflow's sign-in (gitops/apps/mlflow/gcp, docs/mlflow.md), the tool's spelling of
# valxel/<cluster>/mlflow/signin: its client secret at the tool's OpenID Connect provider (the tool
# registers mlflow-<cluster> for each plane and passes its secret in) and oauth2-proxy's cookie
# secret, made here.
resource "random_bytes" "mlflow_cookie" {
  length = 32
}

resource "google_secret_manager_secret" "mlflow_signin" {
  project   = var.project
  secret_id = "valxel__${google_container_cluster.plane.name}__mlflow__signin"
  labels    = local.labels
  replication {
    auto {}
  }
}

resource "google_secret_manager_secret_version" "mlflow_signin" {
  secret = google_secret_manager_secret.mlflow_signin.id
  secret_data = jsonencode({
    client_secret = var.mlflow_signin_client_secret
    cookie_secret = random_bytes.mlflow_cookie.base64
  })
}
