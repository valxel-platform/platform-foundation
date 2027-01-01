#!/usr/bin/env python3
"""Tests for Grafana's per-product setup: scripts/grafana-products.py (sign-in mapping and the sync's
input) and gitops/apps/grafana/base/sync/grafana_sync.py (organizations, data sources, dashboards),
against a fake Grafana API. Standard library only: python3 scripts/test-grafana.py"""

from __future__ import annotations

import importlib.util
import io
import hashlib
import hmac
import json
import sys
import tempfile
import unittest
import urllib.error
from typing import Any
from pathlib import Path

ROOT = Path(__file__).resolve().parent.parent


def _load(name: str, path: Path):
    spec = importlib.util.spec_from_file_location(name, path)
    module = importlib.util.module_from_spec(spec)
    sys.modules[name] = module
    spec.loader.exec_module(module)
    return module


gen = _load("grafana_products", ROOT / "scripts" / "grafana-products.py")
sync = _load("grafana_sync", ROOT / "gitops" / "apps" / "grafana" / "base" / "sync" / "grafana_sync.py")

PAY = {"product": "PAY", "project": "pay", "data_class": "payments",
       "planes": {"nonprod": {"account": "111111111111", "region": "us-east-1"},
                  "prod": {"account": "222222222222", "region": "us-east-1"}}}
# A second product on the same planes: the case the readers exist for.
EMR = {"product": "EMR", "project": "emr", "data_class": "general",
       "planes": {"nonprod": {"account": "111111111111", "region": "us-east-1"}}}


def board(uid: str = "valxel-pay-components", source: object = None) -> dict:
    """A product dashboard as the Valxel SDLC renders one from its G4 plan."""
    ds = {"uid": "$datasource"} if source is None else source
    return {"uid": uid, "title": "PAY: components",
            "templating": {"list": [{"name": "datasource", "type": "datasource", "query": "prometheus"},
                                    {"name": "environment", "type": "query", "datasource": {"uid": "$datasource"}}]},
            "panels": [{"type": "timeseries", "title": "Requests", "datasource": ds,
                        "targets": [{"refId": "A", "expr": "sum(rate(x[5m]))", "datasource": ds}]}]}


def rules(*names: str, product: str = "PAY") -> list[dict]:
    """G4's rules as the Valxel SDLC renders them into the product file."""
    return [{"alert": n, "expr": 'sum(rate(x{component="api"}[1h])) > 0.0144', "for": "2m",
             "labels": {"valxel_product": product, "component": "api", "severity": "critical",
                        "valxel_alert": "fast-burn"},
             "annotations": {"summary": f"api: {n}"}} for n in names]


