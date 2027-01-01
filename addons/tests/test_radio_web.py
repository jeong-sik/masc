"""Tests for the embedded multi-channel web receiver, installer, and operator CLI.

HTTP tests use aiohttp when installed and skip cleanly on stdlib-only Python CI
environments while always running installer, operator CLI, and static UI checks.
"""

from __future__ import annotations

import ast
import asyncio
import base64
from datetime import datetime
import importlib.util
import io
import json
import os
from pathlib import Path
import shutil
import subprocess
import sys
import tempfile
import tomllib
from typing import TYPE_CHECKING
import unittest
from unittest.mock import Mock, patch
from zoneinfo import ZoneInfo

TESTS_DIR = Path(__file__).resolve().parent
ADDONS_DIR = TESTS_DIR.parent
REPO_ROOT = ADDONS_DIR.parent
RADIO_DIR = ADDONS_DIR / "radio"
for p in (TESTS_DIR, ADDONS_DIR, RADIO_DIR):
    if str(p) not in sys.path:
        sys.path.insert(0, str(p))

from air import AirEngine, LocalPlayback
from models import LiveConfig, PlaybackMode, ReplyDecision, RequestStatus, SegmentKind, TrackSource
from radio_fixture import publication_companion
from radio_page import PLAYER_SCRIPTS
from search import TrackSearcher
from station_breaks import Rotation, StationBreaks, StationClip
from store import RadioStore
from voice import VoiceSynthesizer
import voice_buffer

if TYPE_CHECKING or importlib.util.find_spec("aiohttp") is not None:
    from aiohttp.test_utils import TestClient, TestServer, unused_port
    import web as radio_web
else:
    TestClient = None
    TestServer = None
    unused_port = None
    radio_web = None


def _load_script(name: str):
    path = REPO_ROOT / "scripts" / name
    spec = importlib.util.spec_from_file_location(name.replace("-", "_").removesuffix(".py"), path)
    mod = importlib.util.module_from_spec(spec)
    assert spec and spec.loader
    spec.loader.exec_module(mod)
    return mod


SAMPLE_STATION_TOML = """
[station]
name = "Receiver Test FM"
motto = "Multi-channel receiver tests"
timezone = "Asia/Seoul"
language = "ko"
country = "KR"

[participants]
hosts = ["host-a", "host-b"]
panelists = ["host-b", "guest-c"]

[participants.credits]
host-a = "DJ Alpha"
host-b = "DJ Beta"
guest-c = "Guest Charlie"

[[channels]]
id = "main"
name = "Main Stream"
frequency = "FM 91.9"
default_host = "host-a"

  [[channels.shows]]
  start_hour = 0
  end_hour = 24
  title = "Main All Day"
  host = "host-a"
  panelists = ["host-b", "guest-c"]

[[channels]]
id = "cinema"
name = "Cinema Wave"
frequency = "FM 98.5"

  [[channels.shows]]
  start_hour = 16
  end_hour = 18
  title = "Cinema Scores"
  host = "host-b"
  panelists = ["guest-c"]
"""


class FakeVoice(VoiceSynthesizer):
    async def synthesize(self, speaker: str, words: str, *, key: str = "", language: str = "ko"):
        fname = f"voice_{speaker.replace('-', '_')}_test1234.mp3"
        p = self.audio_dir / fname
        p.write_bytes(b"ID30123456789ABCDEF")
        os.chmod(p, 0o600)
        return fname, 8.0


