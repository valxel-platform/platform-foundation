# Flux installs everything else from Git (gitops/clusters/product-plane), choosing the cloud's
# manifests by cloud_provider. cluster-vars is the only place project-specific values cross from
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
  depends_on = [google_container_node_pool.system]
}

resource "kubernetes_config_map_v1" "cluster_vars" {
  metadata {
    name      = "cluster-vars"
    namespace = "flux-system"
  }
  data = merge({
    cloud_provider       = "gcp"
    cluster_name         = google_container_cluster.plane.name
    product              = var.product
    env                  = var.env
    plane_id             = var.name
    project              = var.project
    project_number       = tostring(local.number)
    region               = var.region
    firestore_location   = coalesce(var.firestore_location, var.region)
    domain               = var.domain
    control_plane_domain = var.control_plane_domain
    network              = google_compute_network.plane.id
    kms_key_name         = google_kms_crypto_key.keys["product"].id
    crossplane_sa        = var.service_accounts.crossplane
    db_logins_sa         = var.service_accounts.db_logins
    cert_manager_sa      = var.service_accounts.cert_manager
    external_secrets_sa  = var.service_accounts.external_secrets
    observability_sa     = var.service_accounts.observability
    telemetry_identity   = var.service_accounts.telemetry
    acme_email           = var.acme_email
    alarm_channel        = try(google_monitoring_notification_channel.tool[0].id, "")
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
  depends_on = [kubernetes_config_map_v1.cluster_vars, google_service_account_iam_member.workload_identity]
}
