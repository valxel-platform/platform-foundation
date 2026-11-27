#!/usr/bin/env python3
"""Tests for Grafana's per-product setup: scripts/grafana-products.py (sign-in mapping and the sync's
input) and gitops/apps/grafana/sync/grafana_sync.py (organizations, data sources, dashboards),
against a fake Grafana API. Standard library only: python3 scripts/test-grafana.py"""

from __future__ import annotations

import importlib.util
import io
import json
import sys
import tempfile
import unittest
import urllib.error
from pathlib import Path

ROOT = Path(__file__).resolve().parent.parent


def _load(name: str, path: Path):
    spec = importlib.util.spec_from_file_location(name, path)
    module = importlib.util.module_from_spec(spec)
    sys.modules[name] = module
    spec.loader.exec_module(module)
    return module


gen = _load("grafana_products", ROOT / "scripts" / "grafana-products.py")
sync = _load("grafana_sync", ROOT / "gitops" / "apps" / "grafana" / "sync" / "grafana_sync.py")

PAY = {"product": "PAY", "github_org": "acme-pay",
       "teams": {"Editor": ["@acme-pay/engineers"], "Viewer": ["@acme-pay/support"]},
       "planes": {"nonprod": {"account": "111111111111", "region": "us-east-1"},
                  "prod": {"account": "222222222222", "region": "us-east-1"}}}


class Generator(unittest.TestCase):
    def test_each_products_teams_map_to_its_own_organization(self) -> None:
        out = gen.render([PAY])
        values = json.loads(out.split("values.yaml: |\n", 1)[1].split("---", 1)[0])
        auth = values["grafana.ini"]["auth.github"]
        mapping = auth["org_mapping"].split()
        self.assertIn("@acme-pay/engineers:PAY:Editor", mapping)
        self.assertIn("@acme-pay/support:PAY:Viewer", mapping)
        self.assertTrue(any(m.endswith(":1:Admin") for m in mapping))  # the platform's team
        self.assertEqual(auth["allowed_organizations"].split()[1:], ["acme-pay"])

    def test_bad_entries_are_refused(self) -> None:
        bad = {**PAY, "product": "pay", "teams": {"Owner": ["@other-org/x"]}, "planes": {"qa": {"project": "p"}}}
        problems = " ".join(gen.check(bad))
        for why in ("2-12 capitals", "Owner isn't one of", "a team in the product's own organization",
                    "nonprod and/or prod"):
            self.assertIn(why, problems)
        self.assertEqual(gen.check(PAY), [])
        self.assertIn("planes.prod", " ".join(gen.check({**PAY, "planes": {"prod": {"region": "x"}}})))

    def test_duplicates_fail_and_the_files_are_read_in_order(self) -> None:
        with tempfile.TemporaryDirectory() as d:
            for name in ("b.json", "a.json"):
                (Path(d) / name).write_text(json.dumps(PAY))
            with self.assertRaises(SystemExit) as raised:
                gen.load(Path(d))
            self.assertIn("listed twice", str(raised.exception))

    def test_the_checked_in_file_is_current(self) -> None:
        self.assertEqual(gen.main(["--check"]), 0)


class FakeGrafana:
    """Enough of Grafana's API: organizations, data sources and dashboards, per organization."""

    def __init__(self) -> None:
        self.orgs = {"Main Org.": 1}
        self.datasources: dict[tuple[int, str], dict] = {}
        self.dashboards: dict[tuple[int, str], dict] = {}
        self.folders: dict[tuple[int, str], dict] = {}
        self.calls: list[tuple[str, str, int | None]] = []

    def __call__(self, req, timeout=None):
        method, path = req.get_method(), req.full_url.split("svc", 1)[1]
        org = req.get_header("X-grafana-org-id")
        org = int(org) if org else None
        body = json.loads(req.data) if req.data else None
        self.calls.append((method, path, org))
        result, code = self.route(method, path, org, body)
        if code == 404:
            raise urllib.error.HTTPError(req.full_url, 404, "not found", {}, io.BytesIO(b"{}"))
        return io.BytesIO(json.dumps(result).encode())

    def route(self, method, path, org, body):
        if path.startswith("/api/orgs/name/"):
            name = path.rsplit("/", 1)[1]
            return ({"id": self.orgs[name]}, 200) if name in self.orgs else (None, 404)
        if path == "/api/orgs" and method == "POST":
            self.orgs[body["name"]] = len(self.orgs) + 1
            return {"orgId": self.orgs[body["name"]]}, 200
        if path.startswith("/api/datasources/uid/"):
            uid = path.rsplit("/", 1)[1]
            if method == "GET":
                ds = self.datasources.get((org, uid))
                return (ds, 200) if ds else (None, 404)
            self.datasources[(org, uid)] = body
            return {}, 200
        if path == "/api/datasources":
            self.datasources[(org, body["uid"])] = {**body, "id": len(self.datasources) + 1}
            return {}, 200
        if path.startswith("/api/folders/"):
            f = self.folders.get((org, path.rsplit("/", 1)[1]))
            return (f, 200) if f else (None, 404)
        if path == "/api/folders":
            self.folders[(org, body["uid"])] = {"uid": body["uid"]}
            return {"uid": body["uid"]}, 200
        if path == "/api/dashboards/db":
            self.dashboards[(org, body["dashboard"]["uid"])] = body
            return {}, 200
        raise AssertionError(f"unexpected {method} {path}")


