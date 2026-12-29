# pyright: strict
"""The event can arrive before a new native stack has an identity."""

import json
import os
from pathlib import Path
import subprocess
import sys
import tempfile
import unittest

ROOT = Path(__file__).resolve().parents[3]
sys.path.insert(0, str(ROOT / "scripts"))
from ci import pr_opening_stack as opening  # noqa: E402

REPO = "example/project"
STACK = 17
RUN = 406
ID = 108
MAIN = "1" * 40
TIP = "d" * 40
MIDDLE = "c" * 40
BOTTOM = "b" * 40


def event(pr: int, branch: str, head: str, base: str, before: str) -> dict[str, str]:
    return {
        "PR_NUMBER": str(pr), "GITHUB_REPOSITORY": REPO, "GITHUB_REPOSITORY_ID": str(ID),
        "HEAD_SHA": head, "GITHUB_HEAD_REF": branch, "BASE_SHA": before, "GITHUB_BASE_REF": base,
    }


def pull_request(env: dict[str, str], position: int) -> opening.Row:
    return {
        "state": "open", "number": int(env["PR_NUMBER"]),
        "head": {"repo": {"full_name": REPO, "id": ID}, "ref": env["GITHUB_HEAD_REF"], "sha": env["HEAD_SHA"]},
        "base": {"ref": env["GITHUB_BASE_REF"], "sha": env["BASE_SHA"]},
        "stack": {"number": STACK, "size": 3, "position": position, "base": {"sha": MAIN, "ref": "main"}},
    }


class Comparison(unittest.TestCase):
    def test_the_top_compares_the_merge_not_its_last_delta(self) -> None:
        root = Path(self.enterContext(tempfile.TemporaryDirectory()))
        env = {k: v for k, v in os.environ.items() if not k.startswith("GIT_")}
        env.update(GIT_CONFIG_NOSYSTEM="1", GIT_CONFIG_GLOBAL=os.devnull)
        origin = root / "repo"
        origin.mkdir()

        def git(*args: str, repo: Path = origin) -> str:
            return subprocess.check_output(["git", *args], cwd=repo, env=env, text=True).strip()

        def commit(*names: str) -> str:
            for name in names:
                target = origin / name
                target.parent.mkdir(parents=True, exist_ok=True)
                target.write_text("checked\n", encoding="utf-8")
            git("add", *names)
            git("commit", "-qm", names[0])
            return git("rev-parse", "HEAD")

        git("init", "-q")
        git("config", "user.name", "Test")
        git("config", "user.email", "test@example.invalid")
        git("config", "uploadpack.allowFilter", "true")
        commit("first")
        base = commit("main")
        heads = (commit("proofs/topic/Law.v"), commit("tools/alphatex/studio-web/screen.css", "lib/demo.ml"),
                 commit("dashboard/src/demo.ts"))
        merge = base
        for head in heads:
            tree = git("merge-tree", "--write-tree", merge, head)
            merge = git("commit-tree", tree, "-p", merge, "-p", head, "-m", "test")
        git("update-ref", "refs/pull/3/merge", merge)
        shallow = root / "actions"
        shallow.mkdir()
        git("init", "-q", repo=shallow)
        git("remote", "add", "origin", origin.as_uri(), repo=shallow)
        git("fetch", "-q", "--depth=2", "--filter=blob:none", "origin", merge, repo=shallow)
        top = event(3, "three", heads[2], "two", heads[1])
        plan = opening.lookup(top, lambda _: pull_request(top, 3))
        stack = opening.obj(plan.get("top"))
        paths = root / "paths"
        command = [sys.executable, "-I", str(ROOT / "scripts/ci/pr_source_changes.py"),
                   "--git-dir", str(shallow), "--remote", "origin", "--merge", merge, "--paths-out", str(paths)]
        direct = opening.obj(json.loads(subprocess.check_output(command, env={**env, **top, "STACK_JSON": "null"})))
        self.assertIs(direct["rocq"], False)
        self.assertIs(direct["src"], False)
        self.assertIs(direct["alphatex"], False)
        self.assertIsNone(opening.comparison(shallow, str(direct["suite_since"]), merge, heads[-1], stack))
        checked = opening.obj(json.loads(subprocess.check_output(
            command, env={**env, **top, "STACK_JSON": json.dumps(stack)})))
        self.assertIs(checked["rocq"], True)
        self.assertIs(checked["src"], True)
        self.assertIs(checked["alphatex"], True)
        self.assertEqual(checked["dashboard_since"], base)
        self.assertEqual(checked["suite_since"], base)
        self.assertEqual(opening.comparison(shallow, base, merge, heads[-1], stack),
                         opening.selection_key(STACK, heads))
        self.assertIsNone(opening.comparison(shallow, base, merge, heads[0], stack))
        self.assertIsNone(opening.comparison(shallow, base, merge, heads[-1], {**stack, "size": 2}))


