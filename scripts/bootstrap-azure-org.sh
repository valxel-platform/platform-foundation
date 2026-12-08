#!/usr/bin/env bash
# scripts/bootstrap-azure-org.sh --budget-email <address> [options]
#
# Valxel's Azure organization, first time (docs/bootstrap-azure.md), from your laptop or Azure Cloud
# Shell, signed in with `az login` as a tenant administrator who owns the subscriptions. The
# counterpart of scripts/bootstrap-org.sh (AWS) and scripts/bootstrap-gcp-org.sh. Safe to run again:
# it keeps what exists, and the apply shows its plan and asks first.
#
#   1. checks the tools and your sign-ins (az, gh)
#   2. finds the security and tools subscriptions by name (or makes them, with --billing-scope), and staging's
#      and the sandbox customer's if they exist
#   3. registers the resource providers the stack uses, in each
#   4. a storage account for OpenTofu's state (Entra ID only), in the security subscription
#   5. writes tofu/live/azure-org's terraform.tfvars and backend.hcl (git ignores them: keep copies
#      in your password manager)
#   6. adopts the <name>-sandbox management group if scripts/bootstrap-azure-sandbox.sh made it
#   7. applies tofu/live/azure-org: the management groups, the subscriptions' placement, the
#      guardrails (Azure Policy), every subscription's activity log to the security subscription,
#      budget alerts, GitHub's promotion identity and azure-tools' state in the tools subscription
#   8. saves its outputs as Actions secrets in <org>/platform-foundation
#
# Options:
#   --budget-email E   who the budget alerts go to (required)
#   --name N           names: <N>-security, <N>-tools (default valxel)
#   --billing-scope S  make missing subscriptions under this Microsoft Customer Agreement invoice
#                      section; without it, make them in the portal first (Subscriptions, + Add)
#   --location L       default eastus2
#   --github-org O     default valxel-platform
#   --yes              don't ask before applying
set -euo pipefail

budget_email="" name=valxel billing_scope="" location=eastus2 org=valxel-platform yes=""
while [ $# -gt 0 ]; do
  case "$1" in
    --budget-email) budget_email=$2; shift 2 ;;
    --name) name=$2; shift 2 ;;
    --billing-scope) billing_scope=$2; shift 2 ;;
    --location) location=$2; shift 2 ;;
    --github-org) org=$2; shift 2 ;;
    --yes) yes=1; shift ;;
    -h | --help) sed -n '2,/^set -euo/p' "$0" | sed '$d; s/^# \{0,1\}//'; exit 0 ;;
    *) echo "unknown option $1 (--help)" >&2; exit 2 ;;
  esac
done
[ -n "$budget_email" ] || { echo "give --budget-email, who the budget alerts go to (--help)" >&2; exit 2; }

root=$(cd "$(dirname "$0")/.." && pwd)
dir="$root/tofu/live/azure-org"
step() { printf '\n== %s\n' "$*" >&2; }
say() { printf '%s\n' "$*" >&2; }
stop() { say "stopped: $*"; exit 1; }
confirm() {
  [ -n "$yes" ] && return 0
  read -r -p "$1 [y/N] " answer </dev/tty
  case "$answer" in y | Y | yes) ;; *) stop "not applied; run this again when ready" ;; esac
}

# ---------------------------------------------------------------- 1. tools and sign-ins
step "1. Tools and sign-ins"
for tool in az tofu jq gh; do
  command -v "$tool" >/dev/null || stop "needs $tool (Mac: brew install azure-cli opentofu jq gh)"
done
az account show >/dev/null 2>&1 || { say "az isn't signed in: opening the browser"; az login >/dev/null; }
me=$(az ad signed-in-user show --query id -o tsv)
gh auth status >/dev/null 2>&1 || { say "gh isn't signed in"; gh auth login; }
say "signed in to tenant $(az account show --query tenantId -o tsv) as $(az ad signed-in-user show --query userPrincipalName -o tsv); to GitHub as $(gh api user --jq .login)"

# ---------------------------------------------------------------- 2. subscriptions
step "2. Subscriptions"
find_sub() { az account list --all --query "[?name=='$1' && state=='Enabled'].id | [0]" -o tsv; }
sub_security="" sub_tools=""
for role in security tools; do
  display="$name-$role"
  id=$(find_sub "$display")
  if [ -z "$id" ] && [ -n "$billing_scope" ]; then
    say "making subscription $display"
    az account alias create --name "$display" --display-name "$display" --workload Production \
      --billing-scope "$billing_scope" >/dev/null
    az account list --refresh >/dev/null
    id=$(az account alias show --name "$display" --query properties.subscriptionId -o tsv)
  fi
  [ -n "$id" ] || stop "no enabled subscription named $display: make it in the portal (Subscriptions, + Add), or give --billing-scope"
  case "$role" in security) sub_security=$id ;; tools) sub_tools=$id ;; esac
  say "$display: $id"
