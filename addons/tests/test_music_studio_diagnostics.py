"""The Studio editors publish bounded content-free diagnostic events to the Lane."""
from concurrent.futures import ThreadPoolExecutor
from contextlib import closing
import importlib.util
from io import BytesIO
from itertools import product
import json
import os
import runpy
from pathlib import Path
import signal
import sqlite3
import stat
import subprocess
import sys
import tempfile
import tomllib
from types import SimpleNamespace
import unittest
from unittest.mock import patch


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

    def test_cli_rejects_nonfinite_json_constants(self):
        for token in ("NaN", "Infinity", "-Infinity"):
            raw = (
                '{"surface":"dashboard","event":"cpr_open","outcome":"error",'
                f'"reason":"invalid_container","extra":{token}}}'
            )
            with self.subTest(token=token):
                reply = subprocess.run(
                    [sys.executable, "-B", str(MODULE), str(self.root)],
                    input=raw,
                    text=True,
                    capture_output=True,
                    timeout=10,
                )
                self.assertEqual(reply.returncode, 2)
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
        files = package_files(launcher, self.root)
        self.assertEqual(files[MODULE.name], module.read_bytes())
        for name in ("lane_worker_wire.py", "studio_pages.py", "projection.toml"):
            self.assertIn(name, files)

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


