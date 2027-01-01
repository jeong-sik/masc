"""scripts/ci/run_tests_without_skips.py fails on a skip it was not told about."""

from __future__ import annotations

import os
import subprocess
import sys
import tempfile
import textwrap
import unittest
from pathlib import Path

RUNNER = Path(__file__).resolve().parents[1] / "run_tests_without_skips.py"
WORKFLOW = RUNNER.parents[2] / ".github/workflows/pr-check.yml"
SUITE = textwrap.dedent('''
    import unittest

    class Sample(unittest.TestCase):
        def test_passes(self):
            pass

        def test_skips(self):
            self.skipTest("a program is missing")
''')


class ManualRadioTests(unittest.TestCase):
    """Exercise both selection steps with the same source identity as the job."""

    def test_dispatch_accepts_one_tracked_standalone_test_at_the_requested_commit(self) -> None:
        root = Path(self.enterContext(tempfile.TemporaryDirectory()))
        env = {k: v for k, v in os.environ.items() if not k.startswith("GIT_")}
        env.update(GIT_CONFIG_NOSYSTEM="1", GIT_CONFIG_GLOBAL=os.devnull)

        def git(*args: str) -> str:
            return subprocess.check_output(["git", *args], cwd=root, env=env, text=True).strip()

        git("init", "-q")
        tests = root / "addons/tests"
        tests.mkdir(parents=True)
        name = "test_radio_shift_log.py"
        for path in (name, "test_radio_worker.py", "test_radio_store_in_ocaml.py", "test_other.py"):
            (tests / path).write_text(SUITE)
        (tests / "test_radio_link.py").symlink_to(name)
        manifest = root / "scripts/ci/radio-pr.json"
        manifest.parent.mkdir(parents=True)
        manifest.write_text('{"programs":["addons/tests/test_radio_worker.py"]}')
        git("add", "addons/tests", "scripts/ci/radio-pr.json")
        git("-c", "user.name=test", "-c", "user.email=test@example.invalid", "commit", "-qm", "fixture")
        head = git("rev-parse", "HEAD")
        (tests / "test_radio_untracked.py").write_text(SUITE)

        def command(step: str) -> str:
            body = WORKFLOW.read_text().split(f"      - name: {step}\n", 1)[1]
            return textwrap.dedent(body.split("        run: |\n", 1)[1].split("\n      - ", 1)[0])

        selection = "\n".join([
            command("Require a commit and one radio test filename"),
            command("Check the selected radio source and test"),
        ])
        for sha, filename in (
            (head, name), ("main", name), ("f" * 40, name), (head, ""),
            (head, "../tests/" + name), (head, name + "\n"), (head, "test_other.py"),
            (head, "test_radio_link.py"), (head, "test_radio_worker.py"),
            (head, "test_radio_store_in_ocaml.py"), (head, "test_radio_untracked.py"),
        ):
            with self.subTest(sha=sha, filename=filename):
                result = subprocess.run(
                    ["bash", "-euc", selection], cwd=root, capture_output=True, text=True, check=False,
                    env={**env, "SOURCE_SHA": sha, "RADIO_TEST": filename},
                )
                if (sha, filename) == (head, name):
                    self.assertEqual(result.returncode, 0, result.stderr)
                    self.assertIn(f"addons/tests/{name} at {head}", result.stdout)
                else:
                    self.assertNotEqual(result.returncode, 0, result.stdout)


class RunnerTests(unittest.TestCase):
    def test_only_the_selected_directory_supplies_sibling_fixtures(self) -> None:
        root = Path(self.enterContext(tempfile.TemporaryDirectory()))
        tests = root / "tests"
        tests.mkdir()
        (root / "ambient_only.py").write_text("raise AssertionError('ambient import')\n")
        (tests / "fixture_one.py").write_text("VALUE = 2\n")
        (tests / "fixture_two.py").write_text("VALUE = 3\n")
        suite = tests / "test_example.py"
        suite.write_text(textwrap.dedent("""
            import unittest
            from fixture_one import VALUE

            class Siblings(unittest.TestCase):
                def test_late_import(self):
                    import fixture_two
                    self.assertEqual(VALUE + fixture_two.VALUE, 5)
                    with self.assertRaises(ModuleNotFoundError):
                        import ambient_only
        """))
        run = subprocess.run([sys.executable, "-I", str(RUNNER), str(suite.relative_to(root))],
                             cwd=root, env={**os.environ, "PYTHONPATH": str(root)}, text=True, capture_output=True)
        self.assertEqual(run.returncode, 0, run.stderr)

    def run_suite(self, body: str, *allowed: str) -> subprocess.CompletedProcess[str]:
        with tempfile.TemporaryDirectory() as tmp:
            path = Path(tmp) / "test_sample.py"
            path.write_text(body)
            flags = [arg for test in allowed for arg in ("--allow-skip", test)]
            return subprocess.run([sys.executable, "-I", str(RUNNER), str(path), *flags],
                                  capture_output=True, text=True, timeout=60, check=False)

    def test_a_skip_nobody_named_fails_and_names_the_test(self) -> None:
        run = self.run_suite(SUITE)
        self.assertEqual(run.returncode, 1, run.stderr)
        self.assertIn("skipped without --allow-skip: Sample.test_skips: a program is missing", run.stderr)

    def test_a_named_skip_passes(self) -> None:
        run = self.run_suite(SUITE, "Sample.test_skips")
        self.assertEqual(run.returncode, 0, run.stderr)

    def test_a_skip_in_a_skipped_class_fails(self) -> None:
        body = 'import unittest\n\n@unittest.skipIf(True, "a package is missing")\nclass Sample(unittest.TestCase):\n    def test_x(self):\n        pass\n'
        run = self.run_suite(body)
        self.assertEqual(run.returncode, 1, run.stderr)
        self.assertIn("Sample.test_x: a package is missing", run.stderr)

    def test_a_name_for_a_test_that_is_gone_fails(self) -> None:
        run = self.run_suite(SUITE, "Sample.test_skips", "Sample.test_removed")
        self.assertEqual(run.returncode, 1, run.stderr)
        self.assertIn("names a test that is not in", run.stderr)

    def test_a_failure_fails(self) -> None:
        run = self.run_suite(SUITE.replace("pass", "self.fail('broken')"), "Sample.test_skips")
        self.assertEqual(run.returncode, 1, run.stderr)

    def test_zero_tests_fails(self) -> None:
        run = self.run_suite("VALUE = 1\n")
        self.assertEqual(run.returncode, 1, run.stderr)
        self.assertIn("no tests ran in", run.stderr)


if __name__ == "__main__":
    unittest.main()
