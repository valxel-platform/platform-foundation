"""The Valxel SDLC tool's watchdog: notices when the tool can't say it's in trouble itself.

The tool tells its operator about its own problems (agentic-sdlc notify.operator: its health check,
its watcher's jobs). That needs the tool running. This runs beside it, in its own namespace, and
every minute asks the tool from outside, through its public address:

    /api/healthz          the API answers (the gateway, the route and an API pod all work)
    /api/healthz/watcher  the watcher's housekeeping is succeeding (if no replica runs the watcher,
                          nothing inside the tool notices that its jobs stopped)

Three failures in a row is a problem; one success ends it. It tells the operator on the same
channels as the tool, each on its own: a Slack or Teams webhook, PagerDuty (one alert per problem,
resolved when it's over) and email. Standard library only; it keeps no state but its memory.
"""

from __future__ import annotations

import json
import os
import smtplib
import sys
import time
import urllib.error
import urllib.request
from collections.abc import Callable
from email.message import EmailMessage

PAGERDUTY_EVENTS = "https://events.pagerduty.com/v2/enqueue"
FAILURES = 3


def probe(url: str, opener: Callable = urllib.request.urlopen) -> str:
    """'' when the endpoint answers ok; otherwise why not."""
    try:
        with opener(urllib.request.Request(url, headers={"Accept": "application/json"}), timeout=15) as r:
            body = json.loads(r.read().decode() or "{}")
    except urllib.error.HTTPError as exc:
        return f"HTTP {exc.code}"
    except (OSError, ValueError) as exc:
        return type(exc).__name__ + (f": {exc}" if str(exc) else "")
    if body.get("ok") is False:
        stale = ", ".join(str(s.get("job", s)) for s in body.get("stale") or []) if isinstance(body, dict) else ""
        return f"not ok{': ' + stale if stale else ''}"
    return ""


class Watchdog:
    def __init__(self, tool_url: str, env: dict, send: Callable[[str, dict], None] | None = None,
                 mail: Callable[[str, str, str], None] | None = None, opener: Callable = urllib.request.urlopen):
        self.base = tool_url.rstrip("/")
        self.env = env
        self.send = send or _post_json
        self.mail = mail or (lambda to, subject, text: _smtp(env, to, subject, text))
        self.opener = opener
        self.failures: dict[str, int] = {}
        self.open: set[str] = set()

    CHECKS = {
        "api": ("/api/healthz", "The Valxel SDLC tool isn't answering at {url}"),
        "watcher": ("/api/healthz/watcher", "The Valxel SDLC tool's watcher isn't doing its housekeeping"),
    }

    def tick(self) -> list[str]:
        """One round of checks; returns what it said."""
        said = []
        for name, (path, says) in self.CHECKS.items():
            if name == "watcher" and "api" in self.open:
                continue  # the API being down says it all
            why = probe(self.base + path, self.opener)
            if why:
                self.failures[name] = self.failures.get(name, 0) + 1
                if self.failures[name] >= FAILURES and name not in self.open:
                    self.open.add(name)
                    text = f"{says.format(url=self.base)} ({why}; {self.failures[name]} checks in a row)."
                    self.tell(name, text, resolved=False)
                    said.append(text)
            else:
                self.failures[name] = 0
                if name in self.open:
                    self.open.discard(name)
                    text = f"{says.format(url=self.base)}: works again."
                    self.tell(name, text, resolved=True)
                    said.append(text)
        return said

    def tell(self, name: str, text: str, *, resolved: bool) -> list[str]:
        """Every channel that is set, each on its own."""
        reached = []
        shown = f"Resolved: {text}" if resolved else text
        if hook := self.env.get("VALXEL_NOTIFY_WEBHOOK"):
            try:
                self.send(hook, {"text": shown})
                reached.append("webhook")
            except Exception as exc:  # the next channel still goes
                print(f"webhook: {type(exc).__name__}", file=sys.stderr)
        if key := self.env.get("VALXEL_OPERATOR_PAGERDUTY_KEY"):
            event = {"routing_key": key, "dedup_key": f"valxel-watchdog:{name}",
                     "event_action": "resolve" if resolved else "trigger"}
            if not resolved:
                event["payload"] = {"summary": text[:1000], "source": "valxel-watchdog", "severity": "critical",
                                    "component": "valxel-sdlc"}
            try:
                self.send(PAGERDUTY_EVENTS, event)
                reached.append("pagerduty")
            except Exception as exc:
                print(f"pagerduty: {type(exc).__name__}", file=sys.stderr)
        to = [a.strip() for a in self.env.get("VALXEL_OPERATOR_EMAIL", "").split(",") if a.strip()]
        if to and self.env.get("VALXEL_SMTP_HOST"):
            try:
                for address in to:
                    self.mail(address, ("Resolved: " if resolved else "") + "Valxel SDLC is down", shown)
                reached.append("email")
            except Exception as exc:
                print(f"email: {type(exc).__name__}", file=sys.stderr)
        print(json.dumps({"check": name, "resolved": resolved, "text": text, "reached": reached}))
        return reached


def _post_json(url: str, body: dict) -> None:
    req = urllib.request.Request(url, data=json.dumps(body).encode(), headers={"Content-Type": "application/json"})
    with urllib.request.urlopen(req, timeout=15) as r:  # noqa: S310 - the operator's webhook or PagerDuty
        r.read()


def _smtp(env: dict, to: str, subject: str, text: str) -> None:
    m = EmailMessage()
    m["From"], m["To"], m["Subject"] = env.get("VALXEL_SMTP_FROM", "valxel@localhost"), to, subject
    m.set_content(text)
    with smtplib.SMTP(env["VALXEL_SMTP_HOST"], int(env.get("VALXEL_SMTP_PORT") or 587), timeout=15) as s:
        s.starttls()
        if env.get("VALXEL_SMTP_USER"):
            s.login(env["VALXEL_SMTP_USER"], env.get("VALXEL_SMTP_PASSWORD", ""))
        s.send_message(m)


def main() -> int:
    dog = Watchdog(os.environ["TOOL_URL"], dict(os.environ))
    every = float(os.environ.get("EVERY_S", "60"))
    while True:
        dog.tick()
        time.sleep(every)


if __name__ == "__main__":
    sys.exit(main())