done
sandbox=""
for role in staging sandbox-nonprod sandbox-prod; do
  id=$(find_sub "$name-$role")
  [ -z "$id" ] || { sandbox="$sandbox \"$id\","; say "$name-$role: $id (into $name-sandbox)"; }
done
[ -n "$sandbox" ] || say "no staging or sandbox subscriptions yet: run this again after scripts/bootstrap-azure-sandbox.sh"
# The organization holds only the tool's subscriptions (design D16). An earlier version's nonprod
# and prod are left as they are; to repurpose one as the sandbox customer's, rename it.
for role in nonprod prod; do
  id=$(find_sub "$name-$role")
  [ -z "$id" ] || say "$name-$role ($id) is no longer the organization's: to make it the sandbox customer's, az account subscription rename --id $id --name $name-sandbox-$role, then run this again"
done

# ---------------------------------------------------------------- 3. resource providers
step "3. Resource providers"
# Host encryption (every node pool sets it) is a Compute feature each subscription registers once;
# without it AKS refuses the cluster (SubscriptionNotEnabledEncryptionAtHost).
host_encryption() {
  az feature register --namespace Microsoft.Compute --name EncryptionAtHost --subscription "$1" >/dev/null
  for _ in $(seq 60); do
    state=$(az feature show --namespace Microsoft.Compute --name EncryptionAtHost --subscription "$1" --query properties.state -o tsv)
    [ "$state" = Registered ] && break
    sleep 10
  done
  [ "$state" = Registered ] || stop "EncryptionAtHost is still $state in $1: run this again in a few minutes"
  az provider register --namespace Microsoft.Compute --subscription "$1" >/dev/null
  say "host encryption enabled in $1"
}
host_encryption "$sub_tools"
providers="Microsoft.Insights Microsoft.OperationalInsights Microsoft.Consumption Microsoft.Management Microsoft.PolicyInsights Microsoft.ManagedIdentity Microsoft.Storage"
all_subs="$sub_security $sub_tools $(printf '%s' "$sandbox" | tr -d '",')"
for s in $all_subs; do
  for rp in $providers; do az provider register --namespace "$rp" --subscription "$s" >/dev/null; done
done
for s in $all_subs; do
  for rp in $providers; do
    for _ in $(seq 60); do
      [ "$(az provider show -n "$rp" --subscription "$s" --query registrationState -o tsv)" = Registered ] && break
      sleep 10
    done
  done
done
say "registered"

# ---------------------------------------------------------------- 4. state storage
step "4. OpenTofu's state"
if command -v sha256sum >/dev/null; then hash=$(printf '%s' "$sub_security" | sha256sum); else hash=$(printf '%s' "$sub_security" | shasum -a 256); fi
state_sa="vxorgstate${hash:0:8}" # the same name on every run
if ! az storage account show --name "$state_sa" --resource-group "$name-tfstate" --subscription "$sub_security" >/dev/null 2>&1; then
  az group create --name "$name-tfstate" --location "$location" --subscription "$sub_security" >/dev/null
  az storage account create --name "$state_sa" --resource-group "$name-tfstate" --location "$location" \
    --subscription "$sub_security" --sku Standard_LRS --min-tls-version TLS1_2 \
    --allow-blob-public-access false --allow-shared-key-access false >/dev/null
fi
sa_id=$(az storage account show --name "$state_sa" --resource-group "$name-tfstate" --subscription "$sub_security" --query id -o tsv)
az role assignment create --role "Storage Blob Data Owner" --assignee-object-id "$me" \
  --assignee-principal-type User --scope "$sa_id" >/dev/null 2>&1 || true
az storage account blob-service-properties update --account-name "$state_sa" --resource-group "$name-tfstate" \
  --subscription "$sub_security" --enable-versioning true >/dev/null
for _ in $(seq 12); do # the role assignment takes a minute to apply
  az storage container create --account-name "$state_sa" --name tfstate --auth-mode login >/dev/null 2>&1 && break
  sleep 10
done
az storage container show --account-name "$state_sa" --name tfstate --auth-mode login >/dev/null 2>&1 ||
  stop "can't reach the state container yet; wait a minute and run this again"
say "$state_sa/tfstate"

# ---------------------------------------------------------------- 5. settings files
step "5. Settings files (git ignores them; keep copies in your password manager)"
umask 077
printf 'subscription_id      = "%s"\nresource_group_name  = "%s"\nstorage_account_name = "%s"\ncontainer_name       = "tfstate"\nkey                  = "azure-org.tfstate"\nuse_azuread_auth     = true\n' \
  "$sub_security" "$name-tfstate" "$state_sa" >"$dir/backend.hcl"