class Opening(unittest.TestCase):
    def setUp(self) -> None:
        self.env = event(2, "two", MIDDLE, "one", BOTTOM)
        self.low = pull_request(event(1, "one", BOTTOM, "main", MAIN), 1)
        self.middle = pull_request(self.env, 2)
        self.high = pull_request(event(3, "three", TIP, "two", MIDDLE), 3)
        self.stack: opening.Row = {"open": True, "number": STACK, "base": {"ref": "main"},
                                   "pull_requests": [self.low, self.middle, self.high]}
        self.run_row: opening.Row = {
            "id": RUN, "run_attempt": 1, "status": "in_progress", "conclusion": None,
            "path": opening.WORKFLOW, "head_repository": {"full_name": REPO},
            "head_branch": "three", "event": "pull_request", "head_sha": TIP, "pull_requests": [{"number": 3}],
        }
        key = opening.selection_key(STACK, [BOTTOM, MIDDLE, TIP])
        self.step: opening.Row = {"name": "Compared stack " + key, "status": "completed", "conclusion": "success"}
        self.job: opening.Row = {"name": "changes", "status": "completed", "conclusion": "success",
                                 "steps": [self.step]}

    def read(self, endpoint: str) -> opening.Row:
        if endpoint == "stacks/17":
            return self.stack
        if endpoint == f"actions/workflows/pr-type-check.yml/runs?event=pull_request&head_sha={TIP}&per_page=100":
            return {"total_count": 1, "workflow_runs": [self.run_row]}
        self.assertEqual(endpoint, f"actions/runs/{RUN}/attempts/1/jobs?per_page=100")
        return {"total_count": 1, "jobs": [self.job]}

    def test_lookup_is_a_candidate_only_for_an_unchanged_pr(self) -> None:
        self.assertEqual(opening.lookup(self.env, lambda _: self.middle), {"lower": STACK})
        for key, value in (("HEAD_SHA", TIP), ("BASE_SHA", MAIN), ("PR_NUMBER", "9"),
                           ("GITHUB_HEAD_REF", "new"), ("GITHUB_BASE_REF", "other"),
                           ("GITHUB_REPOSITORY", "another/repo")):
            with self.subTest(key=key):
                self.assertEqual(opening.lookup({**self.env, key: value}, lambda _: self.middle), {})
        for invalid in (None, 4, {}, {"number": True}, {"position": 2, "size": 1, "number": STACK}):
            self.assertEqual(opening.lookup(self.env, lambda _: {**self.middle, "stack": invalid}), {})

    def test_only_a_successful_comparison_for_these_heads_covers_the_lower_layer(self) -> None:
        self.assertEqual(opening.coverage(self.env, STACK, self.read), RUN)
        successful = self.job
        for state, result in (("in_progress", None), ("completed", "failure"), ("completed", "cancelled")):
            self.job = {**successful, "status": state, "conclusion": result}
            self.assertIsNone(opening.coverage(self.env, STACK, self.read))
        self.job = successful
        self.run_row = {**self.run_row, "status": "completed", "conclusion": "success"}
        self.assertEqual(opening.coverage(self.env, STACK, self.read), RUN)
        for change in ({"name": "Compared stack " + opening.selection_key(STACK, [MIDDLE, BOTTOM, TIP])},
                       {"name": "Compared stack " + opening.selection_key(STACK, [MAIN, MIDDLE, TIP])},
                       {"status": "in_progress"}, {"conclusion": "skipped"}, {"conclusion": "failure"}):
            self.job = {**self.job, "steps": [{**self.step, **change}]}
            self.assertIsNone(opening.coverage(self.env, STACK, self.read))

    def test_different_ancestry_release_and_missing_proof_do_not_share(self) -> None:
        for change in ({"BASE_SHA": MAIN}, {"HEAD_SHA": BOTTOM}, {"GITHUB_REPOSITORY_ID": "881"}):
            self.assertIsNone(opening.coverage({**self.env, **change}, STACK, self.read))
        for incomplete in ({"open": False}, {"base": {"ref": "release/v1"}}, {"number": 4},
                           {"pull_requests": [self.middle, self.high]}, {"pull_requests": [self.low, self.middle]}):
            self.assertIsNone(opening.coverage(self.env, STACK, lambda _: {**self.stack, **incomplete}))
        original = self.run_row
        unrelated: tuple[opening.Row, ...] = (
            {"status": "completed", "conclusion": "cancelled"}, {"event": "workflow_dispatch"},
            {"run_attempt": 2}, {"head_sha": MAIN}, {"head_repository": {}}, {"pull_requests": []},
        )
        for change in unrelated:
            self.run_row = {**original, **change}
            self.assertIsNone(opening.coverage(self.env, STACK, self.read))
        self.run_row = original
        for segment in ("stacks/", "actions/workflows/", "actions/runs/"):
            self.assertIsNone(opening.coverage(self.env, STACK,
                                               lambda path: {} if path.startswith(segment) else self.read(path)))
        for segment in ("actions/workflows/", "actions/runs/"):
            self.assertIsNone(opening.coverage(
                self.env, STACK, lambda path: {**self.read(path), "total_count": 150}
                if path.startswith(segment) else self.read(path)))


if __name__ == "__main__":
    unittest.main()
