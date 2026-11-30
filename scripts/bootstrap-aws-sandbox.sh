#!/usr/bin/env bash
# scripts/bootstrap-aws-sandbox.sh --budget-email <address> [options]
#
# AWS's sandbox, first time (docs/staging-runs.md, setting it up), from your laptop, signed in to the
# management account, once tofu/live/org has made the sandbox OU's three accounts
# (scripts/bootstrap-org.sh). Safe to run again: every apply shows its plan and asks first.
#
#   1. checks the tools and that you're signed in to the organization's management account
#   2. finds the three sandbox accounts (tofu/live/org's account_ids, or the options below)
#   3. optionally gives an IAM Identity Center user AdministratorAccess on them (--sso-user)
#   4. writes tofu/live/aws-sandbox's terraform.tfvars and backend.hcl (state in the management
#      account's bucket; git ignores both files: keep copies in your password manager)
#   5. applies tofu/live/aws-sandbox: in the sandbox non-production account, GitHub's OIDC provider,
#      the nightly checks' role and test resources; in the management account, the budget alert on
#      the three accounts
#   6. saves what it prints as Actions secrets in <org>/agentic-sdlc (the values never leave your
#      terminal)
#
# The AWS staging plane itself comes with tofu/live/aws-staging (CP-133).
#
# Options:
#   --budget-email E   who the budget alerts go to (required the first time)
#   --budget USD       monthly budget for the three accounts (default 150)
#   --sso-user U       an IAM Identity Center user name to give AdministratorAccess on the three
#   --staging ID, --nonprod ID, --prod ID   the accounts, if tofu/live/org's outputs aren't at hand
#   --region R         default us-east-1
#   --github-org O     default valxel-platform
#   --yes              don't ask before applying
set -euo pipefail

budget_email="" budget=150 sso_user="" staging="" nonprod="" prod="" region=us-east-1
org=valxel-platform yes=""
while [ $# -gt 0 ]; do
  case "$1" in
    --budget-email) budget_email=$2; shift 2 ;;
    --budget) budget=$2; shift 2 ;;
    --sso-user) sso_user=$2; shift 2 ;;
    --staging) staging=$2; shift 2 ;;
    --nonprod) nonprod=$2; shift 2 ;;
    --prod) prod=$2; shift 2 ;;
    --region) region=$2; shift 2 ;;
    --github-org) org=$2; shift 2 ;;
    --yes) yes=1; shift ;;
    -h | --help) sed -n '2,/^set -euo/p' "$0" | sed '$d; s/^# \{0,1\}//'; exit 0 ;;
    *) echo "unknown option $1 (--help)" >&2; exit 2 ;;
  esac
done

root=$(cd "$(dirname "$0")/.." && pwd)
dir="$root/tofu/live/aws-sandbox"
step() { printf '\n== %s\n' "$*" >&2; }
say() { printf '%s\n' "$*" >&2; }
stop() { say "stopped: $*"; exit 1; }
confirm() {
  [ -n "$yes" ] && return 0
  read -r -p "$1 [y/N] " answer </dev/tty
  case "$answer" in y | Y | yes) ;; *) stop "not applied; run this again when ready" ;; esac
}

# ---------------------------------------------------------------- 1. tools and sign-in
step "1. Tools and sign-in"
for tool in aws tofu jq gh; do
  command -v "$tool" >/dev/null || stop "needs $tool (Mac: brew install awscli opentofu jq gh)"
done
account=$(aws sts get-caller-identity --query Account --output text 2>/dev/null) ||
  stop "not signed in to AWS: set AWS_PROFILE to the management account's profile (docs/bootstrap.md, before you start)"
manager=$(aws organizations describe-organization --query Organization.MasterAccountId --output text 2>/dev/null) ||
  stop "account $account has no organization: run scripts/bootstrap-org.sh first"
[ "$manager" = "$account" ] || stop "signed in to $account; sign in to the management account, $manager"
gh auth status >/dev/null 2>&1 || { say "gh isn't signed in"; gh auth login; }
say "signed in to the management account $account; to GitHub as $(gh api user --jq .login)"

# ---------------------------------------------------------------- 2. the sandbox accounts
step "2. The sandbox accounts"
if [ -z "$staging$nonprod$prod" ] && [ -f "$root/tofu/live/org/backend.hcl" ]; then
  tofu -chdir="$root/tofu/live/org" init -input=false -backend-config=backend.hcl >/dev/null
  ids=$(tofu -chdir="$root/tofu/live/org" output -json account_ids 2>/dev/null || echo '{}')
  staging=$(jq -r '.staging // empty' <<<"$ids")
  nonprod=$(jq -r '.["sandbox-nonprod"] // empty' <<<"$ids")
  prod=$(jq -r '.["sandbox-prod"] // empty' <<<"$ids")
fi
[ -n "$staging" ] && [ -n "$nonprod" ] && [ -n "$prod" ] ||
  stop "can't find the three sandbox accounts in tofu/live/org's outputs: add them there (docs/bootstrap.md, adding accounts later), or give --staging, --nonprod and --prod"
