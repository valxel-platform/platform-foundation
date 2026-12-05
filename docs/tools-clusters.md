# Tools clusters on every cloud

A tools cluster runs the SDLC tool and what it needs: its LLM gateway, the audit Kafka and sink,
the egress proxy and agent sessions. Each cloud's is synced by Flux from its own folder:

| Cloud | Stack | Flux syncs | The tool from |
| --- | --- | --- | --- |
| AWS | `tofu/live/tools` | `gitops/clusters/tools/aws` | hand-written manifests (`gitops/apps/sdlc-tool`, `llm-gateway`, `audit`, `agent-sessions`) |
| Google Cloud | `tofu/live/gcp-tools` | `gitops/clusters/tools/gcp` | the chart (agentic-sdlc `deploy/helm/valxel`), as a Flux HelmRelease (`gitops/apps/valxel`) |
| Azure | `tofu/live/azure-tools` | `gitops/clusters/tools/azure` | the same HelmRelease |

Every cloud shares two things in `gitops/clusters/tools`: the pinned images (`releases.yaml`), so
one release PR rolls every tools cluster forward, and the registered planes (`planes/`).
`gitops/clusters/tools/kustomization.yaml` keeps the AWS cluster syncing until `tofu/live/tools` is
applied with its new folder (`tools/aws`); delete it after that apply.

The AWS cluster moves onto the chart in a later change, once the chart's rendering has been compared
with its manifests: its namespaces, Secrets and the audit Kafka's data differ, so that move is a
migration of its own.

## What a chart-based tools cluster runs

`gitops/clusters/tools/base/platform.yaml`, in order, each step waiting for the one before:

1. `sources`: the shared Helm repositories and the Gateway API's (`gitops/tools-plane/shared`).
2. `gateway-api`: the Gateway API CRDs.
3. `controllers` (`gitops/tools-plane/<cloud>/controllers`): the tool's namespace, cert-manager,
   External Secrets, external-dns and kgateway, each on a cloud identity of its own (below); Agent
   Sandbox's CRDs (the cloud makes the sessions' RuntimeClass: GKE Sandbox's `gvisor`, AKS Pod
   Sandboxing's `kata-vm-isolation`); Strimzi, watching the tool's namespace.
4. `configs` (`gitops/tools-plane/<cloud>/configs`): the secret store `default` and the
   certificate issuers (the same as a product plane's on that cloud), and the Gateway `tools`, with
   HTTPS for the tool's domain.
5. `valxel` (`gitops/apps/valxel/<cloud>`): the chart, at the commit `base/source.yaml` pins, with
   the images `releases.yaml` pins, and the artifacts on the plane's file share (Filestore, or Azure
   Files over NFS) through a fixed volume.

A chart change reaches a tools cluster only through a PR here that moves the chart's pin, as an
image does through `releases.yaml`. CI renders the HelmRelease with the chart it pins
(`scripts/render-tools-chart.sh`), so a pin whose chart refuses these values fails before it merges.

## Where the values come from

- **The plane stack** (OpenTofu), through ConfigMaps in `flux-system` that `tofu/modules/flux`
  writes. `cluster-vars`: what the manifests substitute (the cluster, domain, identities, file
  share). `valxel-values`: the chart's values, `values.yaml` from the cloud module's `chart_values`
  (the cloud, the archive buckets, the GitHub Apps' keys, each service account's identity) and
  `installation.yaml` from the stack's `chart_values` variable (sign-in, the Apps' ids, the gateway
  key's hash; the tfvars example lists them). Nothing secret.
- **The HelmRelease** (`gitops/apps/valxel/base/release.yaml`): what is the same everywhere, and
  wins: the pinned images, the public URL, the route, the network policy flavour, Strimzi, and
  where the Secrets come from.
- **The secret store**: the chart's four Secrets, each made by External Secrets from a JSON secret
  of the same name in Secret Manager (in the tool's project) or the tool's Key Vault. Put them there
  before the first sync; the tool's strict mode refuses to start without them.

| Secret | Keys |
| --- | --- |
| `valxel-tool` | `DATABASE_URL` (a login that isn't a superuser), `VALXEL_SESSION_SECRET`, `VALXEL_GITHUB_WEBHOOK_SECRET`, `VALXEL_LLM_GATEWAY_API_KEY`, `VALXEL_GIT_BROKER_KEY`, the sign-in's client secret, and the Apps' OAuth client secrets |
| `valxel-provisioner` | `DATABASE_URL` |
| `valxel-llm-gateway` | `ANTHROPIC_API_KEY`, `GATEWAY_DATABASE_URL` |
| `valxel-audit-database` | `OWNER_URL`, `WRITER_URL`, `WRITER_PASSWORD` |

## Identities

With `gitops = true` (the tools stacks set it), the cloud module makes one identity per controller
job, each with only what it needs:

| | Google Cloud | Azure |
| --- | --- | --- |
| External Secrets | `<name>-eso`: Secret Accessor on secrets named `valxel-*` only (an IAM condition) | `<name>-external-secrets`: Key Vault Secrets User on the tool's vault (secrets, not keys) |
| cert-manager and external-dns | `<name>-certs`: DNS Administrator on the project, whose only zone is the tool's | `<name>-certs`: DNS Zone Contributor on the tool's zone |

The chart's own service accounts keep the identities the module already made for them.

## Applying a tools stack

`tofu/modules/flux` reaches the cluster as the identity applying the stack (Google's access token;
on Azure, Entra through `kubelogin` from the Azure CLI's sign-in), so the apply's address must be in
`admin_cidrs`. The first apply is by hand, as before (docs/bootstrap-gcp.md, bootstrap-azure.md);
then `apply.yml` applies it once that cloud is unlocked.

Check after the first sync:

```
flux get kustomizations                 # sources, gateway-api, controllers, configs, valxel: all Ready
flux get helmreleases -A                # valxel: Ready
kubectl -n valxel get externalsecrets   # all SecretSynced
kubectl -n valxel logs deploy/valxel-api | grep -i "strict mode"
```
