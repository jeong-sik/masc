"""Exercise the PR workflow's checkout and branch cleanup commands."""

from collections.abc import Mapping
import json
import os
from pathlib import Path
import subprocess
import tempfile
import textwrap
import unittest


WORKFLOW = Path(__file__).resolve().parents[3] / ".github/workflows/pr-type-check.yml"


class CleanupTests(unittest.TestCase):
    preview = "Check for unfinished runs on a lower layer"
    write = "Stop the runs of this pull request's older heads"
    current: Mapping[str, object] = {
        "id": 20, "run_number": 12, "head_sha": "a" * 40, "status": "in_progress",
        "head_repository": {"full_name": "owner/project"},
    }

    def execute(self, step: str, *runs: Mapping[str, object], more: int = 0,
                failure: bool = False) -> tuple[str, str]:
        block = WORKFLOW.read_text().split(f"      - name: {step}\n", 1)[1]
        command = textwrap.dedent(block.split("        run: |\n", 1)[1].split("\n\n", 1)[0])
        # No token or network. Capture the actual cancellation requests.
        client = """
gh() {
  if [[ "$3" = GET ]]; then
    printf '%s' "$PAGE"
    return "$GET_STATUS"
  fi
  if [[ "$4" = POST ]]; then
    printf '%s\\n' "$5" >> "$POSTS"
    return 0
  fi
  exit 2
}
"""
        with tempfile.TemporaryDirectory() as tmp:
            output, posts = Path(tmp, "output"), Path(tmp, "posts")
            output.touch()
            posts.touch()
            env = {
                "PATH": os.environ["PATH"], "GITHUB_REPOSITORY": "owner/project",
                "HEAD_REF": "feature/lower", "HEAD_SHA": "a" * 40,
                "GITHUB_RUN_ID": "20", "GITHUB_RUN_NUMBER": "12", "GITHUB_OUTPUT": str(output),
                "POSTS": str(posts), "GET_STATUS": "1" if failure else "0",
                "PAGE": json.dumps({"workflow_runs": runs, "total_count": len(runs) + more}),
            }
            result = subprocess.run(["bash", "-c", client + command], env=env, capture_output=True, text=True)
            self.assertEqual(result.returncode, int(failure), result.stderr)
            return output.read_text().strip(), posts.read_text().strip()

    def test_duplicate_heads_and_finished_history_need_no_runner(self) -> None:
        peer = {**self.current, "id": 19, "run_number": 11, "status": "queued"}
        done = {**peer, "id": 18, "head_sha": "b" * 40, "status": "completed"}
        self.assertEqual(self.execute(self.preview, self.current, peer, done), ("idle=true", ""))

    def test_incomplete_or_failed_listing_cannot_suppress_cleanup(self) -> None:
        self.assertEqual(self.execute(self.preview, self.current, more=1), ("idle=false", ""))
        self.assertEqual(self.execute(self.preview, {**self.current, "id": 19}), ("idle=false", ""))
        self.assertEqual(self.execute(self.preview, self.current, failure=True), ("", ""))

    def test_only_the_fresh_write_lookup_selects_runs_to_stop(self) -> None:
        old = {**self.current, "id": 18, "run_number": 10, "head_sha": "b" * 40}
        self.assertEqual(self.execute(self.preview, self.current, old), ("idle=false", ""))
        # The old run finished between lookups. Only the other pending
        # older head is ours to stop, never a newer one, a fork or a peer.
        now = (
            self.current, {**old, "status": "completed"}, {**old, "id": 17, "status": "queued"},
            {**old, "id": 19, "head_sha": "a" * 40}, {**old, "id": 21, "run_number": 13},
            {**old, "id": 16, "head_repository": {"full_name": "another/project"}},
        )
        self.assertEqual(self.execute(self.write, *now), ("", "repos/owner/project/actions/runs/17/cancel"))
        self.assertEqual(self.execute(self.write, *now, failure=True), ("", ""))


class TypeCheckTargetTests(unittest.TestCase):
    def test_a_restored_main_checkout_cannot_supply_a_release_only_check(self) -> None:
        step = WORKFLOW.read_text().split(
            "      - name: Type-check the tree (dune build @check)\n        run: |\n", 1
        )[1]
        command = textwrap.dedent(step.split("\n      - ", 1)[0]).rstrip()
        # Model a release merge that lacks an API available in cached main.
        # The compiler stand-in fails on release and passes on main, so
        # checking the wrong checkout would otherwise give a false green.
        runner = """
git() { printf '%s\\n' "$CHECKOUT_SHA"; }
opam() {
  echo "compiler invoked on $CHECKOUT_SHA"
  [ "$CHECKOUT_SHA" = "$CACHED_MAIN_SHA" ]
}
"""
        for checkout in ("release-merge", "cached-main"):
            with self.subTest(checkout=checkout):
                result = subprocess.run(
                    ["sh", "-c", runner + command],
                    env={**os.environ, "GITHUB_SHA": "release-merge",
                         "CHECKOUT_SHA": checkout, "CACHED_MAIN_SHA": "cached-main"},
                    capture_output=True, text=True, check=False,
                )
                self.assertNotEqual(result.returncode, 0)
                if checkout == "release-merge":
                    self.assertIn("compiler invoked on release-merge", result.stdout)
                else:
                    self.assertIn("Expected to type-check release-merge", result.stdout)
                    self.assertNotIn("compiler invoked", result.stdout)


if __name__ == "__main__":
    unittest.main()
