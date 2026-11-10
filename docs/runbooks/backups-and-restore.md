# Backups and restore

| What | How it is kept | Restore |
| --- | --- | --- |
| Platform RDS (Keycloak, the SDLC tool) | Automated backups, 7 days (14 in prod), point in time; prod copies to us-west-2 | below |
| Catalog Postgres (products) | Automated backups from the Composition | same, per instance |
| OpenTofu state | S3, versioned, a year of versions | restore the previous object version |
| Cluster state | Git (this repo, the catalog, the products' GitOps repos) | a new cluster reconciles from Git |
| Secrets | Secrets Manager (versioned; deleted secrets recoverable for 7 to 30 days) | `restore-secret` |
| Audit trail | S3 in the security account, object lock, 7 years | read-only by design |
| Kafka (nonprod) | not backed up: test data | recreate topics from their KafkaTopic objects |

## Restore an RDS instance to a point in time

1. `aws rds restore-db-instance-to-point-in-time --source-db-instance-identifier <name>
   --target-db-instance-identifier <name>-restored --restore-time <UTC>
   --db-subnet-group-name <cluster> --vpc-security-group-ids <the instance's group>`
2. Check the data on the restored instance (`psql` through a pod in the cluster).
3. Swap: rename the old instance `<name>-old`, rename the restored one `<name>`. The endpoint
   follows the name and OpenTofu tracks the identifier, so nothing else changes. Run a plan to
   confirm it shows no changes.
4. Delete `<name>-old` after a week.

Practise this once a quarter in nonprod, timed; the time goes in disaster-recovery.md.

## Restore a secret

`aws secretsmanager restore-secret --secret-id <name>` within the recovery window, or
`put-secret-value` with the previous version's value (`list-secret-version-ids`). External
Secrets picks it up within an hour, or annotate the ExternalSecret `force-sync=$(date +%s)`.
