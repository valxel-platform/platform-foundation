# Agent observability: traces of the SDLC tool's agents

The SDLC tool records every agent session (a coder's Claude Code session, a critic's single call,
a Codex review) as an OpenTelemetry trace: one span for the session, tagged with the feature,
product, phase, role, task and attempt, with the session's own model requests, tool calls and
subagents nested under it (valxel-platform/agentic-sdlc, `valxel_sdlc/telemetry.py`). This stack
receives those traces, keeps them where they belong and lets people look into them, label them
and turn them into eval datasets.

```
SDLC tool + its sessions ──OTLP/HTTP──▶ otel-collector (agent-observability)
                                          ├─ traces, structure only ─▶ X-Ray (OTLP endpoint, SigV4)
                                          ├─ traces, content by class ─▶ Langfuse (langfuse.tools.valxel.com)
                                          │                                 project valxel: real work
                                          │                                 project valxel-test: trials
                                          ├─ events, structure only ─▶ CloudWatch Logs /valxel/valxel-platform/agent-events
                                          └─ metrics ─▶ dropped (the tool's usage ledger counts tokens and cost)
```

| Piece | Where | Why |
| --- | --- | --- |
| OTel collector (contrib, 2 replicas) | `gitops/apps/agent-observability/base/collector.yaml` (+ `<cloud>/`) | One endpoint for the tool; routing and content rules in one place |
| Langfuse 4 (web x2, worker) | `gitops/apps/agent-observability/base/langfuse.yaml` (+ `<cloud>/`), chart 2.2.4 | Session views, people's labels, datasets, experiments, judge-versus-people agreement. MIT, self-hosted, no vendor sees the data |
| Langfuse's Postgres | tools RDS (`databases.langfuse`) | Projects, users, datasets, scores: managed, backed up like the tool's |
| Langfuse's blobs | S3 `valxel-platform-langfuse-<account>` (`tofu/modules/trace-store`) | Raw events, media, exports; KMS, TLS only, expire after 30 days |
| Langfuse's traces | ClickHouse on the cluster, ClickHouse's own operator | What Langfuse needs; one node in tools (see below) |
| Langfuse's cache and queue | Valkey (bundled) | Rebuilt on restart; nothing to back up |
| Structure for every lane | X-Ray and CloudWatch Logs | Managed, like the product clusters' traces (docs/strategy.md) |

## Two projects: real work and trials

One Langfuse serves the tool, with two projects (agentic-sdlc ADR 0011):

| Project | Holds |
| --- | --- |
| `valxel` | Real work: every feature's agent sessions, canary features included (tagged with their config version), and people's labels |
| `valxel-test` | Trials: eval replays of a config change, the platform staging cluster before an upgrade, dev installs; and the eval runs' datasets and scores |

Every span carries `deployment.environment.name`. The tool sets `production` (its settings,
`VALXEL_TRACE_ENVIRONMENT`); `valxel eval` and the config-PR eval runner set `test`. The collector's
`routing/langfuse` sends only `test` to `valxel-test`, with that project's keys; anything else,
including a span with no value, goes to `valxel`. A trial can be misfiled into real work and
cleaned up; real work is never lost into the test project.

Products' own agents, once a product ships one, get a Langfuse beside each environment's
observability plane instead (non-production, production, and PHI and payments production apart).

## What may hold content

The tool decides first: `config/telemetry.yaml` in agentic-sdlc sets, per data class, `none`
(tool names, timings, tokens, cost, outcome), `tool_details` (plus tool arguments) or `full` (plus
prompts and tool output). It ships with `none` for every class, and PHI and payments can go above
`none` only with `content_store_baa: true`.

The collector is the second line and fails closed:
- **X-Ray and CloudWatch Logs** never get content: the collector deletes prompt, completion and
  tool argument and output attributes and drops the content events, for every lane.
- **Langfuse** gets content only for spans whose `valxel.data_class` is `general`; for any other
  class, or none, the same rules apply as for X-Ray.

Turn content on for general lanes only once Langfuse is approved as a store for it: set
`content.general` in the tool's `config/telemetry.yaml`. For PHI or payments, the store must be
covered by your AWS BAA (it runs in your account, on your RDS, S3 and EBS) and the tool needs
`content_store_baa: true`.

## Retention

| Data | Kept |
| --- | --- |
| Spans in X-Ray | X-Ray's own retention (30 days); Transaction Search spans in CloudWatch Logs `aws/spans` per that log group's retention |
| Agent events | 400 days (`structure_days`) |
| Langfuse's raw events and media in S3 | 30 days (`content_days`) |
| Langfuse traces (with their observations and scores) | `valxel` 90 days, `valxel-test` 30: the nightly `langfuse-retention` CronJob deletes older ones through Langfuse's API (cluster-vars `retention_langfuse_days`, `retention_langfuse_test_days`; Langfuse's minimum is 3) |
| Datasets, scores, people's labels | Kept (Postgres): curated, redacted cases are what evals are built from |

