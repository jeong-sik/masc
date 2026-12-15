"""Private studio work moves between Patchbay recipients, never onto the air."""

import sys
from pathlib import Path
import tempfile
import tomllib
import unittest
from unittest.mock import patch

sys.path.insert(0, str(Path(__file__).resolve().parent))
from test_radio_web import _load_script
from models import MAX_CONFIG_BYTES, StationConfig


STATION = """
[station]
auto_dj_enabled = false
[participants]
hosts = ["on-air"]
panelists = ["guest"]
[participants.speech.guest]
direction = "just for this guest"

[studio.window]
label = "오늘 궁금한 사람"
direction = "보고 들은 차이를 좁혀 보기"
[studio.old-records]
label = "음반 수집가"
[studio.fact-check]
label = "자료 확인"
"""


class PortInstallation(unittest.TestCase):
    def setUp(self):
        folder = tempfile.TemporaryDirectory()
        self.addCleanup(folder.cleanup)
        self.root = Path(folder.name)
        (self.root / ".masc").mkdir(mode=0o700)
        self.data = self.root / "station.toml"
        self.data.write_text(STATION)
        self.data.chmod(0o600)

    def install(self, *args):
        installer = _load_script("install-radio.py")
        options = installer.build_parser().parse_args([
            "--base-path", str(self.root), "--masc-port", "8935", "--data-dir", str(self.root),
            "--installation", "evening", *args,
        ])
        with patch.object(installer, "_release_source", return_value="test-main"):
            return installer.install_radio(options)

    def test_roles_are_ports_and_the_patch_owns_the_recipient(self):
        result = self.install()
        manifest = tomllib.loads(Path(result["manifest_path"]).read_text())
        declaration = tomllib.loads(Path(result["declaration_path"]).read_text())
        bindings = {b["id"]: b for b in declaration["webhooks"]}
        for port in ("studio-window", "studio-old-records", "studio-fact-check"):
            self.assertEqual(manifest["world"]["outputs"][port]["lanes"], [f"radio/{port}"])
            self.assertEqual(bindings[port]["output_id"], port)
            self.assertEqual(bindings[port]["identity"], {"kind": "installation"})
        patch_path = Path(result["patch_path"])
        cables = {c["from"]: c["to"] for c in tomllib.loads(patch_path.read_text())["cables"]}
        self.assertNotIn("addon:evening/evening.out.studio-old-records", cables)
        self.assertNotIn("addon:evening/evening.out.studio-window", cables)
        self.assertNotIn("addon:evening/evening.out.studio-fact-check", cables)
        self.assertEqual(cables["addon:evening/evening.out.mic-on-air"], "keeper:on-air.in.inbox")
        self.assertEqual(result["studio_outputs"]["old-records"], "addon:evening/evening.out.studio-old-records")
        rewired = patch_path.read_text() + """
[[cables]]
id = "reader"
from = "addon:evening/evening.out.studio-old-records"
to = "group:collectors.in.dispatch_one"
wake = "now"
when = "any"
exclude_actor = false
"""
        patch_path.write_text(rewired)
        again = self.install()
        self.assertTrue(again["patch_preserved"])
        self.assertEqual(patch_path.read_text(), rewired)
        self.assertEqual(again["digest"], result["digest"])

    def test_large_declaration_is_refused_before_it_can_block_reinstallation(self):
        station = STATION + "".join(f'[studio.r{i}]\nlabel="x"\n' for i in range(4000))
        self.assertLess(len(station.encode()), MAX_CONFIG_BYTES)
        self.data.write_text(station)
        with self.assertRaisesRegex(ValueError, "declaration"):
            self.install("--dry-run")
        self.data.write_text(STATION)
        self.assertTrue(self.install()["changed"])

    def test_studio_seats_are_not_broadcast_participants(self):
        station = StationConfig.load(self.data)
        self.assertEqual(station.all_participants(), (["on-air"], ["guest"]))
        self.assertFalse(station.is_participant("old-records"))
        self.data.write_text(STATION + 'keeper = "someone"\n')
        with self.assertRaises(ValueError):
            StationConfig.load(self.data)
