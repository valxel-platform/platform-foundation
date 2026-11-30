# The platform's service accounts are the connect template's (deploy/gcp-connect, full mode), made
# with their project roles by the customer: the deploy account that applies this stack can't grant
# project roles. Here each is bound to its Kubernetes service account through Workload Identity, so
# only that pod may act as it, with short-lived tokens and no key.
locals {
  pool = "${var.project}.svc.id.goog"
  bound = {
    crossplane       = { account = var.service_accounts.crossplane, ksa = "crossplane-system/provider-gcp" }
    db_logins        = { account = var.service_accounts.db_logins, ksa = "valxel-db-logins/db-logins" }
    cert_manager     = { account = var.service_accounts.cert_manager, ksa = "cert-manager/cert-manager" }
    external_dns     = { account = var.service_accounts.cert_manager, ksa = "external-dns/external-dns" } # same zone, same writer
    external_secrets = { account = var.service_accounts.external_secrets, ksa = "external-secrets/external-secrets" }
    # OpenChoreo's observability plane reads the plane's logs, traces and metrics (its adapters);
    # its trace collector and the product metrics collector write them.
    logs_adapter    = { account = var.service_accounts.observability, ksa = "openchoreo-observability-plane/logs-adapter-gcp-cloudlogging" }
    tracing_adapter = { account = var.service_accounts.observability, ksa = "openchoreo-observability-plane/tracing-adapter-gcp-cloudtrace" }
    metrics_adapter = { account = var.service_accounts.observability, ksa = "openchoreo-observability-plane/metrics-adapter-gcp-cloudmonitoring" }
    trace_collector = { account = var.service_accounts.telemetry, ksa = "openchoreo-observability-plane/otel-collector-gcp" }
    otel_metrics    = { account = var.service_accounts.telemetry, ksa = "observability/otel-metrics" }
  }
}

resource "google_service_account_iam_member" "workload_identity" {
  for_each           = local.bound
  service_account_id = "projects/${var.project}/serviceAccounts/${each.value.account}"
  role               = "roles/iam.workloadIdentityUser"
  member             = "serviceAccount:${local.pool}[${each.value.ksa}]"
  depends_on         = [google_container_cluster.plane] # the pool exists once the cluster does
}
