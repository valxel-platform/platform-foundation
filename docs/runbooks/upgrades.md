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

## Temporal

Renovate opens one PR per minor version, server and schema tool together; CI fails one that skips a
minor. Merge nonprod first; the schema Job runs before the server starts. Details and rollback:
[docs/temporal.md](../temporal.md#upgrades).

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
  `valxel` Kustomization turns not ready (`flux get kustomizations`, `flux get helmreleases -n valxel`).
- **Roll back.** Revert the release PR. Flux puts the previous digest back the same way.
- **The gateway and the audit sink** run one replica each, replaced in place (`Recreate`: the
  gateway keeps sessions in memory, the sink is a single Kafka consumer). A bad image there is an
  outage until the revert; watch `kubectl -n valxel rollout status deploy/valxel-llm-gateway`
  and `deploy/valxel-audit-sink` after merging.
- A release that changes the tool's database schema has to keep working with the previous image,
  or the revert can't roll it back (agentic-sdlc ADR 0012). The release rehearsal checks it.

## The release pipeline

Every release PR (`release/valxel-images`, opened by the tool) goes through one workflow,
`.github/workflows/rehearsal.yml`, on the installation's cloud (`CLOUD_PROVIDER`): staging first,
then production's rehearsal, then a person merges. GitHub only writes branches and reads reports;
Flux on each plane pulls.

| Stage | Where | What decides it |
| --- | --- | --- |
| Settle (15 minutes) | GitHub | A newer push to the PR cancels the run, so only pins that held still go on |
| Staging | The installation's cloud's staging plane, brought up by `scripts/staging.sh` as the release identity | Flux there syncs `release/valxel-images` (`gitops/clusters/staging/<cloud>`) and installs the candidate with production's own layout; the corpus evals then run (`gitops/apps/release-evals`) and write `evals/<key>-corpus.json` to staging's bucket |
| Staging gate | GitHub | The corpus evals at the bar, or `Eval waiver: <reason>` in the PR |
| Staging down | GitHub | Always, except when a newer push cancelled the run (that run reuses the plane; the nightly sweep is the backstop) |
| Promote | GitHub | The PR's commit pushed to `release/valxel-rehearsal`: only a release that passed staging |
| Rehearsal | The tools cluster | Flux syncs `release/valxel-rehearsal` (below) |
| Evals | GitHub | Both runs' evals at the bar, or a written waiver |

Below the bar, write the waiver line in the PR's description and re-run the failed jobs: the gates
read the description as it is then. Closing the PR deletes `release/valxel-rehearsal`.

To set it up, once: in the `staging` environment, allow `release/valxel-images` as a deployment
branch (beside `main`) and add `STAGING_REPORT_BUCKET` (the staging plane's report bucket: AWS
`tofu output evals_bucket` in `tofu/live/aws-staging`; Google Cloud and Azure the plane's
`rehearsal_bucket`). Limit who can push `release/valxel-images` and `release/valxel-rehearsal` (a
ruleset: the tool's GitHub App, and this workflow), because a run on the release branch holds the
staging environment's identity. The staging stack's settings (`STAGING_<CLOUD>_TFVARS`) carry the
staging tool's `chart_values` and `acme_email`; on Azure, `release_principal_id` lets the release
identity read the reports.

## The release rehearsal

Before the release PR merges, and only after it passed staging, the tools cluster rehearses it
against a copy of the tool's database, and the PR's `rehearsal` check shows the result. Production's database
is never touched: the rehearsal has its own copy, and nothing it runs can reach production's
services. The steps are the tool's own (`valxel rehearse`, agentic-sdlc
`valxel_sdlc/rehearsal.py`); the copy is the cluster's cloud's, through the tool's cloud ports.

1. **Copy.** The tool's database (`${rehearsal_source}`) is copied as `valxel-rehearsal-sdlc`,
   beside it, in its network, and given a password that only the rehearsal's pod holds, in memory.
   On AWS that's an RDS point-in-time restore (10 to 30 minutes); see the table below for the others.
2. **The running release** starts against the copy: the API, which reads every product and
   feature, then the worker for two minutes.
3. **The proposed release** starts against it. Its schema changes run here, on real data, and the
   report says how long the API took to start. Its worker runs the copy's queued work, writing
   state the next step has to read.
4. **The running release again**, against what the new one left: the rollback.
5. **Delete the copy** and write the report (`rehearsals/<key>.json` in `${rehearsal_bucket}`),
   whether the steps passed or not.

The running image predates the step file, so the new image puts it in the pod's work directory and
the running one runs it from there: it needs only the standard library and the image's own API.

| | AWS (this repo) | Google Cloud | Azure |
|---|---|---|---|
| The copy | RDS point-in-time restore to the latest restorable time | Cloud SQL clone (deletion protection turned off on the copy) | Flexible Server point-in-time restore, 5 minutes back, beside the source |
| `rehearsal_source` | the RDS identifier (`valxel-tools-sdlc`) | the Cloud SQL instance | the server's resource id |
| Report bucket (`rehearsal_bucket`) | S3 bucket (`tofu/live/aws-tools/rehearsal.tf`) | Cloud Storage bucket | `https://<account>.blob.core.windows.net/<container>` |
| The pod's identity | EKS Pod Identity: the `release-rehearsal` role | GKE Workload Identity: `rehearsal_identity`, a service account with `roles/cloudsql.admin` and `roles/storage.objectCreator` on the bucket | AKS Workload Identity: `rehearsal_identity`, a managed identity's client id, allowed to read the tool's server and to create, change and delete `valxel-rehearsal-*` servers in its resource group, and Storage Blob Data Contributor on the container |
| Its network (`setup/<cloud>/network.yaml`) | the copy's endpoint, the RDS and S3 APIs, the Pod Identity agent | the Cloud SQL private range (`rehearsal_database_cidr`), the Cloud SQL Admin and Storage APIs, the metadata server | the restored server, Resource Manager, Entra ID, Blob Storage |
| The PR check reads the report as | `valxel-foundation-plan` (`AWS_ACCOUNT_TOOLS`) | `GCP_WORKLOAD_IDENTITY_PROVIDER` and `GCP_REHEARSAL_READER` (a reader on the bucket), `REHEARSAL_BUCKET` | `AZURE_CLIENT_ID`, `AZURE_TENANT_ID`, `AZURE_SUBSCRIPTION_ID` (Storage Blob Data Reader), `REHEARSAL_BUCKET` |

The cluster's `cloud_provider` (cluster-vars) picks the setup (`setup/aws`, `setup/gcp` or
`setup/azure`); the IDs above are Actions secrets (the repository's run logs are public), and the
check's `CLOUD_PROVIDER` repository variable says where to read reports
(`aws` if unset). Each cloud's tools stack sets these (`tofu/live/<cloud>-tools`).

What keeps it contained:

- Every step but the evals runs offline (`VALXEL_MODE=stub`, `VALXEL_DELIVERY=stub`, no keys), and
  the pod's network reaches only DNS, the copy, the cloud's own APIs and the eval gateway
  (`setup/<cloud>/network.yaml`). It can't comment on a pull request or page anyone, and it calls a
  model only through the eval gateway, below.
- Flux reads only `releases.yaml` from `release/valxel-rehearsal`, which only the release pipeline writes, after staging passed. Every manifest comes from main, applied
  by an account that can only make the rehearsal's ConfigMaps and Job in `valxel-rehearsal`.
- The pod's identity copies the tool's database, changes and deletes `valxel-rehearsal-*` copies and
  writes reports, nothing else. No step writes the copy's password down, and the report holds step
  results and the SQL that changed, no data from the copy.

### The evals

When the release changes what steers the tool's models (agentic-sdlc `config/evals.yaml`'s
triggers: the models, the rubrics, the plugin pin, the skills, the agents' prompt code, the corpus;
the config image included), the rehearsal also replays cases (agentic-sdlc
`valxel_sdlc/release_evals.py`). Each image fingerprints those files; equal fingerprints skip it.

