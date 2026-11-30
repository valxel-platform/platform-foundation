output "management_groups" {
  description = "Management group IDs by name (root, security, platform, nonprod, prod, sandbox)."
  value = merge({ root = azurerm_management_group.root.id, sandbox = azurerm_management_group.sandbox.id },
  { for k, g in azurerm_management_group.groups : k => g.id })
}

output "audit_workspace_id" {
  value = azurerm_log_analytics_workspace.audit.id
}
