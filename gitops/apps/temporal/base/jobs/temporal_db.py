#!/usr/bin/env python3
"""Temporal's database sign-in on catalog clouds (docs/temporal.md). It runs in MLflow's image, which
carries the three clouds' SDKs and psycopg2, as a native sidecar of the server and of the schema job:

    keep <dir>  waits until the catalog has made the login, then
                - writes <dir>/config.yaml: /files/temporal.yaml with the login's values in;
                - writes <dir>/db.env: the same values, for the schema job's shell;
                - creates the two schemas if they aren't there (as the owner role);
                - keeps <dir>/token a fresh token from the pod's own workload identity (MLflow's
                  sitecustomize.py: RDS IAM, Cloud SQL IAM or Entra), rewritten every minute.
It reads two objects' status in its own namespace, through the Kubernetes API:
    PostgresLogin    temporal  host, port, database, the role it signs in as, the owner role, how
    WorkloadIdentity temporal  the identity (Azure: its client ID)
No password exists: the token lasts 15 minutes and Temporal reads it for each new connection (VX-20).
"""

from __future__ import annotations

import importlib.util
import json
import os
import re
import ssl
import sys
import time
import urllib.error
import urllib.request
from pathlib import Path

# MLflow's token code (gitops/apps/mlflow/base/jobs/sitecustomize.py, in this ConfigMap beside this
# file), loaded by path: Python may have imported another sitecustomize at start. It installs nothing
# here (VALXEL_DB_AUTH isn't set).
_spec = importlib.util.spec_from_file_location("valxel_db_tokens", Path(__file__).with_name("sitecustomize.py"))
_tokens = importlib.util.module_from_spec(_spec)
_spec.loader.exec_module(_tokens)
Tokens = _tokens.Tokens

SA_DIR = "/var/run/secrets/kubernetes.io/serviceaccount"
OBJECTS = {
    "login": ("platform.valxel.dev/v1alpha1", "postgreslogins", "temporal"),
    "identity": ("aws.platform.valxel.dev/v1alpha1", "workloadidentities", "temporal"),
}
AUTHS = ("aws-iam", "gcp-iam", "azure-entra")


class NotReady(Exception):
    """Something isn't made yet; keep waits and asks again."""


def settings(login: dict, identity: dict) -> dict[str, str]:
    """The login's values, from the two objects' status. Raises NotReady naming what's missing."""
    missing = [f"PostgresLogin temporal: status.{k}" for k in ("host", "database", "username", "auth", "role")
               if not login.get(k)]
    missing += ["WorkloadIdentity temporal: status.roleArn"] if not identity.get("roleArn") else []
    if missing:
        raise NotReady("waiting for " + ", ".join(missing))
    if login["auth"] not in AUTHS:
        raise SystemExit(f"PostgresLogin temporal signs in with {login['auth']!r}; this knows {', '.join(AUTHS)}")
    out = {"HOST": login["host"], "PORT": str(login.get("port") or "5432"), "DATABASE": login["database"],
           "USER": login["username"], "ROLE": login["role"], "AUTH": login["auth"]}
    if login["auth"] == "azure-entra":
        out["AZURE_CLIENT_ID"] = identity["roleArn"]  # Azure: the identity's client ID
    return out


def render(template: str, s: dict[str, str]) -> str:
    for k in ("HOST", "PORT", "DATABASE", "USER", "ROLE"):
        template = template.replace(f"@{k}@", s[k])
    left = sorted(set(re.findall(r"@[A-Z_]+@", template)))
    if left:
        raise SystemExit(f"temporal.yaml has values nothing fills in: {left}")
    return template


def write(path: str, text: str) -> None:
    """All or nothing: a reader never sees half a file."""
    tmp = path + ".tmp"
    with open(tmp, "w") as f:
        f.write(text)
    os.replace(tmp, path)


def get_status(api: str, resource: str, name: str, namespace: str) -> dict:
    """An object's status through the in-cluster API, as this pod's service account. {} if not there."""
    host = os.environ.get("KUBERNETES_SERVICE_HOST", "kubernetes.default.svc")
    port = os.environ.get("KUBERNETES_SERVICE_PORT", "443")
    url = f"https://{host}:{port}/apis/{api}/namespaces/{namespace}/{resource}/{name}"
    with open(f"{SA_DIR}/token") as f:
        token = f.read().strip()
    req = urllib.request.Request(url, headers={"Authorization": f"Bearer {token}", "Accept": "application/json"})
    try:
        with urllib.request.urlopen(req, context=ssl.create_default_context(cafile=f"{SA_DIR}/ca.crt"),
                                    timeout=10) as r:
            return json.load(r).get("status") or {}
    except urllib.error.HTTPError as e:
        if e.code == 404:
            return {}
        raise


def resolve(*, fetch=get_status, wait_s: int = 1800, every_s: int = 15, sleep=time.sleep) -> dict[str, str]:
    namespace = os.environ.get("POD_NAMESPACE", "temporal")
    deadline = time.monotonic() + wait_s
    while True:
        try:
            return settings(*(fetch(*OBJECTS[k], namespace) for k in ("login", "identity")))
        except (NotReady, urllib.error.URLError, OSError) as e:
            if time.monotonic() > deadline:
                raise SystemExit(f"gave up after {wait_s} s: {e}") from e
            print(e, flush=True)
            sleep(every_s)


def create_schemas(s: dict[str, str], password: str, *, connect=None) -> None:
    """Both schemas, owned by the owner role: Temporal's schema tool makes tables, not schemas."""
    if connect is None:
        import psycopg2
        connect = psycopg2.connect
    conn = connect(host=s["HOST"], port=int(s["PORT"]), dbname=s["DATABASE"], user=s["USER"],
                   password=password, sslmode="require")
    try:
        cur = conn.cursor()
        cur.execute("SELECT set_config('role', %s, false)", (s["ROLE"],))  # SET ROLE, with the name bound
        cur.execute("CREATE SCHEMA IF NOT EXISTS temporal")
        cur.execute("CREATE SCHEMA IF NOT EXISTS temporal_visibility")
        conn.commit()
    finally:
        conn.close()


def keep(out: str, *, files: str = "/files", tokens=None, connect=None, sleep=time.sleep, rounds: int = -1) -> None:
    s = resolve()
    if "AZURE_CLIENT_ID" in s:
        os.environ["AZURE_CLIENT_ID"] = s["AZURE_CLIENT_ID"]
    tokens = tokens or Tokens(s["AUTH"], where=(s["HOST"], int(s["PORT"]), s["USER"]))
    with open(f"{files}/temporal.yaml") as f:
        write(f"{out}/config.yaml", render(f.read(), s))
    write(f"{out}/db.env", "".join(f"DB_{k}={s[k]}\n" for k in ("HOST", "PORT", "DATABASE", "USER", "ROLE")))
    create_schemas(s, tokens.get(), connect=connect)
    write(f"{out}/token", tokens.get())
    print(f"Temporal's database is {s['HOST']}:{s['PORT']}/{s['DATABASE']}, signed in as {s['USER']}", flush=True)
    while rounds != 0:
        sleep(60)
        write(f"{out}/token", tokens.get())  # Tokens renews it five minutes before it expires
        rounds -= 1


def main(argv: list[str]) -> int:
    if argv[:1] == ["keep"] and len(argv) == 2:
        keep(argv[1])
        return 0
    raise SystemExit("usage: temporal_db.py keep <dir>")


if __name__ == "__main__":
    sys.exit(main(sys.argv[1:]))
