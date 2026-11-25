"""A release's rehearsal against a copy of production's database (docs/runbooks/upgrades.md).

One pod, its steps in order, each in the image it tests:

  keep           (sidecar) deletes the copy and writes the report when the pod ends, however
  sql            current and candidate: the SQL each image runs, to report what changed
  copy           restore the tool's database as of minutes ago into valxel-rehearsal-sdlc; each
                 step that connects then sets the copy's password itself, and keeps it in memory
  smoke current  the running release against the copy
  smoke candidate  the new one: its schema changes run here, on real data; its worker writes
  smoke current  the running release again, against what the new one left (the rollback)
  done           exits 0 if every step passed

Every image is ours and runs with its integrations offline (VALXEL_MODE=stub, VALXEL_DELIVERY=stub,
no keys) and its network limited to the copy (network.yaml). Steps append to steps.jsonl in REHEARSAL_WORK.

scripts/check-releases.py imports key() from here, so the PR's check and the rehearsal name the
report the same way.
"""

from __future__ import annotations

import ast
import hashlib
import json
import os
import re
import secrets
import signal
import subprocess
import sys
import time
import urllib.request
from pathlib import Path

WORK = Path(os.environ.get("REHEARSAL_WORK", "/work"))
FILES = Path(os.environ.get("REHEARSAL_FILES", "/rehearsal"))
COPY_ID = os.environ.get("REHEARSAL_COPY_ID", "valxel-rehearsal-sdlc")
STEPS = ["sql-current", "sql-candidate", "copy", "smoke-current", "smoke-candidate", "smoke-current-again"]
DDL = re.compile(r"\b(CREATE|ALTER|DROP|TRUNCATE)\b", re.I)
# A statement, not prose that mentions one: it starts with the verb and what it acts on.
STATEMENT = re.compile(r"^(CREATE|ALTER|DROP|TRUNCATE)\s+(OR\s+REPLACE\s+)?(UNIQUE\s+)?"
                       r"(TABLE|INDEX|TRIGGER|FUNCTION|VIEW|TYPE|SCHEMA|EXTENSION|SEQUENCE)\b", re.I)


# ---------------------------------------------------------------- what is rehearsed


def images(text: str) -> dict[str, str]:
    """The `  key: value` lines under `data:` of a releases.yaml."""
    values, in_data = {}, False
    for line in text.splitlines():
        if line.startswith("data:"):
            in_data = True
        elif in_data and re.match(r"^  [a-z_]+:", line):
            k, v = line.strip().split(":", 1)
            values[k] = v.strip()
        elif in_data and line and not line.startswith(" "):
            in_data = False
    return values


def key(current: str, candidate: str) -> str:
    """The report's name: the images running and the images proposed, whatever the files' comments."""
    def canon(text):
        return "\n".join(f"{k}={v}" for k, v in sorted(images(text).items()))

    return hashlib.sha256(f"{canon(current)}\n--\n{canon(candidate)}".encode()).hexdigest()[:32]


# ---------------------------------------------------------------- steps


def record(step: str, ok: bool, started: float, **detail) -> None:
    WORK.mkdir(parents=True, exist_ok=True)
    row = {"step": step, "ok": ok, "seconds": round(time.time() - started, 1), **detail}
    with open(WORK / "steps.jsonl", "a") as f:
        f.write(json.dumps(row) + "\n")
    print(json.dumps(row), flush=True)


def statements(package: Path) -> list[str]:
    """Every DDL statement in an installed valxel_sdlc, one per line (ADR 0012's scan)."""
    out = set()
    for path in sorted(package.rglob("*.py")):
        try:
            tree = ast.parse(path.read_text(), str(path))
        except SyntaxError:
            continue
        parts = {id(v) for n in ast.walk(tree) if isinstance(n, ast.JoinedStr) for v in n.values}
        for node in ast.walk(tree):
            if id(node) in parts:  # a piece of an f-string, read with it
                continue
            if isinstance(node, ast.JoinedStr):
                text = "".join(v.value if isinstance(v, ast.Constant) else "{}" for v in node.values)
            elif isinstance(node, ast.Constant) and isinstance(node.value, str):
                text = node.value
            else:
                continue
            if not re.search(r"\b(TABLE|INDEX|TRIGGER|FUNCTION|VIEW)\b", text, re.I):
                continue
            for stmt in text.split(";"):
                flat = " ".join(stmt.split())
                if STATEMENT.match(flat) and len(flat) < 2000:
                    out.add(flat)
    return sorted(out)


