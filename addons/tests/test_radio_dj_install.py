"""Exercise Radio DJ installation in an isolated workspace without playing audio."""

import json
import os
from pathlib import Path
import subprocess
import sys
import tempfile
import tomllib
import unittest


INSTALL = Path(__file__).resolve().parents[2] / "scripts" / "install-radio-dj-lane.py"

# Only the host capability checks need stand-ins off macOS. Do not start the player.
COMMAND = """
import runpy, sys, shutil
from unittest.mock import patch

sys.argv.pop(0)
installer = runpy.run_path(sys.argv[0])
with patch.object(sys, 'platform', 'darwin'), patch.object(shutil, 'which', return_value='/usr/bin/true'):
    installer['main']()
"""


class RadioUpgrade(unittest.TestCase):
    def setUp(self):
        sandbox = tempfile.TemporaryDirectory()
        self.addCleanup(sandbox.cleanup)
        self.base = Path(sandbox.name).resolve()
        self.config = self.base / "settings"
        self.config.mkdir()
        self.path = self.config / "lane-addons" / "radio-dj.toml"
        self.catalog = self.base / "신청 곡.toml"
        self.catalog.write_text("tracks = []\n")
        self.source = ["--catalog", self.catalog, "--keeper", "evening"]
        self.reuse = ["--reuse-installed"]

    def cli(self, *args, failed=False):
        result = subprocess.run(
            [sys.executable, "-B", "-c", COMMAND, INSTALL, "--base-path", self.base, *args],
            env={"PATH": os.defpath, "HOME": str(self.base), "MASC_CONFIG_DIR": "settings"},
            cwd=self.base, capture_output=True, text=True, check=False,
        )
        self.assertEqual(result.returncode != 0, failed, result.stderr)
        self.assertNotIn("Traceback", result.stderr)
        self.assertNotIn("private-test-key", result.stdout + result.stderr)
        if failed:
            self.assertEqual("", result.stdout)
            return result.stderr
        return result.stdout

    @staticmethod
    def manifest(source):
        return Path(tomllib.loads(source)["manifest_path"])

    def test_upgrade_keeps_provider_and_panel_and_does_not_overwrite(self):
        key = self.base / "key"
        key.write_text("private-test-key")
        key.chmod(0o600)
        panel = self.base / "panel.toml"
        panel.write_text('[voices]\nguest = "alternate"\n')
        token = self.base / "token"
        token.write_text("private-test-key")
        soloist = self.base / "soloist"
        (soloist / "data").mkdir(parents=True)
        (soloist / "soloist").touch(mode=0o700)
        before = self.cli(*self.source, "--elevenlabs-key-file", key, "--elevenlabs-voice-id", "host",
                          "--panel-voices", panel, "--spotify-soloist-dir", soloist,
                          "--apple-music-token-file", token, "--listener-port", "8122", "--write")
        old = self.manifest(before)
        panel.unlink()  # the installed package has its own copy
        self.assertEqual(before, self.cli(*self.reuse))
        original = "enabled = false\n" + before.replace('run_id = "radio-dj"', 'run_id = "evening"')
        self.path.write_text(original)
        fresh = self.cli(*self.reuse, "--patchbay", "--listener-wake-port", "8929")
        self.assertEqual(original, self.path.read_text())
        declaration = tomllib.loads(fresh)
        self.assertFalse(declaration["enabled"])
        self.assertEqual("evening", declaration["run_id"])
        self.assertEqual(["listener"], [hook["id"] for hook in declaration["webhooks"]])
        new = self.manifest(fresh)
        self.assertNotEqual(new, old)
        self.assertEqual((old.parent / "panel-voices.toml").read_bytes(),
                         (new.parent / "panel-voices.toml").read_bytes())
        manifest = tomllib.loads(new.read_text())
        self.assertIn("radio_dialogue", manifest["world"]["tools"]["export"])
        self.assertTrue(new.with_name("dialogue.py").is_file())
        updated = manifest["command"]
        for flag, value in (("--keeper", "evening"), ("--elevenlabs-key-file", key),
                            ("--elevenlabs-voice-id", "host"), ("--spotify-soloist-dir", soloist),
                            ("--catalog", self.catalog), ("--apple-music-token-file", token),
                            ("--listener-port", 8122), ("--listener-wake-port", 8929)):
            self.assertEqual(str(value), updated[updated.index(flag) + 1])
        self.assertIn("--patchbay", updated)
        self.assertNotIn("private-test-key", new.read_text())
        self.path.write_text(fresh)  # simulate applying the update through the editor
        self.assertEqual(fresh, self.cli(*self.reuse))
        self.cli(*self.reuse, "--write", failed=True)
        self.assertEqual(fresh, self.path.read_text())

    def test_speech_prefetch_is_opt_in_and_can_be_removed_on_reuse(self):
        self.cli(*self.source, "--prefetch-speech", failed=True)
        key = self.base / "key"
        key.write_text("private-test-key")
        key.chmod(0o600)
        before = self.cli(*self.source, "--patchbay", "--elevenlabs-key-file", key,
                          "--elevenlabs-voice-id", "host", "--write")
        enabled = self.cli(*self.reuse, "--prefetch-speech")
        self.assertIn("--prefetch-speech", tomllib.loads(self.manifest(enabled).read_text())["command"])
        self.assertTrue((self.manifest(enabled).parent / "speech_queue.py").is_file())
        self.path.write_text(enabled)
        self.assertEqual(self.cli(*self.reuse), enabled)
        self.assertEqual(self.cli(*self.reuse, "--no-prefetch-speech"), before)
        self.assertIn("play-prepared-show", self.cli("--connect", "playback"))
        self.cli("--connect", "playback", "--no-prefetch-speech", failed=True)
        self.assertEqual(self.path.read_text(), enabled)

    def renderer(self, option="--status-fd=FD", exit_code=0):
        binary = self.base / "runtime"
        binary.write_text(
            "#!/bin/sh\n"
            'printf "%s\\n" "$*" >> invoked\n'
            '[ "$*" = "voice-render --help=plain" ] || exit 1\n'
            f"printf '%s\\n' '       {option}'\n"
            f"exit {exit_code}\n"
        )
        binary.chmod(0o700)
        return binary

    def test_runtime_must_support_an_inherited_status_descriptor(self):
        for option, code in [("--agent=KEEPER", 0), ("--status-fd-old=FD", 0), ("--status-fd=FD", 1)]:
            with self.subTest(option=option, code=code):
                error = self.cli(*self.source, "--runtime-tts", self.renderer(option, code), "--write", failed=True)
                self.assertIn("--status-fd", error)
                self.assertFalse(self.path.exists())
        self.assertEqual(["voice-render --help=plain"] * 3, (self.base / "invoked").read_text().splitlines())

    def test_never_launches_a_runtime_inherited_from_a_manifest(self):
        binary = self.renderer()
        before = self.cli(*self.source, "--runtime-tts", binary, "--write")
        invoked = self.base / "invoked"
        invoked.unlink()
        self.assertIn("--runtime-tts", self.cli(*self.reuse, failed=True))
        self.assertFalse(invoked.exists())
        self.assertEqual(before, self.cli(*self.reuse, "--runtime-tts", binary))
        self.assertTrue(invoked.exists())

    def test_switch_to_runtime_reuses_guest_names_without_provider_ids(self):
        key = self.base / "key"
        key.write_text("private-test-key")
        key.chmod(0o600)
        voices = self.base / "old.toml"
        voices.write_text('[voices]\n"손님" = "alternate"\n')
        before = self.cli(*self.source, "--elevenlabs-key-file", key, "--elevenlabs-voice-id", "host",
                          "--panel-voices", voices, "--write")
        key.unlink()
        fresh = self.cli(*self.reuse, "--runtime-tts", self.renderer())
        self.assertEqual(before, self.path.read_text())
        manifest = self.manifest(fresh)
        command = tomllib.loads(manifest.read_text())["command"]
        self.assertNotIn("--elevenlabs-voice-id", command)
        self.assertNotIn("--elevenlabs-key-file", command)
        self.assertIn("--runtime-tts", command)
        self.assertEqual({"keepers": ["손님"]}, tomllib.loads((manifest.parent / "panel-voices.toml").read_text()))

    def test_unknown_options_and_foreign_packages_are_not_silently_imported(self):
        before = self.cli(*self.source, "--write")
        old = self.manifest(before)
        content = old.read_text()
        command = tomllib.loads(content)["command"]
        for suffix in [["--future", "option"], ["--keeper", "other"], ["--catalog"]]:
            updated = content.replace(json.dumps(command, ensure_ascii=False),
                                      json.dumps(command + suffix, ensure_ascii=False))
            old.write_text(updated)
            self.cli(*self.reuse, failed=True)
        other = self.base / "external" / old.parent.name / "lane.toml"
        other.parent.mkdir(parents=True)
        other.write_text(content)
        self.path.write_text(before.replace(str(old), str(other)))
        self.cli(*self.reuse, failed=True)
        self.assertEqual(other, self.manifest(self.path.read_text()))

    def test_operator_webhooks_are_not_replaced(self):
        before = self.cli(*self.source, "--write")
        custom = before + """
[[webhooks]]
id = "alerts"
output_id = "playback"
direction = "inbound"
protocol = "masc_v1"
identity = { kind = "installation" }
secret_name = "signing"
"""
        signing = self.base / ".masc/secrets/lane-webhooks/radio-dj/listener/signing"
        for conflict in [custom.replace('"alerts"', '"listener"'),
                         custom.replace('kind = "installation"', 'kind = "keeper", keeper = "other"')]:
            self.path.write_text(conflict)
            self.cli(*self.reuse, "--listener-wake-port", "8929", failed=True)
            self.assertEqual(conflict, self.path.read_text())
            self.assertFalse(signing.exists())
        self.path.write_text(custom)
        fresh = self.cli(*self.reuse, "--listener-wake-port", "8929")
        self.assertEqual(["alerts", "listener"], [record["id"] for record in tomllib.loads(fresh)["webhooks"]])

    def test_removed_listener_is_not_reenabled_by_the_previous_command(self):
        original = self.cli(*self.source, "--listener-wake-port", "8929", "--write")
        signing = self.base / ".masc/secrets/lane-webhooks/radio-dj/listener/signing"
        signing.unlink()
        self.assertIn("--listener-wake-port", self.cli(*self.reuse, failed=True))
        self.assertFalse(signing.exists())
        self.path.write_text(original.split("[[webhooks]]")[0])
        updated = self.cli(*self.reuse)
        self.assertNotIn("webhooks", tomllib.loads(updated))
        self.assertNotIn("--listener-wake-port", tomllib.loads(self.manifest(updated).read_text())["command"])
        self.assertFalse(signing.exists())
        self.path.write_text(original.replace('id = "listener"', 'id = "other-mail"'))
        updated = self.cli(*self.reuse)
        self.assertEqual(["other-mail"], [hook["id"] for hook in tomllib.loads(updated)["webhooks"]])
        manifest = tomllib.loads(self.manifest(updated).read_text())
        self.assertIn("mail", manifest["world"]["outputs"])
        self.assertNotIn("--listener-wake-port", manifest["command"])
        self.assertFalse(signing.exists())

    def test_connect_rejects_mixed_webhook_owners(self):
        installed = self.cli(*self.source, "--listener-wake-port", "8935", "--write")
        second = """
[[webhooks]]
id = "alerts"
direction = "inbound"
output_id = "playback"
protocol = "masc_v1"
identity = { kind = "keeper", keeper = "other" }
secret_name = "signing"
"""
        self.path.write_text(installed + second)
        self.assertIn("identity", self.cli("--connect", "listener", "--write", failed=True))
        self.assertFalse((self.config / "patches").exists())
        self.path.write_text(installed + second.replace('kind = "keeper", keeper = "other"', 'kind = "installation"'))
        self.assertIn("mail-to-host", self.cli("--connect", "listener"))

    def test_connect_rejects_incompatible_saved_ports(self):
        source = self.cli(*self.source, "--listener-wake-port", "8935", "--listener-port", "8001", "--write")
        manifest = self.manifest(source)
        original = manifest.read_text()
        for port in ("8935", "80000"):
            manifest.write_text(original.replace('"8001"', json.dumps(port)))
            self.assertIn("port", self.cli("--connect", "listener", "--write", failed=True))
        self.assertFalse((self.config / "patches").exists())

    def test_connect_listener_uses_the_installed_run_and_keeper_only(self):
        original = self.cli(*self.source, "--listener-wake-port", "8935", "--write")
        changed = original.replace('run_id = "radio-dj"', 'run_id = "evening-show"')
        self.path.write_text(changed)
        patches = self.config / "patches"
        preview = self.cli("--connect", "listener")
        self.assertFalse(patches.exists())
        plan = tomllib.loads(preview)
        self.assertTrue(plan["patch"]["enabled"])
        self.assertFalse(plan["patch"]["operator_authority"])
        self.assertEqual([{"id": "mail-to-host", "from": "addon:evening-show/radio-dj.out.mail",
                           "to": "keeper:evening.in.inbox", "wake": "now", "when": "any"}],
                         plan["cables"])
        target = patches / "radio-dj-listener.toml"
        self.assertEqual(preview, self.cli("--connect", "listener", "--write"))
        before = target.stat()
        self.assertEqual(preview, self.cli("--connect", "listener", "--write"))
        self.assertEqual(before.st_ino, target.stat().st_ino)
        self.assertEqual(preview, target.read_text())
        self.assertEqual(changed, self.path.read_text())
        self.assertNotIn(str(self.base), preview)
        self.assertNotIn("signing", preview)
        self.assertIn("--connect", self.cli("--connect", "listener", "--keeper", "other", failed=True))

    def test_connect_listener_preserves_disabled_or_edited_routes(self):
        self.cli(*self.source, "--listener-wake-port", "8935", "--write")
        args = ("--connect", "listener")
        plan = self.cli(*args)
        patches = self.config / "patches"
        patches.mkdir()
        target = patches / "radio-dj-listener.toml"
        custom = patches / "my-show.toml"
        all_outputs = plan.replace(".out.mail", ".out.all").replace("evening", "moderator")
        for path, body in ((custom, plan), (custom, plan.replace("evening", "moderator")),
                           (custom, all_outputs), (custom, all_outputs.replace("enabled = true", "enabled = false")),
                           (target, plan.replace("enabled = true", "enabled = false")),
                           (target, "unreadable !!!")):
            with self.subTest(name=path.name):
                path.write_text(body)
                self.assertIn(path.name, self.cli(*args, "--write", failed=True))
                self.assertEqual(body, path.read_text())
                path.unlink()
                self.assertEqual([], list(patches.iterdir()))

    def test_connect_listener_does_not_restore_removed_notifications(self):
        original = self.cli(*self.source, "--write")
        args = ("--connect", "listener", "--write")
        self.assertIn("--listener-wake-port", self.cli(*args, failed=True))
        fresh = self.cli(*self.reuse, "--listener-wake-port", "8935")
        self.assertEqual(original, self.path.read_text())
        self.assertIn("--listener-wake-port", self.cli(*args, failed=True))
        for source in ('enabled = false\n' + fresh, fresh.split("[[webhooks]]")[0],
                       fresh.replace('operator_authority = true', 'operator_authority = false'),
                       fresh.replace('output_id = "mail"', 'output_id = "playback"'),
                       fresh.replace('run_id = "radio-dj"', 'run_id = "broken/jack"'),
                       fresh.replace('run_id = "radio-dj"', 'run_id = "broken:jack"')):
            self.path.write_text(source)
            self.cli(*args, failed=True)
            self.assertEqual(source, self.path.read_text())
        self.path.write_text(fresh)
        signing = self.base / ".masc/secrets/lane-webhooks/radio-dj/listener/signing"
        signing.unlink()
        self.assertIn("signing", self.cli(*args, failed=True))
        self.assertFalse(signing.exists())
        self.assertFalse((self.config / "patches").exists())

    def test_listener_target_respects_keeper_names(self):
        source = self.cli(*self.source, "--listener-wake-port", "8935", "--write")
        manifest = self.manifest(source)
        original = manifest.read_text()
        for name in ("Evening", "tool_usage", "a" * 129, "..", "broken/keeper"):
            manifest.write_text(original.replace('"evening"', json.dumps(name)))
            self.assertIn("Keeper", self.cli("--connect", "listener", "--write", failed=True))
        self.assertFalse((self.config / "patches").exists())
        manifest.write_text(original.replace('"evening"', '"evening.in.live"'))
        cable = tomllib.loads(self.cli("--connect", "listener"))["cables"][0]
        self.assertEqual("keeper:evening.in.live.in.inbox", cable["to"])


    def test_connect_playback_requires_explicit_patchbay_and_operator_rights(self):
        original = self.cli(*self.source, "--write")
        args = ("--connect", "playback", "--write")
        self.assertIn("--patchbay", self.cli(*args, failed=True))
        fresh = self.cli(*self.reuse, "--patchbay")
        self.assertEqual(original, self.path.read_text())
        self.path.write_text(fresh.replace("operator_authority = true", "operator_authority = false"))
        self.assertIn("operator", self.cli(*args, failed=True))
        self.path.write_text(fresh)
        manifest = self.manifest(fresh)
        saved = manifest.read_text()
        for old, new in (('tool = "lane_act"', 'tool = "other"'),
                         ('invocation = "host_context"', 'invocation = "direct"'),
                         ('invocation = "host_context"', '')):
            with self.subTest(field=old, replacement=new):
                manifest.write_text(saved.replace(old, new))
                self.cli(*args, failed=True)
        self.assertFalse((self.config / "patches").exists())

    def test_playback_does_not_route_to_an_outbound_webhook(self):
        original = self.cli(*self.source, "--patchbay", "--listener-wake-port", "8935", "--write")
        hook = """
[[webhooks]]
id = "relay"
direction = "outbound"
action_id = "radio_start"
destination = "https://example.org/station"
protocol = "masc_v1"
identity = { kind = "installation" }
secret_name = "signing"
"""
        self.path.write_text(original + hook)
        for suffix in ((), ("--write",)):
            with self.subTest(suffix=suffix):
                error = self.cli("--connect", "playback", *suffix, failed=True)
                self.assertIn("radio_start", error)
                self.assertNotIn("https:", error)
        self.assertEqual(original + hook, self.path.read_text())
        self.assertFalse((self.config / "patches").exists())
        self.path.write_text(original + hook.replace("radio_start", "radio_control"))
        self.assertIn("play-prepared-show", self.cli("--connect", "playback"))
        self.assertIn("mail-to-host", self.cli("--connect", "listener"))

    def test_install_both_cables_independently_on_a_custom_run(self):
        original = self.cli(*self.source, "--patchbay", "--listener-wake-port", "8935", "--write")
        changed = original.replace('run_id = "radio-dj"', 'run_id = "late-show"')
        self.path.write_text(changed)
        patches = self.config / "patches"
        args = ("--connect", "playback")
        preview = self.cli(*args)
        self.assertFalse(patches.exists())
        self.assertEqual(preview, self.cli(*args, "--write"))
        playback = tomllib.loads(preview)
        self.assertTrue(playback["patch"]["operator_authority"])
        self.assertEqual([{"id": "play-prepared-show", "from": "tool:radio_start.out.succeeded",
                           "to": "addon:late-show/radio-dj.in.act:radio_start",
                           "wake": "now", "when": "any"}], playback["cables"])
        self.assertEqual(["radio-dj-playback.toml"], [p.name for p in patches.iterdir()])
        self.cli("--connect", "listener", "--write")
        listener = tomllib.loads((patches / "radio-dj-listener.toml").read_text())
        self.assertFalse(listener["patch"]["operator_authority"])
        self.assertEqual("addon:late-show/radio-dj.out.mail", listener["cables"][0]["from"])
        self.assertEqual(preview, self.cli(*args, "--write"))
        self.assertEqual(changed, self.path.read_text())
        self.assertFalse((self.manifest(changed).parent / "install_patch.py").exists())

    def test_playback_requires_an_installation_visible_to_patchbay(self):
        original = self.cli(*self.source, "--patchbay", "--write")
        hook = """
[[webhooks]]
id = "alerts"
direction = "inbound"
output_id = "playback"
protocol = "masc_v1"
identity = { kind = "keeper", keeper = "other" }
secret_name = "signing"
"""
        for owner in ("other", "evening"):
            with self.subTest(owner=owner):
                source = original + hook.replace('"other"', f'"{owner}"')
                self.path.write_text(source)
                for extra in ((), ("--write",)):
                    self.assertIn("Keeper", self.cli("--connect", "playback", *extra, failed=True))
                self.assertFalse((self.config / "patches").exists())
                self.assertEqual(source, self.path.read_text())
        self.path.write_text(original + hook.replace('kind = "keeper", keeper = "other"', 'kind = "installation"'))
        self.assertIn("play-prepared-show", self.cli("--connect", "playback", "--write"))

    def test_playback_connection_preserves_a_prior_manual_patch(self):
        self.cli(*self.source, "--patchbay", "--write")
        args = ("--connect", "playback")
        patch = self.cli(*args).replace("enabled = true", "enabled = false")
        patches = self.config / "patches"
        patches.mkdir()
        custom = patches / "previous.toml"
        custom.write_text(patch)
        self.assertIn(custom.name, self.cli(*args, "--write", failed=True))
        self.assertEqual([custom], list(patches.iterdir()))
        self.assertEqual(patch, custom.read_text())

    def test_connect_does_not_follow_links(self):
        self.cli(*self.source, "--patchbay", "--write")
        args = ("--connect", "playback", "--write")
        outside = self.base / "private"
        outside.mkdir()
        patches = self.config / "patches"
        patches.symlink_to(outside, target_is_directory=True)
        self.cli(*args, failed=True)
        self.assertEqual([], list(outside.iterdir()))
        patches.unlink()
        patches.mkdir()
        (patches / "radio-dj-playback.toml").symlink_to(outside / "external")
        self.cli(*args, failed=True)
        self.assertEqual([], list(outside.iterdir()))


if __name__ == "__main__":
    unittest.main()
