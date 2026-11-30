# Valxel's Azure organization, the counterpart of tofu/modules/org on AWS and tofu/modules/gcp-org on
# Google Cloud (docs/bootstrap-azure.md):
#
#   management groups  <name> under the tenant root, and under it security, platform, nonprod, prod
#                      and sandbox (which scripts/bootstrap-azure-sandbox.sh may have made already)
#   subscriptions      security, tools, nonprod and prod in theirs (made by
#                      scripts/bootstrap-azure-org.sh, which needs a billing scope); staging and the
#                      sandbox customer's two in sandbox
#   guardrails         Azure Policy on <name>: the counterpart of the AWS guardrail SCP and the GCP
#                      organization policies; none removes what already runs
#   audit              every subscription's activity log to a Log Analytics workspace in security
#   budgets            a monthly alert on each of the four
#
# Applied by hand by a tenant administrator; nothing here runs.

terraform {
  required_version = ">= 1.11"
  required_providers {
    azurerm = { source = "hashicorp/azurerm", version = "~> 4.40" }
  }
}

data "azurerm_client_config" "current" {}

locals {
  groups = {
    security = "The organization's audit logs; no workloads"
    platform = "Valxel's own platform: the production SDLC tool"
    nonprod  = "Valxel's own products, development and test"
    prod     = "Valxel's own products, production"
  }
  # Each subscription, in its management group.
  placement = {
    security = "security"
    tools    = "platform"
    nonprod  = "nonprod"
    prod     = "prod"
  }
  all_subscriptions = merge(var.subscriptions, { for i, id in var.sandbox_subscriptions : "sandbox-${i}" => id })
}

resource "azurerm_management_group" "root" {
  name         = var.name
  display_name = var.name
}

resource "azurerm_management_group" "groups" {
  for_each                   = local.groups
  name                       = "${var.name}-${each.key}"
  display_name               = "${var.name}-${each.key}"
  parent_management_group_id = azurerm_management_group.root.id
}

# Staging's and the sandbox customer's subscriptions (scripts/bootstrap-azure-sandbox.sh puts them
# here; the org script imports the group if that ran first).
resource "azurerm_management_group" "sandbox" {
  name                       = "${var.name}-sandbox"
  display_name               = "${var.name}-sandbox"
  parent_management_group_id = azurerm_management_group.root.id
}

resource "azurerm_management_group_subscription_association" "placement" {
  for_each            = local.placement
  management_group_id = azurerm_management_group.groups[each.value].id
  subscription_id     = "/subscriptions/${var.subscriptions[each.key]}"
}

resource "azurerm_management_group_subscription_association" "sandbox" {
  for_each            = toset(var.sandbox_subscriptions)
  management_group_id = azurerm_management_group.sandbox.id
  subscription_id     = "/subscriptions/${each.value}"
}

# ---------------------------------------------------------------- guardrails
# Built-in definitions, found by display name, assigned on the root group. Deny where nothing that
# runs is affected (checked against tofu/modules/azure and the sandbox); Audit where a finding
# should be seen first.
locals {
  policies = {
    locations = {
      definition = "Allowed locations"
      parameters = { listOfAllowedLocations = { value = var.allowed_locations } }
    }
    rg_locations = {
      definition = "Allowed locations for resource groups"
      parameters = { listOfAllowedLocations = { value = var.allowed_locations } }
    }
    storage_public = {
      definition = "Storage account public access should be disallowed"
      parameters = { effect = { value = "Deny" } }
    }
    storage_tls = {
      definition = "Secure transfer to storage accounts should be enabled"
      parameters = { effect = { value = "Deny" } }
    }
    storage_shared_key = {
      definition = "Storage accounts should prevent shared key access"
      parameters = { effect = { value = "Audit" } }
    }
    postgres_public = {
      definition = "Public network access should be disabled for PostgreSQL flexible servers"
      parameters = { effect = { value = "Deny" } }
    }
    key_vault_deletion = {
      definition = "Key vaults should have deletion protection enabled"
      parameters = { effect = { value = "Audit" } }
    }
  }
}

data "azurerm_policy_definition" "builtin" {
  for_each     = local.policies
  display_name = each.value.definition
}

resource "azurerm_management_group_policy_assignment" "guardrails" {
  for_each             = local.policies
  name                 = substr(replace(each.key, "_", "-"), 0, 24)
  display_name         = "${var.name}: ${each.value.definition}"
  management_group_id  = azurerm_management_group.root.id
  policy_definition_id = data.azurerm_policy_definition.builtin[each.key].id
  parameters           = jsonencode(each.value.parameters)
  enforce              = true
}

# ---------------------------------------------------------------- audit
resource "azurerm_resource_group" "audit" {
  name     = "${var.name}-audit"
  location = var.location
  tags     = var.tags
}

resource "azurerm_log_analytics_workspace" "audit" {
  name                = "${var.name}-audit"
  location            = var.location
  resource_group_name = azurerm_resource_group.audit.name
  sku                 = "PerGB2018"
  retention_in_days   = var.audit_retention_days
  tags                = var.tags
}

# Every subscription's activity log (administrative, security, policy, alerts): who changed what,
# and what a guardrail refused. Ingesting the activity log into Log Analytics is free.
resource "azurerm_monitor_diagnostic_setting" "activity" {
  for_each                   = local.all_subscriptions
  name                       = "${var.name}-audit"
  target_resource_id         = "/subscriptions/${each.value}"
  log_analytics_workspace_id = azurerm_log_analytics_workspace.audit.id
  dynamic "enabled_log" {
    for_each = ["Administrative", "Security", "Policy", "Alert", "ServiceHealth"]
    content {
      category = enabled_log.value
    }
  }
}

# A delete lock: the audit trail outlives anyone's mistake.
resource "azurerm_management_lock" "audit" {
  name       = "keep-audit"
  scope      = azurerm_resource_group.audit.id
  lock_level = "CanNotDelete"
  notes      = "The organization's audit logs (tofu/live/azure-org)"
}

# ---------------------------------------------------------------- budgets
resource "azurerm_consumption_budget_subscription" "budgets" {
  for_each        = var.subscriptions
  name            = "${var.name}-${each.key}"
  subscription_id = "/subscriptions/${each.value}"
  amount          = lookup(var.monthly_budgets_usd, each.key, 50)
  time_grain      = "Monthly"
  time_period {
    start_date = formatdate("YYYY-MM-01'T'00:00:00Z", plantimestamp())
  }
  dynamic "notification" {
    for_each = [50, 90, 100]
    content {
      enabled        = true
      threshold      = notification.value
      operator       = "GreaterThan"
      contact_emails = [var.budget_email]
    }
  }
  lifecycle {
    ignore_changes = [time_period] # set once, from the month it was made
  }
}
