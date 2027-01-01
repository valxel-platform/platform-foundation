# Tools clusters on every cloud

A tools cluster runs OpenChoreo's control plane and the SDLC tool with what it needs: its LLM
gateway, the audit Kafka and sink, the egress proxy and agent sessions. Every cloud's is the same
layout, synced by Flux; only what the cloud itself differs in is in that cloud's folders.

| Cloud | Stack | Flux syncs |
| --- | --- | --- |
| AWS | `tofu/live/aws-tools` | `gitops/clusters/tools/aws` |
| Google Cloud | `tofu/live/gcp-tools` | `gitops/clusters/tools/gcp` |
| Azure | `tofu/live/azure-tools` | `gitops/clusters/tools/azure` |

Each is `../releases.yaml` (the pinned images, so one release PR rolls every tools cluster forward)
and `../base` (the layout), nothing else.

## The layout (`gitops/clusters/tools/base/platform.yaml`)

In order, each step waiting for the one before, so a fresh cluster converges by itself:

1. `sources`, `gateway-api`: the shared Helm and Git repositories, the Gateway API CRDs.
2. `controllers` (`gitops/tools-plane/<cloud>/controllers`): the tool's namespace, cert-manager,
   External Secrets, external-dns and kgateway on the cloud's identities; Agent Sandbox (the cloud
   makes the sessions' RuntimeClass on Google Cloud and Azure: GKE Sandbox's `gvisor`, AKS Pod
   Sandboxing's `kata-vm-isolation`); Strimzi, watching the tool's namespace. AWS adds Karpenter,
   Cilium, Istio and the ClickHouse operator.
3. `configs` (`gitops/tools-plane/<cloud>/configs`): the secret store `default` and the certificate
   issuers, as on any cluster of that cloud.
4. `openchoreo-control-plane` (`gitops/openchoreo/control-plane/<cloud>`): the control plane,
   Thunder and the gateway at `*.<domain>`, behind the cloud's load balancer; then the resource,
   provisioner and component types, the registered planes (`../planes`) and the environments.
5. `valxel` (`gitops/apps/valxel/<cloud>`): the tool from its chart, as a Flux HelmRelease, at
   `https://sdlc.<domain>` behind OpenChoreo's gateway. Then the release rehearsal's fixed parts and
   the post-deploy check.
6. `agent-observability` and `grafana` (`gitops/apps/<app>/<cloud>`): Langfuse and the agent trace
   collector (docs/agent-observability.md), and Grafana for products' metrics (docs/grafana.md),
   each on the cloud's own storage and identities.

## The chart, as a HelmRelease

The chart comes from agentic-sdlc at the commit `gitops/apps/valxel/base/source.yaml` pins: a chart
change reaches a tools cluster only through a PR here that moves the pin, as an image does through
`releases.yaml`. CI renders each cloud's HelmRelease with the chart it pins
(`scripts/render-tools-chart.sh`), so a pin whose chart refuses these values fails before it merges.

Its values come from three places, merged in this order:

1. `valxel-values` `values.yaml`, written by the stack: the cloud, the locked buckets, the GitHub
   Apps' keys and, on Google Cloud and Azure, each service account's identity (the cloud module's
   `chart_values`; on AWS, Pod Identity needs no annotations).
2. `valxel-values` `installation.yaml`: the stack's `chart_values` variable (sign-in, the Apps' ids,
   the gateway key's hash; the tfvars examples list them). Nothing secret.
3. The HelmRelease's own (`base/release.yaml`, then `<cloud>/`), which win: the pinned images, the
   public URL and route, OpenChoreo's endpoints, the network policy flavour (Cilium on AWS,
   Kubernetes elsewhere), Strimzi, the artifacts' claim (EFS, Filestore, Azure Files), and where the
   Secrets come from.

## Secrets

Each manifest every cloud shares names a secret as `${secret_prefix}<app>${secret_sep}<name>`,
which is how that cloud's store spells `valxel/<cluster>/<app>/<name>`:

| Cloud | Spelling | Example |
| --- | --- | --- |
| AWS (Secrets Manager) | `valxel/<cluster>/…/…` | `valxel/valxel-platform/sdlc/env` |
| Google Cloud (Secret Manager) | `valxel__<cluster>__…__…` | `valxel__valxel-tools__sdlc__env` |
| Azure (Key Vault) | `valxel--<cluster>--…--…` | `valxel--valxel-tools--sdlc--env` |

Put them in the store before the first sync; the tool's strict mode refuses to start without them.

