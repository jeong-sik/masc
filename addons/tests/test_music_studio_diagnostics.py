"""The Studio editors publish bounded content-free diagnostic events to the Lane."""
from concurrent.futures import ThreadPoolExecutor
import importlib.util
import json
import runpy
from pathlib import Path
import sqlite3
import subprocess
import sys
import tempfile
import unittest


MODULE = Path(__file__).resolve().parents[2] / "tools/alphatex/studio_diagnostics.py"
spec = importlib.util.spec_from_file_location("studio_diagnostics", MODULE)
diagnostics = importlib.util.module_from_spec(spec)
spec.loader.exec_module(diagnostics)

CPR_ERROR = {"surface": "dashboard", "event": "cpr_open", "outcome": "error", "reason": "invalid_container"}


class DiagnosticsTest(unittest.TestCase):
    def setUp(self):
        tmp = tempfile.TemporaryDirectory()
        self.addCleanup(tmp.cleanup)
        self.root = Path(tmp.name) / "music" / "projects"
        self.store = diagnostics.StudioDiagnostics(self.root)

    def submit(self, fields):
        return subprocess.run([sys.executable, "-B", str(MODULE), str(self.root)],
                              input=json.dumps(fields), text=True, capture_output=True, timeout=10)

    def test_refuses_extra_content_and_unsupported_combinations_before_creating_store(self):
        self.assertEqual(self.store.rows(), [])
        private = "private-score.cpr"
        for fields in ({**CPR_ERROR, "file": private}, {**CPR_ERROR, "reason": private},
                       {**CPR_ERROR, "outcome": "ok"}, {**CPR_ERROR, "surface": []},
                       {"surface": "tui", "event": "track_drag", "outcome": "unsupported", "reason": "not_implemented"}):
            with self.subTest(fields=fields):
                reply = self.submit(fields)
                self.assertEqual(reply.returncode, 2)
                self.assertNotIn(private, reply.stderr)
                self.assertFalse(self.root.exists())

    def test_accepts_each_partial_cpr_open_reason_from_both_surfaces(self):
        for surface in ("dashboard", "tui"):
            for reason in ("partial_tracks", "partial_timeline"):
                fields = {"surface": surface, "event": "cpr_open", "outcome": "partial", "reason": reason}
                with self.subTest(fields=fields):
                    self.assertEqual(diagnostics.validate(fields), (surface, "cpr_open", "partial", reason))

    def test_retains_latest_events_with_stable_sequences_under_concurrent_writes(self):
        self.store.record(CPR_ERROR)
        old = self.store.rows()
        self.assertEqual(diagnostics.StudioDiagnostics(self.root).rows(), old)
        with ThreadPoolExecutor(max_workers=4) as workers:
            list(workers.map(lambda _: self.store.record(CPR_ERROR), range(diagnostics.HISTORY_SIZE)))
        new = self.store.rows()
        ids = {row["id"] for row in new}
        self.assertEqual(len(new), diagnostics.HISTORY_SIZE)
        self.assertEqual(len(ids), len(new))
        self.assertNotIn(old[0]["id"], ids)
        self.assertEqual(new, diagnostics.StudioDiagnostics(self.root).rows())
        self.assertTrue(all(row["fields"] == CPR_ERROR and row["lane_id"] == "music/diagnostics" for row in new))

    def test_unknown_fields_in_stored_rows_never_become_lane_output(self):
        self.store.record(CPR_ERROR)
        with sqlite3.connect(self.store.path) as conn:
            conn.execute("UPDATE events SET reason=?", ("do not disclose this",))
        with self.assertRaisesRegex(ValueError, "^Unsupported Studio diagnostic$"):
            self.store.rows()

    def test_installer_requires_the_same_diagnostic_protocol_in_both_processes(self):
        installer = MODULE.parents[2] / "scripts/install-music-studio-lane.py"
        package_files = runpy.run_path(str(installer))["package_files"]
        runtime = self.root.parent / ("a" * 64)
        runtime.mkdir(parents=True)
        launcher = runtime / "viewer.mjs"
        for path in (launcher, runtime / ".installed", runtime / "studio-command.mjs"):
            path.touch()
        with self.assertRaisesRegex(ValueError, "diagnostic protocol"):
            package_files(launcher, self.root)
        module = runtime / MODULE.name
        module.write_bytes(b"old diagnostic contract")
        with self.assertRaisesRegex(ValueError, "diagnostic protocol"):
            package_files(launcher, self.root)
        module.write_bytes(MODULE.read_bytes())
        self.assertEqual(package_files(launcher, self.root)[MODULE.name], module.read_bytes())

    def test_refuses_symlinked_root_directory_or_database(self):
        self.root.parent.mkdir(parents=True)
        outside = self.root.parent / "outside"
        outside.mkdir()
        self.root.symlink_to(outside, target_is_directory=True)
        self.assertEqual(self.submit(CPR_ERROR).returncode, 1)
        self.assertEqual(list(outside.iterdir()), [])
        self.root.unlink()
        self.root.mkdir()
        self.store.directory.symlink_to(outside, target_is_directory=True)
        self.assertEqual(self.submit(CPR_ERROR).returncode, 1)
        self.assertEqual(list(outside.iterdir()), [])
        self.store.directory.unlink()
        self.store.directory.mkdir()
        self.store.path.symlink_to(outside / "unowned-db")
        self.assertEqual(self.submit(CPR_ERROR).returncode, 1)
        self.assertEqual(list(outside.iterdir()), [])
        with self.assertRaises(OSError):
            self.store.rows()


if __name__ == "__main__":
    unittest.main()
