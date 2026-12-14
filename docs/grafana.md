# Grafana: products' metrics

One Grafana per installation, in the tools cluster, at `grafana.<tools domain>`. It reads only the
installation's own cloud: an installation and every product it creates run on the same cloud, so
there is no cross-cloud view to build (decided 2026-11-27).

```
plane account / project / subscription                   tools cluster
  otel-metrics ──▶ CloudWatch (PromQL) ◀── metrics reader: pins project=<product> ──┐
                   Managed Prometheus  ◀── metrics scope / token ───────────────────┤  Grafana ◀── sign-in: the Valxel SDLC
                   Azure Monitor ws.   ◀── Monitoring Data Reader ──────────────────┘   one organization per product
```

Grafana reads the stores directly, not through OpenChoreo's observability plane. The Observer API
serves OpenChoreo's console one component at a time and isn't a Grafana data source. Both read the
same store, so they always agree.

## One organization per product

Open-source Grafana keeps teams apart only by organization: data source permissions and team sync
are Enterprise features. So each product is an organization named by its id. It holds:

- a data source per plane, `<PRODUCT> prod` (the default) and `<PRODUCT> nonprod`, reading only that
  product's metrics;
- the platform's **HTTP requests** dashboard, in the Platform folder: requests per second, the share
  of server errors and latency (p50, p95, p99) per route, for one component in one environment.
  Teams copy it to change it; the sync rewrites the original;