class Generator(unittest.TestCase):
    def test_the_tools_groups_map_each_product_to_its_own_organization(self) -> None:
        out = gen.render([PAY, EMR])
        values = json.loads(out.split("values.yaml: |\n", 1)[1].split("---", 1)[0])
        mapping = values["grafana.ini"]["auth.generic_oauth"]["org_mapping"].split()
        self.assertEqual(mapping, ["PAY/Viewer:PAY:Viewer", "PAY/Editor:PAY:Editor",
                                   "EMR/Viewer:EMR:Viewer", "EMR/Editor:EMR:Editor"])
        self.assertNotIn("Admin", " ".join(mapping))  # nobody may edit a data source and unpin it
        self.assertNotIn("github", out.lower())

    def test_one_metrics_reader_per_account_pins_the_project(self) -> None:
        out = gen.render([PAY, EMR])
        self.assertEqual(out.count("kind: Deployment"), 2)  # 111.. (both products) and 222..
        self.assertIn("name: metrics-reader-111111111111-us-east-1", out)
        self.assertIn("- -label=project", out)
        self.assertIn("--role-arn=arn:aws:iam::222222222222:role/valxel/valxel-valxel-grafana-reader", out)

    def test_bad_entries_are_refused(self) -> None:
        bad = {"product": "pay", "project": "Not_A_Label", "teams": {}, "planes": {"qa": {"project": "p"}}}
        problems = " ".join(gen.check(bad))
        for why in ("2-12 capitals", "OpenChoreo project", "data_class must be", "set in the Valxel SDLC",
                    "nonprod and/or prod"):
            self.assertIn(why, problems)
        self.assertEqual(gen.check(PAY), [])
        self.assertIn("planes.prod", " ".join(gen.check({**PAY, "planes": {"prod": {"region": "x"}}})))

    def test_the_data_class_is_the_products_not_the_apps(self) -> None:
        ops = json.loads(gen.render_classes([PAY, EMR]).split("\n", 3)[3])
        statements = ops[0]["value"]["trace_statements"][0]["statements"]
        self.assertEqual(statements[0], 'delete_key(attributes, "valxel.data_class")')
        self.assertEqual(statements[1:], [
            'set(attributes["valxel.data_class"], "general") where attributes["openchoreo.dev/project"] == "emr"',
            'set(attributes["valxel.data_class"], "payments") where attributes["openchoreo.dev/project"] == "pay"'])
        self.assertEqual(json.loads(gen.render_classes([]).split("\n", 3)[3])[0]["value"]["trace_statements"][0]
                         ["statements"], ['delete_key(attributes, "valxel.data_class")'])
        collector = (ROOT / "gitops/apps/product-telemetry/base/collector.yaml").read_text()
        self.assertIn("{ key: valxel.data_class, action: delete }", collector)

    def test_a_products_dashboards_read_only_its_own_planes(self) -> None:
        self.assertEqual(gen.check({**PAY, "dashboards": [board()]}), [])
        for bad, why in (
            ([board(source={"uid": "cloudwatch-other"})], "reads cloudwatch-other"),
            ([board(source="-- Mixed --")], "reads -- Mixed --"),
            ([board("valxel-emr-components")], "must be valxel-pay-<name>"),
            ([board("valxel-http")], "must be valxel-pay-<name>"),
            ([board(), board()], "twice"),
            ([{**board(), "title": ""}], "needs a title"),
            ({"uid": "x"}, "must be a list"),
        ):
            self.assertIn(why, " ".join(gen.check({**PAY, "dashboards": bad})), why)

    def test_dashboards_go_beside_the_products_not_in_them(self) -> None:
        out = gen.render([{**PAY, "dashboards": [board()]}, EMR])
        listed = json.loads(out.split("products.json: |\n", 1)[1].split("  dashboards-", 1)[0])
        self.assertNotIn("dashboards", listed[0])
        self.assertIn("  dashboards-PAY.json: |\n", out)
        self.assertNotIn("dashboards-EMR.json", out)
        big = [board(f"valxel-pay-b{i}") | {"description": "x" * 12000} for i in range(19)]
        self.assertIn("kB of JSON", " ".join(gen.check({**PAY, "dashboards": big})))

    def test_alert_rules_are_named_labelled_and_written_beside_the_products(self) -> None:
        self.assertEqual(gen.check({**PAY, "alerts": rules("api-fast-burn")}), [])
        for bad, why in (
            (rules("API fast"), "lower case"),
            (rules("api-fast-burn", product="EMR"), "labelled with its product (PAY)"),
            ([{**rules("a")[0], "labels": {"valxel_product": "PAY"}}], "and a component"),
            ([{**rules("a")[0], "expr": " "}], "needs an expr"),
            ([{**rules("a")[0], "for": "two minutes"}], "a duration like 5m"),
            (rules("a", "a"), "twice"),
            ({"alert": "a"}, "must be a list"),
        ):
            self.assertIn(why, " ".join(gen.check({**PAY, "alerts": bad})), why)
        out = gen.render([{**PAY, "alerts": rules("api-fast-burn")}, EMR])
        self.assertIn("  alerts-PAY.json: |\n", out)
        self.assertNotIn('"alerts"', out.split("products.json: |\n", 1)[1].split("  alerts-", 1)[0])

    def test_duplicates_fail_and_the_files_are_read_in_order(self) -> None:
        with tempfile.TemporaryDirectory() as d:
            for name in ("b.json", "a.json"):
                (Path(d) / name).write_text(json.dumps(PAY))
            with self.assertRaises(SystemExit) as raised:
                gen.load(Path(d))
            self.assertIn("listed twice", str(raised.exception))

    def test_the_checked_in_file_is_current(self) -> None:
        self.assertEqual(gen.main(["--check"]), 0)


