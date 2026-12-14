#!/usr/bin/env python3
"""Checks that every image Valxel builds runs pinned by digest (docs/runbooks/upgrades.md).

- No manifest under gitops/ names a ghcr.io/valxel-* image itself: it substitutes one from its
  cluster's releases.yaml (${sdlc_tool_image}, ...).
- Every value in a releases.yaml is <image>:<tag>@sha256:<digest>, from one of our organizations.

With --cosign it prints one line per pinned image, "<image@digest> <repository URL>", for CI to
check each signature with cosign against the repository's publish workflow.

For the release rehearsal's check (.github/workflows/rehearsal.yml):
  --rehearsal-key CURRENT CANDIDATE   the report's name for two releases.yaml files
  --rehearsal-summary REPORT          a report, as markdown
  --evals-verdict BODY NAME=REPORT... the evals' verdict (agentic-sdlc valxel_sdlc.release_evals): the
                                      production run's (the rehearsal's report) and the staging corpus
                                      run's; exits 1 below the bar unless BODY (the PR's description)
                                      has `Eval waiver: <reason>`
"""

from __future__ import annotations

import json
import re
import sys
from pathlib import Path

ROOT = Path(__file__).resolve().parent.parent
OURS = re.compile(r"ghcr\.io/valxel-[a-z-]+/")
PINNED = re.compile(
    r"^ghcr\.io/(?P<org>valxel-platform|valxel-shared-services|valxel-adoption)/(?P<repo>[a-z0-9-]+)"
    r":(?P<tag>[\w.-]+)@(?P<digest>sha256:[0-9a-f]{64})$"
)


def releases(path: Path) -> dict[str, str]:
    """The data of a releases.yaml ConfigMap: `  key: value` lines under `data:`."""
    return releases_text(path.read_text())


def releases_text(text: str) -> dict[str, str]:
    values, in_data = {}, False
    for line in text.splitlines():
        if line.startswith("data:"):
            in_data = True
        elif in_data and re.match(r"^  [a-z_]+:", line):
            key, value = line.strip().split(":", 1)
            values[key] = value.strip()
        elif in_data and line and not line.startswith(" "):
            in_data = False
    return values


def rehearsal_key(current: str, candidate: str) -> str:
    """A rehearsal report's name: the images running and the images proposed. The same as
    agentic-sdlc's valxel_sdlc.rehearsal.key, which names the report it writes; both repos' tests
    hold the same value for the same pins."""
    import hashlib

    def canon(text: str) -> str:
        return "\n".join(f"{k}={v}" for k, v in sorted(releases_text(text).items()))

    return hashlib.sha256(f"{canon(current)}\n--\n{canon(candidate)}".encode()).hexdigest()[:32]


def summary(report: dict) -> str:
    def short(image: str) -> str:
        return image.rsplit("/", 1)[-1][:40]

    lines = [f"### Release rehearsal: {'passed' if report['passed'] else 'failed'}", ""]
    for name, image in sorted(report.get("candidate", {}).items()):
        was = report.get("current", {}).get(name, "")
        if was != image:
            lines.append(f"- `{name}`: `{short(was)}` to `{short(image)}`")
    lines.append(f"- Schema changed: {'yes' if report.get('schema_changed') else 'no'}")
    for stmt in report.get("sql_added", [])[:10]:
        lines.append(f"  - added: `{stmt[:150]}`")
    for stmt in report.get("sql_removed", [])[:10]:
        lines.append(f"  - no longer run: `{stmt[:150]}`")
    lines += ["", "| Step | Result | Seconds | Detail |", "| --- | --- | --- | --- |"]
    for step in report.get("steps", []):
        detail = {k: v for k, v in step.items() if k not in ("step", "ok", "seconds")}
        lines.append(f"| {step['step']} | {'ok' if step['ok'] else 'FAILED'} | {step.get('seconds', '')} | "
                     f"{json.dumps(detail)[:300]} |")
    for step in report.get("missing", []):
        lines.append(f"| {step} | didn't run | | |")
    lines.append(f"\nCopy deleted: {report.get('copy_deleted')}. Finished {report.get('finished_at')}.")
    return "\n".join(lines)


WAIVER = re.compile(r"^\s*Eval waiver:\s*(?P<why>\S.{19,})$", re.I | re.M)


def evals_verdict(reports: dict[str, dict | None], body: str) -> tuple[bool, str]:
    """Whether the release may merge on its evals, and why, as markdown. Each run is at or above the
    bar, skipped (nothing that steers the models changed, or not set up), or below it; a run that
    failed counts as below. Below, only a person's written waiver in the PR lets it merge."""
    lines, below = ["### Evals", ""], []
    for name, report in reports.items():
        ev = (report or {}).get("evals") or {"state": "not_run"}
        state = ev.get("state", "not_run")
        if ev.get("markdown"):
            lines += [f"#### {name}", "", ev["markdown"].strip(), ""]
        else:
            lines.append(f"- {name}: {state.replace('_', ' ')}" + (f": {ev['reason']}" if ev.get("reason") else ""))
        if state in ("below_bar", "error"):
            below.append(name)
    waiver = WAIVER.search(body or "")
    if below and waiver:
        lines += ["", f"Below the bar ({', '.join(below)}), waived in the PR: {waiver['why'].strip()}"]
        return True, "\n".join(lines)
    if below:
        lines += ["", f"Below the bar: {', '.join(below)}. To merge anyway, the person merging writes "
                      "`Eval waiver: <reason>` (20 characters or more) in the PR's description."]
    return not below, "\n".join(lines)


def main() -> int:
    if sys.argv[1:2] == ["--evals-verdict"]:
        body = Path(sys.argv[2]).read_text() if Path(sys.argv[2]).exists() else ""
        reports = {}
        for arg in sys.argv[3:]:
            name, _, path = arg.partition("=")
            reports[name] = json.loads(Path(path).read_text()) if path and Path(path).exists() else None
        ok, text = evals_verdict(reports, body)
        print(text)
        return 0 if ok else 1
    if sys.argv[1:2] == ["--rehearsal-key"]:
        current, candidate = (Path(a).read_text() for a in sys.argv[2:4])
        print(rehearsal_key(current, candidate))
        return 0
    if sys.argv[1:2] == ["--rehearsal-summary"]:
        print(summary(json.loads(Path(sys.argv[2]).read_text())))
        return 0
    errors, pins = [], []
    for manifest in sorted((ROOT / "gitops").rglob("*.yaml")):
        if manifest.name == "releases.yaml":
            for key, value in releases(manifest).items():
                m = PINNED.match(value)
                if not m:
                    errors.append(f"{manifest.relative_to(ROOT)}: {key} is not <image>:<tag>@sha256:<digest>")
                else:
                    pins.append((value, f"https://github.com/{m['org']}/{m['repo']}"))
            continue
        for n, line in enumerate(manifest.read_text().splitlines(), 1):
            if not line.lstrip().startswith("#") and OURS.search(line):
                errors.append(
                    f"{manifest.relative_to(ROOT)}:{n}: names our image itself; "
                    "substitute it from the cluster's releases.yaml"
                )
    if errors:
        print("\n".join(errors), file=sys.stderr)
        return 1
    if "--cosign" in sys.argv:
        for image, repo in sorted(set(pins)):
            print(image, repo)
    else:
        print(f"{len(pins)} pinned images, none unpinned")
    return 0


if __name__ == "__main__":
    sys.exit(main())