def sql(label: str) -> int:
    started = time.time()
    import valxel_sdlc

    found = statements(Path(valxel_sdlc.__file__).parent)
    (WORK / f"sql-{label}.txt").write_text("\n".join(found) + "\n")
    record(f"sql-{label}", True, started, statements=len(found))
    return 0


def _rds():
    import boto3

    return boto3.client("rds", region_name=os.environ["AWS_REGION"])


def _delete_copy(rds, wait: bool) -> None:
    try:
        rds.delete_db_instance(DBInstanceIdentifier=COPY_ID, SkipFinalSnapshot=True, DeleteAutomatedBackups=True)
    except rds.exceptions.DBInstanceNotFoundFault:
        return
    except rds.exceptions.InvalidDBInstanceStateFault:
        pass  # already being deleted
    if wait:
        rds.get_waiter("db_instance_deleted").wait(DBInstanceIdentifier=COPY_ID,
                                                   WaiterConfig={"Delay": 30, "MaxAttempts": 60})


def _set_password(rds) -> str:
    """A new password for the copy's master user, kept in memory: no step writes one down. Each
    step that connects sets its own (a minute or two)."""
    password = secrets.token_urlsafe(24)
    rds.modify_db_instance(DBInstanceIdentifier=COPY_ID, MasterUserPassword=password,
                           ManageMasterUserPassword=False, ApplyImmediately=True)
    time.sleep(20)
    for _ in range(60):
        db = rds.describe_db_instances(DBInstanceIdentifier=COPY_ID)["DBInstances"][0]
        if db["DBInstanceStatus"] == "available" and not db.get("PendingModifiedValues"):
            return password
        time.sleep(15)
    raise TimeoutError("the copy's new password didn't take within 15 minutes")


def copy() -> int:
    """Restore the tool's database as of the latest restorable time, beside it. Records where it
    is (db.json); no password."""
    started = time.time()
    try:
        rds = _rds()
        source = os.environ["REHEARSAL_SOURCE_HOST"].split(".")[0]
        _delete_copy(rds, wait=True)  # a rehearsal stopped half way leaves one behind
        src = rds.describe_db_instances(DBInstanceIdentifier=source)["DBInstances"][0]
        rds.restore_db_instance_to_point_in_time(
            SourceDBInstanceIdentifier=source,
            TargetDBInstanceIdentifier=COPY_ID,
            UseLatestRestorableTime=True,
            DBInstanceClass=os.environ.get("REHEARSAL_INSTANCE_CLASS", src["DBInstanceClass"]),
            DBSubnetGroupName=src["DBSubnetGroup"]["DBSubnetGroupName"],
            VpcSecurityGroupIds=[g["VpcSecurityGroupId"] for g in src["VpcSecurityGroups"]],
            DBParameterGroupName=src["DBParameterGroups"][0]["DBParameterGroupName"],
            MultiAZ=False,
            PubliclyAccessible=False,
            DeletionProtection=False,
            Tags=[{"Key": "purpose", "Value": "release-rehearsal"}],
        )
        rds.get_waiter("db_instance_available").wait(DBInstanceIdentifier=COPY_ID,
                                                     WaiterConfig={"Delay": 30, "MaxAttempts": 120})
        db = rds.describe_db_instances(DBInstanceIdentifier=COPY_ID)["DBInstances"][0]
        where = {"host": db["Endpoint"]["Address"], "user": db["MasterUsername"],
                 "database": os.environ.get("REHEARSAL_DATABASE", "valxel_sdlc")}
        (WORK / "db.json").write_text(json.dumps(where))
        record("copy", True, started, source=source, restored_to=str(src.get("LatestRestorableTime", "")))
        return 0
    except Exception as e:  # noqa: BLE001 - the step's result is the record
        record("copy", False, started, error=str(e)[:500])
        return 1


