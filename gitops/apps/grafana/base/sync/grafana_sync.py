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

Who may open an organization is the Valxel SDLC's, at each sign-in (its Support page): Grafana's only
sign-in is the tool, whose groups claim (<PRODUCT>/<Viewer|Editor>) the generated org_mapping turns
into that one organization and role. Nobody is an organization admin, so data sources stay as set.

Only the standard library, so the job needs no packages: stdlib urllib, json.
"""

from __future__ import annotations

import base64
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


def sync_product(g: Grafana, product: dict, cloud: str, token: str = "", tool_url: str = "") -> dict:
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
    return {"product": product["product"], "org": org, "datasources": sources, "dashboards": own}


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
    """Each product with its own dashboards, from dashboards-<PRODUCT>.json where there is one."""
    out = []
    for product in products:
        path = os.path.join(directory, f"dashboards-{product['product']}.json")
        if os.path.exists(path):
            with open(path) as f:
                product = {**product, "dashboards": json.load(f)}
        out.append(product)
    return out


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
            print(json.dumps(sync_product(g, product, cloud, token, os.environ.get("TOOL_URL", ""))))
        except Exception as exc:  # one product's failure doesn't stop the rest
            failed += 1
            print(json.dumps({"product": product.get("product"), "error": str(exc)}), file=sys.stderr)
    return 1 if failed else 0


if __name__ == "__main__":
    sys.exit(main())
