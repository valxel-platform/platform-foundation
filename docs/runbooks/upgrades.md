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

## The tool and the shared services

The SDLC tool (its API, workers and agent sessions), the LLM gateway and the audit sink are our own
images. Each runs pinned by digest from `gitops/clusters/tools/releases.yaml`, never by a tag, so
what runs is what that file says, and its history is the release history.

- **Upgrade.** Each repository's publish workflow pushes a signed image on every merge to main.
  Renovate opens one PR a weekday ("valxel images") moving each digest it finds new. CI checks
  every pinned digest is signed by its own repository's publish workflow
  (`scripts/check-releases.py`, the `signatures` job; it needs the `GHCR_READ_TOKEN` secret and
  `GHCR_READ_USER` variable, a user that can read the packages, and warns until they're set). Merge it, and Flux rolls it out within its
  interval (`flux reconcile kustomization platform --with-source` to go now).
- **A bad image.** The tool's API and workers roll one pod at a time, and an old pod goes only
  once its replacement is ready (`maxUnavailable: 0`). An image that doesn't start leaves the old
  pods serving; after five minutes the rollout reports `ProgressDeadlineExceeded` and the
  `sdlc-tool` Kustomization turns not ready (`flux get kustomizations`).
- **Roll back.** Revert the release PR. Flux puts the previous digest back the same way.
- **The gateway and the audit sink** run one replica each, replaced in place (`Recreate`: the
  gateway keeps sessions in memory, the sink is a single Kafka consumer). A bad image there is an
  outage until the revert; watch `kubectl -n valxel-llm-gateway rollout status deploy/llm-gateway`
  and the audit sink's after merging.
- A release that changes the tool's database schema has to keep working with the previous image,
  or the revert can't roll it back.

## Controllers

cert-manager, External Secrets, Karpenter, Istio, Cilium, kgateway, Crossplane and Strimzi are
HelmReleases with `crds: CreateReplace` and three retries; a failed upgrade rolls back. So are
OpenChoreo's planes and Thunder, Langfuse and the OTel collector. Istio
and Cilium carry the network: upgrade them alone, never with anything else, and in nonprod first.

## Keycloak

Bump the operator (`keycloak-operator` tag) and the image (the `keycloak` Kustomization's patch)
together. The operator runs the database migration; take an RDS snapshot first in prod.

## RDS

Minor versions apply in the maintenance window automatically. Major versions: snapshot, bump
`engine_version` in a PR, apply in nonprod, test, then prod. Expect a few minutes of downtime
(Multi-AZ shortens it).