class InstallerAndCliTests(unittest.TestCase):
    def setUp(self):
        self.installer = _load_script("install-radio.py")
        self.ctl = _load_script("radio-ctl.py")
        # The separate publication tests run the real Git check in a private clone.
        release = patch.object(self.installer, "_release_source", return_value="test-main")
        release.start()
        self.addCleanup(release.stop)

    def _base_args(self, root: Path, data_dir: Path, **overrides):
        ns = self.installer.build_parser().parse_args([
            "--base-path", str(root),
            "--patchbay-worker", publication_companion(root),
            "--masc-port", "8935",
            "--data-dir", str(data_dir),
            "--web-port", "19424",
            "--local-port", "19425",
            "--origin", "https://radio.example.org",
            "--local-channel", "main",
        ])
        for k, v in overrides.items():
            setattr(ns, k, v)
        return ns

    def test_package_ships_every_radio_module_that_a_shipped_module_imports(self):
        # A missing module stops the installed worker at import time, and the CLI start below
        # loads only the receiver. Read imports from the source so lazy imports count too.
        # The worker finds its own folder before addons/, where the installer ships only protocol.py.
        discovered = self.installer.discover_package_files(RADIO_DIR)
        self.assertIn("worker.py", discovered)
        shipped = {RADIO_DIR / name for name in discovered if "/" not in name and name.endswith(".py")}
        shipped.add(ADDONS_DIR / "protocol.py")
        pending, reached = sorted(shipped), set()
        while pending:
            source = pending.pop()
            if source in reached:
                continue
            reached.add(source)
            for node in ast.walk(ast.parse(source.read_text(encoding="utf-8"))):
                if isinstance(node, ast.Import):
                    modules = [alias.name for alias in node.names]
                elif isinstance(node, ast.ImportFrom) and node.level == 0 and node.module:
                    modules = [node.module]
                else:
                    continue
                for module in modules:
                    found = [folder / f"{module.split('.')[0]}.py" for folder in (RADIO_DIR, ADDONS_DIR)]
                    pending.extend(found[:1] if found[0].is_file() else [path for path in found[1:] if path.is_file()])
        self.assertEqual({path.relative_to(ADDONS_DIR) for path in reached - shipped}, set())

    def test_package_names_the_reads_of_its_worker(self):
        from radio_tools import READ_TOOLS

        tools = tomllib.loads((RADIO_DIR / "lane.toml").read_text(encoding="utf-8"))["world"]["tools"]
        self.assertEqual(set(tools["read_tools"]), READ_TOOLS & set(tools["export"]))
        self.assertEqual(tools["callers"], "keeper")

    def test_installer_stages_multichannel_package_and_patchbay_cables(self):
        with tempfile.TemporaryDirectory() as tmp:
            root = Path(tmp) / "ws"
            root.mkdir(mode=0o700)
            (root / ".masc").mkdir(mode=0o700)
            data_dir = Path(tmp) / "radio-data"
            data_dir.mkdir(mode=0o700)
            cfg = data_dir / "station.toml"
            cfg.write_text(SAMPLE_STATION_TOML, encoding="utf-8")
            os.chmod(cfg, 0o600)

            res = self.installer.install_radio(self._base_args(root, data_dir))
            self.assertEqual(res["channels"], ["main", "cinema"])
            self.assertIn("mic-host-a", res["webhooks"])
            self.assertIn("mic-host-b", res["webhooks"])
            self.assertIn("panel-guest-c", res["webhooks"])
            self.assertIn("cue", res["webhooks"])
            self.assertIn("requests", res["webhooks"])

            # Generated TOML files must parse cleanly and be owner-only (0600)
            decl_path = Path(res["declaration_path"])
            patch_path = Path(res["patch_path"])
            manifest_path = Path(res["manifest_path"])
            for p in (decl_path, patch_path, manifest_path):
                self.assertEqual(p.stat().st_mode & 0o077, 0)
            decl = tomllib.loads(decl_path.read_text(encoding="utf-8"))
            patch = tomllib.loads(patch_path.read_text(encoding="utf-8"))
            manifest = tomllib.loads(manifest_path.read_text(encoding="utf-8"))
            self.assertTrue(decl["operator_authority"])
            self.assertIn("mic-host-a", manifest["world"]["outputs"])
            self.assertIn("panel-guest-c", manifest["world"]["outputs"])
            self.assertIn("--local-channel", manifest["command"])
            self.assertNotIn("--dialogue-model", manifest["command"])
            self.assertNotIn("--dialogue-chime", manifest["command"])
            cable_ids = {c["id"] for c in patch["cables"]}
            self.assertIn("mic-host-a", cable_ids)
            self.assertIn("mic-host-b", cable_ids)
            self.assertIn("panel-guest-c", cable_ids)
            self.assertIn("requests-host-a", cable_ids)

            package = manifest_path.parent
            for module in ("public_receiver.py", "receiver_breaks.py"):
                self.assertEqual((package / module).read_bytes(), (RADIO_DIR / module).read_bytes())

            # Start the receiver CLI outside the checkout using only published files.
            if radio_web is not None:
                proc = subprocess.run(
                    [sys.executable, "-B", str(package / "public_receiver.py"), "--help"],
                    cwd=tmp, env={**os.environ, "PYTHONPATH": ""},
                    capture_output=True, text=True, timeout=15,
                )
                self.assertEqual(proc.returncode, 0, proc.stderr)
                for filename, _ in radio_web.STATIC_FILES.values():
                    self.assertEqual((package / "site" / filename).read_bytes(),
                                     (RADIO_DIR / "site" / filename).read_bytes())

            # Idempotent reinstall succeeds on same digest
            res2 = self.installer.install_radio(self._base_args(root, data_dir))
            self.assertEqual(res2["digest"], res["digest"])
            self.assertFalse(res2["changed"])

            # Tampering with staged package fails closed on next install
            (manifest_path.parent / "stray.txt").write_text("tamper", encoding="utf-8")
            with self.assertRaisesRegex(ValueError, "digest"):
                self.installer.install_radio(self._base_args(root, data_dir))

    def test_failed_declaration_write_restores_live_pair(self):
        with tempfile.TemporaryDirectory() as tmp:
            root = Path(tmp)
            (root / ".masc").mkdir(mode=0o700)
            data = root / "data"
            data.mkdir(mode=0o700)
            cfg = data / "station.toml"
            cfg.write_text(SAMPLE_STATION_TOML)
            result = self.installer.install_radio(self._base_args(root, data))
            declaration = Path(result["declaration_path"])
            cables = Path(result["patch_path"])
            old = (declaration.read_bytes(), cables.read_bytes())
            cfg.write_text(SAMPLE_STATION_TOML.replace("host-a", "host-new"))
            plan = self.installer.install_radio(self._base_args(root, data, dry_run=True))
            write = self.installer._atomic_write_private

            def fail_declaration(path, content):
                if path == declaration:
                    raise OSError("unwritable declaration")
                write(path, content)

            with patch.object(self.installer, "_atomic_write_private", side_effect=fail_declaration):
                with self.assertRaises(OSError):
                    self.installer.install_radio(self._base_args(root, data, publish=plan["publish_id"]))
            self.assertEqual((declaration.read_bytes(), cables.read_bytes()), old)

            # The operator's editor doesn't take the deployment lock.
            edit = b"enabled = false\n" + old[0]
            with patch.object(self.installer, "signing_key", side_effect=lambda *a, **k: declaration.write_bytes(edit)):
                with self.assertRaises(ValueError):
                    self.installer.install_radio(self._base_args(root, data, publish=plan["publish_id"]))
            self.assertEqual((declaration.read_bytes(), cables.read_bytes()), (edit, old[1]))

    def test_failed_first_publish_does_not_move_a_live_manifest(self):
        with tempfile.TemporaryDirectory() as tmp:
            root = Path(tmp)
            prior = root / ".masc/packages/radio/prior/lane.toml"
            prior.parent.mkdir(mode=0o700, parents=True)
            prior.write_text('id = "radio"\n')
            actual = prior.resolve(strict=True)
            data = root / "data"
            data.mkdir(mode=0o700)
            (data / "station.toml").write_text(SAMPLE_STATION_TOML)
            with patch.object(self.installer, "signing_key", side_effect=ValueError("key unavailable")):
                with self.assertRaises(ValueError):
                    self.installer.install_radio(self._base_args(root, data))
            self.assertEqual(prior.resolve(strict=True), actual)
            self.assertFalse((root / ".masc/config/lane-addons/radio.toml").exists())
            def edit_roster(*args, **kwargs):
                (data / "station.toml").write_text(SAMPLE_STATION_TOML.replace("host-a", "host-new"))

            with patch.object(self.installer, "signing_key", side_effect=edit_roster):
                with self.assertRaises(ValueError):
                    self.installer.install_radio(self._base_args(root, data))
            self.assertEqual(prior.resolve(strict=True), actual)
            self.assertFalse((root / ".masc/config/lane-addons/radio.toml").exists())

    def test_publisher_resolves_main_inside_lock(self):
        from contextlib import contextmanager

        with tempfile.TemporaryDirectory() as tmp:
            root = Path(tmp)
            (root / ".masc").mkdir(mode=0o700)
            data = root / "data"
            data.mkdir(mode=0o700)
            (data / "station.toml").write_text(SAMPLE_STATION_TOML)
            main = self.installer._release_source
            lock = self.installer._publication_lock

            @contextmanager
            def advanced(*args, **kwargs):
                with lock(*args, **kwargs):
                    main.side_effect = ValueError("origin/main moved while waiting")
                    yield

            with patch.object(self.installer, "_publication_lock", advanced):
                with self.assertRaises(ValueError):
                    self.installer.install_radio(self._base_args(root, data))
            self.assertFalse((root / ".masc/config/lane-addons/radio.toml").exists())

    def test_installed_dialogue_model_reaches_worker(self):
        from worker import build_parser

        with tempfile.TemporaryDirectory() as tmp:
            root = Path(tmp)
            (root / ".masc").mkdir(mode=0o700)
            data = root / "data"
            data.mkdir(mode=0o700)
            (data / "station.toml").write_text(SAMPLE_STATION_TOML, encoding="utf-8")
            (data / "station.toml").chmod(0o600)
            for model in ("runtime", "eleven_flash_v2_5", "eleven_v4_turbo"):
                with self.subTest(model=model):
                    args = self._base_args(root, data, dialogue_model=model, dialogue_chime=True, dry_run=True)
                    preview = self.installer.install_radio(args)
                    args.dry_run = False
                    args.publish = preview["publish_id"]
                    result = self.installer.install_radio(args)
                    cmd = tomllib.loads(Path(result["manifest_path"]).read_text())["command"]
                    argv = [arg.replace("{max_reply_bytes}", "524288") for arg in cmd[cmd.index("worker.py") + 1:]]
                    options = build_parser().parse_args(argv)
                    self.assertEqual(options.dialogue_model, model)
                    self.assertTrue(options.dialogue_chime)

    def test_installer_opts_in_to_one_return_output_per_participant(self):
        with tempfile.TemporaryDirectory() as tmp:
            root = Path(tmp) / "ws"
            root.mkdir(mode=0o700)
            (root / ".masc").mkdir(mode=0o700)
            home = Path(tmp) / "data"
            home.mkdir(mode=0o700)
            station = home / "station.toml"
            station.write_text(SAMPLE_STATION_TOML, encoding="utf-8")
            station.chmod(0o600)
            normal = self.installer.install_radio(self._base_args(root, home))
            self.assertFalse(any(b.startswith("return-") for b in normal["webhooks"]))
            declaration_path = Path(normal["declaration_path"])
            before = declaration_path.read_bytes()
            allocate = self.installer.binding_id
            aliases = {("return", "host-a"): "same-line", ("return", "guest-c"): "same-line"}
            def assign(role, keeper):
                return aliases.get((role, keeper), allocate(role, keeper))
            with patch.object(self.installer, "binding_id", assign), self.assertRaises(ValueError):
                self.installer.install_radio(self._base_args(root, home, steer=True, dry_run=True))
            self.assertEqual(declaration_path.read_bytes(), before)
            plan = self.installer.install_radio(self._base_args(root, home, steer=True, dry_run=True))
            active = self.installer.install_radio(self._base_args(root, home, steer=True, publish=plan["publish_id"]))
            self.assertEqual(active["declaration_path"], normal["declaration_path"])
            doc = tomllib.loads(Path(active["patch_path"]).read_text())
            manifest = tomllib.loads(Path(active["manifest_path"]).read_text())
            hooks = tomllib.loads(Path(active["declaration_path"]).read_text())["webhooks"]
            by_output = {row["output_id"]: row for row in hooks}
            for guest in ("guest-c", "host-b"):
                for output in (f"panel-{guest}", f"return-{guest}"):
                    role = by_output[output]["fork"]
                    self.assertEqual(role, {"kind": "radio_panel", "guest": guest})
                    line, = (cable for cable in doc["cables"] if cable["id"] == output)
                    self.assertEqual(line["to"], f"keeper:{role['guest']}.in.inbox")
            self.assertIn("request_received", manifest["world"]["outputs"])
            self.assertIn("programme_ended", manifest["world"]["outputs"])
            for ordinary in ("cue", "requests", "request_received", "programme_ended", "mic-host-b", "script-host-b",
                             "return-host-a"):
                self.assertNotIn("fork", by_output[ordinary])
            cues = [c for c in doc["cables"] if c["wake"] == "steer"]
            people = ["host-a", "host-b", "guest-c"]
            self.assertCountEqual([c["id"] for c in cues], ["return-" + h for h in people])
            for cue in cues:
                self.assertIn(cue["id"], active["webhooks"])
                self.assertIn(cue["id"], manifest["world"]["outputs"])
                self.assertEqual(cue["to"], f"keeper:{cue['id'][7:]}.in.inbox")
            self.assertTrue(all(c["wake"] == "now" for c in doc["cables"]
                                if c["id"].startswith(("panel-", "mic-"))))
            back = self.installer.install_radio(self._base_args(root, home, dry_run=True))
            restored = self.installer.install_radio(self._base_args(root, home, publish=back["publish_id"]))
            self.assertEqual(normal["digest"], restored["digest"])

    def test_steer_upgrade_preserves_reviewers_and_return_routes_once(self):
        with tempfile.TemporaryDirectory() as tmp:
            root = Path(tmp) / "ws"
            (root / ".masc").mkdir(mode=0o700, parents=True)
            root.chmod(0o700)
            home = Path(tmp) / "data"
            home.mkdir(mode=0o700)
            station = home / "station.toml"
            station.write_text(SAMPLE_STATION_TOML, encoding="utf-8")
            station.chmod(0o600)
            def install(**options):
                return self.installer.install_radio(self._base_args(root, home, **options))

            patch_path = Path(install(review_to=["keeper:first.in.inbox"])["patch_path"])
            manual = patch_path.read_text().replace("keeper:first.in.inbox", "keeper:second.in.inbox")
            manual += '\n# Drain a return before replacing its receiver.\n[[cables]]\nid = "draining"\n'
            manual += 'from = "addon:radio/radio.out.return-host-a"\nto = "keeper:host-a.in.inbox"\n'
            manual += 'wake = "now"\nwhen = "any"\nexclude_actor = false\n'
            patch_path.write_text(manual)
            plan = install(steer=True, dry_run=True)
            self.assertEqual(patch_path.read_text(), manual)
            self.assertFalse(plan["patch_preserved"])
            published = install(steer=True, publish=plan["publish_id"])
            self.assertEqual(published["patch_toml"], plan["patch_toml"])
            self.assertTrue(published["patch_toml"].startswith(manual))
            original = tomllib.loads(manual)["cables"]
            cables = tomllib.loads(patch_path.read_text())["cables"]
            self.assertEqual(cables[:len(original)], original)
            self.assertCountEqual([(c["from"], c["to"], c["wake"]) for c in cables[len(original):]], [
                ("addon:radio/radio.out.return-host-b", "keeper:host-b.in.inbox", "steer"),
                ("addon:radio/radio.out.return-guest-c", "keeper:guest-c.in.inbox", "steer"),
            ])
            # The same planned return can intentionally wake its recipient differently.
            planned = self.installer._Cable("new", "addon:radio/radio.out.return-guest-d",
                                            "keeper:guest-d.in.inbox", "now")
            more = self.installer._add_cables(manual, [planned])
            self.assertEqual(tomllib.loads(more)["cables"][-1]["wake"], "now")
            repeat = install(steer=True, dry_run=True)
            self.assertTrue(repeat["patch_preserved"])
            self.assertEqual(repeat["patch_toml"], published["patch_toml"])

            patch_path.write_text(manual.replace('id = "draining"', 'id = "return-host-b"'))
            with self.assertRaisesRegex(ValueError, "return-host-b"):
                install(steer=True, dry_run=True)

    def test_installer_preserves_venv_symlink_handles_dotted_names_and_clean_dry_run(self):
        with tempfile.TemporaryDirectory() as tmp:
            root = Path(tmp) / "ws"
            root.mkdir(mode=0o700)
            (root / ".masc").mkdir(mode=0o700)
            data_dir = Path(tmp) / "radio-data"
            data_dir.mkdir(mode=0o700)
            dotted_toml = SAMPLE_STATION_TOML.replace('"host-a"', '"dj.alpha"').replace('"guest-c"', '"Guest.Upper"')
            cfg = data_dir / "station.toml"
            cfg.write_text(dotted_toml, encoding="utf-8")
            os.chmod(cfg, 0o600)

            # Simulate venv/bin/python symlink pointing to real sys.executable
            venv_bin = Path(tmp) / "fake-venv" / "bin"
            venv_bin.mkdir(parents=True, mode=0o700)
            venv_py = venv_bin / "python"
            venv_py.symlink_to(Path(sys.executable).resolve())

            # Dry run creates NO packages, secrets, or config files
            dry = self.installer.install_radio(self._base_args(root, data_dir, python=str(venv_py), dry_run=True))
            self.assertFalse((root / ".masc" / "packages").exists())
            self.assertFalse((root / ".masc" / "secrets").exists())
            self.assertFalse((root / ".masc" / "config").exists())

            # Real install preserves venv symlink path AND produces valid dot-free lowercase bindings
            res = self.installer.install_radio(self._base_args(root, data_dir, python=str(venv_py)))
            manifest = tomllib.loads(Path(res["manifest_path"]).read_text(encoding="utf-8"))
            declaration = tomllib.loads(Path(res["declaration_path"]).read_text(encoding="utf-8"))
            patch_doc = tomllib.loads(Path(res["patch_path"]).read_text(encoding="utf-8"))
            guest_line, = (cable for cable in patch_doc["cables"] if cable["to"] == "keeper:Guest.Upper.in.inbox")
            bound, = (item for item in declaration["webhooks"] if item["output_id"] == guest_line["id"])
            self.assertEqual(bound["fork"], {"kind": "radio_panel", "guest": "Guest.Upper"})
            self.assertEqual(manifest["command"][0], str(venv_bin.resolve() / "python"))
            for wh in res["webhooks"]:
                self.assertNotIn(".", wh)
                self.assertEqual(wh, wh.lower())
                self.assertLessEqual(len(wh), 63)

    def test_installer_rejects_injection_symlinks_and_bad_permissions(self):
        with tempfile.TemporaryDirectory() as tmp:
            root = Path(tmp) / "ws"
            root.mkdir(mode=0o700)
            (root / ".masc").mkdir(mode=0o700)
            data_dir = Path(tmp) / "radio-data"
            data_dir.mkdir(mode=0o700)
            cfg = data_dir / "station.toml"
            cfg.write_text(SAMPLE_STATION_TOML, encoding="utf-8")
            os.chmod(cfg, 0o600)

            for bad_slug in ("../escape", 'radio"\n[evil]', "RadioCaps", "a" * 65):
                with self.assertRaises(ValueError):
                    self.installer.install_radio(self._base_args(root, data_dir, installation=bad_slug))

            for bad_origin in ("http://public.example.org", "javascript:alert(1)", "https://user:pw@example.org"):
                with self.assertRaises(ValueError):
                    self.installer.install_radio(self._base_args(root, data_dir, origin=bad_origin))

            for bad_port in (0, 70000):
                with self.assertRaises(ValueError):
                    self.installer.install_radio(self._base_args(root, data_dir, masc_port=bad_port))

            # Symlinked data_dir rejected
            link_data = Path(tmp) / "link-data"
            link_data.symlink_to(data_dir)
            with self.assertRaises(ValueError):
                self.installer.install_radio(self._base_args(root, link_data))

            # Missing station.toml and dangling symlink inside --data-dir fail closed
            empty_data = Path(tmp) / "empty-data"
            empty_data.mkdir(mode=0o700)
            with self.assertRaises(OSError):
                self.installer.install_radio(self._base_args(root, empty_data, dry_run=True))
            (empty_data / "station.toml").symlink_to(Path(tmp) / "does-not-exist.toml")
            with self.assertRaises(OSError):
                self.installer.install_radio(self._base_args(root, empty_data, dry_run=True))

            # --config-dir names the declaration directory and --dry-run validates an existing config_dir
            other_cfg = root / "other-cfg"
            dry_other = self.installer.install_radio(
                self._base_args(root, data_dir, dry_run=True, config_dir=other_cfg))
            self.assertEqual(
                Path(dry_other["declaration_path"]),
                other_cfg.resolve() / "lane-addons" / "radio.toml",
            )
            # Group/world-writable permissions on existing config_dir fail even under --dry-run
            other_cfg.mkdir(mode=0o700)
            os.chmod(other_cfg, 0o775)
            with self.assertRaisesRegex(ValueError, "owner-controlled"):
                self.installer.install_radio(
                    self._base_args(root, data_dir, dry_run=True, config_dir=other_cfg))
            other_cfg.rmdir()
            other_cfg.symlink_to(Path(tmp))
            with self.assertRaisesRegex(ValueError, "symlink"):
                self.installer.install_radio(
                    self._base_args(root, data_dir, dry_run=True, config_dir=other_cfg))
            other_cfg.unlink()

            # World-readable key file rejected
            key_file = data_dir / "el.key"
            key_file.write_text("sk_test_1234567890", encoding="utf-8")
            os.chmod(key_file, 0o644)
            with self.assertRaises(ValueError):
                self.installer.install_radio(self._base_args(root, data_dir, elevenlabs_key_file=key_file))

            # Symlinked packages dir rejected
            (root / ".masc" / "packages").symlink_to(Path(tmp))
            with self.assertRaises(OSError):
                self.installer.install_radio(self._base_args(root, data_dir))

    def test_radio_ctl_auditions_exactly_one_model_to_a_new_private_file(self):
        import io

        with tempfile.TemporaryDirectory() as tmp:
            dest = Path(tmp) / "sample.mp3"
            args = self.ctl.build_parser().parse_args([
                "--base-path", tmp, "--masc-port", "8935", "voice-preview", "--speaker", "radio.dj",
                "--revision", "a" * 64, "--model", "qwen", "--voice", "night", "--output", str(dest),
            ])
            client = Mock()
            client.invoke.side_effect = [
                {"state": "pending", "preview_id": "b" * 64},
                {"state": "pending"},
                {"state": "ready", "audio_base64": base64.b64encode(b"fixture").decode(), "seconds": 1.0},
            ]
            with patch.object(self.ctl.sys, "stdin", io.StringIO("가" * 80 + " 더 있어요")):
                with self.assertRaises(self.ctl.RadioCtlError):
                    self.ctl._audition(client, args)
            client.invoke.assert_not_called()
            with patch.object(self.ctl.sys, "stdin", io.StringIO("안녕하세요")), patch.object(self.ctl.time, "sleep"):
                self.ctl._audition(client, args)
                with self.assertRaises(self.ctl.RadioCtlError):
                    self.ctl._audition(client, args)
            self.assertEqual(dest.read_bytes(), b"fixture")
            actions = [call.args[1] for call in client.invoke.call_args_list]
            self.assertEqual([a["action"] for a in actions], ["preview", "preview_result", "preview_result"])
            self.assertEqual(actions[0]["route"], {"model": "qwen", "voice": "night"})
            self.assertFalse(actions[0]["allow_paid"])

    def test_radio_ctl_timeout_also_covers_the_workspace_probe(self):
        def probe(cmd, *, timeout, **kwargs):
            if timeout < 12:
                raise self.ctl.operator_client.subprocess.TimeoutExpired(cmd, timeout)
            return json.dumps({"server_answers": True, "status": "other_workspace"}).encode()

        with tempfile.TemporaryDirectory() as tmp, \
             patch.object(self.ctl.operator_client.subprocess, "check_output", side_effect=probe), \
             patch.object(self.ctl.operator_client, "read_session_cookie") as cookie, patch.object(self.ctl.operator_client, "HTTPConnection") as http:
            with self.assertRaisesRegex(self.ctl.RadioCtlError, "timed out"):
                self.ctl.RadioOperatorClient(Path(tmp), 8935, timeout=5)
            with self.assertRaisesRegex(self.ctl.RadioCtlError, "different workspace"):
                self.ctl.RadioOperatorClient(Path(tmp), 8935, timeout=45)
            cookie.assert_not_called()
            http.assert_not_called()

    def test_radio_ctl_session_and_input_hardening(self):
        with tempfile.TemporaryDirectory() as tmp:
            base = Path(tmp) / "ws"
            auth = base / ".masc" / "auth"
            auth.mkdir(parents=True, mode=0o700)
            os.chmod(base / ".masc", 0o700)
            sess = auth / "local-operator.session"
            sess.write_text("op." + "a" * 64 + "\n", encoding="utf-8")
            os.chmod(sess, 0o600)
            self.assertEqual(self.ctl.operator_client.read_session_cookie(base), "op." + "a" * 64)

            # RadioOperatorClient MUST verify workspace identity BEFORE loading or sending cookie
            wrong_owner = json.dumps({"server_answers": True, "status": "other_workspace"}).encode("utf-8")
            with patch.object(self.ctl.operator_client.subprocess, "check_output", return_value=wrong_owner), \
                 patch.object(self.ctl.operator_client, "read_session_cookie") as mock_cookie, \
                 patch.object(self.ctl.operator_client, "HTTPConnection") as mock_http:
                with self.assertRaisesRegex(self.ctl.RadioCtlError, "different workspace"):
                    self.ctl.RadioOperatorClient(base, 8935)
                mock_cookie.assert_not_called()
                mock_http.assert_not_called()

            # Loose permission rejected
            os.chmod(sess, 0o644)
            with self.assertRaises(self.ctl.RadioCtlError):
                self.ctl.operator_client.read_session_cookie(base)

            # Symlink session file rejected
            sess.unlink()
            real = auth / "real.sess"
            real.write_text("op." + "a" * 64, encoding="utf-8")
            os.chmod(real, 0o600)
            sess.symlink_to(real)
            with self.assertRaises(OSError):
                self.ctl.operator_client.read_session_cookie(base)

            with self.assertRaises(self.ctl.RadioCtlError):
                self.ctl._slug("../bad", "installation")
            with self.assertRaises(self.ctl.RadioCtlError):
                self.ctl.operator_client._port(0)

    def test_radio_ctl_response_size_limit(self):
        self.assertEqual(self.ctl.operator_client.MAX_RESPONSE_BYTES, 32 * 1024 * 1024)
        client = object.__new__(self.ctl.RadioOperatorClient)
        client.port = 8935
        client.timeout = 10
        client.headers = {}

        def make_conn(payload: bytes, read_sizes: list[int]):
            class FakeResponse:
                status = 200

                def __enter__(self):
                    return self

                def __exit__(self, *_exc):
                    return False

                def read(self, size: int = -1) -> bytes:
                    read_sizes.append(size)
                    return payload if size < 0 else payload[:size]

            class FakeConnection:
                def __init__(self, *_args, **_kwargs):
                    pass

                def request(self, *_args, **_kwargs):
                    pass

                def getresponse(self):
                    return FakeResponse()

                def close(self):
                    pass

            return FakeConnection

        large_valid = json.dumps({"ok": True, "pad": "a" * (2 * 1024 * 1024 + 1024)}).encode("utf-8")
        self.assertGreater(len(large_valid), 2 * 1024 * 1024)
        accepted_reads: list[int] = []
        with patch.object(self.ctl.operator_client, "HTTPConnection", make_conn(large_valid, accepted_reads)):
            parsed = client.http("/api/v1/lane-addons")
        self.assertTrue(parsed["ok"])
        self.assertEqual(len(parsed["pad"]), 2 * 1024 * 1024 + 1024)
        self.assertEqual(accepted_reads, [self.ctl.operator_client.MAX_RESPONSE_BYTES + 1])

        oversized = b"x" * (self.ctl.operator_client.MAX_RESPONSE_BYTES + 1)
        rejected_reads: list[int] = []
        with patch.object(self.ctl.operator_client, "HTTPConnection", make_conn(oversized, rejected_reads)):
            with self.assertRaisesRegex(self.ctl.RadioCtlError, "response exceeded size limit"):
                client.http("/api/v1/lane-addons")
        self.assertEqual(rejected_reads, [self.ctl.operator_client.MAX_RESPONSE_BYTES + 1])

    def _run_ctl(self, server, *command):
        args = ["radio-ctl", "--base-path", "/work", "--masc-port", "8935", *command]
        with (patch.object(sys, "argv", args), patch.object(self.ctl, "RadioOperatorClient", return_value=server),
              patch.object(self.ctl.os, "umask"), patch("builtins.print") as output):
            self.ctl.main()
        return json.loads(output.call_args.args[0])

    def test_redispatch_targets_the_observed_script_revision_and_delivery(self):
        server = Mock()
        server.invoke.return_value = {"state": "in_review"}
        self._run_ctl(server, "redispatch-script", "--script-id", "copy", "--revision", "2",
                      "--delivery-id", "outgoing")
        server.invoke.assert_called_once_with("radio_script_redispatch", {
            "script_id": "copy", "revision": 2, "delivery_id": "outgoing",
        })

    def test_inventory_request_reissue_keeps_the_observed_channel_and_delivery(self):
        server = Mock()
        receipt = {"delivery_id": "e" * 64, "retained_at": 11}
        curation = {"curator": "desk", "deadline": 30, "retained_request": receipt}
        server.invoke.return_value = {
            "now": 12, "station": {"timezone": "Asia/Seoul"},
            "channel": {"id": "night", "music_reserve": {"curation": curation}},
        }
        request = self._run_ctl(server, "editorial", "--channel", "night")["channel"]["reserve_request"]
        self.assertEqual(request, {**receipt, "curator": "desk", "deadline": 30})
        curation.pop("retained_request")
        curation["offer"] = {"note": "private"}
        self.assertEqual(self._run_ctl(server, "editorial", "--channel", "night")["channel"], {"id": "night"})
        self._run_ctl(server, "redispatch-reserve", "--channel", "night", "--delivery-id", request["delivery_id"])
        server.invoke.assert_called_with("radio_configure", {
            "action": "redispatch_reserve", "channel_id": "night", "delivery_id": receipt["delivery_id"],
        })

    def test_editorial_reads_keep_channels_and_private_work_separate(self):
        server = Mock()
        overview = {
            "id": "cinema", "active_host": None,
            "station_calendar": {"ready": True, "eligible": {"campaign": 2}},
            "news": {"config_error": False, "refresh": None, "leads": []},
        }
        server.invoke.return_value = {
            "now": 1234, "station": {"timezone": "Asia/Seoul", "broadcast": {"media": {"total": 3}}},
            "channel": {**overview, "recent": [{"text": "private"}], "queued": [{"text": "draft"}]},
        }
        result = self._run_ctl(server, "editorial", "--channel", "cinema")
        server.invoke.assert_called_once_with("radio_status", {"channel": "cinema"})
        self.assertEqual(result, {"now": 1234, "timezone": "Asia/Seoul", "channel": overview})
        # A worker without a forecast does not claim to have checked future months.
        self.assertNotIn("months", result["channel"]["station_calendar"])
        self.assertNotIn("enabled", result["channel"])

    def test_editorial_distinguishes_disabled_from_a_channel_without_a_host(self):
        server = Mock()
        for enabled in (False, True):
            with self.subTest(enabled=enabled):
                channel = {"id": "main", "active_host": None, "enabled": enabled,
                           "news": {"leads": [{"id": "saved"}]}}
                server.invoke.return_value = {
                    "now": 1234, "station": {"timezone": "Asia/Seoul"}, "channel": channel,
                }
                result = self._run_ctl(server, "editorial", "--channel", "main")
                self.assertEqual(result["channel"], channel)

    def test_editorial_rejects_a_status_for_another_channel(self):
        server = Mock()
        server.invoke.return_value = {
            "now": 1234, "station": {"timezone": "Asia/Seoul"},
            "channel": {"id": "cinema", "news": {"leads": []}},
        }
        with self.assertRaises(SystemExit) as refused:
            self._run_ctl(server, "editorial", "--channel", "main")
        self.assertEqual(refused.exception.code, 1)
        server.invoke.assert_called_once_with("radio_status", {"channel": "main"})

    def test_editorial_reads_forward_page_and_story_identity(self):
        server = Mock()
        edition, item = "e" * 64, "a" * 64
        page = {"items": [{"kind": "campaign"}], "next_offset": 20, "edition": edition}
        server.invoke.return_value = page
        self.assertEqual(self._run_ctl(server, "calendar", "--channel", "main", "--month", "2027-01",
                                      "--edition", edition, "--offset", "10", "--limit", "10"), page)
        server.invoke.assert_called_once_with("radio_newsroom", {
            "action": "calendar", "channel": "main", "month": "2027-01", "edition": edition,
            "offset": 10, "limit": 10,
        })
        server.reset_mock()
        server.invoke.return_value = {"item_id": item, "state": "checking"}
        result = self._run_ctl(server, "news-source", "--channel", "main", "--item-id", item)
        server.invoke.assert_called_once_with("radio_newsroom", {
            "action": "read_source", "channel": "main", "item_id": item,
        })
        self.assertEqual(result, server.invoke.return_value)

    def test_private_headlines_check_channel_without_airing(self):
        server = Mock()
        page = {"channel": "main", "sections": {}}
        server.invoke.return_value = page
        self.assertEqual(self._run_ctl(server, "news-headlines", "--channel", "main"), page)
        server.invoke.assert_called_once_with("radio_newsroom", {"action": "headlines", "channel": "main"})
        server.invoke.return_value = {**page, "channel": "cinema"}
        with self.assertRaises(SystemExit) as refused:
            self._run_ctl(server, "news-headlines", "--channel", "main")
        self.assertEqual(refused.exception.code, 1)

    def test_news_leads_forward_the_selection_and_check_the_response(self):
        server = Mock()
        edition = "b" * 64
        page = {"channel": "main", "status": "pending", "edition": edition, "leads": []}
        server.invoke.return_value = page
        self.assertEqual(self._run_ctl(server, "news-leads", "--channel", "main"), page)
        server.invoke.assert_called_once_with("radio_newsroom", {
            "action": "leads", "channel": "main", "status": "pending",
        })
        server.reset_mock()
        server.invoke.return_value = {**page, "status": "approved"}
        result = self._run_ctl(server, "news-leads", "--channel", "main", "--status", "approved",
                               "--offset", "10", "--limit", "5", "--edition", edition)
        self.assertEqual(result, server.invoke.return_value)
        server.invoke.assert_called_once_with("radio_newsroom", {
            "action": "leads", "channel": "main", "status": "approved",
            "offset": 10, "limit": 5, "edition": edition,
        })
        for other in ({"channel": "cinema"}, {"status": "approved"}):
            server.invoke.return_value = {**page, **other}
            with self.assertRaises(SystemExit) as refused:
                self._run_ctl(server, "news-leads", "--channel", "main")
            self.assertEqual(refused.exception.code, 1)

    def test_site_assets_and_js_player_behavior(self):
        css = (RADIO_DIR / "site" / "dial.css").read_text(encoding="utf-8")
        html = (RADIO_DIR / "site" / "index.html").read_text(encoding="utf-8")
        self.assertIn("[hidden]", css)
        self.assertIn("display: none !important", css)
        self.assertIn('id="vu-meter"', html)
        self.assertIn('id="channels"', html)

        node = shutil.which("node")
        if node is None:
            return
        # Executable state-machine verification for P1 #3, P2 #3, P2 #4, P2 #5
        harness = r"""
const fs = require("fs");
const vm = require("vm");
const assert = require("assert");

function runPlayerTest() {
  const els = new Map();
  const makeEl = (id) => {
    const el = {
      id,
      hidden: false,
      textContent: "",
      width: 240,
      height: 20,
      children: [],
      classList: { toggle() {}, remove() {}, add() {} },
      getContext: () => ({ clearRect() {}, fillRect() {}, fillStyle: "" }),
      appendChild(c) { this.children.push(c); els.set(c.id, c); return c; },
    };
    els.set(id, el);
    return el;
  };
  ["vu-meter", "vu-mode", "vu-db", "yt-stage", "yt-player", "hear", "tune"].forEach(makeEl);

  let audioState = "suspended";
  let startedCount = 0;
  let resumePromise = new Promise(() => {}); // Never resolves without gesture!
  let resumeCalls = 0;
  let abortedSignals = [];
  let ytStopCalls = 0;
  let ytDestroyCalls = 0;
  let ytInstances = [];

  class FakeAudioContext {
    get state() { return audioState; }
    get currentTime() { return 0; }
    createGain() { return { gain: { value: 1, setValueAtTime() {} }, connect() {} }; }
    createAnalyser() { return { fftSize: 256, smoothingTimeConstant: 0.65, connect() {}, getByteTimeDomainData() {} }; }
    createBufferSource() {
      return {
        buffer: null,
        connect() {},
        start() { startedCount += 1; },
        stop() {},
        disconnect() {},
      };
    }
    decodeAudioData(buf, ok) { ok({ duration: 10 }); }
    resume() { resumeCalls += 1; return resumePromise; }
  }

  class FakeYTPlayer {
    constructor(target, opts) {
      this.target = target;
      this.opts = opts;
      ytInstances.push(this);
      els.delete("yt-player"); // Simulate YT replacing #yt-player with iframe
    }
    loadVideoById(arg) { this.lastLoad = arg; }
    setVolume() {}
    mute() {}
    unMute() {}
    isMuted() { return false; }
    playVideo() {}
    stopVideo() { ytStopCalls += 1; }
    destroy() { ytDestroyCalls += 1; }
  }

  const timers = new Map();
  let nextTimerId = 1;
  const ctx = {
    window: null,
    document: {
      getElementById: (id) => els.get(id) || null,
      createElement: (tag) => ({ id: "", tagName: tag, src: "", async: false }),
      head: { appendChild() {} },
    },
    performance: { now: () => 1000 },
    AbortController,
    Uint8Array,
    Math,
    Number,
    Promise,
    Error,
    fetch: async (url, init) => {
      if (init && init.signal) {
        init.signal.addEventListener("abort", () => abortedSignals.push(url));
      }
      return { ok: true, status: 200, arrayBuffer: async () => new ArrayBuffer(16) };
    },
    AudioContext: FakeAudioContext,
    YT: { Player: FakeYTPlayer, PlayerState: { PLAYING: 1, ENDED: 0 } },
    setTimeout: (fn, ms) => { const id = nextTimerId++; timers.set(id, { fn, ms }); return id; },
    clearTimeout: (id) => { timers.delete(id); },
    requestAnimationFrame: () => 0,
    addEventListener() {},
    location: { origin: "https://radio.example.org" },
  };
  ctx.window = ctx;
  for (const script of process.argv.slice(1)) vm.runInNewContext(fs.readFileSync(script, "utf8"), ctx);

  return (async () => {
    const P = ctx.window.RadioPlayer;
    assert.strictEqual(P.toggleTune(), true);
    const voiceOnAir = {
      state: "live",
      playing: { id: "seg-v1", kind: "voice", elapsed: 1.0, audio_url: "/voice/voice_a_12345678.mp3" },
    };
    P.sync(voiceOnAir, 0);
    await new Promise((r) => setTimeout(r, 20));
    // P1 #3: suspended AudioContext must NOT hang playVoice, must show #hear, must NOT call src.start
    assert.strictEqual(startedCount, 0, "must not start BufferSource while suspended");
    assert.strictEqual(els.get("hear").hidden, false, "hearBtn must be visible while suspended");

    // User clicks #hear -> resume resolves -> unmuteNow re-syncs and starts voice!
    audioState = "running";
    resumePromise = Promise.resolve();
    P.unmuteNow();
    await new Promise((r) => setTimeout(r, 20));
    assert.strictEqual(startedCount, 1, "unmuteNow must resync and start voice");
    assert.strictEqual(els.get("hear").hidden, true);

    // P2 #5: YT init timeout destroys p and restores #yt-player mount
    const trackOnAir = {
      state: "live",
      playing: { id: "seg-t1", kind: "track", elapsed: 5.0, track: { video: "dQw4w9WgXcQ" } },
    };
    P.sync(trackOnAir, 0);
    await new Promise((r) => setTimeout(r, 10));
    assert.strictEqual(ytInstances.length, 1);
    assert.strictEqual(ytInstances[0].opts.playerVars.origin, "https://radio.example.org");
    // Fire the 10000ms init timeout
    for (const [id, t] of [...timers.entries()]) {
      if (t.ms === 10000) { timers.delete(id); t.fn(); }
    }
    await new Promise((r) => setTimeout(r, 10));
    assert.strictEqual(ytDestroyCalls, 1, "timed-out YT player must be destroyed");
    assert.ok(els.get("yt-player"), "#yt-player mount must be restored after init timeout");

    // Retry succeeds on restored mount; verify post-init onError bounded 1 retry + fallback button
    P.sync(trackOnAir, 0);
    await new Promise((r) => setTimeout(r, 10));
    assert.strictEqual(ytInstances.length, 2);
    const p2 = ytInstances[1];
    p2.opts.events.onReady();
    await new Promise((r) => setTimeout(r, 10));
    assert.strictEqual(p2.lastLoad.videoId, "dQw4w9WgXcQ");

    // First post-init error clears activeSegId for 1 retry and hides ytBlockTimer
    p2.opts.events.onError();
    assert.strictEqual(els.get("hear").hidden, true, "first retry should not yet show fallback");
    P.sync(trackOnAir, 1.0); // Retry triggers!
    await new Promise((r) => setTimeout(r, 10));
    // Second post-init error for same segment exhausts retry and unhides fallback button
    p2.opts.events.onError();
    assert.strictEqual(els.get("hear").hidden, false, "exhausted retry must unhide #hear");

    // Late onStateChange(PLAYING) after stopAll must stop YouTube instead of playing over Stop!
    P.stop();
    const stopsBefore = ytStopCalls;
    p2.opts.events.onStateChange({ data: 1 });
    assert.strictEqual(ytStopCalls, stopsBefore + 1, "late PLAYING after stop must call stopVideo");
  })();
}

runPlayerTest().then(() => console.log("PLAYER_JS_OK")).catch((e) => { console.error(e); process.exit(1); });
"""
        proc = subprocess.run(
            [node, "-e", harness, *map(str, PLAYER_SCRIPTS)],
            check=True, capture_output=True, text=True, timeout=15,
        )
        self.assertIn("PLAYER_JS_OK", proc.stdout)

        # Executable app.js verification: out-of-order /on-air polls never rewind & network failure stops + resyncs
        app_harness = r"""
const fs = require("fs");
const vm = require("vm");
const assert = require("assert");

async function runAppTest() {
  const els = new Map();
  const makeEl = (id) => {
    const el = {
      id,
      hidden: false,
      disabled: false,
      value: "",
      textContent: "",
      href: "",
      dataset: {},
      style: {},
      classList: { toggle() {}, remove() {}, add() {} },
      setAttribute() {},
      getAttribute() { return null; },
      appendChild() {},
      addEventListener() {},
    };
    els.set(id, el);
    return el;
  };
  [
    "channels", "shows", "playlist", "more", "progress-fill", "time-elapsed", "time-total",
    "live-pill", "live-state", "channel-freq", "show-title", "show-meta",
    "rc-enjoy", "rc-music", "rc-talk", "ext-link", "np-text", "relay-source", "np-kind", "np-speaker", "np-title",
    "up-next-wrap", "up-next", "station-name", "station-motto", "tune", "hear", "volume", "volume-pct",
    "mute", "req-query", "req-track-id", "req-video", "discover-results", "request-form",
    "request-submit", "req-feedback", "req-listener", "req-note",
  ].forEach(makeEl);

  const syncCalls = [];
  let stopCalls = 0;
  const interruptions = [];
  let onAirIntervalFn = null;
  let onAirCallCount = 0;
  let resolvePoll1 = null;
  let unavailable = false;
  let song = null;
  let cabinet = null;

  const makeOnAir = (segId, title) => ({
    channel: { id: "main", name: "Main", frequency: "FM 91.9" },
    state: "live",
    show: { title: "Show", start: 100 },
    playing: { id: segId, kind: "voice", title, duration: 10, elapsed: 1 },
    up_next: [],
    reactions: {},
  });

  const ctx = {
    window: null,
    document: {
      title: "",
      getElementById: (id) => els.get(id) || makeEl(id),
      querySelectorAll: () => [],
      createElement: () => makeEl("_dyn_" + Math.random()),
    },
    location: { search: "", href: "http://127.0.0.1:19425/" },
    history: { replaceState() {} },
    URL,
    URLSearchParams,
    AbortController,
    Date,
    Math,
    Number,
    String,
    Array,
    Set,
    JSON,
    Promise,
    Error,
    encodeURIComponent,
    setTimeout,
    clearTimeout,
    setInterval: (fn, ms) => { if (ms === 3000) onAirIntervalFn = fn; return 1; },
    RadioNacre: { create: () => ({ show(seen) { cabinet = seen; }, progress() {} }), stamp: () => null },
    RadioPlayer: {
      setOnTrackEnded(fn) { this.ended = fn; },
      setOnProviderRetry(fn) { this.retry = fn; },
      sync: (data, drift, opts) => syncCalls.push({ segId: data.playing && data.playing.id, opts }),
      stop: opts => { stopCalls += 1; interruptions.push(opts?.interrupted); },
    },
    fetch: (path, init) => {
      if (path.startsWith("/station")) {
        return Promise.resolve({
          ok: true, status: 200,
          json: async () => ({ station: { name: "Test FM", motto: "" }, selected_channel: "main", channels: [], schedule: [] }),
        });
      }
      if (path.startsWith("/playlist")) {
        return Promise.resolve({ ok: true, status: 200, json: async () => ({ items: [], next_before: null }) });
      }
      if (path.startsWith("/on-air")) {
        onAirCallCount += 1;
        if (unavailable) return Promise.resolve({ ok: false, status: unavailable });
        if (song) return Promise.resolve({ ok: true, status: 200, json: async () => song });
        if (onAirCallCount === 1) {
          // Slow poll #1 (seg A) — resolves AFTER poll #2 (seg B)!
          return new Promise((resolve) => {
            resolvePoll1 = () => resolve({ ok: true, status: 200, json: async () => makeOnAir("seg-A", "Old A") });
          });
        }
        if (onAirCallCount === 2) {
          return Promise.resolve({ ok: true, status: 200, json: async () => makeOnAir("seg-B", "New B") });
        }
        if (onAirCallCount === 3 || onAirCallCount === 4) {
          return Promise.reject(new Error("network down"));
        }
        return Promise.resolve({ ok: true, status: 200, json: async () => makeOnAir("seg-B", "Recovered B") });
      }
      return Promise.resolve({ ok: true, status: 200, json: async () => ({}) });
    },
  };
  ctx.window = ctx;
  vm.runInNewContext(fs.readFileSync(process.argv[1], "utf8"), ctx);
  await new Promise((r) => setTimeout(r, 20));
  assert.ok(onAirIntervalFn, "3s on-air interval must be registered");
  assert.ok(resolvePoll1, "initial poll #1 must be in flight");

  // Trigger poll #2 (fast seg-B), then resolve stale poll #1 (seg-A) late!
  await onAirIntervalFn();
  resolvePoll1();
  await new Promise((r) => setTimeout(r, 20));
  assert.strictEqual(els.get("np-title").textContent, "New B", "stale poll #1 must NOT overwrite seg-B");
  assert.deepStrictEqual(syncCalls.map((c) => c.segId), ["seg-B"], "stale poll #1 must NOT rewind RadioPlayer");

  // With push disconnected each response can take longer than a poll.
  // A newer poll may win, but starting it cannot starve an earlier answer.
  const regularFetch = ctx.fetch;
  const lagging = [];
  ctx.fetch = (path, options) => {
    if (!path.startsWith("/on-air")) return regularFetch(path, options);
    return new Promise(resolve => {
      const reply = (id, now, remaining) => {
        const data = makeOnAir(id, id);
        data.playing.remaining = remaining;
        resolve({ ok: true, status: 200, json: async () => ({ ...data, now }) });
      };
      const fail = status => resolve({ ok: false, status });
      lagging.push({ reply, fail, signal: options.signal });
    });
  };
  const slow1 = onAirIntervalFn();
  const slow2 = onAirIntervalFn();
  const extra = onAirIntervalFn();
  lagging[0].reply("slow-1");
  await slow1;
  assert.strictEqual(syncCalls.at(-1).segId, "slow-1", "an arriving response must reach the deck");
  assert.ok(!lagging[0].signal.aborted);
  assert.strictEqual(lagging.length, 2, "leave room for other station requests on this connection");
  lagging[1].reply("slow-2");
  await Promise.all([slow2, extra]);
  assert.strictEqual(syncCalls.at(-1).segId, "slow-2");

  // End of the current song makes earlier snapshots stale even if a
  // periodic refresh is still reading the body.
  const pending = onAirIntervalFn();
  const handoff = ctx.RadioPlayer.ended();
  assert.ok(lagging[2].signal.aborted);
  lagging[2].reply("ended-song");
  await pending;
  assert.strictEqual(syncCalls.at(-1).segId, "slow-2");
  lagging[3].reply("next-voice");
  await handoff;
  assert.strictEqual(syncCalls.at(-1).segId, "next-voice");

  // The second HTTP request can be observed earlier by the broadcaster.
  const left = onAirIntervalFn();
  const right = onAirIntervalFn();
  lagging[4].reply("live", 140);
  await left;
  lagging[5].reply("earlier", 125);
  await right;
  assert.strictEqual(syncCalls.at(-1).segId, "live");

  // A broken connection must eventually release both read slots. Delivering
  // a late response after its deadline must not replace the recovered audio.
  const timeouts = new Map();
  const originalTimer = ctx.setTimeout, originalClear = ctx.clearTimeout;
  ctx.setTimeout = fn => { timeouts.set(fn, fn); return fn; };
  ctx.clearTimeout = id => timeouts.delete(id);
  const lost = [onAirIntervalFn(), onAirIntervalFn()];
  for (const expire of Array.from(timeouts.values())) expire();
  await Promise.all(lost);
  ctx.setTimeout = originalTimer;
  ctx.clearTimeout = originalClear;
  assert.ok(lagging[6].signal.aborted && lagging[7].signal.aborted);
  assert.strictEqual(els.get("live-state").textContent, "RECONNECTING");
  const after = onAirIntervalFn();
  lagging[8].reply("after-timeout", 170);
  await after;
  lagging[6].reply("late-one", 150);
  lagging[7].reply("late-two", 160);
  await new Promise(resolve => setImmediate(resolve));
  assert.strictEqual(syncCalls.at(-1).segId, "after-timeout");
  assert.strictEqual(syncCalls.at(-1).opts?.force, true);

  function poll() {
    const done = onAirIntervalFn();
    return { ...lagging.at(-1), done };
  }

  // The tail of a delayed observation estimates a handoff. It must not
  // cancel the newer, already travelling first words of the next speaker.
  const tail = poll();
  const intro = poll();
  ctx.setTimeout = fn => { timeouts.set(fn, fn); return fn; };
  ctx.clearTimeout = id => { if (!timeouts.delete(id)) originalClear(id); };
  tail.reply("ending", 180, 0.25);
  await tail.done;
  assert.strictEqual(timeouts.size, 1);
  for (const tick of Array.from(timeouts.values())) tick();
  const follow = lagging.at(-1);
  intro.reply("first-words", 183);
  await intro.done;
  assert.ok(!intro.signal.aborted);
  assert.strictEqual(syncCalls.at(-1).segId, "first-words");
  follow.reply("first-words", 184);
  await new Promise(resolve => setImmediate(resolve));
  ctx.setTimeout = originalTimer;
  ctx.clearTimeout = originalClear;

  // An older answer cannot turn a more recent 503 into a recovery.
  const earlier = poll();
  const error = poll();
  error.fail(503);
  await error.done;
  earlier.reply("previous", 181);
  await earlier.done;
  const again = poll();
  again.fail(503);
  await again.done;
  assert.strictEqual(els.get("live-state").textContent, "RECONNECTING");
  const returned = poll();
  returned.reply("current", 201);
  await returned.done;
  assert.strictEqual(syncCalls.at(-1).opts?.force, true);

  for (const status of [400, 404]) {
    const stale = poll();
    const current = poll();
    const before = stopCalls;
    stale.fail(status);
    await stale.done;
    const count = lagging.length;
    onAirIntervalFn();
    assert.strictEqual(lagging.length, count, "let the pending channel check finish");
    current.reply("still-here", 202);
    await current.done;
    assert.strictEqual(stopCalls, before, "stale channel error cannot retune the receiver");
    assert.ok(!current.signal.aborted);
    assert.strictEqual(syncCalls.at(-1).segId, "still-here");
  }

  // A provider error needs a fresh position, without cancelling the
  // in-flight response that may already contain the next speaker.
  const speech = poll();
  const count = lagging.length;
  const retry = ctx.RadioPlayer.retry();
  assert.strictEqual(lagging.length, count + 1);
  assert.ok(!speech.signal.aborted);
  speech.reply("voice-after-song", 211);
  await speech.done;
  lagging.at(-1).reply("stale-song", 210);
  await retry;
  assert.strictEqual(syncCalls.at(-1).segId, "voice-after-song");
  ctx.fetch = regularFetch;

  // Two consecutive /on-air network failures must stop stale playback and show RECONNECTING
  const stopsBefore = stopCalls;
  await onAirIntervalFn();
  await onAirIntervalFn();
  assert.strictEqual(stopCalls, stopsBefore + 1, "consecutive /on-air failures must stop playback");
  assert.strictEqual(els.get("live-state").textContent, "RECONNECTING");
  assert.deepStrictEqual([cabinet.live, cabinet.now], [false, -1], "a lost station is not on air in the cabinet");

  // Recovery forces live resync
  await onAirIntervalFn();
  assert.strictEqual(syncCalls[syncCalls.length - 1].opts && syncCalls[syncCalls.length - 1].opts.force, true);
  assert.deepStrictEqual([cabinet.live, cabinet.now], [true, 0]);

  // In a station break the receiver answers "live" for its own music.
  song = { ...makeOnAir("bridge", "Interval"), continuity: true };
  await onAirIntervalFn();
  assert.strictEqual(els.get("live-state").textContent, "ON AIR");
  assert.equal(els.get("relay-source").hidden, false);
  assert.equal(els.get("relay-source").textContent, "BACKUP");
  assert.notEqual(els.get("np-kind").textContent, "", "the player still names the kind of item");
  assert.deepStrictEqual([cabinet.live, cabinet.now], [false, -1], "a break names no programme on air");

  // A single stale snapshot leaves the deck running. Reopening it would interrupt the same song.
  song = makeOnAir("song-C", "On air");
  song.playing = { id: "song-C", kind: "track", duration: 180, elapsed: 12,
    track: { audio_url: "/track/local:sample01" } };
  await onAirIntervalFn();
  assert.equal(els.get("relay-source").hidden, true, "the producer is back");
  const playing = syncCalls.length;
  const stops = stopCalls;
  unavailable = 503;
  await onAirIntervalFn();
  unavailable = false;
  song = { ...song, playing: { ...song.playing, elapsed: 18 } };
  await onAirIntervalFn();
  assert.strictEqual(stopCalls, stops);
  assert.strictEqual(syncCalls.length, playing + 1);
  assert.strictEqual(syncCalls.at(-1).segId, "song-C");
  assert.ok(!syncCalls.at(-1).opts?.force, "one 503 must not restart a playing song");
  assert.strictEqual(syncCalls.at(-1).opts?.retryNetwork, true);
  await onAirIntervalFn();
  assert.ok(!syncCalls.at(-1).opts?.retryNetwork);

  // The receiver owns the cut for an already playing station interval.
  // Losing the relay should keep all of its credit until the deck stops.
  song = { ...song, continuity: true };
  await onAirIntervalFn();
  assert.equal(els.get("relay-source").hidden, false);
  const grace = [];
  ctx.RadioPlayer.keepStationAudio = opts => { grace.push(opts?.grace); return true; };
  els.get("np-title").textContent = "Credited interval";
  unavailable = 530;
  await onAirIntervalFn();
  await onAirIntervalFn();
  assert.strictEqual(stopCalls, stops);
  assert.strictEqual(els.get("live-state").textContent, "RECONNECTING");
  assert.deepStrictEqual(grace, [true, false]);
  assert.strictEqual(els.get("np-title").textContent, "Credited interval");
  assert.equal(els.get("relay-source").hidden, false, "the credited file is still playing");
  assert.strictEqual(els.get("up-next-wrap").hidden, true);
  unavailable = 403;
  await onAirIntervalFn();
  assert.strictEqual(stopCalls, stops + 1);
  assert.strictEqual(interruptions.at(-1), false);
  assert.strictEqual(els.get("np-title").textContent, "");
  assert.equal(els.get("relay-source").hidden, true, "a refusal retires the credit");
  ctx.RadioPlayer.keepStationAudio = () => false;
  unavailable = 503;
  await onAirIntervalFn();
  assert.strictEqual(interruptions.at(-1), true);

  // A channel link can receive its first programme before the station
  // configuration. Hold the latter independently of both clocks.
  for (const step of ["same", "expired", "cut", "retired", "interrupted", "fallback", "different"]) {
    let release, polls = 0, tick = 0, configured = false, hide;
    const station = new Promise(resolve => { release = resolve; });
    const synced = [], shown = [], timeouts = [];
    const opening = {
      ...ctx, location: { search: "?ch=main", href: "http://127.0.0.1/?ch=main" },
      performance: { now: () => tick }, setInterval() {},
      setTimeout(fn, ms) { timeouts.push(ms); return timeouts.length; }, clearTimeout() {},
      addEventListener(name, fn) { if (name === "pagehide") hide = fn; },
      RadioPlayer: { isTuned: () => false, stop() {},
        sync(data, delay) { synced.push([data.playing.id, delay, configured]); } },
      RadioStudioWatch: {
        configure(channel) { configured = channel === "main"; },
        observe(data) { if (data) shown.push(data.title); },
      },
      async fetch(path) {
        let value = { items: [] };
        if (path.startsWith("/station")) {
          await station;
          value = { selected_channel: "main", station: { name: "Test FM" }, schedule: [],
            channels: [{ id: "main", name: "Main", state: "live", playing_id: step === "cut" ? "B" : "A" }] };
        } else if (path.startsWith("/on-air")) {
          polls++;
          if (polls === 1 && step === "interrupted") throw new TypeError("First read lost");
          value = polls === 1 ? makeOnAir("A", "Opening") : makeOnAir("B", "New");
          value.playing.remaining = step === "expired" && polls === 1 ? 0.3 : 9;
          if (polls === 1 && step === "fallback") value.continuity = true;
          if (polls === 1 && step === "different") value.channel.id = "other";
        }
        return { ok: true, status: 200, json: async () => value };
      },
    };
    opening.window = opening;
    vm.runInNewContext(fs.readFileSync(process.argv[1], "utf8"), opening);
    await new Promise(resolve => setImmediate(resolve));
    assert.equal(polls, 1);
    assert.deepStrictEqual([synced, shown], [[], []]);
    if (step === "retired") hide();
    tick = 350;
    release();
    await new Promise(resolve => setImmediate(resolve));
    if (step === "retired") {
      assert.deepStrictEqual([polls, synced, shown], [1, [], []]);
    } else if (step === "same") {
      assert.deepStrictEqual([polls, synced, shown], [1, [["A", 0.35, true]], ["Opening"]]);
      assert.ok(timeouts.includes(8830), "waiting for the station cannot move the handover");
    } else {
      assert.deepStrictEqual([polls, synced, shown], [2, [["B", 0, true]], ["New"]], step);
    }
  }
}

runAppTest().then(() => console.log("APP_JS_OK")).catch((e) => { console.error(e); process.exit(1); });
"""
        proc2 = subprocess.run(
            [node, "-e", app_harness, str(RADIO_DIR / "site" / "app.js")],
            capture_output=True, text=True, timeout=15,
        )
        self.assertEqual(proc2.returncode, 0, proc2.stderr)
        self.assertIn("APP_JS_OK", proc2.stdout)

    def test_receiver_transitions(self):
        node = shutil.which("node")
        if node is None:
            self.skipTest("node is not installed")
        subprocess.run(
            [node, "--test", *map(str, sorted((TESTS_DIR / "radio_player").glob("*.test.cjs"))),
             str(TESTS_DIR / "radio_report.test.cjs")],
            check=True, timeout=15,
        )

    def test_cabinet_past_programmes_and_song_notes(self):
        node = shutil.which("node")
        if node is None:
            self.skipTest("node is not installed")
        subprocess.run([node, "--test", str(TESTS_DIR / "radio_nacre.test.cjs"),
                        str(TESTS_DIR / "radio_replay.test.cjs"),
                        str(TESTS_DIR / "radio_notes.test.cjs")], check=True, timeout=15)

    def test_voice_onset_catchup_track_ended_and_off_schedule_ui(self):
        node = shutil.which("node")
        if node is None:
            self.skipTest("node is not installed")

        player_harness = r"""
const fs = require("fs");
const vm = require("vm");
const assert = require("assert");

async function run() {
  const els = new Map();
  const makeEl = (id, hidden = false) => {
    const el = {
      id,
      hidden,
      textContent: "",
      width: 240,
      height: 20,
      children: [],
      classList: { toggle() {}, remove() {}, add() {} },
      getContext: () => ({ clearRect() {}, fillRect() {}, fillStyle: "" }),
      appendChild(c) { this.children.push(c); els.set(c.id, c); return c; },
    };
    els.set(id, el);
    return el;
  };
  ["vu-meter", "vu-mode", "vu-db", "yt-stage", "yt-player", "tune"].forEach((id) => makeEl(id, false));
  makeEl("hear", true);

  // Build synthetic PCM buffer: 1.0s silence followed by speech at 1.0s..16.0s (sampleRate 1000Hz)
  const sr = 1000;
  const pcm = new Float32Array(16 * sr);
  for (let i = sr; i < pcm.length; i += 1) pcm[i] = 0.2;
  const fakeDecoded = {
    duration: 16.0,
    sampleRate: sr,
    getChannelData: () => pcm,
  };

  let audioState = "suspended";
  let resolveResume = null;
  let resumeCalls = 0;
  const started = [];
  const ytInstances = [];

  class FakeAudioContext {
    get state() { return audioState; }
    get currentTime() { return 10.0; }
    createGain() { return { gain: { value: 1, setValueAtTime() {} }, connect() {} }; }
    createAnalyser() { return { fftSize: 256, smoothingTimeConstant: 0.65, connect() {}, getByteTimeDomainData() {} }; }
    createBufferSource() {
      const rateEvents = [];
      const src = {
        buffer: null,
        playbackRate: { setValueAtTime(val, t) { rateEvents.push({ val, t }); } },
        onended: null,
        connect() {},
        start(when, offset) { started.push({ when, offset, rateEvents, src }); },
        stop() {},
        disconnect() {},
      };
      return src;
    }
    decodeAudioData(buf, ok) { ok(fakeDecoded); }
    resume() {
      resumeCalls += 1;
      return new Promise((resolve) => {
        if (audioState === "running") { resolve(); return; }
        resolveResume = () => { audioState = "running"; resolve(); };
      });
    }
  }

  class FakeYTPlayer {
    constructor(target, opts) {
      this.opts = opts;
      ytInstances.push(this);
    }
    loadVideoById(arg) { this.lastLoad = arg; }
    setVolume() {}
    mute() {}
    unMute() {}
    isMuted() { return false; }
    playVideo() {}
    stopVideo() {}
    destroy() {}
  }

  const ctx = {
    window: null,
    document: {
      getElementById: (id) => els.get(id) || null,
      createElement: (tag) => ({ id: "", tagName: tag, src: "", async: false }),
      head: { appendChild() {} },
    },
    performance: { now: () => 1000 },
    AbortController,
    Uint8Array,
    Float32Array,
    Math,
    Number,
    Promise,
    Error,
    fetch: async () => ({ ok: true, status: 200, arrayBuffer: async () => new ArrayBuffer(16) }),
    AudioContext: FakeAudioContext,
    YT: { Player: FakeYTPlayer, PlayerState: { PLAYING: 1, ENDED: 0 } },
    setTimeout: () => 1,
    clearTimeout: () => {},
    requestAnimationFrame: () => 0,
    addEventListener() {},
    location: { origin: "https://radio.example.org" },
  };
  ctx.window = ctx;
  for (const script of process.argv.slice(1)) vm.runInNewContext(fs.readFileSync(script, "utf8"), ctx);

  const P = ctx.window.RadioPlayer;
  let endedCount = 0;
  P.setOnTrackEnded(() => { endedCount += 1; });
  P.toggleTune();

  // 1) Suspended AudioContext: #hear starts hidden=true, must unhide immediately without hanging,
  //    then auto-resync + play when resume() resolves on its own.
  P.sync({
    state: "live",
    playing: { id: "seg-v0", kind: "voice", elapsed: 0.4, audio_url: "/voice/voice_resume01.mp3" },
  }, 0);
  await new Promise((r) => setTimeout(r, 20));
  assert.strictEqual(started.length, 0);
  assert.strictEqual(els.get("hear").hidden, false, "#hear must unhide when suspended");
  resolveResume();
  await new Promise((r) => setTimeout(r, 20));
  assert.strictEqual(started.length, 1, "auto-resync must play voice once AudioContext resumes");
  assert.strictEqual(els.get("hear").hidden, true, "#hear must hide again on auto-resume");

  // 2) YouTube track -> ENDED fires onTrackEndedCb
  P.sync({
    state: "live",
    playing: { id: "seg-t1", kind: "track", elapsed: 195, track: { video: "dQw4w9WgXcQ" } },
  }, 0);
  await new Promise((r) => setTimeout(r, 10));
  ytInstances[0].opts.events.onReady();
  await new Promise((r) => setTimeout(r, 10));
  ytInstances[0].opts.events.onStateChange({ data: 0 });
  assert.strictEqual(endedCount, 1, "YT.PlayerState.ENDED must invoke onTrackEndedCb");

  // 3) Song -> voice ment arriving 2.6s past start (1.68s past 0.92s onset):
  //    must start at speech onset (0.92s) with gentle catch-up rate (1.03x-1.06x) -> 1.0x!
  P.sync({
    state: "live",
    playing: { id: "seg-v2", kind: "voice", elapsed: 2.6, audio_url: "/voice/voice_onset002.mp3" },
  }, 0);
  await new Promise((r) => setTimeout(r, 20));
  assert.strictEqual(started.length, 2);
  const s2 = started[1];
  assert.ok(s2.offset >= 0.90 && s2.offset <= 0.95, `expected onset ~0.92s, got ${s2.offset}`);
  assert.strictEqual(s2.when, 10.0);
  assert.strictEqual(s2.rateEvents.length, 2);
  assert.ok(s2.rateEvents[0].val >= 1.03 && s2.rateEvents[0].val <= 1.06);
  assert.strictEqual(s2.rateEvents[1].val, 1.0);
  assert.ok(s2.rateEvents[1].t > 10.0);

  // Natural end of voice clip also triggers onTrackEndedCb
  s2.src.onended();
  assert.strictEqual(endedCount, 2, "natural voice end must invoke onTrackEndedCb");

  // 4) Mid-ment late join (elapsed 7.5s, > 4s past onset) must NOT rewind to onset
  P.sync({
    state: "live",
    playing: { id: "seg-v3", kind: "voice", elapsed: 7.5, audio_url: "/voice/voice_late0003.mp3" },
  }, 0);
  await new Promise((r) => setTimeout(r, 20));
  assert.strictEqual(started.length, 3);
  assert.ok(started[2].offset >= 7.45, `late join must stay near 7.5s, got ${started[2].offset}`);
  assert.strictEqual(started[2].rateEvents.length, 0);
}

run().then(() => console.log("ONSET_PLAYER_OK")).catch((e) => { console.error(e); process.exit(1); });
"""
        proc_p = subprocess.run(
            [node, "-e", player_harness, *map(str, PLAYER_SCRIPTS)],
            check=True, capture_output=True, text=True, timeout=15,
        )
        self.assertIn("ONSET_PLAYER_OK", proc_p.stdout)

        app_harness = r"""
const fs = require("fs");
const vm = require("vm");
const assert = require("assert");

async function run(tuned, scenario = null) {
  const els = new Map();
  const makeEl = (id) => {
    const classes = new Set();
    const el = {
      id,
      hidden: false,
      disabled: false,
      value: "",
      _tc: "",
      get textContent() { return this._tc; },
      set textContent(v) { this._tc = String(v); if (this._tc === "") this.children.length = 0; },
      className: "",
      href: "",
      dataset: {},
      style: {},
      children: [],
      classList: {
        toggle(c, on) { if (on) classes.add(c); else classes.delete(c); },
        remove(...cs) { cs.forEach((c) => classes.delete(c)); },
        add(...cs) { cs.forEach((c) => classes.add(c)); },
        contains(c) { return classes.has(c); },
      },
      setAttribute() {},
      getAttribute() { return null; },
      appendChild(c) { this.children.push(c); return c; },
      addEventListener() {},
    };
    els.set(id, el);
    return el;
  };
  [
    "channels", "shows", "schedule-heading", "playlist", "more", "progress-fill", "time-elapsed", "time-total",
    "live-pill", "live-state", "channel-freq", "show-title", "show-meta",
    "rc-enjoy", "rc-music", "rc-talk", "ext-link", "np-text", "np-kind", "np-speaker", "np-title",
    "up-next-wrap", "up-next", "station-name", "station-motto", "tune", "hear", "volume", "volume-pct",
    "mute", "req-query", "req-track-id", "req-video", "discover-results", "request-form",
    "request-submit", "req-feedback", "req-listener", "req-note",
  ].forEach(makeEl);

  const scheduledTimeouts = new Set();
  const takeTimer = (why) => {
    assert.strictEqual(scheduledTimeouts.size, 1, why);
    const [next] = scheduledTimeouts;
    scheduledTimeouts.delete(next);
    return next;
  };
  let onTrackEnded = null;
  let onAirCalls = 0;

  const onAirResponses = [
    // Poll 1: off-schedule channel
    {
      channel: { id: "cinema", name: "Cinema", frequency: "FM 98.5", schedule_mode: "scheduled", on_schedule: false },
      state: "off_schedule",
      show: null,
      next_show: { start_hour: 16, end_hour: 18, title: "Cinema Scores" },
      playing: null,
      up_next: [],
      reactions: {},
    },
    // Poll 2: live track nearing end (remaining 1.2s) -> tight handoverTimer at 1380ms
    {
      channel: { id: "main", name: "Main", frequency: "FM 91.9", schedule_mode: "scheduled", on_schedule: true },
      state: "live",
      show: { title: "Evening", start: 100, start_hour: 18, end_hour: 20 },
      playing: { id: "seg-t1", kind: "track", title: "Song", duration: 180, elapsed: 178.8, remaining: 1.2 },
      up_next: [{ id: "seg-v1", kind: "voice", speaker: "DJ", title: "DJ", duration: 12 }],
      reactions: {},
    },
    // Poll 3: remaining 0.0 (awaiting server tick) -> tight 220ms retry timer
    {
      channel: { id: "main", name: "Main", frequency: "FM 91.9", schedule_mode: "scheduled", on_schedule: true },
      state: "live",
      show: { title: "Evening", start: 100, start_hour: 18, end_hour: 20 },
      playing: { id: "seg-t1", kind: "track", title: "Song", duration: 180, elapsed: 180.0, remaining: 0.0 },
      up_next: [{ id: "seg-v1", kind: "voice", speaker: "DJ", title: "DJ", duration: 12 }],
      reactions: {},
    },
    // The old row has now expired, but the station has not started its successor.
    {
      channel: { id: "main", name: "Main", frequency: "FM 91.9", schedule_mode: "scheduled", on_schedule: true },
      state: "waiting",
      playing: null,
      up_next: tuned ? [{ id: "seg-v1", kind: "voice", speaker: "DJ", title: "DJ", duration: 2 }] : [],
      reactions: {},
    },
  ];

  const ctx = {
    window: null,
    document: {
      title: "",
      getElementById: (id) => els.get(id) || makeEl(id),
      querySelectorAll: () => [],
      createElement: () => makeEl("_dyn_" + Math.random()),
    },
    location: { search: "?ch=cinema", href: "http://127.0.0.1:19425/?ch=cinema" },
    history: { replaceState() {} },
    URL,
    URLSearchParams,
    AbortController,
    Date,
    Math,
    Number,
    String,
    Array,
    Set,
    JSON,
    Promise,
    Error,
    encodeURIComponent,
    setTimeout: (fn, ms) => {
      const task = { fn, ms };
      scheduledTimeouts.add(task);
      return task;
    },
    clearTimeout: task => scheduledTimeouts.delete(task),
    setInterval: () => 1,
    RadioPlayer: {
      setOnTrackEnded: (fn) => { onTrackEnded = fn; },
      isTuned: () => tuned,
      sync: () => {},
      stop: () => {},
    },
    fetch: (path) => {
      if (path.startsWith("/station")) {
        return Promise.resolve({
          ok: true, status: 200,
          json: async () => ({
            station: { name: "Radio 24", motto: "" },
            selected_channel: "cinema",
            channels: [{
              id: "cinema", name: "Cinema", frequency: "FM 98.5",
              schedule_mode: "scheduled", on_schedule: false, state: "off_schedule",
              show_title: null, show_hours: null,
              next_show: { start_hour: 16, end_hour: 18, title: "Cinema Scores" },
            }],
            schedule: [{ start: 1, end: 2, start_hour: 16, end_hour: 18, title: "Cinema Scores", credit: "Sangsu" }],
          }),
        });
      }
      if (path.startsWith("/playlist")) {
        return Promise.resolve({ ok: true, status: 200, json: async () => ({ items: [], next_before: null }) });
      }
      if (path.startsWith("/on-air")) {
        const body = onAirResponses[Math.min(onAirCalls, onAirResponses.length - 1)];
        onAirCalls += 1;
        return Promise.resolve({ ok: true, status: 200, json: async () => body });
      }
      return Promise.resolve({ ok: true, status: 200, json: async () => ({}) });
    },
  };
  ctx.window = ctx;
  const stream = {};
  if (scenario?.startsWith("push")) ctx.EventSource = class {
    addEventListener(kind, callback) { stream[kind] = callback; }
    close() {}
  };
  vm.runInNewContext(fs.readFileSync(process.argv[1], "utf8"), ctx);
  await new Promise((r) => setTimeout(r, 20));

  // Verify off_schedule UI rendering
  assert.strictEqual(els.get("live-state").textContent, "OFF SCHEDULE");
  assert.ok(els.get("live-pill").classList.contains("is-off-schedule"));
  assert.strictEqual(els.get("schedule-heading").textContent, "Schedule · Cinema");
  assert.ok(els.get("show-meta").textContent.includes("16:00-18:00"));
  assert.ok(els.get("np-title").textContent.includes("Cinema Scores"));
  const chBtn = els.get("channels").children[0];
  assert.ok(chBtn.className.includes("is-off-schedule"));
  assert.strictEqual(chBtn.children[3].textContent, "OFF HRS");
  assert.ok(chBtn.children[2].children[1].textContent.includes("Next 16:00-18:00"));

  // No push or periodic snapshot arrives during the entire short introduction.
  const heard = [];
  if (scenario === "receiver") {
    // The receiver serves its next ID on demand, without a playout tick.
    // The display rounds a 1.203125 s tail down to 1.20, and a clipped
    // signoff's last four milliseconds down to 0.
    const ends = [101.203125, 101.20703125];
    let now = 100;
    let first, release, pending;
    ctx.performance = { now: () => (now - 100) * 1000 };
    ctx.RadioPlayer.sync = data => { heard.push(data.playing?.id); };
    const fetch = ctx.fetch;
    ctx.fetch = (path, options) => {
      if (!path.startsWith("/on-air")) return fetch(path, options);
      const which = ends.findIndex(end => end > now);
      const playing = which < 0 ? null : {
        id: "break-" + which, kind: "spot", title: "ID", ends_at: ends[which],
        remaining: Math.round((ends[which] - now) * 100) / 100,
      };
      const body = { ...onAirResponses[0], continuity: true, now, state: playing ? "live" : "off_schedule", playing };
      const reply = { ok: true, status: 200, json: async () => body };
      if (which === 0) first = reply;
      if (which === 1) {
        if (release) return Promise.resolve(first);
        pending = options.signal;
        return new Promise(resolve => { release = () => resolve(reply); });
      }
      return Promise.resolve(reply);
    };
    await onTrackEnded();
    for (const end of ends) {
      const next = takeTimer("the relay must check the end even without a player callback");
      const boundary = Math.ceil((end - now) * 1000);
      if (next.ms <= boundary) {
        now += next.ms / 1000;
        next.fn();
        if (end === ends[0]) {
          // A late audio callback gets the stale ID while the cut's read
          // is bringing back its successor. Neither replay nor lose a clip.
          assert.ok(release);
          await onTrackEnded({ finishedVoiceId: "break-0" });
          assert.ok(!pending.aborted);
          release();
        }
        await new Promise(resolve => setImmediate(resolve));
      }
    }
    assert.deepStrictEqual(heard, ["break-0", "break-1", undefined]);
    assert.strictEqual(scheduledTimeouts.size, 0);
    return;
  }
  const extend = scenario === "extended";
  if (scenario) {
    let elapsed = 0;
    ctx.performance = { now: () => elapsed };
    Object.assign(onAirResponses[1].playing, { elapsed: 164, remaining: 16, ends_at: 180 });
    onAirResponses[1].up_next = [];
    onAirResponses.splice(2, 0, {
      ...onAirResponses[1],
      playing: { ...onAirResponses[1].playing, remaining: extend ? 90 : 4, ends_at: extend ? 266 : 180 },
    });
    onAirResponses[3].playing = {
      id: "brief", kind: "voice", title: "DJ", speaker: "DJ", duration: 3.9, elapsed: 0.2, remaining: 3.7,
    };
    ctx.RadioPlayer.sync = data => { heard.push(data.playing?.id); elapsed = 15000; };
  }
  // Simulate a provider yielding control to the live clock.
  assert.strictEqual(typeof onTrackEnded, "function");
  onTrackEnded();
  await new Promise((r) => setTimeout(r, 20));
  assert.strictEqual(onAirCalls, 2);
  assert.strictEqual(scheduledTimeouts.size, 1, "the read deadline must be cleared before the handover");
  const [t1] = scheduledTimeouts;
  if (scenario) {
    assert.ok(t1, "a live track needs a boundary read even before the next voice is announced");
    const cut = onAirResponses[1].playing.remaining;
    assert.ok(t1.ms >= cut * 1000 && t1.ms < (cut + onAirResponses[3].playing.duration) * 1000);
    onTrackEnded();
    await new Promise(resolve => setImmediate(resolve));
    assert.strictEqual(onAirCalls, 3);
    const next = takeTimer("only the current handover remains");
    if (extend) {
      assert.notStrictEqual(next, t1);
      t1.fn(); // Already dispatched when the old timer was cancelled.
      assert.strictEqual(onAirCalls, 3);
    } else {
      assert.strictEqual(next, t1);
    }
    if (scenario.startsWith("push")) {
      const fireCue = () => {
        const cues = [...scheduledTimeouts].filter(timer => timer.ms === 150);
        assert.strictEqual(cues.length, 1);
        scheduledTimeouts.delete(cues[0]);
        cues[0].fn();
      };
      const fetch = ctx.fetch;
      let release;
      const reads = [];
      ctx.fetch = (url, opts) => {
        if (!url.startsWith("/on-air")) return fetch(url, opts);
        reads.push(opts.signal);
        return new Promise(resolve => {
          release = () => {
            ctx.fetch = fetch;
            if (["push-failure", "push-again", "push-queue"].includes(scenario)) resolve({ ok: false, status: 503 });
            else if (scenario === "push-late") resolve({ ok: true, json: async () => onAirResponses[2] });
            else resolve(fetch(url, opts));
          };
        });
      };
      stream.cue({data: JSON.stringify({reason: "segment_start"})});
      fireCue();
      next.fn();
      assert.strictEqual(reads.length, 1);
      assert.ok(!reads[0].aborted, "the predicted handover must leave the actual cue read alive");
      if (scenario === "push-again" || scenario === "push-queue") {
        const previous = release;
        const reason = scenario === "push-queue" ? "station_buffer" : "segment_start";
        stream.cue({data: JSON.stringify({reason})});
        fireCue();
        assert.strictEqual(reads.length, 2);
        previous();
        await new Promise(resolve => setImmediate(resolve));
        assert.ok(!reads[1].aborted, "a superseded cue must not interrupt the new one");
      }
      release();
    } else {
      next.fn();
    }
    await new Promise(resolve => setImmediate(resolve));
    assert.deepStrictEqual(heard, scenario === "push-late"
      ? ["seg-t1", "seg-t1", "seg-t1", "brief"]
      : ["seg-t1", "seg-t1", "brief"]);
    return;
  }
  scheduledTimeouts.delete(t1);
  assert.strictEqual(t1.ms, 1380, `expected 1380ms handoverTimer, got ${t1.ms}`);

  // Fire handoverTimer -> fetches Poll 3 (remaining=0.0s) -> schedules 220ms retry timer
  t1.fn();
  await new Promise((r) => setTimeout(r, 20));
  assert.strictEqual(onAirCalls, 3);
  const t2 = takeTimer("retry once when the old segment reaches zero");
  assert.strictEqual(t2.ms, 220, `expected 220ms zero-remaining retry, got ${t2.ms}`);

  t2.fn();
  await new Promise((r) => setTimeout(r, 20));
  assert.strictEqual(onAirCalls, 4);
  const t3 = takeTimer("poll once before a short voice can end");
  assert.strictEqual(t3.ms, 220);
  t3.fn();
  await new Promise((r) => setTimeout(r, 20));
  assert.strictEqual(onAirCalls, 5);
  if (tuned) {
    assert.ok(takeTimer("keep listening through idle").ms >= 1000, "no tight retry loop during idle");
  } else {
    assert.strictEqual(scheduledTimeouts.size, 0, "an idle untuned channel only retries once");
  }
}

run(true).then(() => run(false)).then(() => run(true, "missed"))
  .then(() => run(true, "receiver"))
  .then(() => run(true, "extended")).then(() => run(true, "push"))
  .then(() => run(true, "push-queue"))
  .then(() => run(true, "push-late")).then(() => run(true, "push-failure")).then(() => run(true, "push-again"))
  .then(() => console.log("OFF_SCHEDULE_APP_OK")).catch((e) => { console.error(e); process.exit(1); });
"""
        proc_a = subprocess.run(
            [node, "-e", app_harness, str(RADIO_DIR / "site" / "app.js")],
            check=True, capture_output=True, text=True, timeout=15,
        )
        self.assertIn("OFF_SCHEDULE_APP_OK", proc_a.stdout)