class Sync(unittest.TestCase):
    def setUp(self) -> None:
        self.fake = FakeGrafana()
        self.g = sync.Grafana("http://grafana.grafana.svc", "admin", "pw", opener=self.fake)

    def test_a_product_gets_its_own_org_datasources_and_dashboard_and_repeating_changes_nothing(self) -> None:
        out = sync.sync_product(self.g, PAY, "aws")
        self.assertEqual(out, {"product": "PAY", "org": 2, "datasources": ["pay-prod", "pay-nonprod"]})
        prod = self.fake.datasources[(2, "pay-prod")]
        self.assertEqual(prod["type"], "grafana-amazonprometheus-datasource")
        self.assertEqual(prod["url"], "https://monitoring.us-east-1.amazonaws.com")
        self.assertEqual(prod["jsonData"]["sigv4Service"], "monitoring")
        self.assertEqual(prod["jsonData"]["sigV4AssumeRoleArn"], "arn:aws:iam::222222222222:role/valxel-grafana-reader")
        self.assertTrue(prod["isDefault"] and not self.fake.datasources[(2, "pay-nonprod")]["isDefault"])
        self.assertIn((2, sync.DASHBOARD_UID), self.fake.dashboards)
        # Everything went to the product's own organization, never the main one.
        self.assertTrue(all(org in (None, 2) for _, _, org in self.fake.calls))
        sync.sync_product(self.g, PAY, "aws")
        self.assertEqual(self.fake.orgs, {"Main Org.": 1, "PAY": 2})
        self.assertEqual(len(self.fake.datasources), 2)

    def test_gcp_and_azure_datasources(self) -> None:
        gcp = sync.datasource(PAY, "prod", {"project": "acme-pay-prod"}, "gcp", token="tok")
        self.assertTrue(gcp["url"].endswith("/projects/acme-pay-prod/location/global/prometheus"))
        self.assertEqual(gcp["secureJsonData"]["httpHeaderValue1"], "Bearer tok")
        az = sync.datasource(PAY, "prod", {"query_endpoint": "https://ws.eastus.prometheus.monitor.azure.com"}, "azure")
        self.assertEqual(az["jsonData"]["azureCredentials"], {"authType": "workloadidentity"})
        with self.assertRaises(ValueError):
            sync.datasource(PAY, "prod", {}, "oracle")

    def test_latency_reads_native_histograms_on_aws_and_buckets_elsewhere(self) -> None:
        def exprs(cloud):
            return [t["expr"] for p in sync.dashboard(cloud)["panels"] for t in p["targets"]]
        self.assertFalse(any("_bucket" in e for e in exprs("aws")))
        self.assertTrue(any("_bucket" in e and "le)" in e for e in exprs("gcp")))
        # Flux substitutes ${...} in every manifest, the sync's ConfigMap included.
        self.assertNotIn("${", (ROOT / "gitops/apps/grafana/sync/grafana_sync.py").read_text())

    def test_the_job_reports_a_failed_product_and_syncs_the_rest(self) -> None:
        with tempfile.NamedTemporaryFile("w", suffix=".json", delete=False) as f:
            json.dump([{**PAY, "product": "BAD", "planes": {"prod": {"region": "x"}}}, PAY], f)
        env = {"CLOUD": "aws", "PRODUCTS": f.name, "GF_ADMIN_USER": "a", "GF_ADMIN_PASSWORD": "b",
               "GRAFANA_URL": "http://grafana.grafana.svc"}
        real = sync.Grafana

        def grafana(url, user, password):
            return real(url, user, password, opener=self.fake)

        sync.Grafana = grafana
        try:
            for k, v in env.items():
                sync.os.environ[k] = v
            self.assertEqual(sync.main(), 1)
        finally:
            sync.Grafana = real
        self.assertIn("PAY", self.fake.orgs)
        self.assertNotIn("BAD", self.fake.orgs)  # nothing made for an entry that can't be synced


if __name__ == "__main__":
    unittest.main(verbosity=1)
