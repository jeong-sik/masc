#!/usr/bin/env python3
# pyright: strict
"""The `rocq-proofs` and `radio-web` answers of scripts/ci/pr_source_changes.py.

The `rocq-proofs` job of .github/workflows/pr-type-check.yml runs only when
this answer is `true`, so a path the verifier reads that answers `false`
skips the proofs, and the skipped check still satisfies the ruleset. The
radio web tests in the `changes` job are gated the same way by `radio-web`.
"""

from __future__ import annotations

import importlib.util
import json
import os
import subprocess
import sys
import tempfile
import unittest
from pathlib import Path
from types import ModuleType

ROOT = Path(__file__).resolve().parents[3]
SCRIPT = ROOT / "scripts" / "ci" / "pr_source_changes.py"


def load() -> ModuleType:
    spec = importlib.util.spec_from_file_location("pr_source_changes", SCRIPT)
    assert spec is not None and spec.loader is not None
    module = importlib.util.module_from_spec(spec)
    sys.modules[spec.name] = module
    spec.loader.exec_module(module)
    return module


SOURCES = load()


class RocqInputs(unittest.TestCase):
    def test_paths_the_verifier_reads(self) -> None:
        for path in (
            "proofs/verify.sh",
            "proofs/suites.tsv",
            "proofs/turn_reader/TurnReaderLaws.v",
            "proofs/ci-report.jq",
            "lib/turn_reader/turn_reader_laws.ml",
            "lib/masc_tui/store/tool_batch_laws.mli",
            "scripts/ci/tests/test_rocq_report.py",
            ".github/workflows/pr-type-check.yml",
            "scripts/ci/pr_source_changes.py",
            "addons/trpg-table/rules.py",
            "addons/trpg-table/rulesets.py",
            "addons/trpg-table/strict.py",
            "addons/trpg-table/campaigns.py",
            "addons/trpg-table/endings.py",
            "addons/trpg-table/rounds.py",
            "addons/records.py",
            "addons/trpg-table/rulesets/basic.json",
        ):
            with self.subTest(path=path):
                self.assertTrue(SOURCES.needs_rocq_check([path]))

    def test_paths_the_verifier_does_not_read(self) -> None:
        for path in (
            "lib/turn_reader/turn_reader.ml",
            "lib/laws.ml",
            "lib/turn_reader/turn_reader_laws.ml.bak",
            "test/test_turn_reader_laws.ml",
            "scripts/ci/tests/test_shard_deadline.py",
            "scripts/ci/tests/test_rocq_report.txt",
            "docs/guides/ROCQ-VERIFICATION.md",
            "changelog.d/60490.md",
            ".github/workflows/test.yml",
            "addons/trpg-table/flow.py",
            "addons/trpg-table/rulesets.json",
        ):
            with self.subTest(path=path):
                self.assertFalse(SOURCES.needs_rocq_check([path]))

    def test_one_matching_path_is_enough(self) -> None:
        self.assertTrue(SOURCES.needs_rocq_check(["docs/a.md", "proofs/README.md"]))
        self.assertFalse(SOURCES.needs_rocq_check([]))


class RadioWebInputs(unittest.TestCase):
    def test_paths_the_radio_tests_read(self) -> None:
        for path in (
            "addons/radio/web.py",
            "addons/radio/site/app.js",
            "addons/radio/lane.toml",
            "addons/protocol.py",
            "addons/tests/test_radio_web.py",
            "addons/tests/test_radio_receiver_version.py",
            "addons/tests/radio_player.test.cjs",
            "addons/tests/radio_report.test.cjs",
            "addons/tests/radio_ci_requirements.txt",
            "scripts/ci/run_tests_without_skips.py",
            "scripts/install-radio.py",
            "scripts/radio-ctl.py",
            ".github/workflows/pr-type-check.yml",
            "scripts/ci/pr_source_changes.py",
        ):
            with self.subTest(path=path):
                self.assertTrue(SOURCES.needs_radio_web_check([path]))

    def test_paths_the_radio_tests_do_not_read(self) -> None:
        for path in (
            "addons/trpg-table/rules.py",
            "addons/tests/test_radio_broadcast_station.py",
            "addons/records.py",
            "lib/radio.ml",
            "scripts/install-trpg.py",
            "docs/radio.md",
        ):
            with self.subTest(path=path):
                self.assertFalse(SOURCES.needs_radio_web_check([path]))


