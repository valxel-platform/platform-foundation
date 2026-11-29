# CloudWatch Transaction Search: X-Ray keeps the spans the product collectors send (OTLP to
# xray.<region>.amazonaws.com) as structured logs in `aws/spans`, so every kept trace can be found
# by its id, and indexes a share of them as trace summaries for the X-Ray trace view. The
# collectors already sample (every error and agent trace, a share of the rest), so by default all
# that arrives is indexed: the tool's "Request" link opens any kept trace (docs/product-telemetry.md).

resource "aws_cloudwatch_log_group" "spans" {
  name              = "aws/spans"
  retention_in_days = var.span_retention_days
  kms_key_id        = aws_kms_key.platform.arn # its policy lets CloudWatch Logs use it (main.tf)
  depends_on        = [aws_kms_key_policy.platform]
}

resource "aws_cloudwatch_log_resource_policy" "transaction_search" {
  policy_name = "valxel-transaction-search"
  policy_document = jsonencode({
    Version = "2012-10-17"
    Statement = [{
      Sid       = "TransactionSearchXRayAccess"
      Effect    = "Allow"
      Principal = { Service = "xray.amazonaws.com" }
      Action    = "logs:PutLogEvents"
      Resource = [
        "${aws_cloudwatch_log_group.spans.arn}:*",
        "arn:aws:logs:${data.aws_region.here.region}:${data.aws_caller_identity.me.account_id}:log-group:/aws/application-signals/data:*",
      ]
      Condition = {
        ArnLike      = { "aws:SourceArn" = "arn:aws:xray:${data.aws_region.here.region}:${data.aws_caller_identity.me.account_id}:*" }
        StringEquals = { "aws:SourceAccount" = data.aws_caller_identity.me.account_id }
      }
    }]
  })
}

resource "aws_xray_trace_segment_destination" "logs" {
  destination = "CloudWatchLogs"
  depends_on  = [aws_cloudwatch_log_resource_policy.transaction_search]
}

resource "aws_xray_indexing_rule" "default" {
  name = "Default"
  rule {
    probabilistic {
      desired_sampling_percentage = var.span_indexing_percent
    }
  }
  depends_on = [aws_xray_trace_segment_destination.logs]
}
