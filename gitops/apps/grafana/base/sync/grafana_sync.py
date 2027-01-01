#!/usr/bin/env python3
"""Keeps one Grafana organization per product, with its data sources and dashboards
(docs/grafana.md). Runs every few minutes in the grafana namespace, with Grafana's admin account.

Open-source Grafana's only boundary between teams is the organization: data source permissions and
team sync are Enterprise features. So each product is its own organization, named by its id, holding:

- one data source per environment plane (nonprod, prod), reading only that product's metrics in
  this installation's cloud: on AWS, where products share a plane's account, CloudWatch's PromQL
  API through that account's metrics reader, which adds the product's project to every query;
  Managed Service for Prometheus in its Google Cloud project; or its Azure Monitor workspace;
- the platform's dashboards (HTTP requests, errors and latency per route), the same PromQL on every
  cloud apart from how a latency percentile is read, in its Platform folder;
- the product's own dashboards (dashboards-<PRODUCT>.json beside products.json): what the Valxel SDLC
  rendered from the observability plan approved at G4, in its Product folder. One that is no
  longer listed is removed; the platform's checks let them read only the product's planes.
- the product's alert rules (alerts-<PRODUCT>.json): G4's burn-rate and at-capacity rules, run by
  Grafana on the product's production plane. They notify the SDLC tool's incident flow
  (/api/signals/alertmanager, which reads Grafana's webhook as Alertmanager's) with the product's
  own signals token, derived here from the tool's VALXEL_SIGNALS_TOKEN: a product's organization
  holds its own token only, which raises signals for that product and nothing else. Beside them,
  the platform's plane-quiet rule: the production plane stopped sending telemetry.

Who may open an organization is the Valxel SDLC's, at each sign-in (its Support page): Grafana's only
sign-in is the tool, whose groups claim (<PRODUCT>/<Viewer|Editor>) the generated org_mapping turns
into that one organization and role. Nobody is an organization admin, so data sources stay as set.

Only the standard library, so the job needs no packages: stdlib urllib, json.
"""

from __future__ import annotations

import base64
import hashlib
import hmac
import json
import os
import sys
import urllib.error
import urllib.parse
import urllib.request
from typing import Any

# How each cloud's PromQL reads the request histogram the templates publish
# (http_server_requests_seconds). CloudWatch stores histograms as native (exponential) ones, read
# without _bucket and le; the others keep the classic buckets.
NATIVE_HISTOGRAMS = {"aws": True, "gcp": False, "azure": False}
PLANES = ("prod", "nonprod")  # prod first: the dashboards open on production
DASHBOARD_UID = "valxel-http"
PRODUCT_FOLDER = "product"
CONTACT_POINT = "valxel-sdlc"   # each product organization's one contact point: the SDLC tool
RULE_GROUP = "slo"            # rules are grouped by how often they run: slo-1m, slo-5m, slo-30m


class Grafana:
    """Grafana's HTTP API as its admin, in one organization at a time (X-Grafana-Org-Id)."""

    def __init__(self, url: str, user: str, password: str, opener=None) -> None:
        self.url = url.rstrip("/")
        self.auth = "Basic " + base64.b64encode(f"{user}:{password}".encode()).decode()
        self.open = opener or urllib.request.urlopen

    def call(self, method: str, path: str, body: Any = None, org: int | None = None) -> Any:
        req = urllib.request.Request(self.url + path, method=method,
                                     data=None if body is None else json.dumps(body).encode())
        req.add_header("Authorization", self.auth)
        req.add_header("Content-Type", "application/json")
        if org is not None:
            req.add_header("X-Grafana-Org-Id", str(org))
        try:
            with self.open(req, timeout=30) as resp:
                text = resp.read().decode() or "null"
        except urllib.error.HTTPError as exc:
            if exc.code == 404:
                return None
            raise RuntimeError(f"{method} {path}: {exc.code} {exc.read().decode()[:300]}") from exc
        return json.loads(text)


