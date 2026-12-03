"""Tests for scripts/health-words-table.py."""

import contextlib
import importlib.util
import io
from pathlib import Path
import sys
import tempfile
import types
import unittest


SCRIPTS = Path(__file__).resolve().parents[1]
SCRIPT_PATH = SCRIPTS / "health-words-table.py"
REPO_ROOT = SCRIPTS.parent


def _load_module() -> types.ModuleType:
    spec = importlib.util.spec_from_file_location("health_words_table", SCRIPT_PATH)
    assert spec is not None and spec.loader is not None
    module = importlib.util.module_from_spec(spec)
    sys.modules[spec.name] = module  # a dataclass resolves its annotations through it
    spec.loader.exec_module(module)
    return module


table = _load_module()

SERVER = '''let keeper_health_to_string = function
  | KH_healthy -> "healthy"
  | KH_idle -> "idle"
  | KH_failing -> "failing"
  | KH_offline -> "offline"
'''

TUI = '''let keeper_health_of_string raw =
  match String.lowercase_ascii (String.trim raw) with
  | "healthy" | "ok" -> Some Keeper_healthy
  | "failing" | "failed" | "crashed" ->
      Some Keeper_failing
  | "degraded" | "warning" -> Some Keeper_degraded
  | _ -> None
'''

GROUP_BAR = '''function isKeeperFaulted(k: KeeperRosterItem): boolean {
  const h = k.health.toLowerCase()
  return (
    h === 'unhealthy'
    || h === 'degraded'
    || k.last_failure !== null
  )
}
'''

DIAGNOSTICS = '''export function isKeeperHealthFailing(k: {
  readonly health: string
}): boolean {
  const h = k.health.toLowerCase()
  return h === 'failing'
    || h === 'crashed'
}
'''

PULSE = '''export function isKeeperPathResting(keeper: PulseKeeperRow): boolean {
  const h = keeper.health.toLowerCase()
  return h !== 'offline' && keeper.phase !== 'stopped'
}
export function isKeeperActive(keeper: PulseKeeperRow): boolean {
  const h = keeper.health.toLowerCase()
  return h === 'healthy' || h === 'working' || keeper.status === 'running'
}
severity: k.health.toLowerCase() === 'degraded' ? 'warn' : 'critical',
'''
ROSTER = "health: asStr(raw.health) ?? (issue ? 'failing' : 'unknown'),\n"


def _write_tree(root: Path, **overrides: str) -> None:
    files = {
        table.SERVER_FILE: SERVER,
        table.TUI_FILE: TUI,
        table.GROUP_BAR_FILE: GROUP_BAR,
        table.DIAGNOSTICS_FILE: DIAGNOSTICS,
        table.PULSE_FILE: PULSE,
        table.ROSTER_FILE: ROSTER,
    }
    files.update({getattr(table, key): text for key, text in overrides.items()})
    for relative, text in files.items():
        path = root / relative
        path.parent.mkdir(parents=True, exist_ok=True)
        path.write_text(text, encoding="utf-8")


class HealthWordsTableTest(unittest.TestCase):
    def test_reads_each_list_out_of_its_source(self) -> None:
        with tempfile.TemporaryDirectory() as tmp:
            _write_tree(Path(tmp))
            readings = table.read_all(Path(tmp))
        self.assertEqual(readings.server, ("healthy", "idle", "failing", "offline"))
        self.assertEqual(
            readings.tui,
            (
                ("healthy", "Keeper_healthy"),
                ("ok", "Keeper_healthy"),
                ("failing", "Keeper_failing"),
                ("failed", "Keeper_failing"),
                ("crashed", "Keeper_failing"),
                ("degraded", "Keeper_degraded"),
                ("warning", "Keeper_degraded"),
            ),
        )
        self.assertEqual(readings.group_bar, ("unhealthy", "degraded"))
        self.assertEqual(readings.diagnostics, ("failing", "crashed"))
        self.assertEqual(readings.pulse, ("degraded", "offline", "healthy", "working"))
        self.assertEqual(readings.dashboard_fills, ("failing", "unknown"))

    def test_counts_the_words_a_reader_takes_that_the_server_never_emits(self) -> None:
        with tempfile.TemporaryDirectory() as tmp:
            _write_tree(Path(tmp))
            output = table.render(table.read_all(Path(tmp)))
        self.assertIn("- 서버가 내보내는 낱말: 4개", output)
        self.assertIn("그중 서버가 안 내보내는 것: 5개", output)
        self.assertIn("서버가 내보내는데 TUI 가 모르는 낱말: 2개 (idle, offline)", output)
        self.assertIn("그룹 바가 비교하는 낱말 2개 중 서버·Dashboard 채움에 없는 것: 2개", output)
        self.assertIn("진단이 비교하는 낱말 2개 중 서버·Dashboard 채움에 없는 것: 1개", output)
        self.assertIn("| `failing` | ● | ● |  | ● |  | ● |", output)

    def test_a_moved_anchor_is_an_error_not_an_empty_column(self) -> None:
        anchors = {
            "SERVER_FILE": "let keeper_health_to_string_v2 = function\n  | KH_healthy -> \"healthy\"\n",
            "TUI_FILE": "let keeper_health_of_string_v2 raw = None\n",
            "GROUP_BAR_FILE": "function isKeeperFaultedV2(k) {\n}\n",
            "DIAGNOSTICS_FILE": "export function isKeeperHealthFailingV2(k) {\n}\n",
            "PULSE_FILE": "const severity = 'warn'\n",
            "ROSTER_FILE": "health: asStr(raw.health),\n",
        }
        for key, text in anchors.items():
            with self.subTest(moved=key), tempfile.TemporaryDirectory() as tmp:
                _write_tree(Path(tmp), **{key: text})
                with self.assertRaises(table.AnchorMoved):
                    table.read_all(Path(tmp))
                stdout, stderr = io.StringIO(), io.StringIO()
                with contextlib.redirect_stdout(stdout), contextlib.redirect_stderr(stderr):
                    status = table.main(["health-words-table.py", tmp])
                self.assertEqual(status, 2)
                self.assertEqual(stdout.getvalue(), "")
                self.assertIn("moved", stderr.getvalue())

    def test_a_missing_file_is_an_error(self) -> None:
        with tempfile.TemporaryDirectory() as tmp:
            with self.assertRaises(table.AnchorMoved):
                table.read_all(Path(tmp))

    def test_this_repository_still_has_every_place_it_reads(self) -> None:
        readings = table.read_all(REPO_ROOT)
        self.assertTrue(readings.server)
        self.assertTrue(readings.tui)
        self.assertTrue(readings.group_bar and readings.diagnostics and readings.pulse)
        self.assertTrue(readings.dashboard_fills)


if __name__ == "__main__":
    unittest.main()
