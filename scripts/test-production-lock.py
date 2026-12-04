#!/usr/bin/env python3
"""Tests for the production lock's environment settings check (scripts/check-production-lock.py
--settings, fix 1): only main may deploy to an environment, and production ones need a reviewer.
Standard library and PyYAML only."""

import importlib.util
import os
import unittest
from pathlib import Path

ROOT = Path(__file__).resolve().parent.parent
spec = importlib.util.spec_from_file_location("check_production_lock", ROOT / "scripts/check-production-lock.py")
CHECK = importlib.util.module_from_spec(spec)
spec.loader.exec_module(CHECK)

MAIN_ONLY = {"protected_branches": False, "custom_branch_policies": True}
REVIEWER = [{"type": "required_reviewers", "reviewers": [{"type": "User", "reviewer": {"login": "owner"}}]}]


def fake(envs: dict, branches: dict | None = None):
    """GitHub's answers: environments by name, and each one's branch policies."""
    branches = branches or {}

    def get(path: str) -> dict:
        parts = path.split("/")
        if parts[0] != "environments" or parts[1] not in envs:
            raise RuntimeError("HTTP Error 404: Not Found")
        if len(parts) == 3:
            return {"branch_policies": [{"name": n, "type": "branch"} for n in branches.get(parts[1], ["main"])]}
        return envs[parts[1]]

    return get


class Settings(unittest.TestCase):
    def test_main_only_with_a_reviewer_passes(self):
        got = CHECK.check_settings({"staging", "tools"}, fake({
            "staging": {"deployment_branch_policy": MAIN_ONLY},
            "tools": {"deployment_branch_policy": MAIN_ONLY, "protection_rules": REVIEWER}}))
        self.assertEqual(got, [])

    def test_any_branch_fails(self):
        got = CHECK.check_settings({"staging"}, fake({"staging": {"deployment_branch_policy": None}}))
        self.assertTrue(got and "any branch may deploy" in got[0])

    def test_protected_branches_fail(self):
        policy = {"protected_branches": True, "custom_branch_policies": False}
        got = CHECK.check_settings({"staging"}, fake({"staging": {"deployment_branch_policy": policy}}))
        self.assertTrue(got and "any branch may deploy" in got[0])

    def test_another_branch_beside_main_fails(self):
        got = CHECK.check_settings({"staging"}, fake({"staging": {"deployment_branch_policy": MAIN_ONLY}},
                                                     {"staging": ["main", "release/*"]}))
        self.assertTrue(got and "not main alone" in got[0])

    def test_production_without_a_reviewer_fails(self):
        for env in ("tools", "gcp-tools", "azure-tools", "prod"):
            got = CHECK.check_settings({env}, fake({env: {"deployment_branch_policy": MAIN_ONLY}}))
            self.assertTrue(got and "no required reviewer" in got[0], env)

    def test_a_missing_environment_is_a_finding(self):
        got = CHECK.check_settings({"gcp-tools"}, fake({}))
        self.assertTrue(got and "can't read it" in got[0])

    def test_every_workflow_environment_is_checked(self):
        self.assertTrue({"staging", "tools", "gcp-tools", "azure-tools", "nonprod", "prod"}
                        <= CHECK.workflow_environments())


class Changes(unittest.TestCase):
    """What a pull request may change in what a tools cluster syncs, by which clouds are locked."""

    def run_with(self, changed, **env):
        keep = {k: os.environ.pop(k, None) for k in ("CLOUD_PROVIDER", "AWS_TOOLS_CI", "GCP_TOOLS_CI", "AZURE_TOOLS_CI")}
        os.environ.update(env)
        try:
            return CHECK.check_changes(changed)
        finally:
            for k in keep:
                os.environ.pop(k, None)
            os.environ.update({k: v for k, v in keep.items() if v is not None})

    def test_shared_releases_and_the_clouds_own_folder_are_locked(self):
        for f in ("gitops/clusters/tools/releases.yaml", "gitops/clusters/tools/aws/platform.yaml"):
            self.assertTrue(self.run_with([f]), f)
            self.assertFalse(self.run_with([f], AWS_TOOLS_CI="on"), f)

    def test_the_chart_layout_is_googles_and_azures(self):
        self.assertFalse(self.run_with(["gitops/clusters/tools/base/platform.yaml"]))
        self.assertTrue(self.run_with(["gitops/clusters/tools/base/platform.yaml"], CLOUD_PROVIDER="azure"))

    def test_another_clouds_folder_reaches_nothing_yet(self):
        self.assertFalse(self.run_with(["gitops/clusters/tools/gcp/platform.yaml"], AWS_TOOLS_CI="on"))
        self.assertTrue(self.run_with(["gitops/clusters/tools/gcp/platform.yaml"], CLOUD_PROVIDER="gcp"))


if __name__ == "__main__":
    unittest.main()
