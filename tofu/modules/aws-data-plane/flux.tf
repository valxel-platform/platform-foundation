# Flux installs everything else from Git (gitops/clusters/product-plane), choosing the cloud's
# manifests by cloud_provider. cluster-vars is the only place account-specific values cross from
# OpenTofu into the cluster; the names match what gitops/platform/crossplane-config and
# gitops/infrastructure/configs substitute on Valxel's own AWS clusters.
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
  depends_on = [module.eks]
}

resource "kubernetes_config_map_v1" "cluster_vars" {
  metadata {
    name      = "cluster-vars"
    namespace = "flux-system"
  }
  data = merge({
    cloud_provider         = "aws"
    cluster_name           = module.eks.cluster_name
    cluster_endpoint       = module.eks.cluster_endpoint
    product                = var.product
    workspace              = var.workspace
    env                    = var.env
    plane_id               = var.name
    region                 = local.region
    account_id             = local.account
    domain                 = var.domain
    control_plane_domain   = var.control_plane_domain
    zone_id                = aws_route53_zone.plane.zone_id
    kms_key_arn            = aws_kms_key.keys["workspace"].arn
    vpc_id                 = module.network.vpc_id
    vpc_cidr               = module.network.vpc_cidr
    workload_boundary_arn  = var.workload_boundary_arn
    database_subnet_group  = module.network.database_subnet_group
    cache_subnet_group     = module.network.cache_subnet_group
    node_security_group_id = module.eks.node_security_group_id
    data_security_group_id = aws_security_group.data.id
    acme_email             = var.acme_email
    secret_prefix          = "valxel/${module.eks.cluster_name}/"
    secret_sep             = "/"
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
  depends_on = [kubernetes_config_map_v1.cluster_vars, aws_eks_pod_identity_association.platform]
}
