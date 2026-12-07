#!/usr/bin/env bash
# scripts/bootstrap-gcp-org.sh --suffix <suffix> [options]
#
# Valxel's Google Cloud organization, first time (docs/bootstrap-gcp.md), from your laptop or Cloud
# Shell, signed in as an organization administrator. The counterpart of scripts/bootstrap-org.sh on
# AWS. Safe to run again: it keeps what exists, and the apply shows its plan and asks first.
#
#   1. checks the tools and your sign-ins (gcloud, its application default credentials, gh)
#   2. finds the organization and the billing account
#   3. checks you hold the organization roles the apply needs; offers to grant the missing ones
#   4. the admin project (<name>-admin-<suffix>): OpenTofu's state and the quota for organization
#      APIs, at the organization's root
#   5. checks what already runs against the guardrails (public or ACL buckets, Cloud SQL with a
#      public address), so enforcing them breaks nothing
#   6. writes tofu/live/gcp-org's terraform.tfvars and backend.hcl (git ignores them: keep copies in
#      your password manager)
#   7. links the security and tools projects to billing where the billing account's quota allows (a new account
#      takes only a few projects; the rest wait, and you ask Google for more), adopts the
#      organization policies Google already set (new organizations get some by default), then
#      applies tofu/live/gcp-org: folders security and platform; projects security and
#      tools with budget alerts, and workspaces; the organization policies; the audit log sink;
#      GitHub's promotion identity in the tools project
#   8. saves its outputs as Actions secrets in <org>/platform-foundation
#
# Options:
#   --suffix S          project IDs are <name>-<project>-S (the same suffix as staging is fine)
#   --org-id N          the organization (default: the only one you can see)
#   --billing-account B default: the only open one you can see
#   --name N            default valxel
#   --github-org O      default valxel-platform
#   --yes               don't ask before granting roles or applying
set -euo pipefail

suffix="" org_id="" billing="" name=valxel gh_org=valxel-platform yes=""
while [ $# -gt 0 ]; do
  case "$1" in
    --suffix) suffix=$2; shift 2 ;;
    --org-id) org_id=$2; shift 2 ;;
    --billing-account) billing=$2; shift 2 ;;
    --name) name=$2; shift 2 ;;
    --github-org) gh_org=$2; shift 2 ;;
    --yes) yes=1; shift ;;
    -h | --help) sed -n '2,/^set -euo/p' "$0" | sed '$d; s/^# \{0,1\}//'; exit 0 ;;
    *) echo "unknown option $1 (--help)" >&2; exit 2 ;;
  esac
done
[ -n "$suffix" ] || { echo "give --suffix, e.g. the one staging uses (--help)" >&2; exit 2; }

root=$(cd "$(dirname "$0")/.." && pwd)
dir="$root/tofu/live/gcp-org"
admin="$name-admin-$suffix"
bucket="$admin-tfstate"
step() { printf '\n== %s\n' "$*" >&2; }
say() { printf '%s\n' "$*" >&2; }
stop() { say "stopped: $*"; exit 1; }
confirm() {
  [ -n "$yes" ] && return 0
  read -r -p "$1 [y/N] " answer </dev/tty
  case "$answer" in y | Y | yes) ;; *) stop "nothing more done; run this again when ready" ;; esac
}
# Cloud Billing and Resource Manager sometimes answer 429 on gcloud's shared quota: try again.
retry() {
  local wait
  for wait in 0 5 15 30; do
    sleep "$wait"
    if "$@" 2>"$tmp/err"; then return 0; fi
    grep -q "429\|RESOURCE_EXHAUSTED\|Quota exceeded" "$tmp/err" || { cat "$tmp/err" >&2; return 1; }
  done
  cat "$tmp/err" >&2
  return 1
}
tmp=$(mktemp -d)
trap 'rm -rf "$tmp"' EXIT

# ---------------------------------------------------------------- 1. tools and sign-ins
step "1. Tools and sign-ins"
for tool in gcloud tofu jq gh; do
  command -v "$tool" >/dev/null || stop "needs $tool (Mac: brew install --cask google-cloud-sdk; brew install opentofu jq gh)"
