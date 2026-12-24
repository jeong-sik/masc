"""Which run of one merge commit runs the pull request's OCaml suites."""

import json
from pathlib import Path
import subprocess
import sys
import unittest

SCRIPT = Path(__file__).resolve().parents[1] / "pr_first_run.py"
MERGE = "a" * 40
OTHER_MERGE = "b" * 40


def run(number, status="in_progress", conclusion=None, merge=MERGE):
    return {
        "run_number": number,
        "status": status,
        "conclusion": conclusion,
        "html_url": f"https://example.test/runs/{number}",
        "referenced_workflows": [{"path": "test.yml", "sha": merge}] if merge else [],
    }


def answer(runs, run_number):
    done = subprocess.run(
        [sys.executable, "-I", str(SCRIPT), "--merge", MERGE, "--run-number", str(run_number)],
        input=json.dumps({"workflow_runs": runs}), capture_output=True, text=True, check=True)
    return done.stdout.strip()


class FirstRunTests(unittest.TestCase):
    def test_the_second_run_leaves_the_tests_to_the_first(self):
        for first in (run(7, "queued"), run(7, "in_progress"), run(7, "completed", "success")):
            with self.subTest(status=first["status"]):
                self.assertEqual(answer([run(8), first], 8), first["html_url"])

    def test_the_first_run_tests_whatever_came_after_it(self):
        self.assertEqual(answer([run(8, "completed", "success"), run(7)], 7), "")

    def test_a_first_run_that_ended_without_success_leaves_nothing_to_rely_on(self):
        for conclusion in ("failure", "cancelled", "timed_out", "startup_failure"):
            with self.subTest(conclusion=conclusion):
                self.assertEqual(answer([run(8), run(7, "completed", conclusion)], 8), "")

    def test_a_run_of_another_merge_commit_is_another_test(self):
        self.assertEqual(answer([run(8), run(7, merge=OTHER_MERGE)], 8), "")

    def test_a_run_that_names_no_merge_commit_is_not_relied_on(self):
        self.assertEqual(answer([run(8), run(7, merge=None)], 8), "")

    def test_a_skipping_second_run_does_not_stand_in_for_a_cancelled_first(self):
        runs = [run(9), run(8, "completed", "success"), run(7, "completed", "cancelled")]
        self.assertEqual(answer(runs, 9), "")


if __name__ == "__main__":
    unittest.main()
