# Clouds and environments

Valxel runs the same environments on AWS, Google Cloud and Azure. This is the map: which stack
makes what, on each cloud, and how production stays locked until it's meant to run.

## The environments

| Environment | What it is | AWS | Google Cloud | Azure |
|---|---|---|---|---|
| **Organization** | Groups, guardrails, audit logs, budgets; applied by hand | `tofu/live/aws-org` + `aws-security` ([bootstrap.md](bootstrap.md)) | `tofu/live/gcp-org` ([bootstrap-gcp.md](bootstrap-gcp.md)) | `tofu/live/azure-org` ([bootstrap-azure.md](bootstrap-azure.md)) |
| **Staging** | The tool, where a release proves itself; up only for a release run | `tofu/live/aws-staging` | `tofu/live/gcp-staging` | `tofu/live/azure-staging` |
| **Sandbox** | A stand-in customer (non-production and production accounts); GitHub's trust; the nightly checks | `tofu/live/aws-sandbox` | `tofu/live/gcp-sandbox` | `tofu/live/azure-sandbox` |
| **Production tool** | The SDLC tool customers use; **locked**. Flux syncs `gitops/clusters/tools/<cloud>` ([tools-clusters.md](tools-clusters.md)) | `tofu/live/aws-tools` | `tofu/live/gcp-tools` | `tofu/live/azure-tools` |
| **Workspaces' planes** | A workspace's non-production and production clusters, built by the SDLC tool at the product gate in the account the workspace connected (Valxel's own products: a workspace like any customer's, in its own accounts) | `tofu/stacks/product-plane-aws` | `tofu/stacks/product-plane-gcp` | `tofu/stacks/product-plane-azure` |

Each cloud's accounts, by place in its hierarchy. Nothing else (design D16): products, Valxel's
own included, run in their workspace's own accounts, connected to the tool like any customer's.

| | AWS (OU) | Google Cloud (folder) | Azure (management group) |
|---|---|---|---|
| security | security account | `valxel-security-*` | `valxel-security` |
| platform | tools account | `valxel-tools-*` | `valxel-tools` |
| sandbox | staging, sandbox-nonprod, sandbox-prod | `valxel-staging-*`, `valxel-sandbox-{nonprod,prod}-*` | `valxel-staging`, `valxel-sandbox-{nonprod,prod}` |

## One-command setup, per cloud

| | AWS | Google Cloud | Azure |
|---|---|---|---|
| Organization | `scripts/bootstrap-org.sh` | `scripts/bootstrap-gcp-org.sh --suffix S` | `scripts/bootstrap-azure-org.sh --budget-email E` |
| Staging and sandbox | `scripts/bootstrap-aws-sandbox.sh --budget-email E` | `scripts/bootstrap-gcp-sandbox.sh --suffix S` | `scripts/bootstrap-azure-sandbox.sh --budget-email E` |

Each checks your sign-ins, writes the git-ignored settings files, shows each plan and asks before
applying, and saves its outputs as Actions secrets.

## Who may do what (GitHub's identities)

| Identity | Trusted from | May touch |
|---|---|---|
| `nightly` | agentic-sdlc's `main` | The sandbox non-production account's test resources |
| `release` | platform-foundation's `staging` environment | Staging (owner) and the sandbox accounts; **nothing in production** |
| `production` (AWS: the tools account's `valxel-foundation-apply`) | platform-foundation's `aws-tools`, `gcp-tools`, `azure-tools` environments | That cloud's production tool only |

Every subject carries GitHub's immutable organization and repository IDs (docs/staging-runs.md).

### Only `main` gets a token (fix 1)

GitHub's default subject for an environment run names the environment, not the branch
(`repo:...:environment:staging`). So an environment that let any branch deploy would let a feature
branch act as `release` or `production`. Three layers keep it to `main`:

1. **The environments' settings** (`scripts/github-settings.sh environments <reviewer>`): every
   environment a workflow runs in deploys from `main` only; `aws-tools`, `gcp-tools` and `azure-tools`
   also need a reviewer. With one reviewer, leave `PREVENT_SELF_REVIEW` off: the person who
   merged must be able to approve their own run.
2. **The branch in the subject** (decision D1): platform-foundation's subject template is
   `["repo", "context", "ref"]`, so subjects read `repo:...:environment:staging:ref:refs/heads/main`.
   Google Cloud's pool also requires `assertion.ref == 'refs/heads/main'`, whatever the subject.
3. **CI checks the settings**: `production-lock` runs `check-production-lock.py --settings` and fails
   when an environment lets another branch deploy or a production one has no reviewer.

Switching the subject format, without breaking a run:

1. Apply the stacks with `github_subject_ref = "both"` (the default): every trust accepts the old
   and the new subject. `gcp-sandbox`, `azure-sandbox`, `gcp-org`, `azure-org`; AWS
   (`aws-tools` and `aws-staging`, which pass it to the account baseline).
2. `scripts/github-settings.sh subject ref`, then run a staging run and check its subject (the
   staging workflow prints it). To undo: `scripts/github-settings.sh subject default`.
3. Set `github_subject_ref = "ref"` and apply again, so the old subjects are no longer trusted.

## The production lock

Nothing reaches a cloud's production tool until that cloud's repository variable is on:

| Cloud | Variable | Stack | GitHub environment |
|---|---|---|---|
| AWS | `AWS_TOOLS_CI` | `tofu/live/aws-tools` | `tools` |
| Google Cloud | `GCP_TOOLS_CI` | `tofu/live/gcp-tools` | `gcp-tools` |
| Azure | `AZURE_TOOLS_CI` | `tofu/live/azure-tools` | `azure-tools` |

While a cloud is locked:

- `apply.yml`'s job for its production stack is skipped;
- `ci.yml`'s `production-lock` check (`scripts/check-production-lock.py`) fails:
  - any workflow job that could apply a production stack, or run in a production environment,
    without requiring that variable;
  - any use of a production identity outside its job;
  - a pull request that changes what the tools cluster on the cloud it runs on (`CLOUD_PROVIDER`)
    syncs, since merging it is what deploys: the pinned releases and planes every cloud shares
    (`gitops/clusters/tools/`) and that cloud's folder (`tools/aws/`, `tools/gcp/`, `tools/azure/`).
    Another cloud's folder can change while that cloud is locked: it reaches nothing until that
    cloud's tools cluster is applied, which its own lock holds back;
- the staging and sandbox identities can't reach production at all.

### Unlocking a cloud

Only after a release has passed that cloud's staging run:

1. Apply the production stack once by hand (key import, first logins: the cloud's staging doc).
2. In platform-foundation, make the environment (`aws-tools`, `gcp-tools` or `azure-tools`) with
   `scripts/github-settings.sh environments <reviewer>` (deployment from `main` only, a required
   reviewer), and its secrets (`TFVARS_<STACK>`, `BACKEND_HCL_<STACK>`).
3. Set the variable to `on`. From then on each change applies after the reviewer approves, and
   release pins go through the rehearsal.

To lock it again, set the variable to anything else.
