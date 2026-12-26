"""Exercise RC selection and the final read before publication without a network."""
from __future__ import annotations

import importlib.util
import json
from pathlib import Path
import shutil
import subprocess
import sys
from tempfile import TemporaryDirectory
from types import ModuleType
import unittest
from unittest.mock import patch

CI = Path(__file__).resolve().parents[1]
REPO = "owner/repository"
TAG = "v1.2.3"
BRANCH = f"release/{TAG}"
COMMIT = "c" * 40
OTHER = "d" * 40
RUN = 42
ATTEMPT = 2


def load_publication() -> ModuleType:
    spec = importlib.util.spec_from_file_location("publication", CI / "prepare-release-publication.py")
    assert spec is not None and spec.loader is not None
    module = importlib.util.module_from_spec(spec)
    with patch.object(sys, "path", [str(CI), *sys.path]):
        spec.loader.exec_module(module)
    return module


PUBLICATION = load_publication()


def run_at(head: str) -> dict[str, object]:
    return {
        "id": RUN, "run_attempt": ATTEMPT, "repository": {"id": 1, "full_name": REPO},
        "head_repository": {"id": 1}, "head_sha": COMMIT, "head_branch": head,
        "path": ".github/workflows/release-candidate.yml", "event": "workflow_dispatch",
        "status": "completed", "conclusion": "success",
    }


def receipt(ref: str) -> dict[str, object]:
    return {
        "schema_version": 2, "commit": COMMIT, "ref": ref, "run_attempt": ATTEMPT,
        "run_url": f"https://github.com/{REPO}/actions/runs/{RUN}",
        "checks_passed": True, "published": False, "behavior_scope": PUBLICATION.load_profile(),
        "results": {"compile": "success", "behavior": "success", "installation": "success"},
    }


class Publication(unittest.TestCase):
    def setUp(self) -> None:
        self.run_data = run_at(BRANCH)
        self.branch = BRANCH
        self.branch_sha = self.tag_sha = COMMIT
        self.newest = RUN
        self.main_contains_tag = False
        mock = patch.object(PUBLICATION, "api", side_effect=self.github)
        mock.start()
        self.addCleanup(mock.stop)

    def github(self, repo: str, endpoint: str, *, pages: bool = False) -> object:
        self.assertEqual(repo, REPO)
        if endpoint == f"git/ref/tags/{TAG}":
            return {"object": {"type": "tag", "sha": "a" * 40}}
        if endpoint == "git/tags/" + "a" * 40:
            return {"object": {"type": "commit", "sha": self.tag_sha}}
        if endpoint == f"actions/runs/{RUN}":
            return self.run_data
        if endpoint == f"git/ref/heads/{self.branch}":
            return {"ref": f"refs/heads/{self.branch}", "object": {"type": "commit", "sha": self.branch_sha}}
        if endpoint == f"compare/{COMMIT}...main":
            self.assertEqual(self.run_data["head_branch"], TAG, "branch publication must not consult main")
            return {"behind_by": 0 if self.main_contains_tag else 1, "ahead_by": 23}
        if endpoint == f"actions/workflows/release-candidate.yml/runs?head_sha={COMMIT}&per_page=100":
            self.assertTrue(pages)
            return [{"workflow_runs": [{"head_sha": COMMIT, "id": self.newest}]}]
        self.fail(f"Unexpected API call {endpoint}")

    def check(self) -> None:
        PUBLICATION.checked_run(REPO, COMMIT, RUN, TAG)

    def test_release_branch_can_publish_before_backport(self) -> None:
        for branch in (BRANCH, f"{BRANCH}-rc12"):
            with self.subTest(branch=branch):
                self.branch = branch
                self.run_data = run_at(branch)
                run = PUBLICATION.checked_run(REPO, COMMIT, RUN, TAG)
                PUBLICATION.validate_receipt(receipt(f"refs/heads/{branch}"), run, REPO, TAG)

    def test_tag_only_dispatch_still_needs_an_integrated_commit(self) -> None:
        self.run_data = run_at(TAG)
        with self.assertRaises(ValueError):
            self.check()
        self.main_contains_tag = True
        self.check()
        PUBLICATION.validate_receipt(receipt(f"refs/tags/{TAG}"), self.run_data, REPO, TAG)

    def test_unrelated_or_incomplete_candidates_cannot_publish(self) -> None:
        for key, value in (
            ("head_branch", "main"), ("head_branch", "release/v1.2.30"),
            ("head_branch", f"{BRANCH}-rc"), ("head_branch", f"{BRANCH}/other"),
            ("head_branch", None), ("head_sha", OTHER), ("head_repository", {"id": 2}),
            ("path", "build.yml"), ("event", "push"), ("status", "in_progress"),
            ("conclusion", "cancelled"), ("conclusion", "failure"),
        ):
            with self.subTest(field=key, value=value), self.assertRaises(ValueError):
                self.run_data = {**run_at(BRANCH), key: value}
                self.check()

    def test_receipt_from_another_ref_or_attempt_is_rejected(self) -> None:
        for key, value in (("ref", f"refs/tags/{TAG}"), ("ref", f"refs/heads/{BRANCH}-rc1"),
                           ("run_attempt", ATTEMPT - 1), ("commit", OTHER), ("results", {})):
            with self.subTest(field=key, value=value), self.assertRaises(ValueError):
                PUBLICATION.validate_receipt(
                    {**receipt(f"refs/heads/{BRANCH}"), key: value}, self.run_data, REPO, TAG)

    def test_recheck_catches_changes_after_staging(self) -> None:
        with TemporaryDirectory() as directory:
            output = Path(directory)
            plan = {"repo": REPO, "commit": COMMIT, "run_id": RUN, "tag": TAG, "attempt": ATTEMPT}
            (output / "publication.json").write_text(json.dumps(plan))
            PUBLICATION.recheck(output)
            for field, value in (("tag_sha", OTHER), ("branch_sha", OTHER), ("newest", RUN + 1),
                                 ("run_data", {**self.run_data, "run_attempt": ATTEMPT + 1})):
                with self.subTest(field=field), patch.object(self, field, value), self.assertRaises(ValueError):
                    PUBLICATION.recheck(output)


class CandidateVersion(unittest.TestCase):
    def test_candidate_must_match_the_release_files_before_building(self) -> None:
        with TemporaryDirectory() as directory:
            root = Path(directory)
            scripts = root / "scripts"
            scripts.mkdir()
            check = scripts / "check-version-truth.sh"
            shutil.copyfile(CI.parent / check.name, check)
            (root / "dune-project").write_text("(version 1.2.3)\n")
            (root / "masc.opam").write_text('version: "1.2.3"\n')
            (root / "CHANGELOG.md").write_text("## [1.2.3] - 2026-01-01\n\n- A fix\n")
            for ref, allowed in ((f"refs/heads/{BRANCH}-rc2", True), ("refs/tags/v1.2.4", False),
                                 ("refs/heads/release/v1.3.0", False)):
                with self.subTest(ref=ref):
                    tag = subprocess.check_output(
                        [sys.executable, "-I", CI / "release_ref.py", ref], text=True).strip()
                    result = subprocess.run(["bash", check, "--tag", tag], capture_output=True)
                    self.assertEqual(result.returncode == 0, allowed, result.stderr)


if __name__ == "__main__":
    unittest.main()
