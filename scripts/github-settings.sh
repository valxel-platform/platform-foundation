#!/usr/bin/env bash
# GitHub settings the clouds' trust depends on (fix 1, ADR 0008 in agentic-sdlc). Run from your
# terminal with an admin's gh login; CI checks the result (scripts/check-production-lock.py --settings).
#
#   scripts/github-settings.sh environments <reviewer login>[,<login>...]
#       Every environment a workflow runs in deploys from main only. Production ones (tools,
#       gcp-tools, azure-tools, prod) need one of the reviewers to approve each run. Add
#       PREVENT_SELF_REVIEW=true once there are two or more reviewers: with one, the person who
#       merged could never approve their own run.
#
#   scripts/github-settings.sh subject ref|default
#       The repository's OIDC subject template. ref: repo, context and ref, so every token's subject
#       names the branch (repo:...:environment:staging:ref:refs/heads/main). Switch to ref only after
#       the stacks accept both formats (github_subject_ref = "both", the default), and back to
#       default to undo.
#
# Bash 3.2 (macOS) safe.
set -euo pipefail

REPO="${GITHUB_REPOSITORY:-valxel-platform/platform-foundation}"
ROOT="$(cd "$(dirname "$0")/.." && pwd)"
PRODUCTION="tools gcp-tools azure-tools prod"

is_production() {
  case " $PRODUCTION " in *" $1 "*) return 0 ;; esac
  return 1
}

environments() {
  local logins="$1" reviewers="" login id env body policies
  for login in $(echo "$logins" | tr ',' ' '); do
    id="$(gh api "users/$login" --jq .id)"
    reviewers="${reviewers:+$reviewers,}{\"type\":\"User\",\"id\":$id}"
  done
  for env in $(python3 -c "
import importlib.util
s = importlib.util.spec_from_file_location('c', '$ROOT/scripts/check-production-lock.py')
c = importlib.util.module_from_spec(s); s.loader.exec_module(c)
print(' '.join(sorted(c.workflow_environments())))"); do
    body="{\"deployment_branch_policy\":{\"protected_branches\":false,\"custom_branch_policies\":true}"
    if is_production "$env"; then
      body="$body,\"reviewers\":[$reviewers],\"prevent_self_review\":${PREVENT_SELF_REVIEW:-false}"
    fi
    body="$body}"
    echo "$body" | gh api -X PUT "repos/$REPO/environments/$env" --input - >/dev/null
    # main, and nothing else.
    policies="$(gh api "repos/$REPO/environments/$env/deployment-branch-policies" \
      --jq '.branch_policies[] | "\(.id) \(.name) \(.type // "branch")"')"
    if ! echo "$policies" | grep -q " main branch$"; then
      gh api -X POST "repos/$REPO/environments/$env/deployment-branch-policies" \
        -f name=main -f type=branch >/dev/null
    fi
    echo "$policies" | while read -r pid name type; do
      [ -z "$pid" ] && continue
      if [ "$name $type" != "main branch" ]; then
        gh api -X DELETE "repos/$REPO/environments/$env/deployment-branch-policies/$pid" >/dev/null
        echo "  $env: removed $type $name"
      fi
    done
    if is_production "$env"; then echo "$env: main only, reviewers $logins"; else echo "$env: main only"; fi
  done
}

subject() {
  case "$1" in
    ref)
      echo '{"use_default":false,"include_claim_keys":["repo","context","ref"]}' |
        gh api -X PUT "repos/$REPO/actions/oidc/customization/sub" --input - >/dev/null
      ;;
    default)
      echo '{"use_default":true}' | gh api -X PUT "repos/$REPO/actions/oidc/customization/sub" --input - >/dev/null
      ;;
    *) echo "subject is ref or default" >&2; exit 2 ;;
  esac
  gh api "repos/$REPO/actions/oidc/customization/sub"
}

case "${1:-}" in
  environments) [ -n "${2:-}" ] || { echo "usage: $0 environments <reviewer login>[,...]" >&2; exit 2; }
                environments "$2" ;;
  subject) subject "${2:-}" ;;
  *) sed -n '2,17p' "$0"; exit 2 ;;
esac
