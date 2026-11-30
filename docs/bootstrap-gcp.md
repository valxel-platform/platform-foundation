# Bootstrap: Google Cloud

The Google Cloud counterpart of [bootstrap.md](bootstrap.md)'s step 1: the organization's folders,
projects, guardrails and audit logs. Self-hosting? Run it as it is with your own `--suffix`; nothing
here is specific to Valxel but the defaults.

| AWS (tofu/live/org) | Google Cloud (tofu/live/gcp-org) |
|---|---|
| management account | the admin project, `valxel-admin-<suffix>`: state and organization API quota |
| OUs security, platform, nonprod, prod, sandbox | folders `valxel-security`, `-platform`, `-nonprod`, `-prod`; `valxel-sandbox` comes with staging ([gcp-staging.md](gcp-staging.md)) |
| accounts security, tools, nonprod, prod | projects `valxel-security-<suffix>`, `-tools-`, `-nonprod-`, `-prod-`, each with a budget alert |
| guardrail SCP | organization policies, below |
| organization trail to the security account | an organization sink: every project's audit logs to the `org-audit` log bucket in the security project (400 days) |
| GuardDuty, Security Hub | Security Command Center, Standard tier: turned on in the console (free) |
| `valxel-foundation-apply` role | `gh-production` in the tools project: only platform-foundation's protected `gcp-tools` environment may act as it |

The projects are empty: the production tool plane goes into `tools` when there's a reason to run it
on Google Cloud (`tofu/live/gcp-tools`, later).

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
| `Constraint ... violated` on a later apply elsewhere | A guardrail doing its job | Change the resource to comply, or raise it by pull request |
