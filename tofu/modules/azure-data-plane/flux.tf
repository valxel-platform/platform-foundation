# Flux installs everything else from Git (gitops/clusters/product-plane), choosing the cloud's
# manifests by cloud_provider. cluster-vars is the only place subscription-specific values cross from
# OpenTofu into the cluster.
resource "helm_release" "flux" {
  name             = "flux2"
  namespace        = "flux-system"
  create_namespace = true
  repository       = "https://fluxcd-community.github.io/helm-charts"
  chart            = "flux2"
  version          = var.flux_chart_version
  values = [yamlencode({
    imageAutomationController = { create = false }
    imageReflectionController = { create = false }
    policies                  = { create = true }
  })]
  depends_on = [azurerm_kubernetes_cluster.plane]
}

locals {
  zone_ids = { for k, z in azurerm_private_dns_zone.zones : k => z.id }
}

resource "kubernetes_config_map_v1" "cluster_vars" {
  metadata {
    name      = "cluster-vars"
    namespace = "flux-system"
  }
  data = merge({
    cloud_provider             = "azure"
    cluster_name               = azurerm_kubernetes_cluster.plane.name
    product                    = var.product
    env                        = var.env
    plane_id                   = var.name
    subscription               = data.azurerm_client_config.current.subscription_id
    tenant_id                  = data.azurerm_client_config.current.tenant_id
    location                   = var.location
    resource_group             = azurerm_resource_group.plane.name
    domain                     = var.domain
    dns_zone_resource_group    = azurerm_resource_group.plane.name
    control_plane_domain       = var.control_plane_domain
    oidc_issuer                = azurerm_kubernetes_cluster.plane.oidc_issuer_url
    key_vault_url              = azurerm_key_vault.plane.vault_uri
    key_vault_key_id           = azurerm_key_vault_key.keys["product"].versionless_id
    cmk_identity_id            = azurerm_user_assigned_identity.cmk.id
    private_endpoint_subnet_id = azurerm_subnet.endpoints.id
    postgres_subnet_id         = azurerm_subnet.postgres.id
    zone_cosmos                = local.zone_ids.cosmos
    zone_blob                  = local.zone_ids.blob
    zone_eventhub              = local.zone_ids.eventhub
    zone_postgres              = local.zone_ids.postgres
    crossplane_client_id       = var.identities.crossplane.client_id
    db_logins_client_id        = var.identities.db_logins.client_id
    db_logins_name             = var.identities.db_logins.name
    db_logins_principal_id     = var.identities.db_logins.principal_id
    cert_manager_client_id     = var.identities.cert_manager.client_id
    external_secrets_client_id = var.identities.external_secrets.client_id
    observability_client_id    = var.identities.observability.client_id
    telemetry_identity         = var.identities.telemetry.client_id
    log_analytics_workspace_id = azurerm_log_analytics_workspace.plane.workspace_id
    log_analytics_resource_id  = azurerm_log_analytics_workspace.plane.id
    monitor_workspace_id       = azurerm_monitor_workspace.plane.query_endpoint
    monitor_workspace_resource = azurerm_monitor_workspace.plane.id
    metrics_remote_write_url   = local.metrics_remote_write_url
    acme_email                 = var.acme_email
    alarm_action_group         = try(azurerm_monitor_action_group.tool[0].id, "")
    application_insights_id    = azurerm_application_insights.plane.id
  }, var.cluster_vars)
  depends_on = [helm_release.flux]
}

resource "helm_release" "flux_sync" {
  name       = "platform"
  namespace  = "flux-system"
  repository = "https://fluxcd-community.github.io/helm-charts"
  chart      = "flux2-sync"
  version    = var.flux_sync_chart_version
  values = [yamlencode({
    gitRepository = {
      spec = {
        url      = var.gitops_repo_url
        ref      = { branch = var.gitops_branch }
        interval = "5m"
      }
    }
    kustomization = {
      spec = {
        path     = "./gitops/clusters/product-plane"
        prune    = true
        interval = "10m"
        postBuild = {
          substituteFrom = [{ kind = "ConfigMap", name = "cluster-vars" }]
        }
      }
    }
  })]
  depends_on = [kubernetes_config_map_v1.cluster_vars, azurerm_federated_identity_credential.platform]
}