def datasource(product: dict, plane: str, where: dict, cloud: str, token: str = "") -> dict:
    """The data source for one of the product's planes, as Grafana's API takes it."""
    name = f"{product['product']} {plane}"
    uid = f"{product['product'].lower()}-{plane}"
    base = {"name": name, "uid": uid, "access": "proxy", "isDefault": plane == "prod", "editable": False}
    if cloud == "aws":
        # Products share a plane's account, so the product's queries go through that account's
        # metrics reader, which pins them to its project (scripts/grafana-products.py makes the
        # readers). Nobody in the organization may edit the data source, so nobody unpins it.
        reader = f"metrics-reader-{where['account']}-{where['region']}"
        return {**base, "type": "prometheus", "url": f"http://{reader}.grafana.svc",
                "jsonData": {"httpMethod": "POST", "customQueryParameters": f"project={product['project']}"}}
    if cloud == "gcp":
        # Managed Service for Prometheus' query API, with a token this job refreshes each run
        # (Google's own datasource-syncer does the same).
        return {**base, "type": "prometheus",
                "url": f"https://monitoring.googleapis.com/v1/projects/{where['project']}/location/global/prometheus",
                "jsonData": {"httpMethod": "POST", "httpHeaderName1": "Authorization"},
                "secureJsonData": {"httpHeaderValue1": f"Bearer {token}"}}
    if cloud == "azure":
        # In a customer's subscription Grafana signs in as the valxel-grafana identity their connect
        # template made, which trusts only Grafana's own service account (tenant, client_id).
        creds = {"authType": "workloadidentity", **({"tenantId": where["tenant"], "clientId": where["client_id"]}
                                                    if "tenant" in where else {})}
        return {**base, "type": "prometheus", "url": where["query_endpoint"],
                "jsonData": {"httpMethod": "POST", "azureCredentials": creds}}
    raise ValueError(f"{product['product']}: cloud {cloud!r} isn't aws, gcp or azure")


def _latency(q: float, native: bool, by: str, sel: str) -> str:
    if native:
        return f"histogram_quantile({q}, sum by ({by}) (rate(http_server_requests_seconds{{{sel}}}[$__rate_interval])))"
    return (f"histogram_quantile({q}, sum by ({by}, le) "
            f"(rate(http_server_requests_seconds_bucket{{{sel}}}[$__rate_interval])))")


def support_links(product_id: str, tool_url: str) -> tuple[list[dict], list[dict]]:
    """Links from the dashboard to the product's Support page in the SDLC tool, which reads logs and
    request traces through the environment's OpenChoreo observer (they aren't in Grafana): a panel's
    link carries the component, environment and the time range shown. Grafana fills in $component,
    $environment, $__from and $__to (epoch ms) when it's clicked."""
    if not tool_url:
        return [], []
    page = f"{tool_url.rstrip('/')}/support?product={urllib.parse.quote(product_id)}"
    window = f"{page}&component=$component&env=$environment&from=$__from&to=$__to"
    return ([{"title": "Logs for this window, on the Support page", "url": window, "targetBlank": True}],
            [{"title": "Logs and request traces", "type": "link", "url": page, "targetBlank": True,
              "icon": "doc", "tooltip": "In the SDLC tool, through the environment's OpenChoreo observer"}])


