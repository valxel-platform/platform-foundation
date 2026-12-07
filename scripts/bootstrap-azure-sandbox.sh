#!/usr/bin/env bash
# scripts/bootstrap-azure-sandbox.sh --budget-email <address> [options]
#
# Azure's staging and sandbox, first time (docs/staging-runs.md, setting it up), from your laptop or
# Azure Cloud Shell, signed in with `az login` as someone who may create management groups and owns
# the subscriptions. Safe to run again: it keeps what exists, and every apply shows its plan and
# asks first.
#
#   1. checks the tools and your sign-ins (az, gh)
#   2. finds the three subscriptions by name (or makes them, with --billing-scope)
#   3. the valxel-sandbox management group, with the three subscriptions in it
#   4. registers the resource providers the stacks use, in each subscription
#   5. the Entra group for the staging plane's admins, with you in it
#   6. a monthly budget alert on each subscription
#   7. a storage account for OpenTofu's state (Entra ID only), in the staging subscription
#   8. writes both stacks' terraform.tfvars and backend.hcl (git ignores them: keep copies in your
#      password manager)
#   9. tofu/live/azure-staging, first apply, left down (scripts/staging.sh azure down): network, Key
#      Vaults, archives, identities, DNS and the database, which is then stopped; no cluster
#  10. tofu/live/azure-sandbox: GitHub's keyless sign-in and the nightly checks' resources
#  11. saves what the sandbox stack prints as Actions secrets in <org>/agentic-sdlc and
#      <org>/platform-foundation (the values never leave your terminal)
#
# Options:
#   --budget-email E   who the budget alerts go to (required)
#   --budget USD       monthly budget per subscription (default 50: 150 for the three)
#   --name N           names: <N>-staging, <N>-sandbox-nonprod, <N>-sandbox-prod (default valxel)
#   --billing-scope S  make missing subscriptions under this Microsoft Customer Agreement invoice
#                      section (/providers/Microsoft.Billing/billingAccounts/.../invoiceSections/...);
#                      without it, make them in the portal first (Subscriptions, + Add)
#   --domain D         the staging tool's DNS name (default sdlc.staging-azure.<N>.com)
#   --location L       default eastus2
#   --admin-cidr C     who may reach the staging cluster's API server and the Key Vaults (default:
#                      this machine's public address, /32)
#   --github-org O     default valxel-platform
#   --yes              don't ask before applying
set -euo pipefail

budget_email="" budget=50 name=valxel billing_scope="" domain="" location=eastus2 admin_cidr=""
org=valxel-platform yes=""
while [ $# -gt 0 ]; do
  case "$1" in
    --budget-email) budget_email=$2; shift 2 ;;
    --budget) budget=$2; shift 2 ;;
    --name) name=$2; shift 2 ;;
    --billing-scope) billing_scope=$2; shift 2 ;;
    --domain) domain=$2; shift 2 ;;
    --location) location=$2; shift 2 ;;
    --admin-cidr) admin_cidr=$2; shift 2 ;;
    --github-org) org=$2; shift 2 ;;
    --yes) yes=1; shift ;;
    -h | --help) sed -n '2,/^set -euo/p' "$0" | sed '$d; s/^# \{0,1\}//'; exit 0 ;;
    *) echo "unknown option $1 (--help)" >&2; exit 2 ;;
  esac
done
[ -n "$budget_email" ] || { echo "give --budget-email, who the budget alerts go to (--help)" >&2; exit 2; }
domain=${domain:-sdlc.staging-azure.$name.com}

root=$(cd "$(dirname "$0")/.." && pwd)
staging_dir="$root/tofu/live/azure-staging"
sandbox_dir="$root/tofu/live/azure-sandbox"
group="$name-sandbox"
step() { printf '\n== %s\n' "$*" >&2; }
say() { printf '%s\n' "$*" >&2; }
stop() { say "stopped: $*"; exit 1; }
confirm() {
  [ -n "$yes" ] && return 0
  read -r -p "$1 [y/N] " answer </dev/tty
  case "$answer" in y | Y | yes) ;; *) stop "not applied; run this again when ready" ;; esac
}
plan_summary() { # dir
  tofu -chdir="$1" show -json plan.bin | jq -r '[.resource_changes[].change.actions | join("+")] |
    "\(map(select(. == "create")) | length) to add, \(map(select(. == "update")) | length) to change, \(map(select(test("delete"))) | length) to destroy or replace"'
}

