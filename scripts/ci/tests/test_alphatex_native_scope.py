# pyright: strict
"""Exercise the Swift probe decision on actual two-parent checkouts."""

import os
from pathlib import Path
import subprocess
import sys
import tempfile
import unittest


SCRIPT = Path(__file__).resolve().parents[1] / "alphatex_native_scope.py"
WEB = "tools/alphatex/studio-web/editor.mjs"
NATIVE = "tools/alphatex/native/test-clock.mjs"


class SwiftScope(unittest.TestCase):
    def setUp(self) -> None:
        tmp = tempfile.TemporaryDirectory()
        self.addCleanup(tmp.cleanup)
        self.repo = Path(tmp.name) / "repo"
        self.repo.mkdir()
        self.git("init", "-q", "-b", "main")
        self.git("config", "user.name", "CI")
        self.git("config", "user.email", "ci@example.invalid")
        self.write(NATIVE)
        self.git("commit", "-qm", "base")
        self.base = self.git("rev-parse", "HEAD")

    def git(self, *args: str) -> str:
        return subprocess.check_output(
            ["git", "-c", "commit.gpgSign=false", *args], cwd=self.repo, text=True
        ).strip()

    def write(self, path: str) -> None:
        target = self.repo / path
        target.parent.mkdir(parents=True, exist_ok=True)
        target.write_text("content\n")
        self.git("add", "--", path)

    def merge(self) -> dict[str, str]:
        tree = self.git("write-tree")
        head = self.git("commit-tree", tree, "-p", self.base, "-m", "feature")
        merge = self.git("commit-tree", tree, "-p", self.base, "-p", head, "-m", "merge")
        self.git("update-ref", "HEAD", merge)
        return dict(GITHUB_EVENT_NAME="pull_request", GITHUB_BASE_REF="main",
                    GITHUB_HEAD_REF="web", GITHUB_SHA=merge, BASE_SHA=self.base,
                    HEAD_SHA=head, STACK_JSON="null")

    def decision(self, repo: Path, event: dict[str, str]) -> str:
        return subprocess.check_output(
            [sys.executable, str(SCRIPT)], cwd=repo, env={**os.environ, **event}, text=True
        ).strip()

    def test_studio_and_dashboard_on_the_two_commit_checkout(self) -> None:
        for path in (WEB, "tools/alphatex/studio-web/a\nb.css",
                     "dashboard/src/editor.ts", "dashboard/e2e/editor.mjs",
                     "docs/guide.md", "knowledge/research/ui.md", "changelog.d/1.md"):
            self.write(path)
        event = self.merge()
        shallow = self.repo.parent / "checkout"
        self.git("clone", "-q", "--depth=2", self.repo.as_uri(), str(shallow))
        self.assertEqual(self.decision(shallow, event), "web_only=true")

    def test_keep_native_for_mixed_or_unknown_changes(self) -> None:
        self.write(WEB)
        for path in ("tools/alphatex/native/Clock.swift", "tools/alphatex/helper.mjs",
                     "tools/alphatex/test/helpers/input.mjs", "tools/alphatex/pnpm-lock.yaml",
                     "tools/alphatex/studio-web/package.json", ".github/workflows/alphatex-native.yml",
                     "scripts/ci/alphatex_native_scope.py", "unclassified"):
            with self.subTest(path=path):
                self.write(path)
                self.assertEqual(self.decision(self.repo, self.merge()), "web_only=false")
                self.git("read-tree", self.base)
                self.git("add", "--", WEB)

    def test_a_move_from_native_keeps_both_sides_of_the_diff(self) -> None:
        (self.repo / WEB).parent.mkdir(parents=True)
        self.git("mv", NATIVE, WEB)
        self.assertEqual(self.decision(self.repo, self.merge()), "web_only=false")

    def test_docs_alone_are_not_browser_evidence(self) -> None:
        self.write("docs/guide.md")
        self.assertEqual(self.decision(self.repo, self.merge()), "web_only=false")

    def test_failed_git_queries_leave_both_suites_enabled(self) -> None:
        self.write(WEB)
        event = self.merge()
        self.assertEqual(self.decision(self.repo, event), "web_only=true")

        # Leave the merge and its two parents readable but take the old tree
        # offline. The source files in the checkout are still available.
        tree = self.git("rev-parse", "HEAD^1^{tree}")
        obj = self.repo / ".git" / "objects" / tree[:2] / tree[2:]
        obj.rename(obj.with_suffix(".offline"))
        self.assertEqual(self.git("rev-list", "-1", "--parents", "HEAD").split(),
                         [event["GITHUB_SHA"], self.base, event["HEAD_SHA"]])
        for repo, command in ((self.repo, "diff"), (self.repo.parent, "rev-list")):
            with self.subTest(command=command):
                result = subprocess.run(
                    [sys.executable, str(SCRIPT)], cwd=repo, check=True,
                    env={**os.environ, **event, "GIT_CEILING_DIRECTORIES": str(self.repo.parent.parent)},
                    capture_output=True, text=True,
                )
                self.assertEqual(result.stdout.strip(), "web_only=false")
                self.assertIn(f"::warning::git {command} failed", result.stderr)

    def test_keep_native_without_a_matching_ordinary_pull_request(self) -> None:
        self.write(WEB)
        event = self.merge()
        for key, value in (("GITHUB_EVENT_NAME", "workflow_dispatch"),
                           ("GITHUB_BASE_REF", "feature"), ("GITHUB_HEAD_REF", "release/v1"),
                           ("STACK_JSON", '{"number": 12}'), ("STACK_JSON", "unknown"),
                           ("BASE_SHA", event["HEAD_SHA"]), ("HEAD_SHA", self.base),
                           ("GITHUB_SHA", self.base)):
            with self.subTest(key=key):
                self.assertEqual(self.decision(self.repo, {**event, key: value}), "web_only=false")
        shallow = self.repo.parent / "shallow"
        self.git("clone", "-q", "--depth=1", self.repo.as_uri(), str(shallow))
        self.assertEqual(self.decision(shallow, event), "web_only=false")


if __name__ == "__main__":
    unittest.main()
