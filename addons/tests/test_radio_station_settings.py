"""Operator edits of station.toml: one-line [station] values and programmes.
No live station, cloud APIs or device audio."""

from pathlib import Path
import subprocess
import sys
import tempfile
import tomllib
import unittest
from unittest.mock import AsyncMock, MagicMock, patch

sys.path.insert(0, str(Path(__file__).resolve().parents[1] / "radio"))

from worker import RadioWorker
from air import AirEngine, LocalPlayback
from models import LiveConfig, SegmentKind, StationConfig
from search import TrackSearcher
from station_programmes import Addition, Change, Edit, Removal, edit_programmes
from station_settings import edit_settings, parse_changes, settings
from store import RadioStore
import voice
from voice import DialogueModel, DialogueVoices, VoiceSynthesizer
import voice_buffer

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

TIMETABLE = SOURCE + """panelists = ["ann", "ben"]
credits = { ann = "앤" }

[[channels]]
id = "main"
name = "메인"
default_host = "radio.dj"

  # the morning
  [[channels.shows]]
  start_hour = 8
  end_hour = 10
  title = "아침 대담" # as on the page
  concept = "둘이 따져 묻는 풍자 대담"
  panelists = [
    "ann", # first
    "ben",
  ] # both

  # a book
  [[channels.shows]]
  start_hour = 14
  end_hour = 16
  title = "낭독"
  format = "reading"

[[channels]]
id = "cinema"
name = "영화"

  [[channels.shows]]
  start_hour = 8
  end_hour = 9
  title = "첫 상영"
  host = "ben"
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
            ([{"key": "song_cooldown_hours", "integer": 2**53}], "safe integer range"),
            ([{"key": "song_cooldown_hours", "integer": -(2**53)}], "safe integer range"),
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


class EditTimetableTests(unittest.TestCase):
    def edit(self, *edits: Edit, source: str = TIMETABLE) -> str:
        return edit_programmes(source.encode(), edits).decode()

    def test_one_programme_changes_and_every_other_line_stays(self):
        values = {"concept": "기사로 따져 보는 대담", "panelists": ["ben"], "aim": "출처까지 짚는다"}
        updated = self.edit(Change("main", 8, values))
        document = tomllib.loads(TIMETABLE)
        document["channels"][0]["shows"][0].update(values)
        self.assertEqual(tomllib.loads(updated), document)
        before, after = TIMETABLE.splitlines(), updated.splitlines()
        self.assertEqual([line for line in before if line not in after], [
            '  concept = "둘이 따져 묻는 풍자 대담"', "  panelists = [", '    "ann", # first', '    "ben",', "  ] # both"])
        self.assertEqual([line for line in after if line not in before], [
            '  concept = "기사로 따져 보는 대담"', '  # first', '  panelists = ["ben"] # both', '  aim = "출처까지 짚는다"'])

    def test_the_same_hour_of_another_channel_is_another_programme(self):
        document = tomllib.loads(self.edit(Change("cinema", 8, {"title": "둘째 상영", "sound": "영화음악"})))
        self.assertEqual(document["channels"][0], tomllib.loads(TIMETABLE)["channels"][0])
        self.assertEqual(document["channels"][1]["shows"], [
            {"start_hour": 8, "end_hour": 9, "title": "둘째 상영", "host": "ben", "sound": "영화음악"}])

    def test_programmes_change_places_in_one_edit(self):
        updated = self.edit(Change("main", 8, {"start_hour": 14, "end_hour": 16}),
                            Change("main", 14, {"start_hour": 8, "end_hour": 10}))
        shows = tomllib.loads(updated)["channels"][0]["shows"]
        self.assertEqual([(show["title"], show["start_hour"], show["end_hour"]) for show in shows],
                         [("아침 대담", 14, 16), ("낭독", 8, 10)])

    def test_a_programme_leaves_and_another_takes_its_hours(self):
        updated = self.edit(Removal("main", 8), Addition("main", {
            "start_hour": 8, "end_hour": 11, "title": "새 아침", "panelists": [], "host": "", "aim": "짧게"}))
        document = tomllib.loads(updated)
        self.assertEqual(document["channels"][0]["shows"], [
            {"index": 1, "start_hour": 14, "end_hour": 16, "title": "낭독", "format": "reading"},
            {"index": 2, "start_hour": 8, "end_hour": 11, "title": "새 아침", "aim": "짧게"}])
        self.assertEqual(document["channels"][1], tomllib.loads(TIMETABLE)["channels"][1])
        # What is written above a programme can be about more than that programme.
        self.assertEqual([line for line in updated.splitlines() if line.strip().startswith("#")],
                         ["# station notes stay", "  # the morning", "  # a book"])

    def test_a_guest_cannot_be_booked_for_another_programme_by_its_number(self):
        source = TIMETABLE.replace("  start_hour = 14", "  index = 0\n  start_hour = 14").replace(
            "  start_hour = 8\n  end_hour = 10", "  index = 2\n  start_hour = 8\n  end_hour = 10")
        updated = self.edit(*(Addition("main", {"start_hour": hour, "end_hour": hour + 1, "title": "밤"})
                              for hour in (20, 21)), source=source)
        self.assertEqual([show["index"] for show in tomllib.loads(updated)["channels"][0]["shows"]], [2, 0, 1, 3])

    def test_removing_a_show_does_not_move_a_booking_or_invalidate_its_script(self):
        original = TIMETABLE.replace(
            "  # a book", '  [[channels.shows]]\n  start_hour = 10\n  end_hour = 12\n  title = "정오"\n\n  # a book'
        ).replace("  start_hour = 14", "  index = 0\n  start_hour = 14").replace(
            "  start_hour = 8\n  end_hour = 10", "  index = 3\n  start_hour = 8\n  end_hour = 10")
        def live(source):
            return StationConfig._parse_station_doc(tomllib.loads(source)).channel("main").shows
        before = live(original)
        after = live(self.edit(Removal("main", 8), Addition("main", {
            "start_hour": 8, "end_hour": 9, "title": "대체"}), source=original))
        self.assertEqual({s.index: s for s in before if s.start_hour != 8},
                         {s.index: s for s in after if s.start_hour != 8})
        self.assertEqual(next(s.index for s in after if s.start_hour == 8), 2)

    def test_a_channel_loses_its_last_programme_and_gets_a_first_one(self):
        emptied = self.edit(Removal("cinema", 8))
        self.assertNotIn("shows", tomllib.loads(emptied)["channels"][1])
        filled = self.edit(Addition("cinema", {"start_hour": 0, "end_hour": 24, "title": "종일"}), source=emptied)
        self.assertEqual(tomllib.loads(filled)["channels"][1]["shows"], [
            {"index": 0, "start_hour": 0, "end_hour": 24, "title": "종일"}])

    def test_a_station_of_one_channel_keeps_its_programmes_in_shows(self):
        source = SOURCE + '[[shows]]\nstart_hour = 0\nend_hour = 1\ntitle = "밤"'
        updated = self.edit(Change("main", 0, {"concept": "조용히"}),
                            Addition("main", {"start_hour": 1, "end_hour": 2, "title": "새벽"}), source=source)
        self.assertEqual(tomllib.loads(updated)["shows"], [
            {"start_hour": 0, "end_hour": 1, "title": "밤", "concept": "조용히"},
            {"index": 1, "start_hour": 1, "end_hour": 2, "title": "새벽"}])
        first = self.edit(Addition("main", {"start_hour": 1, "end_hour": 2, "title": "새벽"}), source=SOURCE)
        self.assertEqual(tomllib.loads(first)["shows"], [
            {"index": 0, "start_hour": 1, "end_hour": 2, "title": "새벽"}])

    def test_refuses_what_the_station_would_not_load_or_the_editor_cannot_place(self):
        channel = SOURCE + '[[channels]]\nid = "main"\nname = "메인"\n'
        inline = channel + 'shows = [{ start_hour = 0, end_hour = 1, title = "밤" }]\n'
        night = {"start_hour": 20, "end_hour": 21, "title": "밤"}
        for source, edit in (
            (TIMETABLE, Change("main", 9, {"title": "없는 시각"})), (TIMETABLE, Change("night", 8, {"title": "없는 채널"})),
            (TIMETABLE, Change("main", 8, {"title": ""})), (TIMETABLE, Change("main", 8, {"concept": "x" * 161})),
            (TIMETABLE, Change("main", 8, {"host": "ben"})), (TIMETABLE, Change("main", 8, {"panelists": ["bad name"]})),
            (TIMETABLE, Change("main", 14, {"host": "ann"})), (TIMETABLE, Change("main", 8, {"end_hour": 15})),
            (TIMETABLE, Change("main", 8, {"end_hour": 8})), (TIMETABLE, Removal("main", 9)),
            (TIMETABLE, Addition("main", night | {"start_hour": 15})), (TIMETABLE, Addition("main", night | {"title": ""})),
            (TIMETABLE, Addition("night", night)), (inline, Change("main", 0, {"title": "새 제목"})),
            (inline, Removal("main", 0)), (inline, Addition("main", night)),
            (channel + "shows = []\n", Addition("main", night)),
        ):
            with self.subTest(edit=edit), self.assertRaises(ValueError):
                self.edit(edit, source=source)


class StationSettingsToolTests(unittest.IsolatedAsyncioTestCase):
    def setUp(self):
        self.root = Path(self.enterContext(tempfile.TemporaryDirectory()))
        self.path = self.root / "station.toml"
        self.path.write_text(SOURCE)
        self.store = RadioStore(self.root / "state")
        self.config = LiveConfig(self.root, dynamic_provider=self.store.list_dynamic_channels,
                                 schedule_provider=self.store.list_channel_slots)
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

    async def test_live_conflicts_leave_the_station_file_and_editor_usable(self):
        self.path.write_text(TIMETABLE)
        self.store.upsert_dynamic_channel(channel_id="extra", name="임시", host="guest.dj", start_hour=8, end_hour=10)
        self.store.replace_channel_slots("cinema", [
            {"start_hour": 14, "end_hour": 16, "title": "영화", "host": "radio.dj"}])
        page = await self.invoke("programmes")
        for edit in [
            {"channel": "main", "start_hour": 8, "values": [{"key": "host", "text": "guest.dj"}]},
            {"channel": "main", "start_hour": 14, "remove": True},
        ]:
            with self.subTest(edit=edit):
                refused = await self.invoke("save_programmes", expected="failed_before_effect",
                                            revision=page["revision"], programmes=[edit])
                self.assertIn("simultaneously", refused["message"])
                self.assertEqual(self.path.read_text(), TIMETABLE)
                self.assertIsNone(self.config.last_error)
                self.assertEqual(await self.invoke("programmes"), page)
        saved = await self.invoke("save_programmes", revision=page["revision"], programmes=[
            {"channel": "main", "start_hour": 8, "values": [{"key": "title", "text": "새 아침"}]}])
        self.assertEqual(saved["channels"][0]["programmes"][0]["title"], "새 아침")

    async def test_a_saved_programme_is_on_the_live_timetable(self):
        self.path.write_text(TIMETABLE)
        page = await self.invoke("programmes")
        self.assertEqual(page["people"], [
            {"name": "ann", "credit": "앤", "host": False, "panel": True},
            {"name": "ben", "credit": "ben", "host": True, "panel": True},
            {"name": "radio.dj", "credit": "radio.dj", "host": True, "panel": False}])
        morning = page["channels"][0]["programmes"][0]
        self.assertEqual((morning["start_hour"], morning["host"], morning["panelists"]), (8, "", ["ann", "ben"]))
        asked = [{"channel": "main", "start_hour": 8, "values": [
                     {"key": "title", "text": "새 아침"}, {"key": "panelists", "names": ["ann"]},
                     {"key": "end_hour", "hour": 9}]},
                 {"channel": "main", "start_hour": 14, "remove": True},
                 {"channel": "cinema", "values": [
                     {"key": "start_hour", "hour": 20}, {"key": "end_hour", "hour": 24}, {"key": "title", "text": "심야"}]}]
        saved = await self.invoke("save_programmes", revision=page["revision"], programmes=asked)
        self.assertEqual(saved["channels"][0]["programmes"], [
            {**morning, "title": "새 아침", "panelists": ["ann"], "end_hour": 9}])
        show, = self.config.station.channel("main").shows
        self.assertEqual((show.title, show.panelists, show.end_hour), ("새 아침", ("ann",), 9))
        self.assertEqual([show.title for show in self.config.station.channel("cinema").shows], ["첫 상영", "심야"])
        written = self.path.read_bytes()
        stale = await self.invoke("save_programmes", expected="failed_before_effect", revision=page["revision"],
                                  programmes=asked)
        self.assertIn("changed", stale["message"])
        here, title = {"channel": "main", "start_hour": 8}, [{"key": "title", "text": "a"}]
        for programmes in ([], [here], [{"channel": "main"}], [{**here, "values": []}], [{**here, "remove": False}],
                           [{**here, "values": title, "remove": True}], [{**here, "values": title * 2}],
                           [{**here, "values": title}, {**here, "remove": True}], [{"channel": "main", "remove": True}],
                           *([{**here, "values": [value]}] for value in (
                               {"key": "start_hour", "text": "9"}, {"key": "end_hour", "hour": True},
                               {"key": "panelists", "text": "ann"}, {"key": "title", "names": ["ann"]},
                               {"key": "format", "text": "reading"}))):
            with self.subTest(programmes=programmes):
                await self.invoke("save_programmes", expected="failed_before_effect", revision=saved["revision"],
                                  programmes=programmes)
        self.assertEqual(self.path.read_bytes(), written)


STATION_KNOBS = (
    ("handover_seconds", 240, 30, 900, 360),
    ("voice_lookahead_seconds", 20, 5, 120, 45),
    ("tts_http_timeout_seconds", 25, 5, 120, 60),
    ("dialogue_first_audio_timeout_seconds", 5, 1, 60, 12),
    ("ffmpeg_encode_timeout_seconds", 20, 5, 120, 55),
    ("local_tts_timeout_seconds", 45, 5, 900, 180),
    ("speech_retry_seconds", 30, 5, 600, 60),
)


class StationOperationalKnobsTests(unittest.IsolatedAsyncioTestCase):
    def test_defaults_and_revision_compatibility_when_omitted_or_equal_default(self):
        base = StationConfig._parse_station_doc({"station": {"name": "연습실"}})
        explicit_defaults = StationConfig._parse_station_doc({
            "station": {"name": "연습실", **{key: default for key, default, *_ in STATION_KNOBS}},
        })
        for key, default, *_ in STATION_KNOBS:
            self.assertEqual(getattr(base, key), default)
            self.assertEqual(getattr(explicit_defaults, key), default)
        self.assertEqual(base.revision, explicit_defaults.revision)
        # Dynamic/schedule overlay paths share _revision_fields() and keep the same identity.
        self.assertEqual(base._revision_fields(), explicit_defaults._revision_fields())
        for key, default, *_ in STATION_KNOBS:
            self.assertNotIn(key, base._revision_fields())

    def test_explicit_overrides_and_out_of_range_rejection(self):
        base = StationConfig._parse_station_doc({"station": {"name": "연습실"}})
        for key, default, minimum, maximum, override in STATION_KNOBS:
            with self.subTest(key=key):
                for value in (minimum, maximum, override):
                    parsed = StationConfig._parse_station_doc({"station": {"name": "연습실", key: value}})
                    self.assertEqual(getattr(parsed, key), value)
                    if value != default:
                        self.assertNotEqual(parsed.revision, base.revision)
                for bad in (minimum - 1, maximum + 1, True, float(override)):
                    with self.assertRaisesRegex(ValueError, key):
                        StationConfig._parse_station_doc({"station": {"name": "연습실", key: bad}})

    def test_edit_settings_round_trips_all_new_integer_knobs(self):
        lines = ["[station]", 'name = "연습실"']
        for key, default, *_ in STATION_KNOBS:
            lines.append(f"{key} = {default} # tuned")
        raw = ("\n".join(lines) + "\n").encode("utf-8")
        listed = {row["key"]: row for row in settings(raw.decode("utf-8"), tomllib.loads(raw.decode("utf-8")))}
        for key, default, *_ in STATION_KNOBS:
            self.assertEqual(listed[key], {"key": key, "kind": "integer", "value": default})
        changes = parse_changes([{"key": key, "integer": override} for key, *_, override in STATION_KNOBS])
        updated = edit_settings(raw, changes)
        parsed = StationConfig._parse_station_doc(tomllib.loads(updated.decode("utf-8")))
        for key, *_, override in STATION_KNOBS:
            self.assertEqual(getattr(parsed, key), override)
            self.assertIn(f"{key} = {override} # tuned", updated.decode("utf-8"))
        for key, _, minimum, _, _ in STATION_KNOBS:
            with self.subTest(key=key), self.assertRaisesRegex(ValueError, key):
                edit_settings(raw, parse_changes([{"key": key, "integer": minimum - 1}]))

    async def test_voice_synthesizer_and_dialogue_voices_forward_live_station_timeouts(self):
        with tempfile.TemporaryDirectory() as tmp:
            root = Path(tmp)
            station_path = root / "station.toml"
            station_path.write_text(
                "[station]\n"
                'name = "연습실"\n'
                "tts_http_timeout_seconds = 60\n"
                "dialogue_first_audio_timeout_seconds = 12\n"
                "ffmpeg_encode_timeout_seconds = 55\n"
                "local_tts_timeout_seconds = 180\n",
                encoding="utf-8",
            )
            station_path.chmod(0o600)
            voices_path = root / "voices.json"
            voices_path.write_text('{"guest": "guestVoice01"}\n', encoding="utf-8")
            voices_path.chmod(0o600)
            config = LiveConfig(root)

            # REST ElevenLabs receives tts_http_timeout_seconds; Flash receives dialogue_first_audio_timeout_seconds.
            mp3 = (b"\xff\xfb\x90\xc0" + bytes(413)) * 3
            rest_synth = VoiceSynthesizer(root / "audio", voices_path=voices_path, config=config)
            rest_synth.ffmpeg = rest_synth.ffprobe = None
            flash_voices = DialogueVoices(config, DialogueModel.FLASH, audio_dir=root / "audio-flash",
                                          voices_path=voices_path)
            def fake_resp():
                resp = MagicMock()
                resp.status = 200
                resp.headers = {}
                resp.read.return_value = mp3
                resp.__enter__.return_value = resp
                return resp

            with (
                patch.object(VoiceSynthesizer, "_elevenlabs_key", return_value="fixture"),
                patch("voice.urllib.request.urlopen", side_effect=[fake_resp(), fake_resp()]) as urlopen,
            ):
                await rest_synth.synthesize("guest", "안녕하세요.", key="rest")
                await flash_voices.synthesize("guest", "안녕하세요.", key="flash")
            self.assertEqual([call.kwargs["timeout"] for call in urlopen.call_args_list], [60.0, 12.0])

            # Turbo forwards both tts_http_timeout_seconds and dialogue_first_audio_timeout_seconds.
            turbo_voices = DialogueVoices(config, DialogueModel.TURBO, audio_dir=root / "audio-turbo",
                                          voices_path=voices_path)
            with (
                patch.object(VoiceSynthesizer, "_elevenlabs_key", return_value="fixture"),
                patch("voice._turbo_dialogue", new=AsyncMock(return_value=mp3)) as turbo,
                patch.object(VoiceSynthesizer, "_master_audio_bytes", return_value=mp3),
            ):
                await turbo_voices.synthesize("guest", "안녕하세요.", key="turbo")
            self.assertEqual(turbo.await_args.kwargs, {"http_timeout": 60.0, "first_audio_timeout": 12.0})

            # Supertonic forwards local_tts_timeout_seconds and ffmpeg_encode_timeout_seconds, and honors hot-reload.
            audio_st = root / "audio-st"
            audio_st.mkdir()
            st_synth = VoiceSynthesizer(
                audio_st, dialogue_model=DialogueModel.SUPERTONIC, voice_python="/bin/true",
                voice_model_dir=root, ffmpeg="ffmpeg", config=config,
            )
            st_synth.ffprobe = None

            def fake_run(cmd, **_kwargs):
                if cmd[0] == "ffmpeg":
                    Path(cmd[-1]).write_bytes(b"ID3")
                return subprocess.CompletedProcess(cmd, 0, b"RIFF", b"")

            with patch.object(voice.subprocess, "run", side_effect=fake_run) as run:
                await st_synth.synthesize("guest", "첫 줄입니다.", key="st1")
                station_path.write_text(
                    "[station]\n"
                    'name = "연습실"\n'
                    "local_tts_timeout_seconds = 240\n"
                    "ffmpeg_encode_timeout_seconds = 75\n",
                    encoding="utf-8",
                )
                station_path.chmod(0o600)
                await st_synth.synthesize("guest", "둘째 줄입니다.", key="st2")
            self.assertEqual([call.kwargs["timeout"] for call in run.call_args_list], [180.0, 55.0, 240.0, 75.0])

    def test_air_and_voice_buffer_honor_handover_and_lookahead_knobs(self):
        with tempfile.TemporaryDirectory() as tmp:
            root = Path(tmp)
            station_path = root / "station.toml"
            station_path.write_text(
                "[station]\n"
                'name = "연습실"\n'
                "timezone = \"UTC\"\n"
                "handover_seconds = 420\n"
                "voice_lookahead_seconds = 45\n"
                "[[shows]]\n"
                "start_hour = 0\n"
                "end_hour = 1\n"
                'title = "첫 방송"\n'
                'host = "host-a"\n'
                "[[shows]]\n"
                "start_hour = 1\n"
                "end_hour = 2\n"
                'title = "둘째 방송"\n'
                'host = "host-b"\n',
                encoding="utf-8",
            )
            station_path.chmod(0o600)
            config = LiveConfig(root)
            store = RadioStore(root / "state")
            self.addCleanup(store.close)
            now = [3600.0 - 300.0]  # 300s left: inside 420s handover, outside default 240s.
            air = AirEngine(store, config, VoiceSynthesizer(store.audio_dir, config=config),
                            local_playback=LocalPlayback(enabled=False), clock=lambda: now[0])
            ch = config.station.channel("main")
            incoming = air._incoming_shift(ch, now[0])
            self.assertIsNotNone(incoming)
            self.assertEqual(incoming["host"], "host-b")

            # VoiceBuffer._next uses station.voice_lookahead_seconds (45s > default 20s).
            buf = voice_buffer.VoiceBuffer(air)
            cur = store.enqueue_segment(
                channel="main", kind=SegmentKind.TRACK, programme_key="p", duration=60.0,
                speaker="host-a", speaker_name="A", text="", title="Song", audio_file=None, now=now[0],
            )
            store.start_segment(cur["id"], now[0])
            queued = store.enqueue_segment(
                channel="main", kind=SegmentKind.VOICE, programme_key="p", duration=10.0,
                speaker="host-a", speaker_name="A", text="Hi", title="", audio_file="next.mp3", now=now[0],
            )
            now[0] += 25.0  # 35s left: inside 45s lookahead, outside default 20s.
            with patch.object(voice_buffer, "AESGCM", object()):
                self.assertEqual(buf._next("main"), (queued["id"], "next.mp3"))

    def test_runtime_tts_local_mastering_timeout_does_not_cooldown_runtime(self):
        with tempfile.TemporaryDirectory() as tmp:
            root = Path(tmp)
            mp3 = (b"\xff\xfb\x90\xc0" + bytes(413)) * 3
            synth = VoiceSynthesizer(
                root / "audio",
                dialogue_model=DialogueModel.RUNTIME,
                runtime_tts=True,
                base_path=root,
            )
            self.assertEqual(synth._runtime_cooldown_until, 0.0)
            timeout_exc = subprocess.TimeoutExpired(cmd=["ffmpeg"], timeout=55)
            with (
                patch.object(VoiceSynthesizer, "_resolve_runtime_tts_bin", return_value="/bin/true"),
                patch.object(
                    voice.subprocess,
                    "run",
                    return_value=subprocess.CompletedProcess(["/bin/true"], 0, mp3, b""),
                ),
                patch.object(VoiceSynthesizer, "_master_audio_bytes", side_effect=timeout_exc),
            ):
                ok = synth._synth_runtime_tts_sync(
                    "guest", "안녕하세요.", root / "audio" / "out.mp3", encode_timeout_seconds=55
                )
            self.assertFalse(ok)
            self.assertEqual(synth._runtime_cooldown_until, 0.0)


if __name__ == "__main__":
    unittest.main()
