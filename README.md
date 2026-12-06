# platform-foundation

Everything the Valxel products and the SDLC tool run on, as code: the AWS accounts, their
networks and EKS clusters (OpenTofu), and what runs on the clusters (Flux, which OpenChoreo uses
for GitOps). What each product needs for itself (queues, tables, buckets, databases, caches)
is not here: the SDLC tool asks for it in the product's design, and OpenChoreo builds it from
the catalog (`valxel-platform/platform-resources` and OpenChoreo's `provisioner-crossplane`).

| Layer | What | Where | Changed by |
| --- | --- | --- | --- |
| 0 Foundation | Organization, accounts, guardrails, networks, EKS, platform databases, KMS, DNS, budgets | `tofu/` | a PR here; CI plans, a reviewer approves the apply |
| 1 Cluster platform | cert-manager, External Secrets, external-dns, Karpenter, Cilium, Istio ambient, kgateway, Crossplane, Strimzi, OpenChoreo's planes | `gitops/infrastructure`, `gitops/openchoreo` | a PR here; Flux applies on merge |
| 2 Shared services | Keycloak (one per environment account), Kafka (Strimzi in non-production, MSK in production), the SDLC tool | `gitops/platform`, `gitops/apps` | a PR here; Flux applies on merge |
| 3 Per-product resources | Each product's queues, tables, buckets, Postgres, Valkey | the catalog repos, through OpenChoreo | the SDLC tool, from the design |

## Accounts and clusters

```
Organization (management account: billing, Organizations, SCPs; nothing runs here)
├── security   org CloudTrail (object-locked), GuardDuty and Security Hub for every account
├── tools      EKS valxel-platform: OpenChoreo control plane + Thunder, the SDLC tool (2 replicas, RDS),
│              its agents' traces (OTel collector, Langfuse), Grafana for products' metrics
├── nonprod    EKS valxel-nonprod: data, workflow and observability planes; dev and staging;
│              Keycloak (RDS), Kafka (Strimzi), catalog-provisioned resources
└── prod       EKS valxel-prod: data and observability planes; production; Keycloak (RDS, Multi-AZ)
               (prod-phi and prod-payments join before EMR and APX go live)
```

The planes in nonprod and prod dial the control plane in tools (OpenChoreo's cluster gateway,
mTLS); nothing reaches into a workload account from outside. The SDLC tool runs in its own
account and cluster so that a broken product cluster never takes down the thing that repairs it.

## Layout

```
tofu/modules/   org, account-baseline, network, cluster, database, environment, trace-store;
                gcp, gcp-billing-export (the tool's plane on Google Cloud, docs/gcp-staging.md);
                gcp-github-oidc, azure-github-oidc, gcp-conformance, azure-conformance, aws-conformance
                (GitHub's keyless sign-in and the nightly checks' resources, docs/staging-runs.md)
tofu/live/      <cloud>-org (aws-security too), <cloud>-tools: each cloud's organization and production
                tool (one state per stack); <cloud>-staging (up for release runs: scripts/staging.sh,
                docs/staging-runs.md); <cloud>-sandbox (GitHub's trust, nightly checks)
tofu/modules/   gcp-data-plane, azure-data-plane, aws-data-plane: workspaces' clusters on each cloud
tofu/stacks/    product-plane-gcp, -azure, -aws: what the SDLC tool applies at the product gate, in the
                customer's project, subscription or account (docs/product-data-planes.md)
images/         plane-builder: OpenTofu, kubelogin and those stacks, for the tool to run
gitops/clusters/<cluster>/   what Flux applies there, in order (platform.yaml)
gitops/infrastructure/       controllers and their configuration, shared by every cluster
gitops/openchoreo/           the control plane and the planes (the tool makes each workspace's environments)
gitops/platform/             Keycloak, Kafka, storage, Crossplane's environment config
gitops/apps/valxel/           the SDLC tool, from its Helm chart, on every cloud (docs/tools-clusters.md)
gitops/apps/agent-observability/   the OTel collector and Langfuse for the tool's agent traces, per cloud
gitops/apps/grafana/                Grafana for products' metrics, per cloud; products/ is written by the SDLC tool
gitops/apps/product-telemetry/      products' traces and metrics in each data plane (docs/product-telemetry.md)
gitops/apps/mlflow/                 each cluster's MLflow for products' agent traces (docs/mlflow.md)
gitops/clusters/product-plane/      a product's own plane on Google Cloud or Azure, from gitops/product-plane/<cloud>
scripts/                     bootstrap-state, openchoreo-secrets, register-plane, validate-gitops
docs/                        strategy, bootstrap, runbooks
```

Start with [docs/strategy.md](docs/strategy.md) for why it is built this way and
[docs/bootstrap.md](docs/bootstrap.md) to stand it up. Runbooks:
[upgrades](docs/runbooks/upgrades.md), [backups and restore](docs/runbooks/backups-and-restore.md),
[disaster recovery](docs/runbooks/disaster-recovery.md).

## Observability

Products make their telemetry the same way on every cloud; only the stores differ. The tools
cluster never receives products' telemetry: it reads it, through grants made for that.

| | Made by | Lands in (AWS / Google Cloud / Azure) | Read by |
| --- | --- | --- | --- |
| Product metrics | each component's `/metrics` on port 8081, scraped by `otel-metrics` (one per node, every 30 s), labelled with project, component and environment from OpenChoreo | CloudWatch metrics / Managed Service for Prometheus / Azure Monitor workspace, in the product's own account | Grafana (an org per product) and the tool's goals, through a metrics-only grant: the metrics reader that pins `project=` on AWS, `<plane>-grafana` on Google Cloud, `valxel-grafana` on Azure |
| Product traces | OTLP to `otel-collector`, then `otel-sampler` (errors, agents, slow, 10% of the rest; content stripped), then OpenChoreo's tracing module | X-Ray / Cloud Trace / Application Insights; agent traces also whole to the cluster's MLflow | OpenChoreo's observer, for the console and the tool's triage |
| Product logs | the cloud's node agent | CloudWatch Logs / Cloud Logging / Log Analytics | the observer only: the platform never reads logs directly |
| The tool's agent traces | agent sessions, to the tools cluster's collector | Langfuse, whole; a copy without content to the tools account's trace and log stores | people, in Langfuse; evals |

How a product's metrics are collected and viewed, on each cloud:

<details open><summary>AWS</summary>

![AWS: how a product's metrics are collected and viewed](docs/diagrams/metrics-aws.svg)

</details>
<details><summary>Google Cloud</summary>

![Google Cloud: how a product's metrics are collected and viewed](docs/diagrams/metrics-gcp.svg)

</details>
<details><summary>Azure</summary>

![Azure: how a product's metrics are collected and viewed](docs/diagrams/metrics-azure.svg)

</details>

Details: [products' telemetry](docs/product-telemetry.md), [Grafana](docs/grafana.md),
[agent observability](docs/agent-observability.md), [MLflow](docs/mlflow.md),
[tools clusters](docs/tools-clusters.md), [product data planes](docs/product-data-planes.md).

## Checks

Every PR runs `tofu fmt`, `tofu validate` and `tflint` on every stack, Checkov on the modules,
and `scripts/validate-gitops.sh` (kustomize build, Flux's substitutions with example values,
kubeconform against Kubernetes' and the CRDs' schemas). Each workload stack gets a plan on the
PR through GitHub's OIDC (read-only role); merging to main applies it through the
`<stack>` environment's required reviewer. A nightly plan reports drift. Renovate proposes
version bumps for modules, providers, charts and images.

## License

Apache 2.0.
