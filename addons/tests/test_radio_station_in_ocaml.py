"""The station settings and publication checks of masc-addon-worker.

Each case is a station.toml made from a seed. Compare acceptance, settings
identity and each channel's schedule around clock changes with the independent
Python reader.
"""

from __future__ import annotations

import asyncio
from collections.abc import Callable
from contextlib import closing
from dataclasses import dataclass
from datetime import datetime, timedelta
import hashlib
import json
from pathlib import Path
import random
import shlex
import shutil
import socket
import subprocess
import sys
import tempfile
import tomllib
import unittest
from unittest.mock import patch
from zoneinfo import ZoneInfo

sys.path.insert(0, str(Path(__file__).resolve().parent))
sys.path.insert(0, str(Path(__file__).resolve().parents[1] / "radio"))

from radio_fixture import seed_request  # noqa: E402
import test_radio_publication as publication  # noqa: E402
import models  # noqa: E402
from models import ChannelConfig, LiveConfig, MAX_CONFIG_BYTES, SlotFormat, StationConfig  # noqa: E402
from radio_station_reference import read as read_station  # noqa: E402
from store import RadioStore  # noqa: E402

PROGRAM = "masc-addon-worker"
STATIONS = 240
BROKEN = 400
ANSWER_SECONDS = 120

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


STATION_KNOBS = (
    ("handover_seconds", 240, 30, 900, 360),
    ("voice_lookahead_seconds", 20, 5, 120, 45),
    ("tts_http_timeout_seconds", 25, 5, 120, 60),
    ("dialogue_first_audio_timeout_seconds", 5, 1, 60, 12),
    ("ffmpeg_encode_timeout_seconds", 20, 5, 120, 55),
    ("local_tts_timeout_seconds", 45, 5, 900, 180),
    ("speech_retry_seconds", 30, 5, 600, 60),
)

# Hours that come twice or never, by half an hour, at midnight and for a day.
ZONES = ("Asia/Seoul", "UTC", "America/New_York", "Europe/Dublin", "Australia/Lord_Howe", "America/Havana",
         "Pacific/Chatham", "Pacific/Apia", "Africa/Casablanca", "Asia/Beirut", "America/St_Johns")
KEEPERS = ("sangsu", "Mina.K", "dj-one", "a", "night_owl", "rin", "Yuri", "tomas.v")
TRACKS = ("dQw4w9WgXcQ", "spotify:track:" + "a1B2" * 5 + "zZ", "apple:1440857781", "vault:" + "0a" * 32,
          "sc:" + "9f" * 16)
WORDS = ("늦은 밤의 노래", "Morning  coffee", " 재즈 ", "Cafe\u0301 au lait", "뉴스 & 날씨", 'say "hi"', "a\\b", "1988")


def toml(value: object) -> str:
    match value:
        case bool():
            return "true" if value else "false"
        case int() | float():
            return repr(value)
        case str():
            return '"' + "".join(f"\\u{ord(c):04x}" if ord(c) < 32 or ord(c) == 127 or c in '"\\' else c
                                 for c in value) + '"'
        case list():
            return "[" + ", ".join(toml(item) for item in value) + "]"
        case dict():
            return "{" + ", ".join(f"{toml(key)} = {toml(item)}" for key, item in value.items()) + "}"
        case _:
            raise AssertionError(f"no TOML for {value!r}")


def document(station: dict[str, object]) -> str:
    return "".join(f"{key} = {toml(value)}\n" for key, value in station.items())


def some(rng: random.Random, values: tuple[str, ...], most: int) -> list[str]:
    return rng.sample(values, rng.randint(0, min(most, len(values))))


def shows(rng: random.Random, hosts: tuple[str, ...], newsroom: list[str]) -> list[object]:
    marks = sorted(rng.sample(range(25), 2 * rng.randint(0, 6)))
    rows: list[object] = []
    for index, (start, end) in enumerate(zip(marks[::2], marks[1::2])):
        row: dict[str, object] = {"start_hour": start, "end_hour": end, "title": rng.choice(WORDS)}
        if rng.random() < 0.3:
            row["index"] = 100 + index
        for key in ("concept", "topic", "audience", "aim", "direction", "sound", "lens", "credit"):
            if rng.random() < 0.3:
                row[key] = rng.choice((*WORDS, ""))
        if rng.random() < 0.25:
            row["format"] = "reading"
        else:
            if rng.random() < 0.7:
                row["host"] = rng.choice((*hosts, "")) if hosts else ""
            if rng.random() < 0.5:
                row["panelists"] = some(rng, KEEPERS, 3)
            if rng.random() < 0.2:
                row["review_music_breaks"] = rng.random() < 0.5
            if rng.random() < 0.2:
                row["review_panel_sources"] = rng.random() < 0.5
            if newsroom and rng.random() < 0.2:
                row["music_editor"] = rng.choice(newsroom)
        rows.append(row)
    rng.shuffle(rows)
    return rows


def numbers(rng: random.Random) -> dict[str, object]:
    limits = {"pre_break_seconds": (15, 200), "max_pre_break_seconds": (200, 600), "break_reminder_seconds": (0, 300),
              "standby_failover_seconds": (0, 600), "standby_offer_timeout_seconds": (30, 600),
              "idle_spot_delay_seconds": (2, 120), "notice_repeat_seconds": (0, 3600),
              "timed_window_seconds": (60, 500), "timed_rest_seconds": (0, 86400), "request_hold_seconds": (1, 3600),
              "reading_after_silence_seconds": (60, 3600), "handover_seconds": (30, 900),
              "voice_lookahead_seconds": (5, 120), "tts_http_timeout_seconds": (5, 120),
              "dialogue_first_audio_timeout_seconds": (1, 60), "ffmpeg_encode_timeout_seconds": (5, 120),
              "local_tts_timeout_seconds": (5, 900), "speech_retry_seconds": (5, 600),
              "panel_ask_timeout_seconds": (30, 900), "panel_buffer_seconds": (1, 900), "panel_idle_seconds": (0, 900),
              "panel_followup_seconds": (0, 900), "panel_review_seconds": (0, 900),
              "panel_pickup_hold_seconds": (1, 3600), "max_consecutive_spots": (0, 20), "song_cooldown_hours": (0, 99),
              "fallback_excerpt_cooldown_hours": (0, 99), "same_recording_seconds": (0, 10)}
    return {key: rng.randint(*span) for key, span in limits.items() if rng.random() < 0.3}