class RocqAnswer(unittest.TestCase):
    """The command line answer, read from a real two-commit repository."""

    def setUp(self) -> None:
        self.dir = tempfile.TemporaryDirectory()
        self.git = self.dir.name
        # A developer's global hooks or signing settings must not decide
        # whether the fixture commits succeed.
        self.env = {key: value for key, value in os.environ.items()
                    if not key.startswith("GIT_") and key != "STACK_JSON"}
        self.env["GIT_CONFIG_GLOBAL"] = os.devnull
        self.env["GIT_CONFIG_NOSYSTEM"] = "1"
        self.run_git("init", "-q")
        self.run_git("config", "user.email", "test@example.invalid")
        self.run_git("config", "user.name", "test")
        self.commit("README.md", "base\n")

    def tearDown(self) -> None:
        self.dir.cleanup()

    def run_git(self, *args: str) -> str:
        return subprocess.run(
            ["git", "-C", self.git, *args], check=True, stdout=subprocess.PIPE, text=True,
            env=self.env,
        ).stdout.strip()

    def commit(self, path: str, text: str) -> str:
        target = Path(self.git) / path
        target.parent.mkdir(parents=True, exist_ok=True)
        target.write_text(text, encoding="utf-8")
        self.run_git("add", path)
        self.run_git("commit", "-q", "-m", path)
        return self.run_git("rev-parse", "HEAD")

    def answer(self, merge: str, stack: str = "", answer: str = "rocq-proofs") -> str:
        env = dict(self.env, STACK_JSON=stack)
        done = subprocess.run(
            [sys.executable, "-I", str(SCRIPT), "--git-dir", self.git, "--remote", "origin",
             "--merge", merge, "--answer", answer],
            check=True, stdout=subprocess.PIPE, stderr=subprocess.PIPE, text=True, env=env,
        )
        return done.stdout.strip()

    def test_a_proof_change_answers_true(self) -> None:
        merge = self.commit("proofs/x/XLaws.v", "Theorem t : True. Proof. exact I. Qed.\n")
        self.assertEqual(self.answer(merge), "true")

    def test_an_ordinary_source_change_answers_false(self) -> None:
        merge = self.commit("lib/x.ml", "let x = 1\n")
        self.assertEqual(self.answer(merge), "false")

    def test_a_lower_stack_layer_answers_false(self) -> None:
        merge = self.commit("proofs/x/XLaws.v", "Theorem t : True. Proof. exact I. Qed.\n")
        stack = json.dumps({"number": 1, "position": 1, "size": 2})
        self.assertEqual(self.answer(merge, stack), "false")

    def test_a_radio_change_answers_true_for_radio_web_only(self) -> None:
        merge = self.commit("addons/radio/web.py", "x = 1\n")
        self.assertEqual(self.answer(merge, answer="radio-web"), "true")
        self.assertEqual(self.answer(merge), "false")

    def test_an_ordinary_source_change_answers_false_for_radio_web(self) -> None:
        merge = self.commit("lib/x.ml", "let x = 1\n")
        self.assertEqual(self.answer(merge, answer="radio-web"), "false")

    def test_a_lower_stack_layer_answers_false_for_radio_web(self) -> None:
        merge = self.commit("addons/radio/web.py", "x = 1\n")
        stack = json.dumps({"number": 1, "position": 1, "size": 2})
        self.assertEqual(self.answer(merge, stack, answer="radio-web"), "false")


if __name__ == "__main__":
    unittest.main()
