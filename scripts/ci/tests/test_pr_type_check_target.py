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


def step_command(name: str) -> str:
    block = WORKFLOW.read_text().split(f"      - name: {name}\n", 1)[1]
    return textwrap.dedent(block.split("        run: |\n", 1)[1].split("\n\n", 1)[0])


class CleanupTests(unittest.TestCase):
    preview = "Check for unfinished runs on a lower layer"
    write = "Stop the runs of this pull request's older heads"
    current: Mapping[str, object] = {
        "id": 20, "run_number": 12, "head_sha": "a" * 40, "status": "in_progress",
        "head_repository": {"full_name": "owner/project"},
    }

    def execute(self, step: str, *runs: Mapping[str, object], more: int = 0,
                failure: bool = False) -> tuple[str, str]:
        command = step_command(step)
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


class SuiteSelectionTests(unittest.TestCase):
    def test_only_a_proven_empty_selection_can_omit_the_checkout(self) -> None:
        with tempfile.TemporaryDirectory() as tmp:
            root = Path(tmp)
            output = root / "output"
            (root / "pr-paths").write_bytes(b"dashboard/notice.ts\0")

            selector_args = root / "selector-args"
            runner = """\
python3() {
    printf '%s\\n' "$@" > "$RUNNER_TEMP/selector-args"
    command python3 "$@"
}
"""

            def select(empty: str, checkout: str, into_main: str = "false") -> tuple[int, str]:
                output.write_text("", encoding="utf-8")
                selector_args.unlink(missing_ok=True)
                result = subprocess.run(
                    ["bash", "-c", runner + step_command("Select Dune suites")], cwd=root,
                    env={"PATH": os.environ["PATH"], "GITHUB_OUTPUT": str(output), "RUNNER_TEMP": tmp,
                         "PROVEN_EMPTY": empty, "SOURCE_OUTCOME": checkout,
                         "INTO_MAIN": into_main}, capture_output=True,
                )
                return result.returncode, output.read_text(encoding="utf-8")

            self.assertEqual(select("true", "skipped"), (0, "suites=\n"))
            for checkout in ("skipped", "failure", "cancelled"):
                status, selection = select("false", checkout)
                self.assertNotEqual(status, 0)
                self.assertEqual(selection, "")
            # Read the same paths with a rule that explicitly names the file.
            (root / "test").mkdir()
            (root / "test/dune").write_text("""
(rule (alias runtest-notice) (deps ../dashboard/notice.ts) (action (run script)))
(alias (name runtest) (deps (alias runtest-notice)))
""", encoding="utf-8")
            (root / "scripts").symlink_to(WORKFLOW.parents[2] / "scripts", target_is_directory=True)
            script = "scripts/ci/pr_targeted_suites.py"
            for into_main, expected_args in (("false", [script]), ("true", [script, "--into-main"])):
                with self.subTest(into_main=into_main):
                    self.assertEqual(select("false", "success", into_main), (0, "suites=notice\n"))
                    self.assertEqual(selector_args.read_text(encoding="utf-8").splitlines(), expected_args)


class TypeCheckTargetTests(unittest.TestCase):
    def identify(self, changes: Mapping[str, str] | None = None, *,
                 wheels: tuple[str, ...] | None = None, python: str = "3.12.3",
                 pip: str = "24.0") -> tuple[int, bytes | None]:
        runner = """
git() { echo "$CHECKOUT"; }
opam() {
  case "$1" in
    list) echo "$PACKAGES"; return "$OPAM_STATUS";;
    *) echo "$*";;
  esac
}
sha256sum() { python3 -c 'import hashlib,sys; print(hashlib.sha256(sys.stdin.buffer.read()).hexdigest(), " -")'; }
"""
        with tempfile.TemporaryDirectory() as tmp:
            env = {
                "PATH": os.environ["PATH"], "RUNNER_TEMP": tmp, "GITHUB_REPOSITORY": "owner/repo",
                "GITHUB_REF": "refs/pull/11/merge", "CHECKOUT": "merge", "GITHUB_SHA": "merge",
                "HEAD_SHA": "head", "SINCE": "base", "ImageOS": "ubuntu24", "ImageVersion": "v1",
                "RUNNER_ARCH": "X64", "DUNE_JOBS": "4", "PACKAGES": "dune.1",
                "OPAM_STATUS": "0", "RADIO_PROGRAMS": "true" if wheels is not None else "false",
                **(changes or {}),
            }
            if wheels is not None:
                report = {
                    "pip_version": pip,
                    "environment": {"python_full_version": python},
                    "install": [
                        {"download_info": {"archive_info": {"hashes": {"sha256": digest}}}}
                        for digest in wheels
                    ],
                }
                Path(tmp, "radio-install.json").write_text(json.dumps(report), encoding="utf-8")
            result = subprocess.run(["bash", "-c", runner + step_command("Identify the stack type-check inputs")],
                                    env=env, capture_output=True, text=True)
            path = Path(tmp, "stack-dune-inputs.sha256")
            return result.returncode, path.read_bytes() if path.exists() else None

    def test_only_identical_build_inputs_can_match(self) -> None:
        status, expected = self.identify()
        self.assertEqual(status, 0)
        self.assertTrue(expected)
        self.assertEqual(self.identify(), (0, expected))
        for key in ("GITHUB_REF", "SINCE", "HEAD_SHA", "ImageVersion", "ImageOS", "RUNNER_ARCH",
                    "DUNE_JOBS", "PACKAGES"):
            with self.subTest(key=key):
                code, actual = self.identify({key: "other"})
                self.assertEqual(code, 0)
                self.assertIsNotNone(actual)
                self.assertNotEqual(actual, expected)
        self.assertNotEqual(self.identify({"CHECKOUT": "other", "GITHUB_SHA": "other"})[1], expected)

    def test_partial_dependencies_and_wrong_checkouts_cannot_publish_inputs(self) -> None:
        for change in ({"OPAM_STATUS": "5"}, {"ImageVersion": ""}, {"CHECKOUT": "old-main"}):
            code, actual = self.identify(change)
            self.assertNotEqual(code, 0)
            self.assertIsNone(actual)

    def test_radio_compares_the_installed_wheels_and_interpreter(self) -> None:
        first, second = "a" * 64, "b" * 64
        wheels = (first, second)
        status, expected = self.identify(wheels=wheels)
        self.assertEqual(status, 0)
        self.assertIsNotNone(expected)
        self.assertEqual(self.identify(wheels=(second, first)), (0, expected))
        for actual in (self.identify(), self.identify(wheels=(first,)),
                       self.identify(wheels=(first, "c" * 64)),
                       self.identify(wheels=wheels, pip="24.1"),
                       self.identify(wheels=wheels, python="3.12.4")):
            self.assertEqual(actual[0], 0)
            self.assertNotEqual(actual[1], expected)

    def test_partial_radio_installations_cannot_publish_inputs(self) -> None:
        for wheels in (None, (), ("a" * 64, ""), ("invalid",)):
            with self.subTest(wheels=wheels):
                status, digest = self.identify({"RADIO_PROGRAMS": "true"}, wheels=wheels)
                self.assertNotEqual(status, 0)
                self.assertIsNone(digest)

    def test_a_restored_main_checkout_cannot_supply_a_release_only_check(self) -> None:
        command = step_command("Type-check the tree (dune build @check)")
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
                    env={**os.environ, "EXPECTED_SHA": "release-merge",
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
