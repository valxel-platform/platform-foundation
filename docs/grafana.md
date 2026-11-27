# Grafana: products' metrics

One Grafana per installation, in the tools cluster, at `grafana.<tools domain>`. It reads only the
installation's own cloud: an installation and every product it creates run on the same cloud, so
there is no cross-cloud view to build (decided 2026-11-27).

```
product account / project / subscription                 tools cluster
  otel-metrics ──▶ CloudWatch (PromQL)  ◀──assume valxel-grafana-reader──┐
                   Managed Prometheus   ◀──metrics scope / token─────────┤  Grafana ── GitHub sign-in
                   Azure Monitor ws.    ◀──Monitoring Data Reader────────┘    one organization per product
```

Grafana reads the stores directly, not through OpenChoreo's observability plane. The Observer API
serves OpenChoreo's console one component at a time and isn't a Grafana data source. Both read the
same store, so they always agree.

## One organization per product

Open-source Grafana keeps teams apart only by organization: data source permissions and team sync
are Enterprise features. So each product is an organization named by its id. It holds:

- a data source per plane, `<PRODUCT> prod` (the default) and `<PRODUCT> nonprod`, reading only that
  product's account, project or workspace;
- the platform's **HTTP requests** dashboard, in the Platform folder: requests per second, the share
  of server errors and latency (p50, p95, p99) per route, for one component in one environment.
  Teams copy it to change it; the sync rewrites the original.

People sign in with GitHub, as they do to the SDLC tool. Each product's GitHub teams land in its
organization with the role its entry gives them. The platform's team (`grafana_admin_team`,
default `@valxel-platform/platform`) administers the main organization and can view every
product's. Nobody else gets an organization the mapping didn't give them.

## Adding a product

Add `gitops/apps/grafana/products/<PRODUCT>.json`, then run `scripts/grafana-products.py`:

```json
{"product": "PAY", "github_org": "acme-pay",
 "teams": {"Editor": ["@acme-pay/engineers"], "Viewer": ["@acme-pay/support"]},
 "planes": {"nonprod": {"account": "111111111111", "region": "us-east-1"},
            "prod":    {"account": "222222222222", "region": "us-east-1"}}}
```

A plane is an AWS `account` and `region`, a Google Cloud `project`, or an Azure Monitor workspace's
`query_endpoint`. The script writes `gitops/apps/grafana/products.yaml`: the sign-in mapping, which
Grafana's release takes (it restarts with it), and the sync's input. CI fails if they disagree.
Within ten minutes of the merge, the `grafana-sync` CronJob creates the organization, its data
sources and the dashboard. It runs again every ten minutes and changes nothing when nothing changed.

Later, the SDLC tool writes this file in the pull request that creates the product's clusters.

## What each cloud needs

| Cloud | Data source | Grafana's access to a product |
| --- | --- | --- |
| AWS | `grafana-amazonprometheus-datasource` at `https://monitoring.<region>.amazonaws.com`, SigV4 service `monitoring` | `valxel-grafana-reader` in the product's account (`tofu/modules/account-baseline`, set `grafana_role_arn`): `cloudwatch:GetMetricData` and `cloudwatch:ListMetrics` only. Grafana's Pod Identity role (`tofu/live/tools`) may assume that role and nothing else |
| Google Cloud | Prometheus, at Managed Prometheus' query API for the product's project | Grafana's service account gets `roles/monitoring.viewer` on the product's project; the sync puts a fresh token in each data source every run |
| Azure | Prometheus, at the product's Azure Monitor workspace query endpoint, workload identity | Grafana's managed identity gets Monitoring Data Reader on the product's workspace |

The tools cluster runs on AWS today. The Google Cloud and Azure grants belong in those clouds'
modules when an installation runs there.

## Setting it up (once)

1. Add the `grafana` database to the tools account's `databases` (`terraform.tfvars`) and apply.
   Set `grafana_role_arn` in each workload account's tfvars to the tools account's
   `valxel-<cluster>-grafana` role, and apply them.
2. Create a GitHub OAuth app for `https://grafana.<tools domain>/login/github`.
3. Put Grafana's secrets in Secrets Manager under `valxel/<cluster>/grafana/env`, as JSON:
   `admin_password`, `github_client_id`, `github_client_secret`.
4. Optional cluster-vars: `grafana_admin_team` (default `@valxel-platform/platform`) and
   `grafana_platform_org` (default `valxel-platform`).

The admin account signs in only through the API: the login form is off. The sync job uses it.

## Checking it

- `kubectl -n grafana get cronjob grafana-sync` and its last job's log: one JSON line per product.
- In a product's organization, Explore: `http_server_requests_seconds_count`.
- A data source that fails on AWS with 403: check `sigv4Service` is `monitoring` (the plugin's
  default, `aps`, is for Amazon Managed Prometheus), and that the product account has the reader role.

## To confirm on the first deployment

- How CloudWatch names the request histogram in PromQL. The dashboard expects
  `http_server_requests_seconds`, with `_count` for rates.
- That `org_mapping`'s `*` gives the platform's team every product organization.
