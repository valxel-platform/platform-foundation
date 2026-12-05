#!/usr/bin/env python3
"""Deletes Langfuse traces older than each project's retention (docs/retention.md).

Self-hosted Langfuse keeps traces until something deletes them; per-project retention is an
Enterprise feature. This job does the same nightly through Langfuse's public API, with each project's
own keys, following Langfuse's documented recipe: read observations a calendar month at a time
(GET /api/public/v2/observations, cursor paging), collect their trace ids, and delete them in batches
of 1,000 (DELETE /api/public/traces), each month once it has been read in full. Deleting a trace removes its observations and scores too.
Datasets and people's labels live elsewhere and are kept.

It walks back month by month from the cutoff and stops after EMPTY_MONTHS empty months in a row, or
at FLOOR (the installation's first day), whichever comes first. Deletion is asynchronous on
Langfuse's side; the next night's run picks up anything still listed.

Standard library only: urllib, json.
"""

from __future__ import annotations

import datetime as dt
import json
import os
import sys
import time
import urllib.error
import urllib.parse
import urllib.request
from collections.abc import Callable, Iterator

BATCH = 1000          # Langfuse's documented batch size for DELETE /api/public/traces
PAGE = 100            # observations per page, as in Langfuse's recipe
EMPTY_MONTHS = 3      # stop after this many empty months in a row


def month_start(d: dt.datetime) -> dt.datetime:
    return d.replace(day=1, hour=0, minute=0, second=0, microsecond=0)


def windows(cutoff: dt.datetime, floor: dt.datetime) -> Iterator[tuple[dt.datetime, dt.datetime]]:
    """[from, to) windows going back from the cutoff: the cutoff's partial month, then whole months."""
    end = cutoff
    while end > floor:
        start = month_start(end) if end != month_start(end) else month_start(end - dt.timedelta(days=1))
        start = max(start, floor)
        yield start, end
        end = start


def iso(d: dt.datetime) -> str:
    return d.astimezone(dt.timezone.utc).strftime("%Y-%m-%dT%H:%M:%S.000Z")


class Langfuse:
    def __init__(self, url: str, auth: str, opener: Callable = urllib.request.urlopen,
                 sleep: Callable[[float], None] = time.sleep) -> None:
        self.url, self.auth, self.open, self.sleep = url.rstrip("/"), auth, opener, sleep

    def call(self, method: str, path: str, query: dict | None = None, body: dict | None = None) -> dict:
        url = self.url + path + ("?" + urllib.parse.urlencode(query) if query else "")
        for attempt in range(6):
            req = urllib.request.Request(url, method=method,
                                         data=None if body is None else json.dumps(body).encode())
            req.add_header("Authorization", self.auth)
            req.add_header("Content-Type", "application/json")
            try:
                with self.open(req, timeout=60) as resp:
                    return json.loads(resp.read().decode() or "{}")
            except urllib.error.HTTPError as exc:
                if exc.code in (429, 502, 503, 504) and attempt < 5:  # rate limited or busy: back off
                    self.sleep(2 ** attempt)
                    continue
                raise RuntimeError(f"{method} {path}: {exc.code} {exc.read().decode()[:300]}") from exc
        raise AssertionError("unreachable")

    def trace_ids(self, start: dt.datetime, end: dt.datetime) -> Iterator[str]:
        """Trace ids of the observations that started in [start, end), each page in turn."""
        query = {"fromStartTime": iso(start), "toStartTime": iso(end), "limit": PAGE, "fields": "core"}
        while True:
            page = self.call("GET", "/api/public/v2/observations", query)
            for row in page.get("data") or []:
                if row.get("traceId"):
                    yield row["traceId"]
            cursor = (page.get("meta") or {}).get("cursor")
            if not cursor:
                return
            query = {**query, "cursor": cursor}

    def delete(self, ids: list[str]) -> None:
        self.call("DELETE", "/api/public/traces", body={"traceIds": ids})


def purge(lf: Langfuse, cutoff: dt.datetime, floor: dt.datetime) -> dict:
    """Deletes every trace with an observation that started before `cutoff`. Returns counts.

    Each month is read in full before any of its traces are deleted, so a deletion can't shift the
    pages still to be read."""
    seen: set[str] = set()
    deleted = empty = months = 0
    for start, end in windows(cutoff, floor):
        months += 1
        found = list(dict.fromkeys(lf.trace_ids(start, end)))
        fresh = [t for t in found if t not in seen]
        seen.update(fresh)
        for i in range(0, len(fresh), BATCH):
            lf.delete(fresh[i:i + BATCH])
        deleted += len(fresh)
        empty = 0 if found else empty + 1
        if empty >= EMPTY_MONTHS:
            break
    return {"cutoff": iso(cutoff), "months_read": months, "traces_deleted": deleted}


def main() -> int:
    url = os.environ.get("LANGFUSE_URL", "http://langfuse-web.langfuse.svc.cluster.local:3000")
    floor = dt.datetime.fromisoformat(os.environ.get("FLOOR", "2025-01-01T00:00:00+00:00"))
    now = dt.datetime.now(dt.timezone.utc)
    # PROJECTS: [{"project": "valxel", "days": 90, "auth_env": "LANGFUSE_AUTH"}, ...]
    projects = json.loads(os.environ["PROJECTS"])
    failed = 0
    for p in projects:
        days = int(p["days"])
        if days < 3:  # Langfuse's own minimum for retention
            print(json.dumps({"project": p["project"], "error": "days must be at least 3"}), file=sys.stderr)
            failed += 1
            continue
        try:
            out = purge(Langfuse(url, os.environ[p["auth_env"]]), now - dt.timedelta(days=days), floor)
            print(json.dumps({"project": p["project"], "days": days, **out}))
        except Exception as exc:  # one project's failure doesn't stop the other
            failed += 1
            print(json.dumps({"project": p["project"], "error": str(exc)}), file=sys.stderr)
    return 1 if failed else 0


if __name__ == "__main__":
    sys.exit(main())
