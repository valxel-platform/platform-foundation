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

With RELAY_PORT set (the tools cluster), it also relays the Platform organization's alerts in
Grafana (the tool's own SLOs, ADR 0013) to the same cloud alarms: Grafana's contact point posts
its webhook here, and each firing alert becomes one line

    event=platform-alert alertname=<name> severity=<severity>

which an event alarm (tofu/modules/heartbeats-*) sends to the operator, never through the tool. A
resolved one is `platform-alert-resolved alertname=<name>`, which no alarm matches. Only Grafana's
namespace may post (the overlay's NetworkPolicy), and only names and severities reach the line.
"""

from __future__ import annotations

import json
import os
import re
import sys
import threading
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


SAFE = re.compile(r"[a-z0-9][a-z0-9-]{0,62}")
MAX_BODY = 1 << 20


def _safe(value) -> str:
    """A label as it may appear on the line: lowercase letters, digits and dashes, else 'unknown'."""
    v = str(value or "").strip().lower()
    return v if SAFE.fullmatch(v) else "unknown"


def relay(payload: dict) -> list[str]:
    """Grafana's webhook (Alertmanager's shape): one line per alert, printed and returned."""
    lines = []
    for alert in payload.get("alerts") or [] if isinstance(payload, dict) else []:
        if not isinstance(alert, dict):
            continue
        labels = alert.get("labels") if isinstance(alert.get("labels"), dict) else {}
        name, severity = _safe(labels.get("alertname")), _safe(labels.get("severity"))
        if alert.get("status") == "resolved":
            lines.append(f"platform-alert-resolved alertname={name}")
        else:
            lines.append(f"event=platform-alert alertname={name} severity={severity}")
    for line in lines:
        print(line, flush=True)
    return lines


def serve_relay(port: int):
    from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer

    class Handler(BaseHTTPRequestHandler):
        def do_POST(self):  # noqa: N802 - http.server's name
            size = int(self.headers.get("content-length") or 0)
            if self.path != "/grafana" or not 0 < size <= MAX_BODY:
                self.send_response(404 if self.path != "/grafana" else 413)
                self.end_headers()
                return
            try:
                relay(json.loads(self.rfile.read(size)))
            except ValueError:
                self.send_response(400)
                self.end_headers()
                return
            self.send_response(200)
            self.end_headers()

        def log_message(self, *args):
            pass

    server = ThreadingHTTPServer(("0.0.0.0", port), Handler)  # noqa: S104 - the pod's port, Grafana only
    threading.Thread(target=server.serve_forever, name="relay", daemon=True).start()
    return server


def main() -> int:
    checks = json.loads(os.environ["HEARTBEATS"])
    if os.environ.get("RELAY_PORT"):
        serve_relay(int(os.environ["RELAY_PORT"]))
    every = float(os.environ.get("EVERY_S", "60"))
    while True:
        tick(checks)
        time.sleep(every)


if __name__ == "__main__":
    sys.exit(main())
