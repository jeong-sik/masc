"""Shard target list must cover every suite a bare `@runtest` would run.

extract_test_names and shard_target_list are sourced out of the real
ci-run-test-suite.sh and run against fixture dune files in a temp repo root,
so the test fails when a stanza spelling (`(test`, `(tests`, `(inline_tests`,
multi-line or indented) is dropped from the shard list. No Dune build runs
here; equality with the bare `@runtest` set is checked by dune itself in a
full run (drop_undefined_targets asks `dune rules`).
"""

from pathlib import Path
import shutil
import subprocess
import tempfile
import unittest

SCRIPTS = Path(__file__).resolve().parents[2]
RUNNER = SCRIPTS / "ci-run-test-suite.sh"

TEST_DUNE = """(test
 (name test_singular)
 (deps activity.json))

(tests
 (names
  test_plural_a
  test_plural_b))

(tests (names test_plural_c test_plural_d) (modules test_plural_c))
"""

# Each shape the directory scan must find outside test/.
SUBDIR_TESTS = "(tests (names test_sub_plural))\n"
SUBDIR_EOL_TEST = "(test\n"
SUBDIR_INLINE = "  (inline_tests (deps inline_runner.exe))\n"
SUBDIR_INLINE_NO_FIELDS = "  (inline_tests)\n"


def extract_function(name):
    lines = RUNNER.read_text(encoding="utf-8").splitlines(keepends=True)
    start = next(i for i, line in enumerate(lines) if line == name + "() {\n")
    end = next(i for i in range(start + 1, len(lines)) if lines[i] == "}\n")
    return "".join(lines[start:end + 1])


class ShardTargetList(unittest.TestCase):
    def setUp(self):
        self.temp = tempfile.TemporaryDirectory(prefix="masc-shard-targets-")
        self.addCleanup(self.temp.cleanup)
        self.root = Path(self.temp.name).resolve()
        (self.root / "test/stanzas").mkdir(parents=True)
        (self.root / "test/dune").write_text(TEST_DUNE, encoding="utf-8")
        (self.root / "test/stanzas/empty.inc").write_text("", encoding="utf-8")
        for rel, body in (
            ("packages/agent_core/test/dune", SUBDIR_TESTS),
            ("lib/exec/test/dune", SUBDIR_EOL_TEST),
            ("lib/inline/test/dune", SUBDIR_INLINE),
            ("lib/inline/no_fields/dune", SUBDIR_INLINE_NO_FIELDS),
        ):
            path = self.root / rel
            path.parent.mkdir(parents=True, exist_ok=True)
            path.write_text(body, encoding="utf-8")
        funcs = self.root / "funcs.sh"
        funcs.write_text(
            extract_function("extract_test_names") + "\n" + extract_function("shard_target_list"),
            encoding="utf-8",
        )
        self.funcs = funcs

    def run_shell(self, body):
        return subprocess.run(
            ["bash", "-c", ". '%s'\nrepo_root='%s'\n%s" % (self.funcs, self.root, body)],
            text=True, capture_output=True, timeout=30,
        )

    def test_extract_collects_every_stanza_spelling(self):
        result = self.run_shell(
            "extract_test_names \"$repo_root/test/dune\" \"$repo_root\"/test/stanzas/*.inc 2>/dev/null"
        )
        self.assertEqual(result.returncode, 0, result.stderr)
        self.assertEqual(
            sorted(result.stdout.split()),
            ["test_plural_a", "test_plural_b", "test_plural_c", "test_plural_d", "test_singular"],
        )

    def test_shard_list_covers_test_stanzas_and_other_dirs(self):
        result = self.run_shell("shard_target_list")
        self.assertEqual(result.returncode, 0, result.stderr)
        targets = set(result.stdout.split())
        for name in ("test_singular", "test_plural_a", "test_plural_b", "test_plural_c", "test_plural_d"):
            self.assertIn("@test/runtest-" + name, targets)
        # (tests ...), a line-end (test, and an indented (inline_tests ...)
        # in other directories each contribute their recursive alias.
        for target in (
            "@packages/agent_core/test/runtest",
            "@lib/exec/test/runtest",
            "@lib/inline/test/runtest",
            "@lib/inline/no_fields/runtest",
        ):
            self.assertIn(target, targets)


if __name__ == "__main__":
    unittest.main()