def _database_url() -> str:
    """The copy's URL, with a password this step just set. REHEARSAL_DATABASE_URL instead, to try
    the steps against a local database."""
    if os.environ.get("REHEARSAL_DATABASE_URL"):
        return os.environ["REHEARSAL_DATABASE_URL"]
    from urllib.parse import quote

    where = json.loads((WORK / "db.json").read_text())
    password = _set_password(_rds())
    return (f"postgresql://{where['user']}:{quote(password, safe='')}@{where['host']}:5432/"
            f"{where['database']}?sslmode=require")


def _env() -> dict[str, str]:
    env = {k: v for k, v in os.environ.items() if not k.startswith("VALXEL_")}
    env.update({
        "DATABASE_URL": _database_url(),
        # Offline: stand-ins for every integration, no keys, dev sign-in (ADR 0004).
        "VALXEL_MODE": "stub", "VALXEL_DELIVERY": "stub", "VALXEL_STRICT": "0", "VALXEL_AUTH": "dev",
        "VALXEL_RUN_QUEUE": "postgres", "VALXEL_GOVERNANCE_SOURCE": "local",
        "VALXEL_TRACE_ENVIRONMENT": "test", "VALXEL_ARTIFACT_DIR": str(WORK / "artifacts"),
        "VALXEL_WATCH_INTERVAL_S": "3600", "VALXEL_WORKER_CONCURRENCY": "2",
    })
    return env


def _api_checks(env: dict[str, str]) -> dict:
    """Start the API (its schema steps run as it starts) and read what's stored. A failure names the
    path and status, never a response's body: the report holds no data from the copy."""
    os.environ.update(env)
    from fastapi.testclient import TestClient

    from valxel_sdlc.api.app import create_app

    t0 = time.time()
    with TestClient(create_app()) as c:
        started_s = round(time.time() - t0, 1)
        assert c.get("/api/healthz").status_code == 200, "healthz"
        teams = [t for t in os.environ.get("REHEARSAL_TEAMS", "valxel-platform/platform").split(",") if t]
        r = c.post("/api/auth/dev-login", json={"login": "release-rehearsal", "teams": teams})
        assert r.status_code == 200, f"dev sign-in: {r.status_code}"
        # Then as a member of every product's organization, so it reads every feature.
        r = c.get("/api/products")
        assert r.status_code == 200, f"/api/products: {r.status_code}"
        products = r.json() if isinstance(r.json(), dict) else {}
        orgs = sorted({str(p.get("governance_repo", "")).split("/")[0] for p in products.values()
                       if isinstance(p, dict)} - {""})
        r = c.post("/api/auth/dev-login", json={"login": "release-rehearsal", "teams": teams, "orgs": orgs})
        assert r.status_code == 200, f"dev sign-in: {r.status_code}"
        r = c.get("/api/features")
        assert r.status_code == 200, f"/api/features: {r.status_code}"
        body = r.json()
        listed = body if isinstance(body, list) else body.get("features", [])
        read = 0
        for f in listed[: int(os.environ.get("REHEARSAL_READ_FEATURES", "40"))]:
            fid = f.get("id") or f.get("feature_id")
            r = c.get(f"/api/features/{fid}")
            assert r.status_code == 200, f"/api/features/{fid}: {r.status_code}"
            read += 1
        for path in ("/api/inbox", "/api/products"):
            r = c.get(path)
            assert r.status_code == 200, f"{path}: {r.status_code}"
    return {"api_start_s": started_s, "features": len(listed), "features_read": read}