class _Provisioning:
    """Grafana's alerting provisioning API, per organization."""

    def provisioning(self, method: str, path: str, body: Any, org: int) -> Any:
        store = self.alerting.setdefault(org, {"points": {}, "rules": {}, "policy": None})
        if path == "contact-points":
            if method == "GET":
                return list(store["points"].values())
            store["points"][body["uid"]] = body
            return body
        if path.startswith("folder/"):
            group = path.rsplit("/", 1)[1]
            if method == "GET":
                rules = [r for r in store["rules"].values() if r["ruleGroup"] == group]
                return {"title": group, "interval": store.setdefault("intervals", {}).get(group, 60),
                        "rules": rules} if rules else None
            store.setdefault("intervals", {})[group] = body["interval"]
            assert [r["uid"] for r in body["rules"]] == [r["uid"] for r in store["rules"].values()
                                                       if r["ruleGroup"] == group], "the group whole"
            return body
        if path.startswith("contact-points/"):
            store["points"][path.split("/", 1)[1]] = body
            return body
        if path == "policies":
            store["policy"] = body
            return {}
        if path == "alert-rules":
            if method == "GET":
                return [{**r, "folderUID": r["folderUID"]} for r in store["rules"].values()]
            assert body["uid"] not in store["rules"]
            store["rules"][body["uid"]] = body
            return body
        if path.startswith("alert-rules/"):
            uid = path.split("/", 1)[1]
            if method == "DELETE":
                store["rules"].pop(uid)
            else:
                assert uid in store["rules"]
                store["rules"][uid] = body
            return {}
        raise AssertionError(path)


class FakeGrafana(_Provisioning):
    """Enough of Grafana's API: organizations, data sources and dashboards, per organization."""

    def __init__(self) -> None:
        self.orgs = {"Main Org.": 1}
        self.datasources: dict[tuple[int, str], dict] = {}
        self.dashboards: dict[tuple[int, str], dict] = {}
        self.folders: dict[tuple[int, str], dict] = {}
        self.calls: list[tuple[str, str, int | None]] = []
        self.alerting: dict[int, dict] = {}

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
        if path.startswith("/api/v1/provisioning/"):
            return self.provisioning(method, path[len("/api/v1/provisioning/"):], body, org), 200
        if path.startswith("/api/search?"):
            folder = path.split("folderUIDs=", 1)[1]
            return [{"uid": u} for (o, u), b in self.dashboards.items() if o == org and b["folderUid"] == folder], 200
        if path.startswith("/api/dashboards/uid/") and method == "DELETE":
            self.dashboards.pop((org, path.rsplit("/", 1)[1]))
            return {}, 200
        raise AssertionError(f"unexpected {method} {path}")