def dashboard(cloud: str, product_id: str = "", tool_url: str = "") -> dict:
    """HTTP requests, errors and latency per route for one component in one environment, with links
    to the same window's logs on the product's Support page when the tool's address is known."""
    native = NATIVE_HISTOGRAMS[cloud]
    panel_links, dash_links = support_links(product_id, tool_url)
    sel = 'environment="$environment", component="$component"'
    count = f"http_server_requests_seconds_count{{{sel}}}"

    def panel(pid: int, title: str, targets: list[tuple[str, str]], unit: str, x: int, y: int,
              w: int = 12) -> dict:
        return {"id": pid, "type": "timeseries", "title": title,
                "datasource": {"uid": "$datasource"}, "gridPos": {"x": x, "y": y, "w": w, "h": 8},
                "fieldConfig": {"defaults": {"unit": unit, "links": panel_links}, "overrides": []},
                "targets": [{"refId": chr(65 + i), "expr": e, "legendFormat": legend,
                             "datasource": {"uid": "$datasource"}} for i, (e, legend) in enumerate(targets)]}

    return {
        "uid": DASHBOARD_UID, "title": "HTTP requests", "tags": ["valxel", "http"], "editable": True,
        "schemaVersion": 39, "time": {"from": "now-6h", "to": "now"}, "refresh": "1m", "links": dash_links,
        "description": "Requests, errors and latency per route, from each component's own metrics "
                       "(http_server_requests_seconds on its management port). Managed by the platform: "
                       "copy it to change it.",
        "templating": {"list": [
            {"name": "datasource", "label": "Plane", "type": "datasource", "query": "prometheus"},
            {"name": "environment", "label": "Environment", "type": "query",
             "datasource": {"uid": "$datasource"}, "refresh": 2,
             "query": {"query": "label_values(http_server_requests_seconds_count, environment)", "refId": "env"}},
            {"name": "component", "label": "Component", "type": "query",
             "datasource": {"uid": "$datasource"}, "refresh": 2,
             "query": {"query": 'label_values(http_server_requests_seconds_count{environment="$environment"}, component)',
                       "refId": "component"}},
        ]},
        "panels": [
            panel(1, "Requests per second, by route", [(f"sum by (uri) (rate({count}[$__rate_interval]))", "{{uri}}")],
                  "reqps", 0, 0),
            panel(2, "Server errors (5xx), share of requests",
                  [(f'sum by (uri) (rate(http_server_requests_seconds_count{{{sel}, outcome="SERVER_ERROR"}}[$__rate_interval]))'
                    f" / sum by (uri) (rate({count}[$__rate_interval]))", "{{uri}}")], "percentunit", 12, 0),
            panel(3, "Latency p95, by route", [(_latency(0.95, native, "uri", sel), "{{uri}}")], "s", 0, 8),
            panel(4, "Latency, all routes", [(_latency(q, native, "component", sel), f"p{int(q * 100)}")
                                             for q in (0.5, 0.95, 0.99)], "s", 12, 8),
            panel(5, "Requests per second, by status", [(f"sum by (status) (rate({count}[$__rate_interval]))", "{{status}}")],
                  "reqps", 0, 16, 24),
        ],
    }


def gcp_token(opener=None) -> str:
    """An access token for this pod's Google service account (GKE Workload Identity)."""
    req = urllib.request.Request(
        "http://metadata.google.internal/computeMetadata/v1/instance/service-accounts/default/token",
        headers={"Metadata-Flavor": "Google"})
    with (opener or urllib.request.urlopen)(req, timeout=10) as resp:
        return json.loads(resp.read())["access_token"]


def org_id(g: Grafana, name: str) -> int:
    found = g.call("GET", f"/api/orgs/name/{urllib.request.quote(name)}")
    if found:
        return int(found["id"])
    return int(g.call("POST", "/api/orgs", {"name": name})["orgId"])


def sync_product(g: Grafana, product: dict, cloud: str, token: str = "", tool_url: str = "",
                 signals_secret: str = "") -> dict:
    """One product's organization, data sources and dashboards. Safe to repeat."""
    wanted = [datasource(product, plane, where, cloud, token)  # a bad entry fails before anything changes
              for plane in PLANES if (where := (product.get("planes") or {}).get(plane))]
    org = org_id(g, product["product"])
    sources = []
    for ds in wanted:
        have = g.call("GET", f"/api/datasources/uid/{ds['uid']}", org=org)
        if have:
            g.call("PUT", f"/api/datasources/uid/{ds['uid']}", {**ds, "id": have["id"]}, org=org)
        else:
            g.call("POST", "/api/datasources", ds, org=org)
        sources.append(ds["uid"])
    folder = g.call("GET", "/api/folders/valxel", org=org) or g.call(
        "POST", "/api/folders", {"uid": "valxel", "title": "Platform"}, org=org)
    g.call("POST", "/api/dashboards/db", {"dashboard": dashboard(cloud, product["product"], tool_url),
                                          "folderUid": folder["uid"],
                                          "overwrite": True, "message": "platform sync"}, org=org)
    own = product_dashboards(g, org, product.get("dashboards") or [])
    out = {"product": product["product"], "org": org, "datasources": sources, "dashboards": own}
    if product.get("alerts") is not None:
        out["alerts"] = product_alerts(g, org, product, signals_secret, tool_url)
    return out


