#!/usr/bin/env python3
"""Tests for the release rehearsal's PR check (scripts/check-releases.py): how it names a report, and
what it shows. The rehearsal's steps are the tool's (agentic-sdlc valxel_sdlc/rehearsal.py) and
tested there. Standard library only."""

import importlib.util
import sys
import tempfile
import unittest
from contextlib import redirect_stdout
from io import StringIO
from pathlib import Path

ROOT = Path(__file__).resolve().parent.parent
spec = importlib.util.spec_from_file_location("check_releases", ROOT / "scripts/check-releases.py")
CHECK = importlib.util.module_from_spec(spec)
spec.loader.exec_module(CHECK)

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
    def test_the_same_name_the_rehearsal_gives_its_report(self):
        # agentic-sdlc tests/test_rehearsal.py holds this value for the same pins.
        pins = ("data:\n  sdlc_tool_image: ghcr.io/valxel-platform/agentic-sdlc:main@sha256:aaa\n"
                "  llm_gateway_image: ghcr.io/valxel-shared-services/ss-llm-gateway:main@sha256:bbb\n")
        self.assertEqual(CHECK.rehearsal_key(pins, pins.replace("sha256:aaa", "sha256:ccc")), "1a9a9f560816aeabdcbe8f2484afab20")

    def test_named_by_images_not_comments_or_order(self):
        reordered = CURRENT.replace("  # the tool\n", "").replace("# a comment", "# another")
        self.assertEqual(CHECK.rehearsal_key(CURRENT, CANDIDATE), CHECK.rehearsal_key(reordered, CANDIDATE))
        self.assertNotEqual(CHECK.rehearsal_key(CURRENT, CANDIDATE), CHECK.rehearsal_key(CURRENT, CURRENT))

    def test_from_the_command_line(self):
        with tempfile.TemporaryDirectory() as d:
            (Path(d) / "a").write_text(CURRENT)
            (Path(d) / "b").write_text(CANDIDATE)
            sys.argv = ["check-releases.py", "--rehearsal-key", f"{d}/a", f"{d}/b"]
            out = StringIO()
            with redirect_stdout(out):
                CHECK.main()
        self.assertEqual(out.getvalue().strip(), CHECK.rehearsal_key(CURRENT, CANDIDATE))


class Summary(unittest.TestCase):
    def test_shows_what_moved_what_changed_and_each_step(self):
        text = CHECK.summary({
            "passed": False, "current": CHECK.releases_text(CURRENT), "candidate": CHECK.releases_text(CANDIDATE),
            "schema_changed": True, "sql_added": ["ALTER TABLE valxel_usage ADD COLUMN IF NOT EXISTS x TEXT"],
            "steps": [{"step": "copy", "ok": True, "seconds": 900, "cloud": "gcp"},
                      {"step": "smoke-current-again", "ok": False, "seconds": 40, "error": "TypeError: ..."}],
            "missing": [], "copy_deleted": True, "finished_at": "2026-11-25T20:00:00Z"})
        self.assertIn("Release rehearsal: failed", text)
        self.assertIn("`sdlc_tool_image`", text)
        self.assertNotIn("`llm_gateway_image`", text)  # it didn't move
        self.assertIn("added: `ALTER TABLE valxel_usage", text)
        self.assertIn("| smoke-current-again | FAILED |", text)
        self.assertIn('"cloud": "gcp"', text)



class Evals(unittest.TestCase):
    BELOW = {"evals": {"state": "below_bar", "markdown": "**Evals: Below the bar** (12 cases)\n- pass rate 70%"}}
    PASSED = {"evals": {"state": "passed", "markdown": "**Evals: At or above the bar** (12 cases)"}}

    def test_at_the_bar_or_skipped_merges(self):
        ok, text = CHECK.evals_verdict({"production": self.PASSED, "corpus": {"evals": {
            "state": "skipped", "reason": "nothing that steers the models changed"}}}, "")
        self.assertTrue(ok)
        self.assertIn("corpus: skipped: nothing that steers the models changed", text)
        self.assertTrue(CHECK.evals_verdict({"production": None}, "")[0])  # not set up: says so, doesn't block

    def test_below_the_bar_or_a_failed_run_needs_a_written_waiver(self):
        for report in (self.BELOW, {"evals": {"state": "error", "reason": "gateway refused the key"}}):
            ok, text = CHECK.evals_verdict({"production": report}, "Release agentic-sdlc")
            self.assertFalse(ok)
            self.assertIn("Eval waiver: <reason>", text)
        self.assertFalse(CHECK.evals_verdict({"production": self.BELOW}, "Eval waiver: ok")[0])  # no reason
        ok, text = CHECK.evals_verdict(
            {"production": self.BELOW}, "Moves the pins.\n\nEval waiver: the drop is the new critic being stricter, checked by hand\n")
        self.assertTrue(ok)
        self.assertIn("waived in the PR: the drop is the new critic being stricter", text)

    def test_the_command_reads_the_body_and_the_reports(self):
        with tempfile.TemporaryDirectory() as d:
            Path(d, "body").write_text("")
            Path(d, "prod.json").write_text(__import__("json").dumps(self.BELOW))
            out = StringIO()
            sys.argv = ["check-releases.py", "--evals-verdict", f"{d}/body", f"production={d}/prod.json",
                        f"corpus={d}/missing.json"]
            with redirect_stdout(out):
                self.assertEqual(CHECK.main(), 1)
        self.assertIn("corpus: not run", out.getvalue())

    def test_estate_mapper_images_may_be_pinned(self):
        self.assertTrue(CHECK.PINNED.match("ghcr.io/valxel-adoption/estate-mapper:main@sha256:" + "a" * 64))

if __name__ == "__main__":
    unittest.main(verbosity=1)
