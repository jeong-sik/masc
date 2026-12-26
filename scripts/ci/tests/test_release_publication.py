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
EARLIER = "e" * 40
PR_HEAD = "f" * 40
OTHER = "d" * 40
RUN = 42
ATTEMPT = 2
T1 = "2026-12-26T06:00:00Z"
RETARGETED = "2026-12-26T06:15:00Z"
T2 = "2026-12-26T06:30:00Z"
MANUAL = "BASE_REF_CHANGED_EVENT"
AUTOMATIC = "AUTOMATIC_BASE_CHANGE_SUCCEEDED_EVENT"
REQUIRED = ("changes", "type-check", "rocq-proofs")
PR_WORKFLOW = ".github/workflows/pr-type-check.yml"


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


def pull_request(
    number: int = 100,
    *,
    base_ref: str = BRANCH,
    head_ref: str = "chore/bump-v1.2.3",
    head_sha: str = PR_HEAD,
    state: str = "closed",
    merged_at: str | None = T2,
    merge_commit_sha: str | None = COMMIT,
    draft: bool = False,
    author_id: int = 1,
    base_repo: str = REPO,
    head_repo: str | None = REPO,
) -> dict[str, object]:
    return {
        "number": number,
        "state": state,
        "draft": draft,
        "merged_at": merged_at,
        "merge_commit_sha": merge_commit_sha,
        "user": {"id": author_id, "login": f"user-{author_id}"},
        "base": {"ref": base_ref, "repo": {"full_name": base_repo}},
        "head": {
            "ref": head_ref,
            "sha": head_sha,
            "repo": None if head_repo is None else {"full_name": head_repo},
        },
    }


def review_row(
    rid: int = 10,
    state: str = "APPROVED",
    *,
    reviewer_id: int = 2,
    login: str = "reviewer",
    commit_id: str = PR_HEAD,
    when: str = T1,
) -> dict[str, object]:
    return {
        "id": rid,
        "state": state,
        "submitted_at": when,
        "commit_id": commit_id,
        "user": {"id": reviewer_id, "login": login},
    }


def check_run(name: str, conclusion: str = "SUCCESS", *, status: str = "COMPLETED",
              event: str = "pull_request", path: str = PR_WORKFLOW, number: int = 1) -> dict[str, object]:
    return {"name": name, "status": status, "conclusion": conclusion,
            "checkSuite": {"workflowRun": {"runNumber": number, "event": event, "file": {"path": path}}}}


