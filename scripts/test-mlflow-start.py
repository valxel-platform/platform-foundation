#!/usr/bin/env python3
"""Tests for MLflow's start on catalog clouds (gitops/apps/mlflow/base/jobs/mlflow_start.py) and its
database sign-in hook (sitecustomize.py). Standard library only: python3 scripts/test-mlflow-start.py"""

from __future__ import annotations

import importlib.util
import json
import os
import sys
import tempfile
import unittest
from pathlib import Path

ROOT = Path(__file__).resolve().parent.parent
JOBS = ROOT / "gitops/apps/mlflow/base/jobs"


def load(name: str):
    spec = importlib.util.spec_from_file_location(name, JOBS / f"{name}.py")
    mod = importlib.util.module_from_spec(spec)
    sys.modules[name] = mod
    spec.loader.exec_module(mod)
    return mod


start = load("mlflow_start")
os.environ.pop("VALXEL_DB_AUTH", None)
hook = load("sitecustomize")

GCP_LOGIN = {"host": "10.20.0.3", "port": "5432", "database": "mlflow",
             "username": "vx-93fff73e5adedf579808047c@acme-cln-prod.iam", "role": "mlflow_owner", "auth": "gcp-iam"}
AZURE_LOGIN = {"host": "vx-mlflow-db-1a2b.postgres.database.azure.com", "port": "5432", "database": "mlflow",
               "username": "vx-93fff73e5adedf579808047c", "role": "mlflow_owner", "auth": "azure-entra"}


class Settings(unittest.TestCase):
    def test_gcp(self) -> None:
        s = start.settings(GCP_LOGIN, {"bucket": "vx-mlflow-artifacts-b1a8f0a4"},
                           {"roleArn": "vx-93fff73e5adedf579808047c@acme-cln-prod.iam.gserviceaccount.com"})
        # No password in the URI; the '@' in an IAM user is encoded.
        self.assertEqual(s["MLFLOW_BACKEND_STORE_URI"], "postgresql+psycopg2://vx-93fff73e5adedf579808047c%40acme-cln-prod.iam"
                                                        "@10.20.0.3:5432/mlflow?sslmode=require")
        self.assertEqual(s["MLFLOW_ARTIFACTS_DESTINATION"], "gs://vx-mlflow-artifacts-b1a8f0a4/artifacts")
        self.assertEqual((s["VALXEL_DB_AUTH"], s["VALXEL_DB_ROLE"]), ("gcp-iam", "mlflow_owner"))
        self.assertNotIn("AZURE_CLIENT_ID", s)

    def test_azure(self) -> None:
        s = start.settings(AZURE_LOGIN, {"bucket": "https://vxmlflowartif3c9d.blob.core.windows.net/objects"},
                           {"roleArn": "5c1b6c7e-0000-4000-8000-000000000001"})
        self.assertEqual(s["MLFLOW_ARTIFACTS_DESTINATION"], "wasbs://objects@vxmlflowartif3c9d.blob.core.windows.net/artifacts")
        self.assertEqual(s["AZURE_CLIENT_ID"], "5c1b6c7e-0000-4000-8000-000000000001")
        self.assertEqual(s["VALXEL_DB_AUTH"], "azure-entra")

    def test_waits_naming_whats_missing(self) -> None:
        with self.assertRaises(start.NotReady) as e:
            start.settings({**GCP_LOGIN, "role": ""}, {}, {"roleArn": "x"})
        self.assertIn("PostgresLogin mlflow: status.role", str(e.exception))
        self.assertIn("ObjectBucket mlflow-artifacts: status.bucket", str(e.exception))

    def test_refuses_password_sign_in(self) -> None:
        with self.assertRaises(SystemExit):
            start.settings({**GCP_LOGIN, "auth": "password"}, {"bucket": "b-1"}, {"roleArn": "x"})

    def test_aws(self) -> None:
        login = {**GCP_LOGIN, "auth": "aws-iam", "username": "vx-mlflow-b1a8f0a4",
                 "host": "vx-mlflow-db-b1a8f0a4.c1.us-east-2.rds.amazonaws.com"}
        s = start.settings(login, {"bucket": "vx-mlflow-artifacts-b1a8f0a4",
                                   "endpoint": "vx-mlflow-artifacts-b1a8f0a4.s3.us-east-2.amazonaws.com"},
                           {"roleArn": "arn:aws:iam::111111111111:role/vx-mlflow-b1a8f0a4"})
        self.assertEqual(s["MLFLOW_ARTIFACTS_DESTINATION"], "s3://vx-mlflow-artifacts-b1a8f0a4/artifacts")
        self.assertEqual(s["MLFLOW_BACKEND_STORE_URI"], "postgresql+psycopg2://vx-mlflow-b1a8f0a4@"
                         "vx-mlflow-db-b1a8f0a4.c1.us-east-2.rds.amazonaws.com:5432/mlflow?sslmode=require")
        self.assertEqual(s["VALXEL_DB_AUTH"], "aws-iam")
        self.assertNotIn("AZURE_CLIENT_ID", s)

    def test_unknown_bucket(self) -> None:
        with self.assertRaises(SystemExit):
            start.artifacts("s3://somewhere")