class MusicStudioHardeningTest(unittest.TestCase):
    @classmethod
    def setUpClass(cls):
        addons_dir = MODULE.parents[2] / "addons"
        music_dir = addons_dir / "music-studio"
        alphatex_dir = MODULE.parent
        added = [str(p) for p in (music_dir, addons_dir, alphatex_dir) if str(p) not in sys.path]
        for path in reversed(added):
            sys.path.insert(0, path)
        try:
            import arrangement_requests
            import lane_worker_wire
            import studio_reply
            import studio_pages
            import keeper_access
            import protocol
            import server
        finally:
            for path in added:
                if path in sys.path:
                    sys.path.remove(path)
        cls.arrangement_requests = arrangement_requests
        cls.host_id = lane_worker_wire.WIDEST_HOST_ID
        cls.studio_reply = studio_reply
        cls.pages = studio_pages
        cls.keeper_access = keeper_access
        cls.protocol = protocol
        cls.server = server

    def setUp(self):
        tmp = tempfile.TemporaryDirectory()
        self.addCleanup(tmp.cleanup)
        self.root = Path(tmp.name) / "music" / "projects"

    @staticmethod
    def _journal_mode(path):
        with closing(sqlite3.connect(path)) as conn:
            return conn.execute("PRAGMA journal_mode").fetchone()[0].lower()

    def test_all_three_stores_create_0600_wal_databases(self):
        diag_store = diagnostics.StudioDiagnostics(self.root)
        diag_store.record(CPR_ERROR)
        self.assertEqual(stat.S_IMODE(diag_store.path.stat().st_mode), 0o600)
        self.assertEqual(self._journal_mode(diag_store.path), "wal")
        self.assertEqual(len(diag_store.rows()), 1)

        access_store = self.keeper_access.KeeperAccess(self.root)
        access_store.set_access("song-1", "bass", True)
        self.assertEqual(stat.S_IMODE(access_store.path.stat().st_mode), 0o600)
        self.assertEqual(self._journal_mode(access_store.path), "wal")
        self.assertTrue(access_store.allows("song-1", "bass"))

        def fake_run(action):
            if action["kind"] == "arrangement_source":
                return {"status": "confirmed", "result": {"notes": []}}
            raise AssertionError(f"unexpected action {action}")

        arr_store = self.arrangement_requests.ArrangementRequests(self.root, 262144, fake_run)
        created = arr_store.call(
            "request_arrangement",
            {
                "project_id": "song-1",
                "request_id": "req-1",
                "expected_revision": "rev-1",
                "part_id": "part-1",
                "start_tick": 0,
                "end_tick": 480,
                "keeper": "bass",
                "instruction": "add bassline",
            },
        )
        self.assertEqual(created["status"], "confirmed")
        self.assertEqual(stat.S_IMODE(arr_store.path.stat().st_mode), 0o600)
        self.assertEqual(self._journal_mode(arr_store.path), "wal")
        listed = arr_store.call("list_arrangements", {"project_id": "song-1"})
        self.assertEqual(listed["status"], "confirmed")
        self.assertEqual(listed["result"]["total"], 1)

    def test_arrangement_reader_handles_db_removed_between_stat_and_connect(self):
        arr_store = self.arrangement_requests.ArrangementRequests(
            self.root, 262144, lambda _: {"status": "confirmed", "result": {}}
        )
        arr_store.path.parent.mkdir(mode=0o700, parents=True, exist_ok=True)
        arr_store.path.write_bytes(b"")

        def unlink_then_fail(*_args, **_kwargs):
            arr_store.path.unlink()
            raise sqlite3.OperationalError("unable to open database file")

        with patch.object(self.arrangement_requests.sqlite3, "connect", side_effect=unlink_then_fail):
            listed = arr_store.call("list_arrangements", {"project_id": "song-1"})
        self.assertEqual(
            listed,
            {"status": "confirmed", "result": {"items": [], "total": 0, "offset": 0, "next_offset": None}},
        )

    def test_arrangement_and_access_writers_refuse_symlink_database(self):
        outside = self.root.parent / "outside"
        outside.mkdir(parents=True)
        target = outside / "target.sqlite3"

        access_store = self.keeper_access.KeeperAccess(self.root)
        access_store.path.parent.mkdir(mode=0o700, parents=True, exist_ok=True)
        access_store.path.symlink_to(target)
        with self.assertRaises(OSError):
            access_store.set_access("song-1", "bass", True)
        self.assertFalse(target.exists())

        arr_store = self.arrangement_requests.ArrangementRequests(
            self.root, 262144, lambda _: {"status": "confirmed", "result": {}}
        )
        arr_store.path.parent.mkdir(mode=0o700, parents=True, exist_ok=True)
        arr_store.path.symlink_to(target)
        reply = arr_store.call(
            "request_arrangement",
            {
                "project_id": "song-1",
                "request_id": "req-1",
                "expected_revision": "rev-1",
                "part_id": "part-1",
                "start_tick": 0,
                "end_tick": 480,
                "keeper": "bass",
                "instruction": "add bassline",
            },
        )
        self.assertEqual(reply["status"], "outcome_unknown")
        self.assertFalse(target.exists())

    def framed(self, name, args, frame):
        # Exercise the real dispatcher and JSON-RPC framing with an isolated project store.
        replies = []
        def run(_name, _version, _tools, dispatch, **_options):
            wire = frame.call(dispatch, {"name": name, "arguments": args})
            self.assertLessEqual(len(wire), frame.limit)
            envelope = json.loads(wire)
            self.assertEqual(envelope["id"], frame.rpc_id)
            replies.append(envelope["result"])
        argv = ["server.py", "--companion", str(self.root / "companion"), "--node", str(self.root / "node"),
                "--project-root", str(self.root)]
        with patch.object(sys, "argv", argv), patch.object(self.server, "serve_tools", run):
            self.server.main()
        return replies[0]

    def confirmation_size(self, name, rpc_id, result):
        answer = self.studio_reply.confirmed(result)
        return len(self.protocol.reply(rpc_id, self.studio_reply.tool_reply(name, answer)))

    @staticmethod
    def selection(number=0, instruction="Bass"):
        return {"project_id": "song", "request_id": f"arr-{number}", "expected_revision": "rev1",
                "part_id": "bass", "start_tick": 0, "end_tick": 480,
                "keeper": "arranger", "instruction": instruction}

    def test_selection_must_fit_the_future_keeper_source_exactly(self):
        source = {"notes": [{"tick": 12}], "name": '따옴표"\\' * 9}
        for idx, adjustment in enumerate((-1, 0, 1)):
            fields = self.selection(idx, '노래"\\' * 120)
            record = {**fields, "state": "requested"}
            shown = {**record, "source": source}
            capacity = self.confirmation_size("lane_call", self.host_id, shown) + adjustment
            self.assertGreater(len(self.protocol.encode_output(record).encode()), capacity // 8)
            store = self.arrangement_requests.ArrangementRequests(
                self.root, capacity, lambda _: self.studio_reply.confirmed(source))
            answer = store.call("request_arrangement", fields)
            key = {k: fields[k] for k in ("project_id", "request_id")}
            if adjustment < 0:
                self.assertEqual(answer["status"], "failed_before_effect")
                self.assertEqual(store.call("get_arrangement", key)["result"]["code"], "missing")
            else:
                self.assertEqual(answer, self.studio_reply.confirmed(record))
                self.assertEqual(store.call("arrangement_source", key, fields["keeper"]),
                                 self.studio_reply.confirmed(shown))

    def test_proposal_must_fit_with_the_assigned_channel_and_the_source(self):
        source = {"notes": [{"tick": 120}], "name": "Soprano"}
        def query(action):
            return self.studio_reply.confirmed({"channel": 15} if action["kind"] == "validate_phrase" else source)
        for idx, adjustment in enumerate((-1, 0)):
            request = self.selection(idx)
            key = {k: request[k] for k in ("project_id", "request_id")}
            phrase = {**key, "new_part": {"name": "Lute"},
                      "notes": [{"tick": t, "pitch": 57, "duration": 15, "velocity": 84} for t in range(0, 480, 15)]}
            proposed = {**request, "state": "proposed", "new_part": phrase["new_part"],
                        "notes": phrase["notes"], "channel": 15}
            capacity = self.confirmation_size("lane_call", self.host_id, {**proposed, "source": source}) + adjustment
            store = self.arrangement_requests.ArrangementRequests(self.root, capacity, query)
            self.assertEqual(store.call("request_arrangement", request)["status"], "confirmed")
            answer = store.call("propose_arrangement", phrase, "arranger")
            self.assertEqual(answer["status"], "confirmed" if adjustment == 0 else "failed_before_effect")
            stored = store.call("get_arrangement", key)["result"]
            self.assertEqual(stored, proposed if adjustment == 0 else {**request, "state": "requested"})

    def test_all_studio_lists_fit_the_actual_port_without_skipping_a_row(self):
        access = self.keeper_access.KeeperAccess(self.root)
        store = self.arrangement_requests.ArrangementRequests(
            self.root, 262144, lambda _: self.studio_reply.confirmed({"notes": []}))
        for i in range(5):
            access.set_access('음악"\\' * 80 + str(i), "arranger", True)
            access.set_access("song", '현악"\\' * 14 + str(i), True)
            fields = self.selection(i, '보표"\\' * 20)
            self.assertEqual(store.call("request_arrangement", fields)["status"], "confirmed")
        for name, action in [("lane_call", "music_projects"), ("lane_operator", "project_keepers"),
                             ("lane_operator", "list_arrangements")]:
            def page(offset, limit):
                args = ({"tool": action, "caller": {"kind": "keeper", "name": "arranger"},
                         "arguments": {"offset": offset}} if name == "lane_call" else
                        {"action": {"kind": action, "project_id": "song", "offset": offset}})
                out = self.framed(name, args, self.protocol.Frame('한글"\n', limit))
                return out["structuredContent"]["result"]
            all_items = page(0, 262144)["items"]
            self.assertEqual(len(all_items), 5)
            partial = {"items": all_items[:3], "total": 5, "offset": 0, "next_offset": 3}
            limit = self.confirmation_size(name, '한글"\n', partial)
            self.assertEqual(page(0, limit), partial)
            first = page(0, limit - 1)
            self.assertEqual(first["items"], all_items[:2])
            self.assertEqual(first["next_offset"], 2)
            # The last cursor is null, not a single decimal digit.
            last = {"items": all_items[2:], "total": 5, "offset": 2, "next_offset": None}
            tail_limit = self.confirmation_size(name, '한글"\n', last)
            self.assertEqual(page(2, tail_limit), last)
            middle = page(2, tail_limit - 1)
            self.assertEqual(middle["next_offset"], 4)
            tail = page(middle["next_offset"], tail_limit - 1)
            self.assertIsNone(tail["next_offset"])
            self.assertEqual(first["items"] + middle["items"] + tail["items"], all_items)
            one = {"items": all_items[:1], "total": 5, "offset": 0, "next_offset": 1}
            too_small = self.confirmation_size(name, '한글"\n', one) - 1
            self.assertEqual(page(0, too_small)["code"], "invalid")

    def test_too_small_an_ack_leaves_the_arrangement_unchanged(self):
        fields = self.selection(instruction="하나" * 88)
        self.keeper_access.KeeperAccess(self.root).set_access("song", "arranger", True)
        record = {**fields, "state": "requested"}
        args = {"action": {"kind": "request_arrangement", **fields}}
        size = self.confirmation_size("lane_operator", self.host_id, record)
        store = self.arrangement_requests.ArrangementRequests(self.root, 262144, None)
        key = {k: fields[k] for k in ("project_id", "request_id")}
        with patch.object(self.server.Worker, "query", return_value=self.studio_reply.confirmed({"notes": []})):
            for delta in (-1, 0):
                out = self.framed("lane_operator", args, self.protocol.Frame(self.host_id, size + delta))
                status = "failed_before_effect" if delta < 0 else "confirmed"
                self.assertEqual(out["structuredContent"]["status"], status)
                current = store.call("get_arrangement", key)
                self.assertEqual(current["status"], status)
                if delta == 0:
                    self.assertEqual(current["result"], record)
        discard = {"action": {"kind": "discard_arrangement", **key}}
        size = self.confirmation_size("lane_operator", self.host_id, {**record, "state": "discarded"})
        out = self.framed("lane_operator", discard, self.protocol.Frame(self.host_id, size - 1))
        self.assertEqual(out["structuredContent"]["status"], "failed_before_effect")
        self.assertEqual(store.call("get_arrangement", key)["result"], record)

    def test_arrangement_meter_and_note_cursors_fit_together_on_later_pages(self):
        fields = self.selection(instruction='가사"\\' * 80)
        key = {k: fields[k] for k in ("project_id", "request_id")}
        notes = [{"tick": i, "velocity": (1 if i < 100 else 127)} for i in range(200)]
        timing = [{"tick": 100 * i, "bpm": 120} for i in range(3)]
        bars = [{"number": i + 1} for i in range(8)]
        def run(action):
            def window(rows, cursor, size):
                start = action.get(cursor, 0)
                return self.keeper_access.page_window(rows[start:start + size], start, len(rows))
            return self.studio_reply.confirmed({"timing": window(timing, "timing_offset", 2),
                                                "bars": window(bars, "bars_offset", 4),
                                                "notes": window(notes, "offset", 100)})
        record = {**fields, "state": "requested"}
        first = {**record, "source": run({})["result"]}
        limit = self.confirmation_size("lane_call", self.host_id, first)
        store = self.arrangement_requests.ArrangementRequests(self.root, limit, run)
        self.assertEqual(store.call("request_arrangement", fields)["status"], "confirmed")
        offset, seen = 100, []
        while offset is not None:
            read = {**key, "offset": offset, "timing_offset": 1, "bars_offset": 4}
            out = store.call("arrangement_source", read, "arranger")["result"]
            self.assertLessEqual(self.confirmation_size("lane_call", self.host_id, out), limit)
            page = out["source"]
            self.assertEqual(page["timing"]["items"], timing[1:])
            self.assertEqual(page["bars"]["items"], bars[4:])
            self.assertEqual(page["notes"]["offset"], offset)
            self.assertTrue(page["notes"]["items"])
            seen.extend(page["notes"]["items"])
            offset = page["notes"]["next_offset"]
        self.assertEqual(seen, notes[100:])

    def test_observation_has_no_write_receipt(self):
        frame = self.protocol.Frame(self.host_id, 262144)
        with patch.object(self.server.Worker, "query", return_value=self.studio_reply.confirmed({"total": 2})):
            view = self.framed("lane_observe", {"binding": {"sources": []}, "sources": []}, frame)
        self.assertFalse(view["isError"])
        self.assertEqual(view["structuredContent"]["coverage"], [])
        self.assertEqual(view["structuredContent"]["rows"][0]["fields"], {"total": 2})

    def test_projection_policy_has_one_numeric_owner(self):
        path = self.root.parent / "projection.toml"
        path.parent.mkdir(parents=True)
        self.assertEqual(self.server.NAME["maxLength"], self.pages.PROJECTION["name_characters"])
        self.assertEqual(self.keeper_access.PAGE_SIZE, self.pages.PROJECTION["rows_per_page"])
        for value in ("true", "0", "-3", "1.5", "'2'", "2\nrows_per_pag = 1"):
            path.write_text("notes_per_page = 2\nname_characters = 8\nrows_per_page = " + value + "\n")
            with self.assertRaises(ValueError):
                self.pages.policy(path)

    def test_every_single_step_of_independent_source_windows_is_deliverable(self):
        # The largest item on each axis occurs at a different offset.
        windows = {"notes": [{"tick": i, "note": ('"\\가' * 40 if i == 12 else "x")} for i in range(14)],
                   "timing": [{"bpm": 11.25, "mark": "나" * 31}, {"bpm": 72}],
                   "bars": [{"n": 1}, {"n": 2, "part": "다" * 85}, {"n": 3}]}
        def one(choices):
            return {name: self.pages.page_window(items[idx:idx + 1], idx, len(items))
                    for (name, items), idx in zip(windows.items(), choices)}
        header = self.studio_reply.confirmed({
            name: {"total": len(items), "offset": 0, "next_offset": None, "items": len(items)}
            for name, items in windows.items()})
        stream = [header, *(item for items in windows.values() for item in items)]
        for n, delta in enumerate((-1, 0)):
            fields = self.selection(n, '노래"\\' * 70)
            record = {**fields, "state": "requested"}
            sizes = [self.confirmation_size("lane_call", self.host_id, {**record, "source": one(indices)})
                     for indices in product(*(range(len(items) + 1) for items in windows.values()))]
            worker = self.server.Worker(SimpleNamespace(node="node", companion=".", project_root=self.root),
                                        max(sizes) + delta)
            process = SimpleNamespace(stdin=BytesIO(), stdout=BytesIO(b"".join(self.protocol.wire(v) for v in stream)))
            worker.process = process
            out = worker.arrangements.call("request_arrangement", fields)
            self.assertEqual(out["status"], "failed_before_effect" if delta < 0 else "confirmed")
            self.assertEqual(process.stdout.read(), b"")
            self.assertTrue(json.loads(process.stdin.getvalue())["check_windows"])
            self.assertGreater(max(sizes), sizes[0])

    def proposed_arrangement(self, apply):
        def query(action):
            if action["kind"] == "validate_phrase":
                return self.studio_reply.confirmed({"channel": 15})
            if action["kind"] == "arrangement_source":
                return self.studio_reply.confirmed({"notes": []})
            self.assertEqual(action["kind"], "apply_phrase")
            return apply(action)

        store = self.arrangement_requests.ArrangementRequests(self.root, 262144, query)
        fields = self.selection(instruction="멜로디" * 90)
        key = {k: fields[k] for k in ("project_id", "request_id")}
        phrase = {**key, "new_part": {"name": "Lute"},
                  "notes": [{"tick": 12, "pitch": 57, "duration": 15, "velocity": 84}]}
        self.assertEqual(store.call("request_arrangement", fields)["status"], "confirmed")
        self.assertEqual(store.call("propose_arrangement", phrase, "arranger")["status"], "confirmed")
        return store, key

    def test_interleaved_application_cannot_reject_an_earlier_save(self):
        saves = []
        def publish(action):
            saves.append(action["draft_part_id"])
            return self.studio_reply.refused("unavailable", "Lost answer", "outcome_unknown")
        other, key = self.proposed_arrangement(publish)
        first = self.arrangement_requests.ArrangementRequests(
            self.root, 262144, lambda _: self.studio_reply.refused("missing", "Project moved"))
        # Enter on a second connection after the durable intent is visible,
        # before the first caller reacquires the write transaction.
        connect = sqlite3.connect
        class Interleaved(sqlite3.Connection):
            def commit(connection):
                super().commit()
                with patch.object(sqlite3, "connect", connect):
                    self.assertEqual(other.call("apply_arrangement", key)["status"], "outcome_unknown")
        with patch.object(sqlite3, "connect", lambda *a, **kw: connect(*a, factory=Interleaved, **kw)):
            answer = first.call("apply_arrangement", key)
        self.assertEqual(len(saves), 1)
        self.assertEqual(answer["status"], "outcome_unknown")
        self.assertEqual(other.call("get_arrangement", key)["result"]["state"], "applying")
        self.assertEqual(other.call("discard_arrangement", key)["result"]["code"], "conflict")

    def test_apply_budget_cannot_cancel_an_uncertain_attempt(self):
        attempts = []
        def publish(action):
            attempts.append(action)
            return self.studio_reply.refused("unavailable", "Lost answer", "outcome_unknown")
        store, key = self.proposed_arrangement(publish)
        args = {"action": {"kind": "apply_arrangement", **key}}
        frame = self.protocol.Frame(self.host_id, 390)
        with patch.object(self.server.Worker, "query") as query:
            refused = self.framed("lane_operator", args, frame)
            self.assertEqual(refused["structuredContent"]["status"], "failed_before_effect")
            self.assertEqual(store.call("get_arrangement", key)["result"]["state"], "proposed")
            self.assertEqual(store.call("apply_arrangement", key)["status"], "outcome_unknown")
            retry = self.framed("lane_operator", args, frame)
            self.assertEqual(retry["structuredContent"]["status"], "outcome_unknown")
            self.assertEqual(store.call("get_arrangement", key)["result"]["state"], "applying")
            query.assert_not_called()
        self.assertEqual(len(attempts), 1)

    def test_revoke_checks_actual_ack_before_persisting(self):
        access = self.keeper_access.KeeperAccess(self.root)
        keeper = "음악" * 32
        access.set_access("song", keeper, True)
        fields = {"project_id": "song", "keeper": keeper, "enabled": False}
        args = {"action": {"kind": "set_keeper_access", **fields}}
        ack = self.studio_reply.tool_reply("lane_operator", {"status": "confirmed", "result": fields})
        rpc_id = '"한\\' * 23
        capacity = len(self.protocol.reply(rpc_id, ack))
        before = self.framed("lane_operator", args, self.protocol.Frame(rpc_id, capacity - 1))
        self.assertTrue(access.allows("song", keeper))
        self.assertEqual(before["structuredContent"]["status"], "failed_before_effect")
        after = self.framed("lane_operator", args, self.protocol.Frame(rpc_id, capacity))
        self.assertEqual(after, ack)
        self.assertFalse(access.allows("song", keeper))

    def test_companion_overflow_reports_the_effect_on_both_ports(self):
        self.keeper_access.KeeperAccess(self.root).set_access("song", "bass", True)
        keeper = {"tool": "music_remove_part", "caller": {"kind": "keeper", "name": "bass"},
                  "arguments": {"project_id": "song", "part_id": "part", "revision": "initial"}}
        operator = {"action": {"kind": "create", "title": "new song"}}
        with patch.object(self.server.Worker, "query",
                          return_value={"status": "confirmed", "result": {"name": "음악" * 96}}) as write:
            frame = self.protocol.Frame("escaped\nid", 384)
            exported = self.framed("lane_call", keeper, frame)
            local = self.framed("lane_operator", operator, frame)
        self.assertEqual(write.call_count, 2)
        self.assertTrue(exported["isError"])
        failure = exported["_meta"]["io.github.jeong-sik/masc.lane.failure"]
        self.assertEqual(failure["effect"], "effect_outcome_unknown")
        self.assertEqual(local["structuredContent"]["status"], "outcome_unknown")

    def test_a_frame_without_an_uncertainty_receipt_cannot_dispatch_a_write(self):
        rpc_id = "small"
        limit = len(self.protocol.reply(rpc_id, self.protocol.MIN_ERROR))
        args = {"action": {"kind": "create", "title": "test"}}
        with patch.object(self.server.Worker, "query", return_value={"status": "confirmed", "result": {}}) as call:
            answer = self.framed("lane_operator", args, self.protocol.Frame(rpc_id, limit))
            call.assert_not_called()
        self.assertTrue(answer["isError"])

    def test_checked_and_decode_json_reject_non_finite_numbers(self):
        schema = {"type": "number"}
        for bad in (float("nan"), float("inf"), float("-inf"), 10**400):
            with self.subTest(checked_value=bad):
                with self.assertRaisesRegex(self.protocol.InvalidInput, "^Invalid gain_db$"):
                    self.server.checked(bad, schema, "gain_db")
        self.assertEqual(self.server.checked(-2.5, schema, "gain_db"), -2.5)
        self.assertEqual(self.server.checked(0, schema, "gain_db"), 0)

        for raw in ('{"gain_db": NaN}', '{"gain_db": Infinity}', '{"gain_db": -Infinity}'):
            with self.subTest(raw=raw):
                with self.assertRaises(json.JSONDecodeError):
                    self.protocol.decode_json(raw)
                with self.assertRaises(json.JSONDecodeError):
                    self.server.decode_json(raw)

    def test_arrangement_calls_handle_nonfinite_and_invalid_input_documents(self):
        arr_store = self.arrangement_requests.ArrangementRequests(
            self.root, 262144, lambda _: {"status": "confirmed", "result": {}}
        )
        arr_store.path.parent.mkdir(mode=0o700, parents=True, exist_ok=True)
        with closing(sqlite3.connect(arr_store.path)) as conn, conn:
            conn.execute("""CREATE TABLE requests (
                seq INTEGER PRIMARY KEY, project TEXT NOT NULL, id TEXT NOT NULL,
                draft_part_id TEXT NOT NULL, document TEXT NOT NULL, UNIQUE(project, id))""")
            conn.execute(
                "INSERT INTO requests(project, id, draft_part_id, document) VALUES (?, ?, ?, ?)",
                ("song-1", "req-nan", "draft-1", '{"state":"requested","bad":NaN}'),
            )
            conn.execute(
                "INSERT INTO requests(project, id, draft_part_id, document) VALUES (?, ?, ?, ?)",
                ("song-1", "req-ok", "draft-2", '{"state":"requested"}'),
            )
        got = arr_store.call("get_arrangement", {"project_id": "song-1", "request_id": "req-nan"})
        self.assertEqual(got["status"], "failed_before_effect")
        self.assertEqual(got["result"]["code"], "unavailable")
        discarded = arr_store.call("discard_arrangement", {"project_id": "song-1", "request_id": "req-nan"})
        self.assertEqual(discarded["status"], "outcome_unknown")
        self.assertEqual(discarded["result"]["code"], "unavailable")
        listed = arr_store.call("list_arrangements", {"project_id": "song-1"})
        self.assertEqual(listed["status"], "failed_before_effect")
        self.assertEqual(listed["result"]["code"], "unavailable")
        with patch.object(
            self.arrangement_requests,
            "decode_json",
            side_effect=self.protocol.InvalidInput("JSON nesting exceeds the decoder limit"),
        ):
            got_invalid = arr_store.call("get_arrangement", {"project_id": "song-1", "request_id": "req-ok"})
            self.assertEqual(got_invalid["status"], "failed_before_effect")
            self.assertEqual(got_invalid["result"]["code"], "unavailable")
            discarded_invalid = arr_store.call("discard_arrangement", {"project_id": "song-1", "request_id": "req-ok"})
            self.assertEqual(discarded_invalid["status"], "outcome_unknown")
            self.assertEqual(discarded_invalid["result"]["code"], "unavailable")
            listed_invalid = arr_store.call("list_arrangements", {"project_id": "song-1"})
            self.assertEqual(listed_invalid["status"], "failed_before_effect")
            self.assertEqual(listed_invalid["result"]["code"], "unavailable")

    def test_worker_close_kills_hung_child_and_ignores_stream_oserror(self):
        options = SimpleNamespace(
            node=Path(sys.executable),
            companion=self.root / "companion.mjs",
            project_root=self.root,
        )
        worker = self.server.Worker(options, 262144)
        hung = subprocess.Popen(
            [sys.executable, "-c", "import time; time.sleep(60)"],
            stdin=subprocess.PIPE,
            stdout=subprocess.PIPE,
        )
        worker.process = hung
        worker.close()
        self.assertIsNone(worker.process)
        self.assertIsNotNone(hung.poll())
        self.assertEqual(hung.returncode, -signal.SIGKILL)

        # OSError while closing stdin/stdout must not prevent closing stdout or waiting.
        calls = []

        class FailingStream:
            def __init__(self, name):
                self.name = name

            def close(self):
                calls.append(("close", self.name))
                raise OSError(f"{self.name} already closed")

        class FakeProcess:
            stdin = FailingStream("stdin")
            stdout = FailingStream("stdout")

            def wait(self, timeout=None):
                calls.append(("wait", timeout))
                return 0

        worker.process = FakeProcess()
        worker.close()
        self.assertIsNone(worker.process)
        self.assertEqual(calls, [("close", "stdin"), ("close", "stdout"), ("wait", 3.0)])


if __name__ == "__main__":
    unittest.main()