class Publication(unittest.TestCase):
    def setUp(self) -> None:
        self.run_data = run_at(BRANCH)
        self.branch = BRANCH
        self.branch_sha = self.tag_sha = COMMIT
        self.newest = RUN
        self.main_contains_tag = False
        self.compare_pages: list[dict[str, object]] = [{"ahead_by": 1, "commits": [{"sha": COMMIT}]}]
        self.commit_pulls: dict[str, list[list[dict[str, object]]]] | None = None
        self.pr_reviews: dict[int, list[list[dict[str, object]]]] = {100: [[review_row()]]}
        self.checks = [check_run(name) for name in REQUIRED]
        self.required = REQUIRED
        self.files = [{"filename": "dune-project", "status": "modified"}]
        self.check_overrides: dict[str, object] = {}
        self.base_events: tuple[tuple[str, str], ...] = ()
        self.truncated = False
        self.checks_head: str | None = None
        self.api_calls: list[tuple[str, bool]] = []
        mock = patch.object(PUBLICATION, "api", side_effect=self.github)
        mock.start()
        self.addCleanup(mock.stop)
        graphql = patch.object(subprocess, "check_output", side_effect=self.graphql)
        graphql.start()
        self.addCleanup(graphql.stop)

    def graphql(self, command: list[str], *, text: bool) -> str:
        self.assertEqual(command[:3], ["gh", "api", "graphql"])
        self.assertTrue(text)
        # Serve only the requested timeline kinds, in chronological order.
        fields = [arg.partition("=") for flag, arg in zip(command, command[1:]) if flag == "-F"]
        number = int(next(value for key, _, value in fields if key == "number"))
        targets = {value for key, _, value in fields if key == "targets[]"}
        changes = [{"createdAt": at} for kind, at in self.base_events if kind in targets]
        rows = self.commit_pulls or {COMMIT: [[pull_request(base_ref=self.branch)]]}
        pr = next(pr for pages in rows.values() for page in pages for pr in page if pr["number"] == number)
        base, head = pr["base"], pr["head"]
        assert isinstance(base, dict) and isinstance(head, dict)
        data = {
            "headRefOid": head["sha"], "headRefName": head["ref"], "baseRefName": base["ref"],
            "state": "OPEN" if pr["state"] == "open" else "MERGED", "reviewDecision": "APPROVED",
            "changedFiles": len(self.files),
            "timelineItems": {"nodes": changes[-1:]},
            "statusCheckRollup": {
                "commit": {"oid": self.checks_head or head["sha"]},
                "contexts": {"nodes": self.checks, "pageInfo": {"hasNextPage": self.truncated}},
            },
            **self.check_overrides,
        }
        return json.dumps({"data": {"repository": {"pullRequest": data}}})

    def github(self, repo: str, endpoint: str, *, pages: bool = False) -> object:
        self.assertEqual(repo, REPO)
        self.api_calls.append((endpoint, pages))
        if endpoint == f"git/ref/tags/{TAG}":
            return {"object": {"type": "tag", "sha": "a" * 40}}
        if endpoint == "git/tags/" + "a" * 40:
            return {"object": {"type": "commit", "sha": self.tag_sha}}
        if endpoint == f"actions/runs/{RUN}":
            return self.run_data
        if endpoint == f"git/ref/heads/{self.branch}":
            return {"ref": f"refs/heads/{self.branch}", "object": {"type": "commit", "sha": self.branch_sha}}
        if endpoint == f"compare/{COMMIT}...main":
            self.assertEqual(self.run_data["head_branch"], TAG, "only tag-only publication uses reversed compare")
            return {"behind_by": 0 if self.main_contains_tag else 1, "ahead_by": 23}
        if endpoint == f"compare/main...{COMMIT}?per_page=100":
            self.assertTrue(pages)
            return self.compare_pages
        if endpoint == "rules/branches/main?per_page=100":
            self.assertTrue(pages)
            return [[{"type": "pull_request"}], [{"type": "required_status_checks", "parameters": {
                "required_status_checks": [{"context": name} for name in self.required],
            }}]]
        if endpoint.startswith("pulls/") and endpoint.endswith("/files?per_page=100"):
            self.assertTrue(pages)
            return [self.files]
        if endpoint.startswith("commits/") and endpoint.endswith("/pulls?per_page=100"):
            self.assertTrue(pages)
            sha = endpoint.removeprefix("commits/").removesuffix("/pulls?per_page=100")
            if self.commit_pulls is None:
                return [[pull_request(base_ref=self.branch)]] if sha == COMMIT else [[]]
            return self.commit_pulls.get(sha, [[]])
        if endpoint.startswith("pulls/") and endpoint.endswith("/reviews?per_page=100"):
            self.assertTrue(pages)
            number = int(endpoint.removeprefix("pulls/").removesuffix("/reviews?per_page=100"))
            return self.pr_reviews.get(number, [[]])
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

    def test_release_branch_commit_already_on_main_skips_branch_pr_check(self) -> None:
        self.compare_pages = [{"ahead_by": 0, "commits": []}]
        self.commit_pulls = {}
        self.pr_reviews = {}
        self.check()
        endpoints = [ep for ep, _ in self.api_calls]
        self.assertTrue(all("/pulls" not in ep and "/reviews" not in ep for ep in endpoints))

    def test_release_branch_draft_pr_to_main_is_allowed_and_cached(self) -> None:
        self.compare_pages = [{"ahead_by": 2, "commits": [{"sha": EARLIER}, {"sha": COMMIT}]}]
        pr = pull_request(
            200,
            base_ref="main",
            head_ref=BRANCH,
            head_sha=COMMIT,
            state="open",
            merged_at=None,
            merge_commit_sha=None,
            draft=True,
        )
        self.commit_pulls = {EARLIER: [[pr]], COMMIT: [[pr]]}
        self.pr_reviews = {200: [[review_row(20, commit_id=COMMIT)]]}
        self.check()
        review_calls = [ep for ep, _ in self.api_calls if ep == "pulls/200/reviews?per_page=100"]
        self.assertEqual(len(review_calls), 1)
        self.check_overrides = {"reviewDecision": "REVIEW_REQUIRED"}
        with self.assertRaises(ValueError):
            self.check()
        # A change already reviewed and checked on its way into the release
        # branch need not wait for a second approval on the backport PR.
        self.commit_pulls = {EARLIER: [[pr, pull_request(101, merge_commit_sha=EARLIER)]],
                             COMMIT: [[pr, pull_request(102)]]}
        self.pr_reviews = {**self.pr_reviews, 101: [[review_row()]], 102: [[review_row()]]}
        self.check()

    def test_only_current_required_pr_jobs_can_certify_a_commit(self) -> None:
        self.checks = [*self.checks, check_run("dashboard", status="QUEUED")]
        self.check()
        for key, value in (
            ("required", ()), ("required", (*REQUIRED, "new-job")),
            ("checks_head", OTHER), ("truncated", True),
            ("check_overrides", {"headRefOid": OTHER}), ("check_overrides", {"baseRefName": "other"}),
            ("check_overrides", {"state": "CLOSED"}), ("check_overrides", {"statusCheckRollup": None}),
            ("checks", self.checks[1:]),
        ):
            with self.subTest(key=key, value=value), patch.object(self, key, value), self.assertRaises(ValueError):
                self.check()
        for job in (
            check_run("changes", "SKIPPED"), check_run("changes", status="IN_PROGRESS"),
            check_run("changes", "FAILURE"), check_run("changes", "CANCELLED"),
            check_run("changes", event="workflow_dispatch"), check_run("changes", path="other.yml"),
        ):
            with (self.subTest(job=job), patch.object(self, "checks", [job, *self.checks[1:]]),
                  self.assertRaises(ValueError)):
                self.check()

    def test_a_restack_uses_one_complete_latest_run(self) -> None:
        older = self.checks
        newer = [check_run(name, number=2) for name in REQUIRED]
        self.checks = [*older, *newer, check_run("changes", number=2)]
        self.check()
        self.checks = [*newer, check_run("changes", "FAILURE"), *older[1:],
                       check_run("changes", "CANCELLED", event="workflow_dispatch", number=3)]
        self.check()
        for latest in (
            newer[1:], [check_run("stop-older-heads", number=2)],
            [*newer, check_run("changes", "FAILURE", number=2)],
            [check_run("changes", "CANCELLED", number=2), *newer[1:]],
            [check_run("changes", status="QUEUED", number=2), *newer[1:]],
        ):
            self.checks = [*latest, *older]
            with self.subTest(latest=latest), self.assertRaises(ValueError):
                self.check()

    def test_skipped_jobs_need_their_own_path_evidence(self) -> None:
        self.checks = [check_run("changes"), check_run("type-check", "SKIPPED"),
                       check_run("rocq-proofs", "SKIPPED")]
        with self.assertRaises(ValueError):
            self.check()
        self.files = [{"filename": "docs/notes.md", "status": "modified"}]
        self.check()
        self.check_overrides = {"changedFiles": 2}
        with self.assertRaises(ValueError):
            self.check()
        self.check_overrides = {}
        for source in ("lib/test.ml", "proofs/input.v"):
            self.files = [{"filename": "docs/notes.md", "status": "renamed", "previous_filename": source}]
            with self.subTest(source=source), self.assertRaises(ValueError):
                self.check()

    def test_release_branch_multi_commit_merged_prs_with_paginated_reviews(self) -> None:
        self.branch = f"{BRANCH}-rc2"
        self.run_data = run_at(self.branch)
        self.compare_pages = [
            {"ahead_by": 2, "commits": [{"sha": EARLIER}]},
            {"ahead_by": 2, "commits": [{"sha": COMMIT}]},
        ]
        pr_earlier = pull_request(101, base_ref=f"{BRANCH}-rc1", head_sha=EARLIER, merge_commit_sha=EARLIER)
        pr_latest = pull_request(102, base_ref=self.branch, head_sha=PR_HEAD, merge_commit_sha=COMMIT)
        self.commit_pulls = {EARLIER: [[pr_earlier]], COMMIT: [[pr_latest]]}
        self.pr_reviews = {
            101: [[review_row(11, commit_id=EARLIER)]],
            102: [
                [review_row(12, "CHANGES_REQUESTED", commit_id=PR_HEAD, when=T1)],
                [review_row(13, "APPROVED", commit_id=PR_HEAD, when=T2)],
            ],
        }
        self.check()

    def test_direct_push_unreviewed_commit_on_release_branch_is_refused(self) -> None:
        self.commit_pulls = {COMMIT: [[]]}
        with self.assertRaises(ValueError) as ctx:
            self.check()
        self.assertIn(COMMIT, str(ctx.exception))

        self.compare_pages = [{"ahead_by": 2, "commits": [{"sha": EARLIER}, {"sha": COMMIT}]}]
        self.commit_pulls = {EARLIER: [[]], COMMIT: [[pull_request(base_ref=BRANCH)]]}
        with self.assertRaises(ValueError) as ctx:
            self.check()
        self.assertIn(EARLIER, str(ctx.exception))
        self.assertNotIn(COMMIT, str(ctx.exception))

    def test_approval_must_cover_the_last_base_change_even_after_merge(self) -> None:
        # Same head throughout. The PR is merged into release/v1.2.3 at T2.
        self.base_events = ((MANUAL, RETARGETED),)
        for when in (T1, RETARGETED):
            self.pr_reviews = {100: [[review_row(when=when)]]}
            with self.subTest(approved=when), self.assertRaisesRegex(ValueError, "after its last base change"):
                self.check()
        later = "2026-12-26T06:20:00Z"
        self.pr_reviews = {100: [[review_row(), review_row(11, "COMMENTED", when=later)]]}
        with self.assertRaises(ValueError):
            self.check()
        self.pr_reviews = {100: [[review_row(), review_row(12, when=later)]]}
        self.check()

    def test_github_retargeting_after_a_stack_merge_needs_a_new_approval(self) -> None:
        # Failed attempts and commits landing on the base preserve the diff target.
        self.base_events = (("AUTOMATIC_BASE_CHANGE_FAILED_EVENT", RETARGETED),)
        self.check()
        self.base_events = ((AUTOMATIC, RETARGETED),)
        with self.assertRaises(ValueError):
            self.check()
        self.pr_reviews = {100: [[review_row(when="2026-12-26T06:10:00Z")]]}
        for first, last in ((MANUAL, AUTOMATIC), (AUTOMATIC, MANUAL)):
            self.base_events = ((first, T1), (last, RETARGETED))
            with self.subTest(last=last), self.assertRaises(ValueError):
                self.check()
        self.pr_reviews = {100: [[review_row(when="2026-12-26T06:20:00Z")]]}
        self.check()

    def test_self_approved_or_unapproved_pr_on_release_branch_is_refused(self) -> None:
        cases = (
            ("no_reviews", [[]]),
            ("comment_only", [[review_row(10, "COMMENTED")]]),
            ("self_approved", [[review_row(10, "APPROVED", reviewer_id=1, login="user-1")]]),
            ("stale_approval", [[review_row(10, "APPROVED", commit_id=OTHER)]]),
            ("dismissed_approval", [[review_row(10, "APPROVED", when=T1),
                                     review_row(11, "DISMISSED", when=T2)]]),
            ("later_change_request", [[review_row(10, "APPROVED", when=T1),
                                       review_row(11, "CHANGES_REQUESTED", when=T2)]]),
            ("other_reviewer_change_request", [[review_row(10, "APPROVED", reviewer_id=2),
                                                review_row(11, "CHANGES_REQUESTED", reviewer_id=3, login="other")]]),
            ("ambiguous_tie", [[review_row(10, "APPROVED", when=T1),
                                review_row(11, "CHANGES_REQUESTED", when=T1)]]),
        )
        for label, reviews in cases:
            with self.subTest(case=label):
                self.pr_reviews = {100: reviews}
                with self.assertRaises(ValueError) as ctx:
                    self.check()
                self.assertIn(COMMIT, str(ctx.exception))

    def test_ineligible_prs_cannot_certify_release_branch_commit(self) -> None:
        cases = (
            ("closed_unmerged_release_pr", pull_request(state="closed", merged_at=None)),
            ("open_unmerged_release_pr", pull_request(state="open", merged_at=None)),
            ("wrong_target_branch", pull_request(base_ref="feature/other")),
            ("other_version_release_branch", pull_request(base_ref="release/v9.9.9")),
            ("partial_pr_merge_commit_absent", pull_request(merge_commit_sha=OTHER)),
            ("closed_unmerged_pr_to_main", pull_request(
                base_ref="main", head_ref=BRANCH, head_sha=COMMIT,
                state="closed", merged_at=None, merge_commit_sha=None)),
            ("fork_open_pr_to_main", pull_request(
                base_ref="main", head_ref=BRANCH, head_sha=COMMIT,
                state="open", merged_at=None, merge_commit_sha=None, head_repo="fork/repository")),
            ("open_pr_head_not_in_branch", pull_request(
                base_ref="main", head_ref=BRANCH, head_sha=OTHER,
                state="open", merged_at=None, merge_commit_sha=None)),
        )
        for label, pr in cases:
            with self.subTest(case=label):
                self.commit_pulls = {COMMIT: [[pr]]}
                head = pr["head"]
                assert isinstance(head, dict)
                self.pr_reviews = {100: [[review_row(commit_id=str(head["sha"]))]]}
                with self.assertRaises(ValueError) as ctx:
                    self.check()
                self.assertIn(COMMIT, str(ctx.exception))

    def test_truncated_or_inconsistent_compare_history_is_refused(self) -> None:
        for label, pages in (
            ("truncated_over_250", [{"ahead_by": 251, "commits": [{"sha": COMMIT}]}]),
            ("missing_candidate_commit", [{"ahead_by": 1, "commits": [{"sha": EARLIER}]}]),
            ("duplicate_commit_rows", [{"ahead_by": 2, "commits": [{"sha": COMMIT}, {"sha": COMMIT}]}]),
        ):
            with self.subTest(case=label):
                self.compare_pages = pages
                with self.assertRaises(ValueError):
                    self.check()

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
            for field, value in (
                ("tag_sha", OTHER),
                ("branch_sha", OTHER),
                ("newest", RUN + 1),
                ("checks", [check_run("changes", "FAILURE"), *self.checks[1:]]),
                ("base_events", ((AUTOMATIC, RETARGETED),)),
                ("run_data", {**self.run_data, "run_attempt": ATTEMPT + 1}),
                ("pr_reviews", {100: [[review_row(10, "APPROVED", when=T1),
                                       review_row(11, "CHANGES_REQUESTED", when=T2)]]}),
            ):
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
