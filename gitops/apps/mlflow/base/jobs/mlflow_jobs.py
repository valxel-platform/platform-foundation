#!/usr/bin/env python3
"""MLflow's jobs (docs/mlflow.md), run with the MLflow image's own client, for each product's MLflow
on the plane (MLFLOW_TRACKING_URIS, comma separated, from the mlflow-products ConfigMap):

    setup        each MLflow's one experiment, `agents`, which the product collector sends every kept
                 agent trace to by id (x-mlflow-experiment-id). Created on a fresh database it is id 1;
                 if a database gave it another id, the job fails and says which.
    retention    deletes agent traces older than --days (docs/retention.md), in batches, until none
                 are left; their spans and tags in the database go with them.
    createdb DB  a product MLflow's init container: creates its database on the plane's instance
                 the first time (PG_HOST, PG_PASSWORD), and does nothing after.
"""

from __future__ import annotations

import os
import re
import sys
import time

EXPERIMENT = "agents"
BATCH = 1000


def setup(client, expected_id: str) -> str:
    found = client.get_experiment_by_name(EXPERIMENT)
    exp_id = found.experiment_id if found else client.create_experiment(
        EXPERIMENT, tags={"valxel.purpose": "agent traces, sent by the product collector"})
    if str(exp_id) != str(expected_id):
        raise SystemExit(
            f"experiment {EXPERIMENT!r} is id {exp_id}, but the product collector sends to {expected_id}: "
            "a product's MLflow gets a database of its own, so its first experiment is 1: check that "
            "nothing else created experiments in it")
    print(f"experiment {EXPERIMENT!r} is id {exp_id}")
    return str(exp_id)


def retention(client, exp_id: str, days: int, now_ms: int | None = None) -> int:
    if days < 1:
        raise SystemExit("--days must be at least 1")
    cutoff = (now_ms if now_ms is not None else int(time.time() * 1000)) - days * 86_400_000
    total = 0
    while True:
        n = client.delete_traces(experiment_id=exp_id, max_timestamp_millis=cutoff, max_traces=BATCH)
        total += n
        if n < BATCH:
            break
    print(f"deleted {total} traces older than {days} days from experiment {exp_id}")
    return total


def createdb(connect, name: str) -> bool:
    """Creates database `name` unless it exists; True if it made it. Two replicas starting together
    may both try: the loser finds it there."""
    if not re.fullmatch(r"mlflow_[a-z0-9]{2,12}", name):
        raise SystemExit(f"{name!r} isn't a product MLflow's database name (mlflow_<product>)")
    conn = connect()
    conn.autocommit = True
    try:
        cur = conn.cursor()
        cur.execute("select 1 from pg_database where datname = %s", (name,))
        if cur.fetchone():
            return False
        try:
            cur.execute(f'create database "{name}"')
        except Exception as exc:  # psycopg2.errors.DuplicateDatabase, without importing it here
            if "already exists" in str(exc):
                return False
            raise
        print(f"created database {name}")
        return True
    finally:
        conn.close()


def tracking_uris() -> list[str]:
    raw = os.environ.get("MLFLOW_TRACKING_URIS") or os.environ.get("MLFLOW_TRACKING_URI", "")
    return [u.strip() for u in raw.split(",") if u.strip()]


def main(argv: list[str]) -> int:
    if argv[:1] == ["createdb"] and len(argv) == 2:
        import psycopg2

        createdb(lambda: psycopg2.connect(host=os.environ["PG_HOST"], port=5432, dbname="postgres",
                                          user="postgres_admin", password=os.environ["PG_PASSWORD"],
                                          sslmode="require"), argv[1])
        return 0
    if argv[:1] not in (["setup"], ["retention"]):
        raise SystemExit("usage: mlflow_jobs.py setup|retention [--days=N]|createdb <database>")
    from mlflow import MlflowClient

    expected = os.environ.get("MLFLOW_EXPERIMENT_ID", "1")
    days = int(next((a.split("=", 1)[1] for a in argv[1:] if a.startswith("--days=")), "90"))
    failed = 0
    for uri in tracking_uris():  # one product's failure doesn't stop the rest
        try:
            client = MlflowClient(tracking_uri=uri)
            print(uri, end=": ")
            if argv[0] == "setup":
                setup(client, expected)
            else:
                retention(client, expected, days)
        except (Exception, SystemExit) as exc:  # noqa: BLE001
            failed += 1
            print(f"{uri}: {exc}", file=sys.stderr)
    return 1 if failed else 0


if __name__ == "__main__":
    sys.exit(main(sys.argv[1:]))
