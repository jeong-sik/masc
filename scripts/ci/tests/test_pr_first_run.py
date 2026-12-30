"""Which run of a PR merge commit does the work for each check."""

from collections.abc import Mapping
from contextlib import redirect_stdout
import hashlib
from io import StringIO
import json
from pathlib import Path
import runpy
import sys
import tempfile
import unittest
from unittest.mock import patch

SCRIPT = Path(__file__).resolve().parents[1] / "pr_first_run.py"
MERGE = "a" * 40
OTHER_MERGE = "b" * 40
SINCE = "c" * 40
REPO = "owner/repository"
REF = "refs/pull/42/merge"


def run(number: int, status: str = "in_progress", conclusion: str | None = None,
        merge: str | None = MERGE, workflow: str = "test.yml", *,
        attempt: int = 1, ref: str = REF) -> dict[str, object]:
    return {
        "id": 100 + number,
        "run_number": number,
        "run_attempt": attempt,
        "status": status,
        "conclusion": conclusion,
        "html_url": f"https://example.test/runs/{number}",
        "referenced_workflows": [
            {"path": f"{REPO}/.github/workflows/{workflow}@{merge}", "sha": merge, "ref": ref}
        ] if merge else [],
    }


def job(status: str = "completed", conclusion: str | None = "success",
        since: str = SINCE, *, name: str | None = None, attempt: int = 1) -> dict[str, object]:
    return {"name": name or f"targeted-ocaml {since} / test suite",
            "run_attempt": attempt, "status": status, "conclusion": conclusion}


def selected(conclusion: str = "success") -> dict[str, object]:
    lookup = {"name": "Check for duplicate optional tests", "status": "completed", "conclusion": conclusion}
    return {**job(name="changes"), "steps": [lookup]}


def coverage(runs: list[dict[str, object]], run_number: int, jobs: list[dict[str, object]],
             *, incomplete: bool = False, more_runs: bool = False, peer: int = 7,
             selections: list[dict[str, object]] | None = None) -> dict[str, str | None]:
    args = [str(SCRIPT), "--merge", MERGE, "--run-number", str(run_number),
            "--repo", REPO, "--ref", REF, "--since", SINCE]
    page = json.dumps({"workflow_runs": runs, "total_count": len(runs) + int(more_runs)})
    changes = [selected()] if selections is None else selections
    records = changes + jobs
    response = json.dumps({"jobs": records, "total_count": len(records) + int(incomplete)})
    output = StringIO()
    with (patch.object(sys, "argv", args), patch.object(sys, "stdin", StringIO(page)),
          patch("subprocess.check_output", return_value=response) as read, redirect_stdout(output)):
        runpy.run_path(str(SCRIPT), run_name="__main__")
    if read.called:
        read.assert_called_once_with(
            ["gh", "api", f"repos/{REPO}/actions/runs/{100 + peer}/jobs?filter=latest&per_page=100"], text=True)
    return json.loads(output.getvalue())


def answer(runs: list[dict[str, object]], run_number: int,
           jobs: list[dict[str, object]] | None = None, *, incomplete: bool = False) -> str:
    result = coverage(runs, run_number, [job()] if jobs is None else jobs, incomplete=incomplete)
    return result["ocaml"] or ""


def expected(**shared: object) -> dict[str, object]:
    return {"ocaml": None, "dashboard": None, "alphatex": None, "design_engine": None,
            "binary_free": None, **shared}


