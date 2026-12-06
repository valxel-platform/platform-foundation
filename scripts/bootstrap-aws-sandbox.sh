#!/usr/bin/env bash
# scripts/bootstrap-aws-sandbox.sh --budget-email <address> [options]
#
# AWS's staging and sandbox, first time (docs/staging-runs.md, setting it up), from your laptop, signed in to the
# management account, once tofu/live/aws-org has made the sandbox OU's three accounts
# (scripts/bootstrap-org.sh). Safe to run again: every apply shows its plan and asks first.
#
#   1. checks the tools and that you're signed in to the organization's management account
#   2. finds the three sandbox accounts (tofu/live/aws-org's account_ids, or the options below)
#   3. optionally gives an IAM Identity Center user AdministratorAccess on them (--sso-user)
#   4. writes tofu/live/aws-sandbox's terraform.tfvars and backend.hcl (state in the management
#      account's bucket; git ignores both files: keep copies in your password manager)
#   5. tofu/live/aws-staging, first apply, left down (scripts/staging.sh aws down), in the staging
#      account through OrganizationAccountAccessRole: its baseline (with the release role,
#      valxel-foundation-apply, only platform-foundation's `staging` environment may assume),
#      network, databases (then stopped), keys and archives; no cluster. Its state is in the
#      staging account's own bucket, which the release role can reach.
#   6. applies tofu/live/aws-sandbox: in the sandbox non-production account, GitHub's OIDC provider,
#      the nightly checks' role and test resources; in both sandbox accounts, valxel-release for the
#      release role; in the management account, the budget alert on the three accounts
#   7. saves what it prints as Actions secrets in <org>/agentic-sdlc and <org>/platform-foundation
#      (the values never leave your terminal)
#
# Options:
#   --budget-email E   who the budget alerts go to (required the first time)
#   --budget USD       monthly budget for the three accounts (default 150)
#   --sso-user U       an IAM Identity Center user name to give AdministratorAccess on the three
#   --staging ID, --nonprod ID, --prod ID   the accounts, if tofu/live/aws-org's outputs aren't at hand
#   --region R         default us-east-1
#   --domain D         the staging tool's DNS name (default staging-aws.valxel.com)
#   --admin-cidr C     who may reach the staging cluster's API (default: this machine's address, /32)
#   --github-org O     default valxel-platform
#   --yes              don't ask before applying
set -euo pipefail

budget_email="" budget=150 sso_user="" staging="" nonprod="" prod="" region=us-east-1
org=valxel-platform yes="" domain=staging-aws.valxel.com admin_cidr=""
while [ $# -gt 0 ]; do
  case "$1" in
    --budget-email) budget_email=$2; shift 2 ;;
    --budget) budget=$2; shift 2 ;;
    --sso-user) sso_user=$2; shift 2 ;;
    --staging) staging=$2; shift 2 ;;
    --nonprod) nonprod=$2; shift 2 ;;
    --prod) prod=$2; shift 2 ;;
    --region) region=$2; shift 2 ;;
    --domain) domain=$2; shift 2 ;;
    --admin-cidr) admin_cidr=$2; shift 2 ;;
    --github-org) org=$2; shift 2 ;;
    --yes) yes=1; shift ;;
    -h | --help) sed -n '2,/^set -euo/p' "$0" | sed '$d; s/^# \{0,1\}//'; exit 0 ;;
    *) echo "unknown option $1 (--help)" >&2; exit 2 ;;
  esac
done

root=$(cd "$(dirname "$0")/.." && pwd)
dir="$root/tofu/live/aws-sandbox"
staging_dir="$root/tofu/live/aws-staging"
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
for tool in aws tofu jq gh curl; do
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
if [ -z "$staging$nonprod$prod" ] && [ -f "$root/tofu/live/aws-org/backend.hcl" ]; then
  tofu -chdir="$root/tofu/live/aws-org" init -input=false -backend-config=backend.hcl >/dev/null
  ids=$(tofu -chdir="$root/tofu/live/aws-org" output -json account_ids 2>/dev/null || echo '{}')
  staging=$(jq -r '.staging // empty' <<<"$ids")
  nonprod=$(jq -r '.["sandbox-nonprod"] // empty' <<<"$ids")
  prod=$(jq -r '.["sandbox-prod"] // empty' <<<"$ids")
fi
[ -n "$staging" ] && [ -n "$nonprod" ] && [ -n "$prod" ] ||
  stop "can't find the three sandbox accounts in tofu/live/aws-org's outputs: add them there (docs/bootstrap.md, adding accounts later), or give --staging, --nonprod and --prod"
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