def flags(rng: random.Random) -> dict[str, object]:
    keys = ("buffer_panel_after_song", "review_repeated_questions", "recover_unread_reviews", "explicit_panel_turns",
            "review_prepared_replies", "require_station_music_choice", "auto_dj_enabled", "one_song_ahead",
            "trust_cf_headers", "allow_open_hosting", "one_play_per_day", "repeat_break_music", "prefer_auto_sources",
            "listener_promos_for_originals")
    return {key: rng.random() < 0.5 for key in keys if rng.random() < 0.3}


def speech(rng: random.Random) -> dict[str, object]:
    models: list[object] = [rng.choice(("runtime", {"model": "runtime"})),
                            rng.choice(("eleven_flash_v2_5", {"model": "eleven_flash_v2_5", "voice": "warm"})),
                            {"model": "studio-box", "voice": "low"}, "supertonic"]
    rng.shuffle(models)
    plan: dict[str, object] = {"models": models}
    if rng.random() < 0.5:
        plan["supertonic_voice"] = "F1"
    if rng.random() < 0.5:
        plan["backchannel_models"] = ["eleven_v4_turbo"]
    if rng.random() < 0.5:
        plan["direction"] = "천천히,\n낮은 목소리로  말한다"
    if rng.random() < 0.3:
        plan["dialect"] = "서울말"
    return plan


def station(rng: random.Random) -> dict[str, object]:
    """A station.toml that both sides should take, unless two channels share a host."""
    newsroom = some(rng, KEEPERS, 3)
    settings: dict[str, object] = {"timezone": rng.choice(ZONES), **numbers(rng), **flags(rng)}
    for key, values in (("name", WORDS), ("motto", (*WORDS, "")), ("device_name", WORDS), ("country", ("kr", "JP")),
                        ("language", ("ko", "en")), ("default_host", (*KEEPERS, "")),
                        ("outlet", ("https://example.org/a?b=1", "")), ("script_delivery", ("scripted", "ad_lib"))):
        if rng.random() < 0.4:
            settings[key] = rng.choice(values)
    if rng.random() < 0.3:
        settings["station_music"] = rng.choice((True, False, "on_failure"))
    if rng.random() < 0.3:
        settings["timed_minutes"] = rng.sample((0, 15, 30, 45), rng.randint(0, 4))
    if rng.random() < 0.3:
        settings["decide_timeout_seconds"] = rng.choice((0.05, 0.1, 0.2, 0.125))
    if rng.random() < 0.3:
        settings.update(listener_report_seconds=rng.randint(60, 600), listener_tab_limit=rng.randint(1, 10000))
    if rng.random() < 0.3:
        settings["listener_promos"] = [rng.choice("0123456789abcdef") * 64 for _ in range(3)]
    if rng.random() < 0.3:
        settings["unavailable_youtube_embeds"] = ["zzzzzzzzzzz", "dQw4w9WgXcQ", "zzzzzzzzzzz"]
    if "panel_buffer_seconds" in settings and rng.random() < 0.5:
        settings["panel_start_seconds"] = rng.randint(1, 900)
    participants: dict[str, object] = {
        "hosts": some(rng, KEEPERS, 4), "panelists": some(rng, KEEPERS, 4), "standby_hosts": some(rng, KEEPERS, 2),
        "newsroom": newsroom, "credits": {name: rng.choice(WORDS) for name in some(rng, KEEPERS, 3)}}
    if newsroom:
        participants["calendar_editor"] = rng.choice(newsroom)
        participants["news_editor"] = rng.choice(newsroom)
    whole: dict[str, object] = {"station": settings, "participants": participants}
    if rng.random() < 0.4:
        whole["local_voices"] = {"studio-box": {"voices": {"low": "낮은 목소리"}, "timeout_seconds": 60}}
        participants["speech"] = {name: speech(rng) for name in some(rng, KEEPERS, 2)}
    if rng.random() < 0.3:
        local = "local:" + "7c" * 32
        whole["recordings"] = [{"tracks": list(TRACKS[:2])},
                               {"tracks": [local, *TRACKS[2:]], "local_sha256": {local: "1d" * 32}}]
    if rng.random() < 0.2:
        whole["shows"] = shows(rng, KEEPERS, newsroom)
        return whole
    channels: list[object] = []
    # Each channel has presenters of its own, so most stations load.
    for index in range(rng.randint(1, 3)):
        own = KEEPERS[index * 2:index * 2 + 2] if rng.random() < 0.9 else KEEPERS
        entry: dict[str, object] = {"id": f"ch-{index}", "name": rng.choice(WORDS), "shows": shows(rng, own, newsroom)}
        if rng.random() < 0.5:
            entry["default_host"] = own[0]
        if rng.random() < 0.3:
            entry["enabled"] = rng.random() < 0.5
        if rng.random() < 0.3:
            entry["frequency"] = "91.9"
        if newsroom and rng.random() < 0.3:
            entry["brief_editor"] = rng.choice(newsroom)
        channels.append(entry)
    whole["channels"] = channels
    return whole


WRONG = ("x" * 700, -1, 10**9, 0.5, True, ["no such"], {"no": "such"}, "https://example.org", "a..b", "Two\nlines",
         "\u200b", "010-1234-5678", "[x]", "Ends in a dot.", 24, 1)


def broken(rng: random.Random) -> dict[str, object]:
    """A station with one value replaced, one key added or one key taken away."""
    whole = station(rng)
    places: list[tuple[Callable[[object], None], Callable[[], object]]] = []

    def visit(value: object) -> None:
        if isinstance(value, dict):
            for key in value:
                places.append((lambda new, at=value, key=key: at.__setitem__(key, new),
                               lambda at=value, key=key: at.pop(key)))
                visit(value[key])
            places.append((lambda new, at=value: at.__setitem__("no_such_key", new), lambda: None))
        elif isinstance(value, list):
            for index, item in enumerate(value):
                places.append((lambda new, at=value, index=index: at.__setitem__(index, new),
                               lambda at=value, index=index: at.append(at[index])))
                visit(item)

    visit(whole)
    put, take = rng.choice(places)
    if rng.random() < 0.2:
        take()
    else:
        put(rng.choice(WRONG))
    return whole


