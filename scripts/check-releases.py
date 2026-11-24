#!/usr/bin/env python3
"""Checks that every image Valxel builds runs pinned by digest (docs/runbooks/upgrades.md).

- No manifest under gitops/ names a ghcr.io/valxel-* image itself: it substitutes one from its
  cluster's releases.yaml (${sdlc_tool_image}, ...).
- Every value in a releases.yaml is <image>:<tag>@sha256:<digest>, from one of our organizations.

With --cosign it prints one line per pinned image, "<image@digest> <repository URL>", for CI to
check each signature with cosign against the repository's publish workflow.
"""

from __future__ import annotations

import re
import sys
from pathlib import Path

ROOT = Path(__file__).resolve().parent.parent
OURS = re.compile(r"ghcr\.io/valxel-[a-z-]+/")
PINNED = re.compile(
    r"^ghcr\.io/(?P<org>valxel-platform|valxel-shared-services)/(?P<repo>[a-z0-9-]+)"
    r":(?P<tag>[\w.-]+)@(?P<digest>sha256:[0-9a-f]{64})$"
)


def releases(path: Path) -> dict[str, str]:
    """The data of a releases.yaml ConfigMap: `  key: value` lines under `data:`."""
    values, in_data = {}, False
    for line in path.read_text().splitlines():
        if line.startswith("data:"):
            in_data = True
        elif in_data and re.match(r"^  [a-z_]+:", line):
            key, value = line.strip().split(":", 1)
            values[key] = value.strip()
        elif in_data and line and not line.startswith(" "):
            in_data = False
    return values


def main() -> int:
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