done
me=$(gcloud auth list --filter=status:ACTIVE --format='value(account)' | head -1)
[ -n "$me" ] || { say "gcloud isn't signed in"; gcloud auth login; me=$(gcloud auth list --filter=status:ACTIVE --format='value(account)' | head -1); }
gcloud auth application-default print-access-token >/dev/null 2>&1 ||
  { say "OpenTofu signs in with application default credentials"; gcloud auth application-default login; }
gh auth status >/dev/null 2>&1 || { say "gh isn't signed in"; gh auth login; }
say "signed in to Google Cloud as $me, to GitHub as $(gh api user --jq .login)"

# ---------------------------------------------------------------- 2. organization and billing
step "2. Organization and billing account"
if [ -z "$org_id" ]; then
  orgs=$(gcloud organizations list --format='value(name.basename())')
  [ "$(printf '%s\n' "$orgs" | grep -c .)" = 1 ] || stop "you can see $(printf '%s\n' "$orgs" | grep -c .) organizations: give --org-id"
  org_id=$orgs
fi
org_name=$(gcloud organizations describe "$org_id" --format='value(displayName)') || stop "can't see organization $org_id"
if [ -z "$billing" ]; then
  accounts=$(retry gcloud billing accounts list --filter=open=true --format='value(name.basename())')
  [ "$(printf '%s\n' "$accounts" | grep -c .)" = 1 ] || stop "you can see $(printf '%s\n' "$accounts" | grep -c .) open billing accounts: give --billing-account"
  billing=$accounts
fi
say "organization $org_name ($org_id), billing account $billing"

# ---------------------------------------------------------------- 3. your roles
step "3. Your roles on the organization"
need=(roles/resourcemanager.folderAdmin roles/resourcemanager.projectCreator roles/orgpolicy.policyAdmin
  roles/logging.configWriter roles/iam.securityAdmin roles/billing.user)
have=$(gcloud organizations get-iam-policy "$org_id" --flatten=bindings[].members \
  --filter="bindings.members:user:$me" --format='value(bindings.role)')
missing=""  # a string: macOS's bash 3.2 calls an empty array unbound under set -u
for role in "${need[@]}"; do
  printf '%s\n' "$have" | grep -qx "$role" || printf '%s\n' "$have" | grep -qx roles/owner || missing="$missing $role"
done
if [ -n "$missing" ]; then
  say "missing:$missing"
  confirm "Grant them to $me on the organization (needs Organization Administrator)?"
  for role in $missing; do
    gcloud organizations add-iam-policy-binding "$org_id" --member="user:$me" --role="$role" --condition=None >/dev/null ||
      stop "couldn't grant $role: ask an Organization Administrator to"
  done
fi
say "you hold what the apply needs (budgets also need Billing Account Administrator or Costs Manager on $billing)"

# ---------------------------------------------------------------- 4. admin project
step "4. Admin project $admin"
if ! gcloud projects describe "$admin" >/dev/null 2>&1; then
  gcloud projects create "$admin" --organization="$org_id" --name="$name-admin" \
    --labels=valxel-managed-by=platform-foundation,valxel-stack=gcp-org >/dev/null
fi
[ "$(retry gcloud billing projects describe "$admin" --format='value(billingEnabled)')" = True ] ||
  retry gcloud billing projects link "$admin" --billing-account="$billing" >/dev/null
gcloud services enable --project="$admin" cloudresourcemanager.googleapis.com cloudbilling.googleapis.com \
  billingbudgets.googleapis.com orgpolicy.googleapis.com logging.googleapis.com iam.googleapis.com \
  iamcredentials.googleapis.com sts.googleapis.com serviceusage.googleapis.com storage.googleapis.com
if ! gcloud storage buckets describe "gs://$bucket" >/dev/null 2>&1; then
  gcloud storage buckets create "gs://$bucket" --project="$admin" --location=us \
    --uniform-bucket-level-access --public-access-prevention >/dev/null
  gcloud storage buckets update "gs://$bucket" --versioning >/dev/null
fi
gcloud auth application-default set-quota-project "$admin" >/dev/null 2>&1 || true
say "$admin, state in gs://$bucket"