def signals_token(secret: str, product_id: str) -> str:
    """The product's own signals token, as the SDLC tool derives it (ops/signal_tokens.py)."""
    msg = f"signals:product:{product_id}".encode()
    return "vxs_" + hmac.new(secret.encode(), msg, hashlib.sha256).hexdigest()[:40]


def rule(product: dict, alert: dict, datasource: str) -> dict:
    """One of G4's rules as a Grafana-managed rule: its PromQL on the production plane, firing
    while it returns anything (a burn rate over its threshold, pods at the approved maximum).
    Its group is evaluated as often as the rule says (`every`: a slow burn over 3 days needn't be
    looked at every minute, and each look is charged by the samples it scans on AWS)."""
    pid = product["product"]
    return {
        "uid": f"{pid.lower()}-{alert['alert']}"[:40], "title": alert["alert"],
        "ruleGroup": f"{RULE_GROUP}-{alert.get('every', '1m')}",
        "folderUID": PRODUCT_FOLDER, "condition": "C", "for": alert.get("for", "5m"),
        "data": [
            {"refId": "A", "datasourceUid": datasource, "relativeTimeRange": {"from": 600, "to": 0},
             "model": {"refId": "A", "expr": alert["expr"], "instant": True}},
            {"refId": "B", "datasourceUid": "__expr__",
             "model": {"refId": "B", "type": "reduce", "expression": "A", "reducer": "last"}},
            {"refId": "C", "datasourceUid": "__expr__",
             "model": {"refId": "C", "type": "threshold", "expression": "B",
                       "conditions": [{"evaluator": {"type": "gt", "params": [0]}}]}},
        ],
        # Quiet is fine; a query that stops working keeps its last state rather than paging.
        "noDataState": "OK", "execErrState": "KeepLast",
        "labels": {**alert.get("labels", {}), "valxel_product": pid},
        "annotations": alert.get("annotations", {}),
    }


def quiet_rule(product: dict, datasource: str) -> dict:
    """The platform's own rule on every product's production plane: its telemetry stopped (the
    plane's collector, its exporter or the cloud's metrics store), so every other rule would go
    quiet instead of firing. `up` is the collector's own series per pod it scrapes: it returns 0
    while scrapes arrive, the pod count when they stopped within the hour, and nothing after that,
    which keeps the last state (still firing). A product that never ran in production has nothing
    either, and so never fires; one whose every pod is scaled away on purpose does."""
    pid = product["product"]
    body = rule(product, {
        "alert": "plane-quiet", "for": "10m",
        "expr": "(count(up offset 1h) unless count(up)) or (count(up) * 0)",
        "labels": {"severity": "high", "environment": "production"},
        "annotations": {"summary": f"No telemetry from {pid}'s production plane",
                        "description": "Nothing scraped from the product's pods for 10 minutes: its other "
                                       "alerts can't fire until the plane's metrics pipeline sends again."}},
        datasource)
    return {**body, "noDataState": "KeepLast"}


