# The platform's audit records

The LLM gateway (docs/llm-gateway.md) records every model request before it reaches a provider:
caller, model, provider, kinds of data redacted, and every refusal with its reason, never content.
In the tools cluster those records are kept by `ss-audit-sink`, the same shared service products
run for their own audit (valxel-shared-services/ss-audit-sink).

```
llm-gateway ──SCRAM/TLS──> Kafka `audit` (namespace kafka), topic audit.v1 ──> audit-sink (valxel-audit)
                                                                               ├─> RDS `valxel_audit`: hash-chained, append-only
                                                                               └─> S3 valxel-platform-audit-<account>: Object Lock
```

- **Kafka** (`gitops/apps/valxel` (the chart)): three KRaft nodes run by Strimzi. The gateway refuses a
  request whose record Kafka doesn't acknowledge, so one node can go without stopping the agents.
  The gateway may only write `audit.v1`; the sink may only read it in its own consumer groups.
  Records stay seven days, the longest either of the sink's destinations may be down.
- **Database**: the `audit` entry of `databases` in `tofu/live/aws-tools`. The tables and their
  triggers belong to the RDS master user, used only by the sink's init container; the sink runs as
  `audit_writer`, which may only add rows, so turning the triggers off takes another credential.
- **Archive** (`tofu/modules/audit-archive`): each file is locked in `COMPLIANCE` mode for 2190 days
  (six years); the sink's pod role can write and read, never delete.

## Setting it up

1. Add `audit = { database = "valxel_audit", instance_class = "db.t4g.small" }` to `databases` in
   `tofu/live/aws-tools` and apply: it creates the database and the archive bucket.
2. Create the writer's password in Secrets Manager (docs/bootstrap.md):
   `aws secretsmanager create-secret --name valxel/valxel-platform/audit/db-writer --secret-string "{\"password\":\"$(openssl rand -hex 24)\"}"`.
3. Flux creates the rest. The gateway starts publishing once `audit-kafka` exists in its namespace.

## Questions

Connect to `valxel_audit` (as the master user, or a read-only role you grant) and use the queries in
the ss-audit-sink README: who called which model on whose behalf, every refusal, one person's
requests. `kubectl -n valxel-audit exec deploy/audit-sink -- audit-sink verify` checks the chain.

Watch `audit_sink_last_success_timestamp_seconds` per destination and the consumer lag of
`audit-sink-postgres` and `audit-sink-archive`.
