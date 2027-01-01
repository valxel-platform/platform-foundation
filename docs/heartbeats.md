# Heartbeats: is each platform component running?

Products' own failures reach the SDLC tool as alarms and signals. The components that carry those
signals (Grafana, the collectors, the observer, the tool itself) are watched another way, and by one
mechanism only: **a heartbeat line in the logs, and a cloud alarm when it stops.**

```
watchdog (one pod per cluster)            the cloud's logs                 the operator
  every minute, per component:              CloudWatch Logs                  email, or a PagerDuty
  its health endpoint answers? ──line──►    Cloud Logging        ──alarm──►  service's email
  heartbeat=<name>                          Log Analytics                    integration address
                                            no line for 10 minutes
```

- **The watchdog** (`gitops/apps/valxel-watchdog`) asks each component's own health endpoint every
  minute and writes `heartbeat=<name>` for each that answers (`heartbeat-failed=<name> <why>` for one
  that doesn't, which never counts). The overlay lists the components: `tools/` for the tools
  cluster, `plane/` for every product plane.
- **The cluster's container logs** reach the cloud as every container's do: on product planes
  through OpenChoreo's observability plane (AWS) or the platform's own logging (GKE, Container
  Insights on AKS); on the AWS tools cluster through the CloudWatch observability add-on, for the
  platform's namespaces only (`log_namespaces` in `tofu/modules/environment`).
- **One alarm per component** (`tofu/modules/heartbeats-aws`, `-gcp`, `-azure`, read from the same
  overlay, so the list is kept once) fires when its line has been missing for 10 minutes and
  notifies the operator directly, never the tool: these alarms are for when the tool, or what feeds
  it, may be down. The platform's own databases in the tools account notify the same topic.

The same alarms cover the two failures a component can't report itself: the watchdog stopping, and
the cluster's logs no longer reaching the cloud. Either way every heartbeat goes missing at once,
and every alarm on the cluster fires together, which is how to tell them from one component down.

| Cluster | Component | Health endpoint |
| --- | --- | --- |
| tools | `sdlc-api`, `sdlc-watcher` | the tool's `/api/healthz` and `/api/healthz/watcher`, through its public address |
| tools | `grafana` | `/api/health` in the cluster |
| tools | `public-grafana` | `/api/health` through Grafana's public address (the gateway, the certificate, DNS) |
| tools | `agent-traces` | the agent-trace collector's health check (13133) |
| tools | `langfuse` | Langfuse's `/api/public/health` |
| plane | `product-traces`, `trace-sampler` | the product trace collector's and sampler's health checks (13133) |
| plane | `observer` | OpenChoreo's observer, through its public address |

A health endpoint says a component runs and answers, not that everything it sends arrives. Products'
metrics are watched end to end by `plane-quiet` (docs/grafana.md), and a product's own components by
the alarms and signals the tool already receives.

## Who hears

`operator_emails` in each stack (the tools stacks' tfvars; the tool passes its own
`VALXEL_OPERATOR_EMAIL` to the product planes it builds). Each address confirms the first message
(SNS on AWS). To page through PagerDuty, add the service's email integration address: no key is
kept anywhere.

## Adding a component

Add it to the overlay (a name that isn't the start of another: the alarms match the line's text)
and apply the cluster's OpenTofu: the alarm comes with it. If its health endpoint is behind a
network policy, let the `valxel-watchdog` namespace in on that port.

## Events: a line that should never appear

The same modules alarm on the opposite too: a line `event=<name>` that a job prints when something
needs a person. Only the tools cluster has any. One is `event=eval-drift-below-bar`, from the eval
drift job (the weekly CronJob `release-drift` in `valxel-rehearsal`, or `release-drift-now` started
by the `eval drift` workflow), when the running release graded below its own stored scores
(agentic-sdlc ADR 0018). The job fails too. Read its log, then open a tracker item: nothing changes
on its own. An event alarm doesn't clear itself on Azure; acknowledge it there.

The other is `event=platform-alert`: Grafana's Platform organization (the SDLC tool's SLOs, its
overdue work and the platform's metrics pipeline) posts its alerts to the watchdog, which prints
the line (docs/platform-metrics.md).

## Not yet verified on a real cluster (T-123)

- That each health endpoint answers where the overlay asks: the collectors' 13133 on their services,
  Langfuse's and the observer's paths.
- That the watchdog's lines reach each cloud's logs: OpenChoreo's log group on AWS planes
  (`/valxel/<env>/application`, made by the plane's OpenTofu; that OpenChoreo's own setup accepts a
  group that already exists), GKE's and Container Insights' defaults.
- That an alarm fires when the watchdog is scaled to zero, and clears when it's back.
- The CloudWatch add-on's Container Insights metrics, which it turns on with the logs, are billed
  per observation on the AWS tools cluster.
- An absence alert on Google Cloud watches a series that has reported once: a cluster whose
  heartbeats never arrived stays quiet until the first one does.
