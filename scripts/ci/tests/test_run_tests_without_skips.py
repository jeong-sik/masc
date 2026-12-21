#!/usr/bin/env python3
"""Tests for scripts/ci/run_tests_without_skips.py."""

from __future__ import annotations

import subprocess
import sys
import tempfile
import unittest
from pathlib import Path

ROOT = Path(__file__).resolve().parents[3]
RUNNER = ROOT / "scripts" / "ci" / "run_tests_without_skips.py"


class RunTestsWithoutSkipsTests(unittest.TestCase):
    def _run(self, source: str, *extra: str) -> subprocess.CompletedProcess[str]:
        with tempfile.TemporaryDirectory() as directory:
            target = Path(directory) / "test_sample.py"
            target.write_text(source, encoding="utf-8")
            return subprocess.run(
                [sys.executable, "-I", str(RUNNER), str(target), *extra],
                capture_output=True,
                text=True,
            )

    def test_passing_suite_exits_zero(self) -> None:
        done = self._run(
            "import unittest\n"
            "class Sample(unittest.TestCase):\n"
            "    def test_ok(self):\n"
            "        self.assertTrue(True)\n"
        )
        self.assertEqual(done.returncode, 0, done.stderr)

    def test_zero_tests_fails(self) -> None:
        done = self._run("VALUE = 1\n")
        self.assertEqual(done.returncode, 1)
        self.assertIn("no tests ran in", done.stderr)

    def test_unallowed_skip_fails(self) -> None:
        done = self._run(
            "import unittest\n"
            "class Sample(unittest.TestCase):\n"
            "    @unittest.skip('missing')\n"
            "    def test_skip(self):\n"
            "        pass\n"
        )
        self.assertEqual(done.returncode, 1)
        self.assertIn("skipped without --allow-skip: Sample.test_skip: missing", done.stderr)

    def test_allowed_skip_passes(self) -> None:
        done = self._run(
            "import unittest\n"
            "class Sample(unittest.TestCase):\n"
            "    @unittest.skip('missing')\n"
            "    def test_skip(self):\n"
            "        pass\n",
            "--allow-skip",
            "Sample.test_skip",
        )
        self.assertEqual(done.returncode, 0, done.stderr)

    def test_stale_allow_skip_fails(self) -> None:
        done = self._run(
            "import unittest\n"
            "class Sample(unittest.TestCase):\n"
            "    def test_ok(self):\n"
            "        self.assertTrue(True)\n",
            "--allow-skip",
            "Sample.test_gone",
        )
        self.assertEqual(done.returncode, 1)
        self.assertIn("names a test that is not in", done.stderr)


if __name__ == "__main__":
    unittest.main()
