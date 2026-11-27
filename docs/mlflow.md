# MLflow: products' agent traces

Stage 1 of the agent-observability plan: each product plane (its nonprod and prod clusters) runs its
own MLflow, and every kept agent trace lands there. Langfuse replaces it for a product when the product
needs what only Langfuse has (people's labels at scale, judge-versus-people agreement). The tool's own
agents stay on the tools cluster's Langfuse.

```
agent ──OTLP──▶ otel-collector ──by trace id──▶ otel-sampler ──▶ cloud trace store (structure only)
                (observability)                 keeps or drops      │
                                                each trace once     └─ agent traces ──▶ MLflow (mlflow ns)
                                                                       content by data class   RDS + S3
```

## What reaches it

- **Agent traces, whole.** After the sampler keeps a trace, a second check passes on only traces with
  an agent span (`gen_ai.operation.name`), with every span of the request, so MLflow shows the agent's
  work inside the request that caused it. Other traces never reach MLflow.
- **Content by data class.** Prompts, completions and tool input and output reach MLflow only for
  products whose data class is `general`. Any other class, or none, gets structure only, as the cloud
  store does. The tool's `config/telemetry.yaml` decides first what agents record at all.
- **One experiment per plane, `agents`.** MLflow's OTLP endpoint takes a numeric experiment id
  (`x-mlflow-experiment-id`). The collector sends to 1, which is what MLflow gives the first experiment
  on a fresh database. The `mlflow-setup` job creates `agents` and fails if its id isn't 1; then
  change both `gitops/apps/mlflow/jobs.yaml` and `gitops/apps/product-telemetry/aws` to the id it
  reports. Dev and staging share the nonprod plane's experiment: each span carries
  `deployment.environment.name`, which MLflow can filter on.
- **The same id everywhere.** An agent's MLflow trace has the request's OTel trace id, as do its X-Ray
  trace and its logs.

## Where it runs

| Part | Where |
| --- | --- |
| Server (2 replicas) | `gitops/apps/mlflow`, image `ghcr.io/mlflow/mlflow:v3.18.0-full` |
| Agent traces, experiments, runs | The plane's RDS, `databases.mlflow` |
| Artifacts people log (models, evaluation outputs) | S3 `valxel-<plane>-mlflow-<account>` (`tofu/modules/mlflow`): KMS, TLS only, no public access. Agent traces never go here |
| Identity | Pod Identity role `mlflow`: that bucket and its key, nothing else |
| Who can reach it | The mesh lets in only the collector's sampler (namespace `observability`) and MLflow's own jobs |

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

The server isn't exposed outside the cluster yet. Until it has a sign-in in front of it:

```
kubectl -n mlflow port-forward svc/mlflow 5000:80
open http://localhost:5000          # Experiments > agents > Traces
```

The SDLC tool's trace links (one link per store for a trace id) will point here once each plane's
MLflow has an address people can sign in to.

## Setting it up (each plane)

1. Add `mlflow` to `databases` in the plane's `terraform.tfvars` (see the example) and apply: that
   makes the database, the bucket and the pod role, and adds `db_mlflow_host`, `db_mlflow_secret` and
   `mlflow_bucket` to the cluster's variables.
2. Flux deploys `gitops/apps/mlflow`; `mlflow-setup` creates the experiment once the server is up.
3. Check: `kubectl -n mlflow logs job/mlflow-setup` says `experiment 'agents' is id 1`.

## Not built yet

- Google Cloud and Azure: MLflow's logged artifacts need GCS or Blob Storage, and the sampler's MLflow branch
  is in the AWS overlay only.
- A sign-in in front of the UI, and the tool's trace links to it.
