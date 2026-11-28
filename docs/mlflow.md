# MLflow: products' agent traces

Stage 1 of the agent-observability plan: every product cluster (nonprod, prod) runs one MLflow, and
every kept agent trace from that cluster lands in it. Products that share their workspace's clusters
share its MLflow; a product with clusters of its own (always for PHI and payments) has its own.
Langfuse replaces it for a product when the product needs what only Langfuse has (people's labels at
scale, judge-versus-people agreement). The tool's own agents stay on the tools cluster's Langfuse.

```
agent ──OTLP──▶ otel-collector ──by trace id──▶ otel-sampler ──▶ cloud trace store (structure only)
                (observability)                 keeps or drops      │
                                                each trace once     └─ agent traces ──▶ MLflow (mlflow ns)
                                                       content by the product's data class    RDS + S3
```

## What reaches it

- **Agent traces, whole.** After the sampler keeps a trace, a second check passes on only traces with
  an agent span (`gen_ai.operation.name`), with every span of the request, so MLflow shows the agent's
  work inside the request that caused it. Other traces never reach MLflow.
- **Content by the product's data class.** Prompts, completions and tool input and output reach
  MLflow only for products whose data class is `general`. The class is the product's own, reviewed
  with its architecture and written in its product file (`gitops/apps/grafana/products/`); the
  sampler sets it by the project the collector read from the sending pod
  (`gitops/apps/product-telemetry/aws/data-classes.yaml`, generated). What an app says about its
  project or class is dropped. Any other class, or a product with no file, gets structure only, as
  the cloud store does. The tool's `config/telemetry.yaml` decides first what agents record at all.
- **One experiment, `agents`.** MLflow's OTLP endpoint takes a numeric experiment id
  (`x-mlflow-experiment-id`). On a fresh database `agents` is the first experiment, id 1, which the
  collector sends to; `mlflow-setup` creates it and fails if it got another id. Every span carries
  its product (`openchoreo.dev/project`) and `deployment.environment.name`, so a shared MLflow is
  filtered by product, and dev and staging by environment.
- **The same id everywhere.** An agent's MLflow trace has the request's OTel trace id, as do its X-Ray
  trace and its logs.

## Where it runs

| Part | Where |
| --- | --- |
| Server (2 replicas) | Deployment `mlflow` in the `mlflow` namespace, image `ghcr.io/mlflow/mlflow:v3.18.0-full` |
| Agent traces, experiments, runs | Database `mlflow` on the cluster's RDS (`databases.mlflow`) |
| Artifacts people log (models, evaluation outputs) | S3 `<cluster>-mlflow-<account>` (`tofu/modules/mlflow`): KMS, TLS only, no public access. Agent traces never go here |
| Identity | Pod Identity role `mlflow`: that bucket and its key, nothing else |
| Sign-in | `mlflow-signin` (oauth2-proxy) at `mlflow.<cluster domain>`: the Valxel SDLC is the only provider, and only its `mlflow:<cluster>` group gets through. It renews with the tool every 5 minutes, which re-checks the grant, so access taken away ends within minutes |
| Who can reach it | The mesh lets the collector's sampler and MLflow's own pods reach the server, and the plane's gateway only the sign-in |

MLflow's usage reporting is off: nothing leaves the platform.

## Retention

Agent traces are kept 90 days (docs/retention.md): the nightly `mlflow-retention` CronJob deletes
older ones in batches. Each trace is a row in `trace_info`; its spans (`spans`, one row per span with
the span as JSON in `content`) and tags (`trace_tags`) go with it. Change it with cluster-vars
`retention_mlflow_days`.

So the database, not the bucket, grows with agent traffic: roughly the number of agent traces a day,
times spans per trace, times span size, times the retention. Watch the RDS instance's free storage
(storage autoscaling is on in tofu/modules/database) and shorten the retention before growing it.

## Looking at traces

From a product's **Support** page in the Valxel SDLC: "Agent traces (prod)" or "(nonprod)" opens its
cluster's MLflow in a new window, through the tool's sign-in. Agent traces can hold prompts and tool
data, so nobody has them until a workspace admin ticks the groups allowed, on that page. For a
shared MLflow the grant is the workspace's and covers every product sharing it (the page lists
them); open source MLflow can't keep one product's traces from another's inside one server, which is
why PHI and payments products, on clusters of their own, have their own. Opening the address
directly ends at the tool's page pointing to the Support page.

An operator on the cluster can still look without the sign-in:

```
kubectl -n mlflow port-forward svc/mlflow 5000:80
open http://localhost:5000          # Experiments > agents > Traces
```

## Setting it up (each cluster)

1. Add `mlflow` to `databases` in the cluster's `terraform.tfvars` (see the example) and apply: that
   makes the database, the bucket and the pod role, and adds `db_mlflow_host`, `db_mlflow_secret`
   and `mlflow_bucket` to the cluster's variables.
2. Register its sign-in with the tool: a random client secret, and in the tool's `VALXEL_OIDC_CLIENTS`
   `{"id": "mlflow-<cluster>", "kind": "mlflow", "cluster": "<cluster>", "redirect_uri": "https://mlflow.<cluster domain>/oauth2/callback", "secret_sha256": "…"}`.
   Put `client_secret` and a `cookie_secret` (32 random bytes, base64) in Secrets Manager under
   `valxel/<cluster>/mlflow/signin`. Set the tools cluster's `mlflow_url` variable, e.g.
   `https://mlflow.{cluster}.example.com`, for the Support page's links. `<cluster>` is the
   cluster's name as the tool knows it (product.yaml's runtime.data_planes) and as `cluster_name`.
3. Flux deploys `gitops/apps/mlflow`; `mlflow-setup` creates the experiment once the server is up.
   Check: `kubectl -n mlflow logs job/mlflow-setup` says `experiment 'agents' is id 1`.

## Not built yet

- Google Cloud and Azure: MLflow's logged artifacts need GCS or Blob Storage, and the sampler's
  MLflow branch is in the AWS overlay only.
