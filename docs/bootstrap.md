# Bootstrap

From an empty AWS account to a product deployed in development. Each step is run once, from your
laptop; after step 6, changes go through pull requests.

This builds the AWS foundation the SDLC tool and its products run on. Google Cloud's organization:
[bootstrap-gcp.md](bootstrap-gcp.md); Azure's: [bootstrap-azure.md](bootstrap-azure.md); all three
side by side, and the production lock: [clouds.md](clouds.md). Self-hosting? Follow it as it
is with your own names and emails: nothing here is specific to Valxel but the examples.

## Before you start

**An AWS account to be the management account.** A new account is best: it holds the organization
and billing and runs nothing else. If your company already has an AWS organization, use its
management account (the script below checks).

**Lock down its root user.** Sign in as root once, turn on MFA (**Security credentials**, **Assign
MFA**), and don't create access keys for it. If you already have, use them for this step only and
delete them after.

**A way for the CLI to sign in to it**, one of:

- **IAM Identity Center (recommended).** In the console, in us-east-1: **IAM Identity Center**,
  **Enable** (this also creates the organization). Create your user, a permission set
  `AdministratorAccess`, and assign both to this account. Then:
  ```bash
  aws configure sso          # start URL from Identity Center's settings; region us-east-1;
                             # pick this account and AdministratorAccess; name the profile, e.g. management
  ```
- **An IAM user's access keys.** An IAM user with the `AdministratorAccess` policy, then
  `aws configure --profile management`. Delete the keys once CI takes over (step 6).

**Tools:** the AWS CLI v2, OpenTofu 1.10 or later, `jq`, `git` and (from step 3) `kubectl`. On a Mac:
`brew install awscli opentofu jq git kubectl`. On Windows, use WSL.

**Root emails, one per account,** that no AWS account uses or has used: AWS never reuses a closed
account's email. One mailbox with `+` aliases works (`you+aws-security@example.com`).

## 1. The organization (`aws-org`)

```bash
export AWS_PROFILE=management                      # your management account's profile
aws sts get-caller-identity                        # the account you expect
git clone https://github.com/valxel-platform/platform-foundation && cd platform-foundation

scripts/bootstrap-org.sh                           # first run: writes terraform.tfvars and stops
$EDITOR tofu/live/aws-org/terraform.tfvars             # names and root emails
scripts/bootstrap-org.sh                           # checks, adopts what exists, writes a plan

tofu -chdir=tofu/live/aws-org show plan.bin            # read it
tofu -chdir=tofu/live/aws-org apply plan.bin
tofu -chdir=tofu/live/aws-org output account_ids
```

`scripts/bootstrap-org.sh` applies nothing. It:

- checks you're signed in to the management account (or a new account that will become it), and
  warns about root keys;
- makes the state bucket and `backend.hcl` (`scripts/bootstrap-state.sh`);
- checks `terraform.tfvars`: no example addresses left, no address of a closed account in this
  organization, no address used twice;
- adopts what already exists instead of creating it again: an organization the console made, and
  any account in `terraform.tfvars` that already exists (matched by email);
- forgets, never closes, what the organization no longer holds (design D16): an earlier version's
  `nonprod` and `prod` OUs, and any account no longer in `terraform.tfvars`. An account listed under
  a new key with its email unchanged (the old `nonprod` as `sandbox-nonprod`) is moved in the state,
  not made again, and moves to the `sandbox` OU;
- writes `plan.bin` and stops if it would remove or replace anything, or switch off a trusted
  service the organization uses.

The apply creates the OUs (`security`, `platform` and `sandbox`), the accounts in
`terraform.tfvars`, the guardrail SCP on every OU but `security`, the tag policy, and hands
GuardDuty and Security Hub to the security account. An organization the console made keeps what
the console turned on: resource control policies, and the trusted services `account-access`,
`account`, `notifications` and `sso`. The organization holds only the tool's five accounts:
security, tools, staging and the sandbox customer's two (docs/staging-runs.md). Products,
Valxel's own included, run in their workspace's own accounts (step 4).