def instants(rng: random.Random, zone: str) -> list[int]:
    """Random seconds, and seconds around the days on which this zone's clocks change."""
    tz = ZoneInfo(zone)
    found = [rng.randrange(1_262_304_000, 2_524_608_000) for _ in range(6)]
    # In 2011 Apia skipped a whole day.
    for year in (2011, 2026):
        start = datetime(year, 1, 1, tzinfo=ZoneInfo("UTC"))
        hours = [start + timedelta(hours=hour) for hour in range(0, 24 * 366, 6)]
        for before, after in zip(hours, hours[1:]):
            if before.astimezone(tz).utcoffset() != after.astimezone(tz).utcoffset():
                low = int(before.timestamp())
                found += [low + rng.randrange(-3 * 3600, 12 * 3600) for _ in range(4)]
    return found


def on_air(config: StationConfig, channel: ChannelConfig, now: int) -> dict[str, object]:
    tz = config.tz()
    show, start, end = channel.current_show(now, tz)
    earlier = channel.previous_show(start, tz)
    following = channel.next_show(now, tz, {})
    today = channel.day_schedule(now, tz, {})
    return {"channel": channel.id, "title": show.title if show else None, "start": start, "end": end,
            "host": channel.active_host(now, tz), "panel": list(config.panel_roster(channel, now)),
            "previous": {"title": earlier[0].title, "start": earlier[1]} if earlier else None,
            "next": {key: following[key] for key in ("title", "start", "end")} if following else None,
            "today": [{key: row[key] for key in ("title", "start", "end")} for row in today]}


@dataclass(frozen=True, slots=True)
class Case:
    path: Path
    config: StationConfig | None
    refusal: str


