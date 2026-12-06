#!/usr/bin/env bash
# scripts/bootstrap-org.sh [region]
#
# The AWS organization's plan, from the management account (docs/bootstrap.md, step 1). Safe to
# run again at any point, the first time or when adding accounts. It applies nothing: it ends with a
# plan for you to read and apply yourself.
#
#   1. checks who you're signed in as: the management account (or a new account that will become
#      it), not root if it can help it
#   2. makes the state bucket and backend.hcl (scripts/bootstrap-state.sh)
#   3. checks terraform.tfvars: no example emails left, no email of a closed account, no email used
#      twice
#   4. adopts what already exists instead of creating it again: an organization the console made
#      (IAM Identity Center makes one), and accounts listed in terraform.tfvars that already exist.
#      What the organization no longer holds (design D16) is forgotten, never closed or deleted:
#      the nonprod and prod OUs, and any account no longer in terraform.tfvars. An account listed
#      under a new key with its email as it was (nonprod repurposed as sandbox-nonprod) is moved in
#      the state, not made again
#   5. writes plan.bin and says whether it removes or replaces anything
set -euo pipefail

region=${1:-us-east-1}
root=$(cd "$(dirname "$0")/.." && pwd)
dir="$root/tofu/live/aws-org"
say() { printf '%s\n' "bootstrap-org: $*" >&2; }
stop() { say "$*"; exit 1; }
for tool in aws tofu jq; do command -v "$tool" >/dev/null || stop "needs $tool on the PATH (docs/bootstrap.md, before you start)"; done

# ---------------------------------------------------------------- 1. who you are
ident=$(aws sts get-caller-identity --output json 2>/dev/null) ||
  stop "not signed in to AWS: set AWS_PROFILE to your management account's profile (docs/bootstrap.md, before you start)"
account=$(jq -r .Account <<<"$ident")
arn=$(jq -r .Arn <<<"$ident")
say "signed in to account $account as $arn"
case "$arn" in
  *:root) say "WARNING: these are the root user's keys. They work, but delete them once the organization is up (Security credentials, Access keys) and use IAM Identity Center." ;;
esac

org=$(aws organizations describe-organization --output json 2>/dev/null | jq -c .Organization || true)
if [ -n "$org" ] && [ "$org" != null ]; then
  org_id=$(jq -r .Id <<<"$org")
  manager=$(jq -r .MasterAccountId <<<"$org")
  [ "$manager" = "$account" ] ||
    stop "account $account is a member of organization $org_id; sign in to its management account, $manager"
  say "organization $org_id exists; this is its management account"
else
  org_id=""
  say "no organization yet: the plan creates one, with this account as its management account"
fi

# ---------------------------------------------------------------- 2. state
"$root/scripts/bootstrap-state.sh" aws-org "$region" >&2

# ---------------------------------------------------------------- 3. terraform.tfvars
if [ ! -f "$dir/terraform.tfvars" ]; then
  cp "$dir/terraform.tfvars.example" "$dir/terraform.tfvars"
  stop "wrote tofu/live/aws-org/terraform.tfvars from the example: give every account a root email you own, then run this again"
fi
cmp -s "$dir/terraform.tfvars" "$dir/terraform.tfvars.example" &&
  stop "terraform.tfvars is still the example: give every account a root email you own, then run this again"

tofu -chdir="$dir" init -input=false -backend-config=backend.hcl >/dev/null
wanted=$(echo 'jsonencode(var.accounts)' | tofu -chdir="$dir" console -var-file=terraform.tfvars | jq -r 'fromjson')
existing=$( [ -n "$org_id" ] && aws organizations list-accounts --output json | jq -c '[.Accounts[] | {id: .Id, email: (.Email | ascii_downcase), name: .Name, status: .Status}]' || echo '[]')