cat >"$dir/terraform.tfvars" <<EOF
subscriptions = {
  security = "$sub_security"
  tools    = "$sub_tools"
}
sandbox_subscriptions = [${sandbox%,} ]
location              = "$location"
budget_email          = "$budget_email"
github_org            = "$org"
github_owner_id       = "$(gh api "orgs/$org" --jq .id)"
repository_ids = {
  platform-foundation = "$(gh api "repos/$org/platform-foundation" --jq .id)"
}
# monthly_budgets_usd = { security = 20, tools = 400 }
EOF
umask 022
say "wrote tofu/live/azure-org/terraform.tfvars and backend.hcl"

# ---------------------------------------------------------------- 6. the sandbox group, if it exists
step "6. The $name-sandbox management group"
tofu -chdir="$dir" init -input=false -backend-config=backend.hcl >/dev/null
if az account management-group show --name "$name-sandbox" >/dev/null 2>&1 &&
  ! tofu -chdir="$dir" state list 2>/dev/null | grep -q 'module.org.azurerm_management_group.sandbox'; then
  tofu -chdir="$dir" import -input=false module.org.azurerm_management_group.sandbox \
    "/providers/Microsoft.Management/managementGroups/$name-sandbox" >/dev/null
  say "adopted the existing $name-sandbox (it moves under $name)"
fi
# What the organization no longer holds (design D16): an earlier version's nonprod and prod groups,
# their subscriptions' places, activity log exports and budgets. Out of the state, as they are in
# Azure: nothing is deleted.
for key in 'azurerm_management_group.groups["nonprod"]' 'azurerm_management_group.groups["prod"]' \
  'azurerm_management_group_subscription_association.placement["nonprod"]' \
  'azurerm_management_group_subscription_association.placement["prod"]' \
  'azurerm_monitor_diagnostic_setting.activity["nonprod"]' 'azurerm_monitor_diagnostic_setting.activity["prod"]' \
  'azurerm_consumption_budget_subscription.budgets["nonprod"]' 'azurerm_consumption_budget_subscription.budgets["prod"]'; do
  tofu -chdir="$dir" state list 2>/dev/null | grep -qxF "module.org.$key" || continue
  tofu -chdir="$dir" state rm "module.org.$key" >/dev/null
  say "forgot $key (it stays in Azure as it is)"
done
# Subscriptions scripts/bootstrap-azure-sandbox.sh already put in it, and a repurposed one's
# activity log export (it keeps it: adopted under its new key).
i=0
for s in $(printf '%s' "$sandbox" | tr -d '",'); do
  key="module.org.azurerm_monitor_diagnostic_setting.activity[\"sandbox-$i\"]"
  i=$((i + 1))
  if ! tofu -chdir="$dir" state list 2>/dev/null | grep -qF "$key" &&
    az monitor diagnostic-settings subscription show --name "$name-audit" --subscription "$s" >/dev/null 2>&1; then
    tofu -chdir="$dir" import -input=false "$key" "/subscriptions/$s|$name-audit" >/dev/null
    say "adopted $s's activity log export"
  fi
done
for s in $(printf '%s' "$sandbox" | tr -d '",'); do
  key="module.org.azurerm_management_group_subscription_association.sandbox[\"$s\"]"
  tofu -chdir="$dir" state list 2>/dev/null | grep -qF "$key" && continue
  if az account management-group subscription show --name "$name-sandbox" --subscription "$s" >/dev/null 2>&1; then
    tofu -chdir="$dir" import -input=false "$key" \
      "/providers/Microsoft.Management/managementGroups/$name-sandbox/subscriptions/$s" >/dev/null
    say "adopted $s's place in $name-sandbox"
  fi
done

# ---------------------------------------------------------------- 7. apply
step "7. The organization (tofu/live/azure-org)"
tofu -chdir="$dir" plan -input=false -out=plan.bin >/dev/null
summary=$(tofu -chdir="$dir" show -json plan.bin | jq -r '[.resource_changes[].change.actions | join("+")] |
  "\(map(select(. == "create")) | length) to add, \(map(select(. == "update")) | length) to change, \(map(select(test("delete"))) | length) to destroy or replace"')
say "plan: $summary"
say "read it: tofu -chdir=tofu/live/azure-org show plan.bin"
if [ "$summary" != "0 to add, 0 to change, 0 to destroy or replace" ]; then
  confirm "Apply it?"
  tofu -chdir="$dir" apply -input=false plan.bin
fi
rm -f "$dir/plan.bin"

# ---------------------------------------------------------------- 8. GitHub secrets
step "8. Actions secrets (secrets, not variables: the repository's run logs are public)"
tofu -chdir="$dir" output -json platform_foundation_secrets | jq -r 'to_entries[] | "\(.key)\t\(.value)"' |
  while IFS=$'\t' read -r key value; do
    gh secret set "$key" -R "$org/platform-foundation" -b "$value" >/dev/null
    say "  $org/platform-foundation: $key"
  done

step "Done"
say "Keep tofu/live/azure-org/{terraform.tfvars,backend.hcl} in your password manager."
say "Production (tofu/live/azure-tools) stays locked until AZURE_TOOLS_CI is on (docs/clouds.md)."