@unittest.skipUnless(shutil.which(PROGRAM), f"{PROGRAM} is not installed")
class StationInOcaml(unittest.TestCase):
    def setUp(self) -> None:
        folder = tempfile.TemporaryDirectory()
        self.addCleanup(folder.cleanup)
        self.folder = Path(folder.name).resolve()

    def case(self, name: str, text: str) -> Case:
        path = self.folder / name
        path.write_text(text, encoding="utf-8")
        path.chmod(0o600)
        try:
            return Case(path, read_station(path), "")
        except ValueError as error:
            return Case(path, None, str(error))

    def ask(self, cases: list[Case], at: list[int]) -> list[dict[str, object]]:
        command = [PROGRAM, "radio-settings", *(word for second in at for word in ("--at", str(second))),
                   *(str(case.path) for case in cases)]
        done = subprocess.run(command, capture_output=True, text=True, timeout=ANSWER_SECONDS, check=False)
        self.assertEqual(done.returncode, int(any(case.config is None for case in cases)), done.stderr)
        return [json.loads(line) for line in done.stdout.splitlines()]

    def test_the_package_reads_only_the_supplied_document_with_its_exact_byte_limit(self):
        def read(data):
            response = subprocess.run([PROGRAM, "radio-settings", "--read"], input=data,
                                      capture_output=True, timeout=10, check=True, cwd=self.folder)
            return json.loads(response.stdout)

        self.assertEqual(json.loads(subprocess.check_output([PROGRAM, "radio-settings", "--protocol"],
                                                           cwd=self.folder, timeout=10)), {"radio_settings": 1})
        source = TIMETABLE.encode().ljust(MAX_CONFIG_BYTES, b" ")
        path = self.folder / "station.toml"
        path.write_text(SOURCE)
        found = read(source)
        self.assertEqual(found.keys(), {"settings", "revision"})
        expected = self.case("timetable.toml", TIMETABLE).config
        self.assertIsNotNone(expected)
        self.assertEqual(found["revision"], expected.revision)
        self.assertEqual(StationConfig.from_toml(source), expected)
        for invalid in (source + b" ", b"\xff", b"[station", b"[station]\nname=4"):
            with self.subTest(size=len(invalid)):
                self.assertEqual(read(invalid).keys(), {"refused"})
                with self.assertRaises(ValueError):
                    StationConfig.from_toml(invalid)
        self.assertEqual(path.read_text(), SOURCE)

    def test_only_identical_documents_reuse_the_reader_and_never_mutable_station_state(self):
        path = self.folder / "station.toml"
        path.write_text(SOURCE + "# this station checks repeated reads\n")
        with patch("models.run_fed", wraps=models.run_fed) as read:
            current = LiveConfig(self.folder)
            before = current.station
            before.credits["visitor"] = "Not in this file"
            self.assertNotIn("visitor", StationConfig.load(path).credits)
            self.assertEqual(read.call_count, 1)
            path.write_bytes(b"[broken")
            for _ in range(3):
                self.assertEqual(current.station.revision, before.revision)
                self.assertTrue(current.last_error)
            self.assertEqual(read.call_count, 2)
            path.write_text(TIMETABLE)
            self.assertEqual(current.station, read_station(path))
            self.assertIsNone(current.last_error)
            self.assertEqual(read.call_count, 3)
            path.chmod(0o666)
            with self.assertRaises(ValueError):
                StationConfig.load(path)
            self.assertEqual(read.call_count, 3)

    def test_the_reader_must_return_the_revision_of_the_exact_settings(self):
        raw = SOURCE.encode()
        frame = json.loads(subprocess.check_output([PROGRAM, "radio-settings", "--read"], input=raw, timeout=10))
        expected = frame["revision"]
        frame["settings"]["allow_open_hosting"] = not frame["settings"]["allow_open_hosting"]
        for i, reply in enumerate((json.dumps(frame).encode(), b'{"settings":{},"revision":""}',
                                   b'{"settings":{},"settings":{},"revision":""}', b"not a reply")):
            source = raw + b"\n# case %d" % i
            with self.subTest(i=i):
                with patch("models.run_fed", return_value=subprocess.CompletedProcess([], 0, reply)):
                    with self.assertRaises(ValueError):
                        StationConfig.from_toml(source)
                self.assertEqual(StationConfig.from_toml(source).revision, expected)

    def test_the_same_stations_have_the_same_identity_and_programmes(self) -> None:
        rng = random.Random(62_000)
        taken = readings = 0
        for zone in ZONES:
            at = instants(rng, zone)
            cases = []
            for index in range(STATIONS // len(ZONES)):
                whole = station(rng)
                whole["station"]["timezone"] = zone  # type: ignore[index]
                cases.append(self.case(f"{zone.replace('/', '-')}-{index}.toml", document(whole)))
            for case, answer in zip(cases, self.ask(cases, at), strict=True):
                with self.subTest(case=case.path.name, refusal=case.refusal):
                    if case.config is None:
                        self.assertIn("refused", answer, case.path.read_text())
                        continue
                    taken += 1
                    readings += any(show.format is SlotFormat.READING
                                    for channel in case.config.channels for show in channel.shows)
                    self.assertEqual(answer.get("revision"), case.config.revision,
                                     (answer, case.path.read_text()))
                    # Check the entire value the on-air worker reconstructs,
                    # including voices, defaults, credits and recordings.
                    self.assertEqual(StationConfig._from_settings(answer["settings"], answer["revision"]), case.config)
                    for second, spoken in zip(at, answer["instants"], strict=True):  # type: ignore[arg-type]
                        for channel, said in zip(case.config.channels, spoken["channels"], strict=True):
                            if said["previous"]:
                                del said["previous"]["end"]
                            self.assertEqual(said, on_air(case.config, channel, second), (zone, second))
        # The comparison means something only while most stations load.
        self.assertGreater(taken, STATIONS // 2)
        self.assertGreater(readings, STATIONS // 10)

    def test_the_same_mistakes_are_refused(self) -> None:
        rng = random.Random(62_001)
        cases = [self.case(f"{index}.toml", document(broken(rng))) for index in range(BROKEN)]
        refused = 0
        for case, answer in zip(cases, self.ask(cases, []), strict=True):
            with self.subTest(case=case.path.name, refusal=case.refusal):
                if case.config is None:
                    refused += 1
                    self.assertIn("refused", answer, case.path.read_text())
                else:
                    self.assertEqual(answer.get("revision"), case.config.revision, (answer, case.path.read_text()))
        self.assertGreater(refused, BROKEN // 4)


JACK = "addon:radio/radio.out.exact:script_verdict"
JUDGE = "walk:listen.in.run"
PRIVATE = "private-station-instructions"


def judge_patch(*cables: tuple[str, str], enabled: bool = True, keeper: str = "reader",
                instructions: str = PRIVATE, gate: str | None = None, memory: str = "none") -> str:
    text = f"""[patch]
name = "Story desk"
description = ""
operator_authority = true
enabled = {toml(enabled)}
[[walks]]
id = "listen"
keeper = {toml(keeper)}
instructions = {toml(instructions)}
memory = {toml(memory)}
tools = []
[[walks]]
id = "backup"
keeper = "second-reader"
instructions = "Review the story."
tools = []
"""
    if gate is not None:
        text += f"""[[utilities]]
id = "door"
kind = "gate"
gate = {toml(gate)}
[[utilities]]
id = "choose"
kind = "switch"
branches = ["take=any"]
"""
    for number, (source, target) in enumerate(cables):
        text += f"""[[cables]]
id = "line-{number}"
from = {toml(source)}
to = {toml(target)}
wake = "now"
when = "any"
exclude_actor = false
"""
    return text


@unittest.skipUnless(shutil.which(PROGRAM), f"{PROGRAM} is not installed")
class RadioRoutes(unittest.TestCase):
    def setUp(self) -> None:
        folder = tempfile.TemporaryDirectory()
        self.addCleanup(folder.cleanup)
        self.root = Path(folder.name).resolve()
        self.patches = self.root / "patches"
        self.patches.mkdir()
        self.runtime = self.root / "runtime.toml"

    def routes(self, installation: str = "radio", *, replace: bool = False,
               refused: bool = False) -> list[dict[str, str]]:
        command = [PROGRAM, "radio-patchbay", "--routes", "--config-root", str(self.root),
                   "--installation", installation]
        if replace:
            command.append("--replace-station-patch")
        result = subprocess.run(command, text=True, capture_output=True, timeout=ANSWER_SECONDS, check=False)
        self.assertNotIn(PRIVATE, result.stdout + result.stderr)
        if refused:
            self.assertEqual(result.returncode, 1)
            self.assertFalse(result.stdout)
            self.assertTrue(result.stderr.strip())
            return []
        self.assertEqual(result.returncode, 0, result.stderr)
        routes = json.loads(result.stdout)
        self.assertIsInstance(routes, list)
        judges = []
        for route in routes:
            self.assertEqual(set(route), {"patch", "inputs", "walks", "digest"})
            self.assertTrue(route["inputs"])
            for walk in route["walks"]:
                self.assertEqual(set(walk), {"walk", "keeper"})
                judges.append({"patch": route["patch"], "digest": route["digest"], **walk})
            digest = bytes.fromhex(route["digest"])
            self.assertEqual(len(digest), 32)
            self.assertEqual(digest.hex(), route["digest"])
        return judges

    def test_only_the_connected_walk_gets_the_script_and_the_publication_binds_its_instructions(self) -> None:
        patch = self.patches / "evening.toml"
        self.assertEqual(self.routes(), [])
        original = judge_patch((JACK, JUDGE))
        patch.write_text(original)
        first, = self.routes()
        self.assertEqual((first["patch"], first["walk"], first["keeper"]), ("evening", "listen", "reader"))
        patch.write_text("# desk notes\n" + original)
        self.assertEqual(self.routes(), [first])
        patch.write_text(judge_patch((JACK, JUDGE), instructions=PRIVATE + " changed"))
        revised, = self.routes()
        self.assertNotEqual(first["digest"], revised["digest"])
        patch.write_text(judge_patch((JACK, "walk:backup.in.run")))
        rewired, = self.routes()
        self.assertEqual((rewired["walk"], rewired["keeper"]), ("backup", "second-reader"))
        self.assertNotEqual(first["digest"], rewired["digest"])
        patch.write_text(judge_patch((JACK, JUDGE), keeper="new-reader"))
        changed, = self.routes()
        self.assertEqual(changed["keeper"], "new-reader")
        self.assertNotEqual(first["digest"], changed["digest"])

    def test_exact_owner_and_jack_are_required_even_when_another_cable_or_walk_exists(self) -> None:
        patch = self.patches / "evening.toml"
        for source, target in (
            ("addon:other/radio.out.exact:script_verdict", JUDGE),
            ("addon:radio/other.out.exact:script_verdict", JUDGE),
            ("addon:radio/radio.out.script_verdict", JUDGE), (JACK + "_old", JUDGE),
            ("addon:radio/radio.out.script_review", JUDGE), (JACK, "keeper:reader.in.inbox"),
        ):
            with self.subTest(source=source, target=target):
                patch.write_text(judge_patch((source, target)))
                self.assertEqual(self.routes(), [])
        patch.write_text(judge_patch((JACK, JUDGE), enabled=False))
        self.assertEqual(self.routes(), [])
        patch.write_text(judge_patch((JACK, JUDGE), memory="digest"))
        self.assertEqual(self.routes(), [])
        patch.write_text(judge_patch(("addon:radio-fm/radio-fm.out.exact:script_verdict", JUDGE)))
        self.assertEqual(self.routes(), [])
        self.assertEqual([r["keeper"] for r in self.routes("radio-fm")], ["reader"])
        self.routes("../radio", refused=True)

    def test_static_gate_and_switch_routes_are_checked_without_running_a_keeper(self) -> None:
        patch = self.patches / "gate.toml"
        cables = [(JACK, "utility:door.in.trigger"), ("utility:door.out.fire", "utility:choose.in.trigger"),
                  ("utility:choose.out.branch:take", JUDGE)]
        for gate in ("true", "goal_phase:no-such-goal=completed"):
            with self.subTest(gate=gate):
                patch.write_text(judge_patch(*cables, gate=gate))
                self.assertEqual([r["walk"] for r in self.routes()], ["listen"])
        patch.write_text(judge_patch(*cables, gate="false"))
        self.assertEqual(self.routes(), [])

    def test_replacement_omits_only_the_station_patch_and_never_changes_files(self) -> None:
        station = self.patches / "radio.toml"
        station.write_text(judge_patch((JACK, JUDGE)))
        self.assertEqual(self.routes(replace=True), [])
        (self.patches / "radio-desk.toml").write_text(judge_patch((JACK, JUDGE), (JACK, "walk:backup.in.run")))
        before = self.routes()
        self.assertEqual([(r["patch"], r["walk"]) for r in before],
                         [("radio", "listen"), ("radio-desk", "backup"), ("radio-desk", "listen")])
        self.assertEqual(self.routes(replace=True), before[1:])
        self.assertEqual(self.routes(), before)
        self.assertEqual(before[1]["digest"], before[2]["digest"])

    def test_a_runtime_lane_wins_even_when_disabled_or_written_inline(self) -> None:
        (self.patches / "desk.toml").write_text(judge_patch((JACK, JUDGE)))
        for source in (
            '[runtime.addon_exact_lanes.radio.script_verdict]\nenabled = false',
            '[runtime.addon_exact_lanes."radio"."script_verdict"]',
            'runtime = {addon_exact_lanes = {radio = {script_verdict = {enabled = true}}}}',
            'runtime.addon_exact_lanes.radio.script_verdict.enabled = false',
        ):
            self.runtime.write_text(source + "\n")
            self.routes(refused=True)
        self.runtime.write_text(
            '# [runtime.addon_exact_lanes.radio.script_verdict]\n'
            '[runtime.addon_exact_lanes.radio.script_verdict_old]\nenabled = false\n'
            '[runtime.addon_exact_lanes.other.script_verdict]\nenabled = false\n')
        self.assertEqual([r["keeper"] for r in self.routes()], ["reader"])
        self.routes("other", refused=True)

    def test_read_failures_stop_the_check_and_quarantined_documents_do_not_route(self) -> None:
        keeper = self.patches / "valid.toml"
        keeper.write_text(judge_patch((JACK, JUDGE)))
        broken = self.patches / "broken.toml"
        broken.write_text(judge_patch((JACK, "walk:no-such-walk.in.run")))
        self.assertEqual([r["patch"] for r in self.routes()], ["valid"])
        broken.write_text(f'[patch]\nname = "{PRIVATE}')
        self.assertEqual([r["patch"] for r in self.routes()], ["valid"])
        for invalid in (f'[runtime\nkey = "{PRIVATE}"', f'runtime = "{PRIVATE}"'):
            self.runtime.write_text(invalid)
            self.routes(refused=True)
        self.runtime.write_bytes(b"# \xff\n")
        self.routes(refused=True)
        self.runtime.unlink()
        self.runtime.mkdir()
        self.routes(refused=True)
        self.runtime.rmdir()
        self.patches.rename(self.root / "disabled")
        self.patches.write_text(PRIVATE)
        self.routes(refused=True)


class PublishedController(unittest.IsolatedAsyncioTestCase):
    """The process MASC starts owns a control connection only."""

    async def spawn(self, cwd, command, *, env=None):
        child = await asyncio.create_subprocess_exec(
            *command, cwd=cwd, env=env, stdin=asyncio.subprocess.PIPE, stdout=asyncio.subprocess.PIPE,
            stderr=asyncio.subprocess.PIPE,
        )

        async def stop():
            if child.returncode is None:
                try:
                    child.terminate()
                except ProcessLookupError:
                    pass
            try:
                await asyncio.wait_for(child.communicate(), 10)
            except TimeoutError:
                child.kill()
                await child.communicate()
                raise

        self.addAsyncCleanup(stop)
        return child

    async def test_a_published_controller_can_rejoin_but_cannot_start_or_replace_a_clock(self):
        station = publication.publisher(self)
        address = station.base / "방송.sock"
        # As with a macOS framework launcher, argv[0] inside the interpreter
        # differs from the path selected at publication.
        launcher = station.base / "station python"
        launcher.write_text(f'#!/bin/sh\nexec {shlex.quote(sys.executable)} "$@"\n')
        launcher.chmod(0o700)
        result = station.install("--station-socket", str(address), "--python", str(launcher), "--no-youtube")
        path = Path(result["manifest_path"])
        package = path.parent
        manifest = tomllib.loads(path.read_text())
        owner = json.dumps(['["configuration","radio"]', "radio"], separators=(",", ":")).encode()
        folder = station.workspace / "lane-addons/native-state" / hashlib.sha256(b"native:" + owner).hexdigest()
        state = folder / "state"
        state.mkdir(parents=True, mode=0o700)
        folder.chmod(0o700)
        (folder / "owner").write_bytes(owner)
        (folder / "owner").chmod(0o600)
        limit = manifest["resources"]["max_reply_bytes"]

        async def controller(size=limit):
            values = {"{state_dir}": str(state), "{max_reply_bytes}": str(size)}
            command = [values.get(arg, arg) for arg in manifest["command"]]
            return await self.spawn(package, command, env={**station.env, "PATH": ""})

        async def refused(process):
            output, _ = await asyncio.wait_for(process.communicate(b"not a request\n"), 10)
            self.assertNotEqual(process.returncode, 0)
            self.assertEqual(output, b"")

        address.write_bytes(b"keep this file")
        await refused(await controller())
        self.assertEqual(address.read_bytes(), b"keep this file")
        self.assertEqual(list(state.iterdir()), [])
        address.unlink()
        with socket.socket(socket.AF_UNIX) as stale:
            stale.bind(str(address))
        address.chmod(0o600)
        first = await controller()
        first.stdin.write(b'{"jsonrpc":"2.0","id":11,"method":"initialize","params":{}}\n')
        await first.stdin.drain()
        service = await self.spawn(package, [sys.executable, "-B", "station_service.py", "--state-dir", str(state)],
                                   env=station.env)
        service.stdin.close()
        response = await asyncio.wait_for(first.stdout.readline(), 15)
        if not response:
            if service.returncode is not None:
                self.fail((await service.stderr.read()).decode()[-1200:])
            self.fail((await first.stderr.read()).decode()[-1200:])
        self.assertEqual(json.loads(response)["result"]["serverInfo"]["name"], "radio")
        await refused(await controller())
        ping = b'{"jsonrpc":"2.0","id":12,"method":"ping","params":{}}\n'
        output, error = await asyncio.wait_for(first.communicate(ping), 10)
        self.assertEqual(first.returncode, 0, error)
        self.assertEqual(json.loads(output)["id"], 12)
        await refused(await controller(limit + 1))
        second = await controller()
        output, error = await asyncio.wait_for(second.communicate(ping), 10)
        self.assertEqual(second.returncode, 0, error)
        self.assertEqual(json.loads(output)["result"], {})
        self.assertIsNone(service.returncode)
        self.assertTrue((state / "radio.sqlite3").is_file())

    async def test_controller_waits_only_before_connect_and_preserves_both_byte_streams(self):
        temporary = tempfile.TemporaryDirectory()
        self.addCleanup(temporary.cleanup)
        root = Path(temporary.name).resolve()
        address = root / "run" / "desk.sock"
        state = root / "state"
        command = [PROGRAM, "radio-controller", "--state-dir", str(state),
                   "--max-reply-bytes", "524288", "--station-socket", str(address)]
        invocation = ["/unused", "-B", "worker.py", *command[2:], "--published-service"]
        (root / "radio-service.toml").write_text(document({"command": invocation}))
        config = root / "station-link.toml"
        config.write_text("handshake_seconds = 0.25\nconnect_retry_seconds = 0.01\n")
        loop = asyncio.get_running_loop()
        before = loop.time()
        absent = await self.spawn(root, command)
        output, error = await asyncio.wait_for(absent.communicate(b"early"), 5)
        self.assertNotEqual(absent.returncode, 0, error)
        self.assertEqual(output, b"")
        self.assertFalse(state.exists())
        self.assertFalse(address.parent.exists())
        self.assertGreaterEqual(loop.time() - before, tomllib.loads(config.read_text())["handshake_seconds"])

        # Drive the socket directly. Do not let the fixture consume or
        # echo a single byte of stdio before a complete greeting.
        address.parent.mkdir(mode=0o700)
        server = socket.socket(socket.AF_UNIX)
        self.addCleanup(server.close)
        server.setblocking(False)
        server.bind(str(address))
        address.chmod(0o600)
        server.listen()
        async def receive():
            peer, _ = await loop.sock_accept(server)
            reader, writer = await asyncio.open_unix_connection(sock=peer)
            self.addCleanup(writer.close)
            hello = await reader.readline()
            self.assertTrue(hello)
            return reader, writer, hello

        async with asyncio.timeout(20):
            silent = await self.spawn(root, command)
            _, writer, _ = await receive()
            self.assertNotEqual(await silent.wait(), 0)
            writer.close()
            config.write_text("handshake_seconds = 5.0\nconnect_retry_seconds = 0.05\n")
            refused = await self.spawn(root, command)
            refused.stdin.write(b"private\n")
            reader, writer, hello = await receive()
            writer.write(bytes([hello[0] ^ 1]) + hello[1:])
            await writer.drain()
            self.assertNotEqual(await asyncio.wait_for(refused.wait(), 3), 0)
            self.assertEqual(await reader.read(), b"")
            writer.close()

            process = await self.spawn(root, command)
            reader, writer, hello = await receive()
            request = "다음".encode() * 40000
            reply = bytes(range(256)) * 8192
            writer.write(hello[:3])
            await writer.drain()
            writer.write(hello[3:] + reply)
            # Hold stdout full. Input must still make progress.
            async def send():
                process.stdin.write(request)
                await process.stdin.drain()
                process.stdin.close()

            _, received = await asyncio.gather(send(), reader.read())
            self.assertEqual(received, request)
            writer.write(b"tail")
            writer.close()
            self.assertEqual(await process.stdout.read(), reply + b"tail")
            self.assertEqual(await process.wait(), 0)
            self.assertFalse(state.exists())

            # An authenticated connection cannot be retried even if its
            # request stream breaks before the station sends a reply.
            broken = await self.spawn(root, command)
            reader, writer, hello = await receive()
            writer.get_extra_info("socket").shutdown(socket.SHUT_RD)
            writer.write(hello)
            await writer.drain()
            broken.stdin.write(b"pending\n")
            self.assertNotEqual(await asyncio.wait_for(broken.wait(), 3), 0)
            writer.close()


class PublishedReview(unittest.TestCase):
    """Publish in a private checkout and speak MCP to that immutable package."""
    git = publication.PublishTests.git
    install = publication.PublishTests.install
    refusal = publication.PublishTests.refusal
    upgrade = publication.PublishTests.upgrade
    release = publication.PublishTests.release
    current_source_stamp = publication.PublishTests.current_source_stamp

    def setUp(self):
        publication.PublishTests.setUp(self)
        self.companion = shutil.which(PROGRAM)
        self.assertIsNotNone(self.companion)
        self.command[self.command.index("--patchbay-worker") + 1] = self.companion
        self.patch.parent.mkdir(parents=True, mode=0o700)
        self.judge = self.patch.with_name("evening.toml")
        station = self.base / "station"
        station.mkdir(mode=0o700)
        settings = station / "station.toml"
        settings.write_text("""
[station]
script_delivery = "scripted"
timezone = "UTC"
[participants]
hosts = ["host-a"]
[[channels]]
id = "main"
name = "Main"
default_host = "host-a"
""", encoding="utf-8")
        settings.chmod(0o600)
        self.settings = settings
        self.state = self.base / "state"
        self.flags = ["--data-dir", str(station), "--no-youtube", "--presenter-review", "script_verdict"]

    def session(self, calls):
        """Start the worker selected by the current declaration and close its controller on EOF."""
        declaration = tomllib.loads(self.declaration.read_text())
        installed = Path(declaration["manifest_path"])
        record = json.loads(installed.with_name("source.json").read_text())
        self.assertEqual(record["commit"], self.git("rev-parse", "HEAD"))
        manifest = tomllib.loads(installed.read_text())
        values = {"{state_dir}": str(self.state), "{max_reply_bytes}": str(manifest["resources"]["max_reply_bytes"])}
        command = [values.get(arg, arg) for arg in manifest["command"]]
        self.assertEqual(command.count("--presenter-review"), 1)
        self.assertEqual(command[command.index("--presenter-review") + 1], "script_verdict")
        commands = "".join(json.dumps({"jsonrpc": "2.0", "id": index, "method": "tools/call",
                                       "params": {"name": name, "arguments": arguments}}) + "\n"
                           for index, (name, arguments) in enumerate(calls))
        # Never announce a ready delivery host. The worker can answer reads
        # and private questions without sending a single invitation.
        self.assertNotIn("lane_tool_effects", [name for name, _ in calls])
        env = {**self.env, "PYTHONPATH": "", "MASC_RADIO_SOURCE": self.current_source_stamp()}
        run = subprocess.run(command, cwd=installed.parent, env=env, capture_output=True, text=True,
                             input=commands, timeout=ANSWER_SECONDS)
        self.assertEqual(run.returncode, 0, run.stderr)
        replies = [json.loads(line) for line in run.stdout.splitlines()]
        self.assertEqual([reply["id"] for reply in replies], list(range(len(calls))))
        return [reply["result"] for reply in replies]

    def test_restarted_worker_uses_the_published_panel_and_keeps_the_listener_request(self):
        owner = json.dumps(['["configuration","radio"]', "radio"], separators=(",", ":")).encode()
        native = self.workspace / "lane-addons/native-state" / hashlib.sha256(b"native:" + owner).hexdigest()
        native.mkdir(parents=True, mode=0o700)
        (native / "owner").write_bytes(owner)
        (native / "owner").chmod(0o600)
        self.state = native / "state"
        with closing(RadioStore(self.state)) as store:
            request = seed_request(store, listener_name="Listener", query_text="Evening news", note="After work")
            database = store.db_path

        def closed_database():
            # Only compare files across publisher calls, never across a running clock.
            self.assertEqual((native / "owner").read_bytes(), owner)
            self.assertTrue(database.is_file())
            return {file.name: (file.stat().st_ino, hashlib.sha256(file.read_bytes()).digest())
                    for file in (database, Path(f"{database}-wal"), Path(f"{database}-journal")) if file.exists()}

        def read_panel(available, preparable):
            def ask(tool, **fields):
                return "lane_call", {"tool": tool, "caller": {"kind": "keeper", "name": "host-a"},
                                     "arguments": {"channel": "main", **fields}}

            replies = self.session([("lane_observe", {"binding": {"sources": []}, "sources": []}),
                                    ask("radio_status", discussion=True), ask("radio_requests")])
            for reply in replies:
                self.assertFalse(reply["isError"], reply)
            observation, status, inbox = [reply["structuredContent"] for reply in replies]
            reading, = observation["rows"]
            self.assertEqual(reading["fields"]["radio_version"], "same")
            channel = status["channel"]
            self.assertCountEqual([p["handle"] for p in channel["available_panelists"]], available)
            self.assertCountEqual([p["handle"] for p in channel["preparable_panelists"]], preparable)
            pending, = inbox["requests"]
            self.assertEqual(pending["request_id"], request["id"])
            for key in ("channel", "listener_name", "query_text", "note", "status", "created_at"):
                self.assertEqual(pending[key], request[key], key)

        self.judge.write_text(judge_patch((JACK, JUDGE)))
        station = tomllib.loads(self.settings.read_text())
        station["station"]["auto_dj_enabled"] = False
        first = ["guest-b"]
        both = [*first, "guest-c"]
        station["participants"]["panelists"] = first
        self.settings.write_text(document(station))
        options = [*self.flags, "--steer", "--prepare-panel"]
        seed = closed_database()
        initial = self.install(*options)
        self.assertEqual(initial["presenter_review"], "script_verdict")
        self.assertTrue(initial["presenter_routes"])
        self.assertEqual(closed_database(), seed)
        read_panel(first, first)

        # A roster change alone makes the guest visible. The old package
        # still has no private output for preparing that guest's answer.
        station["participants"]["panelists"] = both
        self.settings.write_text(document(station))
        read_panel(both, first)
        before = closed_database()
        self.release("Publish the additional guest")
        add = [*options, "--connect-guest", "guest-c"]
        previous, patch_before = self.declaration.read_bytes(), self.patch.read_bytes()
        preview = self.install(*add, "--dry-run")
        self.assertEqual(closed_database(), before)
        self.assertEqual((self.declaration.read_bytes(), self.patch.read_bytes()), (previous, patch_before))
        with self.patch.open("a") as patch:
            patch.write('\n[[cables]]\nid = "extra"\nfrom = "addon:radio/radio.out.script-host-a"\n'
                        'to = "keeper:reader.in.inbox"\nwake = "steer"\nwhen = "any"\nexclude_actor = false\n')
        edited = self.patch.read_bytes()
        self.install(*add, "--publish", preview["publish_id"], refused=True)
        self.assertEqual((self.declaration.read_bytes(), self.patch.read_bytes()), (previous, edited))
        self.assertEqual(closed_database(), before)

        self.upgrade()
        self.assertEqual(closed_database(), before)
        active = tomllib.loads(self.declaration.read_text())
        self.assertNotEqual(active["manifest_path"], initial["manifest_path"])
        grant = {"kind": "radio_panel", "guest": "guest-c"}
        self.assertCountEqual([w["output_id"] for w in active["webhooks"] if w.get("fork") == grant],
                              ["panel-guest-c", "return-guest-c"])
        wires = tomllib.loads(self.patch.read_text())["cables"]
        policy = Path(active["manifest_path"]).with_name("patchbay.toml")
        wake = tomllib.loads(policy.read_text())["wake"]
        added = [{"id": f"{role}-guest-c", "from": f"addon:radio/radio.out.{role}-guest-c",
                  "to": "keeper:guest-c.in.inbox", "wake": wake[role], "when": "any", "exclude_actor": False}
                 for role in ("panel", "return")]
        self.assertCountEqual(wires, tomllib.loads(edited.decode())["cables"] + added)
        read_panel(both, both)
        with closing(RadioStore(self.state)) as store:
            self.assertEqual(store.get_listener_request(request["id"]), request)

    def test_an_additional_recipient_without_a_walk_invalidates_publication(self):
        extra = self.patch.with_name("additional.toml")
        inbox = "keeper:reader.in.inbox"
        extra.write_text(judge_patch((JACK, inbox)))
        self.install(*self.flags, "--dry-run", refused=True)
        extra.unlink()
        self.judge.write_text(judge_patch((JACK, JUDGE)))
        old = self.install(*self.flags, "--dry-run")
        extra.write_text(judge_patch((JACK, inbox)))
        self.install(*self.flags, "--publish", old["publish_id"], refused=True)
        self.assertFalse(self.declaration.exists())
        next_plan = self.install(*self.flags, "--dry-run")
        recipients = {r["patch"]: r for r in next_plan["presenter_routes"]}
        self.assertEqual(recipients["additional"]["inputs"], [inbox])
        self.assertEqual(recipients["additional"]["walks"], [])
        self.assertNotEqual(next_plan["publish_id"], old["publish_id"])
        extra.write_text(judge_patch((JACK, "keeper:someone-else.in.inbox")))
        self.install(*self.flags, "--publish", next_plan["publish_id"], refused=True)
        self.assertFalse(self.declaration.exists())

    def test_publish_id_covers_the_walk_and_the_worker_uses_the_selected_output(self):
        self.install(*self.flags, "--dry-run", refused=True)
        self.judge.write_text(judge_patch((JACK, JUDGE)))
        old = self.install(*self.flags, "--dry-run")
        self.assertEqual(old["presenter_routes"][0]["walks"], [{"walk": "listen", "keeper": "reader"}])
        self.judge.write_text(judge_patch((JACK, "walk:backup.in.run")))
        self.install(*self.flags, "--publish", old["publish_id"], refused=True)
        self.assertFalse(self.declaration.exists())
        preview = self.install(*self.flags, "--dry-run")
        self.assertNotEqual(preview["publish_id"], old["publish_id"])
        self.assertEqual(preview["presenter_routes"][0]["walks"], [{"walk": "backup", "keeper": "second-reader"}])
        receipt = self.install(*self.flags, "--publish", preview["publish_id"])
        self.assertEqual(receipt["presenter_routes"], preview["presenter_routes"])
        installed = Path(receipt["manifest_path"])
        manifest = tomllib.loads(installed.read_text(encoding="utf-8"))
        self.assertEqual(manifest["world"]["exact_outputs"]["script_verdict"]["route"], "patch")
        before = self.judge.read_bytes(), self.patch.read_bytes()
        self.upgrade()
        self.assertEqual((self.judge.read_bytes(), self.patch.read_bytes()), before)
        script = "오늘은 오래된 극장의 마지막 상영을 이야기합니다."
        tools = [
            ("lane_host_requests", {}),
            ("lane_host_result", {"request_id": "script-1-1", "result": {"status": "invalid_output"}}),
            ("lane_call", {"tool": "radio_speak", "caller": {"kind": "keeper", "name": "host-a"},
                           "arguments": {"text": script, "consent": True, "channel": "main"}}),
            ("lane_host_requests", {}),
        ]
        empty, unknown, draft, page = self.session(tools)
        for reply in (empty, unknown, draft, page):
            self.assertFalse(reply["isError"], reply)
        self.assertEqual(empty["structuredContent"], {"requests": []})
        self.assertEqual(unknown["structuredContent"], {"accepted": False})
        first = draft["structuredContent"]
        self.assertIsNone(first["delivery"])
        question, = page["structuredContent"]["requests"]
        self.assertEqual(question["request_id"], f"{first['script_id']}-1-1")
        self.assertEqual(question["output"], "script_verdict")
        self.assertEqual(json.loads(question["messages"][0]["text"])["draft"]["copy"]["text"], script)
        # Restart from the package alone and deliver a synthetic walk result
        # twice. There is no provider, broadcast or speech service in this test.
        listener, = receipt["presenter_routes"]
        judge, = listener["walks"]
        answer = {"status": "answered", "patch_walk": {"patch_id": listener["patch"], "walk_id": judge["walk"]},
                  "output": {"verdict": "revise", "note": "극장 이름을 알려주세요.", "sources": [], "excerpt": ""}}
        settle = ("lane_host_result", {"request_id": question["request_id"], "result": answer})
        detail = ("lane_call", {"caller": {"kind": "keeper", "name": "host-a"}, "tool": "radio_scripts",
                                "arguments": {"script_id": first["script_id"]}})
        relisted, one, repeat, final, read = self.session([("lane_host_requests", {}), settle, settle,
                                                          ("lane_host_requests", {}), detail])
        for reply in (relisted, one, repeat, final, read):
            self.assertFalse(reply["isError"], reply)
        self.assertEqual(relisted["structuredContent"]["requests"], [question])
        self.assertEqual([r["structuredContent"]["accepted"] for r in (one, repeat)], [True, True])
        self.assertEqual(final["structuredContent"]["requests"], [])
        saved = read["structuredContent"]
        self.assertEqual((saved["state"], saved["judgment"]["outcome"]), ("changes_requested", "revise"))
        self.assertEqual(saved["judgment"]["request_id"], question["request_id"])
        self.assertEqual(saved["history"][0]["feedback"], answer["output"]["note"])
        self.assertIsNone(saved["voice_segment_id"])


if __name__ == "__main__":
    unittest.main()
