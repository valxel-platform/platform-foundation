# The platform's own metrics and SLOs

agentic-sdlc ADR 0013 gives the SDLC tool SLOs like a product's component (O2). The tools
cluster keeps the metrics they need (O1) and watches its own pipeline (OBS-07). The operator hears
the same way heartbeats reach them, never through the tool, because these alerts are for when the
tool may be down.

```
tool API + workers  /metrics (VALXEL_METRICS_TOKEN)
        │  scraped every 30 s, project=valxel-platform
        ▼
agent-trace collector ──own telemetry (8888)──┐
        │                                     │
        ▼                                     ▼
tools cluster's metrics store: CloudWatch (OTLP) · Managed Prometheus · Azure Monitor workspace <cluster>-platform
        │
        ▼
Grafana, Platform organization: burn-rate rules, overdue work, pipeline rules, canary
        │  contact point "Operator" (a webhook, no credential)
        ▼
valxel-watchdog relay ──prints──▶ event=platform-alert alertname=<name> severity=<severity>
        │
        ▼
the cloud's event alarm (tofu/modules/heartbeats-*) ──▶ operator_emails (and PagerDuty's email)
```

## What's kept

- **The tool's `/metrics`**, from the API (8080) and the workers (8082): the pods the chart annotates
  with `valxel.io/metrics-port`. The collector may list pods in the `valxel` namespace only (a
  Role), and reads the bearer token from the tool's own secret (`sdlc/env`: `VALXEL_METRICS_TOKEN`,
  docs/tools-clusters.md). Without the token the tool answers 404 and nothing is kept, and the canary
  below fires once metrics had arrived.
- **The collector's own telemetry**, including `otelcol_exporter_send_failed_*`, so a collector
  whose exports fail says so.

Every series carries `project=valxel-platform`. Products' metrics stay in their own planes' stores.
The tools cluster's store holds only the platform's.

| Cloud | Store | Writer | Grafana reads as |
| --- | --- | --- | --- |
| AWS | CloudWatch in the tools account, over OTLP | the collector's Pod Identity role (tofu/modules/trace-store) | `metrics-reader-platform` (gitops/apps/grafana/aws/platform-reader.yaml), assuming the account's `valxel-valxel-grafana-reader` |
| Google Cloud | Managed Service for Prometheus in the tools project | `<name>-otel`, with `roles/monitoring.metricWriter` | `<name>-grafana`, with `roles/monitoring.viewer` on the tools project |
| Azure | the Azure Monitor workspace `<cluster>-platform` | `<cluster>-platform-metrics` (Workload Identity, Monitoring Metrics Publisher on the rule) | Grafana's identity, Monitoring Data Reader on the workspace |

## The rules

The Grafana sync (`gitops/apps/grafana/base/sync/grafana_sync.py`, `sync_platform`) keeps the
Platform organization exactly as it is written here. It rewrites the rules each run and removes any
rule no longer listed.

| Rule | Fires when | Severity |
| --- | --- | --- |
| `<slo>-fast-burn`, `-medium-burn`, `-slow-burn` | the SLO's budget burns 14.4×, 6× or 1× too fast over both windows (1 h and 5 min, 6 h and 30 min, 3 days and 6 h), the product table's burn rates | critical, high, warning |
| `audit-overdue` | any audit record unconfirmed by the sink after 15 minutes, for 1 minute: a decision that can't be recorded doesn't happen | critical |
| `runs-overdue` | any queued run not started after 15 minutes, for 5 minutes | high |
| `collector-export-failing` | the collector failed to export spans, metrics or logs for 10 minutes | high |
| `platform-metrics-quiet` | the canary: the tool's zero-published deadline counters stopped arriving for 10 minutes (the tool, the scrape, the collector, its exporter or the store). With nothing at all after an hour it keeps firing | high |

The SLOs and their 30-day targets are in `gitops/apps/grafana/base/sync/platform-slos.json`, and
change by reviewed pull request:

| SLO | Target | Good / eligible |
| --- | --- | --- |
| `api-availability` | 99.5% | `valxel_http_requests_total`: not 5xx / all |
| `api-latency` | 95% | `valxel_http_request_seconds` under 1 s (native histograms on AWS, the `le="1"` bucket elsewhere) |
| `runs-start-in-time` | 99% | `valxel_queue_start_deadline_total`: `in_time` / all |
| `agent-sessions` | 95% | `valxel_agent_sessions_total`: `success` / all (a provider outage counts as a failure) |
| `audit-delivered-in-time` | 99.9% | `valxel_audit_delivery_deadline_total`: `in_time` / all |

Shared gauges are read once per install, as the largest value across replicas; counters are summed.

## Who hears

The organization's one contact point, `Operator`, posts Grafana's webhook to the watchdog in the
tools cluster (`gitops/apps/valxel-watchdog/tools/relay.yaml`). A NetworkPolicy lets only Grafana's
namespace reach it. Each firing alert becomes one line, `event=platform-alert alertname=<name>
severity=<severity>`; only names and severities, restricted to lowercase letters, digits and
dashes, reach the line. The `platform-alert` event alarm sends it to `operator_emails`, like every
heartbeat (docs/heartbeats.md). A resolved alert prints `platform-alert-resolved`, which no alarm
matches. On Azure, acknowledge the alarm there.

To see what fired: Grafana's Platform organization, Alerting, or
`kubectl -n valxel-watchdog logs deploy/valxel-watchdog | grep platform-alert`.

## Not yet verified on a real cluster

- That each cloud's store accepts the tool's classic histograms as the rules read them (native on
  AWS, classic buckets elsewhere).
- That a burn-rate rule fires in staging under a synthetic burn, and that the canary fires when the
  collector is scaled to zero.
- That Grafana's webhook reaches the watchdog through the mesh on each cloud, and that the event
  alarm pages.
