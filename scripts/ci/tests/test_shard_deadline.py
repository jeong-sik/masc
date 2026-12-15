"""Exercise shard reporting with a fixed clock and synthetic suite processes."""

from pathlib import Path
import subprocess
import tempfile
import unittest


RUNNER = Path(__file__).resolve().parents[2] / "ci-run-test-suite.sh"

# Keep the runner's budget, scheduling, wait and reporting code. The suite and
# disk watcher finish immediately. Only the mock clock observes a deadline.
FIXTURES = r"""
clock=1
date() { echo "$clock"; }
df() { :; }
timeout() { :; }
shard_target_list() { printf '%s\n' @a @b @c @d; }
drop_undefined_targets() { shard_target_list; }
dune_named_executables() { return 1; }
remove_shard_executables() { :; }
opam() {
    if [ "$idx" = 0 ]; then return "$FIRST"; fi
    return 0
}
kill() {
    if [ "$BASH_SUBSHELL" = 0 ] && [ "$#" = 2 ] && [ "$2" = "$dune_pid" ] &&
        [ "$idx" = "$DELAYED" ] && [ "$clock" = 1 ]; then
        clock=$((started + deadline))
        return 0
    fi
    return 1
}
process_table() { echo "$dune_pid 1 1 00:05 ./test_shard_${idx}.exe"; }
full_process_table() { echo "7000 1 42 orphan-$idx"; }
"""


class ShardDeadline(unittest.TestCase):
    def run_fixture(self, first, delayed):
        with tempfile.TemporaryDirectory() as directory:
            script = Path(directory) / "scripts" / "runner.sh"
            script.parent.mkdir()
            functions, main = RUNNER.read_text(encoding="utf-8").split("\nshard_count=", 1)
            script.write_text(functions + FIXTURES + "\nshard_count=" + main, encoding="utf-8")
            return subprocess.run(
                ["bash", str(script)], cwd=directory, text=True, capture_output=True, timeout=10,
                env={"RUNNER_TEMP": directory, "MASC_TEST_SUITE_DEADLINE": "5",
                     "SUITE_SHARD_COUNT": "4", "FIRST": str(first), "DELAYED": str(delayed)},
            )

    def test_a_later_deadline_is_reported_once_after_an_earlier_failure(self):
        result = self.run_fixture(first=1, delayed=1)
        self.assertEqual(result.returncode, 1, result.stderr)
        self.assertIn("shard 1/4 did not finish inside 5s", result.stdout)
        self.assertEqual(result.stdout.count("did not finish inside"), 1)
        self.assertEqual(result.stdout.count("orphan-1"), 1)
        for idx in (2, 3):
            self.assertIn(f"shard {idx}/4 (1 target(s)): exit 124 (not started)", result.stdout)

    def test_a_child_exit_code_is_not_a_budget_observation(self):
        result = self.run_fixture(first=124, delayed=-1)
        self.assertEqual(result.returncode, 2, result.stderr)
        self.assertIn("shard 3/4 (1 target(s)): exit 0", result.stdout)
        self.assertNotIn("did not start", result.stdout)
        self.assertNotIn("did not finish inside", result.stdout)


if __name__ == "__main__":
    unittest.main()
