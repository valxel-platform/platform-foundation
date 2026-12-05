# Flux on a cluster whose stack already has kubernetes and helm providers for it (docs/tools-clusters.md):
# Flux itself, the values that cross from OpenTofu into the cluster, and the sync to its folder in
# gitops/. Used by the Google Cloud and Azure tools stacks; the AWS clusters and product planes still
# have their own copy (tofu/modules/cluster, gcp-data-plane, azure-data-plane).
#
#   cluster-vars   what the manifests substitute (${cluster_name}, ${domain}, ...)
#   valxel-values  the chart's values the stack knows (gitops/apps/valxel): values.yaml from the cloud
#                  module, installation.yaml from the stack; the HelmRelease merges them in that order.
#                  Nothing secret: the chart's Secrets come from the cloud's secret store.

terraform {
  required_version = ">= 1.10"
  required_providers {
    helm       = { source = "hashicorp/helm", version = "~> 3.0" }
    kubernetes = { source = "hashicorp/kubernetes", version = "~> 2.38" }
  }
}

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
}

resource "kubernetes_config_map_v1" "cluster_vars" {
  metadata {
    name      = "cluster-vars"
    namespace = "flux-system"
  }
  data       = var.cluster_vars
  depends_on = [helm_release.flux]
}

resource "kubernetes_config_map_v1" "chart_values" {
  count = var.chart_values == null ? 0 : 1
  metadata {
    name      = "valxel-values"
    namespace = "flux-system"
  }
  data = {
    "values.yaml"       = yamlencode(var.chart_values)
    "installation.yaml" = yamlencode(var.installation_values)
  }
  depends_on = [helm_release.flux]
}

resource "helm_release" "flux_sync" {
  name       = "platform" # the GitRepository and root Kustomization are named after it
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
        path     = "./gitops/clusters/${var.path}"
        prune    = true
        interval = "10m"
        postBuild = {
          substituteFrom = [{ kind = "ConfigMap", name = "cluster-vars" }]
        }
      }
    }
  })]
  depends_on = [kubernetes_config_map_v1.cluster_vars, kubernetes_config_map_v1.chart_values]
}