for id in "$staging" "$nonprod" "$prod"; do
  status=$(aws organizations describe-account --account-id "$id" --query Account.Status --output text 2>/dev/null) ||
    stop "account $id isn't in this organization"
  [ "$status" = ACTIVE ] || stop "account $id is $status"
done
say "staging $staging, sandbox-nonprod $nonprod, sandbox-prod $prod: active"

# ---------------------------------------------------------------- 3. Identity Center access
step "3. IAM Identity Center access"
if [ -n "$sso_user" ]; then
  read -r instance store < <(aws sso-admin list-instances --query 'Instances[0].[InstanceArn,IdentityStoreId]' --output text)
  [ -n "$instance" ] && [ "$instance" != None ] || stop "IAM Identity Center isn't enabled (docs/bootstrap.md, before you start)"
  user_id=$(aws identitystore list-users --identity-store-id "$store" \
    --filters "AttributePath=UserName,AttributeValue=$sso_user" --query 'Users[0].UserId' --output text)
  [ -n "$user_id" ] && [ "$user_id" != None ] || stop "no Identity Center user named $sso_user"
  admin_set=""
  for ps in $(aws sso-admin list-permission-sets --instance-arn "$instance" --query 'PermissionSets[]' --output text); do
    if [ "$(aws sso-admin describe-permission-set --instance-arn "$instance" --permission-set-arn "$ps" \
      --query PermissionSet.Name --output text)" = AdministratorAccess ]; then admin_set=$ps; fi
  done
  [ -n "$admin_set" ] || stop "no AdministratorAccess permission set in Identity Center (docs/bootstrap.md, before you start)"
  for id in "$staging" "$nonprod" "$prod"; do
    aws sso-admin create-account-assignment --instance-arn "$instance" --target-type AWS_ACCOUNT \
      --target-id "$id" --permission-set-arn "$admin_set" --principal-type USER --principal-id "$user_id" >/dev/null
    say "$sso_user: AdministratorAccess on $id"
  done
else
  say "skipped (--sso-user <name> gives a user AdministratorAccess on the three accounts)"
fi

# ---------------------------------------------------------------- 4. settings files
step "4. Settings files (git ignores them; keep copies in your password manager)"
"$root/scripts/bootstrap-state.sh" aws-sandbox "$region" >/dev/null
say "tofu/live/aws-sandbox/backend.hcl: state in the management account's bucket"
if [ ! -f "$dir/terraform.tfvars" ]; then
  [ -n "$budget_email" ] || stop "give --budget-email, who the budget alerts go to"
  (umask 077 && cat >"$dir/terraform.tfvars" <<EOF
accounts = {
  staging = "$staging"
  nonprod = "$nonprod"
  prod    = "$prod"
}
region             = "$region"
github_org         = "$org"
budget_email       = "$budget_email"
monthly_budget_usd = $budget
github_owner_id = "$(gh api "orgs/$org" --jq .id)"
repository_ids = {
  agentic-sdlc        = "$(gh api "repos/$org/agentic-sdlc" --jq .id)"
  platform-foundation = "$(gh api "repos/$org/platform-foundation" --jq .id)"
}
EOF
  )
  say "wrote tofu/live/aws-sandbox/terraform.tfvars"
else
  say "keeping tofu/live/aws-sandbox/terraform.tfvars"
fi

# ---------------------------------------------------------------- 5. apply
step "5. The nightly checks' way in and resources, and the budget (tofu/live/aws-sandbox)"
tofu -chdir="$dir" init -input=false -backend-config=backend.hcl >/dev/null
tofu -chdir="$dir" plan -input=false -out=plan.bin >/dev/null
summary=$(tofu -chdir="$dir" show -json plan.bin | jq -r '[.resource_changes[].change.actions | join("+")] |
  "\(map(select(. == "create")) | length) to add, \(map(select(. == "update")) | length) to change, \(map(select(test("delete"))) | length) to destroy or replace"')
say "plan: $summary"
case "$summary" in *" 0 to destroy or replace") ;; *) say "read it: tofu -chdir=tofu/live/aws-sandbox show plan.bin" ;; esac
if [ "$summary" != "0 to add, 0 to change, 0 to destroy or replace" ]; then
  confirm "Apply it?"
  tofu -chdir="$dir" apply -input=false plan.bin
fi
rm -f "$dir/plan.bin"

# ---------------------------------------------------------------- 6. GitHub secrets
step "6. Actions secrets (secrets, not variables: the repository's run logs are public)"
tofu -chdir="$dir" output -json agentic_sdlc_secrets | jq -r 'to_entries[] | "\(.key)\t\(.value)"' |
  while IFS=$'\t' read -r key value; do
    gh secret set "$key" -R "$org/agentic-sdlc" -b "$value" >/dev/null
    say "  $org/agentic-sdlc: $key"
  done

step "Done"
say "Keep tofu/live/aws-sandbox/{terraform.tfvars,backend.hcl} in your password manager."
say "The nightly AWS checks run from tonight (agentic-sdlc, cloud-conformance). Their cost check needs"
say "member accounts allowed to use Cost Explorer: Billing and Cost Management, Cost Management"
say "preferences, in the management account."
