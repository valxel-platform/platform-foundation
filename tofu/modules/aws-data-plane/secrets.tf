# What this plane's OpenChoreo observability plane and MLflow present, in this account's Secrets
# Manager under valxel/<cluster>/..., where External Secrets reads them (gitops/openchoreo/
# observability-plane, gitops/apps/mlflow/aws):
#   openchoreo/clients  observer: the observer's client secret at OpenChoreo's identity provider (the
#                       tool registers a client for each plane and passes it in); alert-webhook: the
#                       token the cloud's alarms present to the adapters' webhook, made here
#   mlflow/signin       client_secret at the tool's OpenID Connect provider (passed in) and
#                       oauth2-proxy's cookie secret, made here
resource "random_password" "alert_webhook" {
  length  = 48
  special = false
}

resource "aws_secretsmanager_secret" "openchoreo_clients" {
  name       = "valxel/${var.name}/openchoreo/clients"
  kms_key_id = aws_kms_key.keys["workspace"].arn
  tags       = local.tags
}

resource "aws_secretsmanager_secret_version" "openchoreo_clients" {
  secret_id = aws_secretsmanager_secret.openchoreo_clients.id
  secret_string = jsonencode({
    observer        = var.observer_client_secret
    "alert-webhook" = random_password.alert_webhook.result
  })
}

resource "random_bytes" "mlflow_cookie" {
  length = 32
}

resource "aws_secretsmanager_secret" "mlflow_signin" {
  name       = "valxel/${var.name}/mlflow/signin"
  kms_key_id = aws_kms_key.keys["workspace"].arn
  tags       = local.tags
}

resource "aws_secretsmanager_secret_version" "mlflow_signin" {
  secret_id = aws_secretsmanager_secret.mlflow_signin.id
  secret_string = jsonencode({
    client_secret = var.mlflow_signin_client_secret
    cookie_secret = random_bytes.mlflow_cookie.base64
  })
}
