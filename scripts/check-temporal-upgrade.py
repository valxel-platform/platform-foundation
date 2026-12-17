#!/usr/bin/env python3
"""Temporal's upgrade rule (docs/temporal.md): its server and admin-tools images are the same version,
and a pull request moves them one minor version at most, up or (a rollback) down. Temporal supports
nothing else: each minor's schema change builds on the one before.

  scripts/check-temporal-upgrade.py [--base <commit>]    the files here, against <commit>'s
  scripts/check-temporal-upgrade.py --self-test
"""

from __future__ import annotations

import re
import subprocess
import sys

FILES = ("gitops/apps/temporal/base/server.yaml", "gitops/apps/temporal/base/schema.yaml")
IMAGE = re.compile(r"image:\s*temporalio/(server|admin-tools):(\d+)\.(\d+)\.(\d+)\b")


def versions(texts: list[str]) -> dict[str, tuple[int, int, int]]:
    found: dict[str, tuple[int, int, int]] = {}
    for text in texts:
        for name, *v in IMAGE.findall(text):
            found[name] = tuple(map(int, v))  # type: ignore[assignment]
    return found


def problems(head: dict, base: dict | None) -> list[str]:
    out = []
    if set(head) != {"server", "admin-tools"}:
        return [f"expected temporalio/server and temporalio/admin-tools in {', '.join(FILES)}, found {sorted(head)}"]
    if head["server"] != head["admin-tools"]:
        out.append(f"server {fmt(head['server'])} and admin-tools {fmt(head['admin-tools'])} must be the same version")
    if base and "server" in base:
        (bmaj, bmin, _), (hmaj, hmin, _) = base["server"], head["server"]
        if hmaj != bmaj or abs(hmin - bmin) > 1:
            out.append(f"server {fmt(base['server'])} -> {fmt(head['server'])}: one minor version at a time "
                       f"(the latest patch of each), as Temporal requires")
    return out


def fmt(v: tuple[int, int, int]) -> str:
    return ".".join(map(str, v))


def self_test() -> None:
    v = lambda s: tuple(map(int, s.split(".")))  # noqa: E731
    pair = lambda a, b=None: {"server": v(a), "admin-tools": v(b or a)}  # noqa: E731
    assert problems(pair("1.32.1"), None) == []
    assert problems(pair("1.33.0"), pair("1.32.1")) == []           # one minor up
    assert problems(pair("1.32.3"), pair("1.32.1")) == []           # a patch
    assert problems(pair("1.31.6"), pair("1.32.1")) == []           # a rollback, one minor
    assert problems(pair("1.34.0"), pair("1.32.1"))                 # skips 1.33
    assert problems(pair("2.0.0"), pair("1.32.1"))                  # a new major is planned by hand
    assert problems(pair("1.33.0", "1.32.1"), None)                 # images apart
    assert problems({"server": v("1.32.1")}, None)                  # admin-tools gone
    print("self-test passed")


def main(argv: list[str]) -> int:
    if argv == ["--self-test"]:
        self_test()
        return 0
    head = versions([open(f).read() for f in FILES])
    base = None
    if argv[:1] == ["--base"] and len(argv) == 2:
        shown = [subprocess.run(["git", "show", f"{argv[1]}:{f}"], capture_output=True, text=True) for f in FILES]
        base = versions([s.stdout for s in shown if s.returncode == 0]) or None
    found = problems(head, base)
    for p in found:
        print(f"::error::Temporal: {p}")
    if not found:
        print(f"Temporal {fmt(head['server'])}: images agree" + (f", one step from {fmt(base['server'])}" if base else ""))
    return 1 if found else 0


if __name__ == "__main__":
    sys.exit(main(sys.argv[1:]))