class Sync(unittest.TestCase):
    def setUp(self) -> None:
        self.fake = FakeGrafana()
        self.g = sync.Grafana("http://grafana.grafana.svc", "admin", "pw", opener=self.fake)

    def test_a_product_gets_its_own_org_datasources_and_dashboard_and_repeating_changes_nothing(self) -> None:
        out = sync.sync_product(self.g, PAY, "aws")
        self.assertEqual(out, {"product": "PAY", "org": 2, "datasources": ["pay-prod", "pay-nonprod"], "dashboards": []})
        prod = self.fake.datasources[(2, "pay-prod")]
        self.assertEqual(prod["type"], "prometheus")
        self.assertEqual(prod["url"], "http://metrics-reader-222222222222-us-east-1.grafana.svc")
        self.assertEqual(prod["jsonData"]["customQueryParameters"], "project=pay")
        self.assertFalse(prod["editable"])
        self.assertTrue(prod["isDefault"] and not self.fake.datasources[(2, "pay-nonprod")]["isDefault"])
        self.assertIn((2, sync.DASHBOARD_UID), self.fake.dashboards)
        # Everything went to the product's own organization, never the main one.
        self.assertTrue(all(org in (None, 2) for _, _, org in self.fake.calls))
        sync.sync_product(self.g, PAY, "aws")
        self.assertEqual(self.fake.orgs, {"Main Org.": 1, "PAY": 2})
        self.assertEqual(len(self.fake.datasources), 2)

    def test_a_products_own_dashboards_are_kept_exactly_in_its_product_folder(self) -> None:
        out = sync.sync_product(self.g, {**PAY, "dashboards": [board(), board("valxel-pay-agents")]}, "aws")
        org = out["org"]
        self.assertEqual(out["dashboards"], ["valxel-pay-components", "valxel-pay-agents"])
        self.assertEqual(self.fake.dashboards[(org, "valxel-pay-agents")]["folderUid"], "product")
        self.assertEqual(self.fake.dashboards[(org, "valxel-http")]["folderUid"], "valxel")
        # One no longer listed goes; the platform's stays.
        sync.sync_product(self.g, {**PAY, "dashboards": [board()]}, "aws")
        self.assertNotIn((org, "valxel-pay-agents"), self.fake.dashboards)
        self.assertIn((org, "valxel-pay-components"), self.fake.dashboards)
        sync.sync_product(self.g, PAY, "aws")
        self.assertEqual({u for o, u in self.fake.dashboards if o == org}, {"valxel-http"})

    def test_the_job_reads_each_products_dashboards_beside_the_list(self) -> None:
        with tempfile.TemporaryDirectory() as d:
            (Path(d) / "dashboards-PAY.json").write_text(json.dumps([board()]))
            got = sync.with_dashboards([PAY, EMR], d)
        self.assertEqual(got[0]["dashboards"][0]["uid"], "valxel-pay-components")
        self.assertNotIn("dashboards", got[1])

    def test_a_products_rules_run_on_its_production_plane_and_notify_the_tool_with_its_own_token(self) -> None:
        secret = "the-tools-signals-secret"
        out = sync.sync_product(self.g, {**PAY, "alerts": rules("api-fast-burn", "api-at-capacity")}, "aws",
                                tool_url="https://sdlc.example.com/", signals_secret=secret)
        org = out["org"]
        alerting = self.fake.alerting[org]
        [point] = alerting["points"].values()
        self.assertEqual(point["settings"]["url"], "https://sdlc.example.com/api/signals/alertmanager")
        # The product's own token, as the tool derives it: it raises signals for PAY only.
        want = "vxs_" + hmac.new(secret.encode(), b"signals:product:PAY", hashlib.sha256).hexdigest()[:40]
        self.assertEqual(point["settings"]["authorization_credentials"], want)
        self.assertNotIn(secret, json.dumps(alerting))
        self.assertEqual(alerting["policy"]["receiver"], "Valxel SDLC")
        fast = alerting["rules"]["pay-api-fast-burn"]
        self.assertEqual(fast["data"][0]["datasourceUid"], "pay-prod")
        self.assertEqual(fast["labels"]["valxel_product"], "PAY")
        self.assertEqual((fast["folderUID"], fast["for"], fast["noDataState"]), ("product", "2m", "OK"))
        # Each organization gets its own product's token, never another's.
        emr_prod = {**EMR, "planes": {"prod": {"account": "222222222222", "region": "us-east-1"}}}
        emr = sync.sync_product(self.g, {**emr_prod, "alerts": rules("api-fast-burn", product="EMR")}, "aws",
                                tool_url="https://sdlc.example.com", signals_secret=secret)
        [emr_point] = self.fake.alerting[emr["org"]]["points"].values()
        self.assertNotEqual(emr_point["settings"]["authorization_credentials"], want)
        # Rules no longer listed go; the next sync updates rather than duplicates.
        sync.sync_product(self.g, {**PAY, "alerts": rules("api-fast-burn")}, "aws",
                          tool_url="https://sdlc.example.com", signals_secret=secret)
        self.assertEqual(sorted(alerting["rules"]), ["pay-api-fast-burn", "pay-plane-quiet"])
        self.assertEqual(len(alerting["points"]), 1)

    def test_every_production_plane_alerts_when_its_telemetry_stops(self) -> None:
        out = sync.sync_product(self.g, {**PAY, "alerts": []}, "aws",
                                tool_url="https://sdlc.example.com", signals_secret="s")
        quiet = self.fake.alerting[out["org"]]["rules"]["pay-plane-quiet"]
        self.assertEqual(quiet["data"][0]["datasourceUid"], "pay-prod")
        self.assertEqual((quiet["labels"]["valxel_product"], quiet["labels"]["severity"]), ("PAY", "high"))
        # Never reported: nothing, and stays quiet; stopped: fires and keeps firing after the hour.
        self.assertEqual(quiet["noDataState"], "KeepLast")
        self.assertIn("count(up offset 1h) unless count(up)", quiet["data"][0]["model"]["expr"])

    def test_slow_rules_run_less_often_in_groups_of_their_own(self) -> None:
        fast, slow = rules("api-fast-burn", "api-slow-burn")
        slow = {**slow, "every": "30m", "for": "1h"}
        out = sync.sync_product(self.g, {**PAY, "alerts": [fast, slow]}, "aws",
                                tool_url="https://sdlc.example.com", signals_secret="s")
        alerting = self.fake.alerting[out["org"]]
        self.assertEqual(alerting["rules"]["pay-api-slow-burn"]["ruleGroup"], "slo-30m")
        self.assertEqual(alerting["rules"]["pay-api-fast-burn"]["ruleGroup"], "slo-1m")
        self.assertEqual(alerting["intervals"], {"slo-30m": 1800})  # slo-1m is already Grafana's default
        for bad, why in (({"every": "10s"}, "1m to 1h"), ({"every": "2h"}, "1m to 1h"),
                         ({"every": "30m", "for": "45m"}, "a whole number of every")):
            self.assertIn(why, " ".join(gen.check({**PAY, "alerts": [{**slow, **bad}]})), why)

    def test_without_the_secret_or_the_tool_no_organization_notifies_anything(self) -> None:
        for kwargs in ({"tool_url": "https://sdlc.example.com"}, {"signals_secret": "s"}):
            out = sync.sync_product(self.g, {**PAY, "alerts": rules("api-fast-burn")}, "aws", **kwargs)
            self.assertIn("skipped", out["alerts"])
            self.assertNotIn(out["org"], self.fake.alerting)
        nonprod = {**PAY, "planes": {"nonprod": PAY["planes"]["nonprod"]}, "alerts": rules("a")}
        out = sync.sync_product(self.g, nonprod, "aws", tool_url="https://x", signals_secret="s")
        self.assertEqual(out["alerts"], {"skipped": "no production plane"})
        self.assertNotIn("alerts", sync.sync_product(self.g, PAY, "aws"))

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
        self.assertNotIn("${", (ROOT / "gitops/apps/grafana/base/sync/grafana_sync.py").read_text())

    def test_panels_link_to_the_same_windows_logs_on_the_support_page(self) -> None:
        d = sync.dashboard("aws", "PAY", "https://sdlc.example.com/")
        link = d["panels"][0]["fieldConfig"]["defaults"]["links"][0]
        self.assertEqual(link["url"], "https://sdlc.example.com/support?product=PAY&component=$component"
                                      "&env=$environment&from=$__from&to=$__to")
        self.assertTrue(link["targetBlank"])
        self.assertEqual(d["links"][0]["url"], "https://sdlc.example.com/support?product=PAY")
        # Without the tool's address, no links.
        bare = sync.dashboard("aws")
        self.assertEqual(bare["links"], [])
        self.assertEqual(bare["panels"][0]["fieldConfig"]["defaults"]["links"], [])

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


