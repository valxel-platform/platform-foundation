#!/usr/bin/env bash
# The AWS stacks are named like the other clouds' now: tofu/live/org, security and tools became
# aws-org, aws-security and aws-tools. Git moved the code; this moves what git doesn't track in a
# checkout made before the rename: each stack's terraform.tfvars and backend.hcl.
#
#   scripts/aws-layout-move.sh            # from the repository's root, after pulling the rename
#
# The state stays where it is: backend.hcl keeps its key (org/terraform.tfstate and so on), so the
# next `tofu init -backend-config=backend.hcl` finds the same state. The plan then shows only the
# rename's own change: aws-tools's apply role trusts the GitHub environment aws-tools, not tools.
# New installations get the new keys from scripts/bootstrap-state.sh. Safe to run again: it never
# overwrites a file already in the new folder.
set -euo pipefail
root=$(cd "$(dirname "$0")/.." && pwd)

moved=0
for pair in org:aws-org security:aws-security tools:aws-tools; do
  old="$root/tofu/live/${pair%%:*}"
  new="$root/tofu/live/${pair##*:}"
  [ -d "$old" ] || continue
  for f in terraform.tfvars backend.hcl; do
    [ -f "$old/$f" ] || continue
    if [ -e "$new/$f" ]; then
      echo "kept $new/$f; $old/$f is still there: compare them and remove the old one" >&2
      continue
    fi
    mv "$old/$f" "$new/$f"
    echo "moved tofu/live/${pair%%:*}/$f -> tofu/live/${pair##*:}/$f"
    moved=$((moved + 1))
  done
  # What's left is OpenTofu's cache (.terraform) and old plans: re-init makes them again.
  rm -rf "$old/.terraform" "$old/.terraform.lock.hcl" "$old"/plan.bin 2>/dev/null || true
  rmdir "$old" 2>/dev/null && echo "removed the empty tofu/live/${pair%%:*}" || true
done
[ "$moved" -gt 0 ] || echo "nothing to move: no terraform.tfvars or backend.hcl in the old folders"
echo "next, in each moved stack: tofu init -reconfigure -backend-config=backend.hcl && tofu plan (expect only the trust change on aws-tools)"