# ---------------------------------------------------------------- 5. what runs, against the guardrails
step "5. What already runs, against the guardrails"
problems=0
for p in $(gcloud projects list --filter="lifecycleState:ACTIVE" --format='value(projectId)'); do
  if gcloud services list --project="$p" --enabled --filter=config.name=storage.googleapis.com --format='value(config.name)' 2>/dev/null | grep -q .; then
    while IFS=$'\t' read -r b uniform pap; do
      [ -n "$b" ] || continue
      [ "$uniform" = True ] || { say "  $p: bucket $b uses object ACLs (storage.uniformBucketLevelAccess keeps it, but no new ones)"; }
      [ "$pap" = enforced ] || [ "$pap" = inherited ] || { say "  $p: bucket $b allows public access: it stops being public"; problems=$((problems + 1)); }
    done < <(gcloud storage buckets list --project="$p" --format='value(name,uniform_bucket_level_access,public_access_prevention)' 2>/dev/null)
  fi
  if gcloud services list --project="$p" --enabled --filter=config.name=sqladmin.googleapis.com --format='value(config.name)' 2>/dev/null | grep -q .; then
    for i in $(gcloud sql instances list --project="$p" --filter='settings.ipConfiguration.ipv4Enabled=true' --format='value(name)' 2>/dev/null); do
      say "  $p: Cloud SQL $i has a public address: it keeps it, but can't be changed while it does"; problems=$((problems + 1))
    done
  fi
done
if [ "$problems" = 0 ]; then
  say "nothing the guardrails would change"
else
  confirm "$problems thing(s) above meet the guardrails. Go on anyway?"
fi

# ---------------------------------------------------------------- 6. settings files
step "6. Settings files (git ignores them; keep copies in your password manager)"
printf 'bucket = "%s"\nprefix = "gcp-org"\n' "$bucket" >"$dir/backend.hcl"
if [ ! -f "$dir/terraform.tfvars" ]; then
  (umask 077 && cat >"$dir/terraform.tfvars" <<EOF
org_id          = "$org_id"
admin_project   = "$admin"
billing_account = "$billing"
suffix          = "$suffix"
github_org      = "$gh_org"
github_owner_id = "$(gh api "orgs/$gh_org" --jq .id)"
repository_ids = {
  platform-foundation = "$(gh api "repos/$gh_org/platform-foundation" --jq .id)"
}
# monthly_budgets_usd  = { security = 20, tools = 400 }
# allowed_customer_ids = ["C0xxxxxxx"]   # only identities of your Workspace or Cloud Identity may be granted roles
# lock_audit_bucket    = true            # for good, once the retention is right
EOF
  )
  say "wrote tofu/live/gcp-org/terraform.tfvars"
else
  say "keeping tofu/live/gcp-org/terraform.tfvars"
fi

# ---------------------------------------------------------------- 7. billing, adoption, apply
step "7. The organization (tofu/live/gcp-org)"
tofu -chdir="$dir" init -input=false -backend-config=backend.hcl >/dev/null

# Billing: link each project that exists, in order of need, until the billing account's quota
# stops it. The stack then keeps exactly those linked (billed_projects).
billed="" quota=""
for role in security tools; do
  p="$name-$role-$suffix"
  if ! gcloud projects describe "$p" >/dev/null 2>&1; then
    billed="$billed \"$role\","; continue # the apply makes it, billed
  fi
  if [ -z "$quota" ] && [ "$(retry gcloud billing projects describe "$p" --format='value(billingEnabled)')" != True ]; then
    if ! retry gcloud billing projects link "$p" --billing-account="$billing" >/dev/null 2>"$tmp/link.err"; then
      if grep -qi "billing quota" "$tmp/err" "$tmp/link.err" 2>/dev/null; then
        quota=1
      else
        cat "$tmp/link.err" >&2
        stop "couldn't link $p to billing"
      fi
    fi
  fi
  if [ "$(retry gcloud billing projects describe "$p" --format='value(billingEnabled)')" = True ]; then
    billed="$billed \"$role\","
  fi
done
grep -v '^billed_projects' "$dir/terraform.tfvars" >"$tmp/tfvars" && cat "$tmp/tfvars" >"$dir/terraform.tfvars"
printf 'billed_projects = [%s ]\n' "${billed%,}" >>"$dir/terraform.tfvars"
if [ -n "$quota" ]; then
  say "billing account $billing is at its project quota: billed now:${billed%,}"
  say "  ask Google for more (https://support.google.com/code/contact/billing_quota_increase, usually a day"
  say "  or two), then run this again: the rest join billing, and the audit logs start once security has it"
fi