@unittest.skipIf(TestClient is None, "aiohttp is not installed")
class MultiChannelWebReceiverTests(unittest.IsolatedAsyncioTestCase):
    async def asyncSetUp(self):
        self.tmp = tempfile.TemporaryDirectory()
        self.root = Path(self.tmp.name)
        self.data_dir = self.root / "data"
        self.data_dir.mkdir(mode=0o700)
        cfg = self.data_dir / "station.toml"
        cfg.write_text(SAMPLE_STATION_TOML, encoding="utf-8")
        os.chmod(cfg, 0o600)
        self.now = datetime(2026, 6, 15, 16, 20, 0, tzinfo=ZoneInfo("Asia/Seoul")).timestamp()

        self.store = RadioStore(self.root / "state")
        self.config = LiveConfig(self.data_dir, dynamic_provider=self.store.list_dynamic_channels)
        self.voice = FakeVoice(self.store.audio_dir)
        self.search = TrackSearcher(self.store, allow_youtube=False)
        self.air = AirEngine(
            self.store, self.config, self.voice,
            local_playback=LocalPlayback(enabled=False),
            clock=lambda: self.now,
        )
        self.track = self.store.upsert_track(
            track_id="dQw4w9WgXcQ",
            source=TrackSource.YOUTUBE,
            artist="Ryuichi Sakamoto",
            title="Merry Christmas Mr. Lawrence",
            seconds=240,
            channel="Official - Topic",
            added_by="host-b",
        )
        self.port = unused_port()
        self.origin = f"http://127.0.0.1:{self.port}"
        self.app = radio_web.build_app(
            self.store, self.config, self.search, self.air,
            allowed_origin=self.origin, local_only=True,
        )
        self.server = TestServer(self.app, port=self.port)
        await self.server.start_server(auto_decompress=False)
        self.client = TestClient(self.server)

    async def asyncTearDown(self):
        await self.client.close()
        await self.air.shutdown()
        self.store.close()
        self.tmp.cleanup()

    def _assert_security_headers(self, resp):
        self.assertEqual(resp.headers.get("X-Content-Type-Options"), "nosniff")
        self.assertEqual(resp.headers.get("X-Frame-Options"), "DENY")
        self.assertEqual(resp.headers.get("Referrer-Policy"), "strict-origin-when-cross-origin")
        self.assertIn("default-src 'self'", resp.headers.get("Content-Security-Policy", ""))

    def _enable_voice_calls(self):
        private = self.data_dir / "openai-live.toml"
        secret = os.urandom(18).hex()
        with private.open("x", encoding="utf-8") as output:
            os.fchmod(output.fileno(), 0o600)
            output.write(f'model="voice"\nresponses_model="backend"\napi_key="{secret}"\n')
        return private, secret

    async def test_live_calls_require_private_settings_and_a_direct_local_receiver(self):
        headers = {"Origin": self.origin}
        offer = {"channel": "main", "role": "listener", "sdp": "v=0"}

        async def request(code, body=offer, origin=headers):
            response = await self.client.post("/live/session", headers=origin, json=body)
            self.assertEqual(response.status, code)

        with patch.object(radio_web.live_voice, "exchange") as exchange:
            await request(404)
            context_url = "/live/context?ch=main"
            station = await (await self.client.get("/station")).json()
            self.assertEqual(station["capabilities"]["live_voice"], "preview")
            self.assertEqual((await self.client.get(context_url)).status, 200)
            for header in ("Forwarded", "X-Forwarded-For", "X-Forwarded-Host", "CF-Connecting-IP"):
                forwarded = {header: "192.0.2.2"}
                station = await (await self.client.get("/station", headers=forwarded)).json()
                self.assertNotIn("live_voice", station["capabilities"])
                self.assertEqual((await self.client.get(context_url, headers=forwarded)).status, 404)
            file, _ = self._enable_voice_calls()
            await request(403, origin={"Origin": "https://other.example"})
            await request(404, origin={**headers, "X-Forwarded-For": "192.0.2.2"})
            await request(400, {**offer, "model": "arbitrary"})
            await request(400, {**offer, "channel": "unknown"})
            await request(400, {**offer, "role": "other"})
            await request(413, {**offer, "sdp": "x" * radio_web.live_voice.MAX_OFFER_BYTES})
            public_host = "radio.example.org"
            public = radio_web.build_app(
                self.store, self.config, self.search, self.air, allowed_origin=f"https://{public_host}",
                local_only=False,
            )
            async with TestClient(TestServer(public)) as client:
                station = await (await client.get("/station", headers={"Host": public_host})).json()
                self.assertNotIn("live_voice", station["capabilities"])
                self.assertEqual((await client.get(context_url, headers={"Host": public_host})).status, 404)
                response = await client.post("/live/session", json=offer,
                                             headers={"Origin": f"https://{public_host}", "Host": public_host})
                self.assertEqual(response.status, 404)
            file.chmod(0o644)
            await request(503)
            station = await (await self.client.get("/station")).json()
            self.assertEqual(station["capabilities"]["live_voice"], "configuration")
            self.assertEqual((await self.client.get(context_url)).status, 200)
            file.unlink()
            await request(404)
            exchange.assert_not_awaited()

    async def test_live_session_limits_tools_to_listener_and_never_forwards_private_fields(self):
        _, secret = self._enable_voice_calls()
        station = await (await self.client.get("/station")).json()
        self.assertEqual(station["capabilities"]["live_voice"], "ready")
        self.assertNotIn(secret, json.dumps(station))
        sessions = []
        sdp = "v=0\r\n" + "a=candidate:local\r\n" * 350

        async def answer(request):
            if request.headers.get("Authorization") != f"Bearer {secret}":
                raise radio_web.web.HTTPUnauthorized()
            data = await request.json()
            sessions.append(data["session"])
            if data["transport"] != {"type": "webrtc", "sdp": sdp}:
                raise radio_web.web.HTTPBadRequest()
            if len(sessions) == 4:
                return radio_web.web.json_response({"details": secret}, status=401)
            if len(sessions) == 5:
                return radio_web.web.json_response({"transport": {"sdp": "bad"}}, status=201)
            return radio_web.web.json_response({
                "session": {"id": "live_test", "unrelated": secret},
                "transport": {"type": "webrtc", "sdp": "answer"}, "extra": secret,
            }, status=201)

        async def fragmented(role):
            payload = json.dumps({"role": role, "channel": "main", "sdp": sdp}).encode()
            yield payload[:100]
            await asyncio.sleep(0)
            yield payload[100:]

        provider = radio_web.web.Application()
        provider.router.add_post("/sessions", answer)
        async with TestServer(provider) as server:
            with patch.object(radio_web.live_voice, "SESSION_URL", str(server.make_url("/sessions"))):
                for role, code in (("listener", 201), ("host", 201), ("panel", 201),
                                   ("listener", 502), ("listener", 502)):
                    response = await self.client.post("/live/session", data=fragmented(role),
                        headers={"Origin": self.origin, "Content-Type": "application/json"})
                    self.assertEqual(response.status, code)
                    data = await response.json()
                    self.assertNotIn(secret, json.dumps(data))
                    if code == 201:
                        self.assertEqual(data["transport"]["sdp"], "answer")
                        self.assertEqual(data["session"], {"id": "live_test"})
        self.assertEqual(len(sessions), 5)
        listener, host, panel = sessions[:3]
        self.assertEqual(listener["model"], "voice")
        backend = listener["delegation"]["responses"]
        self.assertEqual(backend["model"], "backend")
        self.assertEqual({tool["name"] for tool in backend["tools"]}, {"radio_air", "radio_request_draft"})
        self.assertNotEqual(host["audio"], panel["audio"])
        def permits(session, operation):
            return operation in session["client"]["data_channel"]["allowed_client_events"]
        self.assertTrue(permits(listener, "response.item.create"))
        self.assertTrue(permits(host, "session.commentary.append"))
        self.assertFalse(permits(panel, "session.commentary.append"))
        for other in (host, panel):
            self.assertEqual(other["delegation"], {"type": "client"})
            self.assertFalse(permits(other, "response.create"))
        for session in sessions:
            self.assertTrue(permits(session, "session.close"))
            self.assertFalse(permits(session, "session.update"))
        self.assertTrue(all(row["store"] is False for row in sessions))
        self.assertEqual(self.store.list_listener_requests(channel="main"), [])

    async def test_live_context_distinguishes_separate_plays_and_omits_the_queue(self):
        async def context(channel: str) -> dict[str, object]:
            reply = await self.client.get(f"/live/context?ch={channel}")
            self.assertEqual(reply.status, 200)
            data: object = await reply.json()
            if not isinstance(data, dict):
                self.fail("Expected the channel's live context")
            return data

        def start():
            play = self.store.enqueue_segment(channel="main", kind=SegmentKind.TRACK,
                duration=60, track_id=self.track["id"], now=self.now)
            self.store.start_segment(play["id"], self.now)
            return play["id"]

        first = start()
        now = await context("main")
        self.assertEqual(now["song"], {"title": self.track["title"], "artist": self.track["artist"]})
        self.assertIsNone(now["previous_song"])
        self.now += 60
        self.store.finish_segment(first, now=self.now)
        self.assertIsNone((await context("main"))["song"])
        start()
        self.store.enqueue_segment(channel="main", kind=SegmentKind.VOICE, duration=20,
            text="unreleased", title="next guest", now=self.now)
        again = await context("main")
        self.assertEqual(again["song"], now["song"])
        self.assertEqual(again["previous_song"], now["song"])
        self.assertNotIn("unreleased", json.dumps(again))
        self.assertNotIn("next guest", json.dumps(again))
        other = await context("cinema")
        self.assertIsNone(other["song"])
        self.assertIsNone(other["previous_song"])
        self.assertEqual((await self.client.get("/live/context")).status, 400)

    async def _voice_behind_music(self):
        self.store.enqueue_segment(channel="main", kind=SegmentKind.TRACK, duration=60,
                                   track_id=self.track["id"], now=self.now)
        await self.air.tick()
        name, duration = await self.voice.synthesize("host-a", "Unreleased speech")
        segment = self.store.enqueue_segment(channel="main", kind=SegmentKind.VOICE, duration=duration,
                                             text="Unreleased speech", audio_file=name, now=self.now)
        return name, segment["id"]

    @unittest.skipUnless(voice_buffer.AESGCM, "cryptography is optional")
    async def test_receiver_can_only_open_buffered_speech_once_active(self):
        name, segment = await self._voice_behind_music()
        self.assertTrue((await (await self.client.get("/station")).json())["capabilities"]["voice_buffer"])
        url = f"/voice-buffer/{segment}?ch=main"
        self.assertEqual((await self.client.get(url)).status, 404)
        self.now += 50
        before = await (await self.client.get("/on-air?ch=main")).json()
        self.assertEqual(before["next_voice_id"], segment)
        self.assertNotIn("Unreleased speech", json.dumps(before))
        self.assertNotIn("buffer_key", json.dumps(before))
        self.assertNotIn(name, json.dumps(before))
        self.assertEqual((await self.client.get(f"/voice/{name}")).status, 404)
        self.assertEqual((await self.client.get(f"/voice-buffer/{segment}?ch=cinema")).status, 404)
        response = await self.client.get(url)
        self.assertEqual(response.status, 200)
        self.assertEqual(response.headers["Cache-Control"], "no-store")
        wire = await response.read()
        original = (self.store.audio_dir / name).read_bytes()
        self.assertNotIn(original, wire)
        self.assertEqual(wire, await (await self.client.get(url)).read())
        self.assertNotIn("buffer_key", await (await self.client.get("/on-air?ch=main")).text())
        self.now += 10
        await self.air.tick()
        playing = (await (await self.client.get("/on-air?ch=main")).json())["playing"]
        self.assertEqual(playing["id"], segment)
        self.assertEqual((await self.client.get(url)).status, 404)
        clear = voice_buffer.AESGCM(bytes.fromhex(playing["buffer_key"])).decrypt(
            wire[:12], wire[12:], f"main/{segment}".encode(),
        )
        self.assertEqual(clear, original)
        self.assertEqual(await (await self.client.get(playing["audio_url"])).read(), original)
        self.store.set_mode(PlaybackMode.OFF)
        self.assertNotIn("buffer_key", await (await self.client.get("/on-air?ch=main")).text())

    async def test_guest_interjection_is_only_downloadable_during_the_consented_host_question(self):
        from radio_fixture import FakeVoice as DialogueVoice
        self.air.prepare_panel = True
        self.air.wired_outputs.add("panel-guest-c")
        self.air.dialogue_voice = DialogueVoice(self.store.audio_dir)
        self.air.dialogue_voice.ffmpeg = "test-encoder"
        await self.air.play_track(actor="host-a", track_id=self.track["id"])
        turn = await self.air.speak(actor="host-a", text="어느 소리부터 들려요?", consent=True, ask_guest="guest-c")
        aid = turn["panel_ask"]["ask_id"]
        render = self.air.dialogue_voice.synthesize

        async def short(speaker: str, words: str, **options) -> tuple[str | None, float]:
            name, duration = await render(speaker, words, **options)
            return name, 0.52 if words == "아하." else duration

        with patch.object(self.air.dialogue_voice, "synthesize", side_effect=short):
            result = await self.air.panel_reply(actor="guest-c", ask_id=aid, decision=ReplyDecision.ACCEPT,
                                                consent=True, text="베이스요.", backchannel={"text": "아하.", "at_ms": 2500})
            self.assertEqual(result["backchannel"], "rendering")
            await asyncio.gather(*self.air.panel_mix.jobs)
        cue = self.air.panel_mix.clips[turn["voice_segment"]["id"]]
        url = f"/voice/{cue.filename}"
        self.assertEqual((await self.client.get(url)).status, 404)
        self.now = self.store.current_segment("main")["ends_at"]
        await self.air.tick()
        response = await (await self.client.get("/on-air?ch=main")).json()
        question = response["playing"]
        self.assertEqual(question["id"], turn["voice_segment"]["id"])
        self.assertEqual(question["backchannel"], {"at_ms": 2500, "duration": 0.52})
        self.assertEqual((await self.client.get(url)).status, 404)
        check = f"/on-air?ch=main&cue={question['id']}"
        self.now += 2.499
        early = (await (await self.client.get(check)).json())["playing"]
        self.assertLess(early["elapsed"], 2.5)
        self.assertEqual(early["backchannel"], question["backchannel"])
        self.now = question["started_at"] + 2.5
        question = (await (await self.client.get("/on-air?ch=main")).json())["playing"]
        self.assertEqual(question["backchannel"], {
            "speaker": "Guest Charlie", "text": "아하.", "at_ms": 2500, "duration": 0.52, "audio_url": url})
        clip = await self.client.get(url)
        self.assertEqual(clip.status, 200)
        self.assertEqual(clip.headers.get("Cache-Control"), "no-store")
        forwarded = {"X-Forwarded-Host": "radio.example"}
        inline, plain = await asyncio.gather(
            self.client.get(check, headers=forwarded), self.client.get("/on-air?ch=main", headers=forwarded),
        )
        self.assertNotIn("audio_base64", (await plain.json())["playing"]["backchannel"])
        self.assertEqual(inline.headers.get("Cache-Control"), "no-store")
        cue_data = (await inline.json())["playing"]["backchannel"]
        self.assertEqual(base64.b64decode(cue_data["audio_base64"], validate=True), await clip.read())
        other = (await (await self.client.get(check + "wrong")).json())["playing"]
        self.assertNotIn("audio_base64", other["backchannel"])
        self.assertEqual((await self.client.get(url, headers={"Range": "bytes=0-3"})).status, 206)
        read = radio_web._read_voice_safe

        def expire_during_read(*args, **kwargs):
            result = read(*args, **kwargs)
            self.now += 0.54
            return result

        with patch.object(radio_web, "_read_voice_safe", side_effect=expire_during_read):
            closed = (await (await self.client.get(check)).json())["playing"]
        self.assertEqual(closed["backchannel"], {"at_ms": 2500, "duration": 0.52, "window_closed": True})
        await self.air.tick()
        expired = (await (await self.client.get("/on-air?ch=main")).json())["playing"]
        self.assertEqual(expired["backchannel"], {"at_ms": 2500, "duration": 0.52, "window_closed": True})
        self.assertEqual((await self.client.get(url)).status, 404)
        await self.air.panel_withdraw(actor="guest-c", ask_id=aid)
        self.assertEqual((await self.client.get(url)).status, 404)
        self.assertFalse((self.store.audio_dir / cue.filename).exists())
        fresh = await (await self.client.get("/on-air?ch=main")).json()
        self.assertNotIn("backchannel", fresh["playing"])
        self.assertEqual((await self.client.get(question["audio_url"])).status, 200)
        self.assertFalse(self.store.queued_segments("main"))

    @unittest.skipUnless(voice_buffer.AESGCM, "cryptography is optional")
    async def test_expired_or_future_playing_row_cannot_release_voice_or_buffer_key(self):
        name, segment = await self._voice_behind_music()
        self.now += 50
        self.assertEqual((await self.client.get(f"/voice-buffer/{segment}?ch=main")).status, 200)
        self.now += 10
        await self.air.tick()
        current = self.store.current_segment("main")
        url = f"/voice/{name}"
        self.assertEqual((await self.client.get(url)).status, 200)
        for self.now in (current["ends_at"], current["started_at"] - 0.1):
            self.assertEqual(self.store.current_segment("main")["id"], segment)
            self.assertEqual((await self.client.get(url, headers={"Range": "bytes=0-3"})).status, 404)
            self.assertIsNone((await (await self.client.get("/on-air?ch=main")).json())["playing"])
            station = await (await self.client.get("/station?ch=main")).json()
            self.assertNotEqual(station["channels"][0]["state"], "live")
        self.now = current["started_at"]
        read = radio_web._read_voice_safe

        def across_boundary(*args, **kwargs):
            result = read(*args, **kwargs)
            self.now = current["ends_at"]
            return result

        with patch.object(radio_web, "_read_voice_safe", side_effect=across_boundary):
            self.assertEqual((await self.client.get(url)).status, 404)

    @unittest.skipUnless(voice_buffer.AESGCM, "cryptography is optional")
    async def test_cancelled_voice_or_changed_file_never_releases_its_key(self):
        name, old = await self._voice_behind_music()
        self.now += 50
        url = f"/voice-buffer/{old}?ch=main"
        self.assertEqual((await self.client.get(url)).status, 200)
        self.store.cancel_queued("main")
        self.assertEqual((await self.client.get(url)).status, 404)
        new = self.store.enqueue_segment(channel="main", kind=SegmentKind.VOICE, duration=8, audio_file=name,
                                         text="Updated host line", now=self.now)["id"]
        replacement = await self.client.get(f"/voice-buffer/{new}?ch=main")
        self.assertEqual(replacement.status, 200)
        (self.store.audio_dir / name).write_bytes(b"ID3-file-updated")
        self.now += 10
        await self.air.tick()
        status = await (await self.client.get("/on-air?ch=main")).json()
        self.assertEqual(status["playing"]["id"], new)
        self.assertNotIn("buffer_key", status["playing"])
        self.assertEqual(await (await self.client.get(status["playing"]["audio_url"])).read(), b"ID3-file-updated")

    @unittest.skipUnless(voice_buffer.AESGCM, "cryptography is optional")
    async def test_station_preparation_can_be_buffered_but_never_overrides_a_late_dj(self):
        self.store.enqueue_segment(channel="main", kind=SegmentKind.TRACK, duration=10,
                                   track_id=self.track["id"], now=self.now)
        (self.data_dir / "spots.json").write_text(json.dumps([
            {"id": "station-id", "title": "Station ID", "words": "Station audio"},
        ]))
        (self.data_dir / "spots.json").chmod(0o600)
        await self.air.tick()
        await self.air._standby["main"].pending
        await self.air.tick()
        status = await (await self.client.get("/on-air?ch=main")).json()
        self.assertEqual(status["up_next"], [])
        url = f"/voice-buffer/{status['next_voice_id']}?ch=main"
        self.assertEqual((await self.client.get(url)).status, 200)
        name, duration = await self.voice.synthesize("host-a", "Live change")
        queued = self.store.enqueue_segment(channel="main", kind=SegmentKind.VOICE, duration=duration,
                                             text="Live change", audio_file=name, now=self.now)
        self.assertEqual((await self.client.get(url)).status, 404)
        self.now += 10
        await self.air.tick()
        playing = (await (await self.client.get("/on-air?ch=main")).json())["playing"]
        self.assertEqual(playing["id"], queued["id"])
        self.assertNotIn("buffer_key", playing)

    def _station_reel(self, *, expires=None):
        clips = [
            StationClip("Station ID", "Station ID", "station-id.mp3", 9, None),
            StationClip("Our music", "Station original", "station-music.mp3", 34, 5,
                        Rotation("original", end=expires)),
        ]
        for clip in clips:
            (self.store.audio_dir / clip.filename).write_bytes(b"ID3" + clip.filename.encode())
        return StationBreaks(self.store.audio_dir, clips)

    @unittest.skipUnless(voice_buffer.AESGCM, "cryptography is optional")
    async def test_single_theme_policy_retires_a_buffered_repeat_without_interrupting_the_current_clip(self):
        self.air.breaks = self._station_reel()
        await self.air.tick()
        for _ in range(2):
            self.now = self.store.current_segment("main")["ends_at"]
            await self.air.tick()
        current = self.store.current_segment("main")
        planned = self.air.breaks.upcoming["main"]
        self.assertEqual(planned.clip.filename, "station-music.mp3")
        uri = f"/voice-buffer/{planned.segment_id}?ch=main"
        self.assertEqual((await self.client.get(uri)).status, 200)
        (self.data_dir / "station.toml").write_text(
            SAMPLE_STATION_TOML.replace("[station]", "[station]\nrepeat_break_music = false"))
        self.config.reload_strict()
        self.now += 1
        await self.air.tick()
        self.assertEqual(self.store.current_segment("main")["id"], current["id"])
        self.assertEqual((await self.client.get(uri)).status, 404)
        notice = self.air.breaks.upcoming["main"]
        self.assertEqual(notice.clip.filename, "station-id.mp3")
        self.now = current["ends_at"]
        await self.air.tick()
        self.assertEqual(self.store.current_segment("main")["id"], notice.segment_id)

    async def test_listeners_crossing_a_natural_boundary_see_the_same_next_recording(self):
        self.air.breaks = self._station_reel()
        await self.air.tick()
        current = self.store.current_segment("main")
        next_id = self.air.breaks.upcoming["main"].segment_id
        self.now = current["ends_at"]
        snapshot = self.air.public_on_air
        both_read = asyncio.Event()
        observations = []

        def observe(cid):
            result = snapshot(cid)
            observations.append(result["state"])
            if observations == ["waiting", "waiting"]:
                both_read.set()
            return result

        async def listen():
            return await (await self.client.get("/on-air?ch=main")).json()

        with patch.object(self.air, "public_on_air", side_effect=observe), patch("air.AIR_TICK_SECONDS", 5):
            readers = asyncio.gather(listen(), listen())
            await asyncio.wait_for(both_read.wait(), 5)
            # An HTTP read must never advance the playout clock or reopen expired audio.
            self.assertEqual(self.store.current_segment("main")["id"], current["id"])
            self.assertIsNone(self.air.current_air(self.air.config.station.channel("main"), self.now))
            await self.air.tick()
            for result in await readers:
                self.assertEqual(result["state"], "live")
                self.assertEqual(result["playing"]["id"], next_id)

    async def test_boundary_read_does_not_reopen_audio_after_stop(self):
        self.air.breaks = self._station_reel()
        await self.air.tick()
        self.now = self.store.current_segment("main")["ends_at"]
        snapshot = self.air.public_on_air
        at_cut = asyncio.Event()

        def observe(cid):
            result = snapshot(cid)
            at_cut.set()
            return result

        with patch.object(self.air, "public_on_air", side_effect=observe), patch("air.AIR_TICK_SECONDS", 5):
            response = asyncio.ensure_future(self.client.get("/on-air?ch=main"))
            await asyncio.wait_for(at_cut.wait(), 5)
            self.store.set_mode(PlaybackMode.OFF)
            await self.air.tick()
            stopped = await (await response).json()
        self.assertEqual(stopped["state"], "off")
        self.assertIsNone(stopped["playing"])
        self.assertNotIn("next_voice_id", stopped)

    @unittest.skipUnless(voice_buffer.AESGCM, "cryptography is optional")
    async def test_reel_buffer_is_shared_without_reserving_the_dj_queue(self):
        self.air.breaks = self._station_reel()
        await self.air.tick()
        async def on_air():
            return await (await self.client.get("/on-air?ch=main")).json()
        first = await on_air()
        self.assertEqual(first["playing"]["title"], "Station ID")
        sid = first["next_voice_id"]
        self.assertNotIn("station-music.mp3", json.dumps(first))
        self.assertIsNone(self.store.get_segment(sid))
        self.assertEqual(self.store.queued_segments("main"), [])
        url = f"/voice-buffer/{sid}?ch=main"
        wire = await (await self.client.get(url)).read()
        self.assertNotIn(b"ID3station-music.mp3", wire)
        self.assertEqual((await self.client.get("/voice/station-music.mp3")).status, 404)
        events = []
        self.air.add_change_listener(lambda channel, reason, *_: events.append((channel, reason)))
        req = self.store.add_listener_request(channel="main", listener_name="Min", query_text="A song", now=self.now)
        for pending in (True, False):
            if not pending:
                self.store.update_listener_request(req["id"], status=RequestStatus.DISMISSED, now=self.now)
            self.now += 1
            await self.air.tick()
            self.assertEqual((await on_air())["next_voice_id"], sid)
            self.assertEqual(await (await self.client.get(url)).read(), wire)
            self.now += 1
            with patch.object(self.air.breaks, "eligible", wraps=self.air.breaks.eligible) as scan:
                await self.air.tick()
                self.assertNotIn("main", [call.args[0] for call in scan.call_args_list])
        self.assertNotIn(("main", "station_buffer"), events)
        self.assertEqual((await on_air())["next_voice_id"], sid)
        self.assertEqual(await (await self.client.get(url)).read(), wire)
        self.assertNotIn("buffer_key", (await on_air())["playing"])
        self.now = first["playing"]["ends_at"]
        await self.air.tick()
        live = (await on_air())["playing"]
        self.assertEqual(live["id"], sid)
        self.assertEqual(voice_buffer.AESGCM(bytes.fromhex(live["buffer_key"])).decrypt(
            wire[:12], wire[12:], f"main/{sid}".encode()), b"ID3station-music.mp3")

    @unittest.skipUnless(voice_buffer.AESGCM, "cryptography is optional")
    async def test_restarted_clock_prepares_music_after_the_current_station_notice(self):
        self.air.breaks = self._station_reel()
        await self.air.tick()
        current = self.store.current_segment("main")
        self.now += 2
        restarted = AirEngine(self.store, self.config, self.voice, clock=lambda: self.now)
        self.addAsyncCleanup(restarted.shutdown)
        restarted.breaks = self._station_reel()
        restarted.reconcile_on_boot()
        await restarted.tick()
        preview = voice_buffer.VoiceBuffer(restarted)
        hint = restarted.public_on_air("main", self.now)
        preview.describe("main", hint)
        self.assertEqual(hint["playing"]["id"], current["id"])
        self.assertIsNotNone(await preview.read("main", hint["next_voice_id"]))
        self.now = current["ends_at"]
        await restarted.tick()
        live = self.store.current_segment("main")
        self.assertEqual(live["title"], "Our music")
        self.assertEqual(live["id"], hint["next_voice_id"])
        status = restarted.public_on_air("main", self.now)
        preview.describe("main", status)
        self.assertIn("buffer_key", status["playing"])

    @unittest.skipUnless(voice_buffer.AESGCM, "cryptography is optional")
    async def test_late_dj_supersedes_a_buffered_station_original(self):
        self.air.breaks = self._station_reel()
        await self.air.tick()
        first = await (await self.client.get("/on-air?ch=main")).json()
        sid = first["next_voice_id"]
        url = f"/voice-buffer/{sid}?ch=main"
        self.assertEqual((await self.client.get(url)).status, 200)
        await self.air.speak(actor="host-a", channel="main", text="Your next song", consent=True,
                             track_id=self.track["id"])
        self.assertEqual((await self.client.get(url)).status, 404)
        self.now = first["playing"]["ends_at"]
        await self.air.tick()
        status = await (await self.client.get("/on-air?ch=main")).json()
        self.assertEqual(status["playing"]["kind"], "voice")
        self.assertEqual(status["up_next"][0]["kind"], "track")
        self.assertNotIn("buffer_key", status["playing"])
        self.assertIsNone(self.store.get_segment(sid))

    @unittest.skipUnless(voice_buffer.AESGCM, "cryptography is optional")
    async def test_late_tick_rechecks_the_end_of_the_buffered_clip_window(self):
        self.air.breaks = self._station_reel(expires=self.now + 9 + 34 + 0.5)
        await self.air.tick()
        first = await (await self.client.get("/on-air?ch=main")).json()
        sid = first["next_voice_id"]
        self.assertEqual((await self.client.get(f"/voice-buffer/{sid}?ch=main")).status, 200)
        self.now = first["playing"]["ends_at"] + 1
        await self.air.tick()
        live = (await (await self.client.get("/on-air?ch=main")).json())["playing"]
        self.assertEqual(live["title"], "Station ID")
        self.assertNotIn("buffer_key", live)
        self.assertIsNone(self.store.get_segment(sid))

    @unittest.skipUnless(voice_buffer.AESGCM, "cryptography is optional")
    async def test_late_listener_request_invalidates_buffered_timed_ad_and_reselects(self):
        self.now = datetime(2026, 6, 15, 16, 29, 51, tzinfo=ZoneInfo("Asia/Seoul")).timestamp()
        ad_start = datetime(2026, 6, 15, 0, 0, 0, tzinfo=ZoneInfo("Asia/Seoul")).timestamp()
        ad_end = datetime(2026, 6, 16, 0, 0, 0, tzinfo=ZoneInfo("Asia/Seoul")).timestamp()
        clips = [
            StationClip("Station ID", "Station ID", "station-id.mp3", 9, None),
            StationClip("Our music", "Station original", "station-music.mp3", 34, 5, Rotation("original")),
            StationClip("Top of half-hour ad", "Sponsor message", "station-ad.mp3", 12, None,
                        Rotation("ad", start=ad_start, end=ad_end, minute=30)),
        ]
        for clip in clips:
            (self.store.audio_dir / clip.filename).write_bytes(b"ID3" + clip.filename.encode())
        self.air.breaks = StationBreaks(self.store.audio_dir, clips)
        await self.air.tick()
        first = await (await self.client.get("/on-air?ch=main")).json()
        self.assertEqual(first["playing"]["title"], "Station ID")
        ad_sid = first["next_voice_id"]
        changed = []

        def observe(channel, reason, *_):
            if channel == "main" and reason == "station_buffer":
                changed.append(self.air.breaks.upcoming[channel].segment_id)

        self.air.add_change_listener(observe)
        self.assertEqual(self.air.breaks.upcoming["main"].clip.filename, "station-ad.mp3")
        self.assertEqual((await self.client.get(f"/voice-buffer/{ad_sid}?ch=main")).status, 200)

        # Late POST /request arrives before the boundary: timed ad must be refused immediately.
        self.now += 1
        headers = {"Origin": self.origin, "Content-Type": "application/json"}
        req_resp = await self.client.post(
            "/request", headers=headers,
            json={"channel": "main", "listener": "Min", "query": "Ryuichi Sakamoto"},
        )
        self.assertEqual(req_resp.status, 201)
        before_tick = await (await self.client.get("/on-air?ch=main")).json()
        self.assertNotIn("next_voice_id", before_tick)
        self.assertEqual((await self.client.get(f"/voice-buffer/{ad_sid}?ch=main")).status, 404)

        # Next tick revalidates the cached plan and switches to the eligible non-timed original.
        self.now += 1
        await self.air.tick()
        after_tick = await (await self.client.get("/on-air?ch=main")).json()
        music_sid = after_tick["next_voice_id"]
        self.assertNotEqual(music_sid, ad_sid)
        self.assertEqual(changed, [music_sid])
        self.now += 1
        await self.air.tick()
        self.assertEqual(changed, [music_sid])
        self.assertEqual(self.air.breaks.upcoming["main"].clip.filename, "station-music.mp3")
        self.assertEqual((await self.client.get(f"/voice-buffer/{ad_sid}?ch=main")).status, 404)
        wire = await (await self.client.get(f"/voice-buffer/{music_sid}?ch=main")).read()

        # At 16:30:00, the prebuffered original plays and decrypts with its buffer_key.
        self.now = first["playing"]["ends_at"]
        await self.air.tick()
        live = (await (await self.client.get("/on-air?ch=main")).json())["playing"]
        self.assertEqual(live["title"], "Our music")
        self.assertEqual(live["id"], music_sid)
        self.assertEqual(voice_buffer.AESGCM(bytes.fromhex(live["buffer_key"])).decrypt(
            wire[:12], wire[12:], f"main/{music_sid}".encode()), b"ID3station-music.mp3")

    @unittest.skipUnless(voice_buffer.AESGCM, "cryptography is optional")
    async def test_missing_file_and_queued_segment_clear_prepared_station_break(self):
        self.air.breaks = self._station_reel()
        await self.air.tick()
        first = await (await self.client.get("/on-air?ch=main")).json()
        music_sid = first["next_voice_id"]
        self.assertEqual(self.air.breaks.upcoming["main"].clip.filename, "station-music.mp3")

        # Removing the prebuffered clip from disk invalidates its stale plan on the next tick.
        (self.store.audio_dir / "station-music.mp3").unlink()
        self.now += 1
        await self.air.tick()
        self.assertEqual((await self.client.get(f"/voice-buffer/{music_sid}?ch=main")).status, 404)
        self.assertEqual(self.air.breaks.upcoming["main"].clip.filename, "station-id.mp3")

        # Removing all remaining clip files clears upcoming completely.
        (self.store.audio_dir / "station-id.mp3").unlink()
        self.now += 1
        await self.air.tick()
        self.assertNotIn("main", self.air.breaks.upcoming)

        # Restoring files, advancing into lookahead, and queuing a DJ segment pops reel.upcoming on tick.
        self.air.breaks = self._station_reel()
        self.now += 1
        await self.air.tick()
        cur = self.store.current_segment("main")
        self.assertIsNotNone(cur)
        self.now = cur["ends_at"] - 5
        await self.air.tick()
        self.assertIn("main", self.air.breaks.upcoming)
        await self.air.speak(actor="host-a", channel="main", text="Queued line", consent=True)
        self.now += 1
        await self.air.tick()
        self.assertNotIn("main", self.air.breaks.upcoming)

    async def test_optional_crypto_absence_preserves_active_only_voice(self):
        with patch.object(voice_buffer, "AESGCM", None):
            self.assertFalse((await (await self.client.get("/station")).json())["capabilities"]["voice_buffer"])
            name, segment = await self._voice_behind_music()
            self.now += 50
            before = await (await self.client.get("/on-air?ch=main")).json()
            self.assertNotIn("next_voice_id", before)
            self.assertEqual((await self.client.get(f"/voice-buffer/{segment}?ch=main")).status, 404)
            self.assertEqual((await self.client.get(f"/voice/{name}")).status, 404)
            self.now += 10
            await self.air.tick()
            self.assertEqual((await self.client.get(f"/voice/{name}")).status, 200)

    async def test_station_and_playlist_share_the_programme_end_before_next_tick(self):
        self.now = datetime(2026, 6, 15, 17, 59, 51, tzinfo=ZoneInfo("Asia/Seoul")).timestamp()
        await self.air.play_track(actor="host-b", channel="cinema", track_id=self.track["id"])
        current = await (await self.client.get("/on-air?ch=cinema")).json()
        self.assertEqual(current["playing"]["duration"], 9)
        self.now += 9
        for _ in range(2):
            station = await (await self.client.get("/station?ch=cinema")).json()
            channel = next(c for c in station["channels"] if c["id"] == "cinema")
            self.assertEqual(channel["state"], "off_schedule")
            listing = await (await self.client.get("/playlist?ch=cinema")).json()
            song, = listing["items"]
            self.assertEqual(song["duration"], 9)
            self.assertEqual(song["track"]["seconds"], self.track["seconds"])
            await self.air.tick(self.now)

    async def test_cancelling_a_public_listener_does_not_strand_its_group(self):
        from aiohttp.streams import EMPTY_PAYLOAD
        from aiohttp.test_utils import make_mocked_request

        from snapshot_reads import PublicReads

        groups = PublicReads()

        async def trial(outcome):
            ready, complete = asyncio.Event(), asyncio.Event()
            calls = 0

            async def read():
                nonlocal calls
                calls += 1
                if calls == 1:
                    ready.set()
                    await complete.wait()
                    if outcome == "fail":
                        raise ValueError("station changed")
                return {"read": calls}

            def ask():
                request = make_mocked_request("GET", "/on-air?ch=main", payload=EMPTY_PAYLOAD)
                return asyncio.create_task(groups.text(request, read, direct=False))

            async with asyncio.timeout(5):
                first, leaving, listening = ask(), ask(), ask()
                await ready.wait()
                leaving.cancel()
                with self.assertRaises(asyncio.CancelledError):
                    await leaving
                if outcome == "cancel":
                    first.cancel()
                complete.set()
                if outcome == "success":
                    self.assertEqual(json.loads(await first), {"read": 1})
                else:
                    with self.assertRaises(ValueError if outcome == "fail" else asyncio.CancelledError):
                        await first
                expected = 1 if outcome == "success" else 2
                self.assertEqual(json.loads(await listening), {"read": expected})
                self.assertEqual(json.loads(await ask()), {"read": expected + 1})

        for outcome in ("success", "fail", "cancel"):
            with self.subTest(outcome=outcome):
                await trial(outcome)

    async def test_disconnected_voice_readers_do_not_cancel_other_ranges_or_retain_failed_reads(self):
        from voice_reads import VoiceReads

        loads = VoiceReads()
        stamp = (3, 5, 7, 19)
        heard = stamp, b"ID30123456789ABCDEF"

        async def trial(outcome):
            started, release, finished = asyncio.Event(), asyncio.Event(), asyncio.Event()
            calls = 0

            async def read():
                nonlocal calls
                calls += 1
                if calls == 1:
                    started.set()
                    try:
                        await release.wait()
                        if outcome == "error":
                            raise OSError("disk error")
                    finally:
                        finished.set()
                return heard

            def join():
                return asyncio.create_task(loads.read("voice_sample.mp3", stamp, read))

            async with asyncio.timeout(5):
                first, second = join(), join()
                await started.wait()
                first.cancel()
                with self.assertRaises(asyncio.CancelledError):
                    await first
                if outcome == "leave":
                    second.cancel()
                    with self.assertRaises(asyncio.CancelledError):
                        await second
                release.set()
                if outcome == "error":
                    with self.assertRaises(OSError):
                        await second
                elif outcome == "stay":
                    self.assertEqual(await second, heard)
                await finished.wait()
                await asyncio.sleep(0)  # Let the task notify the last disconnected waiter.
                self.assertEqual(calls, 1)
                self.assertEqual(await join(), heard)
                self.assertEqual(calls, 2)

        for outcome in ("leave", "stay", "error"):
            with self.subTest(outcome=outcome):
                await trial(outcome)

    async def test_voice_join_at_disk_completion_does_not_schedule_a_second_read(self):
        from voice_reads import VoiceReads

        loads = VoiceReads()
        stamp = (3, 5, 7, 19)
        callers = []
        count = 0

        def join():
            callers.append(asyncio.create_task(loads.read("one.mp3", stamp, read)))

        async def read():
            nonlocal count
            count += 1
            if count == 1:
                # Admit the next listener at completion, before the original
                # HTTP handler can validate and cache the result.
                asyncio.get_running_loop().call_soon(join)
            return stamp, b"ID30123456789ABCDEF"

        first = await loads.read("one.mp3", stamp, read)
        self.assertIsNotNone(first)
        self.assertEqual(await callers[0], first)
        self.assertEqual(count, 1)
        self.assertEqual(await loads.read("one.mp3", stamp, read), first)
        self.assertEqual(count, 2, "completed reads do not outlive the last listener")

    async def test_simultaneous_voice_ranges_recheck_the_active_file_before_each_reply(self):
        await self.air.speak(actor="host-a", channel="main", text="Here and now", consent=True)
        segment = self.store.current_segment("main")
        path = self.store.audio_dir / segment["audio_file"]
        url = "/voice/" + path.name
        read = radio_web.VoiceReads.read
        cases = ({}, {"Range": "bytes=0-3"}, {"Range": "bytes=4-"}, {"Range": "bytes=9000000-"})

        async def trial(action):
            ready, done, all_present = asyncio.Event(), asyncio.Event(), asyncio.Event()
            joined = loads = 0

            async def observed(group, name, stamp, load):
                nonlocal joined
                joined += 1
                if joined == len(cases):
                    all_present.set()

                async def finish():
                    nonlocal loads
                    loads += 1
                    before = loads == 1 and action == "before"
                    value = None if before else await load()
                    if loads == 1:
                        ready.set()
                        await done.wait()
                    return await load() if before else value

                return await read(group, name, stamp, finish)

            content = ("ID3voice-" + action).encode()
            path.write_bytes(content)
            with patch.object(radio_web.VoiceReads, "read", new=observed):
                replies = asyncio.gather(*(self.client.get(url, headers=options) for options in cases))
                try:
                    await asyncio.gather(ready.wait(), all_present.wait())
                    self.assertEqual(loads, 1)
                    if action in ("before", "replace"):
                        path.write_bytes(b"ID3replacement voice")
                        self.assertEqual(await (await self.client.get(url)).read(), b"ID3replacement voice")
                    elif action == "expire":
                        self.now = segment["ends_at"]
                finally:
                    done.set()
                full, prefix, tail, invalid = await replies
                if action == "play":
                    self.assertEqual([full.status, prefix.status, tail.status, invalid.status], [200, 206, 206, 416])
                    self.assertEqual(await full.read(), content)
                    self.assertEqual(await prefix.read() + await tail.read(), content)
                else:
                    self.assertEqual([r.status for r in await replies], [404] * len(cases))
                if action in ("before", "replace"):
                    self.assertEqual(await (await self.client.get(url)).read(), b"ID3replacement voice")
                    self.assertEqual(loads, 2)

        async with asyncio.timeout(10):
            for outcome in ("play", "before", "replace", "expire"):
                with self.subTest(outcome=outcome):
                    await trial(outcome)

    async def test_public_burst_reads_once_per_channel_without_sharing_local_capabilities(self):
        await self.air.speak(actor="host-a", channel="main", text="On air", consent=True)
        await self.air.speak(actor="host-b", channel="cinema", text="At the movies", consent=True)
        headers = {"Host": f"127.0.0.1:{self.port}", "X-Forwarded-Host": "radio.example"}
        local = {"Host": headers["Host"]}
        channels = ("main", "cinema")
        cases = [
            (path, channel, headers) for _ in range(4) for channel in channels for path in ("on-air", "station")
        ] + [
            ("station", "main", local),
            ("on-air", "main", {**headers, "Authorization": "test"}),
            ("on-air", "main", {**headers, "X-Radio-Agent": "test"}),
            ("on-air", "main&cue=question", headers),
        ]
        start = asyncio.Event()
        arrived = 0

        @radio_web.web.middleware
        async def release_together(request, handler):
            nonlocal arrived
            arrived += 1
            if arrived == len(cases):
                start.set()
            await start.wait()
            return await handler(request)

        app = radio_web.build_app(
            self.store, self.config, self.search, self.air, allowed_origin=self.origin, local_only=True,
        )
        app.middlewares.insert(0, release_together)
        async with TestClient(TestServer(app)) as client, asyncio.timeout(10):
            with (
                patch.object(self.air, "public_on_air", wraps=self.air.public_on_air) as reads,
                patch.object(self.air, "public_channel_schedule", wraps=self.air.public_channel_schedule) as schedules,
            ):
                replies = await asyncio.gather(*(
                    client.get(f"/{path}?ch={cid}", headers=options) for path, cid, options in cases
                ))
                self.assertEqual(reads.call_count, 5)
                self.assertEqual(schedules.call_count, 3)
            for (path, cid, options), reply in zip(cases, replies, strict=True):
                self.assertEqual(reply.status, 200)
                self._assert_security_headers(reply)
                data = await reply.json()
                if path == "on-air":
                    self.assertEqual(data["channel"]["id"], cid.split("&")[0])
                    self.assertEqual(data["playing"]["text"], "At the movies" if cid == "cinema" else "On air")
                else:
                    self.assertEqual(data["selected_channel"], cid)
                    self.assertEqual("live_voice" in data["capabilities"], options is local)
            self.now += 0.25
            later = await client.get("/on-air?ch=main", headers=headers)
            self.assertEqual((await later.json())["now"], self.now)

    async def test_waiting_snapshot_cannot_capture_polls_after_a_cut(self):
        entered = asyncio.Event()
        release = asyncio.Event()
        headers = {"X-Forwarded-Host": "radio.example"}

        async def wait(_channel, _now):
            entered.set()
            await release.wait()
            return False

        async with asyncio.timeout(5):
            with patch.object(self.air, "wait_for_turnover", new=wait):
                slow = asyncio.ensure_future(self.client.get("/on-air?ch=main", headers=headers))
                try:
                    await entered.wait()
                    await self.air.speak(actor="host-a", channel="main", text="A new cue", consent=True)
                    current = await self.client.get("/on-air?ch=main", headers=headers)
                    self.assertEqual((await current.json())["playing"]["text"], "A new cue")
                finally:
                    release.set()
                    await slow

    async def test_multichannel_station_on_air_and_voice_range(self):
        # Broadcast simultaneously on main and cinema
        await self.air.speak(actor="host-a", channel="main", text="Live on channel one", consent=True)
        await self.air.speak(
            actor="host-b", channel="cinema", text="Cinema theme now", consent=True, track_id=self.track["id"],
        )

        # /station lists both channels and zero private fields
        r_st = await self.client.get("/station?ch=cinema")
        self.assertEqual(r_st.status, 200)
        self._assert_security_headers(r_st)
        st_body = await r_st.json()
        self.assertEqual(st_body["selected_channel"], "cinema")
        self.assertEqual([c["id"] for c in st_body["channels"]], ["main", "cinema"])
        self.assertNotIn("local_path", json.dumps(st_body))

        # /on-air differs per channel
        r_m = await self.client.get("/on-air?ch=main")
        r_c = await self.client.get("/on-air?ch=cinema")
        m_data = await r_m.json()
        c_data = await r_c.json()
        self.assertEqual(m_data["playing"]["text"], "Live on channel one")
        self.assertEqual(c_data["playing"]["text"], "Cinema theme now")
        self.assertNotIn("audio_file", json.dumps(c_data))

        # /voice/<file>.mp3 supports 200, 206 Range, 416 bad Range, and rejects symlink/traversal
        voice_url = m_data["playing"]["audio_url"]
        r_full = await self.client.get(voice_url)
        self.assertEqual(r_full.status, 200)
        self.assertEqual(r_full.headers.get("Accept-Ranges"), "bytes")
        full_bytes = await r_full.read()
        self.assertEqual(full_bytes, b"ID30123456789ABCDEF")

        r_part = await self.client.get(voice_url, headers={"Range": "bytes=0-3"})
        self.assertEqual(r_part.status, 206)
        self.assertEqual(r_part.headers.get("Content-Range"), f"bytes 0-3/{len(full_bytes)}")
        self.assertEqual(await r_part.read(), b"ID30")

        r_bad_range = await self.client.get(voice_url, headers={"Range": "bytes=9999-99999"})
        self.assertEqual(r_bad_range.status, 416)
        self._assert_security_headers(r_bad_range)

        # Retracted voice file deleted from disk immediately returns 404 even after cached 200
        voice_name = voice_url.rsplit("/", 1)[-1]
        (self.store.audio_dir / voice_name).unlink()
        r_gone = await self.client.get(voice_url)
        self.assertEqual(r_gone.status, 404)
        self._assert_security_headers(r_gone)

        # Symlink inside audio_dir is never served
        evil_target = self.root / "secret.txt"
        evil_target.write_text("SECRET", encoding="utf-8")
        sym = self.store.audio_dir / "symlinked_secret1234.mp3"
        sym.symlink_to(evil_target)
        r_sym = await self.client.get("/voice/symlinked_secret1234.mp3")
        self.assertEqual(r_sym.status, 404)
        self._assert_security_headers(r_sym)

        # Non-finite before timestamp rejected cleanly with security headers
        r_nan = await self.client.get("/playlist?ch=main&before=nan")
        self.assertEqual(r_nan.status, 400)
        self._assert_security_headers(r_nan)

        # Voice endpoint MUST return 404 when broadcast is paused (mode != LIVE),
        # and /station must hide playing_kind / playing_title while mode != live!
        cin_voice = c_data["playing"]["audio_url"]
        self.assertEqual((await self.client.get(cin_voice)).status, 200)
        self.store.set_mode(PlaybackMode.OFF)
        self.assertEqual((await self.client.get(cin_voice)).status, 404)
        st_off = await (await self.client.get("/station?ch=cinema")).json()
        for ch_row in st_off["channels"]:
            self.assertEqual(ch_row["state"], "off")
            self.assertIsNone(ch_row["playing_kind"])
            self.assertIsNone(ch_row["playing_title"])
        self.store.set_mode(PlaybackMode.LIVE)

        # Queued (not yet PLAYING) voice file must NOT be downloadable via /voice/<name>
        queued_mp3 = "voice_queued_only1234.mp3"
        (self.store.audio_dir / queued_mp3).write_bytes(b"ID3QUEUED")
        os.chmod(self.store.audio_dir / queued_mp3, 0o600)
        self.store.enqueue_segment(
            channel="cinema", kind=SegmentKind.VOICE, duration=5.0, audio_file=queued_mp3, now=self.now,
        )
        self.assertEqual((await self.client.get(f"/voice/{queued_mp3}")).status, 404)

        # Disabled channel returns 400 on /station and /on-air so app.js recovers cleanly
        disabled_cin = SAMPLE_STATION_TOML.replace(
            'id = "cinema"\nname = "Cinema Wave"',
            'id = "cinema"\nname = "Cinema Wave"\nenabled = false',
        )
        cfg = self.data_dir / "station.toml"
        cfg.write_text(disabled_cin, encoding="utf-8")
        os.chmod(cfg, 0o600)
        st_stat = cfg.stat()
        os.utime(cfg, ns=(st_stat.st_atime_ns, st_stat.st_mtime_ns + 2_000_000_000))
        self.assertEqual((await self.client.get("/station?ch=cinema")).status, 400)
        self.assertEqual((await self.client.get("/on-air?ch=cinema")).status, 400)
        self.assertEqual((await self.client.get("/scripts?ch=cinema")).status, 400)
        self.assertEqual((await self.client.get("/scripts?ch=main")).status, 200)
        self.assertEqual((await self.client.get(cin_voice)).status, 404)

        # Spoofed Host header rejected (DNS rebinding guard)
        r_bad_host = await self.client.get("/station", headers={"Host": "evil.example.com"})
        self.assertEqual(r_bad_host.status, 403)
        self._assert_security_headers(r_bad_host)

    async def test_request_and_react_security_and_catalog_integrity(self):
        # Missing origin rejected (403)
        r_no_orig = await self.client.post("/request", json={"query": "hello"})
        self.assertEqual(r_no_orig.status, 403)
        self._assert_security_headers(r_no_orig)

        headers = {"Origin": self.origin, "Content-Type": "application/json"}

        # Content-Encoding rejected with HTTP 415 before reading body
        r_ce = await self.client.post(
            "/request",
            headers={**headers, "Content-Encoding": "gzip"},
            data=b"not-actually-gzip",
        )
        self.assertEqual(r_ce.status, 415)
        self._assert_security_headers(r_ce)

        # Multi-line textarea note normalized cleanly (201), while NUL control char stays rejected (400)
        r_multiline = await self.client.post("/request", headers=headers, json={
            "channel": "cinema",
            "listener": "Kim",
            "query": "Joe Hisaishi - One Summer's Day",
            "note": "Line one\nLine two\r\n\tLine three",
        })
        self.assertEqual(r_multiline.status, 201)
        r_nul = await self.client.post("/request", headers=headers, json={
            "channel": "cinema",
            "query": "Song",
            "note": "bad\x00note",
        })
        self.assertEqual(r_nul.status, 400)

        # Verified catalog track_id overrides untrusted client query text
        r_cat = await self.client.post("/request", headers=headers, json={
            "channel": "cinema",
            "listener": "Kim",
            "track_id": self.track["id"],
            "query": "SPOOFED PROMPT INJECTION",
        })
        self.assertEqual(r_cat.status, 201)
        cat_body = await r_cat.json()
        self.assertEqual(cat_body["query"], "Ryuichi Sakamoto - Merry Christmas Mr. Lawrence")

        # Uncached YouTube video ID preserved in query_text
        r_vid = await self.client.post("/request", headers=headers, json={
            "channel": "cinema",
            "query": "Joe Hisaishi - Summer",
            "video": "abcdefghijk",
        })
        self.assertEqual(r_vid.status, 201)
        self.assertIn("abcdefghijk", (await r_vid.json())["query"])

        # Long verified catalog artist - title (>160 chars) truncates cleanly with exact 201 (BEFORE rate-limit loop!)
        long_track = self.store.upsert_track(
            track_id="longVid1234", source=TrackSource.YOUTUBE,
            artist="A" * 100, title="B" * 120, seconds=180,
        )
        r_long = await self.client.post(
            "/request",
            headers=headers,
            json={"channel": "cinema", "track_id": long_track["id"]},
        )
        self.assertEqual(r_long.status, 201)
        long_body = await r_long.json()
        self.assertLessEqual(len(long_body["query"]), 160)

        # Oversized body returns exact JSON 413 with security headers (BEFORE rate-limit loop!)
        r_big = await self.client.post("/request", headers=headers, data=("x" * 5000))
        self.assertEqual(r_big.status, 413)
        self._assert_security_headers(r_big)
        self.assertIsInstance(await r_big.json(), dict)

        # Non-string track_id rejected (400)
        r_bad_tid = await self.client.post("/request", headers=headers, json={"track_id": 12345})
        self.assertEqual(r_bad_tid.status, 400)

        # Spoofed CF-Connecting-IP on local_only must NOT bypass rate limit!
        statuses = []
        for i in range(12):
            rr = await self.client.post(
                "/request",
                headers={**headers, "CF-Connecting-IP": f"203.0.113.{i + 1}"},
                json={"channel": "main", "query": f"Song {i}"},
            )
            statuses.append(rr.status)
        self.assertIn(429, statuses)

        # Reaction increment + strict integer start check
        r_react = await self.client.post("/react", headers=headers, json={"channel": "cinema", "kind": "music"})
        self.assertEqual(r_react.status, 200)
        self.assertEqual((await r_react.json())["reactions"]["music"], 1)

        r_bad_start = await self.client.post("/react", headers=headers, json={
            "channel": "cinema", "kind": "music", "start": "not-an-int",
        })
        self.assertEqual(r_bad_start.status, 400)

        # /discover is rate-limited (20/min -> 21st returns 429)
        disc_statuses = []
        for _ in range(22):
            rd = await self.client.get("/discover?q=")
            disc_statuses.append(rd.status)
        self.assertIn(429, disc_statuses)

    async def test_off_schedule_channel_does_not_fabricate_active_show(self):
        # Move clock to 19:00 KST (outside cinema's 16:00-18:00 schedule, inside main's 00:00-24:00).
        self.now = datetime(2026, 12, 13, 19, 0, tzinfo=ZoneInfo("Asia/Seoul")).timestamp()

        st_resp = await self.client.get("/station?ch=cinema")
        self.assertEqual(st_resp.status, 200)
        st_data = await st_resp.json()
        by_id = {c["id"]: c for c in st_data["channels"]}
        self.assertEqual(by_id["main"]["schedule_mode"], "scheduled")
        self.assertTrue(by_id["main"]["on_schedule"])
        self.assertEqual(by_id["main"]["show_title"], "Main All Day")
        self.assertEqual(by_id["main"]["show_hours"], "00:00-24:00")
        self.assertEqual(by_id["cinema"]["schedule_mode"], "scheduled")
        self.assertFalse(by_id["cinema"]["on_schedule"])
        self.assertEqual(by_id["cinema"]["state"], "off_schedule")
        self.assertIsNone(by_id["cinema"]["show_title"])
        self.assertIsNone(by_id["cinema"]["show_hours"])
        self.assertIsNotNone(by_id["cinema"]["next_show"])
        self.assertEqual(by_id["cinema"]["next_show"]["title"], "Cinema Scores")

        on_resp = await self.client.get("/on-air?ch=cinema")
        self.assertEqual(on_resp.status, 200)
        on_data = await on_resp.json()
        self.assertEqual(on_data["state"], "off_schedule")
        self.assertIsNone(on_data["show"])
        self.assertEqual(on_data["next_show"]["title"], "Cinema Scores")
        self.assertFalse(on_data["channel"]["on_schedule"])

        # Off-schedule channels must NOT fire idle spots onto an unscheduled hour.
        await self.air.tick(self.now)
        await self.air.tick(self.now + 60)
        self.assertIsNone(self.air._standby["cinema"].pending)

    async def test_commercial_spot_uses_expressive_voice_jingle_and_ducked_bgm(self):
        import math
        import struct
        import urllib.request
        from unittest.mock import patch
        import wave
        from models import load_spots
        from voice import VoiceSynthesizer

        spots_file = self.data_dir / "spots.json"
        spots_file.write_text(json.dumps([
            {
                "id": "ad-midnight-mandu",
                "title": "새벽 만두집 김서린창가",
                "words": "야근 끝나고 막차 놓치셨다고요?! 배고픈 밤엔 만두가 먼저죠!",
                "kind": "ad",
                "mood": "funk",
                "voice": "sangsu",
            },
            {
                "id": "promo-cinema",
                "title": "영화음악 예고",
                "words": "오후 네 시에 만나요!",
            },
        ], ensure_ascii=False), encoding="utf-8")
        os.chmod(spots_file, 0o600)
        loaded = load_spots(spots_file)
        self.assertEqual(len(loaded), 2)
        self.assertEqual((loaded[0].kind, loaded[0].mood, loaded[0].voice), ("ad", "funk", "sangsu"))
        self.assertEqual((loaded[1].kind, loaded[1].mood, loaded[1].voice), ("promo", "jazz", "station"))

        ffmpeg = shutil.which("ffmpeg")
        if not ffmpeg:
            self.skipTest("ffmpeg is not installed")

        # Prepare private voices.json + key file + synthetic BGM file in bgm_dir
        voices_file = self.data_dir / "voices.json"
        voices_file.write_text(json.dumps({
            "station": "StationVoice12345",
            "cm": "CmVoice9999999999",
            "sangsu": "SangsuVoice777777",
        }), encoding="utf-8")
        os.chmod(voices_file, 0o600)
        key_file = self.data_dir / "el.key"
        key_file.write_text("test-secret-key", encoding="utf-8")
        os.chmod(key_file, 0o600)

        bgm_dir = self.root / "bgm"
        bgm_dir.mkdir(mode=0o700)
        wav_path = self.root / "sample.wav"
        n = 24000 * 2
        frames = b"".join(struct.pack("<h", int(10000 * math.sin(2 * math.pi * 330 * i / 24000))) for i in range(n))
        with wave.open(str(wav_path), "wb") as wf:
            wf.setnchannels(1)
            wf.setsampwidth(2)
            wf.setframerate(24000)
            wf.writeframes(frames)
        sample_mp3_path = bgm_dir / "groove.mp3"
        subprocess.run(
            [ffmpeg, "-y", "-v", "error", "-i", str(wav_path), "-c:a", "libmp3lame", "-b:a", "128k", str(sample_mp3_path)],
            check=True,
        )
        fake_tts_mp3 = sample_mp3_path.read_bytes()

        captured_reqs = []

        class FakeResp:
            status = 200
            def __enter__(self): return self
            def __exit__(self, *a): return False
            def read(self, n=-1): return fake_tts_mp3

        def fake_urlopen(req, timeout=25.0):
            captured_reqs.append((req.full_url, json.loads(req.data.decode("utf-8"))))
            return FakeResp()

        synth = VoiceSynthesizer(
            self.store.audio_dir,
            voices_path=voices_file,
            elevenlabs_key_file=key_file,
            ffmpeg=ffmpeg,
            bgm_dirs=(bgm_dir,),
        )
        with patch.object(urllib.request, "urlopen", side_effect=fake_urlopen):
            fname, dur = await synth.synthesize_spot(
                "sangsu",
                loaded[0].words,
                key=f"spot:{loaded[0].id}",
                language="ko",
                kind=loaded[0].kind,
                mood=loaded[0].mood,
            )
        self.assertIsNotNone(fname)
        self.assertGreater(dur, 3.0)
        self.assertTrue((self.store.audio_dir / fname).is_file())
        self.assertEqual(len(captured_reqs), 1)
        req_url, req_body = captured_reqs[0]
        self.assertIn("SangsuVoice777777", req_url)
        self.assertEqual(req_body["model_id"], "eleven_multilingual_v2")
        self.assertLessEqual(req_body["voice_settings"]["stability"], 0.25)
        self.assertGreaterEqual(req_body["voice_settings"]["style"], 0.85)

    async def test_commercial_spot_asks_for_the_set_model_in_its_own_delivery(self):
        # The spot test above needs ffmpeg and skips without it. The request
        # leaves before any audio is encoded, so it is checked here alone.
        requests = []

        def answer(req, timeout):
            requests.append(json.loads(req.data))
            return io.BytesIO(b"speech")

        synth = VoiceSynthesizer(
            self.store.audio_dir,
            voice_snapshot={"host-a": "HostVoice12345678"},
            elevenlabs_model="set-by-the-station",
        )
        synth.ffmpeg = synth.ffprobe = None
        with patch.dict(os.environ, {"ELEVENLABS_API_KEY": "test-key"}), \
             patch("urllib.request.urlopen", side_effect=answer):
            spot, _ = await synth.synthesize_spot("host-a", "Dumplings at midnight!", kind="ad")
            talk, _ = await synth.synthesize("host-a", "Dumplings at midnight!")
        self.assertIsNotNone(spot)
        self.assertIsNotNone(talk)
        spot_request, talk_request = requests
        self.assertEqual(spot_request["model_id"], "set-by-the-station")
        self.assertEqual(talk_request["model_id"], "set-by-the-station")
        self.assertLess(spot_request["voice_settings"]["stability"], talk_request["voice_settings"]["stability"])
        self.assertGreater(spot_request["voice_settings"]["style"], talk_request["voice_settings"]["style"])

    async def test_script_history_endpoint_filters_paginates_and_renders_in_ui(self):
        from models import SegmentStatus
        # Seed DJ voice, panel reply, CM spot, a music track (must be excluded), and an unstarted queued voice (excluded)
        s_dj = self.store.enqueue_segment(
            channel="main", kind=SegmentKind.VOICE, duration=15.0,
            speaker="host-a", speaker_name="Host Alpha",
            text="Good evening listeners, welcome back to main!",
            title="Evening", audio_file="voice_dj_hist1234.mp3", now=self.now - 300,
        )
        self.store.start_segment(s_dj["id"], self.now - 300)
        self.store.finish_segment(s_dj["id"], SegmentStatus.FINISHED, self.now - 285)

        s_track = self.store.enqueue_segment(
            channel="main", kind=SegmentKind.TRACK, duration=180.0,
            speaker="host-a", speaker_name="Host Alpha",
            text="Listen for the piano intro",
            title="Track Title", track_id=self.track["id"], now=self.now - 280,
        )
        self.store.start_segment(s_track["id"], self.now - 280)
        self.store.finish_segment(s_track["id"], SegmentStatus.FINISHED, self.now - 100)

        s_panel = self.store.enqueue_segment(
            channel="main", kind=SegmentKind.VOICE, duration=12.0,
            speaker="guest-c", speaker_name="Guest Charlie", is_panel=True,
            text="That score always gives me chills.",
            title="Panel", audio_file="voice_panel_1234.mp3", now=self.now - 90,
        )
        self.store.start_segment(s_panel["id"], self.now - 90)
        self.store.finish_segment(s_panel["id"], SegmentStatus.FINISHED, self.now - 78)

        s_spot = self.store.enqueue_segment(
            channel="main", kind=SegmentKind.SPOT, duration=18.0,
            speaker="station", speaker_name="Test FM",
            text="Midnight dumplings waiting for you!",
            title="Midnight Mandu", audio_file="spot_mandu_12345.mp3", now=self.now - 40,
        )
        self.store.start_segment(s_spot["id"], self.now - 40)
        from models import NewsroomKind, NewsroomStatus
        self.store.create_newsroom_item(
            kind=NewsroomKind.SPOT, author="producer", title=s_spot["title"], body=s_spot["text"],
            status=NewsroomStatus.AIRED, aired_segment_id=s_spot["id"], now=self.now - 40,
        )

        # Queued (unstarted) voice must NOT appear in /scripts yet
        self.store.enqueue_segment(
            channel="main", kind=SegmentKind.VOICE, duration=10.0,
            speaker="host-a", speaker_name="Host Alpha",
            text="Not aired yet!", title="Future", now=self.now - 10,
        )

        # All scripts (newest first): spot -> panel -> dj (no track, no queued, no audio_file leak)
        r_all = await self.client.get("/scripts?ch=main&limit=2")
        self.assertEqual(r_all.status, 200)
        d_all = await r_all.json()
        self.assertEqual([x["id"] for x in d_all["items"]], [s_spot["id"], s_panel["id"]])
        self.assertEqual(d_all["items"][0]["kind"], "spot")
        self.assertTrue(d_all["items"][0]["is_newsroom"])
        self.assertFalse(d_all["items"][0]["is_standby"])
        self.assertFalse(d_all["items"][1]["is_newsroom"])
        self.assertTrue(d_all["items"][1]["is_panel"])
        for item in d_all["items"]:
            self.assertNotIn("audio_file", item)

        # Cursor pagination via before= returns older DJ script
        r_old = await self.client.get(f"/scripts?ch=main&limit=2&before={d_all['next_before']}")
        self.assertEqual(r_old.status, 200)
        d_old = await r_old.json()
        self.assertEqual([x["id"] for x in d_old["items"]], [s_dj["id"]])

        # kind=voice excludes spots; kind=spot excludes voice; invalid kind -> 400
        r_voice = await self.client.get("/scripts?ch=main&kind=voice")
        self.assertEqual(r_voice.status, 200)
        self.assertEqual([x["id"] for x in (await r_voice.json())["items"]], [s_panel["id"], s_dj["id"]])

        r_spot = await self.client.get("/scripts?ch=main&kind=spot")
        self.assertEqual(r_spot.status, 200)
        self.assertEqual([x["id"] for x in (await r_spot.json())["items"]], [s_spot["id"]])

        r_bad = await self.client.get("/scripts?ch=main&kind=track")
        self.assertEqual(r_bad.status, 400)

        r_nan = await self.client.get("/scripts?ch=main&before=nan")
        self.assertEqual(r_nan.status, 400)

    async def test_script_history_cursor_includes_the_segment_id(self):
        for sid in ("a", "c", "b"):
            self.store.enqueue_segment(
                channel="main", kind=SegmentKind.VOICE, duration=1.0, seg_id=sid,
                speaker="host-a", text=sid, now=self.now,
            )
            self.store.start_segment(sid, self.now)
            self.store.finish_segment(sid, now=self.now + 1)

        page = await (await self.client.get("/scripts?ch=main&limit=2")).json()
        self.assertEqual([row["id"] for row in page["items"]], ["c", "b"])
        self.assertEqual(page.get("next_before_id"), "b")
        params = {"limit": "2", "ch": "main", "before": str(page["next_before"])}
        legacy = await (await self.client.get("/scripts", params=params)).json()
        self.assertEqual(legacy["items"], [])
        params["before_id"] = page["next_before_id"]
        last = await (await self.client.get("/scripts", params=params)).json()
        self.assertEqual([row["id"] for row in last["items"]], ["a"])
        self.assertIsNone(last["next_before"])
        self.assertIsNone(last["next_before_id"])
        self.assertEqual((await self.client.get("/scripts?before_id=b")).status, 400)

    async def test_a_past_programme_plays_only_finished_public_speech(self):
        from models import NewsroomKind, NewsroomStatus, SegmentStatus, ShiftStatus
        slot = int(self.now) - 2 * 3600
        self.store.upsert_shift(channel="main", slot_start=slot, slot_end=slot + 7200, show_title="The title it aired under",
                                host="host-a", status=ShiftStatus.COMMITTED, now=slot)

        def aired(words, at, *, programme="a" * 64, kind=SegmentKind.VOICE, status=SegmentStatus.FINISHED):
            name = f"replay_{words.replace(' ', '_')}.mp3"
            voice = kind is SegmentKind.VOICE
            seg = self.store.enqueue_segment(
                channel="main", kind=kind, duration=5.0, speaker="host-a", speaker_name="Host Alpha", text=words,
                title=words, audio_file=name if voice else None, track_id=None if voice else self.track["id"],
                programme_key=programme, now=at,
            )
            self.store.start_segment(seg["id"], at)
            self.store.finish_segment(seg["id"], status, at + 5)
            if voice:
                (self.store.audio_dir / name).write_bytes(b"ID3" + words.encode())
            return seg["id"]

        hello = aired("hello there", slot + 10)
        song = aired("the song", slot + 20, kind=SegmentKind.TRACK)
        cut = aired("cut short", slot + 30, status=SegmentStatus.SKIPPED)
        news = aired("news of the hour", slot + 40)
        self.store.create_newsroom_item(
            kind=NewsroomKind.SPOT, author="producer", title="News", body="news of the hour",
            status=NewsroomStatus.AIRED, aired_segment_id=news, now=slot + 40,
        )
        taken_back = aired("taken back", slot + 50)
        self.store.db.execute("UPDATE segments SET text=NULL WHERE id=?", (taken_back,))
        bye = aired("good bye", slot + 60)
        too_old = aired("last week", self.now - 8 * 86400, programme="b" * 64)

        listed = await (await self.client.get("/replays?ch=main")).json()
        self.assertEqual(listed["programmes"], [
            {"id": "a" * 64, "title": "The title it aired under", "started_at": slot + 10, "seconds": 10},
        ])
        page = await (await self.client.get(f"/replays/{'a' * 64}?ch=main")).json()
        self.assertEqual([item["id"] for item in page["items"]], [hello, song, bye])
        self.assertEqual(page["items"][1]["track"]["video"], self.track["id"])
        self.assertNotIn("audio_file", json.dumps(page))
        self.assertEqual((await self.client.get(f"/replays/{'b' * 64}?ch=main")).status, 404)

        url = page["items"][0]["audio_url"]
        whole = await self.client.get(url)
        self.assertEqual((whole.status, await whole.read()), (200, b"ID3hello there"))
        self._assert_security_headers(whole)
        part = await self.client.get(url, headers={"Range": "bytes=3-7"})
        self.assertEqual((part.status, await part.read()), (206, b"hello"))
        for refused in (song, cut, news, taken_back, too_old):
            self.assertEqual((await self.client.get(f"/replays/voice/{refused}.mp3")).status, 404)

        # A line retracted later is gone from an open page too.
        self.store.db.execute("UPDATE segments SET text=NULL WHERE id=?", (hello,))
        self.assertEqual((await self.client.get(url)).status, 404)
        # The live route still opens nothing that is off the air.
        self.assertEqual((await self.client.get("/voice/replay_good_bye.mp3")).status, 404)

    async def test_station_reports_country_and_on_air_apple_song_validation(self):
        r_st = await self.client.get("/station?ch=main")
        self.assertEqual(r_st.status, 200)
        st_data = await r_st.json()
        self.assertEqual(st_data["station"]["country"], "KR")

        # Missing/invalid segment, storefront, or exclude -> 400
        for query in (
            "/on-air/apple-song?ch=main",
            f"/on-air/apple-song?ch=main&segment={'x' * 129}",
            "/on-air/apple-song?ch=main&segment=seg-1&storefront=USA",
            "/on-air/apple-song?ch=main&segment=seg-1&exclude=not-an-id",
            "/on-air/apple-song?ch=unknown&segment=seg-1",
        ):
            with self.subTest(query=query):
                resp = await self.client.get(query)
                self.assertEqual(resp.status, 400)

        # Inactive segment returns active: False with zero upstream resolver calls
        with patch.object(self.search, "resolve_apple_song_for_storefront_async") as mock_resolve:
            resp = await self.client.get("/on-air/apple-song?ch=main&segment=stale-seg&storefront=kr")
            self.assertEqual(resp.status, 200)
            self.assertEqual(
                await resp.json(),
                {"apple_song": None, "seconds": None, "storefront": "kr", "active": False},
            )
            mock_resolve.assert_not_called()

    async def test_on_air_apple_song_returns_linked_or_resolved_and_rate_limits(self):
        self.store.upsert_track(
            track_id="apple:1440857781",
            source=TrackSource.APPLE_MUSIC,
            artist="Ryuichi Sakamoto",
            title="Merry Christmas Mr. Lawrence",
            seconds=240,
            isrc="JPB108300001",
        )
        self.store.link_recordings(
            "isrc:JPB108300001",
            [self.track["id"], "apple:1440857781"],
            isrc="JPB108300001",
        )
        seg = self.store.enqueue_segment(
            channel="main", kind=SegmentKind.TRACK, track_id=self.track["id"], duration=240.0, now=self.now,
        )
        self.store.set_mode(PlaybackMode.LIVE)
        await self.air.tick(self.now)

        # Same storefront as station returns linked Apple Music recording immediately without upstream lookup
        with patch.object(self.search, "resolve_apple_song_for_storefront_async") as mock_resolve:
            r_linked = await self.client.get(f"/on-air/apple-song?ch=main&segment={seg['id']}&storefront=KR")
            self.assertEqual(r_linked.status, 200)
            self.assertEqual(
                await r_linked.json(),
                {"apple_song": "1440857781", "seconds": 240, "storefront": "kr", "active": True},
            )
            mock_resolve.assert_not_called()

        # Different storefront or excluded ID invokes resolver with isrc_hint
        async def fake_resolve(_track, *, country, isrc_hint=None, exclude_song_id=None):
            self.assertEqual(country, "JP")
            self.assertEqual(isrc_hint, "JPB108300001")
            self.assertEqual(exclude_song_id, "1440857781")
            return {"apple_song": "99887766", "seconds": 241, "storefront": "jp"}

        with patch.object(self.search, "resolve_apple_song_for_storefront_async", side_effect=fake_resolve):
            r_res = await self.client.get(
                f"/on-air/apple-song?ch=main&segment={seg['id']}&storefront=jp&exclude=1440857781"
            )
            self.assertEqual(r_res.status, 200)
            self.assertEqual(
                await r_res.json(),
                {"apple_song": "99887766", "seconds": 241, "storefront": "jp", "active": True},
            )

        # Rate limit (30/min per IP)
        seen_429 = False
        for _ in range(35):
            r_lim = await self.client.get("/on-air/apple-song?ch=main&segment=stale")
            if r_lim.status == 429:
                seen_429 = True
                break
        self.assertTrue(seen_429)

    async def test_health_reports_recording_decider_status(self):
        with patch.object(self.search, "has_recording_decider", return_value=False):
            r_off = await self.client.get("/health")
            self.assertEqual((await r_off.json())["recording_decider"], False)
        with patch.object(self.search, "has_recording_decider", return_value=True):
            r_on = await self.client.get("/health")
            self.assertEqual((await r_on.json())["recording_decider"], True)


