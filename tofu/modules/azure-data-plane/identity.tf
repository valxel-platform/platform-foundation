# Each platform identity (made by the connect template in its `valxel` resource group, with its
# roles) trusts this cluster's service account for it, and nothing else in the cluster.
locals {
  bound = {
    crossplane       = { id = var.identities.crossplane.id, ksa = "crossplane-system:provider-azure" }
    db_logins        = { id = var.identities.db_logins.id, ksa = "valxel-db-logins:db-logins" }
    cert_manager     = { id = var.identities.cert_manager.id, ksa = "cert-manager:cert-manager" }
    external_dns     = { id = var.identities.cert_manager.id, ksa = "external-dns:external-dns", credential = "${var.name}-external-dns" } # same zone, same writer
    external_secrets = { id = var.identities.external_secrets.id, ksa = "external-secrets:external-secrets" }
    # OpenChoreo's observability plane: its adapters read, the product metrics collector writes.
    logs_adapter    = { id = var.identities.observability.id, ksa = "openchoreo-observability-plane:logs-adapter-azure-loganalytics", credential = "${var.name}-logs-adapter" }
    tracing_adapter = { id = var.identities.observability.id, ksa = "openchoreo-observability-plane:tracing-adapter-azure-appinsights", credential = "${var.name}-tracing-adapter" }
    metrics_adapter = { id = var.identities.observability.id, ksa = "openchoreo-observability-plane:metrics-adapter-azure-monitor", credential = "${var.name}-metrics-adapter" }
    otel_metrics    = { id = var.identities.telemetry.id, ksa = "observability:otel-metrics", credential = "${var.name}-otel-metrics" }
  }
}

resource "azurerm_federated_identity_credential" "platform" {
  for_each = local.bound
  # One identity backs the three adapters, so their credentials need names of their own; the first
  # four keep the plane's name they were made with.
  name                      = try(each.value.credential, var.name)
  user_assigned_identity_id = each.value.id
  issuer                    = azurerm_kubernetes_cluster.plane.oidc_issuer_url
  subject                   = "system:serviceaccount:${each.value.ksa}"
  audience                  = ["api://AzureADTokenExchange"]
}
