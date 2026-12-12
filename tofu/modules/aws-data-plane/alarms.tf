# Where this plane's alarms go: the tool's signals token for this account (agentic-sdlc
# ops/signal_tokens.py, passed in by the build), in Secrets Manager under valxel/<cluster>/tool/signals,
# where External Secrets reads it for the plane's AlarmRouting (gitops/product-plane/aws/alarm-routing:
# EventBridge sends it as the Authorization header to cluster_vars.signals_url). It lets its holder
# raise or resolve signals for this account's resources and nothing else.
resource "aws_secretsmanager_secret" "signals" {
  #checkov:skip=CKV2_AWS_57:Derived by the tool from its signals secret; rotating that and rebuilding the plane replaces it
  count      = nonsensitive(var.signals_token != "") ? 1 : 0
  name       = "valxel/${var.name}/tool/signals"
  kms_key_id = aws_kms_key.keys["workspace"].arn
  tags       = local.tags
}

resource "aws_secretsmanager_secret_version" "signals" {
  count         = nonsensitive(var.signals_token != "") ? 1 : 0
  secret_id     = aws_secretsmanager_secret.signals[0].id
  secret_string = jsonencode({ authorization = "Bearer ${var.signals_token}" })
}
