#!/usr/bin/env python3
"""The platform's heartbeats (gitops/apps/valxel-watchdog): one line per component that answers its
health check, a different word for one that doesn't, and overlays whose names the alarms can tell
apart."""

from __future__ import annotations

import importlib.util
import io
import json
import re
import unittest
import urllib.error
from pathlib import Path

HERE = Path(__file__).resolve().parent.parent
APP = HERE / "gitops/apps/valxel-watchdog"
spec = importlib.util.spec_from_file_location("watchdog", APP / "base/watchdog.py")
wd = importlib.util.module_from_spec(spec)
spec.loader.exec_module(wd)


def component(states: dict[str, str]):
    """Health endpoints by host: up, 502, down or stale."""

    def open_(req, timeout=None):
        state = states[req.full_url.split("/")[2]]
        if state == "down":
            raise urllib.error.URLError("connection refused")
        if state == "502":
            raise urllib.error.HTTPError(req.full_url, 502, "bad gateway", {}, io.BytesIO(b""))
        if state == "stale":
            return io.BytesIO(json.dumps({"ok": False, "stale": [{"job": "upkeep"}]}).encode())
        return io.BytesIO(b'{"status": "OK"}')

    return open_


def overlay(name: str) -> dict[str, str]:
    text = (APP / name / "kustomization.yaml").read_text()
    return json.loads(text.split("HEARTBEATS=", 1)[1].split("\n\n", 1)[0].replace("\n        ", "\n"))


class Heartbeats(unittest.TestCase):
    def test_one_line_per_component_and_failures_never_count(self) -> None:
        checks = {"grafana": "http://grafana/api/health", "sdlc-watcher": "https://sdlc/api/healthz/watcher",
                  "langfuse": "http://langfuse/api/public/health", "agent-traces": "http://collector:13133/"}
        lines = wd.tick(checks, component({"grafana": "up", "sdlc": "stale", "langfuse": "502",
                                           "collector:13133": "down"}))
        self.assertEqual(lines[0], "heartbeat=grafana")
        self.assertEqual(lines[1], "heartbeat-failed=sdlc-watcher not ok: upkeep")
        self.assertEqual(lines[2], "heartbeat-failed=langfuse HTTP 502")
        self.assertTrue(lines[3].startswith("heartbeat-failed=agent-traces URLError"))
        # What the alarms match: only a healthy component's own line.
        self.assertEqual([x for x in lines if re.search(r"\bheartbeat=", x)], ["heartbeat=grafana"])

    def test_the_overlays_names_are_ones_the_alarms_can_tell_apart(self) -> None:
        for name in ("tools", "plane"):
            checks = overlay(name)
            self.assertTrue(checks, name)
            for a in checks:
                self.assertRegex(a, r"^[a-z][a-z0-9-]+$")
                self.assertFalse([b for b in checks if b != a and b.startswith(a)], f"{a} starts another name")
        self.assertIn("sdlc-api", overlay("tools"))
        self.assertIn("product-traces", overlay("plane"))


class Relay(unittest.TestCase):
    """The Platform organization's alerts become event lines the cloud's event alarm matches."""

    def test_a_firing_alert_is_an_event_line_and_a_resolved_one_isnt(self) -> None:
        import contextlib
        out = io.StringIO()
        with contextlib.redirect_stdout(out):
            lines = wd.relay({"alerts": [
                {"status": "firing", "labels": {"alertname": "audit-overdue", "severity": "critical"}},
                {"status": "resolved", "labels": {"alertname": "audit-overdue"}},
            ]})
        self.assertEqual(lines, ["event=platform-alert alertname=audit-overdue severity=critical",
                                 "platform-alert-resolved alertname=audit-overdue"])
        self.assertNotIn("event=", lines[1])
        self.assertEqual(out.getvalue().splitlines(), lines)

    def test_only_names_and_severities_reach_the_line(self) -> None:
        import contextlib
        with contextlib.redirect_stdout(io.StringIO()):
            (line,) = wd.relay({"alerts": [{"status": "firing", "labels": {
                "alertname": "x\nheartbeat=sdlc-api", "severity": "a b", "summary": "secret"}}]})
            self.assertEqual(line, "event=platform-alert alertname=unknown severity=unknown")
            self.assertEqual(wd.relay({"alerts": "nope"}), [])
            self.assertEqual(wd.relay(["not", "a", "dict"]), [])

    def test_the_relay_listens_only_in_the_tools_cluster_and_only_for_grafana(self) -> None:
        import subprocess
        tools = subprocess.run(["kustomize", "build", str(APP / "tools")], capture_output=True, text=True, check=True)
        plane = subprocess.run(["kustomize", "build", str(APP / "plane")], capture_output=True, text=True, check=True)
        def env(out):
            (dep,) = [d for d in out.split("\n---\n") if "kind: Deployment" in d]
            return "name: RELAY_PORT" in dep
        self.assertTrue(env(tools.stdout))
        self.assertFalse(env(plane.stdout))
        self.assertIn("kubernetes.io/metadata.name: grafana", tools.stdout)
        self.assertNotIn("kind: NetworkPolicy", plane.stdout)


if __name__ == "__main__":
    unittest.main()