- **Production's cases**, in this pod: the proposed image picks the copy's newest labelled cases
  (general data class, 5 per phase, with the injection suite), and both images replay them through
  the **eval gateway** (`valxel-llm-gateway-eval` in `valxel`: the chart's `gateway.eval`), never
  the serving gateway. It has its own provider account, a daily cap, one caller key and
  `GATEWAY_ENVIRONMENT=eval` on its audit records, and admits only this pod. The cases stay in the
  pod; the report holds scores, not documents.
- **The committed corpus**, on the staging plane before the rehearsal (`gitops/apps/release-evals`):
  sample products only, through that plane's own eval gateway (`gateway.eval` in staging's chart
  values, staging's own provider account), reported as `evals/<key>-corpus.json` in its bucket.

The `evals` check shows both against the bar and against the running release. Below the bar (or a
run that failed), it fails until the person merging writes `Eval waiver: <reason>` in the PR's
description; editing the description runs the check again. To turn the production run on:

1. Make a JSON secret `<prefix>llm-gateway-eval<sep>env` in the store: `ANTHROPIC_API_KEY` (an account
   for evals, with its own spend limit), `GATEWAY_DATABASE_URL`, and `REHEARSAL_KEY`, a new random key.
2. In the installation's chart values, `gateway.eval.enabled: true` and `gateway.eval.keySha256`
   (`printf %s "$REHEARSAL_KEY" | sha256sum`).

The staging corpus run is the release pipeline's staging stage (above): the pipeline reads it with
the release identity, from `STAGING_REPORT_BUCKET`, and gates the promotion on it.

**Reading it.** The `rehearsal` check waits for the report (up to 110 minutes) and puts it in the
run's summary. A rehearsal runs once per pair of releases: main's images and the PR's. If main moves,
the cluster rehearses the new pair and the check follows it. A failing check names the step and its
error. The pod's logs have the rest:

```sh
kubectl -n valxel-rehearsal logs job/release-rehearsal --all-containers
flux get kustomizations release-rehearsal        # applied?
flux get sources git release-candidate           # release/valxel-rehearsal found? (not ready until a release passed staging)
```

**Rehearse again** (for example after a flaky run): `kubectl -n valxel-rehearsal delete job
release-rehearsal`, then `flux reconcile kustomization release-rehearsal --with-source`.

**A revert isn't rehearsed.** Rolling back goes to images that already ran, and shouldn't wait
for a copy; the check says so and passes.

**If a copy is left behind** (the pod was killed before it could clean up), the next rehearsal
deletes it first. By hand: `aws rds delete-db-instance --db-instance-identifier valxel-rehearsal-sdlc
--skip-final-snapshot --delete-automated-backups`, `gcloud sql instances delete valxel-rehearsal-sdlc`,
or `az postgres flexible-server delete --name valxel-rehearsal-sdlc --resource-group <the tool's>`.

## After deploying

Once a release's rollout is healthy (the `valxel` Kustomization, the chart's HelmRelease, is
ready), the `sdlc-tool-post-deploy` Kustomization runs agentic-sdlc's post-deploy check
(`valxel post-deploy`) as a Job in `valxel`, as the tool. For 15 minutes it:

- probes, every minute, changing nothing: `/api/healthz` answers from the release's image
  (`VALXEL_IMAGE`) in the configured strict mode, the watcher's housekeeping isn't stale, the web
  app loads, and every worker pod (`valxel-worker`, a headless Service) is healthy on the new
  image. A probe failing twice in a row ends it early.
- judges the window on the tool's own alert thresholds: the API's 5xx ratio, failed agent sessions,
  the oldest queued run's wait, the audit backlog. They count only with enough traffic; a quiet
  window passes on the probes.

It marks the commit on main that deployed the release with a `valxel/post-deploy` status. If the
check fails, the status says why, the Kustomization turns not ready, and the tool opens a revert PR
on `release/revert` putting back the pins from before. Nothing is rolled back until a person merges
it; if the failure isn't the release's, close it.

The upgrade isn't canaried: there isn't enough traffic for a canary's numbers to mean much, the
rehearsal has already run the release against a copy of production's data, and the gateway and the
audit sink run one replica each. Revisit when the tool serves enough traffic to judge a slice of it.

```sh
kubectl -n valxel logs job/post-deploy          # what it found
flux get kustomizations sdlc-tool-post-deploy
# check again (it runs once per release): delete the Job, then reconcile
kubectl -n valxel delete job post-deploy && flux reconcile kustomization sdlc-tool-post-deploy
```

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