def product_alerts(g: Grafana, org: int, product: dict, secret: str, tool_url: str) -> dict:
    """The product's rules, exactly, notifying the SDLC tool. Without the secret or the tool's
    address nothing is changed: an organization never notifies anywhere else."""
    alerts = product.get("alerts") or []
    if not secret or not tool_url:
        return {"skipped": "VALXEL_SIGNALS_TOKEN or TOOL_URL isn't set"}
    if "prod" not in product.get("planes", {}):
        return {"skipped": "no production plane"}
    url = tool_url.rstrip("/") + "/api/signals/alertmanager"
    point = {"uid": CONTACT_POINT, "name": "Valxel SDLC", "type": "webhook", "disableResolveMessage": False,
             "settings": {"url": url, "httpMethod": "POST", "authorization_scheme": "Bearer",
                          "authorization_credentials": signals_token(secret, product["product"])}}
    points = g.call("GET", "/api/v1/provisioning/contact-points", org=org) or []
    if any(c.get("uid") == CONTACT_POINT for c in points):
        g.call("PUT", f"/api/v1/provisioning/contact-points/{CONTACT_POINT}", point, org=org)
    else:
        g.call("POST", "/api/v1/provisioning/contact-points", point, org=org)
    g.call("PUT", "/api/v1/provisioning/policies",
           {"receiver": "Valxel SDLC", "group_by": ["alertname", "component"],
            "group_wait": "30s", "group_interval": "5m", "repeat_interval": "4h"}, org=org)
    if not g.call("GET", f"/api/folders/{PRODUCT_FOLDER}", org=org):
        g.call("POST", "/api/folders", {"uid": PRODUCT_FOLDER, "title": "Product"}, org=org)
    prod = f"{product['product'].lower()}-prod"
    wanted = {r["uid"]: r for r in [*(rule(product, a, prod) for a in alerts), quiet_rule(product, prod)]}
    have = {r["uid"] for r in g.call("GET", "/api/v1/provisioning/alert-rules", org=org) or []
            if r.get("folderUID") == PRODUCT_FOLDER}
    for uid, body in wanted.items():
        if uid in have:
            g.call("PUT", f"/api/v1/provisioning/alert-rules/{uid}", body, org=org)
        else:
            g.call("POST", "/api/v1/provisioning/alert-rules", body, org=org)
    for gone in sorted(have - set(wanted)):
        g.call("DELETE", f"/api/v1/provisioning/alert-rules/{gone}", org=org)
    # Each group's interval, read back and written whole (a group is replaced as a whole).
    for group in sorted({r["ruleGroup"] for r in wanted.values()}):
        path = f"/api/v1/provisioning/folder/{PRODUCT_FOLDER}/rule-groups/{group}"
        current = g.call("GET", path, org=org) or {}
        seconds = _seconds(group.rsplit("-", 1)[1])
        if current and current.get("interval") != seconds:
            g.call("PUT", path, {**current, "interval": seconds}, org=org)
    return {"rules": sorted(wanted), "notifies": url}


def _seconds(duration: str) -> int:
    return int(duration[:-1]) * {"s": 1, "m": 60, "h": 3600, "d": 86400}[duration[-1]]


def product_dashboards(g: Grafana, org: int, boards: list[dict]) -> list[str]:
    """The product's own dashboards in its Product folder, exactly: listed ones written, others removed."""
    if not boards and not g.call("GET", f"/api/folders/{PRODUCT_FOLDER}", org=org):
        return []
    folder = g.call("GET", f"/api/folders/{PRODUCT_FOLDER}", org=org) or g.call(
        "POST", "/api/folders", {"uid": PRODUCT_FOLDER, "title": "Product"}, org=org)
    wanted = []
    for b in boards:
        g.call("POST", "/api/dashboards/db", {"dashboard": {**b, "id": None}, "folderUid": folder["uid"],
                                              "overwrite": True, "message": "product sync"}, org=org)
        wanted.append(b["uid"])
    found = g.call("GET", f"/api/search?type=dash-db&folderUIDs={PRODUCT_FOLDER}", org=org) or []
    for gone in sorted({d["uid"] for d in found} - set(wanted)):
        g.call("DELETE", f"/api/dashboards/uid/{gone}", org=org)
    return wanted


def with_dashboards(products: list[dict], directory: str) -> list[dict]:
    """Each product with its own dashboards and alert rules, from dashboards-<PRODUCT>.json and
    alerts-<PRODUCT>.json where there are ones."""
    out = []
    for product in products:
        for key in ("dashboards", "alerts"):
            path = os.path.join(directory, f"{key}-{product['product']}.json")
            if os.path.exists(path):
                with open(path) as f:
                    product = {**product, key: json.load(f)}
        out.append(product)
    return out


# ------------------------------------------------------------------ the Platform organization
#
# The platform's own metrics (the tool's /metrics and the agent-trace collector's, project
# valxel-platform in the tools cluster's store: docs/platform-metrics.md) and its rules: the tool's
# SLOs as burn rates (ADR 0013, O2), its overdue work, and the pipeline itself (OBS-07). It notifies
# the operator through the watchdog's relay and the cloud's event alarm, never through the tool,
# since these are for when the tool may be down.

