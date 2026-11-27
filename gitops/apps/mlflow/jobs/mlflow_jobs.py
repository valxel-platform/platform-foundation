#!/usr/bin/env python3
"""MLflow's two jobs (docs/mlflow.md), run with the MLflow image's own client:

    setup      the plane's one experiment, `agents`, which the product collector sends every kept
               agent trace to by id (x-mlflow-experiment-id). Created on a fresh database it is id 1;
               if this database gave it another id, the job fails and says which id to set.
    retention  deletes agent traces older than --days (docs/retention.md), in batches,
               until none are left; MLflow removes their spans and artifacts with them.
"""

from __future__ import annotations

import os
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
            "change both (gitops/apps/mlflow/jobs.yaml and product-telemetry/aws) to that id")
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


def main(argv: list[str]) -> int:
    from mlflow import MlflowClient

    client = MlflowClient(tracking_uri=os.environ.get("MLFLOW_TRACKING_URI", "http://mlflow.mlflow.svc"))
    expected = os.environ.get("MLFLOW_EXPERIMENT_ID", "1")
    if argv[:1] == ["setup"]:
        setup(client, expected)
    elif argv[:1] == ["retention"]:
        days = next((a.split("=", 1)[1] for a in argv[1:] if a.startswith("--days=")), "90")
        retention(client, expected, int(days))
    else:
        raise SystemExit("usage: mlflow_jobs.py setup|retention")
    return 0


if __name__ == "__main__":
    sys.exit(main(sys.argv[1:]))
