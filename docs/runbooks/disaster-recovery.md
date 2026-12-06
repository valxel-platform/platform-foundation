# Disaster recovery

Targets: production can be running again in **another region within 4 hours, losing at most
15 minutes of data** (RPO from RDS backup replication). Non-production and tools are rebuilt
from code; their data is not worth a faster target.

## A cluster is lost (same region)

Nothing on a cluster is the only copy of anything: state is in RDS, Secrets Manager and Git.

1. `tofu apply` the stack: the plan recreates the cluster and Flux.
2. Flux reconciles everything in order (`flux get kustomizations`); about 30 minutes.
3. Re-run `scripts/register-plane.sh` for the rebuilt side (new agent CAs, or a new control
   plane CA), merge, and the planes reconnect.
4. OpenChoreo redeploys each product's last released version from its GitOps repo.

## The region is lost (prod)

1. Have the tool build the workspace's production plane again in us-west-2
   (`tofu/stacks/product-plane-aws` with `region = "us-west-2"`, a new VPC CIDR and the same domain;
   a new state key, so the lost region's state stays as it was).
2. Restore Keycloak's database from the replicated backup into the new VPC
   (`restore-db-instance-to-point-in-time --source-db-instance-automated-backups-arn ...`),
   then import it into the new stack's state.
3. Apply. Flux builds the platform; register the planes with the control plane in tools
   (which is in us-east-1: if that is down too, rebuild tools first, the same way).
4. Catalog Postgres for products: restore each from its replicated backup; the SDLC tool lists
   them (inventory) with their owners.
5. Point DNS at the new gateways (external-dns does this once the routes exist).

Rehearse yearly, in a copy of nonprod; write the time each step took here.

## The tools account is lost

Products keep running: the planes keep serving what they last deployed when the control
plane is away. Rebuild tools (step 3 of bootstrap.md), restore the SDLC tool's database, and
re-register the planes. No releases or repairs happen until then.

## An account is compromised

Break-glass is the management account's root user (hardware MFA, in the safe). From the management
account, attach a deny-all SCP to the account, revoke its Identity Center sessions, rotate every
secret under `valxel/<cluster>/`, and rebuild the cluster from Git rather than cleaning it.
The organization trail in the security account cannot be altered from the compromised account.