# ---------------------------------------------------------------- 1. tools and sign-ins
step "1. Tools and sign-ins"
for tool in az tofu jq gh curl; do
  command -v "$tool" >/dev/null || stop "needs $tool (Mac: brew install azure-cli opentofu jq gh)"
done
az account show >/dev/null 2>&1 || { say "az isn't signed in: opening the browser"; az login >/dev/null; }
tenant=$(az account show --query tenantId -o tsv)
me=$(az ad signed-in-user show --query id -o tsv)
gh auth status >/dev/null 2>&1 || { say "gh isn't signed in"; gh auth login; }
say "signed in to tenant $tenant as $(az ad signed-in-user show --query userPrincipalName -o tsv); to GitHub as $(gh api user --jq .login)"

# ---------------------------------------------------------------- 2. subscriptions
step "2. Subscriptions"
# macOS's bash 3.2 has no associative arrays: one variable per subscription.
sub() { case "$1" in staging) echo "$sub_staging" ;; sandbox-nonprod) echo "$sub_nonprod" ;; sandbox-prod) echo "$sub_prod" ;; esac; }
sub_staging="" sub_nonprod="" sub_prod=""
for role in staging sandbox-nonprod sandbox-prod; do
  display="$name-$role"
  id=$(az account list --all --query "[?name=='$display' && state=='Enabled'].id | [0]" -o tsv)
  if [ -z "$id" ] && [ -n "$billing_scope" ]; then
    say "making subscription $display"
    az account alias create --name "$display" --display-name "$display" --workload Production \
      --billing-scope "$billing_scope" >/dev/null
    az account list --refresh >/dev/null
    id=$(az account alias show --name "$display" --query properties.subscriptionId -o tsv)
  fi
  [ -n "$id" ] || stop "no enabled subscription named $display: make it in the portal (Subscriptions, + Add), or give --billing-scope"
  case "$role" in staging) sub_staging=$id ;; sandbox-nonprod) sub_nonprod=$id ;; sandbox-prod) sub_prod=$id ;; esac
  say "$display: $id"
done

# ---------------------------------------------------------------- 3. management group
step "3. Management group $group"
# Under the organization's root group if scripts/bootstrap-azure-org.sh made it; else under the
# tenant root, and that script moves it later.
if ! az account management-group show --name "$group" >/dev/null 2>&1; then
  if az account management-group show --name "$name" >/dev/null 2>&1; then
    az account management-group create --name "$group" --display-name "$group" --parent "$name" >/dev/null
  else
    az account management-group create --name "$group" --display-name "$group" >/dev/null
  fi
fi
for role in staging sandbox-nonprod sandbox-prod; do
  az account management-group subscription add --name "$group" --subscription "$(sub "$role")" >/dev/null
done
say "the three subscriptions are in $group"

# ---------------------------------------------------------------- 4. resource providers
step "4. Resource providers"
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
for role in staging sandbox-nonprod sandbox-prod; do host_encryption "$(sub "$role")"; done
providers=(Microsoft.Compute Microsoft.ContainerService Microsoft.DBforPostgreSQL Microsoft.KeyVault Microsoft.Storage
  Microsoft.Network Microsoft.ManagedIdentity Microsoft.OperationalInsights Microsoft.Insights Microsoft.Consumption)
for role in staging sandbox-nonprod sandbox-prod; do
  for rp in "${providers[@]}"; do az provider register --namespace "$rp" --subscription "$(sub "$role")" >/dev/null; done
done
for role in staging sandbox-nonprod sandbox-prod; do
  for rp in "${providers[@]}"; do
    for _ in $(seq 60); do
      [ "$(az provider show -n "$rp" --subscription "$(sub "$role")" --query registrationState -o tsv)" = Registered ] && break
      sleep 10
    done
  done
done
say "registered in all three"

# ---------------------------------------------------------------- 5. admin group
step "5. The staging plane's admin group"
admins=$(az ad group list --display-name "$name-staging-admins" --query '[0].id' -o tsv)
[ -n "$admins" ] || admins=$(az ad group create --display-name "$name-staging-admins" \
  --mail-nickname "$name-staging-admins" --query id -o tsv)
az ad group member check --group "$admins" --member-id "$me" --query value -o tsv | grep -q true ||
  az ad group member add --group "$admins" --member-id "$me"
say "$name-staging-admins ($admins), with you in it"