class FirstRunTests(unittest.TestCase):
    def test_binary_free_needs_a_real_python_job_on_the_same_checkout_and_base(self) -> None:
        marker = job(name=f"targeted-ocaml {SINCE}", conclusion="skipped")
        name = "binary-free / python assertions without a built binary"
        for state in ("queued", "in_progress", "completed"):
            python = job(state, "success" if state == "completed" else None, name=name)
            for current, peer in ((7, 8), (8, 7)):
                with self.subTest(state=state, current=current):
                    actual = coverage([run(7), run(8)], current, [marker, python], peer=peer)
                    self.assertEqual(actual, expected(binary_free=run(peer)["html_url"]))

        done = job(name=name)
        for rows in ([marker], [done], [job(since=OTHER_MERGE), done], [marker, done, done],
                     [marker, job(name=name, attempt=2)], [marker, job(name="binary-free", conclusion="skipped")],
                     [marker, job(name=name, conclusion="skipped")], [marker, job(name=name, conclusion="failure")],
                     [marker, job(name=name, conclusion="cancelled")]):
            with self.subTest(rows=rows):
                self.assertIsNone(coverage([run(7)], 8, rows)["binary_free"])
        for peer_run in (run(7, merge=OTHER_MERGE), run(7, ref="refs/pull/43/merge"), run(7, attempt=2)):
            self.assertIsNone(coverage([peer_run], 8, [marker, done])["binary_free"])
        self.assertIsNone(coverage([run(7)], 8, [marker, done], incomplete=True)["binary_free"])
        pending = [job("in_progress", None, name="changes")]
        self.assertIsNone(coverage([run(7)], 8, [marker, done], selections=pending)["binary_free"])

    def test_only_the_jobs_of_both_systems_can_cover_the_alphatex_tests(self) -> None:
        caller = job(name=f"targeted-ocaml {SINCE}", conclusion="skipped")
        name = "alphatex-native / Compile and run the alphatex native harnesses"
        linux = job(name="alphatex-native / Run the alphatex harnesses on Linux")
        # A change that builds no native program skips the Linux job.
        without_native = job(name=linux["name"], conclusion="skipped")
        for state in ("queued", "in_progress", "completed"):
            with self.subTest(state=state):
                native = job(state, "success" if state == "completed" else None, name=name)
                for other in (linux, without_native):
                    result = coverage([run(8), run(7)], 7, [caller, native, other], peer=8)
                    self.assertEqual(result, expected(alphatex=run(8)["html_url"]))

        full = job(name=name)
        for jobs in ([caller, job(name="alphatex-native", conclusion="skipped")],
                     [caller, without_native, job(name=name, conclusion="failure")],
                     [caller, linux, full, full], [job(since=OTHER_MERGE), linux, full],
                     [caller, linux, job(name=name, attempt=2)],
                     [caller, linux, job(name=name, conclusion="cancelled")],
                     [caller, linux, job(name=name, conclusion="failure")],
                     [caller, full], [caller, linux],
                     [caller, full, job(name=linux["name"], conclusion="failure")]):
            with self.subTest(jobs=jobs):
                self.assertIsNone(coverage([run(7)], 8, jobs)["alphatex"])
        self.assertIsNone(coverage([run(7)], 8, [caller, full, linux], incomplete=True)["alphatex"])
        self.assertIsNone(coverage([run(7, merge=OTHER_MERGE)], 8, [caller, full, linux])["alphatex"])

    def test_dashboard_without_dune_suites_still_has_a_comparison_base(self) -> None:
        caller = job(name=f"targeted-ocaml {SINCE}", conclusion="skipped")
        for state in ("queued", "in_progress", "completed"):
            with self.subTest(state=state):
                dashboard = job(state, "success" if state == "completed" else None, name="dashboard")
                self.assertEqual(coverage([run(8), run(7)], 8, [caller, dashboard]),
                                 expected(dashboard=run(7)["html_url"]))

    def test_design_engine_without_dune_suites_can_be_shared_from_one_real_job(self) -> None:
        caller = job(name=f"targeted-ocaml {SINCE}", conclusion="skipped")
        for state in ("queued", "in_progress", "completed"):
            with self.subTest(state=state):
                engine = job(state, "success" if state == "completed" else None, name="design-engine")
                self.assertEqual(coverage([run(8), run(7)], 8, [caller, engine]),
                                 expected(design_engine=run(7)["html_url"]))
        for rows in (
            [caller, job(name="design-engine (duplicate)")],
            [caller, job(name="design-engine", conclusion="failure")],
            [caller, job(name="design-engine", conclusion="skipped")],
            [caller, job(name="design-engine", attempt=2)],
            [job(since=OTHER_MERGE), job(name="design-engine")],
        ):
            with self.subTest(rows=rows):
                self.assertIsNone(coverage([run(7)], 8, rows)["design_engine"])

    def test_ocaml_and_dashboard_have_independent_results(self) -> None:
        url = run(7)["html_url"]
        for conclusion in ("cancelled", "failure", "skipped", "timed_out"):
            with self.subTest(conclusion=conclusion):
                self.assertEqual(coverage([run(7)], 8, [job(), job(name="dashboard", conclusion=conclusion)]),
                                 expected(ocaml=url))
                self.assertEqual(coverage([run(7)], 8, [job(conclusion=conclusion), job(name="dashboard")]),
                                 expected(dashboard=url))
        self.assertEqual(coverage([run(7)], 8, [job(), job(name="dashboard")]),
                         expected(ocaml=url, dashboard=url))

    def test_dashboard_needs_one_actual_job_and_an_unambiguous_base(self) -> None:
        dashboard = job(name="dashboard")
        for rows in ([dashboard], [job(since=OTHER_MERGE), dashboard], [job(), dashboard, dashboard],
                     [job(), job(), dashboard], [job(), job(name="dashboard (duplicate)")],
                     [job(), job(name="dashboard", attempt=2)], [job(attempt=2), dashboard],
                     [job(), job("unknown", None, name="dashboard")]):
            with self.subTest(rows=rows):
                self.assertIsNone(coverage([run(7)], 8, rows)["dashboard"])

    def test_reruns_other_refs_incomplete_pages_and_failed_runs_do_not_cover_either_job(self) -> None:
        jobs = [job(), job(name="dashboard")]
        neither = expected()
        for candidate in (run(7, attempt=2), run(7, ref="refs/pull/43/merge"), run(7, merge=OTHER_MERGE),
                          run(7, "completed", "failure"), run(7, "completed", "cancelled"),
                          run(7, "unknown"), run(7, "queued", "cancelled"), run(8)):
            with self.subTest(candidate=candidate):
                self.assertEqual(coverage([candidate], 8, jobs), neither)
        self.assertEqual(coverage([run(7)], 8, jobs, more_runs=True), neither)
        self.assertEqual(coverage([run(7)], 8, jobs, incomplete=True), neither)
        self.assertEqual(coverage([run(7, "completed", "success")], 8,
                                  [job("queued", None), job("in_progress", None, name="dashboard")]), neither)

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

    def test_later_dispatch_can_finish_selecting_first(self) -> None:
        runs = [run(8), run(7)]
        tests = [job("queued", None), job("in_progress", None, name="dashboard")]
        selecting = [job("in_progress", None, name="changes")]
        self.assertEqual(coverage(runs, 8, [], selections=selecting),
                         expected())
        self.assertEqual(coverage(runs, 7, tests, peer=8),
                         expected(ocaml=run(8)["html_url"], dashboard=run(8)["html_url"]))

    def test_a_peer_must_have_finished_its_own_selection(self) -> None:
        tests = [job("queued", None), job("queued", None, name="dashboard")]
        done = selected()
        for selections in ([], [done, done], [job(name="changes", attempt=2)],
                           [job("in_progress", None, name="changes")],
                           [job(name="changes", conclusion="failure")]):
            with self.subTest(selections=selections):
                self.assertEqual(coverage([run(8), run(7)], 7, tests, peer=8, selections=selections),
                                 expected())

    def test_queued_failure_report_cannot_replace_a_real_test(self) -> None:
        tests = [job("queued", None), job(name="dashboard")]
        for selection in (selected("skipped"), selected("failure"), job(name="changes")):
            with self.subTest(selection=selection):
                self.assertEqual(coverage([run(8)], 7, tests, peer=8, selections=[selection]),
                                 expected(dashboard=run(8)["html_url"]))

    def test_missing_and_unsettled_jobs_do_not_cover_a_reversed_pair(self) -> None:
        for state in ("pending", "waiting"):
            with self.subTest(state=state):
                jobs = [job(state, None), job(state, None, name="dashboard")]
                self.assertEqual(coverage([run(8)], 7, jobs, peer=8),
                                 expected())
        self.assertEqual(coverage([run(8)], 7, [], peer=8), expected())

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


