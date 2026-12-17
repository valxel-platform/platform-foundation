# Temporal

Durable workflows for a plane's products: approvals that wait days for a person, steps that retry,
compensation when a later step fails. Products use it through valxel-platform/template-workflow;
their own screens drive the workflows, so there's no Temporal Web UI.

## What runs

One per product plane (`gitops/apps/temporal`, the plane's `temporal` Kustomization), so the products
of the workspace that share a plane share it, each in its own Temporal namespace.

| Piece | What |
| --- | --- |
| Server | `temporalio/server`, all four services (frontend, history, matching, worker) in one process, one pod, replaced in place. About 0.2 vCPU and 512 MiB reserved |
| Database | From the platform catalog, like MLflow's: a small PostgreSQL instance (`PostgresDatabase temporal-db`), schemas `temporal` and `temporal_visibility` (search_path), owned by `temporal_owner` |
| Sign-in | No password (VX-20). The `db` sidecar (`jobs/temporal_db.py`, in MLflow's image) keeps a 15-minute token from the pod's own identity in `/run/db/token`: RDS IAM, Cloud SQL IAM or Entra (MLflow's own `sitecustomize.py`, read from its folder into this ConfigMap). Temporal reads it for each new connection (`passwordCommand`) and recycles connections every 10 minutes |
| Search | Temporal's visibility on PostgreSQL: no Elasticsearch |
| Schema | `temporal-schema`, a Job with the same sidecar, runs `temporal-sql-tool` up to the server's version |
| Callers | Products' workers at `temporal-frontend.temporal.svc:7233`, over the mesh's mTLS |
| Metrics | Prometheus on `:9090`, for the plane's collector |

While the server restarts (an upgrade, a node drain), workers wait and timers fire late; nothing is
lost, since every workflow's state is in the database. Two copies would need Temporal's multi-role
layout, not two of this pod (Temporal's own advice).

## Security

- **The way in.** Only the plane's mesh reaches port 7233 (`namespace.yaml`): STRICT mTLS, no route,
  no Web UI. Nothing outside the plane reaches it, and a plane is one workspace's, so workspaces never
  share a Temporal.
- **Within a plane** (shortcut, `TEMPORAL_ALLOW_NO_AUTH`): Temporal checks no identity, so any
  workload in the plane's mesh could call any Temporal namespace. Before two products of different
  data classes share a plane, turn on Temporal's JWT authorizer, with a token per workflow component
  naming its namespace.
- **What's stored.** Workflow inputs and results are in the database. The template carries ids and
  decisions only (template-workflow `model.py`), never records, so no PHI is stored here.
- **Azure.** Azure Database for PostgreSQL allows only listed extensions; the plane's server must
  allow `btree_gin`, which the visibility schema creates.

## Upgrades

Temporal moves one minor version at a time, taking the latest patch of each, schema first:

1. **Renovate opens a PR** for each new version, server and admin-tools together, one minor per PR
   (`renovate.json`). CI fails a PR that skips a minor or splits the two
   (`scripts/check-temporal-upgrade.py`).
2. **Merge it for nonprod first**, as for every chart (docs/runbooks/upgrades.md). Flux replaces the
   schema Job (`force`), which updates the schema while the server waits: the server refuses a schema
   older than itself and restarts until the Job is done.
3. **Check it:** `kubectl -n temporal get job temporal-schema` complete, the `temporal` pod ready, and
   the products' workflow components connected (their logs).
4. **Then prod.**

**Roll back** by reverting the PR: the previous server runs on the new schema (Temporal supports one
minor apart); the schema itself never goes back. Before a minor upgrade in prod, the database's
automated backups and point-in-time recovery are the way back from a bad schema change.