- the product's own dashboards, in the Product folder: what the SDLC tool renders from the
  observability plan approved at G4, a row per component from its dashboard template (the
  catalog entry for its kind: HTTP service, event worker, agent, ...) with its approved targets. They arrive in the product
  file's `dashboards`, through the same reviewed pull request as the rest of it; the sync writes
  them as listed and removes any it no longer lists. To change one, change the plan (G4, or the
  tool's tuning review): the next product file carries it.

**A product's alerts run in Grafana and open incidents in the tool.** The product file's `alerts` are
G4's rules for its components (burn rates, at capacity), from the same plan. The sync makes each a
Grafana-managed rule in the Product folder on the product's production plane, evaluated as often as
the rule says (a fast burn every minute, a medium one every 5 minutes, a slow one over 3 days every
30), in a group per interval; it fires while its PromQL returns anything. The rules read summary
series the product collector makes per pod (`valxel_sli_http_requests_seconds`,
`valxel_sli_events_seconds`: requests or events by outcome, without route, method or status), so an
evaluation scans a few series per component. On AWS every query is charged by the samples it scans
($0.01 per million): read every minute over the detailed series, a component's three burn-rate rules
came to roughly $350 a month; with the intervals and the summaries, a dollar or two. The organization's one contact point posts to
the tool's `/api/signals/alertmanager` (Grafana's webhook has Alertmanager's shape), and its
notification policy sends everything there, grouped by alert and component. The tool opens or joins
the incident, and resolves it when Grafana says it's resolved.

Each organization's contact point carries its own product's signals token (`valxel signals-token
product <id>` gives the same one), which raises signals for that product only. The sync derives it
from the tool's `VALXEL_SIGNALS_TOKEN`, read from the tool's own secret (`sdlc/env`) by the
`grafana-signals` ExternalSecret; Grafana itself never has that secret. Without it, or without
`TOOL_URL`, the sync leaves alerting alone. A query that stops working keeps its last state rather
than paging, and a product's own rules treat no data as fine.

**A plane that goes quiet raises its own alert.** Beside the product's rules, the sync adds the
platform's `plane-quiet` rule on the production plane (severity high, a SEV2 in the tool): nothing
has been scraped from the product's pods for 10 minutes, so its other rules couldn't fire. It reads
the collector's `up` series, which is 0 while scrapes arrive and the pod count when they stopped in
the last hour; after the hour there's no data, and the rule keeps its last state, so it keeps
firing until scrapes return. A product that never ran in production has no `up` at all and never
fires. One whose every pod is scaled to zero on purpose does. Nonprod has no such rule: G6's check
that staging saw traffic already fails when staging's telemetry stops.

**A product's dashboards read only its planes.** `scripts/grafana-products.py` refuses a dashboard
whose panels name any data source but `$datasource` (the plane picker, which lists only the
organization's own data sources), whose uid isn't `valxel-<product>-<name>`, or that is too large:
20 dashboards and 200 kB of JSON per product, and all products' together under Kubernetes' 1 MiB
for the `grafana-products` ConfigMap. Past that it fails CI, and the dashboards need a ConfigMap of
their own.

**Only the product's own series.** On AWS every product shares its plane's account, so a data
source pointed straight at CloudWatch would answer with every product's metrics. Instead each
plane account has a metrics reader in the `grafana` namespace (generated, one per account and
region): prom-label-proxy adds `project="<the product's OpenChoreo project>"` to every query and
series lookup, then a SigV4 signer assumes `valxel/valxel-<workspace>-grafana-reader` in that account
(the product file's `workspace`; the platform's own products: `valxel`). The `project`
label is the platform's: the metrics collector copies it from the pod's `openchoreo.dev/project`
label, so an app can't claim another's. The SDLC tool reads through the same readers, for a product's goals
(`prometheus: { store: platform }`) and its incident triage, naming the product's project the same
way; only Grafana's and the tool's service accounts may call them. Each data source names its product's project and nobody is
an organization admin, so nobody can change it. On Google Cloud and Azure each product has planes
of its own, and its data sources read only those.

## Who signs in

The Valxel SDLC is Grafana's only sign-in. A product's **Support** page in the tool opens Grafana in
a new window, signed in for that product alone (the tool's `docs/operators.md`):

| Who | Role in the product's organization |
| --- | --- |
| The product's members | Viewer |
| The workspace's Support group | Viewer, for every product in the workspace |
| The workspace's admins and owners | Editor |

The tool sends a `groups` claim, `<PRODUCT>/<Viewer|Editor>`, and the generated `org_mapping` puts
the person in that organization with that role. Each sign-in resets their organizations to the
claim, so opening another product moves them there. Opening Grafana directly ends at the tool's page
pointing to the Support page. Every sign-in is in the workspace's audit (`support.signin`).

After the sign-in Grafana keeps its own session (a secure `grafana_session` cookie for its own
address only) and renews it with the tool every 5 minutes. Each renewal re-checks that the
person's tool session is still good and that they may still open the product, so someone
removed from the workspace or the Support group, or signed out of the tool, loses Grafana within
minutes. A session lasts at most 8 hours, then they open it again from the Support page.

## Adding a product

Add `gitops/apps/grafana/products/<PRODUCT>.json`, then run `scripts/grafana-products.py`:

```json
{"product": "PAY", "project": "pay", "data_class": "payments",
 "planes": {"nonprod": {"account": "111111111111", "region": "us-east-1"},
            "prod":    {"account": "222222222222", "region": "us-east-1"}}}
```

`project` is the product's OpenChoreo project, and `data_class` its data class from the tool's
registry (reviewed with its architecture; only `general` keeps prompts in its MLflow). A plane is an AWS `account` and `region`, a Google
Cloud `project`, or an Azure Monitor workspace's `query_endpoint`. The script writes
`gitops/apps/grafana/products.yaml` (the sign-in mapping, the sync's input and the metrics
readers) and each product's data class for the collector (docs/mlflow.md). CI fails if
they disagree. Within ten minutes of the merge, the `grafana-sync` CronJob creates the organization,
its data sources and the dashboard. It runs again every ten minutes and changes nothing when nothing
changed.

The SDLC tool writes this file for the products it builds: at the product gate on AWS and Google
Cloud, and on Azure once both planes are built (each plane's Azure Monitor workspace exists only then),
with the workspace's `query_endpoint` and, when the subscription's connect template made Grafana an
identity, its `tenant` and `client_id`.

## What each cloud needs

The same on every cloud: a product's account, project or subscription lets the tools cluster's
Grafana read its metrics and nothing else, and only when asked. For a customer, that's the connect
template's optional Grafana input, which the tool fills in when it knows Grafana's identity
(`VALXEL_GRAFANA_AWS_ROLE_ARN`, `VALXEL_GRAFANA_GCP_SERVICE_ACCOUNT`, `VALXEL_GRAFANA_AZURE_ISSUER` and
`_SUBJECT`; `gitops/apps/valxel/<cloud>` sets them). For the platform's own AWS accounts it's
`tofu/modules/account-baseline` (`grafana_role_arn`).

| Cloud | Data source | Grafana's access to a product |
| --- | --- | --- |
| AWS | Prometheus, at the plane account's metrics reader, `?project=<project>` | `valxel/valxel-<workspace>-grafana-reader` in the plane's account (the connect stack's `GrafanaPrincipalArn`; account-baseline for the platform's own): `cloudwatch:GetMetricData` and `cloudwatch:ListMetrics` only, trusting only Grafana's Pod Identity role, which may assume such roles and nothing else. No external ID (the signer can't send one): the trust rests on that one principal and the reviewed product file |
| Google Cloud | Prometheus, at Managed Prometheus' query API for the product's project | `<plane>-grafana` gets Monitoring Viewer on the product's project (the connect template's `valxel_grafana_service_account`); the sync puts a fresh token in each data source every run |
| Azure | Prometheus, at the product's Azure Monitor workspace query endpoint, workload identity | the connect template's `valxel-grafana` identity in the customer's tenant, trusting only Grafana's service account in the tools cluster (`grafanaIssuer`, `grafanaSubject`), with Monitoring Data Reader; the product file names it (`tenant`, `client_id` on the plane) |

Grafana runs on every tools cluster (`gitops/apps/grafana/<cloud>`), as `<plane>-grafana` on Google
Cloud and Azure (`tofu/modules/gcp`, `azure`: `gitops.tf`), with its database on the plane's
PostgreSQL (login `grafana`, password in the store as `grafana/database`).

## Setting it up (once)

1. Add the `grafana` database to the tools account's `databases` (`terraform.tfvars`) and apply.
   Set `grafana_role_arn` in each workload account's tfvars to the tools account's
   `valxel-<cluster>-grafana` role, and apply them.
2. Register Grafana with the tool: a random client secret, its SHA-256 in the tool's
   `VALXEL_OIDC_CLIENTS` (in `valxel/<tools cluster>/sdlc/env`) as
   `{"id": "grafana", "kind": "grafana", "redirect_uri": "https://grafana.<tools domain>/login/generic_oauth", "secret_sha256": "…"}`,
   alongside the tool's `VALXEL_OIDC_SIGNING_KEY` (a P-256 or RSA private key, PEM).
3. Put Grafana's secrets in Secrets Manager under `valxel/<cluster>/grafana/env`, as JSON:
   `admin_password` and `oidc_client_secret` (the secret itself).

The admin account signs in only through the API: the login form is off. The sync job uses it.

## Checking it

- `kubectl -n grafana get cronjob grafana-sync` and its last job's log: one JSON line per product.
- In a product's organization, Explore (Editors): `http_server_requests_seconds_count` shows only
  that product's components, and `{project="another"}` returns nothing.
- `kubectl -n grafana logs deploy/metrics-reader-<account>-<region> -c signer`: a 403 means the
  plane account lacks the reader role or Grafana's role may not assume it.

## To confirm on the first deployment

- How CloudWatch names the request histogram in PromQL. The dashboard expects
  `http_server_requests_seconds`, with `_count` for rates, and the `project` label.
- That the collector's summary series (`metricstransform/sli`) reach each cloud's store under
  those names, with `_count`, and match the detailed series' totals.
- That a product's alert rule fires and resolves an incident in the tool end to end, and that
  Grafana's webhook reaches the tool's public address.
- That `up` reaches each cloud's store from the collector's Prometheus receiver, and that stopping
  the collector fires `plane-quiet` within about 15 minutes and keeps it firing past the hour.
- That CloudWatch's PromQL has `histogram_fraction` for native histograms: the products'
  dashboards read the share of requests within the latency target with it on AWS (the bucket
  counts elsewhere).
- The signer's image tag (`public.ecr.aws/aws-observability/aws-sigv4-proxy:1.13.1`, from its
  v1.13.1 release).

## Logs and request traces

These aren't in Grafana, by design. A shared plane would need them separated per product, and X-Ray
can't be scoped by product; a CloudWatch Logs reader would also have the platform read log events
itself. Support reads them instead on the product's Support page in the SDLC tool, through each
environment's OpenChoreo observer, pinned to the product's own namespace, project and components
(agentic-sdlc docs/operators.md, "Support: Grafana and MLflow through the tool").

The two meet at the dashboard: each panel links to the same window's logs on the product's Support
page (component, environment and the time range shown), and the dashboard's header links to the
page itself. The sync job writes the links when it knows the tool's address (`TOOL_URL`).