# ---------------------------------------------------------------- 6. budgets
step "6. Budget alerts (\$$budget a month on each subscription)"
start=$(date -u +%Y-%m-01T00:00:00Z)
# A new subscription's cost service can take a while to answer (GatewayTimeout, 5xx): try again,
# and if it still won't, carry on and say so; the budget is an alert, not a guardrail, and the next
# run makes it (the call is a put, so a second run changes nothing).
budget_err=$(mktemp)
budgets_missing=""
for role in staging sandbox-nonprod sandbox-prod; do
  made=""
  for wait in 0 20 60 120; do
    sleep "$wait"
    if az rest --method put \
      --url "https://management.azure.com/subscriptions/$(sub "$role")/providers/Microsoft.Consumption/budgets/$group?api-version=2023-05-01" \
      --body "{\"properties\": {\"category\": \"Cost\", \"amount\": $budget, \"timeGrain\": \"Monthly\",
        \"timePeriod\": {\"startDate\": \"$start\"},
        \"notifications\": {
          \"half\": {\"enabled\": true, \"operator\": \"GreaterThan\", \"threshold\": 50, \"contactEmails\": [\"$budget_email\"]},
          \"most\": {\"enabled\": true, \"operator\": \"GreaterThan\", \"threshold\": 90, \"contactEmails\": [\"$budget_email\"]},
          \"all\": {\"enabled\": true, \"operator\": \"GreaterThan\", \"threshold\": 100, \"contactEmails\": [\"$budget_email\"]}}}}" \
      >/dev/null 2>"$budget_err"; then made=1; break; fi
    grep -qiE "GatewayTimeout|timeout|50[0-9]|ServiceUnavailable|InternalServerError|not registered|RegistrationRequired" "$budget_err" || break
  done
  if [ -n "$made" ]; then
    say "$name-$role: \$$budget, alerts at 50, 90 and 100% to $budget_email"
  else
    say "$name-$role: no budget yet ($(tail -1 "$budget_err" | cut -c1-160)); run this again later to add it"
    budgets_missing="$budgets_missing $name-$role"
  fi
done

# ---------------------------------------------------------------- 7. state storage
step "7. OpenTofu's state"
if command -v sha256sum >/dev/null; then hash=$(printf '%s' "$sub_staging" | sha256sum); else hash=$(printf '%s' "$sub_staging" | shasum -a 256); fi
state_sa="vxtfstate${hash:0:8}"  # the same name on every run
if ! az storage account show --name "$state_sa" --resource-group "$name-tfstate" --subscription "$sub_staging" >/dev/null 2>&1; then
  az group create --name "$name-tfstate" --location "$location" --subscription "$sub_staging" >/dev/null
  az storage account create --name "$state_sa" --resource-group "$name-tfstate" --location "$location" \
    --subscription "$sub_staging" --sku Standard_LRS --min-tls-version TLS1_2 \
    --allow-blob-public-access false --allow-shared-key-access false >/dev/null
fi
sa_id=$(az storage account show --name "$state_sa" --resource-group "$name-tfstate" --subscription "$sub_staging" --query id -o tsv)
az role assignment create --role "Storage Blob Data Owner" --assignee-object-id "$me" \
  --assignee-principal-type User --scope "$sa_id" >/dev/null 2>&1 || true
az storage account blob-service-properties update --account-name "$state_sa" --resource-group "$name-tfstate" \
  --subscription "$sub_staging" --enable-versioning true >/dev/null
for _ in $(seq 12); do  # the role assignment takes a minute to apply
  az storage container create --account-name "$state_sa" --name tfstate --auth-mode login >/dev/null 2>&1 && break
  sleep 10
done
az storage container show --account-name "$state_sa" --name tfstate --auth-mode login >/dev/null 2>&1 ||
  stop "can't reach the state container yet; wait a minute and run this again"
say "$state_sa/tfstate"

