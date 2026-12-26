"""Which run of one merge commit runs the pull request's OCaml suites."""

from contextlib import redirect_stdout
from io import StringIO
import json
from pathlib import Path
import runpy
import sys
import unittest
from unittest.mock import patch

SCRIPT = Path(__file__).resolve().parents[1] / "pr_first_run.py"
MERGE = "a" * 40
OTHER_MERGE = "b" * 40
SINCE = "c" * 40
REPO = "owner/repository"


def run(number: int, status: str = "in_progress", conclusion: str | None = None,
        merge: str | None = MERGE, workflow: str = "test.yml") -> dict[str, object]:
    return {
        "id": 100 + number,
        "run_number": number,
        "status": status,
        "conclusion": conclusion,
        "html_url": f"https://example.test/runs/{number}",
        "referenced_workflows": [
            {"path": f"{REPO}/.github/workflows/{workflow}@{merge}", "sha": merge}
        ] if merge else [],
    }


def job(status: str = "completed", conclusion: str | None = "success",
        since: str = SINCE) -> dict[str, object]:
    return {"name": f"targeted-ocaml {since} / test suite", "status": status, "conclusion": conclusion}


def answer(runs: list[dict[str, object]], run_number: int,
           jobs: list[dict[str, object]] | None = None, *, incomplete: bool = False) -> str:
    args = [str(SCRIPT), "--merge", MERGE, "--run-number", str(run_number),
            "--repo", REPO, "--since", SINCE]
    records = [job()] if jobs is None else jobs
    response = json.dumps({"jobs": records, "total_count": len(records) + int(incomplete)})
    output = StringIO()
    with (patch.object(sys, "argv", args), patch.object(sys, "stdin", StringIO(json.dumps({"workflow_runs": runs}))),
          patch("subprocess.check_output", return_value=response) as read, redirect_stdout(output)):
        runpy.run_path(str(SCRIPT), run_name="__main__")
    if read.called:
        read.assert_called_once_with(
            ["gh", "api", f"repos/{REPO}/actions/runs/107/jobs?filter=latest&per_page=100"], text=True)
    return output.getvalue().strip()


class FirstRunTests(unittest.TestCase):
    def test_requires_an_actual_job_with_the_same_stack_base(self) -> None:
        for jobs in ([], [job(since=OTHER_MERGE)], [job(conclusion="skipped")],
                     [job(conclusion="failure")], [job(conclusion="cancelled")]):
            with self.subTest(jobs=jobs):
                self.assertEqual(answer([run(7)], 8, jobs), "")
        self.assertEqual(answer([run(7)], 8, [job()], incomplete=True), "")
        self.assertEqual(answer([run(7, workflow="pr-python-bin-free.yml")], 8), "")
        for status in ("queued", "in_progress"):
            self.assertEqual(answer([run(7)], 8, [job(status, None)]), run(7)["html_url"])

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
