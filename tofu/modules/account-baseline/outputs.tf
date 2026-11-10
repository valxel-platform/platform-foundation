output "platform_kms_key_arn" {
  value = aws_kms_key.platform.arn
}

output "product_kms_key_arns" {
  value = { for p, k in aws_kms_key.product : p => k.arn }
}

output "zone_id" {
  value = try(aws_route53_zone.env[0].zone_id, "")
}

output "zone_name_servers" {
  description = "Delegate the subdomain to these from the parent zone."
  value       = try(aws_route53_zone.env[0].name_servers, [])
}

output "budget_topic_arn" {
  value = aws_sns_topic.budget.arn
}

output "trail_bucket" {
  value = try(aws_s3_bucket.trail[0].bucket, "")
}

output "ci_role_arns" {
  value = { for k, r in aws_iam_role.ci : k => r.arn }
}

output "tool_inventory_role_arn" {
  value = try(aws_iam_role.tool_inventory[0].arn, "")
}
