# What OpenChoreo's observability plane on this cluster (gitops/product-plane/azure/observability-plane)
# reads and writes, all in the plane's resource group:
#   logs     the Log Analytics workspace AKS's monitoring agent already sends container logs to (aks.tf)
#   traces   Application Insights on that workspace: the plane's trace collector writes with its
#            connection string, which the plane's vault keeps for the ExternalSecret `appinsights-conn`
#   metrics  an Azure Monitor workspace (managed Prometheus), written by gitops/apps/product-telemetry's
#            metrics collector through a data collection endpoint and rule, as valxel-telemetry
# and, in the plane's vault, what the observability plane presents (the tool's spelling of
# valxel/<cluster>/openchoreo/clients): the observer's client secret at OpenChoreo's identity provider
# (the tool registers a client for each plane) and the alert webhook's token, made here.
resource "azurerm_application_insights" "plane" {
  name                = var.name
  location            = var.location
  resource_group_name = azurerm_resource_group.plane.name
  workspace_id        = azurerm_log_analytics_workspace.plane.id
  application_type    = "other"
  # Products' traces arrive already sampled, a whole trace at a time (product-telemetry's sampler).
  sampling_percentage           = 100
  local_authentication_disabled = false # the trace collector's exporter signs in with the connection string
  tags                          = local.tags
}

resource "azurerm_monitor_workspace" "plane" {
  name                = var.name
  location            = var.location
  resource_group_name = azurerm_resource_group.plane.name
  tags                = local.tags
}

resource "azurerm_monitor_data_collection_endpoint" "metrics" {
  name                = "${var.name}-metrics"
  location            = var.location
  resource_group_name = azurerm_resource_group.plane.name
  kind                = "Linux"
  tags                = local.tags
}

resource "azurerm_monitor_data_collection_rule" "metrics" {
  name                        = "${var.name}-metrics"
  location                    = var.location
  resource_group_name         = azurerm_resource_group.plane.name
  data_collection_endpoint_id = azurerm_monitor_data_collection_endpoint.metrics.id
  kind                        = "Linux"
  destinations {
    monitor_account {
      monitor_account_id = azurerm_monitor_workspace.plane.id
      name               = "workspace"
    }
  }
  data_flow {
    streams      = ["Microsoft-PrometheusMetrics"]
    destinations = ["workspace"]
  }
  tags = local.tags
}

locals {
  metrics_remote_write_url = join("", [
    azurerm_monitor_data_collection_endpoint.metrics.metrics_ingestion_endpoint,
    "/dataCollectionRules/", azurerm_monitor_data_collection_rule.metrics.immutable_id,
    "/streams/Microsoft-PrometheusMetrics/api/v1/write?api-version=2023-04-24",
  ])
}

resource "random_password" "alert_webhook" {
  length  = 48
  special = false
}

resource "azurerm_key_vault_secret" "openchoreo_clients" {
  #checkov:skip=CKV_AZURE_41:Written by each apply of the plane and read by External Secrets; an expiry would stop the sync of a value nothing rotates on a date
  name         = "valxel--${azurerm_kubernetes_cluster.plane.name}--openchoreo--clients"
  key_vault_id = azurerm_key_vault.plane.id
  content_type = "application/json"
  value = jsonencode({
    observer        = var.observer_client_secret
    "alert-webhook" = random_password.alert_webhook.result
  })
}

resource "azurerm_key_vault_secret" "appinsights" {
  #checkov:skip=CKV_AZURE_41:Application Insights' connection string, written by each apply; it has no lifetime to expire
  name         = "valxel--${azurerm_kubernetes_cluster.plane.name}--appinsights"
  key_vault_id = azurerm_key_vault.plane.id
  content_type = "text/plain"
  value        = azurerm_application_insights.plane.connection_string
}

# MLflow's sign-in (gitops/apps/mlflow/azure, docs/mlflow.md), the tool's spelling of
# valxel/<cluster>/mlflow/signin: its client secret at the tool's OpenID Connect provider (the tool
# registers mlflow-<cluster> for each plane and passes its secret in) and oauth2-proxy's cookie
# secret, made here.
resource "random_bytes" "mlflow_cookie" {
  length = 32
}

resource "azurerm_key_vault_secret" "mlflow_signin" {
  #checkov:skip=CKV_AZURE_41:Written by each apply of the plane and read by External Secrets; an expiry would stop the sync of a value nothing rotates on a date
  name         = "valxel--${azurerm_kubernetes_cluster.plane.name}--mlflow--signin"
  key_vault_id = azurerm_key_vault.plane.id
  content_type = "application/json"
  value = jsonencode({
    client_secret = var.mlflow_signin_client_secret
    cookie_secret = random_bytes.mlflow_cookie.base64
  })
}
