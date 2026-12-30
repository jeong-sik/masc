"""Run pr_on_built_main.py in a shallow clone, as the type-check job does."""

import os
from pathlib import Path
import subprocess
import sys
import tempfile
import unittest

SCRIPT = Path(__file__).resolve().parents[1] / "pr_on_built_main.py"
ACTION = ".github/actions/install-ocaml-deps/action.yml"
LINES = "".join(f"line {n}\n" for n in range(20))


class OnBuiltMain(unittest.TestCase):
    def setUp(self) -> None:
        folder = tempfile.TemporaryDirectory()
        self.addCleanup(folder.cleanup)
        self.root = Path(folder.name)
        self.origin = self.root / "origin"
        self.origin.mkdir()
        self.env = {
            "PATH": os.environ["PATH"], "HOME": str(self.root), "GIT_CONFIG_NOSYSTEM": "1",
            "GIT_AUTHOR_NAME": "a", "GIT_AUTHOR_EMAIL": "a@localhost",
            "GIT_COMMITTER_NAME": "a", "GIT_COMMITTER_EMAIL": "a@localhost",
        }
        self.git("init", "--quiet", "--initial-branch=main")
        self.git("config", "uploadpack.allowAnySHA1InWant", "true")
        self.base = self.commit("lib/shared.ml", LINES)

    def git(self, *command: str, at: Path | None = None) -> str:
        return subprocess.run(["git", *command], cwd=at or self.origin, env=self.env,
                              capture_output=True, text=True, check=True).stdout.strip()

    def commit(self, path: str, text: str) -> str:
        target = self.origin / path
        target.parent.mkdir(parents=True, exist_ok=True)
        target.write_text(text)
        self.git("add", path)
        self.git("commit", "--quiet", "-m", path)
        return self.git("rev-parse", "HEAD")

    def branch(self, at: str, path: str, text: str) -> None:
        self.git("checkout", "--quiet", "-b", "feature", at)
        self.commit(path, text)
        self.git("checkout", "--quiet", "main")

    def check(self, built: str | None, *, github: bool = True) -> Path:
        """The checkout after the script ran on GitHub's merge of `feature`."""
        self.git("checkout", "--quiet", "--detach", "main")
        self.git("merge", "--quiet", "--no-ff", "-m", "merge", "feature")
        self.merge = self.git("rev-parse", "HEAD")
        self.git("update-ref", "refs/pull/1/merge", self.merge)
        clone = self.root / "clone"
        clone.mkdir()
        self.git("init", "--quiet", at=clone)
        self.git("remote", "add", "origin", f"file://{self.origin}", at=clone)
        self.git("fetch", "--quiet", "--depth=1", "origin", self.merge, at=clone)
        self.git("checkout", "--quiet", "--detach", self.merge, at=clone)
        # Answers the one question the script asks GitHub.
        client = self.root / "bin/gh"
        client.parent.mkdir()
        client.write_text(f"""#!/bin/sh
{"" if github else "echo 'HTTP 502' >&2; exit 1"}
range="${{2##*/compare/}}"; range="${{range%%\\?*}}"
git -C '{self.origin}' merge-base "${{range%%...*}}" "${{range##*...}}"
""")
        client.chmod(0o755)
        output = self.root / "output"
        subprocess.run(
            [sys.executable, SCRIPT, "--repo", "owner/project", "--merge", self.merge,
             "--cache-key", f"main-dune-v2-ubuntu24-20261129.29.1-{built}" if built else ""],
            cwd=clone, check=True, capture_output=True,
            env={**self.env, "PATH": f"{client.parent}:{self.env['PATH']}", "GITHUB_OUTPUT": str(output)},
        )
        self.assertEqual(output.read_text(), f"commit={self.git('rev-parse', 'HEAD', at=clone)}\n")
        self.assertEqual(self.git("status", "--porcelain", at=clone), "")
        return clone

    def assert_stayed(self, clone: Path) -> None:
        self.assertEqual(self.git("rev-parse", "HEAD", at=clone), self.merge)

    def test_main_changes_newer_than_the_saved_build_are_left_out(self) -> None:
        built = self.commit("lib/built.ml", "built\n")
        self.commit("lib/newer.ml", "newer\n")
        self.branch(self.base, "lib/shared.ml", LINES.replace("line 3\n", "mine\n"))
        clone = self.check(built)
        self.assertIn("mine\n", (clone / "lib/shared.ml").read_text())
        self.assertTrue((clone / "lib/built.ml").exists())
        self.assertFalse((clone / "lib/newer.ml").exists())

    def test_a_branch_keeps_the_newer_main_commits_it_holds(self) -> None:
        built = self.commit("lib/built.ml", "built\n")
        held = self.commit("lib/held.ml", "held\n")
        self.commit("lib/newer.ml", "newer\n")
        self.branch(held, "lib/mine.ml", "mine\n")
        clone = self.check(built)
        self.assertEqual(self.git("rev-parse", "HEAD^{tree}", at=clone), self.git("rev-parse", "feature^{tree}"))
        self.assertTrue((clone / "lib/held.ml").exists())

    def test_a_branch_that_conflicts_with_the_saved_build_stays_on_the_merge(self) -> None:
        # Main took the line back, so only the older main commit conflicts.
        built = self.commit("lib/shared.ml", LINES.replace("line 3\n", "theirs\n"))
        self.commit("lib/shared.ml", LINES)
        self.branch(self.base, "lib/shared.ml", LINES.replace("line 3\n", "mine\n"))
        self.assert_stayed(self.check(built))

    def test_a_job_that_main_changed_since_stays_on_the_merge(self) -> None:
        self.commit(ACTION, "one\n")
        built = self.git("rev-parse", "HEAD")
        self.commit(ACTION, "two\n")
        self.branch(self.base, "lib/mine.ml", "mine\n")
        self.assert_stayed(self.check(built))

    def test_without_an_answer_from_github_it_stays_on_the_merge(self) -> None:
        built = self.commit("lib/built.ml", "built\n")
        self.branch(self.base, "lib/mine.ml", "mine\n")
        self.assert_stayed(self.check(built, github=False))

    def test_without_a_restored_cache_it_stays_on_the_merge(self) -> None:
        self.commit("lib/newer.ml", "newer\n")
        self.branch(self.base, "lib/mine.ml", "mine\n")
        self.assert_stayed(self.check(None))


if __name__ == "__main__":
    unittest.main()