PLATFORM_ORG = "Platform"
PLATFORM_DS = "valxel-platform"
PLATFORM_FOLDER = "platform-slo"
PLATFORM_POINT = "valxel-operator"
PLATFORM_RELAY = "http://valxel-watchdog.valxel-watchdog.svc:8080/grafana"
PLATFORM_SEL = 'project="valxel-platform"'
# The product table's burn rates (agentic-sdlc ops/observability.py BURN_RATES), over 30 days.
BURN_RATES = (
    {"name": "fast-burn", "rate": 14.4, "long": "1h", "short": "5m", "for": "2m", "every": "1m", "severity": "critical"},
    {"name": "medium-burn", "rate": 6.0, "long": "6h", "short": "30m", "for": "15m", "every": "5m", "severity": "high"},
    {"name": "slow-burn", "rate": 1.0, "long": "3d", "short": "6h", "for": "1h", "every": "30m", "severity": "warning"},
)


def _share(bad: str, all_: str, w: str) -> str:
    return f"(sum(increase({bad}[{w}])) / sum(increase({all_}[{w}])))"


def slo_errors(slo: str, w: str, native: bool) -> str:
    """The share of the window's work that missed the SLO, as PromQL over the platform's series."""
    sel = PLATFORM_SEL
    if slo == "api-availability":
        return _share(f'valxel_http_requests_total{{{sel},code="5xx"}}', f"valxel_http_requests_total{{{sel}}}", w)
    if slo == "api-latency":
        if native:  # CloudWatch keeps histograms as native ones (docs/product-telemetry.md)
            return f"(1 - histogram_fraction(0, 1, sum(rate(valxel_http_request_seconds{{{sel}}}[{w}]))))"
        return ("(1 - " + _share(f'valxel_http_request_seconds_bucket{{{sel},le="1"}}',
                                 f"valxel_http_request_seconds_count{{{sel}}}", w) + ")")
    if slo == "runs-start-in-time":
        return _share(f'valxel_queue_start_deadline_total{{{sel},outcome="late"}}',
                      f"valxel_queue_start_deadline_total{{{sel}}}", w)
    if slo == "agent-sessions":  # a provider outage (unavailable) counts as a failure
        return _share(f'valxel_agent_sessions_total{{{sel},outcome!="success"}}',
                      f"valxel_agent_sessions_total{{{sel}}}", w)
    if slo == "audit-delivered-in-time":
        return _share(f'valxel_audit_delivery_deadline_total{{{sel},outcome="late"}}',
                      f"valxel_audit_delivery_deadline_total{{{sel}}}", w)
    raise ValueError(f"unknown platform SLO {slo!r}")


def platform_alerts(targets: dict, cloud: str) -> list[dict]:
    """Every Platform rule, as the product rules' shape (rule() above takes them)."""
    native = cloud == "aws"
    out = []
    for slo, target in sorted(targets.items()):
        budget = 1 - float(target) / 100
        if not 0 < budget < 1:
            raise ValueError(f"platform SLO {slo}: target {target} must be between 0 and 100")
        for b in BURN_RATES:
            limit = f"{b['rate'] * budget:.6g}"
            out.append({
                "alert": f"{slo}-{b['name']}", "for": b["for"], "every": b["every"],
                "expr": f"({slo_errors(slo, b['long'], native)} > {limit}) and "
                        f"({slo_errors(slo, b['short'], native)} > {limit})",
                "labels": {"severity": b["severity"], "component": "valxel-sdlc", "slo": slo},
                "annotations": {"summary": f"The SDLC tool's {slo} SLO ({target}%) is burning {b['rate']}x too fast"}})
    out += [
        # Any audit record the sink hasn't confirmed after 15 minutes pages at once: a decision that
        # can't be recorded doesn't happen (ADR 0013). Shared gauges: the largest across replicas.
        {"alert": "audit-overdue", "for": "1m", "every": "1m",
         "expr": f"max(valxel_audit_overdue{{{PLATFORM_SEL}}}) > 0",
         "labels": {"severity": "critical", "component": "valxel-sdlc"},
         "annotations": {"summary": "Audit records not delivered to the audit sink after 15 minutes"}},
        {"alert": "runs-overdue", "for": "5m", "every": "1m",
         "expr": f"max(valxel_queue_overdue{{{PLATFORM_SEL}}}) > 0",
         "labels": {"severity": "high", "component": "valxel-sdlc"},
         "annotations": {"summary": "Queued runs not started after 15 minutes"}},
        # OBS-07: the collector can't export spans, metrics or logs. Failed metric exports can't arrive
        # through the pipeline that failed: platform-metrics-quiet below notices those.
        {"alert": "collector-export-failing", "for": "10m", "every": "1m",
         "expr": "sum(rate({__name__=~\"otelcol_exporter_send_failed_(spans|metric_points|log_records)(_total)?\", "
                 f"{PLATFORM_SEL}}}[10m])) > 0",
         "labels": {"severity": "high", "component": "agent-traces-collector"},
         "annotations": {"summary": "The agent-trace collector is failing to export to the cloud's stores"}},
    ]
    return out


