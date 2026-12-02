#!/usr/bin/env bash
# scripts/bootstrap-gcp-sandbox.sh --suffix <suffix> [options]
#
# Google Cloud's staging and sandbox, first time (docs/staging-runs.md, setting it up), from your
# laptop or Cloud Shell, once the three projects exist on a billing account. Safe to run again: it
# keeps settings files it already wrote, and every apply shows its plan and asks first.
#
#   1. checks the tools and your sign-ins (gcloud, its application-default credentials for OpenTofu,
#      gh), and asks you to sign in where one is missing
#   2. checks the three projects exist with billing on; makes the state bucket if it's missing
#   3. writes the two stacks' terraform.tfvars and backend.hcl (git ignores them: keep copies in your
#      password manager)
#   4. tofu/live/gcp-staging, first apply, left down (scripts/staging.sh gcp down): network, keys,
#      archives, identities, DNS and the database, which is then stopped; no cluster
#   5. tofu/live/gcp-sandbox: GitHub's keyless sign-in, the nightly checks' resources, the billing
#      export's dataset
#   6. saves what the sandbox stack prints as Actions secrets in <org>/agentic-sdlc and
#      <org>/platform-foundation (the values never leave your terminal)
#   7. reminds you of the one console step: the billing export
#
# Options:
#   --suffix S         the projects are <name>-staging-S, <name>-sandbox-nonprod-S, <name>-sandbox-prod-S
#                      and the state bucket <name>-tfstate-S
#   --name N           default valxel
#   --staging P, --nonprod P, --prod P, --bucket B   instead of the names --suffix gives
#   --domain D         the staging tool's DNS name (default sdlc.staging-gcp.<name>.com)
#   --region R         default us-central1
#   --admin-cidr C     who may reach the staging cluster's control plane (default: this machine's
#                      public address, /32)
#   --github-org O     default valxel-platform
#   --yes              don't ask before applying
set -euo pipefail

name=valxel suffix="" staging="" nonprod="" prod="" bucket="" domain="" region=us-central1
admin_cidr="" org=valxel-platform yes=""
while [ $# -gt 0 ]; do
  case "$1" in
    --suffix) suffix=$2; shift 2 ;;
    --name) name=$2; shift 2 ;;
    --staging) staging=$2; shift 2 ;;
    --nonprod) nonprod=$2; shift 2 ;;
    --prod) prod=$2; shift 2 ;;
    --bucket) bucket=$2; shift 2 ;;
    --domain) domain=$2; shift 2 ;;
    --region) region=$2; shift 2 ;;
    --admin-cidr) admin_cidr=$2; shift 2 ;;
    --github-org) org=$2; shift 2 ;;
    --yes) yes=1; shift ;;
    -h | --help) sed -n '2,/^set -euo/p' "$0" | sed '$d; s/^# \{0,1\}//'; exit 0 ;;
    *) echo "unknown option $1 (--help)" >&2; exit 2 ;;
  esac
done
if [ -n "$suffix" ]; then
  staging=${staging:-$name-staging-$suffix}
  nonprod=${nonprod:-$name-sandbox-nonprod-$suffix}
  prod=${prod:-$name-sandbox-prod-$suffix}
  bucket=${bucket:-$name-tfstate-$suffix}
fi
[ -n "$staging" ] && [ -n "$nonprod" ] && [ -n "$prod" ] && [ -n "$bucket" ] ||
  { echo "give --suffix, or --staging, --nonprod, --prod and --bucket (--help)" >&2; exit 2; }
domain=${domain:-sdlc.staging-gcp.$name.com}

root=$(cd "$(dirname "$0")/.." && pwd)
staging_dir="$root/tofu/live/gcp-staging"
sandbox_dir="$root/tofu/live/gcp-sandbox"
step() { printf '\n== %s\n' "$*" >&2; }
say() { printf '%s\n' "$*" >&2; }
stop() { say "stopped: $*"; exit 1; }
confirm() {
  [ -n "$yes" ] && return 0
  read -r -p "$1 [y/N] " answer </dev/tty
  case "$answer" in y | Y | yes) ;; *) stop "not applied; run this again when ready" ;; esac
}
sedi() { if sed --version >/dev/null 2>&1; then sed -i "$@"; else sed -i '' "$@"; fi; }  # GNU or macOS

