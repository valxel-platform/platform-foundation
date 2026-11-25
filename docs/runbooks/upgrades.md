# Upgrades

Renovate opens a PR for every new version of a module, provider or chart this repo pins; the SDLC
tool opens one for each new image of its own (below).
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

- **Upgrade.** Each repository's publish workflow pushes a signed image on every merge to main,
  then posts a `valxel/image` status with its digest. The SDLC tool sees it (webhook) and opens the
  release PR on `release/valxel-images`, or adds the image to the open one (agentic-sdlc
  `release_proposals`, `VALXEL_RELEASE_REPO`). The tool only proposes. CI checks every pinned digest
  is signed by its own repository's publish workflow (`scripts/check-releases.py`, the `signatures`
  job; it needs the `GHCR_READ_TOKEN` secret and `GHCR_READ_USER` variable, a user that can read
  the packages, and warns until they're set), and the release rehearsal runs it against a copy of
  the tool's database. Merge it, and Flux rolls it out within its interval (`flux reconcile
  kustomization platform --with-source` to go now).
- **When the tool can't propose** (it's down, or a release broke this): make the PR by hand. Push a
  branch named `release/valxel-images` that changes the digests in `releases.yaml`, and open the PR:
  it's rehearsed and checked the same way. The digest is in each publish run's summary.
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
  or the revert can't roll it back (agentic-sdlc ADR 0012). The release rehearsal checks it.

## The release rehearsal

Before the release PR (`release/valxel-images`) merges, the tools cluster rehearses it against a copy of the
tool's database, and the PR's `rehearsal` check shows the result. Production's database is never
touched: the rehearsal has its own copy, and nothing it runs can reach production's services.

1. **Copy.** `valxel-tools-sdlc` is restored to its latest restorable time (minutes old) as
   `valxel-rehearsal-sdlc`, in the same subnets and security group, encrypted with the same key,
   with a password of the rehearsal's own. It's a plain RDS restore, so it takes 10 to 30 minutes.
2. **The running release** starts against the copy: the API, then the worker for two minutes.
3. **The proposed release** starts against it. Its schema changes run here, on real data, and the
   report says how long the API took to start. Its worker runs the copy's queued work, writing
   state the next step has to read.
4. **The running release again**, against what the new one left: the rollback.
5. **Delete the copy** and write the report (`valxel-platform-rehearsals-<account>`, kept 30
   days), whether the steps passed or not.

What keeps it contained:

- Every image runs offline (`VALXEL_MODE=stub`, `VALXEL_DELIVERY=stub`, no keys), and the pod's
  network reaches only DNS, the copy, the RDS and S3 APIs and the Pod Identity agent
  (`gitops/apps/release-rehearsal/setup/network.yaml`). It can't comment on a pull request, call a
  model or page anyone.
- Flux reads only `releases.yaml` from the release branch. Every manifest comes from main, applied
  by an account that can only make the rehearsal's ConfigMaps and Job in `valxel-rehearsal`.
- The pod's role restores, changes and deletes `valxel-rehearsal-*` databases and writes reports,
  nothing else. The report holds step results and the SQL that changed, no data from the copy.

**Reading it.** The `rehearsal` check waits for the report (up to 110 minutes) and puts it in the
run's summary. A rehearsal runs once per pair of releases: main's images and the PR's. If main moves,
the cluster rehearses the new pair and the check follows it. A failing check names the step and its
error. The pod's logs have the rest:

```sh
kubectl -n valxel-rehearsal logs job/release-rehearsal --all-containers
flux get kustomizations release-rehearsal        # applied?
flux get sources git release-candidate           # the release branch found? (not ready when there's no PR)
```

**Rehearse again** (for example after a flaky run): `kubectl -n valxel-rehearsal delete job
release-rehearsal`, then `flux reconcile kustomization release-rehearsal --with-source`.

**A revert isn't rehearsed.** Rolling back goes to images that already ran, and shouldn't wait
for a copy; the check says so and passes.

**If a copy is left behind** (the pod was killed before its sidecar could clean up), the next
rehearsal deletes it first. To delete it by hand: `aws rds delete-db-instance --db-instance-identifier
valxel-rehearsal-sdlc --skip-final-snapshot --delete-automated-backups`.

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
