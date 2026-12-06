# Two keys: the cluster's (Kubernetes secrets, logs, node volumes) and the workspace's (every catalog
# service, Secrets Manager). Each usable only through this account: the key policy names the account,
# never another one, and rotates yearly.
data "aws_iam_policy_document" "key" {
  #checkov:skip=CKV_AWS_109:A key policy's "*" is this key; the account root is AWS's default key policy, and IAM decides which roles use it
  #checkov:skip=CKV_AWS_111:A key policy's "*" is this key; the account root is AWS's default key policy, and IAM decides which roles use it
  #checkov:skip=CKV_AWS_356:A key policy's "*" is this key, never another resource
  statement {
    sid       = "ThisAccount"
    actions   = ["kms:*"]
    resources = ["*"]
    principals {
      type        = "AWS"
      identifiers = ["arn:aws:iam::${local.account}:root"]
    }
  }
  # CloudWatch Logs encrypts the cluster's and the flow logs' groups with the cluster key.
  statement {
    sid       = "Logs"
    actions   = ["kms:Encrypt*", "kms:Decrypt*", "kms:ReEncrypt*", "kms:GenerateDataKey*", "kms:Describe*"]
    resources = ["*"]
    principals {
      type        = "Service"
      identifiers = ["logs.${local.region}.amazonaws.com"]
    }
    condition {
      test     = "ArnLike"
      variable = "kms:EncryptionContext:aws:logs:arn"
      values   = ["arn:aws:logs:${local.region}:${local.account}:log-group:*"]
    }
  }
}

resource "aws_kms_key" "keys" {
  for_each                = toset(["cluster", "workspace"])
  description             = "valxel ${var.name}: the ${each.key} key"
  enable_key_rotation     = true
  deletion_window_in_days = local.prod ? 30 : 7
  policy                  = data.aws_iam_policy_document.key.json
  tags                    = local.tags
}

resource "aws_kms_alias" "keys" {
  for_each      = aws_kms_key.keys
  name          = "alias/valxel-${var.name}-${each.key}"
  target_key_id = each.value.key_id
}