# ---------------------------------------------------------------- 1. tools and sign-ins
step "1. Tools and sign-ins"
for tool in gcloud tofu jq gh curl; do
  command -v "$tool" >/dev/null || stop "needs $tool (Mac: brew install --cask google-cloud-sdk; brew install opentofu jq gh)"
done
if [ -z "$(gcloud auth list --filter=status:ACTIVE --format='value(account)' 2>/dev/null)" ]; then
  say "gcloud isn't signed in: opening the browser"
  gcloud auth login
fi
if ! gcloud auth application-default print-access-token >/dev/null 2>&1; then
  say "OpenTofu needs application-default credentials: opening the browser"
  gcloud auth application-default login
fi
gcloud auth application-default set-quota-project "$staging" >/dev/null 2>&1 || true
gcloud config set project "$staging" >/dev/null 2>&1
if ! gh auth status >/dev/null 2>&1; then
  say "gh isn't signed in"
  gh auth login
fi
say "signed in to Google Cloud as $(gcloud auth list --filter=status:ACTIVE --format='value(account)' | head -1), to GitHub as $(gh api user --jq .login)"

tmp=$(mktemp -d)
trap 'rm -rf "$tmp"' EXIT

# ---------------------------------------------------------------- 2. projects and the state bucket
step "2. Projects and the state bucket"
for p in "$staging" "$nonprod" "$prod"; do
  gcloud projects describe "$p" >/dev/null 2>&1 || stop "project $p doesn't exist or you can't see it (the runbook's Google Cloud steps 1 and 2)"
  # Cloud Billing's API meters gcloud's own shared project per minute, so it sometimes answers 429
  # (quota exceeded) for reasons that aren't yours: ask again a few times before deciding billing
  # is off.
  billed="" err=""
  for wait in 0 5 15 30; do
    sleep "$wait"
    if billed=$(gcloud billing projects describe "$p" --format='value(billingEnabled)' 2>"$tmp/billing.err"); then break; fi
    err=$(tail -1 "$tmp/billing.err")
    grep -q "429\|RESOURCE_EXHAUSTED\|Quota exceeded" "$tmp/billing.err" || break
  done
  [ "$billed" = True ] ||
    stop "project $p has no billing account (gcloud billing projects link $p --billing-account=...)${err:+; gcloud said: $err}"
  say "$p: ok"
done
if gcloud storage buckets describe "gs://$bucket" >/dev/null 2>&1; then
  say "gs://$bucket: ok"
else
  say "making gs://$bucket in $staging"
  gcloud storage buckets create "gs://$bucket" --project="$staging" --location=US \
    --uniform-bucket-level-access --public-access-prevention
  gcloud storage buckets update "gs://$bucket" --versioning >/dev/null
fi

