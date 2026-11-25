#!/usr/bin/env python3
"""Tests for the release rehearsal's script (gitops/apps/release-rehearsal/run/rehearsal.py): how a
report is named, what counts as passing, and what the PR's check shows. Standard library only."""

import importlib.util
import json
import os
import sys
import tempfile
import unittest
from pathlib import Path

ROOT = Path(__file__).resolve().parent.parent


def load(name, path):
    spec = importlib.util.spec_from_file_location(name, path)
    mod = importlib.util.module_from_spec(spec)
    spec.loader.exec_module(mod)
    return mod


R = load("rehearsal", ROOT / "gitops/apps/release-rehearsal/run/rehearsal.py")
CHECK = load("check_releases", ROOT / "scripts/check-releases.py")

CURRENT = """# a comment
apiVersion: v1
kind: ConfigMap
data:
  # the tool
  sdlc_tool_image: ghcr.io/valxel-platform/agentic-sdlc:main@sha256:aaa
  llm_gateway_image: ghcr.io/valxel-shared-services/ss-llm-gateway:main@sha256:bbb
"""
CANDIDATE = CURRENT.replace("sha256:aaa", "sha256:ccc")


class Key(unittest.TestCase):
    def test_named_by_images_not_comments_or_order(self):
        reordered = CURRENT.replace("  # the tool\n", "").replace("# a comment\n", "# another\n")
        reordered = reordered.replace("  sdlc_tool_image: ghcr.io/valxel-platform/agentic-sdlc:main@sha256:aaa\n", "")
        reordered += "  sdlc_tool_image: ghcr.io/valxel-platform/agentic-sdlc:main@sha256:aaa\n"
        self.assertEqual(R.key(CURRENT, CANDIDATE), R.key(reordered, CANDIDATE))

    def test_a_different_image_is_a_different_rehearsal(self):
        self.assertNotEqual(R.key(CURRENT, CANDIDATE), R.key(CURRENT, CURRENT))
        self.assertNotEqual(R.key(CURRENT, CANDIDATE), R.key(CANDIDATE, CURRENT))

    def test_the_check_names_it_the_same_way(self):
        with tempfile.TemporaryDirectory() as d:
            (Path(d) / "a").write_text(CURRENT)
            (Path(d) / "b").write_text(CANDIDATE)
            sys.argv = ["check-releases.py", "--rehearsal-key", f"{d}/a", f"{d}/b"]
            from io import StringIO
            from contextlib import redirect_stdout

            out = StringIO()
            with redirect_stdout(out):
                CHECK.main()
            self.assertEqual(out.getvalue().strip(), R.key(CURRENT, CANDIDATE))


class Statements(unittest.TestCase):
    def test_reads_the_ddl_in_a_package(self):
        with tempfile.TemporaryDirectory() as d:
            (Path(d) / "store.py").write_text(
                'DDL = ("CREATE TABLE IF NOT EXISTS valxel_x (id TEXT);'
                ' ALTER TABLE valxel_x ADD COLUMN IF NOT EXISTS n INT",)\n'
                'NOT_SQL = "Create a table of contents"\n'
                't = "valxel_y"\nQ = f"CREATE INDEX IF NOT EXISTS {t}_i ON {t} (a)"\n')
            found = R.statements(Path(d))
        self.assertEqual(found, [
            "ALTER TABLE valxel_x ADD COLUMN IF NOT EXISTS n INT",
            "CREATE INDEX IF NOT EXISTS {}_i ON {} (a)",
            "CREATE TABLE IF NOT EXISTS valxel_x (id TEXT)",
        ])


class Report(unittest.TestCase):
    def setUp(self):
        self.dir = tempfile.TemporaryDirectory()
        base = Path(self.dir.name)
        R.WORK, R.FILES = base / "work", base / "files"
        R.WORK.mkdir()
        R.FILES.mkdir()
        (R.FILES / "current.yaml").write_text(CURRENT)
        (R.FILES / "candidate.yaml").write_text(CANDIDATE)

    def tearDown(self):
        self.dir.cleanup()

    def steps(self, *names, failed=()):
        for n in names:
            R.record(n, n not in failed, 0)

    def test_passes_only_when_every_step_did(self):
        self.steps(*R.STEPS)
        self.assertTrue(R.report()["passed"])

    def test_a_failed_step_fails_it(self):
        self.steps(*R.STEPS, failed=("smoke-current-again",))
        self.assertFalse(R.report()["passed"])

    def test_steps_that_never_ran_fail_it(self):
        self.steps("sql-current", "sql-candidate", "copy")
        got = R.report()
        self.assertFalse(got["passed"])
        self.assertEqual(got["missing"], ["smoke-current", "smoke-candidate", "smoke-current-again"])

    def test_says_what_sql_changed(self):
        (R.WORK / "sql-current.txt").write_text("CREATE TABLE IF NOT EXISTS a (x INT)\n")
        (R.WORK / "sql-candidate.txt").write_text(
            "CREATE TABLE IF NOT EXISTS a (x INT)\nALTER TABLE a ADD COLUMN IF NOT EXISTS y INT\n")
        got = R.report()
        self.assertTrue(got["schema_changed"])
        self.assertEqual(got["sql_added"], ["ALTER TABLE a ADD COLUMN IF NOT EXISTS y INT"])
        self.assertEqual(got["sql_removed"], [])

    def test_the_check_shows_it(self):
        self.steps(*R.STEPS, failed=("smoke-current-again",))
        text = CHECK.summary(R.report())
        self.assertIn("Release rehearsal: failed", text)
        self.assertIn("| smoke-current-again | FAILED |", text)
        self.assertIn("`sdlc_tool_image`", text)


if __name__ == "__main__":
    os.environ.setdefault("PYTHONDONTWRITEBYTECODE", "1")
    unittest.main(verbosity=1)
