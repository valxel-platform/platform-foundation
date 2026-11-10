output "account_ids" {
  description = "Account key -> AWS account id."
  value       = { for k, a in aws_organizations_account.account : k => a.id }
}

output "organization_id" {
  value = aws_organizations_organization.this.id
}