class Resolve(unittest.TestCase):
    def test_waits_then_writes(self) -> None:
        calls: list[str] = []
        ready = {"postgreslogins": GCP_LOGIN, "objectbuckets": {"bucket": "vx-mlflow-artifacts-b1a8f0a4"},
                 "workloadidentities": {"roleArn": "sa@p.iam.gserviceaccount.com"}}

        def fetch(api, resource, name, namespace):
            calls.append(f"{namespace}/{resource}/{name}")
            return {} if len(calls) <= 3 else ready[resource]   # nothing on the first round

        with tempfile.TemporaryDirectory() as d:
            out = os.path.join(d, "settings.json")
            found = start.resolve(out, fetch=fetch, sleep=lambda s: None)
            self.assertEqual(json.loads(Path(out).read_text()), found)
        self.assertEqual(len(calls), 6)
        self.assertIn("mlflow/postgreslogins/mlflow", calls)
        self.assertIn("mlflow/workloadidentities/mlflow", calls)

    def test_gives_up(self) -> None:
        with tempfile.TemporaryDirectory() as d, self.assertRaises(SystemExit):
            start.resolve(os.path.join(d, "s.json"), fetch=lambda *a: {}, wait_s=-1, sleep=lambda s: None)


class Serve(unittest.TestCase):
    def test_fills_arguments_and_puts_the_hook_on_the_path(self) -> None:
        ran = {}
        with tempfile.TemporaryDirectory() as d:
            f = os.path.join(d, "settings.json")
            Path(f).write_text(json.dumps({"MLFLOW_BACKEND_STORE_URI": "postgresql+psycopg2://u@h:5432/mlflow",
                                           "MLFLOW_ARTIFACTS_DESTINATION": "gs://b/artifacts",
                                           "VALXEL_DB_AUTH": "gcp-iam", "VALXEL_DB_ROLE": "mlflow_owner"}))
            start.serve(f, ["mlflow", "server", "--backend-store-uri=$(MLFLOW_BACKEND_STORE_URI)",
                            "--artifacts-destination=$(MLFLOW_ARTIFACTS_DESTINATION)", "--port=5000"],
                        execvpe=lambda file, args, env: ran.update(file=file, args=args, env=env))
        self.assertEqual(ran["args"][2:4], ["--backend-store-uri=postgresql+psycopg2://u@h:5432/mlflow",
                                            "--artifacts-destination=gs://b/artifacts"])
        self.assertEqual(ran["env"]["VALXEL_DB_AUTH"], "gcp-iam")
        self.assertTrue(ran["env"]["PYTHONPATH"].startswith(str(JOBS)))

    def test_an_unknown_name_stops(self) -> None:
        with self.assertRaises(SystemExit):
            start.command(["--x=$(NOPE)"], {})

    def test_the_manifests_use_it(self) -> None:
        server = (ROOT / "gitops/apps/mlflow/base/server.yaml").read_text()
        self.assertIn("mlflow_start.py, resolve, /run/mlflow/settings.json", server)
        self.assertIn("mlflow_start.py, serve, /run/mlflow/settings.json, --", server)
        self.assertIn("--backend-store-uri=$(MLFLOW_BACKEND_STORE_URI)", server)
        self.assertIn("--artifacts-destination=$(MLFLOW_ARTIFACTS_DESTINATION)", server)
        base = (ROOT / "gitops/apps/mlflow/base/kustomization.yaml").read_text()
        for f in ("mlflow_start.py", "sitecustomize.py"):
            self.assertIn(f"jobs/{f}", base)
        self.assertIn("  - catalog.yaml", base)
        # Every cloud builds on the same base; none carries a password or a database of its own.
        for cloud in ("aws", "gcp", "azure"):
            overlay = (ROOT / f"gitops/apps/mlflow/{cloud}/kustomization.yaml").read_text()
            self.assertIn("  - ../base", overlay)
            self.assertNotIn("secretRef", overlay)
        self.assertFalse((ROOT / "gitops/apps/mlflow/aws/secrets.yaml").exists())

    def test_the_gcp_identity_is_the_catalogs_name(self) -> None:
        import hashlib
        expected = "vx-" + hashlib.sha256(b"mlflow/mlflow").hexdigest()[:24]
        self.assertIn(f"{expected}@${{project}}.iam.gserviceaccount.com",
                      (ROOT / "gitops/apps/mlflow/gcp/kustomization.yaml").read_text())