**After the apply:**

- Keep `tofu/live/aws-org/terraform.tfvars` and `backend.hcl` in your password manager: they aren't in
  git, and the next change to the organization needs the same `terraform.tfvars`.
  (`bootstrap-state.sh` can write `backend.hcl` again.)
- In IAM Identity Center, assign yourself `AdministratorAccess` on the new accounts (and
  `ReadOnlyAccess` where that's enough), and add a CLI profile for each (`aws configure sso`). By
  hand: it is not worth coding for a handful of people. Until then, the management account's admins
  reach any new account through the role AWS makes in it:
  ```ini
  # ~/.aws/config
  [profile security]
  role_arn       = arn:aws:iam::<security account id>:role/OrganizationAccountAccessRole
  source_profile = management
  region         = us-east-1
  ```
- Budgets: the workload accounts get theirs from their own stacks (`monthly_budget_usd`); for the
  sandbox accounts, make one in the management account (**Billing and Cost Management**, **Budgets**,
  filtered to their linked accounts).

### Adding accounts later

Add them to the same `terraform.tfvars` and run `scripts/bootstrap-org.sh` again: the plan should
only add. If `terraform.tfvars` is lost, rebuild its `accounts` from
`aws organizations list-accounts --query 'Accounts[].[Name,Email,Id]' --output table`, each with
its exact email and OU; the script adopts accounts it finds by email. An account missing from
`terraform.tfvars` isn't closed: the accounts are protected (`prevent_destroy`), so the plan stops.

### If something goes wrong

| What you see | Why | What to do |
| --- | --- | --- |
| `waiting for Organizations Organization policy (RESOURCE_CONTROL_POLICY) disable` | An older copy of the module: it tried to turn off resource control policies, which new organizations have on | `git pull`; the module keeps them on |
| `disabling AWS Service Access (...) You have delegated administrator/s for this service`, or the script's "switches off trusted services" warning | The organization trusts a service the module doesn't list | Add it to `aws_service_access_principals` in `tofu/modules/org/main.tf`, by pull request |
| GuardDuty `BadRequestException ... invalid or out-of-range value`, or Security Hub `... is already a member under another account`, right after accounts are created | The new security account is still being set up | Wait 15 minutes, run the script again, apply |
| `ACCOUNT_NUMBER_LIMIT_EXCEEDED` | New organizations start with a low account limit | Ask for more in **Service Quotas** (AWS Organizations, default maximum number of accounts), or apply with fewer accounts first |
| `EMAIL_ALREADY_EXISTS` | Another AWS account, maybe in another organization or closed, used that email | Another address (a different `+` alias) |
| `Each account's ou must be one of ...` | An OU name the module doesn't have | Use one of the five, or add an OU to `local.ous` and the validation |
| `Instance cannot be destroyed` (`prevent_destroy`) | An existing account is missing from `terraform.tfvars` | Put it back, exactly as it is |
| The plan wants to create accounts you already have | The state is new or lost, and their emails in `terraform.tfvars` don't match | Make the emails match; the script adopts them |

## 2. Security (`aws-security`)

```bash
scripts/bootstrap-state.sh aws-security                 # security account credentials
cd tofu/live/aws-security && tofu init -backend-config=backend.hcl && tofu apply
```

Then back in `live/aws-org`, set `trail_bucket` and `trail_kms_key_arn` from its outputs and apply
again: the organization trail now writes to the locked bucket.

## 3. The tools account (`aws-tools`)

**The production tool: locked** ([clouds.md](clouds.md), the production lock). Do this step only
once a release has passed AWS staging (docs/staging-runs.md) and you mean production to run.

```bash
scripts/bootstrap-state.sh aws-tools
cd tofu/live/aws-tools
cp terraform.tfvars.example terraform.tfvars        # admin role ARN from Identity Center
tofu init -backend-config=backend.hcl && tofu apply
```

The apply builds the VPC, the cluster, the SDLC tool's database, and installs Flux pointed at
`gitops/clusters/tools/aws`. Delegate the zone: copy the `zone_name_servers` output into an NS record
for `tools.valxel.com` in the parent zone (the prod account owns `valxel.com`; until prod exists,
create the record wherever `valxel.com` is hosted today).

Generate OpenChoreo's secrets (idempotent):

```bash
scripts/openchoreo-secrets.sh you@valxel.com tools
```

Store the SDLC tool's own secrets in the tools account:

| Secret | Content |
| --- | --- |
| `valxel/valxel-platform/sdlc/env` | JSON: `ANTHROPIC_API_KEY`, `VALXEL_SESSION_SECRET`, `VALXEL_SIGNALS_TOKEN`, `VALXEL_GITHUB_APP_ID`, `VALXEL_GITHUB_WEBHOOK_SECRET`, `VALXEL_GITHUB_OAUTH_CLIENT_ID`, `VALXEL_GITHUB_OAUTH_CLIENT_SECRET`, `VALXEL_OPENCHOREO_CLIENT_ID`, `VALXEL_OPENCHOREO_CLIENT_SECRET`, and the integration tokens you use |
| `valxel/valxel-platform/sdlc/github-app-key` | the GitHub App's private key (PEM), only until it is imported into KMS (runbooks/github-app-key-in-kms.md) |
| `valxel/valxel-platform/audit/db-writer` | JSON: `password` of the audit sink's writer role ([audit.md](audit.md)) |
| `valxel/valxel-platform/langfuse/env` | Langfuse's keys and first admin ([agent-observability.md](agent-observability.md)) |

Turn on X-Ray's Transaction Search once in the tools account, so the agent traces' collector can
send spans to X-Ray's OTLP endpoint ([agent-observability.md](agent-observability.md)).

Watch it converge: `flux get kustomizations` lists each step in order. The console is at
`https://console.tools.valxel.com`; sign in as the admin the secrets script printed and change
the password. The tool is at `https://sdlc.tools.valxel.com`.

## 4. Workspaces' planes

Products run in their workspace's own accounts, Valxel's own products too: Valxel is a customer
of the tool like any other (design D16). The workspace's accounts are made the way the tool's
onboarding guide tells any customer, outside this repository, and connected to the tool (its connections page: agentic-sdlc `deploy/customer-stack.yaml`, full mode),
and at the product gate the tool builds the workspace's non-production and production clusters there
with `tofu/stacks/product-plane-aws` ([product-data-planes.md](product-data-planes.md)), registers
them with OpenChoreo, and makes the workspace's environments. There is no shared nonprod or prod
cluster to apply by hand, and no stack for those accounts here.

Delegate each plane's domain to the name servers the build reports (`<plane>.<VALXEL_PLANE_DOMAIN>`).

## 5. Hand it to CI

The tools account has `valxel-foundation-plan` (read-only, any PR or main) and
`valxel-foundation-apply` (admin, only from the GitHub environment `aws-tools`).
Create the environment `aws-tools` in the repository with a required reviewer
(`scripts/github-settings.sh environments <login>`), the Actions secret `AWS_ACCOUNT_TOOLS` (a secret, not
a variable: the repository and its run logs are public, and a secret is masked in them), and the
repository variable `AWS_FOUNDATION_CI` set to `on`, which turns the plan, apply and drift jobs on.
The tools account's apply has its own switch, `AWS_TOOLS_CI`: leave it off until production is
meant to run ([clouds.md](clouds.md), the production lock).
Copy aws-tools's `terraform.tfvars` and `backend.hcl` into repository secrets `TFVARS_TOOLS`
and `BACKEND_HCL_TOOLS` (the PR plan reads them without an environment, so its token carries
the read-only role's subject). From now on, nobody applies from a laptop.
