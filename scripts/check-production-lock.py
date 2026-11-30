#!/usr/bin/env python3
"""The production lock (docs/clouds.md): nothing reaches a cloud's production tool until that cloud's
repository variable is on.

  AWS           tofu/live/tools          environment tools        AWS_TOOLS_CI
  Google Cloud  tofu/live/gcp-tools      environment gcp-tools    GCP_TOOLS_CI
  Azure         tofu/live/azure-tools    environment azure-tools  AZURE_TOOLS_CI

Checks, failing CI with what is wrong:

1. Every workflow job that runs in a production environment, or applies a production stack, has an
   `if:` that requires that cloud's variable to be on.
2. No production identity is used outside its production job (GCP_PRODUCTION_*,
   AZURE_PRODUCTION_*, the tools account's valxel-foundation-apply).
3. On a pull request (--changed FILE...): a change to the tools cluster's pinned releases
   (gitops/clusters/tools/) fails while the cloud it runs on (CLOUD_PROVIDER, default aws) is
   locked, since merging it is what deploys it. The variables' values come from the environment
   (AWS_TOOLS_CI and so on, as CI passes them).

  scripts/check-production-lock.py [--changed FILE ...]
"""

from __future__ import annotations

import os
import re
import sys
from pathlib import Path

import yaml

ROOT = Path(__file__).resolve().parent.parent
LOCKS = {  # environment -> (stack directory, variable, cloud)
    "tools": ("tofu/live/tools", "AWS_TOOLS_CI", "aws"),
    "gcp-tools": ("tofu/live/gcp-tools", "GCP_TOOLS_CI", "gcp"),
    "azure-tools": ("tofu/live/azure-tools", "AZURE_TOOLS_CI", "azure"),
}
PROD_IDENTITY = re.compile(r"GCP_PRODUCTION_|AZURE_PRODUCTION_|AWS_ACCOUNT_TOOLS\b")
APPLY = re.compile(r"\btofu\s+apply\b|staging\.sh|terraform\s+apply")


def _expand(value: str, matrix: dict) -> list[str]:
    """A string with ${{ matrix.x }} in it, for each value x takes."""
    m = re.search(r"\$\{\{\s*matrix\.(\w+)\s*\}\}", value)
    if not m:
        return [value]
    values = matrix.get(m.group(1)) or []
    return [value.replace(m.group(0), str(v)) for v in values] if isinstance(values, list) else [value]


def check_workflows() -> list[str]:
    problems = []
    for path in sorted((ROOT / ".github/workflows").glob("*.y*ml")):
        doc = yaml.safe_load(path.read_text()) or {}
        for name, job in (doc.get("jobs") or {}).items():
            where = f"{path.name}: job {name}"
            matrix = ((job.get("strategy") or {}).get("matrix") or {})
            env = job.get("environment") or ""
            env = env.get("name", "") if isinstance(env, dict) else str(env)
            cond = str(job.get("if") or "")
            text = yaml.safe_dump(job)
            applies = bool(APPLY.search(text))
            reached = set()
            for e in _expand(env, matrix):
                if e in LOCKS:
                    reached.add(e)
            for e, (stack, _, _) in LOCKS.items():
                for wd in re.findall(r"working-directory:\s*(\S+)", text):
                    if applies and stack in _expand(wd, matrix):
                        reached.add(e)
            for e in sorted(reached):
                var = LOCKS[e][1]
                if not re.search(rf"vars\.{var}\s*==\s*'on'", cond):
                    problems.append(f"{where} reaches production ({e}) without `if: ... vars.{var} == 'on'`")
            if PROD_IDENTITY.search(text) and not reached and applies:
                problems.append(f"{where} uses a production identity outside a locked production job")
    return problems


def check_changes(changed: list[str]) -> list[str]:
    cloud = os.environ.get("CLOUD_PROVIDER") or "aws"
    env = {c: e for e, (_, _, c) in LOCKS.items()}.get(cloud, "tools")
    var = LOCKS[env][1]
    if os.environ.get(var) == "on":
        return []
    touched = [f for f in changed if f.startswith("gitops/clusters/tools/")]
    if not touched:
        return []
    return [f"{', '.join(touched)}: the production tool on {cloud} is locked ({var} is off); merging this would "
            f"deploy it there. Turn {var} on when production is ready (docs/clouds.md)."]


def main(argv: list[str]) -> int:
    changed = argv[argv.index("--changed") + 1:] if "--changed" in argv else []
    problems = check_workflows() + check_changes(changed)
    for p in problems:
        print(f"production lock: {p}", file=sys.stderr)
    if not problems:
        locked = [f"{c} ({v})" for _, (_, v, c) in LOCKS.items() if os.environ.get(v) != "on"]
        print("production lock: holds" + (f"; locked: {', '.join(locked)}" if locked else "; every cloud unlocked"))
    return 1 if problems else 0


if __name__ == "__main__":
    sys.exit(main(sys.argv[1:]))
