#!/usr/bin/env python3
"""Starts MLflow, whose database and bucket come from the platform catalog on every cloud
(gitops/apps/mlflow/base/catalog.yaml, docs/mlflow.md). Standard library only.

    resolve   (the init container) waits until the catalog has made what MLflow needs, then writes
              where it is to <settings.json>: the database login, the bucket, the workload identity.
              It reads the status of three objects in its own namespace, through the Kubernetes API:
                PostgresLogin  mlflow            host, port, database, the role it signs in as, the
                                                 owner role it SETs, how it signs in
                ObjectBucket   mlflow-artifacts  the bucket (S3, GCS) or container URL (Azure Blob)
                WorkloadIdentity mlflow          the identity (Azure: its client ID)
    serve     (the server) reads that file, sets the environment from it, puts the database sign-in
              hook on the path (sitecustomize.py: a token from the workload identity as the password,
              and SET ROLE to the owner), replaces $(NAME) in its arguments, and runs them.

No password exists: the database takes a short-lived token from the pod's own identity (VX-20).
"""

from __future__ import annotations

import json
import os
import re
import ssl
import sys
import time
import urllib.error
import urllib.parse
import urllib.request

SA_DIR = "/var/run/secrets/kubernetes.io/serviceaccount"
OBJECTS = {
    "login": ("platform.valxel.dev/v1alpha1", "postgreslogins", "mlflow"),
    "bucket": ("platform.valxel.dev/v1alpha1", "objectbuckets", "mlflow-artifacts"),
    "identity": ("aws.platform.valxel.dev/v1alpha1", "workloadidentities", "mlflow"),
}
AUTHS = ("aws-iam", "gcp-iam", "azure-entra")


class NotReady(Exception):
    """Something isn't made yet; resolve waits and asks again."""


def settings(login: dict, bucket: dict, identity: dict) -> dict[str, str]:
    """What the server needs, from the three objects' status. Raises NotReady naming what's missing."""
    missing = [f"PostgresLogin mlflow: status.{k}" for k in ("host", "database", "username", "auth", "role")
               if not login.get(k)]
    missing += ["ObjectBucket mlflow-artifacts: status.bucket"] if not bucket.get("bucket") else []
    missing += ["WorkloadIdentity mlflow: status.roleArn"] if not identity.get("roleArn") else []
    if missing:
        raise NotReady("waiting for " + ", ".join(missing))
    auth = login["auth"]
    if auth not in AUTHS:
        raise SystemExit(f"PostgresLogin mlflow signs in with {auth!r}; MLflow knows {', '.join(AUTHS)}")
    user = urllib.parse.quote(login["username"], safe="")
    db = urllib.parse.quote(login["database"], safe="")
    port = str(login.get("port") or "5432")
    out = {
        "MLFLOW_BACKEND_STORE_URI": f"postgresql+psycopg2://{user}@{login['host']}:{port}/{db}?sslmode=require",
        "MLFLOW_ARTIFACTS_DESTINATION": artifacts(bucket["bucket"], bucket.get("endpoint", "")),
        "VALXEL_DB_AUTH": auth,
        "VALXEL_DB_ROLE": login["role"],
    }
    if auth == "azure-entra":
        out["AZURE_CLIENT_ID"] = identity["roleArn"]  # Azure: the identity's client ID
    return out


def artifacts(bucket: str, endpoint: str = "") -> str:
    """MLflow's artifact location for a catalog bucket: S3 (its endpoint says so), GCS by name, or an
    Azure Blob container URL."""
    if re.fullmatch(r"[a-z0-9.-]+\.s3\.[a-z0-9-]+\.amazonaws\.com", endpoint):
        return f"s3://{bucket}/artifacts"
    m = re.fullmatch(r"https://([a-z0-9]+)\.blob\.core\.windows\.net/([a-z0-9-]+)/?", bucket)
    if m:
        return f"wasbs://{m.group(2)}@{m.group(1)}.blob.core.windows.net/artifacts"
    if re.fullmatch(r"[a-z0-9][a-z0-9._-]{1,220}[a-z0-9]", bucket):
        return f"gs://{bucket}/artifacts"
    raise SystemExit(f"ObjectBucket mlflow-artifacts: can't tell what kind of bucket {bucket!r} is")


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


def resolve(out: str, *, fetch=get_status, wait_s: int = 1800, every_s: int = 15, sleep=time.sleep) -> dict:
    namespace = os.environ.get("POD_NAMESPACE", "mlflow")
    deadline = time.monotonic() + wait_s
    while True:
        try:
            got = {k: fetch(api, res, name, namespace) for k, (api, res, name) in OBJECTS.items()}
            found = settings(got["login"], got["bucket"], got["identity"])
            break
        except (NotReady, urllib.error.URLError, OSError) as e:
            if time.monotonic() > deadline:
                raise SystemExit(f"gave up after {wait_s} s: {e}") from e
            print(e, flush=True)
            sleep(every_s)
    with open(out, "w") as f:
        json.dump(found, f)
    print(f"MLflow's database is {found['MLFLOW_BACKEND_STORE_URI'].split('@', 1)[1]}, "
          f"its artifacts {found['MLFLOW_ARTIFACTS_DESTINATION']}", flush=True)
    return found


def command(argv: list[str], env: dict[str, str]) -> list[str]:
    """The arguments with each $(NAME) the kubelet left alone (no such variable then) filled in."""
    def sub(m: re.Match) -> str:
        if m.group(1) not in env:
            raise SystemExit(f"no value for $({m.group(1)})")
        return env[m.group(1)]
    return [re.sub(r"\$\(([A-Z_][A-Z0-9_]*)\)", sub, a) for a in argv]


def serve(settings_file: str, argv: list[str], *, execvpe=os.execvpe) -> None:
    with open(settings_file) as f:
        found = json.load(f)
    env = {**os.environ, **found}
    here = os.path.dirname(os.path.abspath(__file__))
    env["PYTHONPATH"] = os.pathsep.join(p for p in (here, env.get("PYTHONPATH", "")) if p)
    args = command(argv, env)
    execvpe(args[0], args, env)


def main(argv: list[str]) -> int:
    if argv[:1] == ["resolve"] and len(argv) == 2:
        resolve(argv[1])
        return 0
    if argv[:1] == ["serve"] and len(argv) > 3 and argv[2] == "--":
        serve(argv[1], argv[3:])
        return 0
    raise SystemExit("usage: mlflow_start.py resolve <settings.json> | serve <settings.json> -- <command>")


if __name__ == "__main__":
    sys.exit(main(sys.argv[1:]))