## Set it up (tools account, after step 3 of docs/bootstrap.md)

1. Add `langfuse` to `databases` in `tofu/live/aws-tools/terraform.tfvars` (see the example) and apply.
   The apply also creates the bucket, the log group and the two Pod Identity roles.
2. Turn on X-Ray's Transaction Search once, so X-Ray takes OTLP spans (AWS's console: X-Ray >
   Settings > Transaction Search, or `aws xray update-trace-segment-destination --destination
   CloudWatchLogs` after the CloudWatch Logs resource policy AWS documents for it).
3. Store Langfuse's secret in Secrets Manager:

   | Secret | Content |
   | --- | --- |
   | `valxel/valxel-platform/langfuse/env` | JSON: `salt` (`openssl rand -base64 32`), `encryption_key` (`openssl rand -hex 32`), `nextauth_secret`, `clickhouse_password`, `redis_password`, `public_key` (`pk-lf-...`), `secret_key` (`sk-lf-...`), `test_public_key`, `test_secret_key`, `admin_email`, `admin_password` |

   Langfuse creates the organization `valxel`, the project `valxel` with these API keys and the
   first admin when it starts; the collector sends real work with the same keys. Sign-ups are off:
   invite people from Langfuse's settings. (SSO through Thunder is a follow-up.)

   Then create the test project, which headless initialization can't: in Langfuse, Settings >
   Projects > New project, name `valxel-test`, then API keys > Create. Put them in the same secret
   as `test_public_key` and `test_secret_key`, and set the project's data retention shorter than
   `valxel`'s if your edition has it (14 days is plenty for trials). The collector and the tool's
   eval runs read these keys, so add them before Flux applies a change that uses them: until they
   exist, the ExternalSecrets for the collector and the tool can't render.
4. Flux applies `agent-observability` after the controllers. The tool already points at the
   collector (`VALXEL_OTEL_ENDPOINT`) and links each session to
   `https://langfuse.tools.valxel.com/project/valxel/traces/<trace id>` (`VALXEL_TRACE_URL`).

Check it: run a feature in a sandbox product, open it in the tool, and follow a coder session's
"Open trace" link. The span tree should show the session, its model requests and tool calls; in
X-Ray the same trace has no prompt or tool content.

## On Google Cloud and Azure

Every tools cluster runs this collector and Langfuse (`gitops/apps/agent-observability/<cloud>`);
only where things are stored differs. The rules stay the same: the cloud's store gets structure only.

| | AWS | Google Cloud | Azure |
| --- | --- | --- | --- |
| Structure-only traces and events | X-Ray, CloudWatch Logs | Cloud Trace, Cloud Logging (`<plane>-otel`: `roles/cloudtrace.agent`, `roles/logging.logWriter`) | the plane's Application Insights, `<plane>-agents` |
| Langfuse's Postgres | RDS (`databases.langfuse`) | the plane's Cloud SQL, database and login `langfuse` | the plane's PostgreSQL server, database and login `langfuse` |
| Langfuse's files | S3 (`tofu/modules/trace-store`) | Cloud Storage, `<plane>-langfuse-<number>`, through Langfuse's GCS support as `<plane>-langfuse` (no keys) | the chart's in-cluster store (SeaweedFS on a managed disk); its key is generated in the cluster. Langfuse reads Azure Blob only with an account key |
| ClickHouse's disks | gp3 | standard-rwo | managed-csi-premium |

On Google Cloud and Azure, make the `langfuse` login and put its password in the store as
`langfuse/database` (docs/tools-clusters.md) before the first sync.

## Evals of config changes

The tool also replays past documents under a proposed config before it merges: a pull request to
`valxel-platform/sdlc-config` gets a `valxel / evals` status from the tool (agentic-sdlc README,
"Evals of the tool's own agents"). For that, the GitHub App must be installed on `sdlc-config` with
commit statuses (write) and contents (read), and send it `pull_request` events. Each run writes one
dataset per phase to Langfuse (`valxel/<phase>`), with the run's traces and scores, using the
project keys above (`sdlc-langfuse`). Make `valxel / evals` a required check on `sdlc-config`'s
default branch.

## Sizing and backups

One ClickHouse node and one Keeper node (100 GiB and 20 GiB, gp3, encrypted) is enough for the
tool's own sessions. Move to three Keeper nodes and two ClickHouse replicas when Langfuse also
holds the products' agents' traces or its loss would hurt: a lost node loses traces newer than the
last backup, while datasets and scores are in RDS. Until then, back ClickHouse up with EBS
snapshots of its volumes (AWS Backup, like the RDS plan) and accept losing recent traces.

Rough monthly cost in us-east-1: an RDS t4g.small (~$25), ClickHouse and Langfuse on Karpenter
nodes (~2 vCPU, 8 GiB: ~$60), EBS (~$10), and X-Ray and CloudWatch Logs by use.