class Hook(unittest.TestCase):
    def test_does_nothing_without_auth(self) -> None:
        self.assertEqual(os.environ.get("VALXEL_DB_AUTH"), None)   # loaded above without installing

    def test_tokens_renew_before_expiry(self) -> None:
        now = [1000.0]
        issued = []

        def fetch():
            issued.append(now[0])
            return f"t{len(issued)}", now[0] + 3600

        t = hook.Tokens("gcp-iam", fetch=fetch, clock=lambda: now[0])
        self.assertEqual(t.get(), "t1")
        now[0] += 3000
        self.assertEqual(t.get(), "t1")
        now[0] += 400                      # within five minutes of expiry
        self.assertEqual(t.get(), "t2")

    def test_set_role_is_quoted_and_committed(self) -> None:
        class Cur:
            def __init__(self, log):
                self.log = log

            def execute(self, sql):
                self.log.append(sql)

            def close(self):
                self.log.append("close")

        class Conn:
            def __init__(self):
                self.log = []

            def cursor(self):
                return Cur(self.log)

            def commit(self):
                self.log.append("commit")

        c = Conn()
        hook.set_role(c, 'mlflow_owner')
        self.assertEqual(c.log, ['SET ROLE "mlflow_owner"', "close", "commit"])

    def test_an_rds_token_is_for_the_connections_own_host_and_user(self) -> None:
        asked = []

        class Rds:
            def generate_db_auth_token(self, **kw):
                asked.append(kw)
                return "rds-token"

        import types
        sys.modules["boto3"] = types.SimpleNamespace(client=lambda svc, region_name=None: Rds())
        try:
            os.environ["AWS_REGION"] = "us-east-2"
            t = hook.Tokens("aws-iam", where=("db.example", 5432, "vx-mlflow-b1a8f0a4"))
            self.assertEqual(t.get(), "rds-token")
        finally:
            sys.modules.pop("boto3", None)
            os.environ.pop("AWS_REGION", None)
        self.assertEqual(asked, [{"DBHostname": "db.example", "Port": 5432, "DBUsername": "vx-mlflow-b1a8f0a4",
                                  "Region": "us-east-2"}])

    def test_unknown_auth(self) -> None:
        with self.assertRaises(ValueError):
            hook.Tokens("password")


if __name__ == "__main__":
    unittest.main(verbosity=1)
