"""Which commit a pull request is compiled on when a saved main build was restored."""

import os
from pathlib import Path
import subprocess
import sys
import tempfile
import unittest

SCRIPT = Path(__file__).resolve().parents[1] / "pr_on_saved_main.py"
# The hooks and settings of whoever runs this are not part of the question.
ENV = {**os.environ, "GIT_CONFIG_GLOBAL": os.devnull, "GIT_CONFIG_NOSYSTEM": "1"}


def git(where, *args):
    return subprocess.run(["git", "-c", "user.name=t", "-c", "user.email=t@localhost", *args],
                          cwd=where, env=ENV, check=True, capture_output=True, text=True).stdout.strip()


class OnSavedMainTests(unittest.TestCase):
    def setUp(self):
        self.root = Path(self.enterContext(tempfile.TemporaryDirectory()))
        self.origin = self.root / "origin"
        self.origin.mkdir()
        git(self.origin, "init", "-q", "-b", "main")
        # GitHub answers a filtered fetch and a fetch of a commit by its name.
        git(self.origin, "config", "uploadpack.allowFilter", "true")
        git(self.origin, "config", "uploadpack.allowAnySHA1InWant", "true")
        self.start = self.commit("main", "shared.ml", "let shared = 1\n")

    def commit(self, branch, name, text):
        if git(self.origin, "branch", "--show-current") != branch:
            git(self.origin, "checkout", "-q", branch)
        (self.origin / name).write_text(text)
        git(self.origin, "add", name)
        git(self.origin, "commit", "-q", "-m", name)
        return git(self.origin, "rev-parse", "HEAD")

    def pull_request(self, name, text):
        """A branch off main, and the commit GitHub makes to test it."""
        git(self.origin, "checkout", "-q", "-b", "topic", "main")
        self.commit("topic", name, text)
        return self.github_merge("main", "topic")

    def github_merge(self, base, head):
        git(self.origin, "checkout", "-q", "--detach", base)
        git(self.origin, "merge", "-q", "--no-ff", "-m", "GitHub's merge commit", head)
        return git(self.origin, "rev-parse", "HEAD")

    def checked(self, merge, key):
        """The commit and the files a job compiles after the script ran."""
        checkout = self.root / "checkout"
        checkout.mkdir()
        git(checkout, "init", "-q")
        git(checkout, "remote", "add", "origin", self.origin.as_uri())
        git(checkout, "fetch", "-q", "--depth=1", "origin", merge)
        git(checkout, "checkout", "-q", "--detach", merge)
        said = subprocess.run([sys.executable, "-I", str(SCRIPT), "--saved-key", key],
                              cwd=checkout, env=ENV, check=True, capture_output=True, text=True).stdout
        self.assertEqual(git(checkout, "status", "--short"), "", said)
        files = {path.name: path.read_text() for path in checkout.glob("*.ml")}
        return git(checkout, "rev-parse", "HEAD"), files, checkout

    def test_a_newer_saved_main_leaves_only_the_pull_requests_change_to_compile(self):
        merge = self.pull_request("topic.ml", "let topic = 1\n")
        self.commit("main", "a.ml", "let a = 1\n")
        saved = self.commit("main", "b.ml", "let b = 1\n")
        head, files, checkout = self.checked(merge, f"main-dune-v2-ubuntu24-1.2-{saved}")
        self.assertNotEqual(head, merge)
        self.assertEqual(set(files), {"shared.ml", "topic.ml", "a.ml", "b.ml"})
        self.assertEqual(git(checkout, "diff", "--name-only", saved, "HEAD"), "topic.ml")

    def test_an_older_saved_main_does_not_take_main_commits_out_of_the_check(self):
        self.commit("main", "a.ml", "let a = 1\n")
        merge = self.pull_request("topic.ml", "let topic = 1\n")
        head, files, _ = self.checked(merge, f"main-dune-v2-ubuntu24-1.2-{self.start}")
        self.assertEqual(head, merge)
        self.assertEqual(set(files), {"shared.ml", "topic.ml", "a.ml"})

    def test_an_upper_stack_layer_keeps_the_layers_below_it(self):
        self.pull_request("lower.ml", "let lower = 1\n")
        git(self.origin, "checkout", "-q", "-b", "upper", "topic")
        self.commit("upper", "upper.ml", "let upper = 1\n")
        merge = self.github_merge("topic", "upper")
        saved = self.commit("main", "a.ml", "let a = 1\n")
        _, files, checkout = self.checked(merge, f"main-dune-v2-ubuntu24-1.2-{saved}")
        self.assertEqual(set(files), {"shared.ml", "lower.ml", "upper.ml", "a.ml"})
        self.assertEqual(git(checkout, "diff", "--name-only", saved, "HEAD"), "lower.ml\nupper.ml")

    def test_a_pull_request_that_conflicts_with_the_saved_main_is_checked_as_github_merged_it(self):
        merge = self.pull_request("shared.ml", "let shared = 2\n")
        saved = self.commit("main", "shared.ml", "let shared = 3\n")
        head, files, _ = self.checked(merge, f"main-dune-v2-ubuntu24-1.2-{saved}")
        self.assertEqual(head, merge)
        self.assertEqual(files, {"shared.ml": "let shared = 2\n"})

    def test_a_saved_commit_the_remote_does_not_have_changes_nothing(self):
        merge = self.pull_request("topic.ml", "let topic = 1\n")
        head, _, _ = self.checked(merge, f"main-dune-v2-ubuntu24-1.2-{'0' * 39}1")
        self.assertEqual(head, merge)

    def test_no_restored_cache_changes_nothing(self):
        merge = self.pull_request("topic.ml", "let topic = 1\n")
        head, _, _ = self.checked(merge, "")
        self.assertEqual(head, merge)


if __name__ == "__main__":
    unittest.main()
