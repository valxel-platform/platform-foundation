# Products' telemetry

Every product component's traces and metrics leave its data plane the same way on every cloud.
Only the stores they land in differ. `gitops/apps/product-telemetry/<cloud>`, applied in nonprod and
prod by the `product-telemetry` Kustomization, chooses them by the cluster's `cloud_provider`.

```
product pods ──OTLP──▶ otel-collector (2) ──by trace id──▶ otel-sampler (2) ──▶ OpenChoreo tracing ──▶ X-Ray / Cloud Trace / App Insights
     ▲                  names each span's pod             keeps or drops       module's collector
     └── /metrics ◀── otel-metrics (one per node) ──▶ CloudWatch EMF / Managed Prometheus / Azure Monitor
```

## What sends here

The component types (agentic-sdlc, `platform/openchoreo/component-types.yaml`, applied to the control
plane by the tools cluster's `openchoreo-platform-types` Kustomization) give every container:

- `OTEL_EXPORTER_OTLP_ENDPOINT=http://otel-collector.observability.svc.cluster.local:4318`. This also
  sets Spring's `MANAGEMENT_OPENTELEMETRY_TRACING_EXPORT_OTLP_ENDPOINT` and template-web's
  `OTEL_COLLECTOR_URL`, which forwards the browser's spans.
- `OTEL_SERVICE_NAME`, the component, and `OTEL_RESOURCE_ATTRIBUTES` with `service.version` (the
  image it runs), `deployment.environment.name`, `valxel.product` and `valxel.data_class`.
- On long-running pods, `prometheus.io/scrape`, `port` and `path` annotations. The port is always
  8081, the management port; the Valxel SDLC sets the path from repos.yaml `openchoreo.metrics`.

Products can't point their telemetry elsewhere: the type sets it, not their configuration.

## Traces

- **`otel-collector`** names each span's pod and OpenChoreo's labels (project, component,
  environment and their UIDs, the repo's role). It reads them here because the store's collector
  further on only sees this namespace's pods. It then sends all of a trace's spans to one sampler
  pod, chosen by trace id.
- **`otel-sampler`** decides once per whole trace. It keeps:
  - every trace with an error;
  - every agent's trace (a span with `gen_ai.operation.name`);
  - every trace slower than 2 seconds;
  - `${trace_sample_percent:=10}`% of the rest.

  Before anything leaves, spans lose content: prompts, completions, and tool arguments and output.
  Agent content goes to MLflow or Langfuse through its own exporter, later; no cloud trace store
  ever gets it.
- **OpenChoreo's tracing module** writes what the sampler keeps to the cloud's store, and its
  adapter serves it to OpenChoreo's views. Its own sampling is off
  (`tracingCollectorCustomizations.tailSampling.enabled: false`), so it doesn't drop parts of the
  traces the sampler kept.

One W3C trace id runs from the browser to the agents, and every store keeps it. X-Ray writes it
as `1-<first 8>-<other 24>`.

## Metrics

`otel-metrics` runs one pod per node and scrapes that node's annotated pods every 30 seconds.
Each series carries `project`, `environment`, `component`, `role`, `namespace` and `pod`.

| Cloud | Store | Identity |
| --- | --- | --- |
| AWS | CloudWatch, as EMF to `/valxel/<env>/app-metrics` (30 days), metrics in `Valxel/Apps` with dimensions project, environment, component | Pod Identity: the cluster module's `product-metrics` role, CloudWatch Logs on those groups only |
| Google Cloud | Managed Service for Prometheus | Workload Identity as `${telemetry_identity}`, with `roles/monitoring.metricWriter` |
| Azure | Azure Monitor workspace, by remote write to `${metrics_remote_write_url}` | Workload Identity as `${telemetry_identity}`, with Monitoring Metrics Publisher on the data collection rule |

On AWS only project, environment and component are dimensions. A series' other labels (route,
status, method) stay in the EMF record, queryable in Logs Insights, so they don't multiply billed
metrics.

## The mesh

Products run in Istio ambient with STRICT mTLS and deny by default: OpenChoreo renders it into each
environment's namespace from the platform's `valxel` project type (agentic-sdlc
`platform/openchoreo/project-type.yaml`, applied with the component types by
`openchoreo-platform-types`). This namespace is in the mesh, and products allow it to reach one port: 8081, the
management port. Every template serves its metrics there, the Java ones at Spring's
`/actuator/prometheus` and the Python ones at `/metrics`, so nothing else is opened.

Who may call whom is each product's own: its security repo's `security.yaml` declares the calls,
and the Valxel SDLC sets them as each component's `allowedCallers`. OpenChoreo renders the rules
with the component's next release. Nothing in this repo carries a product's rules.

Products' outbound OTLP needs no rule. The component types' network policies already allow egress
to this namespace (`valxel.io/plane: observability`).

## Checking it

- The collectors' own health: `kubectl -n observability get pods`. Each pod serves
  `:13133`.
- Traces arriving: a product request's `traceresponse` header gives its trace id. Open it in the
  cloud's trace view; X-Ray needs the `1-…` form.
- Metrics arriving: on AWS, `aws cloudwatch list-metrics --namespace Valxel/Apps`.
- Collector configs are checked with `otelcol-contrib validate` before a change; see the PR that
  added them.
