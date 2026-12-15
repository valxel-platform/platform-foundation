#!/usr/bin/env python3
"""Heartbeats for the platform's own components (docs/heartbeats.md).

Every minute this asks each component in HEARTBEATS ({"<name>": "<health URL>"}) whether it is
healthy and writes one line for each that is:

    heartbeat=<name>

and, for one that isn't, `heartbeat-failed=<name> <why>` (a different word, so it never counts).
The cluster's logs reach the cloud as every container's do, and one cloud alarm per component
(tofu/modules/heartbeats) tells the operator when its line has been missing for 10 minutes. The
same alarm covers this pod stopping and the cluster's logs no longer reaching the cloud: then every
line goes missing at once. A component's health is its own endpoint: whether it runs and answers,
not whether everything it sends arrives (plane-quiet in docs/grafana.md watches products' metrics
end to end). Standard library only; no state, no credentials.
"""

from __future__ import annotations

import json
import os
import sys
import time
import urllib.error
import urllib.request
from collections.abc import Callable


def probe(url: str, opener: Callable = urllib.request.urlopen) -> str:
    """'' when the endpoint answers ok; otherwise why not."""
    try:
        with opener(urllib.request.Request(url, headers={"Accept": "application/json"}), timeout=15) as r:
            body = json.loads(r.read().decode() or "{}")
    except urllib.error.HTTPError as exc:
        return f"HTTP {exc.code}"
    except (OSError, ValueError) as exc:
        return type(exc).__name__ + (f": {exc}" if str(exc) else "")
    if isinstance(body, dict) and body.get("ok") is False:
        stale = ", ".join(str(s.get("job", s)) for s in body.get("stale") or [])
        return f"not ok{': ' + stale if stale else ''}"
    return ""


def tick(checks: dict[str, str], opener: Callable = urllib.request.urlopen) -> list[str]:
    """One round: one line per component, printed and returned."""
    lines = []
    for name, url in checks.items():
        why = probe(url, opener)
        lines.append(f"heartbeat-failed={name} {why}" if why else f"heartbeat={name}")
    for line in lines:
        print(line, flush=True)
    return lines


def main() -> int:
    checks = json.loads(os.environ["HEARTBEATS"])
    every = float(os.environ.get("EVERY_S", "60"))
    while True:
        tick(checks)
        time.sleep(every)


if __name__ == "__main__":
    sys.exit(main())
