"""The contract harness deletes the workspace and the log it made, never the ones its caller named."""

import os
from pathlib import Path
import subprocess
import tempfile
import unittest

ROOT = Path(__file__).resolve().parents[2]

# The lines that choose the two paths, then cleanup; no server in between.
PROGRAM = r'''
set -euo pipefail
source "$1/scripts/harness/lib/server_bootstrap.sh"
KEEP_BASE_PATH=0 KEEP_LOG_FILE=0 STOP_WAIT_SEC=0 SERVER_PID="" MCP_SESSION_HEADER_FILE=""
eval "$(sed -n -e '/^MADE_BASE_PATH=/,/^fi$/p' -e '/^MADE_LOG_FILE=/,/^fi$/p' \
  -e '/^cleanup() {$/,/^}$/p' "$1/scripts/harness/contract/$2")"
[[ -d "$BASE_PATH" && -f "$LOG_FILE" ]]
cleanup
printf '%s\n' "$BASE_PATH" "$LOG_FILE"
'''


class ContractHarnessCleanup(unittest.TestCase):
    def test_deletes_only_what_the_harness_made(self):
        for script in ("run_all.sh", "run_local_fresh_boot_contract.sh"):
            for named in (True, False):
                with self.subTest(script=script, named=named), tempfile.TemporaryDirectory() as tmp:
                    env = {"PATH": os.environ["PATH"], "TMPDIR": tmp}
                    if named:
                        workspace, log = Path(tmp) / "workspace", Path(tmp) / "caller.log"
                        workspace.mkdir()
                        log.touch()
                        env.update(BASE_PATH=str(workspace), LOG_FILE=str(log))
                    result = subprocess.run(["bash", "-c", PROGRAM, "contract-cleanup", str(ROOT), script],
                                            env=env, capture_output=True, text=True)
                    self.assertEqual(result.returncode, 0, result.stderr)
                    base_path, log_file = map(Path, result.stdout.splitlines())
                    self.assertEqual((base_path.exists(), log_file.exists()), (named, named))

    def test_refuses_a_lasting_workspace_before_touching_it(self):
        with tempfile.TemporaryDirectory() as tmp:
            scratch, workspace = Path(tmp) / "scratch", Path(tmp) / "workspace"
            scratch.mkdir()
            workspace.mkdir()
            result = subprocess.run(["bash", str(ROOT / "scripts/harness/contract/run_all.sh")],
                                    env={"PATH": os.environ["PATH"], "TMPDIR": str(scratch),
                                         "BASE_PATH": str(workspace)},
                                    capture_output=True, text=True)
            self.assertEqual(result.returncode, 2, result.stderr)
            self.assertEqual(list(workspace.iterdir()), [])


if __name__ == "__main__":
    unittest.main()
