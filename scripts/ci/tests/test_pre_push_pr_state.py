"""Exercise the push hook with recorded GraphQL-shaped pages and real jq."""

import json
import os
from pathlib import Path
import shutil
import subprocess
import sys
import tempfile
import unittest


HOOK = Path(__file__).resolve().parents[3] / ".githooks/pre-push"

GH_FIXTURE = r"""
import json
import os
from pathlib import Path
import subprocess
import sys

fixture = Path(os.environ["PR_PAGE_FIXTURE"])
calls_path = fixture / "calls"
args = sys.argv[1:]
fields = dict(args[index + 1].split("=", 1)
              for index, arg in enumerate(args) if arg == "-f")
calls = json.loads(calls_path.read_text())
calls.append({k: v for k, v in fields.items() if k[0] in "hc"})
calls_path.write_text(json.dumps(calls))
pages = json.loads((fixture / "pages").read_text())
repository = pages[len(calls) - 1]
if repository is None:
    raise SystemExit(1)
data = {"data": {"repository": repository}}
raise SystemExit(subprocess.run(
    ["jq", "-r", args[args.index("--jq") + 1]],
    input=json.dumps(data), text=True,
).returncode)
"""


def page(*rows, cursor=None, more=False):
    return {
        "totalCount": len(rows) + int(more),
        "pageInfo": {"hasNextPage": more, "endCursor": cursor},
        "nodes": list(rows),
    }


def pr(number, state, *, fork=False):
    return {"number": number, "state": state, "isCrossRepository": fork}


@unittest.skipUnless(shutil.which("jq"), "jq is required to exercise the GraphQL projection")
class PrePushPullRequestTest(unittest.TestCase):
    def setUp(self):
        tmp = tempfile.TemporaryDirectory(prefix="masc-push-pages-")
        self.addCleanup(tmp.cleanup)
        self.root = Path(tmp.name)
        self.env = {
            **os.environ,
            "PATH": f"{self.root}{os.pathsep}{os.environ['PATH']}",
            "PR_PAGE_FIXTURE": str(self.root),
        }
        fake_gh = self.root / "gh"
        fake_gh.write_text(f"#!{sys.executable}\n{GH_FIXTURE}")
        fake_gh.chmod(0o755)
        self.git("init", "--quiet", "-b", "main")
        self.git(
            "-c", "user.name=Test", "-c", "user.email=test@example.com",
            "-c", "core.hooksPath=/dev/null", "-c", "commit.gpgsign=false",
            "commit", "--quiet", "--allow-empty", "-m", "test",
        )
        self.head = self.git("rev-parse", "HEAD")

    def git(self, *args):
        return subprocess.check_output(
            ["git", *args], cwd=self.root, text=True, env=self.env,
        ).strip()

    def push_hook(self, pages, *branches):
        (self.root / "calls").write_text("[]")
        (self.root / "pages").write_text(json.dumps(pages))
        updates = "".join(
            f"refs/heads/{branch} {self.head} refs/heads/{branch} {'0' * 40}\n"
            for branch in branches
        )
        result = subprocess.run(
            ["bash", str(HOOK), "origin", "https://github.com/owner/repository"],
            input=updates, cwd=self.root, text=True, env=self.env,
            capture_output=True, timeout=5,
        )
        return result, json.loads((self.root / "calls").read_text())

    def test_open_pull_on_a_partial_page_settles_the_branch(self):
        forks = [pr(number, "CLOSED", fork=True) for number in range(2, 101)]
        result, calls = self.push_hook(
            [{"b0": page(pr(1, "OPEN"), *forks, more=True, cursor="cursor1")}], "feature",
        )
        self.assertEqual(result.returncode, 0, result.stderr)
        self.assertEqual(calls, [{"h0": "feature"}])

    def test_follows_only_unsettled_branches(self):
        result, calls = self.push_hook([
            {"b0": page(pr(1, "OPEN"), more=True, cursor="unused"),
             "b1": page(pr(2, "OPEN", fork=True), more=True, cursor="cursor1"),
             "b2": page()},
            {"b1": page(pr(3, "CLOSED"), more=True, cursor="cursor2")},
            {"b1": page(pr(4, "OPEN"), cursor="cursor3")},
        ], "open", "later", "fresh")
        self.assertEqual(result.returncode, 0, result.stderr)
        self.assertEqual(calls, [
            {"h0": "open", "h1": "later", "h2": "fresh"},
            {"h1": "later", "c1": "cursor1"},
            {"h1": "later", "c1": "cursor2"},
        ])

    def test_ended_pull_is_retained_until_the_last_page(self):
        result, calls = self.push_hook([
            {"b0": page(pr(1, "MERGED"), more=True, cursor="cursor1"),
             "b1": page(pr(2, "MERGED", fork=True), more=True, cursor="cursor2")},
            {"b0": page(pr(7, "OPEN", fork=True)), "b1": page()},
        ], "ended", "fork-only")
        self.assertEqual(result.returncode, 1)
        self.assertIn("#1 MERGED", result.stderr)
        self.assertNotIn("fork-only", result.stderr)
        self.assertEqual(len(calls), 2)

    def test_unread_pages_cannot_prove_the_absence_of_a_pull(self):
        cases = [
            ([{"b0": page(pr(1, "OPEN", fork=True), more=True)}], 1, "no advancing cursor"),
            ([{"b0": page(more=True, cursor="c")}, {"b0": page(more=True, cursor="c")}],
             2, "no advancing cursor"),
            ([{"b0": page(more=True, cursor="c")}, None], 2, "gh api graphql failed"),
        ]
        for pages, attempts, message in cases:
            with self.subTest(message=message, attempts=attempts):
                result, calls = self.push_hook(pages, "feature")
                self.assertEqual(result.returncode, 1)
                self.assertIn(message, result.stderr)
                self.assertEqual(len(calls), attempts)


if __name__ == "__main__":
    unittest.main()
