# Staging runs (internal)

Internal: this describes Valxel's own hosted planes. Every release of the SDLC tool proves itself on
the staging plane of its installation's cloud before production rehearses it. Staging exists to show
that the tool installs as production installs it, and connects to a customer's non-production and
production accounts and works there, its scripts included. It runs only when a release is proposed,
not on every merge: the release pipeline (`.github/workflows/rehearsal.yml`, runbooks/upgrades.md
"The release pipeline") brings it up, Flux there installs the candidate from `release/valxel-images`
(`gitops/clusters/staging/<cloud>`: the tools clusters' own layout), the checks run, and the pipeline
brings it down. A person can still bring a plane up and down by hand (below).

The design, with diagrams and costs: the "Valxel cloud sandboxes and staging: architecture" doc.

## Keeping the accounts out of public view

This repository is public. Account, project and subscription IDs, role ARNs and identity provider
names are never committed: they live in the git-ignored `terraform.tfvars` files (and your password
manager), and the workflows read them from Actions secrets, which are masked in the public run
logs. They aren't credentials (the clouds trust GitHub's token only from this repository's branch
or environment), but there's no need to publish them.

## What stays and what doesn't

Each cloud has three kinds of account: **staging** (the tool), and two **sandbox** accounts standing
in for a customer workspace's shared non-production and production accounts. Between runs:

| | Stays | Goes (lifecycle `teardown`) |
|---|---|---|
| Staging plane (`tofu/live/<cloud>-staging`) | Network, database (stopped), keys and the imported GitHub App keys, archives (one-day retention), identities, DNS; on Azure also the egress address; on AWS the account baseline and its NAT gateway | The cluster and its nodes, the file share (on AWS the EFS file system); on Azure the NAT gateway and the private endpoints (Key Vaults, archives, files), each billed by the hour |
| Sandbox (`tofu/live/<cloud>-sandbox`, applied once by hand) | GitHub's trust, the nightly checks' test resources, the billing export | Nothing: nothing in it runs |

Keeping the database (stopped) means its logins and the secrets that hold them carry over, and each
run installs the release over the last one's data, as production will.

### Lifecycle: teardown or idle

Who installs staging picks what `down` leaves, with `LIFECYCLE` (the `STAGING_LIFECYCLE` repository
variable for the workflows):

| | `teardown` (the default) | `idle` |
|---|---|---|
| After a run | The cluster and file share are destroyed; the database is stopped | The cluster stays with no nodes (Azure: stopped); the database is stopped |
| Ready for the next run in | About 20 to 30 minutes | A few minutes |
| What a run also proves | The tool installs on a new cluster | The release upgrades a running install in place |

The database is stopped in both. Azure PostgreSQL starts itself again after seven days stopped;
`staging-sweep.yml` stops it again every night.

## Bringing a plane up and down

```sh
LIFECYCLE=teardown scripts/staging.sh gcp up       # or azure
scripts/staging.sh gcp status
scripts/staging.sh gcp down
```

The script starts the database before any `tofu apply` and stops it after, so OpenTofu only ever
sees it running. From GitHub: the `staging` workflow (Actions, Run workflow: cloud, up or down), in
the protected `staging` environment.

