"""scripts/ci/run_tests_without_skips.py fails on a skip it was not told about."""

from __future__ import annotations

import subprocess
import sys
import tempfile
import textwrap
import unittest
from pathlib import Path

RUNNER = Path(__file__).resolve().parents[1] / "run_tests_without_skips.py"
SUITE = textwrap.dedent('''
    import unittest

    class Sample(unittest.TestCase):
        def test_passes(self):
            pass

        def test_skips(self):
            self.skipTest("a program is missing")
''')


class RunnerTests(unittest.TestCase):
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