# ---------------------------------------------------------------- 5. the staging plane, left down
step "5. The staging plane (tofu/live/aws-staging), left down"
role="arn:aws:iam::$staging:role/OrganizationAccountAccessRole"
if [ ! -f "$staging_dir/backend.hcl" ]; then
  (
    creds=$(aws sts assume-role --role-arn "$role" --role-session-name bootstrap --query Credentials --output json)
    AWS_ACCESS_KEY_ID=$(jq -r .AccessKeyId <<<"$creds")
    AWS_SECRET_ACCESS_KEY=$(jq -r .SecretAccessKey <<<"$creds")
    AWS_SESSION_TOKEN=$(jq -r .SessionToken <<<"$creds")
    export AWS_ACCESS_KEY_ID AWS_SECRET_ACCESS_KEY AWS_SESSION_TOKEN
    unset AWS_PROFILE
    "$root/scripts/bootstrap-state.sh" aws-staging "$region" >/dev/null
  )
  # bootstrap-state.sh writes the backend for the account it ran in; reaching it from here goes
  # through the same role.
  printf 'assume_role = { role_arn = "%s" }\n' "$role" >>"$staging_dir/backend.hcl"
fi
say "tofu/live/aws-staging/backend.hcl: state in the staging account's bucket"
if [ ! -f "$staging_dir/terraform.tfvars" ]; then
  admin_cidr=${admin_cidr:-$(curl -fsS https://checkip.amazonaws.com | tr -d '[:space:]')/32}
  (umask 077 && sed -e "s|<staging account>|$staging|g" -e "s|staging-aws.valxel.com|$domain|g" \
    -e "s|^region .*|region          = \"$region\"|" "$staging_dir/terraform.tfvars.example" >"$staging_dir/terraform.tfvars" &&
    printf 'api_allowed_cidrs = ["%s"]\n' "$admin_cidr" >>"$staging_dir/terraform.tfvars")
  say "wrote tofu/live/aws-staging/terraform.tfvars (domain $domain, cluster API open to $admin_cidr)"
else
  say "keeping tofu/live/aws-staging/terraform.tfvars"
fi
tofu -chdir="$staging_dir" init -input=false -backend-config=backend.hcl >/dev/null
tofu -chdir="$staging_dir" plan -input=false -var mode=down -out=plan.bin >/dev/null
summary=$(tofu -chdir="$staging_dir" show -json plan.bin | jq -r '[.resource_changes[].change.actions | join("+")] |
  "\(map(select(. == "create")) | length) to add, \(map(select(. == "update")) | length) to change, \(map(select(test("delete"))) | length) to destroy or replace"')
rm -f "$staging_dir/plan.bin"
say "plan: $summary"
if [ "$summary" != "0 to add, 0 to change, 0 to destroy or replace" ]; then
  confirm "Apply it (about 20 minutes, mostly the databases; no cluster)?"
  LIFECYCLE=teardown "$root/scripts/staging.sh" aws down
fi

# ---------------------------------------------------------------- 6. apply
step "6. The nightly checks' and release run's way in, test resources, budget (tofu/live/aws-sandbox)"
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

# ---------------------------------------------------------------- 7. GitHub secrets
step "7. Actions secrets (secrets, not variables: the repositories' run logs are public)"
save() { # output repo
  tofu -chdir="$dir" output -json "$1" | jq -r 'to_entries[] | "\(.key)\t\(.value)"' |
    while IFS=$'\t' read -r key value; do
      gh secret set "$key" -R "$org/$2" -b "$value" >/dev/null
      say "  $org/$2: $key"
    done
}
save agentic_sdlc_secrets agentic-sdlc
save platform_foundation_secrets platform-foundation

step "Done"
say "Keep tofu/live/aws-sandbox/{terraform.tfvars,backend.hcl} and tofu/live/aws-staging/{terraform.tfvars,backend.hcl}"
say "in your password manager. For CI's staging runs, save aws-staging's as the staging environment's"
say "STAGING_AWS_TFVARS (without its assume_role_arn line) and STAGING_AWS_BACKEND (without its assume_role line)."
say "The nightly AWS checks run from tonight (agentic-sdlc, cloud-conformance). Their cost check needs"
say "member accounts allowed to use Cost Explorer: Billing and Cost Management, Cost Management"
say "preferences, in the management account."
