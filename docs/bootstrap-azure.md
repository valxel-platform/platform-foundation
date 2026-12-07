# Bootstrap: Azure

The Azure counterpart of [bootstrap.md](bootstrap.md)'s step 1 and
[bootstrap-gcp.md](bootstrap-gcp.md): management groups, subscriptions, guardrails, activity logs
and budgets. The map across clouds is [clouds.md](clouds.md).

| AWS (tofu/live/aws-org) | Azure (tofu/live/azure-org) |
|---|---|
| organization root | management group `valxel`, under the tenant root |
| OUs security, platform, sandbox | management groups `valxel-security`, `-platform`, `-sandbox` |
| accounts security, tools | subscriptions `valxel-security`, `-tools`, each with a budget alert (staging's and the sandbox customer's: the sandbox script) |
| guardrail SCP | Azure Policy on `valxel`, below |
| organization trail | every subscription's activity log to the `valxel-audit` Log Analytics workspace in security (400 days, delete-locked) |
| `valxel-foundation-apply` in tools | `gh-production` in tools: only platform-foundation's `azure-tools` environment may act as it |

`tofu/live/azure-tools` (the production tool) is written and locked (clouds.md, the production
lock); its state account is made here. When it's applied it installs Flux, which installs the tool
from its chart (docs/tools-clusters.md).

An earlier version also made `valxel-nonprod` and `valxel-prod`. The organization no longer holds
them (design D16): the script forgets their management groups, places, activity log exports and
budgets, deleting nothing. To repurpose one as the sandbox customer's, rename it
(`az account subscription rename --id <id> --name valxel-sandbox-nonprod`) and run
`scripts/bootstrap-azure-sandbox.sh`, then this script again.

## Before you start

- A tenant administrator who can create management groups and owns the subscriptions (or can make
  them: a Microsoft Customer Agreement invoice section for `--billing-scope`).
- `az`, OpenTofu 1.11 or later, `jq` and `gh`. On a Mac: `brew install azure-cli opentofu jq gh`.

## Run it

```bash
az login
scripts/bootstrap-azure-org.sh --budget-email <address>     # --help for the options
```

It finds (or makes) the security and tools subscriptions, registers resource providers, makes the state storage
(Entra ID only), writes `terraform.tfvars` and `backend.hcl`, adopts `valxel-sandbox` if
`bootstrap-azure-sandbox.sh` made it first, applies after showing the plan, and saves
`AZURE_PRODUCTION_CLIENT_ID`, `AZURE_TENANT_ID`, `AZURE_TOOLS_SUBSCRIPTION` and
`AZURE_TOOLS_STATE_ACCOUNT` as Actions secrets. Run it again after setting up Azure staging, so the
staging and sandbox subscriptions get their activity logs and place under `valxel`.

## The guardrails

On `valxel`, so on every subscription under it.

| Policy (built-in) | Effect |
|---|---|
| Allowed locations; Allowed locations for resource groups | US regions only |
| Storage account public access should be disallowed | Deny |
| Secure transfer to storage accounts should be enabled | Deny |
| Public network access should be disabled for PostgreSQL flexible servers | Deny |
| Storage accounts should prevent shared key access | Audit |
| Key vaults should have deletion protection enabled | Audit |

The staging and sandbox stacks already comply; Audit findings show in the portal (**Policy**,
**Compliance**) before anything is denied.

## After the apply

- Keep `tofu/live/azure-org/terraform.tfvars` and `backend.hcl` in your password manager.
- Microsoft Defender for Cloud's free tier is on by default; nothing to do.
- Give your team roles on the management groups, by group where you can.
