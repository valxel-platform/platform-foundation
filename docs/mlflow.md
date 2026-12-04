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

MLflow is the same on every cloud (`gitops/apps/mlflow/base`): the server, its sign-in, its jobs,
and its database, login, bucket and identity from the platform catalog. The cloud's overlay
(`aws`, `gcp`, `azure`) only says how the pod acts as its identity and which role it gets on the
bucket.

| Part | Where |
| --- | --- |
| Server (2 replicas) | Deployment `mlflow` in the `mlflow` namespace, image `ghcr.io/mlflow/mlflow:v3.18.0-full` |
| Agent traces, experiments, runs | Database `mlflow` on its own small instance from the catalog (`PostgresDatabase mlflow-db`: RDS, Cloud SQL or Azure Database for PostgreSQL), private, with the plane's key. No password: the server signs in as its identity with a short-lived token (`PostgresLogin mlflow`, made by the db-logins controller) and acts as `mlflow_owner`, which owns MLflow's tables |
| Artifacts people log (models, evaluation outputs) | The catalog's `ObjectBucket mlflow-artifacts`: S3, Cloud Storage or Blob Storage, the plane's key, no public access, versioned. Agent traces never go here |
| Identity | The catalog's `WorkloadIdentity mlflow`: an IAM role (EKS Pod Identity), a Google service account (GKE Workload Identity) or a managed identity (a federated credential), with only the bucket role and the database login |
| Sign-in | `mlflow-signin` (oauth2-proxy) at `mlflow.<cluster domain>`: the Valxel SDLC is the only provider, and only its `mlflow:<cluster>` group gets through. It renews with the tool every 5 minutes, which re-checks the grant, so access taken away ends within minutes. Its secrets are in the cloud's secret store (Secrets Manager, Secret Manager, Key Vault) |
| Who can reach it | The mesh lets the collector's sampler and MLflow's own pods reach the server, and the plane's gateway only the sign-in |

The server's init container waits until the catalog has made the database, its login, the bucket
and the identity, and reads where they are from their status (`mlflow_start.py resolve`; a Role
lets it read those three objects and nothing else). The server then starts with them (`serve`), and
`sitecustomize.py` gives each new database connection a token from the pod's identity as its
password (an RDS token lasts 15 minutes, so connections are recycled every 10) and sets its role to
`mlflow_owner`. `kubectl -n mlflow logs deploy/mlflow -c resolve` says what it is still waiting for.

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

1. Set `db_logins_image` in the cluster's `cluster_vars` (see the example): the db-logins controller,
   by digest, which makes MLflow's database login. The cluster's db-logins Pod Identity role comes
   with `tofu/modules/cluster`.
2. Register its sign-in with the tool: a random client secret, and in the tool's `VALXEL_OIDC_CLIENTS`
   `{"id": "mlflow-<cluster>", "kind": "mlflow", "cluster": "<cluster>", "redirect_uri": "https://mlflow.<cluster domain>/oauth2/callback", "secret_sha256": "…"}`.
   Put `client_secret` and a `cookie_secret` (32 random bytes, base64) in Secrets Manager under
   `valxel/<cluster>/mlflow/signin`. Set the tools cluster's `mlflow_url` variable, e.g.
   `https://mlflow.{cluster}.example.com`, for the Support page's links. `<cluster>` is the
   cluster's name as the tool knows it (product.yaml's runtime.data_planes) and as `cluster_name`.
3. Flux deploys `gitops/apps/mlflow/aws` once the catalog's APIs and the db-logins controller are up;
   the catalog makes the rest. Check as below.

Moving an AWS cluster from the earlier setup (an `mlflow` entry in `databases`, `tofu/modules/mlflow`)
starts afresh: earlier traces aren't copied. The stack stops managing the old bucket and pod role
without deleting them (a `removed` block); empty and delete them by hand. Take `mlflow` out of
`databases` only once nothing needs that instance: removing it deletes it (in production, turn off
its deletion protection first).

### Google Cloud and Azure (each product plane)

Nothing by hand. The plane stack (`tofu/stacks/product-plane-gcp`, `-azure`) makes the sign-in's
secrets (`valxel__<cluster>__mlflow__signin` in Secret Manager, `valxel--<cluster>--mlflow--signin`
in Key Vault): a cookie secret it makes, and the client secret the tool passes in when it builds the
plane (`TF_VAR_mlflow_signin_client_secret`; the tool serves each plane's `mlflow-<plane>` client
itself). Flux deploys `gitops/apps/mlflow/<cloud>` once the catalog's APIs and the db-logins
controller are up; the catalog makes the rest.

### Checking it (every cloud)

```
kubectl -n mlflow get workloadidentity,postgresdatabase,postgreslogin,objectbucket   # all READY
kubectl -n mlflow logs job/mlflow-setup                                              # experiment 'agents' is id 1
```
