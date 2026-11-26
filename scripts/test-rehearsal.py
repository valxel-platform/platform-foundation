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


if __name__ == "__main__":
    unittest.main(verbosity=1)