class PlatformSync(unittest.TestCase):
    """The Platform organization (docs/platform-metrics.md): the tool's SLOs, its overdue work and the
    metrics pipeline, notifying the operator through the watchdog's relay, never the tool."""

    TARGETS = json.loads((ROOT / "gitops/apps/grafana/base/sync/platform-slos.json").read_text())["slos"]

    def setUp(self) -> None:
        self.fake = FakeGrafana()
        self.g = sync.Grafana("http://grafana.grafana.svc", "admin", "pw", opener=self.fake)

    def test_every_slo_gets_three_burn_rates_and_the_pipeline_its_own_rules(self) -> None:
        out = sync.sync_platform(self.g, "aws", {}, self.TARGETS)
        alerting = self.fake.alerting[out["platform"]]
        names = set(alerting["rules"])
        for slo in self.TARGETS:
            for burn in ("fast-burn", "medium-burn", "slow-burn"):
                self.assertIn(f"platform-{slo}-{burn}"[:40], names)
        for extra in ("platform-audit-overdue", "platform-runs-overdue", "platform-collector-export-failing",
                      "platform-metrics-quiet"):
            self.assertIn(extra, names)
        self.assertEqual(len(names), 3 * len(self.TARGETS) + 4)
        # Notified through the watchdog, never the tool, and with no credential to hold.
        (point,) = alerting["points"].values()
        self.assertEqual(point["settings"], {"url": sync.PLATFORM_RELAY, "httpMethod": "POST"})
        self.assertEqual(alerting["policy"]["receiver"], "Operator")
        # The data source reads the tools account's own reader, pinned to the platform's project.
        ds = self.fake.datasources[(out["platform"], "valxel-platform")]
        self.assertEqual(ds["jsonData"]["customQueryParameters"], "project=valxel-platform")
        # Repeating changes nothing; a rule no longer wanted goes.
        sync.sync_platform(self.g, "aws", {}, {k: v for k, v in self.TARGETS.items() if k != "api-latency"})
        self.assertFalse(any("api-latency" in r for r in self.fake.alerting[out["platform"]]["rules"]))

    def test_a_burn_rate_is_the_target_s_budget_times_its_multiplier_in_both_windows(self) -> None:
        rules = {a["alert"]: a for a in sync.platform_alerts({"audit-delivered-in-time": 99.9}, "gcp")}
        fast = rules["audit-delivered-in-time-fast-burn"]
        self.assertIn("> 0.0144)", fast["expr"])  # 14.4 x 0.1%
        self.assertIn("[1h]", fast["expr"])
        self.assertIn("[5m]", fast["expr"])
        self.assertIn('valxel_audit_delivery_deadline_total{project="valxel-platform",outcome="late"}', fast["expr"])
        self.assertEqual((fast["labels"]["severity"], fast["every"]), ("critical", "1m"))
        self.assertEqual(rules["audit-overdue"]["labels"]["severity"], "critical")  # pages at once
        self.assertEqual(rules["audit-overdue"]["for"], "1m")
        # Latency reads native histograms on AWS and classic buckets elsewhere.
        aws = {a["alert"]: a for a in sync.platform_alerts({"api-latency": 95}, "aws")}
        self.assertIn("histogram_fraction(0, 1", aws["api-latency-fast-burn"]["expr"])
        gcp = {a["alert"]: a for a in sync.platform_alerts({"api-latency": 95}, "gcp")}
        self.assertIn('le="1"', gcp["api-latency-fast-burn"]["expr"])
        for bad in (100, 0, -1, 101):
            with self.assertRaises(ValueError):
                sync.platform_alerts({"api-latency": bad}, "gcp")

    def test_the_canary_keeps_firing_when_nothing_arrives_at_all(self) -> None:
        quiet = sync.platform_quiet_rule("valxel-platform")
        self.assertEqual(quiet["noDataState"], "KeepLast")
        self.assertIn("valxel_audit_delivery_deadline_total", quiet["data"][0]["model"]["expr"])

    def test_each_cloud_reads_the_platform_s_own_store(self) -> None:
        gcp = sync.platform_datasource("gcp", {"project": "tools-1"}, "tok")
        self.assertIn("/projects/tools-1/", gcp["url"])
        self.assertEqual(gcp["secureJsonData"]["httpHeaderValue1"], "Bearer tok")
        az = sync.platform_datasource("azure", {"query_endpoint": "https://ws.prometheus.monitor.azure.com"})
        self.assertEqual(az["jsonData"]["azureCredentials"], {"authType": "workloadidentity"})
        with self.assertRaises(ValueError):
            sync.platform_datasource("oci", {})


if __name__ == "__main__":
    unittest.main(verbosity=1)
