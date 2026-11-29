# How long each signal is kept

Defaults follow common practice for a regulated SaaS platform (PCI DSS, HIPAA, SOC 2). Each one can be
changed where the table says. A product's clusters are its own, so a product that needs longer (for
example, a payments product keeping app logs a year) sets it in its own clusters' values.

| Signal | Default | Why | Where to change it |
| --- | --- | --- | --- |
| App logs | 90 days | PCI DSS 10.5.1: the last 3 months of logs immediately available. Most incidents are found within that window | AWS: cluster-vars `retention_app_logs_days` (CloudWatch's allowed values only: 30, 60, 90, 120, 150, 180, 365…). GCP: `log_retention_days` (tofu/modules/gcp). Azure: `log_retention_days` (tofu/modules/azure) |
| Kubernetes events | 30 days | Short-lived operational detail | AWS: cluster-vars `retention_k8s_events_days` |
| Cluster control-plane logs (EKS) | 90 days | As app logs | `log_retention_days` (tofu/modules/cluster) |
| OpenChoreo's platform metrics (its console) | 30 days | Recent operation only; product metrics are kept longer below | AWS: cluster-vars `retention_platform_metrics_days` |
| Product app and HTTP metrics | Set by the cloud: 15 months on CloudWatch | A year-on-year comparison needs 13 months; every cloud keeps at least that | Fixed by the provider |
| Product traces | Set by the cloud: 30 days on X-Ray and Cloud Trace; on AWS, Transaction Search's `aws/spans` log group 30 days; on Azure, the Log Analytics workspace's (90 days) | Traces explain recent requests; 30 days covers an incident and its follow-up | X-Ray and Cloud Trace: fixed. AWS spans: `span_retention_days` in account-baseline. Azure: `log_retention_days` |
| Error events (GlitchTip) | 90 days | As app logs | platform-resources `observability/glitchtip/render.py --retention-days` |
| Agent traces (Langfuse, tools cluster) | 90 days real work, 30 days trials | They can hold prompts and outputs; long enough to investigate a feature after it ships | cluster-vars `retention_langfuse_days`, `retention_langfuse_test_days` (the nightly `langfuse-retention` job, gitops/apps/agent-observability) |
| Agent traces (MLflow, product planes) | 90 days | As Langfuse's real work | cluster-vars `retention_mlflow_days` (the nightly `mlflow-retention` job, gitops/apps/mlflow: every product's MLflow on the plane) |
| Audit trail (sink archive, tool checkpoints) | 6 years, locked (Object Lock) | HIPAA keeps compliance documentation 6 years | `AUDIT_SINK_ARCHIVE_RETENTION_DAYS` and `retention_days` in tofu/modules/audit-archive, together |
| CloudTrail | 7 years, locked | As the audit trail, with a margin | `trail_retention_days` (tofu/modules/account-baseline) |

Shortening a window deletes what falls outside it. Lengthening it costs storage: CloudWatch Logs and
Cloud Logging charge per GB stored beyond their free periods, Log Analytics beyond 31 days.

## Notes

- **Langfuse.** Self-hosted Langfuse keeps traces until something deletes them, and its own per-project
  retention is an Enterprise feature. So a nightly job (`langfuse-retention`) deletes traces older
  than each project's window through Langfuse's API, a month at a time, and stops after three empty
  months. Deleting a trace removes its observations and scores; datasets and people's labels stay.
  Langfuse deletes asynchronously, usually within 15 minutes, and the next night's run picks up
  anything still listed. Check it with `kubectl -n agent-observability logs job/<latest>`: one JSON
  line per project.