def _worker_checks(env: dict[str, str], seconds: int) -> dict:
    """Run the worker on the copy's queue for a while: it claims and runs work, offline, and writes."""
    port = "18082"
    p = subprocess.Popen(["valxel", "worker", "--port", port], env=env)
    try:
        deadline, healthy_at = time.time() + 180, None
        while time.time() < deadline and healthy_at is None:
            if p.poll() is not None:
                raise AssertionError(f"worker exited with {p.returncode} as it started")
            try:
                with urllib.request.urlopen(f"http://127.0.0.1:{port}/healthz", timeout=5) as r:
                    if r.status == 200:
                        healthy_at = time.time()
            except OSError:
                time.sleep(3)
        assert healthy_at, "worker never became healthy"
        time.sleep(seconds)
        assert p.poll() is None, f"worker exited with {p.returncode}"
        with urllib.request.urlopen(f"http://127.0.0.1:{port}/healthz", timeout=5) as r:
            state = json.load(r)
        assert state.get("ok"), f"worker unhealthy: {state}"
        return {"worker_queue": state.get("queue"), "worker_ran_s": seconds}
    finally:
        p.send_signal(signal.SIGTERM)
        try:
            p.wait(60)
        except subprocess.TimeoutExpired:
            p.kill()


def smoke(label: str) -> int:
    started = time.time()
    step = f"smoke-{label}"
    try:
        env = _env()
        detail = _api_checks(env)
        detail.update(_worker_checks(env, int(os.environ.get("REHEARSAL_WORKER_S", "120"))))
        import valxel_sdlc

        detail["version"] = getattr(valxel_sdlc, "__version__", "")
        record(step, True, started, **detail)
        return 0
    except Exception as e:  # noqa: BLE001 - the step's result is the record
        record(step, False, started, error=f"{type(e).__name__}: {e}"[:500])
        return 1


# ---------------------------------------------------------------- the report


def report() -> dict:
    current = (FILES / "current.yaml").read_text()
    candidate = (FILES / "candidate.yaml").read_text()
    steps = []
    if (WORK / "steps.jsonl").exists():
        steps = [json.loads(line) for line in (WORK / "steps.jsonl").read_text().splitlines() if line.strip()]
    done = {s["step"]: s["ok"] for s in steps}
    before = set((WORK / "sql-current.txt").read_text().splitlines()) if (WORK / "sql-current.txt").exists() else set()
    after = set((WORK / "sql-candidate.txt").read_text().splitlines()) if (WORK / "sql-candidate.txt").exists() else set()
    return {
        "key": key(current, candidate),
        "passed": all(done.get(s) for s in STEPS),
        "current": images(current),
        "candidate": images(candidate),
        "schema_changed": before != after,
        "sql_added": sorted(after - before - {""})[:50],
        "sql_removed": sorted(before - after - {""})[:50],
        "steps": steps,
        "missing": [s for s in STEPS if s not in done],
        "finished_at": time.strftime("%Y-%m-%dT%H:%M:%SZ", time.gmtime()),
    }


def keep() -> int:
    """The sidecar: wait for the pod to end, then delete the copy and publish the report."""
    stop = []
    signal.signal(signal.SIGTERM, lambda *_: stop.append(1))
    while not stop:
        time.sleep(2)
    result = report()
    try:
        _delete_copy(_rds(), wait=False)
        result["copy_deleted"] = True
    except Exception as e:  # noqa: BLE001 - say so in the report; the next run deletes it first
        result["copy_deleted"] = f"failed: {str(e)[:200]}"
    import boto3

    boto3.client("s3", region_name=os.environ["AWS_REGION"]).put_object(
        Bucket=os.environ["REHEARSAL_BUCKET"], Key=f"rehearsals/{result['key']}.json",
        Body=json.dumps(result, indent=2).encode(), ContentType="application/json")
    print(json.dumps({"published": result["key"], "passed": result["passed"]}), flush=True)
    return 0


def done() -> int:
    result = report()
    print(json.dumps(result, indent=2), flush=True)
    return 0 if result["passed"] else 1


def main(argv: list[str]) -> int:
    cmd, *rest = argv or ["done"]
    if cmd == "sql":
        return sql(rest[0])
    if cmd == "copy":
        return copy()
    if cmd == "smoke":
        return smoke(rest[0])
    if cmd == "keep":
        return keep()
    if cmd == "done":
        return done()
    print(f"unknown step {cmd}", file=sys.stderr)
    return 2


if __name__ == "__main__":
    sys.exit(main(sys.argv[1:]))
