"""MLflow's database sign-in (docs/mlflow.md): Python loads this at start when mlflow_start.py serve
puts its folder on PYTHONPATH. It does nothing unless VALXEL_DB_AUTH says how to sign in, so the jobs
are untouched.

  - Each new database connection gets a short-lived access token from the pod's own workload
    identity as its password: RDS IAM (aws-iam, 15 minutes), Cloud SQL IAM (gcp-iam) or Microsoft
    Entra (azure-entra). No password is stored anywhere (VX-20).
  - Each connection then SETs ROLE to the database's owner role (VALXEL_DB_ROLE, the PostgresLogin's
    status.role), so the tables MLflow's migrations create belong to the owner, not to this login.
"""

from __future__ import annotations

import os
import sys
import threading
import time

GCP_SCOPE = "https://www.googleapis.com/auth/sqlservice.login"
AZURE_SCOPE = "https://ossrdbms-aad.database.windows.net/.default"


class Tokens:
    """A token for the database, renewed five minutes before it expires. An RDS token is for one
    host and user, so on AWS it's asked for with the connection's own (where)."""

    def __init__(self, auth: str, *, fetch=None, clock=time.time, where: tuple[str, int, str] = ("", 5432, "")) -> None:
        self.auth = auth
        self._fetch = fetch or _fetcher(auth, *where)
        self._clock = clock
        self._lock = threading.Lock()
        self._token = ""
        self._expires = 0.0

    def get(self) -> str:
        with self._lock:
            if not self._token or self._clock() > self._expires - 300:
                self._token, self._expires = self._fetch()
            return self._token


def _fetcher(auth: str, host: str = "", port: int = 5432, user: str = ""):
    if auth == "aws-iam":
        import boto3

        region = os.environ.get("AWS_REGION", "")
        rds = boto3.client("rds", region_name=region)

        def aws() -> tuple[str, float]:  # an RDS token is good for 15 minutes; it says no expiry itself
            return rds.generate_db_auth_token(DBHostname=host, Port=port, DBUsername=user, Region=region), \
                time.time() + 900
        return aws
    if auth == "gcp-iam":
        import google.auth
        import google.auth.transport.requests

        creds, _ = google.auth.default(scopes=[GCP_SCOPE])

        def gcp() -> tuple[str, float]:
            creds.refresh(google.auth.transport.requests.Request())
            expiry = creds.expiry.timestamp() if creds.expiry else time.time() + 3000
            return str(creds.token), expiry
        return gcp
    if auth == "azure-entra":
        from azure.identity import WorkloadIdentityCredential

        cred = WorkloadIdentityCredential()  # AZURE_CLIENT_ID, AZURE_TENANT_ID, AZURE_FEDERATED_TOKEN_FILE

        def azure() -> tuple[str, float]:
            t = cred.get_token(AZURE_SCOPE)
            return t.token, float(t.expires_on)
        return azure
    raise ValueError(f"unknown VALXEL_DB_AUTH {auth!r}")


def set_role(dbapi_conn, role: str) -> None:
    """SET ROLE on a fresh connection, committed so the pool's rollback on return keeps it."""
    quoted = '"' + role.replace('"', '""') + '"'
    cur = dbapi_conn.cursor()
    try:
        cur.execute(f"SET ROLE {quoted}")
    finally:
        cur.close()
    dbapi_conn.commit()


def install(auth: str, role: str, tokens: Tokens | None = None) -> None:
    from sqlalchemy import event
    from sqlalchemy.engine import Engine

    made: dict[tuple, Tokens] = {}

    def tokens_for(cparams: dict) -> Tokens:
        if tokens is not None:
            return tokens
        where = (str(cparams.get("host", "")), int(cparams.get("port") or 5432), str(cparams.get("user", "")))
        if where not in made:
            made[where] = Tokens(auth, where=where)
        return made[where]

    @event.listens_for(Engine, "do_connect")
    def _password(dialect, conn_rec, cargs, cparams):
        if dialect.name == "postgresql":
            cparams["password"] = tokens_for(cparams).get()

    if role:
        @event.listens_for(Engine, "connect")
        def _role(dbapi_conn, conn_rec):
            if type(dbapi_conn).__module__.startswith(("psycopg2", "psycopg")):
                set_role(dbapi_conn, role)


_auth = os.environ.get("VALXEL_DB_AUTH", "")
if _auth:
    try:
        install(_auth, os.environ.get("VALXEL_DB_ROLE", ""))
    except Exception as exc:  # a missing hook must be loud, not a silent password-less sign-in
        print(f"sitecustomize: the database sign-in hook failed to install: {exc}", file=sys.stderr)
        raise