# A failed create (the billing link) leaves a project marked for replacement; the project is fine.
# (workspaces holds only service accounts and needs no billing: agentic-sdlc ADR 0014.)
# What the organization no longer holds (design D16): an earlier version's nonprod and prod
# folders, projects and budgets. Out of the state, as they are in Google Cloud: nothing is deleted.
for role in nonprod prod; do
  for key in "google_billing_budget.projects[\"$role\"]" "google_project.projects[\"$role\"]" "google_folder.folders[\"$role\"]"; do
    tofu -chdir="$dir" state list 2>/dev/null | grep -qxF "module.org.$key" || continue
    tofu -chdir="$dir" state rm "module.org.$key" >/dev/null
    say "forgot $key (it stays in Google Cloud as it is)"
  done
  if gcloud projects describe "$name-$role-$suffix" >/dev/null 2>&1; then
    say "$name-$role-$suffix is no longer the organization's: to make it the sandbox customer's, move it to the sandbox"
    say "  folder (gcloud projects move $name-$role-$suffix --folder <sandbox folder>) and give it to"
    say "  scripts/bootstrap-gcp-sandbox.sh as --$role"
  fi
done

for role in security tools workspaces; do
  tofu -chdir="$dir" untaint "module.org.google_project.projects[\"$role\"]" >/dev/null 2>&1 || true
done

# Organization policies Google already set: adopted, not made again.
for c in iam.disableServiceAccountKeyCreation iam.disableServiceAccountKeyUpload \
  iam.automaticIamGrantsForDefaultServiceAccounts storage.publicAccessPrevention storage.uniformBucketLevelAccess \
  compute.requireOsLogin compute.skipDefaultNetworkCreation compute.disableSerialPortAccess sql.restrictPublicIp \
  gcp.resourceLocations iam.allowedPolicyMemberDomains; do
  case "$c" in
    gcp.resourceLocations) key='module.org.google_org_policy_policy.locations' ;;
    iam.allowedPolicyMemberDomains) key='module.org.google_org_policy_policy.domains[0]' ;;
    *) key="module.org.google_org_policy_policy.boolean[\"$c\"]" ;;
  esac
  tofu -chdir="$dir" state list 2>/dev/null | grep -qxF "$key" && continue
  # Try it: the import itself says whether the policy exists (asking gcloud first depends on its
  # quota project having the Org Policy API on).
  if tofu -chdir="$dir" import -input=false -no-color "$key" "organizations/$org_id/policies/$c" >"$tmp/import" 2>&1; then
    say "adopted Google's existing $c"
  elif ! grep -qiE "non-existent|not found|does not exist|404|count = 0|not in configuration|instance key" "$tmp/import"; then
    cat "$tmp/import" >&2
    stop "couldn't adopt $c"
  fi
done
tofu -chdir="$dir" plan -input=false -out=plan.bin >/dev/null
summary=$(tofu -chdir="$dir" show -json plan.bin | jq -r '[.resource_changes[].change.actions | join("+")] |
  "\(map(select(. == "create")) | length) to add, \(map(select(. == "update")) | length) to change, \(map(select(test("delete"))) | length) to destroy or replace"')
say "plan: $summary"
say "read it: tofu -chdir=tofu/live/gcp-org show plan.bin"
if [ "$summary" != "0 to add, 0 to change, 0 to destroy or replace" ]; then
  confirm "Apply it?"
  tofu -chdir="$dir" apply -input=false plan.bin
fi
rm -f "$dir/plan.bin"

# ---------------------------------------------------------------- 8. GitHub secrets
step "8. Actions secrets (secrets, not variables: the repository's run logs are public)"
tofu -chdir="$dir" output -json platform_foundation_secrets | jq -r 'to_entries[] | select(.value != null) | "\(.key)\t\(.value)"' |
  while IFS=$'\t' read -r key value; do
    gh secret set "$key" -R "$gh_org/platform-foundation" -b "$value" >/dev/null
    say "  $gh_org/platform-foundation: $key"
  done

step "Done"
tofu -chdir="$dir" output -json projects | jq -r 'to_entries[] | "  \(.key): \(.value)"' >&2
say "Keep tofu/live/gcp-org/{terraform.tfvars,backend.hcl} in your password manager."
say "By hand, once: Security Command Center, Standard tier (console, Security, Security Command Center,"
say "organization $org_name: free). And give your team roles on the folders, by group where you can."
