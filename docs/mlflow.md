# MLflow: products' agent traces

Stage 1 of the agent-observability plan: every product cluster runs one MLflow (AWS's nonprod and
prod clusters, and each Google Cloud and Azure product plane), and every kept agent trace from that
cluster lands in it. Products that share their workspace's clusters
share its MLflow; a product with clusters of its own (always for PHI and payments) has its own.
Langfuse replaces it for a product when the product needs what only Langfuse has (people's labels at
scale, judge-versus-people agreement). The tool's own agents stay on the tools cluster's Langfuse.

```
agent ──OTLP──▶ otel-collector ──by trace id──▶ otel-sampler ──▶ cloud trace store (structure only)
                (observability)                 keeps or drops      │
                                                each trace once     └─ agent traces ──▶ MLflow (mlflow ns)
                                                       content by the product's data class    PostgreSQL + bucket
```

## What reaches it

- **Agent traces, whole.** After the sampler keeps a trace, a second check passes on only traces with
  an agent span (`gen_ai.operation.name`), with every span of the request, so MLflow shows the agent's
  work inside the request that caused it. Other traces never reach MLflow.
- **Content by the product's data class.** Prompts, completions and tool input and output reach
  MLflow only for products whose data class is `general`. The class is the product's own, reviewed
  with its architecture and written in its product file (`gitops/apps/grafana/products/`); the
  sampler sets it by the project the collector read from the sending pod
  (`gitops/apps/product-telemetry/mlflow/data-classes.yaml`, generated; the sampler's MLflow branch,
  `mlflow/branch.yaml`, is the same on every cloud). What an app says about its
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

The server, its sign-in and its jobs are the same everywhere (`gitops/apps/mlflow/base`); the cloud's
overlay says where its database and bucket are.

| Part | AWS (`gitops/apps/mlflow/aws`) | Google Cloud and Azure (`gitops/apps/mlflow/gcp`, `azure`) |
| --- | --- | --- |
| Server (2 replicas) | Deployment `mlflow` in the `mlflow` namespace, image `ghcr.io/mlflow/mlflow:v3.18.0-full` | The same |
| Agent traces, experiments, runs | Database `mlflow` on the cluster's RDS (`databases.mlflow`), with a password RDS rotates | Database `mlflow` on its own small instance from the platform catalog (`PostgresDatabase mlflow-db`: Cloud SQL, or Azure Database for PostgreSQL), private, with the plane's key. No password: the server signs in as its identity with a short-lived token (`PostgresLogin mlflow`, made by the db-logins controller) and acts as `mlflow_owner`, which owns MLflow's tables |
| Artifacts people log (models, evaluation outputs) | S3 `<cluster>-mlflow-<account>` (`tofu/modules/mlflow`): KMS, TLS only, no public access | The catalog's `ObjectBucket mlflow-artifacts`: Cloud Storage or Blob Storage, the plane's key, no public access, versioned. Agent traces never go here, on any cloud |
| Identity | Pod Identity role `mlflow`: that bucket and its key, nothing else | The catalog's `WorkloadIdentity mlflow`: a Google service account (GKE Workload Identity) or a managed identity (a federated credential), with only the bucket role and the database login |
| Sign-in | `mlflow-signin` (oauth2-proxy) at `mlflow.<cluster domain>`: the Valxel SDLC is the only provider, and only its `mlflow:<cluster>` group gets through. It renews with the tool every 5 minutes, which re-checks the grant, so access taken away ends within minutes | The same; its secrets are in the plane's Secret Manager or Key Vault, put there by the plane stack |
| Who can reach it | The mesh lets the collector's sampler and MLflow's own pods reach the server, and the plane's gateway only the sign-in | The same |

On Google Cloud and Azure the server's init container waits until the catalog has made the database,
its login, the bucket and the identity, and reads where they are from their status
(`mlflow_start.py resolve`; a Role lets it read those three objects and nothing else). The server
then starts with them (`serve`), and `sitecustomize.py` gives each new database connection a token
from the pod's identity as its password and sets its role to `mlflow_owner`. `kubectl -n mlflow logs
deploy/mlflow -c resolve` says what it is still waiting for.

MLflow's usage reporting is off: nothing leaves the platform.

## Retention

Agent traces are kept 90 days (docs/retention.md): the nightly `mlflow-retention` CronJob deletes
older ones in batches. Each trace is a row in `trace_info`; its spans (`spans`, one row per span with
the span as JSON in `content`) and tags (`trace_tags`) go with it. Change it with cluster-vars
`retention_mlflow_days`.

So the database, not the bucket, grows with agent traffic: roughly the number of agent traces a day,
times spans per trace, times span size, times the retention. Watch the RDS instance's free storage
(storage autoscaling is on in tofu/modules/database; the catalog's Cloud SQL and Azure instances grow
their storage automatically) and shorten the retention before growing it.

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

## Setting it up

### AWS (each cluster)

1. Add `mlflow` to `databases` in the cluster's `terraform.tfvars` (see the example) and apply: that
   makes the database, the bucket and the pod role, and adds `db_mlflow_host`, `db_mlflow_secret`
   and `mlflow_bucket` to the cluster's variables.
2. Register its sign-in with the tool: a random client secret, and in the tool's `VALXEL_OIDC_CLIENTS`
   `{"id": "mlflow-<cluster>", "kind": "mlflow", "cluster": "<cluster>", "redirect_uri": "https://mlflow.<cluster domain>/oauth2/callback", "secret_sha256": "…"}`.
   Put `client_secret` and a `cookie_secret` (32 random bytes, base64) in Secrets Manager under
   `valxel/<cluster>/mlflow/signin`. Set the tools cluster's `mlflow_url` variable, e.g.
   `https://mlflow.{cluster}.example.com`, for the Support page's links. `<cluster>` is the
   cluster's name as the tool knows it (product.yaml's runtime.data_planes) and as `cluster_name`.
3. Flux deploys `gitops/apps/mlflow/aws`; `mlflow-setup` creates the experiment once the server is up.
   Check: `kubectl -n mlflow logs job/mlflow-setup` says `experiment 'agents' is id 1`.

### Google Cloud and Azure (each product plane)

The plane stack (`tofu/stacks/product-plane-gcp`, `-azure`) makes the sign-in's secrets
(`valxel__<cluster>__mlflow__signin` in Secret Manager, `valxel--<cluster>--mlflow--signin` in Key
Vault): a cookie secret it makes, and the client secret from `TF_VAR_mlflow_signin_client_secret`.
The tool doesn't register the plane's `mlflow-<cluster>` client or pass that secret in yet (tracker
T-176, as it does for the observer's): until it does, register it as in step 2 above and apply the
plane with the secret, or the sign-in refuses everyone. Traces arrive either way. Flux deploys `gitops/apps/mlflow/<cloud>`
once the catalog's APIs and the db-logins controller are up; the catalog makes the rest. Check:

```
kubectl -n mlflow get workloadidentity,postgresdatabase,postgreslogin,objectbucket   # all READY
kubectl -n mlflow logs job/mlflow-setup                                              # experiment 'agents' is id 1
```