| Secret | The chart's Secret | Keys |
| --- | --- | --- |
| `sdlc/env` | `valxel-tool` | `VALXEL_SESSION_SECRET`, `VALXEL_SIGNALS_TOKEN` (also read by Grafana's sync, for products' alert notifications), `VALXEL_METRICS_TOKEN` (`openssl rand -hex 32`; the tool's `/metrics` asks for it, and the agent-trace collector reads it to keep the platform's own metrics: docs/platform-metrics.md), `VALXEL_GITHUB_WEBHOOK_SECRET`, `VALXEL_GIT_BROKER_KEY`, the sign-in's client secret, the Apps' OAuth client secrets; `VALXEL_ESTATE_MAPPER_API_KEY` once Estate Mapper is on (Estate Mapper's Secret reads it from here too); elsewhere than AWS also `DATABASE_URL`. The tool's Langfuse and gateway keys come from `langfuse/env` and `llm-gateway/env` |
| `sdlc/provisioner` | `valxel-provisioner` | `DATABASE_URL` (not on AWS) |
| `llm-gateway/env` | `valxel-llm-gateway` | `ANTHROPIC_API_KEY`, `SDLC_TOOL_KEY`; elsewhere than AWS also `GATEWAY_DATABASE_URL` |
| `audit/database` | `valxel-audit-database` | `OWNER_URL`, `WRITER_URL`, `WRITER_PASSWORD` (not on AWS) |
| `estate-mapper/env` | `valxel-estate-mapper` (only once Estate Mapper is on) | `VALXEL_LLM_GATEWAY_API_KEY` (Estate Mapper's own caller key; its SHA-256 is the installation's `estateMapper.gatewayKeySha256`); elsewhere than AWS also `VALXEL_ESTATE_MAPPER_DATABASE_URL` |
| `langfuse/env` | Langfuse's and the collector's | `salt`, `encryption_key`, `nextauth_secret`, `clickhouse_password`, `redis_password`, `public_key`, `secret_key`, `test_public_key`, `test_secret_key`, `admin_email`, `admin_password` |
| `grafana/env` | Grafana's | `admin_password`, `oidc_client_secret` |
| `langfuse/database`, `grafana/database` | their database logins | `password` (not on AWS: RDS's master secret) |
| `openchoreo/backstage`, `openchoreo/clients`, `openchoreo/thunder-values` | the control plane's | as on AWS today |

Where the tool's operator hears about the tool, all optional, also in `sdlc/env`:
`VALXEL_NOTIFY_WEBHOOK` (a Slack or Teams incoming webhook), `VALXEL_OPERATOR_PAGERDUTY_KEY` (a
PagerDuty Events API v2 key), `VALXEL_OPERATOR_EMAIL` (addresses, comma-separated) with the
`VALXEL_SMTP_*` settings. The tool uses them for its own health (agentic-sdlc `notify.operator`).
When the tool itself, or another platform component, stops answering, the cloud's heartbeat alarms
say so instead (docs/heartbeats.md), to the stack's `operator_emails`: they need the tool to be
running for nothing.

On AWS each `DATABASE_URL` is built from RDS's own rotated master secret, so it isn't stored:
`gitops/apps/valxel/aws` adds those values to the same Secrets (`externalSecrets.items` with `data`
and `template`), with `audit/db-writer` for the audit writer's password and `langfuse/env` for the
tool's Langfuse keys.

## Identities

| | AWS (Pod Identity, tofu) | Google Cloud | Azure |
| --- | --- | --- | --- |
| The tool (`valxel/valxel`) | Cost Explorer, the inventory role, the delivery App's KMS key, the checkpoint and anchor buckets | its service account (the module's `workloads`) | its managed identity |
| The provisioner (`valxel/valxel-provisioner`) | the provisioning App's KMS key | the same | the same |
| The audit sink (`valxel/valxel-audit-sink`) | the audit archive | the same | the same |
| External Secrets | the cluster's | `<name>-eso`: this cluster's secrets only (`valxel__<name>__*`, an IAM condition) | `<name>-external-secrets`: Key Vault Secrets User on the tool's vault |
| cert-manager, external-dns | the zone's | `<name>-certs`: DNS Administrator on the project (its only zone is the plane's) | `<name>-certs`: DNS Zone Contributor on the plane's zone |
| The release rehearsal | `release-rehearsal` | `<name>-rehearsal`: Cloud SQL Admin, the report bucket | `<name>-rehearsal`: a role to restore and delete servers in the plane's resource group, the report container |
| Langfuse (`langfuse/langfuse`) | its bucket (trace-store) | `<name>-langfuse`: its bucket only | none: the in-cluster store |
| The agent collector (`agent-observability/otel-collector`) | X-Ray, the agent-events log group | `<name>-otel`: Cloud Trace agent, Logs Writer | none: the plane's Application Insights connection string |
| Grafana (`grafana/grafana`) | `valxel-<workspace>-grafana-reader` in plane accounts | `<name>-grafana`: what each product grants | `<name>-grafana`: what each product grants |

On Google Cloud and Azure the plane's PostgreSQL also gets `grafana`, `langfuse` and `estate_mapper` databases;
make their logins (passwords in the store) with the tool's, before the first sync. Estate Mapper's login
must be neither the admin role nor have `BYPASSRLS`: Estate Mapper refuses one that could read across
workspaces.

**Turning Estate Mapper on.** Pin `estate_mapper_image` in releases.yaml, put `estate-mapper/env` (and
`VALXEL_ESTATE_MAPPER_API_KEY` in `sdlc/env`) in the store, on AWS add the `estate_mapper` database to the
stack's `databases` and apply, then set `estateMapper.enabled: true` and `estateMapper.gatewayKeySha256` in the
stack's `chart_values`. It installs with no pods; the tool adds them when a mapping starts.

## Applying a tools stack

The stack reaches the cluster as the identity applying it (AWS and Google Cloud: their tokens;
Azure: Entra through `kubelogin` from the Azure CLI's sign-in), so the apply's address must be
allowed to reach the cluster's API. The first apply is by hand (docs/bootstrap.md,
bootstrap-gcp.md, bootstrap-azure.md); then `apply.yml` applies it once that cloud is unlocked.

Check after the first sync:

```
flux get kustomizations                 # all Ready
flux get helmreleases -A                # valxel and openchoreo-control-plane: Ready
kubectl -n valxel get externalsecrets   # all SecretSynced
kubectl -n valxel logs deploy/valxel-api | grep -i "strict mode"
```
