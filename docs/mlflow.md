# MLflow: products' agent traces

Stage 1 of the agent-observability plan: every product has its own MLflow on each of its planes
(nonprod, prod), and every kept agent trace lands in its product's. On AWS the planes are shared by
every product, so one product's MLflow, database and sign-in are kept apart from another's. Langfuse replaces it for a product when the product
needs what only Langfuse has (people's labels at scale, judge-versus-people agreement). The tool's own
agents stay on the tools cluster's Langfuse.

```
agent ──OTLP──▶ otel-collector ──by trace id──▶ otel-sampler ──▶ cloud trace store (structure only)
                (observability)                 keeps or drops      │
                                                each trace once     └─ agent traces ──▶ routed by project ──▶ mlflow-<product> (mlflow ns)
                                                       content by data class                 own database, S3 prefix
```

## What reaches it

- **Agent traces, whole.** After the sampler keeps a trace, a second check passes on only traces with
  an agent span (`gen_ai.operation.name`), with every span of the request, so MLflow shows the agent's
  work inside the request that caused it. Other traces never reach MLflow.
- **Content by data class.** Prompts, completions and tool input and output reach MLflow only for
  products whose data class is `general`. The class is the product's own, reviewed with its
  architecture and written in its product file; what an app says about itself is dropped. Any other
  class gets structure only, as the cloud store does. The tool's `config/telemetry.yaml` decides
  first what agents record at all.
- **One MLflow per product.** The sampler routes each agent trace to `mlflow-<product>` by its
  `openchoreo.dev/project`, which the collector reads from the sending pod: whatever an app claims
  is dropped first, so an app can't send into another product's MLflow. A trace of no listed
  product goes nowhere. The routes are generated with the product list
  (`gitops/apps/product-telemetry/aws/mlflow-routes.yaml`, scripts/grafana-products.py).
- **One experiment, `agents`.** MLflow's OTLP endpoint takes a numeric experiment id
  (`x-mlflow-experiment-id`). Each product's MLflow has a database of its own, so `agents` is its
  first experiment, id 1, which the collector sends to; `mlflow-setup` creates it and fails if it
  got another id. Dev and staging share the nonprod plane's: each span carries
  `deployment.environment.name`, which MLflow can filter on.
- **The same id everywhere.** An agent's MLflow trace has the request's OTel trace id, as do its X-Ray
  trace and its logs.

## Where it runs

| Part | Where |
| --- | --- |
| Server, per product (2 replicas) | `mlflow-<product>` in the `mlflow` namespace, generated in `gitops/apps/mlflow/<plane>/products.yaml`, image `ghcr.io/mlflow/mlflow:v3.18.0-full` |
| Agent traces, experiments, runs | Database `mlflow_<product>` on the plane's RDS (`databases.mlflow`); the server's init container creates it the first time |
| Artifacts people log (models, evaluation outputs) | S3 `valxel-<plane>-mlflow-<account>` under `<product>/` (`tofu/modules/mlflow`): KMS, TLS only, no public access. Agent traces never go here |
| Identity | Pod Identity role `mlflow`: that bucket and its key, nothing else |
| Sign-in | `mlflow-<product>-signin` (oauth2-proxy) at `mlflow-<product>.<plane domain>`: the Valxel SDLC is the only provider, and only its `mlflow:<PRODUCT>` group gets through. It renews with the tool every 5 minutes, which re-checks the grant, so access taken away ends within minutes |
| Who can reach it | The mesh lets the collector's sampler and MLflow's own pods reach the servers, and the plane's gateway only the sign-ins |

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

From a product's **Support** page in the Valxel SDLC: "Agent traces (prod)" or "(nonprod)" opens
`mlflow-<product>.<plane domain>` in a new window, through the tool's sign-in. Agent traces can hold
prompts and tool data, so nobody has them until a workspace admin ticks, on that page, the groups
allowed to (the product's members don't have them by default). Opening the address directly ends
at the tool's page pointing to the Support page.

An operator on the cluster can still look without the sign-in:

```
kubectl -n mlflow port-forward svc/mlflow-<product> 5000:80
open http://localhost:5000          # Experiments > agents > Traces
```

## Setting it up (each plane)

1. Add `mlflow` to `databases` in the plane's `terraform.tfvars` (see the example) and apply: that
   makes the database instance, the bucket and the pod role, and adds `db_mlflow_host`,
   `db_mlflow_secret` and `mlflow_bucket` to the cluster's variables.
2. For each product on the plane, register its sign-in with the tool: a random client secret, and
   in the tool's `VALXEL_OIDC_CLIENTS`
   `{"id": "mlflow-<product>-<plane>", "kind": "mlflow", "product": "<PRODUCT>", "plane": "<plane>", "redirect_uri": "https://mlflow-<product>.<plane domain>/oauth2/callback", "secret_sha256": "…"}`.
   Put `client_secret` and a `cookie_secret` (32 random bytes, base64) in Secrets Manager under
   `valxel/<plane cluster>/mlflow/<product>`. Set the tools cluster's `mlflow_url` variable, e.g.
   `https://mlflow-{product}.{plane}.example.com`, for the Support page's links.
3. Flux deploys `gitops/apps/mlflow/<plane>`; `mlflow-setup` creates each product's experiment
   once its server is up. Check: `kubectl -n mlflow logs job/mlflow-setup` says
   `experiment 'agents' is id 1` for each.

## Not built yet

- Google Cloud and Azure: MLflow's logged artifacts need GCS or Blob Storage, and the sampler's
  MLflow branch is in the AWS overlay only. Those planes are a product's own, so one MLflow per
  plane is already one per product there.