examples=$(grep -o 'email *= *"[^"]*"' "$dir/terraform.tfvars.example" | sed 's/.*"\(.*\)"/\1/' | jq -R . | jq -sc 'map(ascii_downcase)')
problems=$(jq -r --argjson have "$existing" --argjson examples "$examples" '
  to_entries as $want
  | [ $want[] | select((.value.email | ascii_downcase) as $e | $examples | index($e)) | "\(.key): \(.value.email) is the example'"'"'s address; use one you own" ],
    [ $want[] | . as $w | $have[] | select(.email == ($w.value.email | ascii_downcase) and .status != "ACTIVE")
      | "\($w.key): \($w.value.email) belonged to closed account \(.id) (\(.name)); AWS won'"'"'t reuse it" ],
    [ $want | group_by(.value.email | ascii_downcase)[] | select(length > 1) | "\(map(.key) | join(", ")) share \(.[0].value.email); each account needs its own" ]
  | flatten | .[]' <<<"$wanted")
if [ -n "$problems" ]; then
  printf '  %s\n' "$problems" >&2
  stop "fix terraform.tfvars, then run this again"
fi

# ---------------------------------------------------------------- 4. adopt what exists
in_state() { tofu -chdir="$dir" state list 2>/dev/null | grep -qxF "$1"; }
if [ -n "$org_id" ] && ! in_state module.org.aws_organizations_organization.this; then
  say "adopting organization $org_id into the state"
  tofu -chdir="$dir" import -input=false -var-file=terraform.tfvars module.org.aws_organizations_organization.this "$org_id" >&2
fi

# What the organization no longer holds: out of the state, as it is in AWS. The OUs keep their
# guardrail policy and whatever accounts are still in them.
forget() {
  in_state "$1" || return 0
  say "forgetting $1 (it stays in AWS as it is)"
  tofu -chdir="$dir" state rm "$1" >/dev/null
}
for ou in nonprod prod; do
  forget "module.org.aws_organizations_policy_attachment.workloads[\"$ou\"]"
  forget "module.org.aws_organizations_organizational_unit.ou[\"$ou\"]"
done
# Accounts in the state that terraform.tfvars no longer lists: moved to the key that has the same
# email (repurposed), otherwise forgotten. Never closed.
tofu -chdir="$dir" show -json 2>/dev/null | jq -r '
  [.values.root_module.child_modules[]?.resources[]? | select(.type == "aws_organizations_account")]
  | .[] | "\(.index) \(.values.email | ascii_downcase) \(.values.id)"' |
while read -r key email id; do
  jq -e --arg k "$key" 'has($k)' <<<"$wanted" >/dev/null && continue
  from="module.org.aws_organizations_account.account[\"$key\"]"
  to=$(jq -r --arg e "$email" 'to_entries[] | select((.value.email | ascii_downcase) == $e) | .key' <<<"$wanted" | head -1)
  if [ -n "$to" ] && ! in_state "module.org.aws_organizations_account.account[\"$to\"]"; then
    say "account $id: $key becomes $to (same account, moved in the state)"
    tofu -chdir="$dir" state mv "$from" "module.org.aws_organizations_account.account[\"$to\"]" >/dev/null
  else
    forget "$from"
  fi
done

jq -r --argjson have "$existing" '
  to_entries[] | . as $w | $have[]
  | select(.status == "ACTIVE" and .email == ($w.value.email | ascii_downcase)) | "\($w.key) \(.id)"' <<<"$wanted" |
while read -r key id; do
  address="module.org.aws_organizations_account.account[\"$key\"]"
  if ! in_state "$address"; then
    say "adopting existing account $id as $key"
    tofu -chdir="$dir" import -input=false -var-file=terraform.tfvars "$address" "$id" >&2
  fi
done

# ---------------------------------------------------------------- 5. the plan
tofu -chdir="$dir" plan -input=false -var-file=terraform.tfvars -out=plan.bin >&2
summary=$(tofu -chdir="$dir" show -json plan.bin | jq -r '
  [.resource_changes[] | .change.actions | join("+")] as $a
  | "add \([$a[] | select(. == "create")] | length), change \([$a[] | select(. == "update")] | length), replace \([$a[] | select(test("delete\\+create|create\\+delete"))] | length), destroy \([$a[] | select(. == "delete")] | length)"')
removed=$(tofu -chdir="$dir" show -json plan.bin | jq -r '
  .resource_changes[] | select(.address == "module.org.aws_organizations_organization.this" and .change.actions == ["update"])
  | (.change.before.aws_service_access_principals - .change.after.aws_service_access_principals) | .[]')
say "plan: $summary"
if [ -n "$removed" ]; then
  say "WARNING: the plan switches off trusted services the organization uses: $(echo "$removed" | tr '\n' ' ')"
  say "add them to aws_service_access_principals in tofu/modules/org/main.tf (and a pull request) rather than apply this"
  exit 1
fi
case "$summary" in
  *"replace 0, destroy 0") say "nothing is removed or replaced. Read it (tofu -chdir=tofu/live/aws-org show plan.bin), then: tofu -chdir=tofu/live/aws-org apply plan.bin" ;;
  *) stop "the plan removes or replaces something: read it (tofu -chdir=tofu/live/aws-org show plan.bin) and don't apply until you know why" ;;
esac
