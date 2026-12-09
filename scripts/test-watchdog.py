#!/usr/bin/env python3
"""The SDLC tool's watchdog (gitops/apps/valxel-watchdog/watchdog.py): three failures in a row page
the operator on every channel set, one success resolves it, and the API being down says it all."""

from __future__ import annotations

import importlib.util
import io
import json
import unittest
import urllib.error
from pathlib import Path

HERE = Path(__file__).resolve().parent.parent
spec = importlib.util.spec_from_file_location("watchdog", HERE / "gitops/apps/valxel-watchdog/watchdog.py")
wd = importlib.util.module_from_spec(spec)
spec.loader.exec_module(wd)

ALL = {"VALXEL_NOTIFY_WEBHOOK": "https://hooks.example.com/x", "VALXEL_OPERATOR_PAGERDUTY_KEY": "pd",
       "VALXEL_OPERATOR_EMAIL": "ops@example.com", "VALXEL_SMTP_HOST": "smtp.example.com"}


class Tool:
    """The tool's two health endpoints, each up or down."""

    def __init__(self) -> None:
        self.api, self.watcher = "up", "up"

    def __call__(self, req, timeout=None):
        path = req.full_url.split("example.com", 1)[1]
        state = self.api if path == "/api/healthz" else self.watcher
        if self.api == "down":
            raise urllib.error.URLError("connection refused")
        if state == "502":
            raise urllib.error.HTTPError(req.full_url, 502, "bad gateway", {}, io.BytesIO(b""))
        if path == "/api/healthz/watcher" and state == "stale":
            return io.BytesIO(json.dumps({"ok": False, "stale": [{"job": "upkeep"}]}).encode())
        return io.BytesIO(b'{"ok": true}')


class Watchdog(unittest.TestCase):
    def setUp(self) -> None:
        self.tool, self.sent, self.mails = Tool(), [], []
        self.dog = wd.Watchdog("https://sdlc.example.com/", ALL, send=lambda url, body: self.sent.append((url, body)),
                               mail=lambda to, subject, text: self.mails.append((to, subject)), opener=self.tool)

    def pages(self) -> list[tuple[str, str]]:
        return [(b["event_action"], b["dedup_key"]) for u, b in self.sent if u == wd.PAGERDUTY_EVENTS]

    def test_three_failures_page_once_and_a_success_resolves(self) -> None:
        self.tool.api = "502"
        self.assertEqual(self.dog.tick(), [])
        self.assertEqual(self.dog.tick(), [])
        [said] = self.dog.tick()
        self.assertIn("isn't answering at https://sdlc.example.com (HTTP 502; 3 checks in a row)", said)
        self.dog.tick()  # still down: said once
        self.assertEqual(self.pages(), [("trigger", "valxel-watchdog:api")])
        self.assertEqual([u for u, _ in self.sent], [ALL["VALXEL_NOTIFY_WEBHOOK"], wd.PAGERDUTY_EVENTS])
        self.assertEqual(self.mails, [("ops@example.com", "Valxel SDLC is down")])
        self.tool.api = "up"
        self.dog.tick()
        self.assertEqual(self.pages()[-1], ("resolve", "valxel-watchdog:api"))
        self.assertTrue(self.sent[-2][1]["text"].startswith("Resolved: "))

    def test_a_dead_watcher_is_noticed_from_outside(self) -> None:
        self.tool.watcher = "stale"
        for _ in range(3):
            self.dog.tick()
        self.assertEqual(self.pages(), [("trigger", "valxel-watchdog:watcher")])
        self.assertIn("upkeep", [b for u, b in self.sent if u == wd.PAGERDUTY_EVENTS][0]["payload"]["summary"])

    def test_when_the_api_is_down_the_watcher_isnt_paged_too(self) -> None:
        self.tool.api = "down"
        for _ in range(5):
            self.dog.tick()
        self.assertEqual(self.pages(), [("trigger", "valxel-watchdog:api")])

    def test_one_channel_down_doesnt_stop_the_others_and_none_set_sends_nothing(self) -> None:
        def flaky(url, body):
            if url != wd.PAGERDUTY_EVENTS:
                raise OSError("webhook down")
            self.sent.append((url, body))

        dog = wd.Watchdog("https://sdlc.example.com", ALL, send=flaky, mail=lambda *a: None, opener=self.tool)
        self.assertEqual(dog.tell("api", "x", resolved=False), ["pagerduty", "email"])
        quiet = wd.Watchdog("https://sdlc.example.com", {}, send=flaky, opener=self.tool)
        self.assertEqual(quiet.tell("api", "x", resolved=False), [])


if __name__ == "__main__":
    unittest.main()