# ---------------------------------------------------------------- 3. settings files
step "3. Settings files (git ignores them; keep copies in your password manager)"
umask 077
if [ ! -f "$staging_dir/terraform.tfvars" ]; then
  admin_cidr=${admin_cidr:-$(curl -4 -fsS https://ifconfig.me)/32}  # IPv4: firewalls here take no IPv6
  cat >"$staging_dir/terraform.tfvars" <<EOF
project = "$staging"
region  = "$region"
domain  = "$domain"
admin_cidrs = {
  admin = "$admin_cidr"
}
EOF
  say "wrote tofu/live/gcp-staging/terraform.tfvars (domain $domain, control plane open to $admin_cidr)"
else
  say "keeping tofu/live/gcp-staging/terraform.tfvars"
fi
[ -f "$staging_dir/backend.hcl" ] || printf 'bucket = "%s"\nprefix = "gcp-staging"\n' "$bucket" >"$staging_dir/backend.hcl"
if [ ! -f "$sandbox_dir/terraform.tfvars" ]; then
  owner_id=$(gh api "orgs/$org" --jq .id)
  sdlc_id=$(gh api "repos/$org/agentic-sdlc" --jq .id)
  pf_id=$(gh api "repos/$org/platform-foundation" --jq .id)
  cat >"$sandbox_dir/terraform.tfvars" <<EOF
staging_project = "$staging"
sandbox_projects = {
  nonprod = "$nonprod"
  prod    = "$prod"
}
region          = "$region"
github_owner_id = "$owner_id"
repository_ids = {
  agentic-sdlc        = "$sdlc_id"
  platform-foundation = "$pf_id"
}
staging_tool_service_account = "valxel-staging-tool@$staging.iam.gserviceaccount.com"
EOF
  say "wrote tofu/live/gcp-sandbox/terraform.tfvars ($org's numeric IDs from GitHub)"
else
  say "keeping tofu/live/gcp-sandbox/terraform.tfvars"
fi
[ -f "$sandbox_dir/backend.hcl" ] || printf 'bucket = "%s"\nprefix = "gcp-sandbox"\n' "$bucket" >"$sandbox_dir/backend.hcl"
umask 022

# ---------------------------------------------------------------- 4. the staging plane, left down
step "4. The staging plane (tofu/live/gcp-staging), left down"
tofu -chdir="$staging_dir" init -input=false -backend-config=backend.hcl >/dev/null
tofu -chdir="$staging_dir" plan -input=false -var mode=down -out=plan.bin >/dev/null
summary=$(tofu -chdir="$staging_dir" show -json plan.bin | jq -r '[.resource_changes[].change.actions | join("+")] |
  "\(map(select(. == "create")) | length) to add, \(map(select(. == "update")) | length) to change, \(map(select(test("delete"))) | length) to destroy or replace"')
say "plan: $summary"
case "$summary" in *" 0 to destroy or replace") ;; *) say "read it: tofu -chdir=tofu/live/gcp-staging show plan.bin" ;; esac
confirm "Apply it (about 15 minutes, mostly the database; no cluster)?"
LIFECYCLE=teardown TFVARS="$staging_dir/terraform.tfvars" "$root/scripts/staging.sh" gcp down
rm -f "$staging_dir/plan.bin"

# ---------------------------------------------------------------- 5. the sandbox stack
step "5. GitHub's trust and the nightly checks' resources (tofu/live/gcp-sandbox)"
tofu -chdir="$sandbox_dir" init -input=false -backend-config=backend.hcl >/dev/null
tofu -chdir="$sandbox_dir" plan -input=false -out=plan.bin >/dev/null
summary=$(tofu -chdir="$sandbox_dir" show -json plan.bin | jq -r '[.resource_changes[].change.actions | join("+")] |
  "\(map(select(. == "create")) | length) to add, \(map(select(. == "update")) | length) to change, \(map(select(test("delete"))) | length) to destroy or replace"')
say "plan: $summary"
case "$summary" in *" 0 to destroy or replace") ;; *) say "read it: tofu -chdir=tofu/live/gcp-sandbox show plan.bin" ;; esac
if [ "$summary" != "0 to add, 0 to change, 0 to destroy or replace" ]; then
  confirm "Apply it?"
  tofu -chdir="$sandbox_dir" apply -input=false plan.bin
fi
rm -f "$sandbox_dir/plan.bin"

# ---------------------------------------------------------------- 6. GitHub secrets
step "6. Actions secrets (secrets, not variables: the repositories' run logs are public)"
save() { # output repo
  tofu -chdir="$sandbox_dir" output -json "$1" | jq -r 'to_entries[] | "\(.key)\t\(.value)"' |
    while IFS=$'\t' read -r key value; do
      gh secret set "$key" -R "$org/$2" -b "$value" >/dev/null
      say "  $org/$2: $key"
    done
}
save agentic_sdlc_secrets agentic-sdlc
save platform_foundation_secrets platform-foundation

# ---------------------------------------------------------------- 7. the one console step
dataset=$(tofu -chdir="$sandbox_dir" output -json agentic_sdlc_secrets | jq -r .GCP_BILLING_DATASET)
step "7. Done, but for one console step"
say "Billing export, which no API can turn on: console.cloud.google.com/billing, Billing export,"
say "BigQuery export: turn on Standard usage cost and Detailed usage cost into project $nonprod,"
say "dataset ${dataset##*.} (${dataset})."
say ""
say "Keep these in your password manager: tofu/live/gcp-staging/{terraform.tfvars,backend.hcl},"
say "tofu/live/gcp-sandbox/{terraform.tfvars,backend.hcl}."
say "The nightly Google Cloud checks run from tonight (agentic-sdlc, cloud-conformance, 07:23 UTC)."
