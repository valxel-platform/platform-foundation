#!/usr/bin/env python3
"""Tests for gitops/apps/agent-observability/base/retention/langfuse_retention.py against a fake Langfuse
API. Standard library only: python3 scripts/test-langfuse-retention.py"""

from __future__ import annotations

import datetime as dt
import importlib.util
import io
import json
import sys
import unittest
import urllib.error
import urllib.parse
from pathlib import Path

ROOT = Path(__file__).resolve().parent.parent
spec = importlib.util.spec_from_file_location(
    "langfuse_retention", ROOT / "gitops/apps/agent-observability/base/retention/langfuse_retention.py")
ret = importlib.util.module_from_spec(spec)
sys.modules["langfuse_retention"] = ret
spec.loader.exec_module(ret)

UTC = dt.timezone.utc


def at(*args: int) -> dt.datetime:
    return dt.datetime(*args, tzinfo=UTC)


class FakeLangfuse:
    """Observations with a start time and a trace id; cursor pages; batched deletes; one 429."""

    def __init__(self, observations: list[tuple[dt.datetime, str]], page: int = 3, throttle: int = 0) -> None:
        self.obs = sorted(observations)
        self.page, self.throttle = page, throttle
        self.deleted: list[list[str]] = []
        self.reads = 0

    def __call__(self, req, timeout=None):
        if self.throttle:
            self.throttle -= 1
            raise urllib.error.HTTPError(req.full_url, 429, "slow down", {}, io.BytesIO(b"{}"))
        url = urllib.parse.urlparse(req.full_url)
        if req.get_method() == "DELETE":
            ids = json.loads(req.data)["traceIds"]
            assert 0 < len(ids) <= ret.BATCH
            self.deleted.append(ids)
            self.obs = [(t, i) for t, i in self.obs if i not in ids]
            return io.BytesIO(b"{}")
        q = dict(urllib.parse.parse_qsl(url.query))
        assert url.path == "/api/public/v2/observations" and q["fields"] == "core"
        self.reads += 1
        lo, hi = (dt.datetime.fromisoformat(q[k].replace("Z", "+00:00")) for k in ("fromStartTime", "toStartTime"))
        rows = [{"id": f"o{n}", "traceId": i} for n, (t, i) in enumerate(self.obs) if lo <= t < hi]
        offset = int(q.get("cursor", 0))
        chunk = rows[offset:offset + self.page]
        meta = {"cursor": str(offset + self.page)} if offset + self.page < len(rows) else {}
        return io.BytesIO(json.dumps({"data": chunk, "meta": meta}).encode())


def lf(fake: FakeLangfuse) -> "ret.Langfuse":
    return ret.Langfuse("http://langfuse", "Basic x", opener=fake, sleep=lambda s: None)


class Windows(unittest.TestCase):
    def test_the_cutoffs_month_then_whole_months_back_to_the_floor(self) -> None:
        got = list(ret.windows(at(2026, 8, 29, 3), at(2026, 6, 10)))
        self.assertEqual(got, [(at(2026, 8, 1), at(2026, 8, 29, 3)), (at(2026, 7, 1), at(2026, 8, 1)),
                               (at(2026, 6, 10), at(2026, 7, 1))])
        self.assertEqual(list(ret.windows(at(2026, 8, 1), at(2026, 7, 1))), [(at(2026, 7, 1), at(2026, 8, 1))])


class Purge(unittest.TestCase):
    def test_only_traces_older_than_the_cutoff_go_and_each_once(self) -> None:
        fake = FakeLangfuse([(at(2026, 8, 20), "old-a"), (at(2026, 8, 20, 1), "old-a"),  # two spans, one trace
                             (at(2026, 7, 2), "old-b"), (at(2026, 8, 29, 4), "new")])
        out = ret.purge(lf(fake), at(2026, 8, 29, 3), at(2025, 1, 1))
        self.assertEqual(sorted(sum(fake.deleted, [])), ["old-a", "old-b"])
        self.assertEqual(out["traces_deleted"], 2)
        self.assertEqual([i for _, i in fake.obs], ["new"])

    def test_deletes_go_in_batches_of_1000_across_pages(self) -> None:
        obs = [(at(2026, 5, 1) + dt.timedelta(minutes=n), f"t{n}") for n in range(2500)]
        fake = FakeLangfuse(obs, page=100)
        out = ret.purge(lf(fake), at(2026, 6, 1), at(2025, 1, 1))
        self.assertEqual([len(b) for b in fake.deleted], [1000, 1000, 500])
        self.assertEqual(out["traces_deleted"], 2500)

    def test_stops_after_three_empty_months(self) -> None:
        fake = FakeLangfuse([(at(2025, 2, 1), "ancient")])  # far behind a long gap
        out = ret.purge(lf(fake), at(2026, 8, 15), at(2025, 1, 1))
        self.assertEqual(out["months_read"], 3)  # August (partial), July, June: empty, so stop
        self.assertEqual(fake.deleted, [])

    def test_rate_limits_are_retried(self) -> None:
        fake = FakeLangfuse([(at(2026, 1, 5), "x")], throttle=2)
        self.assertEqual(ret.purge(lf(fake), at(2026, 2, 1), at(2025, 12, 1))["traces_deleted"], 1)

    def test_the_job_reports_a_failing_project_and_runs_the_rest(self) -> None:
        env = {"PROJECTS": json.dumps([{"project": "bad", "days": 1, "auth_env": "A"},
                                       {"project": "valxel", "days": 90, "auth_env": "A"}]), "A": "Basic x"}
        calls = []
        real = ret.purge
        ret.purge = lambda client, cutoff, floor: calls.append(cutoff) or {"traces_deleted": 0}
        try:
            ret.os.environ.update(env)
            self.assertEqual(ret.main(), 1)  # "bad" is below Langfuse's 3-day minimum
        finally:
            ret.purge = real
        self.assertEqual(len(calls), 1)
        self.assertNotIn("${", (ROOT / "gitops/apps/agent-observability/base/retention/langfuse_retention.py").read_text())


if __name__ == "__main__":
    unittest.main(verbosity=1)