class CompiledRunTests(unittest.TestCase):
    head = "d" * 40
    data = b"inputs for this compiler and switch\n"
    file = "stack-dune-inputs.sha256"
    digest = "sha256:" + hashlib.sha256(data).hexdigest()
    owner = {"head_repository": {"full_name": REPO}, "event": "pull_request",
             "path": ".github/workflows/pr-type-check.yml", "head_sha": head}
    compiler = job(name="Type-check the tree (dune build @check)")
    publish = job(name="Publish the stack type-check inputs")
    built = {**job(name="type-check"), "steps": [compiler, publish]}
    upload = {"name": file, "expired": False, "digest": digest}

    def source(self, *, peer: int = 7, radio: bool = False, extra_runs: int = 0, extra_jobs: int = 0,
               extra_artifacts: int = 0, attributes: Mapping[str, object] | None = None,
               jobs: list[dict[str, object]] | None = None,
               artifacts: list[dict[str, object]] | None = None) -> str:
        runs = [{**run(8), **self.owner}, {**run(peer), **self.owner, **(attributes or {})}]
        records = [selected(), job(), self.built] if jobs is None else jobs
        files = [self.upload] if artifacts is None else artifacts
        page = json.dumps({"total_count": len(runs) + extra_runs, "workflow_runs": runs})

        def api(command: list[str], *, text: bool) -> str:
            prefix = f"repos/{REPO}/actions/runs/{100 + peer}/"
            self.assertEqual(command[:2], ["gh", "api"])
            self.assertTrue(text)
            if command[2] == prefix + "jobs?filter=latest&per_page=100":
                return json.dumps({"total_count": len(records) + extra_jobs, "jobs": records})
            self.assertEqual(command[2], prefix + "artifacts?per_page=100")
            return json.dumps({"total_count": len(files) + extra_artifacts, "artifacts": files})

        with tempfile.TemporaryDirectory() as tmp:
            path = Path(tmp, self.file)
            path.write_bytes(self.data)
            args = [str(SCRIPT), "--merge", MERGE, "--run-number", "8", "--repo", REPO,
                    "--ref", REF, "--since", SINCE, "--head", self.head, "--compiled", str(path),
                    "--radio-programs", "true" if radio else "false"]
            output = StringIO()
            with (patch.object(sys, "argv", args), patch.object(sys, "stdin", StringIO(page)),
                  patch("subprocess.check_output", side_effect=api), redirect_stdout(output)):
                runpy.run_path(str(SCRIPT), run_name="__main__")
            return output.getvalue().strip()

    def test_either_dispatch_can_compile_first(self) -> None:
        self.assertEqual(self.source(), "107")
        self.assertEqual(self.source(peer=9), "109")
        self.assertEqual(self.source(attributes=run(7, "completed", "success")), "107")
        marker = job(name=f"targeted-ocaml {SINCE}", conclusion="skipped")
        self.assertEqual(self.source(jobs=[selected("skipped"), marker, self.built]), "107")

    def test_radio_requires_the_program_tests_in_the_same_completed_build(self) -> None:
        programs = job(name="Run the radio add-on's tests with this commit's programs")
        steps = [self.compiler, self.publish]
        tested = {**self.built, "steps": [*steps, programs]}
        records = [selected(), job(), tested]
        self.assertEqual(self.source(radio=True, jobs=records), "107")
        self.assertEqual(self.source(radio=True, peer=9, jobs=records), "109")
        self.assertEqual(self.source(radio=True, jobs=records,
                                     artifacts=[{**self.upload, "digest": "sha256:other"}]), "")
        for unproven in ([], [programs, programs], [{**programs, "conclusion": "skipped"}],
                         [{**programs, "status": "in_progress", "conclusion": None}],
                         [{**programs, "conclusion": "failure"}], [{**programs, "conclusion": "cancelled"}],
                         [job(name="Run the radio add-on web tests")]):
            with self.subTest(steps=unproven):
                build = {**self.built, "steps": [*steps, *unproven]}
                self.assertEqual(self.source(radio=True, jobs=[selected(), job(), build]), "")
        self.assertEqual(self.source(radio=True, jobs=[selected(), job(), {**tested, "run_attempt": 2}]), "")

    def test_wrong_source_and_incomplete_pages_require_compiling(self) -> None:
        for attributes in ({"head_sha": OTHER_MERGE}, {"head_repository": {"full_name": "fork/repo"}},
                           {"event": "workflow_dispatch"}, {"path": "other.yml"}, {"id": 108},
                           run(7, attempt=2), run(7, merge=OTHER_MERGE), run(7, ref="refs/pull/9/merge"),
                           run(7, "completed", "cancelled"), run(7, "completed", "failure")):
            with self.subTest(attributes=attributes):
                self.assertEqual(self.source(attributes=attributes), "")
        self.assertEqual(self.source(extra_runs=1), "")
        self.assertEqual(self.source(extra_jobs=1), "")
        self.assertEqual(self.source(extra_artifacts=1), "")
        self.assertEqual(self.source(jobs=[selected(), job(since=OTHER_MERGE), self.built]), "")

    def test_pending_failed_and_reused_jobs_cannot_supply_a_compilation(self) -> None:
        for change in ({"status": "in_progress"}, {"conclusion": "failure"}, {"run_attempt": 2},
                       {"steps": [self.compiler]}, {"steps": [self.compiler, self.compiler, self.publish]},
                       {"steps": [{**self.compiler, "conclusion": "skipped"}, self.publish]},
                       {"steps": [self.compiler, {**self.publish, "conclusion": "skipped"}]}):
            with self.subTest(change=change):
                self.assertEqual(self.source(jobs=[selected(), job(), {**self.built, **change}]), "")

    def test_a_filename_alone_cannot_supply_the_compilation(self) -> None:
        for files in ([], [self.upload, self.upload], [{**self.upload, "digest": "sha256:other"}],
                      [{**self.upload, "expired": True}], [{**self.upload, "name": "other.sha256"}]):
            with self.subTest(files=files):
                self.assertEqual(self.source(artifacts=files), "")


if __name__ == "__main__":
    unittest.main()