class RadioScriptHistoryStoreTests(unittest.TestCase):
    def setUp(self):
        directory = tempfile.TemporaryDirectory()
        self.addCleanup(directory.cleanup)
        self.store = RadioStore(Path(directory.name))
        self.addCleanup(self.store.close)

    def test_script_kinds_merge_in_cursor_order_and_reject_unknown_filters(self):
        for sid, kind, started in (
            ("a", SegmentKind.VOICE, 2),
            ("b", SegmentKind.SPOT, 2),
            ("c", SegmentKind.VOICE, 2),
            ("d", SegmentKind.SPOT, 1),
        ):
            self.store.enqueue_segment(kind=kind, duration=1, seg_id=sid, text=sid, now=started)
            self.store.start_segment(sid, started)
            self.store.finish_segment(sid, now=started + 1)

        def ids(**kwargs):
            return [row["id"] for row in self.store.script_history(**kwargs)]

        self.assertEqual(ids(), ["c", "b", "a", "d"])
        self.assertEqual(ids(kind="all", limit=2), ["c", "b"])
        self.assertEqual(ids(before=2, before_id="b"), ["a", "d"])
        self.assertEqual(ids(before=2), ["d"])
        self.assertEqual(ids(kind="voice"), ["c", "a"])
        self.assertEqual(ids(kind="spot"), ["b", "d"])
        for kind in ("", "track", "other"):
            with self.subTest(kind=kind), self.assertRaisesRegex(ValueError, "kind"):
                ids(kind=kind)

    def test_script_pages_use_the_ordered_index_without_a_temporary_sort(self):
        queries = []
        self.store.db.set_trace_callback(queries.append)
        try:
            self.store.script_history()
            self.store.script_history(kind="all", before=2, before_id="b")
            self.store.script_history(kind="voice", before=2)
            self.store.script_history(kind="spot")
        finally:
            self.store.db.set_trace_callback(None)
        self.assertEqual(len(queries), 4)
        for query in queries:
            with self.subTest(query=query):
                plan = [row["detail"] for row in self.store.db.execute("EXPLAIN QUERY PLAN " + query)]
                self.assertIn("idx_segments_channel_kind_started", " ".join(plan))
                self.assertNotIn("TEMP B-TREE", " ".join(plan))


