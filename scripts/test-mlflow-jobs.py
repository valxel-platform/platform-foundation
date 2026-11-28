#!/usr/bin/env python3
"""Tests for gitops/apps/mlflow/base/jobs/mlflow_jobs.py with a fake MLflow client.
Standard library only: python3 scripts/test-mlflow-jobs.py"""

from __future__ import annotations

import importlib.util
import sys
import unittest
from pathlib import Path
from types import SimpleNamespace

ROOT = Path(__file__).resolve().parent.parent
spec = importlib.util.spec_from_file_location("mlflow_jobs", ROOT / "gitops/apps/mlflow/base/jobs/mlflow_jobs.py")
jobs = importlib.util.module_from_spec(spec)
sys.modules["mlflow_jobs"] = jobs
spec.loader.exec_module(jobs)

DAY = 86_400_000


class FakeClient:
    def __init__(self, traces_ms: list[int] | None = None, next_id: int = 1) -> None:
        self.experiments: dict[str, str] = {"Default": "0"}
        self.next_id = next_id
        self.traces = list(traces_ms or [])
        self.calls: list[dict] = []

    def get_experiment_by_name(self, name):
        return SimpleNamespace(experiment_id=self.experiments[name]) if name in self.experiments else None

    def create_experiment(self, name, tags=None):
        self.experiments[name] = str(self.next_id)
        self.next_id += 1
        return self.experiments[name]

    def delete_traces(self, experiment_id, max_timestamp_millis=None, max_traces=None, trace_ids=None):
        self.calls.append({"experiment_id": experiment_id, "max_timestamp_millis": max_timestamp_millis,
                           "max_traces": max_traces})
        old = [t for t in self.traces if t < max_timestamp_millis][:max_traces]
        for t in old:
            self.traces.remove(t)
        return len(old)


class Setup(unittest.TestCase):
    def test_a_fresh_database_gives_the_agents_experiment_id_1_and_repeating_changes_nothing(self) -> None:
        c = FakeClient()
        self.assertEqual(jobs.setup(c, "1"), "1")
        self.assertEqual(jobs.setup(c, "1"), "1")
        self.assertEqual(c.experiments, {"Default": "0", "agents": "1"})

    def test_another_id_fails_and_says_what_to_change(self) -> None:
        with self.assertRaises(SystemExit) as raised:
            jobs.setup(FakeClient(next_id=7), "1")
        self.assertIn("id 7", str(raised.exception))
        self.assertIn("database of its own", str(raised.exception))


class Retention(unittest.TestCase):
    def test_deletes_only_older_traces_in_batches_until_none_are_left(self) -> None:
        now = 1_000 * DAY
        c = FakeClient([now - 100 * DAY] * 2500 + [now - 10 * DAY] * 5)
        self.assertEqual(jobs.retention(c, "1", 90, now_ms=now), 2500)
        self.assertEqual(len(c.traces), 5)
        self.assertEqual([call["max_traces"] for call in c.calls], [1000, 1000, 1000])
        self.assertTrue(all(call["max_timestamp_millis"] == now - 90 * DAY and call["experiment_id"] == "1"
                            for call in c.calls))
        with self.assertRaises(SystemExit):
            jobs.retention(c, "1", 0, now_ms=now)

    def test_days_come_from_the_argument_and_nothing_is_substituted_in_the_script(self) -> None:
        self.assertNotIn("${", (ROOT / "gitops/apps/mlflow/base/jobs/mlflow_jobs.py").read_text())
        manifest = (ROOT / "gitops/apps/mlflow/base/jobs.yaml").read_text()
        self.assertIn('"--days=${retention_mlflow_days:=90}"', manifest)
        # The id the collector sends must be the id the jobs check.
        routes = (ROOT / "gitops/apps/product-telemetry/aws/mlflow-routes.yaml").read_text()
        self.assertNotIn('"x-mlflow-experiment-id": "2"', routes)
        self.assertNotIn("${", routes)
        self.assertEqual(manifest.count('value: "1"'), 2)



class FakeConn:
    def __init__(self, have: set[str], race: bool = False) -> None:
        self.have, self.race, self.autocommit, self.closed, self.made = have, race, False, False, []

    def cursor(self):
        conn = self

        class Cur:
            def execute(self, sql, args=()):
                self.sql, self.args = sql, args
                if sql.startswith("create database"):
                    if conn.race:
                        raise RuntimeError('database "mlflow_pay" already exists')
                    conn.made.append(sql)

            def fetchone(self):
                return (1,) if self.args and self.args[0] in conn.have else None
        return Cur()

    def close(self):
        self.closed = True


class CreateDb(unittest.TestCase):
    def test_creates_a_products_database_once_and_a_lost_race_is_fine(self) -> None:
        conn = FakeConn(set())
        self.assertTrue(jobs.createdb(lambda: conn, "mlflow_pay"))
        self.assertEqual(conn.made, ['create database "mlflow_pay"'])
        self.assertTrue(conn.autocommit and conn.closed)
        self.assertFalse(jobs.createdb(lambda: FakeConn({"mlflow_pay"}), "mlflow_pay"))
        self.assertFalse(jobs.createdb(lambda: FakeConn(set(), race=True), "mlflow_pay"))

    def test_only_a_product_mlflows_name(self) -> None:
        for bad in ("postgres", 'mlflow_x"; drop', "mlflow"):
            with self.assertRaises(SystemExit):
                jobs.createdb(lambda: FakeConn(set()), bad)

    def test_the_jobs_go_through_every_products_mlflow(self) -> None:
        import os
        os.environ["MLFLOW_TRACKING_URIS"] = "http://mlflow-pay.mlflow.svc, http://mlflow-emr.mlflow.svc"
        try:
            self.assertEqual(jobs.tracking_uris(), ["http://mlflow-pay.mlflow.svc", "http://mlflow-emr.mlflow.svc"])
        finally:
            del os.environ["MLFLOW_TRACKING_URIS"]


if __name__ == "__main__":
    unittest.main(verbosity=1)
