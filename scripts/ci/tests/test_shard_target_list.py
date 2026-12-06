"""Shard target list must cover every suite a bare `@runtest` would run.

extract_test_names and shard_target_list are sourced out of the real
ci-run-test-suite.sh and run against fixture dune files in a temp repo root,
so the test fails when a stanza spelling (`(test`, `(tests`, `(inline_tests`,
multi-line or indented) is dropped from the shard list, or when two targets
reach the same test. No Dune build runs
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
# A directory under a listed one, and a `test/` subdirectory reusing a name
# that `test/dune` also defines.
NESTED_UNDER_LISTED = "(test (name nested_suite))\n"
SAME_NAME_UNDER_TEST = "(test (name test_singular))\n"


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
            ("lib/inline/test/nested/dune", NESTED_UNDER_LISTED),
            ("test/sub/dune", SAME_NAME_UNDER_TEST),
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
            self.assertIn("@@test/runtest-" + name, targets)
        # (tests ...), a line-end (test, and an indented (inline_tests ...)
        # in other directories each contribute their recursive alias.
        for target in (
            "@packages/agent_core/test/runtest",
            "@lib/exec/test/runtest",
            "@lib/inline/test/runtest",
            "@lib/inline/no_fields/runtest",
            "@test/sub/runtest",
        ):
            self.assertIn(target, targets)

    def test_no_two_targets_reach_the_same_test(self):
        result = self.run_shell("shard_target_list")
        self.assertEqual(result.returncode, 0, result.stderr)
        targets = result.stdout.split()
        # `@lib/inline/test/runtest` is recursive and already reaches nested/.
        self.assertNotIn("@lib/inline/test/nested/runtest", targets)
        # A `test/` target builds its alias in `test/` only; `test/sub` defines
        # the same name and is reached by its own directory target.
        self.assertNotIn("@test/runtest-test_singular", targets)
        dirs = [
            target[len("@"):-len("/runtest")]
            for target in targets
            if not target.startswith("@@")
        ]
        self.assertEqual(dirs, sorted(dirs))
        for upper in dirs:
            for lower in dirs:
                self.assertFalse(lower.startswith(upper + "/"), (upper, lower))


# The removal between shards runs GNU find -printf, df --output and xargs -d,
# as the ubuntu runner has them; BSD tools answer differently, so these cases
# run where GNU find is the `find` on PATH.
def gnu_find():
    probe = subprocess.run(["find", "--version"], text=True, capture_output=True)
    return probe.returncode == 0 and "GNU" in probe.stdout


REMOVAL_DUNE = """(rule
 (action (run %{exe:named_helper.exe})))

(rule
 (deps other.bc.exe)
 (action (progn)))
"""


@unittest.skipUnless(shutil.which("find") and gnu_find(), "needs GNU find, df and xargs")
class ShardExecutableRemoval(unittest.TestCase):
    def setUp(self):
        self.temp = tempfile.TemporaryDirectory(prefix="masc shard removal ")
        self.addCleanup(self.temp.cleanup)
        self.root = Path(self.temp.name).resolve() / "repo root"
        (self.root / "test").mkdir(parents=True)
        (self.root / "test/dune").write_text(REMOVAL_DUNE, encoding="utf-8")
        self.build = self.root / "_build/default/test"
        for rel in (
            "named_helper.exe",
            "other.bc.exe",
            "plain_suite.exe",
            "with space.exe",
            "nested/dir/deep_suite.exe",
            "notes.txt",
        ):
            path = self.build / rel
            path.parent.mkdir(parents=True, exist_ok=True)
            path.write_bytes(b"x" * 1024)
        self.work = Path(self.temp.name) / "runner tmp"
        self.work.mkdir()
        funcs = Path(self.temp.name) / "funcs.sh"
        funcs.write_text(
            extract_function("dune_named_executables")
            + "\n"
            + extract_function("remove_shard_executables"),
            encoding="utf-8",
        )
        self.funcs = funcs

    def run_shell(self, body):
        script = (
            "set -uo pipefail\n"
            ". \"$FUNCS\"\n"
            "repo_root=\"$ROOT\"\n"
            "tmp=\"$WORK\"\n"
            "shard_tag='shard 0/8'\n"
            + body
        )
        env = {
            "PATH": "/usr/bin:/bin",
            "FUNCS": str(self.funcs),
            "ROOT": str(self.root),
            "WORK": str(self.work),
        }
        return subprocess.run(
            ["bash", "-c", script], text=True, capture_output=True, timeout=30, env=env
        )

    def remaining(self):
        return sorted(
            str(path.relative_to(self.build)) for path in self.build.rglob("*") if path.is_file()
        )

    def test_a_named_executable_keeps_its_whole_name(self):
        result = self.run_shell("dune_named_executables")
        self.assertEqual(result.returncode, 0, result.stderr)
        self.assertEqual(result.stdout.split(), ["named_helper.exe", "other.bc.exe"])

    def test_the_named_executables_stay_and_the_rest_go(self):
        result = self.run_shell(
            "kept_executables_file=\"$WORK/kept.txt\"\n"
            "keep_list_listed=no\n"
            "dune_named_executables > \"$kept_executables_file\" && keep_list_listed=yes\n"
            "remove_shard_executables\n"
        )
        self.assertEqual(result.returncode, 0, result.stderr)
        self.assertEqual(self.remaining(), ["named_helper.exe", "notes.txt", "other.bc.exe"])
        self.assertIn("removing 3 test executable(s)", result.stdout)
        self.assertIn("keeping 2 that a dune file names", result.stdout)
        self.assertIn("disk used", result.stdout)

    def test_an_unreadable_keep_list_removes_nothing(self):
        result = self.run_shell(
            "kept_executables_file=\"$WORK/missing.txt\"\n"
            "keep_list_listed=yes\n"
            "remove_shard_executables\n"
        )
        self.assertEqual(len(self.remaining()), 6, result.stdout + result.stderr)
        self.assertIn("reading the keep list failed", result.stdout)
        self.assertNotIn("removing", result.stdout)

    def test_an_unlisted_keep_list_removes_nothing(self):
        result = self.run_shell(
            "kept_executables_file=\"$WORK/kept.txt\"\n"
            "keep_list_listed=no\n"
            "remove_shard_executables\n"
        )
        self.assertEqual(len(self.remaining()), 6, result.stdout + result.stderr)
        self.assertIn("were not listed, so no test executable is removed", result.stdout)


if __name__ == "__main__":
    unittest.main()
