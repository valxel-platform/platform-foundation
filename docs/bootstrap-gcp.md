# Bootstrap: Google Cloud

The Google Cloud counterpart of [bootstrap.md](bootstrap.md)'s step 1: the organization's folders,
projects, guardrails and audit logs. Self-hosting? Run it as it is with your own `--suffix`; nothing
here is specific to Valxel but the defaults.

| AWS (tofu/live/aws-org) | Google Cloud (tofu/live/gcp-org) |
|---|---|
| management account | the admin project, `valxel-admin-<suffix>`: state and organization API quota |
| OUs security, platform, sandbox | folders `valxel-security`, `-platform`; `valxel-sandbox` comes with staging ([gcp-staging.md](gcp-staging.md)) |
| accounts security, tools | projects `valxel-security-<suffix>`, `-tools-`, each with a budget alert; and `-workspaces-`, which holds only each customer workspace's own service account (agentic-sdlc ADR 0014) and needs no billing. Pass it to `gcp-tools` as `workspace_project` |
| guardrail SCP | organization policies, below |
| organization trail to the security account | an organization sink: every project's audit logs to the `org-audit` log bucket in the security project (400 days) |
| GuardDuty, Security Hub | Security Command Center, Standard tier: turned on in the console (free) |
| `valxel-foundation-apply` role | `gh-production` in the tools project: only platform-foundation's protected `gcp-tools` environment may act as it |

The projects start empty. The production tool plane is written, not applied, and locked
([clouds.md](clouds.md), the production lock):
`tofu/live/gcp-tools`, the staging plane at production sizes (regional cluster, Cloud SQL with a
standby, deletion protection, always up), with its state in the tools project's own bucket.


An earlier version also made `nonprod` and `prod` folders and projects. The organization no longer
holds them (design D16): `scripts/bootstrap-gcp-org.sh` forgets them, deleting nothing. To
repurpose one as the sandbox customer's, move it to the sandbox folder and give it to
`scripts/bootstrap-gcp-sandbox.sh` as `--nonprod` or `--prod`.

## The production tool, when it's time

Only after the release has passed staging (docs/staging-runs.md):

1. `tofu/live/gcp-tools/terraform.tfvars` and `backend.hcl` from the examples (bucket
   `valxel-tools-<suffix>-tfstate`), and the first apply by hand, for the GitHub Apps' key import
   (docs/gcp-staging.md). It installs Flux, which installs the tool from its chart
   (docs/tools-clusters.md): put the chart's four Secrets in Secret Manager first. About $300 to
   $500 a month from then on.
2. In platform-foundation: the `gcp-tools` environment with a required reviewer, the secrets
   `TFVARS_GCP_TOOLS` and `BACKEND_HCL_GCP_TOOLS` (the two files' contents), and the variable
   `GCP_TOOLS_CI = on`, which unlocks it. From then on `apply.yml`'s `gcp-tools` job applies it after a merge, once
   the reviewer approves, as `gh-production`.

## Before you start

- A Google Cloud organization (Cloud Identity Free or Workspace) and an open billing account.
- You are Organization Administrator, and Billing Account Administrator on the billing account.
- `gcloud`, OpenTofu 1.10 or later, `jq` and `gh`. On a Mac:
  `brew install --cask google-cloud-sdk && brew install opentofu jq gh`.

## Run it

```bash
gcloud auth login && gcloud auth application-default login
scripts/bootstrap-gcp-org.sh --suffix <suffix>      # --help for the options
```

It checks your sign-ins and roles (and offers to grant the missing ones), makes the admin project
and the state bucket, checks what already runs against the guardrails, writes `terraform.tfvars`
and `backend.hcl`, applies after showing the plan, and saves `GCP_PRODUCTION_WIF_PROVIDER`,
`GCP_PRODUCTION_SERVICE_ACCOUNT` and `GCP_TOOLS_PROJECT` as Actions secrets in platform-foundation.
Run it again any time: it keeps what exists.

## The guardrails

On the whole organization. None changes what already runs except public access, which stops.

| Policy | Effect |
|---|---|
| `iam.disableServiceAccountKeyCreation`, `iam.disableServiceAccountKeyUpload` | No service account keys: GitHub and workloads sign in with federation |
| `iam.automaticIamGrantsForDefaultServiceAccounts` | Default service accounts start with no roles |
| `storage.publicAccessPrevention` | Nothing in Cloud Storage is public |
| `storage.uniformBucketLevelAccess` | New buckets use IAM only |
| `compute.requireOsLogin`, `compute.disableSerialPortAccess` | SSH through OS Login and IAM; no serial console |
| `compute.skipDefaultNetworkCreation` | New projects have no default network |
| `sql.restrictPublicIp` | Cloud SQL on private addresses only |
| `gcp.resourceLocations` | US locations only (`allowed_locations`) |
| `iam.allowedPolicyMemberDomains` | Off until you set `allowed_customer_ids` (your Workspace or Cloud Identity customer ID): it would refuse new roles to anyone outside it, such as a personal Gmail account |

## After the apply

- Keep `tofu/live/gcp-org/terraform.tfvars` and `backend.hcl` in your password manager.
- Turn on Security Command Center, Standard tier, for the organization (console, **Security**).
- Give your team roles on the folders, by group where you can.
- Once the audit retention is what you want, set `lock_audit_bucket = true` and run the script again.
  Locking is for good.

## When something goes wrong

| What you see | Why | What to do |
|---|---|---|
| `Quota exceeded ... cloudbilling.googleapis.com` (429) | gcloud's shared quota | The script retries; run it again |
| `has not been used in project ... before or it is disabled` | An API turned on seconds ago | Wait a minute; run it again |
| `Cloud billing quota exceeded` | A new billing account takes only a few projects | The script links what it can and leaves the rest without billing (`billed_projects`); ask Google for more at support.google.com/code/contact/billing_quota_increase, then run it again. The audit logs start once the security project has billing |
| `A Policy of constraint ... already exist` (409) | New organizations get some of these policies from Google by default | The script adopts them; run it again |
| `Constraint ... violated` on a later apply elsewhere | A guardrail doing its job | Change the resource to comply, or raise it by pull request |
