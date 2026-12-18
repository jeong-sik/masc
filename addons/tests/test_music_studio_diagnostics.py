"""The Studio editors publish bounded content-free diagnostic events to the Lane."""
from concurrent.futures import ThreadPoolExecutor
import importlib.util
import json
import os
import runpy
from pathlib import Path
import sqlite3
import subprocess
import sys
import tempfile
import tomllib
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

    def test_installer_write_and_update_existing_declarations(self):
        installer = MODULE.parents[2] / "scripts/install-music-studio-lane.py"
        base = self.root.parent.parent / "ws"
        masc_dir = base / ".masc"
        masc_dir.mkdir(parents=True)

        def make_companion(rev):
            runtime = self.root.parent / rev
            runtime.mkdir(parents=True, exist_ok=True)
            launcher = runtime / "viewer.mjs"
            for path in (launcher, runtime / ".installed", runtime / "studio-command.mjs"):
                path.touch()
            (runtime / MODULE.name).write_bytes(MODULE.read_bytes())
            return launcher

        rev_a = make_companion("a" * 64)
        rev_b = make_companion("b" * 64)
        env = dict(os.environ)

        def run_installer(*extra):
            return subprocess.run(
                [sys.executable, str(installer), "--base-path", str(base), *extra],
                text=True, capture_output=True, env=env, timeout=15,
            )

        # --update-existing is a silent no-op when no declaration exists yet.
        noop = run_installer("--companion", str(rev_a), "--update-existing")
        self.assertEqual(noop.returncode, 0, noop.stderr)
        self.assertEqual(noop.stdout, "")
        self.assertEqual(noop.stderr, "")
        self.assertFalse((masc_dir / "packages" / "music-studio").exists())
        self.assertFalse((masc_dir / "config" / "lane-addons").exists())

        # --write publishes the package and creates music-studio.toml atomically.
        created = run_installer("--companion", str(rev_a), "--write")
        self.assertEqual(created.returncode, 0, created.stderr)
        decl_path = masc_dir / "config" / "lane-addons" / "music-studio.toml"
        self.assertTrue(decl_path.is_file())
        parsed_a = tomllib.loads(decl_path.read_text(encoding="utf-8"))
        self.assertEqual(parsed_a["id"], "music-studio")
        self.assertEqual(parsed_a["run_id"], "music-studio")
        self.assertTrue(parsed_a["operator_authority"])
        self.assertEqual(tomllib.loads(Path(parsed_a["manifest_path"]).read_text(encoding="utf-8"))["revision"], "a" * 64)

        # --update-existing refreshes manifest_path while preserving enabled and comments.
        customized = "# operator note\nenabled = false\n" + decl_path.read_text(encoding="utf-8")
        decl_path.write_text(customized, encoding="utf-8")
        updated = run_installer("--companion", str(rev_b), "--update-existing")
        self.assertEqual(updated.returncode, 0, updated.stderr)
        self.assertIn("Updated Music Studio declaration", updated.stderr)
        new_text = decl_path.read_text(encoding="utf-8")
        self.assertIn("# operator note", new_text)
        parsed_b = tomllib.loads(new_text)
        self.assertIs(parsed_b["enabled"], False)
        self.assertEqual(parsed_b["binding"], {"sources": []})
        self.assertNotEqual(parsed_b["manifest_path"], parsed_a["manifest_path"])
        self.assertEqual(tomllib.loads(Path(parsed_b["manifest_path"]).read_text(encoding="utf-8"))["revision"], "b" * 64)

        # Custom manifest_path outside .masc/packages/music-studio/<sha256>/lane.toml is refused.
        custom_toml = (
            'id = "music-studio"\n'
            'run_id = "music-studio"\n'
            'operator_authority = true\n'
            'manifest_path = "/outside/custom/lane.toml"\n'
            '\n[binding]\nsources = []\n'
        )
        decl_path.write_text(custom_toml, encoding="utf-8")
        refused = run_installer("--companion", str(rev_b), "--update-existing")
        self.assertNotEqual(refused.returncode, 0)
        self.assertIn("custom Music Studio declaration", refused.stderr)
        self.assertEqual(decl_path.read_text(encoding="utf-8"), custom_toml)

        # --write rejects a custom declaration before publishing a new package revision.
        rev_c = make_companion("c" * 64)
        packages_root = masc_dir / "packages" / "music-studio"
        before_packages = sorted(p.name for p in packages_root.iterdir())
        refused_write = run_installer("--companion", str(rev_c), "--write")
        self.assertNotEqual(refused_write.returncode, 0)
        self.assertIn("custom Music Studio declaration", refused_write.stderr)
        self.assertEqual(decl_path.read_text(encoding="utf-8"), custom_toml)
        self.assertEqual(sorted(p.name for p in packages_root.iterdir()), before_packages)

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

    def test_installer_preserves_stable_homebrew_node_path_instead_of_cellar_version(self):
        installer = MODULE.parents[2] / "scripts/install-music-studio-lane.py"
        package_files = runpy.run_path(str(installer))["package_files"]
        runtime = self.root.parent / ("d" * 64)
        runtime.mkdir(parents=True)
        launcher = runtime / "viewer.mjs"
        for path in (launcher, runtime / ".installed", runtime / "studio-command.mjs"):
            path.touch()
        (runtime / MODULE.name).write_bytes(MODULE.read_bytes())

        prefix = (self.root.parent / "homebrew").resolve()
        cellar_node = prefix / "Cellar/node/26.3.0/bin/node"
        stable_bin = prefix / "bin"
        cellar_node.parent.mkdir(parents=True)
        stable_bin.mkdir(parents=True)
        cellar_node.write_text("#!/bin/sh\nexit 0\n", encoding="utf-8")
        cellar_node.chmod(0o755)
        stable_node = stable_bin / "node"
        stable_node.symlink_to(Path("..") / "Cellar/node/26.3.0/bin/node")

        old_path = os.environ.get("PATH", "")
        os.environ["PATH"] = f"{stable_bin}{os.pathsep}{old_path}"
        try:
            files = package_files(launcher, self.root)
        finally:
            os.environ["PATH"] = old_path
        manifest = tomllib.loads(files["lane.toml"].decode("utf-8"))
        command = manifest["command"]
        recorded_node = command[command.index("--node") + 1]
        self.assertEqual(recorded_node, str(stable_node))
        self.assertNotIn("Cellar", recorded_node)
        self.assertNotIn("Cellar", command[0])


    def test_installer_keeps_a_homebrew_cellar_venv_python_beside_its_pyvenv_cfg(self):
        installer = MODULE.parents[2] / "scripts/install-music-studio-lane.py"
        normalize = runpy.run_path(str(installer))["_normalize_homebrew_cellar"]
        prefix = (self.root.parent / "homebrew").resolve()
        base_python = prefix / "Cellar/python/3.12.8/bin/python3"
        base_python.parent.mkdir(parents=True)
        base_python.write_text("#!/bin/sh\nexit 0\n", encoding="utf-8")
        base_python.chmod(0o755)
        (prefix / "bin").mkdir()
        (prefix / "bin/python3").symlink_to(Path("..") / "Cellar/python/3.12.8/bin/python3")
        venv = prefix / "Cellar/studio/1.0/libexec"
        (venv / "bin").mkdir(parents=True)
        (venv / "pyvenv.cfg").write_text(f"home = {base_python.parent}\n", encoding="utf-8")
        venv_python = venv / "bin/python3"
        venv_python.symlink_to(base_python)

        self.assertEqual(normalize(venv_python), venv_python)
        self.assertEqual(normalize(base_python), prefix / "bin/python3")


if __name__ == "__main__":
    unittest.main()