def platform_quiet_rule(datasource: str) -> dict:
    """The canary: the tool's zero-published deadline counters stopped arriving (the tool, the
    scrape, the collector, its exporter or the store). As plane-quiet: nothing at all after an hour
    keeps the last state, so it keeps firing."""
    series = f"valxel_audit_delivery_deadline_total{{{PLATFORM_SEL}}}"
    body = rule({"product": PLATFORM_ORG}, {
        "alert": "platform-metrics-quiet", "for": "10m",
        "expr": f"(count({series} offset 1h) unless count({series})) or (count({series}) * 0)",
        "labels": {"severity": "high", "component": "platform-metrics"},
        "annotations": {"summary": "No metrics from the SDLC tool for 10 minutes",
                        "description": "The tool, the collector's scrape, its exporter or the metrics store "
                                       "stopped: the Platform rules can't fire until metrics arrive again."}},
        datasource)
    return {**body, "folderUID": PLATFORM_FOLDER, "noDataState": "KeepLast"}


def platform_datasource(cloud: str, where: dict, token: str = "") -> dict:
    base = {"name": "Platform", "uid": PLATFORM_DS, "access": "proxy", "isDefault": True, "editable": False}
    if cloud == "aws":  # the tools account's reader (../aws/platform-reader.yaml), pinned to the platform's project
        return {**base, "type": "prometheus", "url": "http://metrics-reader-platform.grafana.svc",
                "jsonData": {"httpMethod": "POST", "customQueryParameters": "project=valxel-platform"}}
    if cloud == "gcp":
        return {**base, "type": "prometheus",
                "url": f"https://monitoring.googleapis.com/v1/projects/{where['project']}/location/global/prometheus",
                "jsonData": {"httpMethod": "POST", "httpHeaderName1": "Authorization"},
                "secureJsonData": {"httpHeaderValue1": f"Bearer {token}"}}
    if cloud == "azure":  # Grafana's own identity in the tools plane (Monitoring Data Reader there)
        return {**base, "type": "prometheus", "url": where["query_endpoint"],
                "jsonData": {"httpMethod": "POST", "azureCredentials": {"authType": "workloadidentity"}}}
    raise ValueError(f"cloud {cloud!r} isn't aws, gcp or azure")


def _upsert(g: Grafana, org: int, kind: str, uid: str, body: dict) -> None:
    have = g.call("GET", f"/api/v1/provisioning/{kind}", org=org) or []
    if any(x.get("uid") == uid for x in have):
        g.call("PUT", f"/api/v1/provisioning/{kind}/{uid}", body, org=org)
    else:
        g.call("POST", f"/api/v1/provisioning/{kind}", body, org=org)


