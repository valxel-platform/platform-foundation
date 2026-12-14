# The plane's heartbeats (docs/heartbeats.md): an alarm per platform component, to the operator.
# OpenChoreo's observability plane ships the cluster's container logs into /valxel/<env>/; the
# group is made here so its filters exist from the first apply.
module "heartbeats" {
  source          = "../heartbeats-aws"
  name            = module.eks.cluster_name
  overlay         = "plane"
  log_group       = "/valxel/${var.env}/application"
  retention_days  = local.prod ? 365 : 30
  kms_key_arn     = aws_kms_key.keys["cluster"].arn
  operator_emails = var.operator_emails
  tags            = local.tags
}
