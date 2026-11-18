# Bootstrap

From an empty AWS management account to a product deployed in development. Each step is run
once; after it, changes go through PRs.

You need: the AWS CLI with SSO profiles for each account as it appears, OpenTofu 1.10 or later,
kubectl, and admin rights in the GitHub organization `valxel-platform`.

## 1. The organization

```bash
scripts/bootstrap-state.sh org                      # with the management account's credentials
cd tofu/live/org
cp terraform.tfvars.example terraform.tfvars        # root emails: distribution lists you own
tofu init -backend-config=backend.hcl && tofu apply
```

This creates the OUs, the four accounts, the guardrail SCP, the tag policy, and hands GuardDuty
and Security Hub to the security account. Set up IAM Identity Center (permission sets
`AdministratorAccess` and `ReadOnlyAccess`, assigned per account) by hand; it is not worth
coding for a handful of people.

## 2. Security

```bash
scripts/bootstrap-state.sh security                 # security account credentials
cd tofu/live/security && tofu init -backend-config=backend.hcl && tofu apply
```

Then back in `live/org`, set `trail_bucket` and `trail_kms_key_arn` from its outputs and apply
again: the organization trail now writes to the locked bucket.

## 3. tools

```bash
scripts/bootstrap-state.sh tools
cd tofu/live/tools
cp terraform.tfvars.example terraform.tfvars        # admin role ARN from Identity Center
tofu init -backend-config=backend.hcl && tofu apply
```

The apply builds the VPC, the cluster, the SDLC tool's database, and installs Flux pointed at
`gitops/clusters/tools`. Delegate the zone: copy the `zone_name_servers` output into an NS record
for `tools.valxel.com` in the parent zone (the prod account owns `valxel.com`; until prod exists,
create the record wherever `valxel.com` is hosted today).

Generate OpenChoreo's secrets (needs all three workload accounts to exist, so run it after step 1;
it is idempotent):

```bash
scripts/openchoreo-secrets.sh you@valxel.com tools nonprod prod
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

## 4. nonprod

```bash
scripts/bootstrap-state.sh nonprod
cd tofu/live/nonprod && cp terraform.tfvars.example terraform.tfvars
tofu init -backend-config=backend.hcl && tofu apply
```

Delegate `nonprod.valxel.com` the same way. Flux installs the controllers, the data, workflow and
observability planes, Keycloak (on the RDS instance the apply made) and Strimzi's Kafka. The
plane agents cannot connect yet; register them:

```bash
scripts/register-plane.sh nonprod <tools context> <nonprod context>
git add gitops && git commit -m "Register the nonprod planes" && git push   # through a PR
```

Once merged, Flux puts the control plane's CA in nonprod's plane namespaces and the plane
records (with their agents' CAs) in tools; the agents connect, and the `environments`
Kustomization creates development and staging. In the console, the planes show as connected.

## 5. prod

As nonprod, with `live/prod`. Production gets a NAT gateway per zone, interface endpoints,
Multi-AZ Keycloak with three instances, deletion protection, and backups replicated to us-west-2
(`dr_kms_key_arn`: create that key in us-west-2 first). Register the planes with
`scripts/register-plane.sh prod ...`.

## 6. Hand it to CI

Each workload account has `valxel-foundation-plan` (read-only, any PR or main) and
`valxel-foundation-apply` (admin, only from the GitHub environment named after the stack).
Create the environments `tools`, `nonprod`, `prod` in the repository with a required reviewer,
and the repository variables `AWS_ACCOUNT_TOOLS`, `AWS_ACCOUNT_NONPROD`, `AWS_ACCOUNT_PROD`.
Copy each stack's `terraform.tfvars` and `backend.hcl` into repository secrets `TFVARS_<STACK>`
and `BACKEND_HCL_<STACK>` (the PR plan reads them without an environment, so its token carries
the read-only role's subject). From now on, nobody applies from a laptop.