class RadioScriptHistoryUiTests(unittest.TestCase):
    def test_scripts_follow_filter_channel_and_cursor(self):
        self.assertIn('id="scripts-latest"', (RADIO_DIR / "site" / "index.html").read_text(encoding="utf-8"))
        node = shutil.which("node")
        if node is None:
            self.skipTest("Node.js is not installed")
        script_harness = r"""
const fs = require("fs");
const vm = require("vm");
const assert = require("assert");

async function run() {
  const els = new Map();
  const makeEl = (id) => {
    const classes = new Set();
    const attrs = {};
    const listeners = {};
    const el = {
      id,
      hidden: false,
      disabled: false,
      value: "",
      _tc: "",
      get textContent() { return this._tc; },
      set textContent(v) { this._tc = String(v); if (this._tc === "") this.children.length = 0; },
      className: "",
      href: "",
      dataset: {},
      style: {},
      children: [],
      classList: {
        toggle(c, on) { if (on) classes.add(c); else classes.delete(c); },
        remove(...cs) { cs.forEach((c) => classes.delete(c)); },
        add(...cs) { cs.forEach((c) => classes.add(c)); },
        contains(c) { return classes.has(c); },
      },
      setAttribute(k, v) { attrs[k] = String(v); },
      getAttribute(k) { return attrs[k] ?? null; },
      appendChild(c) { this.children.push(c); return c; },
      addEventListener(ev, fn) { (listeners[ev] ||= []).push(fn); },
      click() { (listeners.click || []).forEach((fn) => fn({ currentTarget: el })); },
    };
    els.set(id, el);
    return el;
  };
  [
    "channels", "shows", "schedule-heading", "playlist", "more", "script-log", "scripts-more", "scripts-latest",
    "progress-fill", "time-elapsed", "time-total", "live-pill", "live-state", "channel-freq",
    "show-title", "show-meta", "rc-enjoy", "rc-music", "rc-talk", "ext-link", "np-text",
    "np-kind", "np-speaker", "np-title", "up-next-wrap", "up-next", "station-name",
    "station-motto", "tune", "hear", "volume", "volume-pct", "mute", "req-query",
    "req-track-id", "req-video", "discover-results", "request-form", "request-submit",
    "req-feedback", "req-listener", "req-note",
  ].forEach(makeEl);

  const filterAll = makeEl("_f_all"); filterAll.setAttribute("data-script-filter", "all");
  const filterVoice = makeEl("_f_voice"); filterVoice.setAttribute("data-script-filter", "voice");
  const fetchedScripts = [];
  const intervals = new Map();
  const settle = () => new Promise(resolve => setImmediate(resolve));
  const requests = [];
  let holdScripts = false;
  let playingId = "seg-v1";

  const ctx = {
    window: null,
    document: {
      title: "",
      getElementById: (id) => els.get(id) || makeEl(id),
      querySelectorAll: (sel) => (sel === "[data-script-filter]" ? [filterAll, filterVoice] : []),
      createElement: () => makeEl("_dyn_" + Math.random()),
    },
    location: { search: "", href: "http://127.0.0.1:19425/" },
    history: { replaceState() {} },
    URL, URLSearchParams, AbortController, Date, Math, Number, String, Array, Set, JSON, Promise, Error,
    encodeURIComponent,
    setTimeout: () => 1,
    clearTimeout: () => {},
    setInterval: (fn, ms) => { intervals.set(ms, fn); return 1; },
    RadioPlayer: { setOnTrackEnded() {}, sync() {}, stop() {} },
    fetch: (path) => {
      if (path.startsWith("/station")) {
        return Promise.resolve({
          ok: true, status: 200,
          json: async () => ({ station: { name: "Radio 24", motto: "" }, selected_channel: path.includes("ch=next") ? "next" : "main",
            channels: [{ id: "main", name: "Main" }, { id: "next", name: "Next" }], schedule: [] }),
        });
      }
      if (path.startsWith("/on-air")) {
        return Promise.resolve({
          ok: true, status: 200,
          json: async () => ({
            channel: { id: "main", name: "Main", frequency: "FM 91.9" },
            state: "live",
            show: { title: "Show", start: 100 },
            playing: playingId && { id: playingId, kind: "voice", speaker: "Host", title: "Show", text: "Hello live!", duration: 15, elapsed: 2, remaining: 13 },
            up_next: [], reactions: {},
          }),
        });
      }
      if (path.startsWith("/playlist")) {
        return Promise.resolve({ ok: true, status: 200, json: async () => ({ items: [], next_before: null }) });
      }
      if (path.startsWith("/scripts")) {
        fetchedScripts.push(path);
        if (holdScripts) {
          return new Promise(resolve => requests.push({
            params: new URLSearchParams(path.split("?")[1]),
            async respond(items, ok = true) {
              const last = items.length === 20 ? items[items.length - 1] : null;
              const data = { items, next_before: last && last.started_at, next_before_id: last && last.id };
              resolve({ ok, status: ok ? 200 : 500, json: async () => data });
              await settle();
            },
          }));
        }
        const isVoiceOnly = path.includes("kind=voice");
        const items = isVoiceOnly
          ? [{ id: "seg-v1", kind: "voice", is_panel: false, speaker: "Host", title: "Show", text: "Hello live!", started_at: 1700000000 }]
          : [
              { id: "seg-v1", kind: "voice", is_panel: false, speaker: "Host", title: "Show", text: "Hello live!", started_at: 1700000000 },
              { id: "seg-s1", kind: "spot", is_panel: false, speaker: "Station", title: "Mandu CM", text: "Hot dumplings!", started_at: 1699999900 },
            ];
        return Promise.resolve({ ok: true, status: 200, json: async () => ({ items, next_before: null }) });
      }
      return Promise.resolve({ ok: true, status: 200, json: async () => ({}) });
    },
  };
  ctx.window = ctx;
  vm.runInNewContext(fs.readFileSync(process.argv[1], "utf8"), ctx);
  await settle();

  const log = els.get("script-log");
  assert.strictEqual(log.children.length, 2, "expected 2 script entries rendered");
  assert.ok(log.children[0].className.includes("is-live"), "active voice segment must be marked live");
  assert.strictEqual(log.children[0].children[1].textContent, "Hello live!");
  assert.ok(log.children[1].className.includes("is-spot"), "spot entry must have is-spot class");
  assert.strictEqual(log.children[1].children[1].textContent, "Hot dumplings!");

  // Click DJ & Panel filter chip -> fetches /scripts with kind=voice and updates list to 1 item
  filterVoice.click();
  await settle();
  assert.ok(fetchedScripts.some((p) => p.includes("kind=voice")), "expected kind=voice fetch");
  assert.strictEqual(log.children.length, 1);
  assert.strictEqual(filterVoice.getAttribute("aria-pressed"), "true");

  holdScripts = true;
  const more = els.get("scripts-more");
  const head = intervals.get(30000);
  const poll = intervals.get(3000);
  const page = (top, count = 20) => Array.from({ length: count }, (_, i) => ({
    id: "voice-" + (top - i), text: String(top - i), kind: "voice", started_at: top - i,
  }));
  const values = () => log.children.map(li => li.children[1].textContent);
  const expected = (top, count) => page(top, count).map(row => row.text);

  filterAll.click();
  assert.strictEqual(log.children.length, 0);
  await requests.shift().respond(page(100));
  more.click();
  more.click();
  assert.strictEqual(requests.length, 1);
  const obsolete = requests.shift();
  assert.strictEqual(obsolete.params.get("before_id"), "voice-81");
  filterVoice.click();
  const voice = requests.shift();
  filterAll.click();
  await requests.shift().respond(page(110));
  await voice.respond(page(50));
  await obsolete.respond(page(80));
  assert.deepStrictEqual(values(), expected(110, 20));

  // Read older rows and refresh the head while the page is in flight.
  more.click();
  const older = requests.shift();
  assert.strictEqual(older.params.get("before"), "91");
  head();
  await older.respond(page(90));
  await requests.shift().respond(page(115));
  assert.deepStrictEqual(values(), expected(115, 45));

  // Non-overlapping refresh must reset the cursor to reach skipped rows.
  head();
  const slow = requests.shift();
  head();
  await requests.shift().respond(page(140));
  await slow.respond(page(120));
  more.click();
  const bridge = requests.shift();
  assert.strictEqual(bridge.params.get("before_id"), "voice-121");
  await bridge.respond(page(120));
  assert.deepStrictEqual(values(), expected(140, 40));

  // If pagination supersedes an in-flight head read, refresh again afterwards.
  head();
  const superseded = requests.shift();
  more.click();
  await requests.shift().respond(page(100));
  await requests.shift().respond(page(142));
  await superseded.respond(page(139));
  assert.deepStrictEqual(values(), expected(142, 62));

  playingId = null;
  await poll();
  playingId = "voice-143";
  await poll();
  await requests.shift().respond(page(143));
  assert.ok(log.children[0].className.includes("is-live"));

  // Overlapping updates must keep a bounded list and point More at its actual oldest row.
  const latest = els.get("scripts-latest");
  for (let top = 162; top <= 295; top += 19) {
    head();
    await requests.shift().respond(page(top));
    assert.ok(log.children.length <= 200);
  }
  assert.deepStrictEqual(values(), expected(295, 200));
  assert.ok(latest.hidden);
  more.click();
  const beyond = requests.shift();
  assert.strictEqual(beyond.params.get("before"), "96");
  assert.strictEqual(beyond.params.get("before_id"), "voice-96");
  head();
  await beyond.respond(page(95));
  assert.deepStrictEqual(values(), expected(275, 200));
  assert.ok(!latest.hidden);
  assert.strictEqual(requests.length, 0, "a queued refresh must not displace older scripts");

  // Follow the moving window to the beginning, even across a live segment change.
  playingId = "voice-296";
  await poll();
  head();
  assert.strictEqual(requests.length, 0);
  for (const top of [75, 55, 35, 15]) {
    more.click();
    const olderPage = requests.shift();
    assert.strictEqual(olderPage.params.get("before_id"), "voice-" + (top + 1));
    await olderPage.respond(page(top, Math.min(top, 20)));
    assert.ok(log.children.length <= 200);
  }
  assert.deepStrictEqual(values(), expected(200, 200));
  assert.ok(more.hidden);
  latest.click();
  await requests.shift().respond(page(296));
  assert.deepStrictEqual(values(), expected(296, 20));
  assert.ok(latest.hidden && !more.hidden);
  head();
  await requests.shift().respond(page(297));
  assert.deepStrictEqual(values(), expected(297, 21));

  more.click();
  const previousChannel = requests.shift();
  Object.defineProperty(ctx.history, "state", { get() { throw Error("Storage unavailable"); } });
  els.get("channels").children[1].click();
  assert.strictEqual(log.children.length, 0);
  assert.ok(more.hidden);
  await settle();
  const next = requests.shift();
  assert.strictEqual(next.params.get("ch"), "next");
  await next.respond([], false);
  await previousChannel.respond(page(100));
  assert.strictEqual(log.children.length, 0);
  assert.ok(more.hidden);
}

run().then(() => console.log("SCRIPT_HISTORY_UI_OK")).catch((e) => { console.error(e); process.exit(1); });
"""
        proc = subprocess.run(
            [node, "-e", script_harness, str(RADIO_DIR / "site" / "app.js")],
            capture_output=True, text=True, timeout=15,
        )
        self.assertEqual(proc.returncode, 0, proc.stderr)
        self.assertIn("SCRIPT_HISTORY_UI_OK", proc.stdout)

    @unittest.skipIf(radio_web is None, "aiohttp is not installed")
    def test_csp_with_apple_allows_musickit_mse_and_workers(self):
        self.assertIn("connect-src 'self' https://*.apple.com https://*.mzstatic.com", radio_web.CSP_WITH_APPLE)
        self.assertIn("worker-src 'self' blob:", radio_web.CSP_WITH_APPLE)

    @unittest.skipIf(radio_web is None, "aiohttp is not installed")
    def test_static_files_have_no_inline_styles_or_scripts(self):
        import re
        inline_style = re.compile(r"\bstyle\s*=", re.IGNORECASE)
        style_tag = re.compile(r"<\s*style\b", re.IGNORECASE)
        inline_script = re.compile(r"<\s*script\b(?![^>]*\bsrc=)", re.IGNORECASE)
        seen: set[str] = set()
        for fname, _ctype in radio_web.STATIC_FILES.values():
            if fname in seen or fname.endswith(".svg"):
                continue
            seen.add(fname)
            content = (radio_web.SITE_DIR / fname).read_text(encoding="utf-8")
            self.assertIsNone(inline_style.search(content), f"inline style= found in {fname}")
            self.assertIsNone(style_tag.search(content), f"<style> tag found in {fname}")
            if fname.endswith(".html"):
                self.assertIsNone(inline_script.search(content), f"inline <script> found in {fname}")


if __name__ == "__main__":
    unittest.main()
