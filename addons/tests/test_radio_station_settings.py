"""Operator edits of one-line [station] values. No live station, cloud APIs or device audio."""

from pathlib import Path
import sys
import tempfile
import tomllib
import unittest

sys.path.insert(0, str(Path(__file__).resolve().parents[1] / "radio"))

from worker import RadioWorker
from air import AirEngine, LocalPlayback
from models import LiveConfig
from search import TrackSearcher
from station_settings import edit_settings, parse_changes, settings
from store import RadioStore
from voice import VoiceSynthesizer

SOURCE = """# station notes stay
[station]
name = "연습실"   # shown on the page
prefer_auto_sources = true # rank automatic sources first
song_cooldown_hours = 30
station_music = "on_failure"
unavailable_youtube_embeds = ["8AHCfZTRGiI"]

[participants]
hosts = ["radio.dj"]
"""


class EditSettingsTests(unittest.TestCase):
    def test_only_the_changed_lines_differ_and_their_comments_stay(self):
        updated = edit_settings(SOURCE.encode(), parse_changes([
            {"key": "prefer_auto_sources", "boolean": False}, {"key": "name", "text": "새 이름 # 아님"},
        ])).decode()
        before, after = SOURCE.splitlines(), updated.splitlines()
        self.assertEqual([(a, b) for a, b in zip(before, after) if a != b], [
            ('name = "연습실"   # shown on the page', 'name = "새 이름 # 아님"   # shown on the page'),
            ("prefer_auto_sources = true # rank automatic sources first",
             "prefer_auto_sources = false # rank automatic sources first"),
        ])
        self.assertEqual(len(before), len(after))

    def test_refuses_another_kind_an_unknown_key_a_list_and_a_value_the_station_rejects(self):
        for item, message in (
            ({"key": "prefer_auto_sources", "text": "false"}, "takes boolean values"),
            ({"key": "song_cooldown_hours", "boolean": True}, "takes integer values"),
            ({"key": "panel_start_seconds", "integer": 3}, "not a one-line"),
            ({"key": "unavailable_youtube_embeds", "text": "x"}, "not a one-line"),
            ({"key": "song_cooldown_hours", "integer": -1}, "song_cooldown_hours"),
            ({"key": "station_music", "text": "always"}, "station_music"),
            ({"key": "name", "text": "a\x7f"}, "cannot be written as TOML"),
        ):
            with self.subTest(item=item), self.assertRaisesRegex(ValueError, message):
                edit_settings(SOURCE.encode(), parse_changes([item]))

    def test_each_value_carries_exactly_one_field_of_its_kind(self):
        for items, message in (
            ([], "at least one"),
            ([{"key": "name"}], "exactly one"),
            ([{"key": "name", "text": "a", "boolean": True}], "exactly one"),
            ([{"key": "name", "text": "a"}, {"key": "name", "text": "b"}], "once"),
            ([{"key": "song_cooldown_hours", "integer": True}], "another type"),
            ([{"key": "song_cooldown_hours", "integer": 2**53}], "another type"),
        ):
            with self.subTest(items=items), self.assertRaisesRegex(ValueError, message):
                parse_changes(items)

    def test_only_values_the_save_can_rewrite_are_listed(self):
        dotted = 'station.name = "연습실"\nstation.prefer_auto_sources = true\n\n[participants]\nhosts = ["radio.dj"]\n'
        self.assertEqual(settings(dotted, tomllib.loads(dotted)), [])
        with self.assertRaisesRegex(ValueError, "own `key = value` line"):
            edit_settings(dotted.encode(), parse_changes([{"key": "prefer_auto_sources", "boolean": False}]))
        inline = SOURCE.replace('name = "연습실"   # shown on the page', 'name = """연습실"""')
        inline = inline.replace("song_cooldown_hours = 30", "song_cooldown_hours = 9007199254740992")
        self.assertEqual([row["key"] for row in settings(inline, tomllib.loads(inline))],
                         ["name", "prefer_auto_sources", "station_music"])


class StationSettingsToolTests(unittest.IsolatedAsyncioTestCase):
    def setUp(self):
        self.root = Path(self.enterContext(tempfile.TemporaryDirectory()))
        self.path = self.root / "station.toml"
        self.path.write_text(SOURCE)
        self.config = LiveConfig(self.root)
        self.store = RadioStore(self.root / "state")
        self.addCleanup(self.store.close)
        self.air = AirEngine(self.store, self.config, VoiceSynthesizer(self.store.audio_dir),
                             local_playback=LocalPlayback(enabled=False))
        self.addAsyncCleanup(self.air.shutdown)
        self.worker = RadioWorker(self.store, self.config, TrackSearcher(self.store, allow_youtube=False), self.air)

    async def invoke(self, action, *, expected="confirmed", **kwargs):
        result = await self.worker.call("lane_operator", {
            "tool": "radio_settings", "arguments": {"action": action, **kwargs},
        })
        data = result["structuredContent"]
        self.assertEqual(data["status"], expected, data.get("result", {}).get("message"))
        return data["result"]

    async def test_only_the_operator_reads_the_settings(self):
        self.assertNotIn("radio_settings", {t["name"] for t in self.worker.tools})
        refused = await self.worker.call("lane_call", {
            "caller": {"kind": "keeper", "name": "radio.dj"}, "tool": "radio_settings",
            "arguments": {"action": "status"},
        })
        self.assertEqual(refused["structuredContent"]["code"], "operator_only")
        status = await self.invoke("status")
        self.assertEqual(status["settings"], [
            {"key": "name", "kind": "text", "value": "연습실"},
            {"key": "prefer_auto_sources", "kind": "boolean", "value": True},
            {"key": "song_cooldown_hours", "kind": "integer", "value": 30},
            {"key": "station_music", "kind": "text", "value": "on_failure"},
        ])

    async def test_save_reaches_the_live_station_and_an_old_revision_is_refused(self):
        status = await self.invoke("status")
        self.assertTrue(self.config.station.prefer_auto_sources)
        saved = await self.invoke("save", revision=status["revision"], values=[{"key": "prefer_auto_sources", "boolean": False}])
        self.assertNotEqual(saved["revision"], status["revision"])
        self.assertFalse(self.config.station.prefer_auto_sources)
        self.assertEqual(self.path.stat().st_mode & 0o777, 0o600)
        self.assertIn("# station notes stay", self.path.read_text())
        written = self.path.read_bytes()
        refused = await self.invoke("save", expected="failed_before_effect", revision=status["revision"],
                                    values=[{"key": "song_cooldown_hours", "integer": 12}])
        self.assertIn("changed", refused["message"])
        self.assertEqual(self.path.read_bytes(), written)


if __name__ == "__main__":
    unittest.main()
