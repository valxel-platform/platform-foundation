# Upgrades

Renovate opens a PR for every new version of a module, provider, chart or image this repo pins.
Merge in this order, one cluster at a time: **nonprod, then tools, then prod**, a few days apart,
watching `flux get helmreleases -A` and the products' error rates between each.

## EKS (every 4 months; standard support lasts 14)

1. Read the Kubernetes and EKS release notes for removed APIs; `kubent` or `pluto` against the cluster.
2. Bump `kubernetes_version` for nonprod in a PR. The plan upgrades the control plane, then the
   add-ons, then the system node group (rolling, respecting PDBs).
3. Karpenter replaces its nodes on its own: the EC2NodeClass follows `al2023@latest`, and drift
   detection rolls nodes onto the new AMI within its disruption budget (20% at a time).
4. Repeat for tools, then prod. One minor version at a time; EKS refuses to skip.

## OpenChoreo

Upgrade the control plane first (tools), then the planes; OpenChoreo supports planes one minor
version behind the control plane. Bump the chart version in `gitops/openchoreo/*/release.yaml`
and read the release's upgrade notes for CRD changes. Pin `community-modules` to the commit that
release was tested with (`gitops/infrastructure/sources/git.yaml`).

## Controllers

cert-manager, External Secrets, Karpenter, Istio, Cilium, kgateway, Crossplane and Strimzi are
HelmReleases with `crds: CreateReplace` and three retries; a failed upgrade rolls back. Istio
and Cilium carry the network: upgrade them alone, never with anything else, and in nonprod first.

## Keycloak

Bump the operator (`keycloak-operator` tag) and the image (the `keycloak` Kustomization's patch)
together. The operator runs the database migration; take an RDS snapshot first in prod.

## RDS

Minor versions apply in the maintenance window automatically. Major versions: snapshot, bump
`engine_version` in a PR, apply in nonprod, test, then prod. Expect a few minutes of downtime
(Multi-AZ shortens it).