def sync_platform(g: Grafana, cloud: str, where: dict, targets: dict, token: str = "") -> dict:
    """The Platform organization: its data source, rules and one contact point, the operator."""
    org = org_id(g, PLATFORM_ORG)
    ds = platform_datasource(cloud, where, token)
    have = g.call("GET", f"/api/datasources/uid/{ds['uid']}", org=org)
    if have:
        g.call("PUT", f"/api/datasources/uid/{ds['uid']}", {**ds, "id": have["id"]}, org=org)
    else:
        g.call("POST", "/api/datasources", ds, org=org)
    if not g.call("GET", f"/api/folders/{PLATFORM_FOLDER}", org=org):
        g.call("POST", "/api/folders", {"uid": PLATFORM_FOLDER, "title": "Platform SLOs"}, org=org)
    _upsert(g, org, "contact-points", PLATFORM_POINT,
            {"uid": PLATFORM_POINT, "name": "Operator", "type": "webhook", "disableResolveMessage": False,
             "settings": {"url": PLATFORM_RELAY, "httpMethod": "POST"}})
    g.call("PUT", "/api/v1/provisioning/policies",
           {"receiver": "Operator", "group_by": ["alertname"], "group_wait": "30s", "group_interval": "5m",
            "repeat_interval": "4h"}, org=org)
    rules = [{**rule({"product": PLATFORM_ORG}, a, PLATFORM_DS), "folderUID": PLATFORM_FOLDER,
              "ruleGroup": f"platform-{a['every']}", "uid": f"platform-{a['alert']}"[:40]}
             for a in platform_alerts(targets, cloud)]
    quiet = platform_quiet_rule(PLATFORM_DS)
    wanted = {r["uid"]: r for r in [*rules, {**quiet, "uid": "platform-metrics-quiet",
                                             "ruleGroup": "platform-1m"}]}
    existing = {r["uid"] for r in g.call("GET", "/api/v1/provisioning/alert-rules", org=org) or []
                if r.get("folderUID") == PLATFORM_FOLDER}
    for uid, body in wanted.items():
        if uid in existing:
            g.call("PUT", f"/api/v1/provisioning/alert-rules/{uid}", body, org=org)
        else:
            g.call("POST", "/api/v1/provisioning/alert-rules", body, org=org)
    for gone in sorted(existing - set(wanted)):
        g.call("DELETE", f"/api/v1/provisioning/alert-rules/{gone}", org=org)
    for group in sorted({r["ruleGroup"] for r in wanted.values()}):
        path = f"/api/v1/provisioning/folder/{PLATFORM_FOLDER}/rule-groups/{group}"
        current = g.call("GET", path, org=org) or {}
        seconds = _seconds(group.rsplit("-", 1)[1])
        if current and current.get("interval") != seconds:
            g.call("PUT", path, {**current, "interval": seconds}, org=org)
    return {"platform": org, "rules": sorted(wanted), "notifies": PLATFORM_RELAY}


def main() -> int:
    cloud = os.environ["CLOUD"]
    path = os.environ.get("PRODUCTS", "/config/products.json")
    with open(path) as f:
        products = with_dashboards(json.load(f), os.path.dirname(path))
    g = Grafana(os.environ.get("GRAFANA_URL", "http://grafana.grafana.svc"), os.environ["GF_ADMIN_USER"],
                os.environ["GF_ADMIN_PASSWORD"])
    token = gcp_token() if cloud == "gcp" else ""
    failed = 0
    for product in products:
        try:
            print(json.dumps(sync_product(g, product, cloud, token, os.environ.get("TOOL_URL", ""),
                                          os.environ.get("VALXEL_SIGNALS_TOKEN", ""))))
        except Exception as exc:  # one product's failure doesn't stop the rest
            failed += 1
            print(json.dumps({"product": product.get("product"), "error": str(exc)}), file=sys.stderr)
    if os.environ.get("PLATFORM_METRICS"):  # where the platform's own metrics are (the cloud's overlay)
        try:
            with open(os.environ.get("PLATFORM_SLOS", "/sync/platform-slos.json")) as f:
                targets = json.load(f)["slos"]
            print(json.dumps(sync_platform(g, cloud, json.loads(os.environ["PLATFORM_METRICS"]), targets, token)))
        except Exception as exc:
            failed += 1
            print(json.dumps({"platform": PLATFORM_ORG, "error": str(exc)}), file=sys.stderr)
    return 1 if failed else 0


if __name__ == "__main__":
    sys.exit(main())