# ---------------------------------------------------------------- 8. settings files
step "8. Settings files (git ignores them; keep copies in your password manager)"
umask 077
backend() { # key
  printf 'subscription_id      = "%s"\nresource_group_name  = "%s"\nstorage_account_name = "%s"\ncontainer_name       = "tfstate"\nkey                  = "%s"\nuse_azuread_auth     = true\n' \
    "$sub_staging" "$name-tfstate" "$state_sa" "$1"
}
if [ ! -f "$staging_dir/terraform.tfvars" ]; then
  admin_cidr=${admin_cidr:-$(curl -4 -fsS https://ifconfig.me)/32}  # IPv4: firewalls here take no IPv6
  cat >"$staging_dir/terraform.tfvars" <<EOF
subscription          = "$sub_staging"
location              = "$location"
domain                = "$domain"
admin_cidrs           = { admin = "$admin_cidr" }
admin_group_object_id = "$admins"
EOF
  say "wrote tofu/live/azure-staging/terraform.tfvars (domain $domain, API server and Key Vaults open to $admin_cidr)"
else
  say "keeping tofu/live/azure-staging/terraform.tfvars"
  # An earlier run may have written an IPv6 address, which Key Vault firewalls refuse.
  if grep -E '^admin_cidrs' "$staging_dir/terraform.tfvars" | grep -q ':'; then
    admin_cidr=${admin_cidr:-$(curl -4 -fsS https://ifconfig.me)/32}
    sed -i.bak -E "s|^admin_cidrs .*|admin_cidrs           = { admin = \"$admin_cidr\" }|" "$staging_dir/terraform.tfvars"
    rm -f "$staging_dir/terraform.tfvars.bak"
    say "  its admin address was IPv6; now $admin_cidr"
  fi
fi
[ -f "$staging_dir/backend.hcl" ] || backend azure-staging.tfstate >"$staging_dir/backend.hcl"
if [ ! -f "$sandbox_dir/terraform.tfvars" ]; then
  cat >"$sandbox_dir/terraform.tfvars" <<EOF
staging_subscription = "$sub_staging"
sandbox_subscriptions = {
  nonprod = "$sub_nonprod"
  prod    = "$sub_prod"
}
location = "$location"
github_owner_id = "$(gh api "orgs/$org" --jq .id)"
repository_ids = {
  agentic-sdlc        = "$(gh api "repos/$org/agentic-sdlc" --jq .id)"
  platform-foundation = "$(gh api "repos/$org/platform-foundation" --jq .id)"
}
EOF
  say "wrote tofu/live/azure-sandbox/terraform.tfvars"
else
  say "keeping tofu/live/azure-sandbox/terraform.tfvars"
fi
[ -f "$sandbox_dir/backend.hcl" ] || backend azure-sandbox.tfstate >"$sandbox_dir/backend.hcl"
umask 022

# ---------------------------------------------------------------- 9. the staging plane, left down
step "9. The staging plane (tofu/live/azure-staging), left down"
tofu -chdir="$staging_dir" init -input=false -backend-config=backend.hcl >/dev/null
tofu -chdir="$staging_dir" plan -input=false -var mode=down -out=plan.bin >/dev/null
summary=$(plan_summary "$staging_dir")
say "plan: $summary"
case "$summary" in *" 0 to destroy or replace") ;; *) say "read it: tofu -chdir=tofu/live/azure-staging show plan.bin" ;; esac
confirm "Apply it (about 20 minutes, mostly the database; no cluster)?"
LIFECYCLE=teardown TFVARS="$staging_dir/terraform.tfvars" "$root/scripts/staging.sh" azure down
rm -f "$staging_dir/plan.bin"

# ---------------------------------------------------------------- 10. the sandbox stack
step "10. GitHub's trust and the nightly checks' resources (tofu/live/azure-sandbox)"
tofu -chdir="$sandbox_dir" init -input=false -backend-config=backend.hcl >/dev/null
tofu -chdir="$sandbox_dir" plan -input=false -out=plan.bin >/dev/null
summary=$(plan_summary "$sandbox_dir")
say "plan: $summary"
case "$summary" in *" 0 to destroy or replace") ;; *) say "read it: tofu -chdir=tofu/live/azure-sandbox show plan.bin" ;; esac
if [ "$summary" != "0 to add, 0 to change, 0 to destroy or replace" ]; then
  confirm "Apply it?"
  tofu -chdir="$sandbox_dir" apply -input=false plan.bin
fi
rm -f "$sandbox_dir/plan.bin"

# ---------------------------------------------------------------- 11. GitHub secrets
step "11. Actions secrets (secrets, not variables: the repositories' run logs are public)"
save() { # output repo
  tofu -chdir="$sandbox_dir" output -json "$1" | jq -r 'to_entries[] | "\(.key)\t\(.value)"' |
    while IFS=$'\t' read -r key value; do
      gh secret set "$key" -R "$org/$2" -b "$value" >/dev/null
      say "  $org/$2: $key"
    done
}
save agentic_sdlc_secrets agentic-sdlc
save platform_foundation_secrets platform-foundation

step "Done"
[ -z "$budgets_missing" ] || say "Budgets still to add:$budgets_missing (Azure's cost service wasn't answering yet): run this again in an hour."
say "Keep tofu/live/azure-staging/{terraform.tfvars,backend.hcl} and"
say "tofu/live/azure-sandbox/{terraform.tfvars,backend.hcl} in your password manager."
say "The nightly Azure checks run from tonight (agentic-sdlc, cloud-conformance)."
