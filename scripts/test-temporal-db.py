#!/usr/bin/env python3
"""Tests for Temporal's database sign-in (gitops/apps/temporal/base/jobs/temporal_db.py). Standard
library only: python3 scripts/test-temporal-db.py"""

from __future__ import annotations

import importlib.util
import sys
import tempfile
import unittest
from pathlib import Path

ROOT = Path(__file__).resolve().parent.parent
JOBS = ROOT / "gitops/apps/temporal/base/jobs"
# In the cluster, MLflow's sitecustomize.py sits beside temporal_db.py (the ConfigMap); here, put it there.
_beside = JOBS / "sitecustomize.py"
_beside.write_text((ROOT / "gitops/apps/mlflow/base/jobs/sitecustomize.py").read_text())
spec = importlib.util.spec_from_file_location("temporal_db", JOBS / "temporal_db.py")
db = importlib.util.module_from_spec(spec)
spec.loader.exec_module(db)

LOGIN = {"host": "db.example", "port": "5432", "database": "temporal", "username": "temporal",
         "role": "temporal_owner", "auth": "aws-iam"}
IDENTITY = {"roleArn": "arn:aws:iam::111111111111:role/example"}


class FakeTokens:
    def __init__(self):
        self.n = 0

    def get(self):
        self.n += 1
        return f"token-{self.n}"


class FakeConn:
    def __init__(self, log):
        self.log = log

    def cursor(self):
        return self

    def execute(self, sql, params=None):
        self.log.append(sql if params is None else (sql, params))

    def commit(self):
        self.log.append("COMMIT")

    def close(self):
        pass


class TemporalDb(unittest.TestCase):
    def test_settings_name_what_is_missing(self):
        with self.assertRaisesRegex(db.NotReady, "status.host.*status.roleArn"):
            db.settings({**LOGIN, "host": ""}, {})

    def test_settings_refuse_an_unknown_sign_in(self):
        with self.assertRaises(SystemExit):
            db.settings({**LOGIN, "auth": "password"}, IDENTITY)

    def test_azure_gets_its_client_id(self):
        s = db.settings({**LOGIN, "auth": "azure-entra"}, {"roleArn": "client-id"})
        self.assertEqual(s["AZURE_CLIENT_ID"], "client-id")

    def test_the_real_config_renders_completely(self):
        text = db.render((JOBS.parent / "temporal.yaml").read_text(), db.settings(LOGIN, IDENTITY))
        self.assertIn('connectAddr: "db.example:5432"', text)
        self.assertIn('role: "temporal_owner"', text)
        self.assertNotIn("password:", text)  # only passwordCommand: no password anywhere (VX-20)

    def test_a_value_nothing_fills_in_is_an_error(self):
        with self.assertRaises(SystemExit):
            db.render("x: @NEW@", db.settings(LOGIN, IDENTITY))

    def test_keep_writes_config_env_schemas_and_a_fresh_token(self):
        log: list[str] = []
        sleeps: list[int] = []
        db.resolve = lambda: db.settings(LOGIN, IDENTITY)
        with tempfile.TemporaryDirectory() as out:
            db.keep(out, files=str(JOBS.parent), tokens=FakeTokens(), connect=lambda **kw: FakeConn(log),
                    sleep=sleeps.append, rounds=2)
            self.assertIn("db.example", Path(out, "config.yaml").read_text())
            self.assertIn("DB_ROLE=temporal_owner\n", Path(out, "db.env").read_text())
            self.assertEqual(Path(out, "token").read_text(), "token-4")
        self.assertEqual(log, [("SELECT set_config('role', %s, false)", ("temporal_owner",)),
                               "CREATE SCHEMA IF NOT EXISTS temporal",
                               "CREATE SCHEMA IF NOT EXISTS temporal_visibility", "COMMIT"])
        self.assertEqual(sleeps, [60, 60])


if __name__ == "__main__":
    try:
        ok = unittest.main(exit=False).result.wasSuccessful()
    finally:
        _beside.unlink()
    sys.exit(0 if ok else 1)