`staging-sweep.yml` runs every night: each plane goes back `down` (a run that failed before its
own `down`, or a plane left up by hand, doesn't stay up overnight), and `enforce` stops a database
that started itself, even when `down` failed. On Azure, when the stack's state can't be read (its
`STAGING_AZURE_BACKEND` isn't set), `enforce` finds the plane's servers by their
`valxel:managed-by` tag. Watch this workflow: it is what keeps a staging bill to its storage.

## GitHub's access: OIDC, no keys

The workflows sign in with GitHub's OIDC token, never a stored key:

1. GitHub signs a short-lived token for the job, naming its repository, branch or environment and
   workflow.
2. The cloud's token service checks GitHub's signature and the trust in `tofu/live/<cloud>-sandbox`.
3. It returns an hour's credentials for one identity.

| Identity | Trusted subject | May |
|---|---|---|
| `release` | `repo:valxel-platform@<org id>/platform-foundation@<repo id>:environment:staging` | Owner of the staging project or subscription (it applies the staging stack); Editor or Contributor on the sandbox accounts |
| `nightly` | `repo:valxel-platform@<org id>/agentic-sdlc@<repo id>:ref:refs/heads/main` | The test resources in the sandbox non-production account, read its inventory and costs |

valxel-platform uses GitHub's immutable subject claims, so each subject carries the organization's
and repository's numeric IDs; a renamed or re-created repository can't take over the trust. The
sandbox stacks build the subjects from `github_owner_id` and `repository_ids` (the bootstrap scripts
look them up). An organization with plain subjects sets `github_subject_ids = false`.

On Google Cloud the pool's provider also pins the organization and the two repositories by numeric
ID, so a renamed or re-created repository doesn't inherit the trust. On Azure each identity is a
managed identity with one federated credential per subject.

## Setting it up, once

1. Create the accounts (the architecture doc's setup list): on Google Cloud a `valxel-sandbox`
   folder with the staging and two sandbox projects; on Azure a `valxel-sandbox` management group
   with three subscriptions; a budget alert on each.
   Steps 2 to 4 are one script per cloud, from your laptop. Each checks your sign-ins, writes the
   settings files, applies its stacks (showing each plan and asking first) and saves the Actions
   secrets; `--help` for the options:
   - Google Cloud, once the three projects exist: `scripts/bootstrap-gcp-sandbox.sh --suffix <suffix>`
     (it also makes the state bucket)
   - Azure, once the three subscriptions exist: `scripts/bootstrap-azure-sandbox.sh --budget-email <address>`
     (it also makes the management group, the admin group, the budgets and the state storage, and
     registers the resource providers)
   - AWS, once `tofu/live/aws-org` has made the sandbox OU's accounts:
     `scripts/bootstrap-aws-sandbox.sh --budget-email <address> [--sso-user <name>]` (staging's
     first apply, left down, in the staging account; the nightly checks' role and resources; the
     release role's reach into the sandbox accounts; the budget; Identity Center access)
2. Apply each sandbox stack by hand, with Owner on its accounts:
   `tofu/live/gcp-sandbox`, `tofu/live/azure-sandbox` (copy `terraform.tfvars.example`).
3. Apply each staging stack by hand the first time (docs/gcp-staging.md, docs/azure-staging.md):
   import the GitHub App keys, make the database logins.
4. Save what both sandbox stacks print as **Actions secrets**, not variables: this repository and
   agentic-sdlc are public, and so are their run logs, where a variable's value shows and a
   secret's is masked. `tofu output -json agentic_sdlc_secrets` for agentic-sdlc and
   `tofu output -json platform_foundation_secrets` for this repository, e.g.
   `gh secret set GCP_WIF_PROVIDER -R valxel-platform/platform-foundation -b <value>`. Only
   `STAGING_LIFECYCLE` (teardown or idle) is a variable.
5. In this repository, make the `staging` environment (deployment branches: `main` only; a required
   reviewer if runs should wait for one) and its secrets `STAGING_<CLOUD>_TFVARS` and
   `STAGING_<CLOUD>_BACKEND` for gcp, azure and aws (AWS's without the `assume_role` lines, which
   are for a laptop in the management account).

## Not done yet

- **The first Flux install on each plane.** `tofu/live/<cloud>-staging` now installs Flux on the
  release branch (tofu/modules/flux on Google Cloud and Azure, tofu/modules/environment on AWS); the
  hand installs in docs/gcp-staging.md and docs/azure-staging.md are what its layout replaces, and a
  plane's first run will show what the staging installation's `chart_values` still lack.
- **The run's checks after gate 1 and 4**: connecting the sandbox accounts, building their shared
  clusters, the pilot product end to end, the dedicated `phi` case, recording the result against
  the release's digests for the promotion pull request, and removing the sandbox clusters.
- **Estate Mapper's corpus** joins the staging corpus run once its image is pinned in `releases.yaml`.
