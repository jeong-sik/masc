"""A reading programme has no host (RFC #59600 PR 2).

The station reads a book in a slot marked `format = "reading"`. No Keeper
hosts it, so the slot takes no shift, no standby relief and no listener
request, and the schedule credits the station.
"""

from __future__ import annotations

from datetime import datetime
import json
import os
from pathlib import Path
import shutil
import sqlite3
import subprocess
import sys
import tempfile
import unittest
from zoneinfo import ZoneInfo

REPO_ROOT = Path(__file__).resolve().parents[2]
ADDONS_DIR = REPO_ROOT / "addons"
RADIO_DIR = ADDONS_DIR / "radio"
for p in (str(RADIO_DIR), str(ADDONS_DIR)):
    if p not in sys.path:
        sys.path.insert(0, p)

from radio_fixture import seed_request
from air import AirEngine
from models import LiveConfig, ShiftStatus, ShowSlot, SignalKind, SlotFormat, StationConfig
from search import TrackSearcher
from station_breaks import Rotation, StationBreaks, StationClip
from store import RadioStore
import voice_buffer
from radio_tools import TOOL_SPECS
from worker import RadioWorker

try:
    from aiohttp.test_utils import TestClient, TestServer
    from web import build_app
    HAS_AIOHTTP = True
except ModuleNotFoundError:
    HAS_AIOHTTP = False


KST = ZoneInfo("Asia/Seoul")
NIGHT = "2026-12-14"
STATION_NAME = "Night Station"
NIGHT_SLOT = """
[[channels.shows]]
index = 0
start_hour = 0
end_hour = 2
title = "Books at Night"
"""
HOSTED_DAY = """
[[channels.shows]]
index = 1
start_hour = 18
end_hour = 20
title = "Evening Talk"
host = "host-a"
"""
LOUNGE = """
[[channels]]
id = "lounge"
name = "Lounge"
frequency = "FM 99.1"
default_host = "host-b"

[[channels.shows]]
index = 0
start_hour = 18
end_hour = 20
title = "Lounge Hour"
host = "host-b"
"""


def station_toml(night_format: str | None) -> str:
    """`night_format=None` leaves the 00-02 slot hosted by the channel's default host."""
    night = NIGHT_SLOT + (f'format = "{night_format}"\n' if night_format else "")
    return f"""
[station]
name = "{STATION_NAME}"
timezone = "Asia/Seoul"
language = "ko"
standby_failover_seconds = 90
auto_dj_enabled = false

[participants]
hosts = ["host-a", "host-b"]
standby_hosts = ["relief-e"]

[[channels]]
id = "main"
name = "Main FM"
frequency = "FM 91.9"
default_host = "host-a"
{night}{HOSTED_DAY}{LOUNGE}"""


def kst(day: int, hour: int, minute: int = 0) -> float:
    return datetime(2026, 12, day, hour, minute, tzinfo=KST).timestamp()


class FakeClock:
    def __init__(self, ts: float):
        self.now = float(ts)

    def __call__(self) -> float:
        return self.now


class FakeVoice:
    ffmpeg = None

    def __init__(self, audio_dir: Path):
        self.audio_dir = audio_dir

    async def synthesize(self, speaker: str, text: str, *, key: str, language: str = "ko"):
        name = f"voice_{abs(hash(key)) % 100000:05d}.mp3"
        (self.audio_dir / name).write_bytes(b"ID3" + b"\x00" * 512)
        return name, 8.0

    async def synthesize_spot(self, voice: str, text: str, *, key: str, language: str = "ko",
                              kind: str = "promo", mood: str = "bright"):
        return await self.synthesize(voice, text, key=key, language=language)


class Station:
    def __init__(self, test: unittest.TestCase, night_format: str | None, now: float):
        tmp = tempfile.TemporaryDirectory()
        test.addCleanup(tmp.cleanup)
        root = Path(tmp.name)
        self.data_dir = root / "data"
        self.data_dir.mkdir(mode=0o700)
        self.state_dir = root / "state"
        self.state_dir.mkdir(mode=0o700)
        self.write(night_format)
        self.clock = FakeClock(now)
        self.store = RadioStore(self.state_dir)
        test.addCleanup(self.store.close)
        self.config = LiveConfig(
            self.data_dir,
            dynamic_provider=self.store.list_dynamic_channels,
            schedule_provider=self.store.list_channel_slots,
        )
        self.air = AirEngine(self.store, self.config, FakeVoice(self.store.audio_dir), clock=self.clock)
        self.search = TrackSearcher(self.store, allow_youtube=False, allow_live_network=False)
        self.worker = RadioWorker(self.store, self.config, self.search, self.air)

    def write(self, night_format: str | None):
        path = self.data_dir / "station.toml"
        path.write_text(station_toml(night_format), encoding="utf-8")
        os.chmod(path, 0o600)

    def main(self):
        return self.config.station.channel("main")

    async def keeper(self, actor: str, tool: str, arguments: dict) -> dict:
        return await self.worker.call("lane_call", {
            "tool": tool, "arguments": arguments, "caller": {"kind": "keeper", "name": actor},
        })

    async def operator(self, tool: str, arguments: dict) -> dict:
        return await self.worker.call("lane_operator", {"tool": tool, "arguments": arguments})

    def signals(self, kind: SignalKind) -> list[dict]:
        rows = self.store.db.execute("SELECT * FROM signals WHERE kind = ?", (kind.value,)).fetchall()
        return [dict(r) for r in rows]


class ReadingSlotParseTest(unittest.TestCase):
    def test_a_reading_slot_takes_no_default_host(self):
        slots = StationConfig.parse_show_slots([
            {"start_hour": 0, "end_hour": 2, "title": "Books", "format": "reading"},
            {"start_hour": 2, "end_hour": 4, "title": "Talk"},
        ], default_host="host-a")
        self.assertEqual([(s.host, s.format) for s in slots],
                         [(None, SlotFormat.READING), ("host-a", SlotFormat.HOSTED)])

    def test_a_reading_slot_refuses_presenter_settings_and_an_unknown_format(self):
        base = {"start_hour": 0, "end_hour": 2, "title": "Books"}
        for extra in ({"format": "reading", "host": "host-a"},
                      {"format": "reading", "panelists": ["guest-c"]},
                      {"format": "reading", "review_music_breaks": True},
                      {"format": "radio"},
                      {"format": 1}):
            with self.subTest(extra=extra), self.assertRaises(ValueError):
                StationConfig.parse_show_slots([{**base, **extra}], default_host=None)

    def test_a_slot_cannot_be_built_as_a_reading_with_a_host(self):
        with self.assertRaises(ValueError):
            ShowSlot(index=0, start_hour=0, end_hour=2, title="Books", host="host-a", format=SlotFormat.READING)
        with self.assertRaises(ValueError):
            ShowSlot(index=0, start_hour=0, end_hour=2, title="Books", panelists=("guest-c",),
                     format=SlotFormat.READING)

    def test_a_hosted_programme_keeps_its_public_shape(self):
        # The script desk hashes this projection into its programme identity.
        # A new key would cancel every draft written before the upgrade.
        [show] = StationConfig.parse_show_slots(
            [{"start_hour": 18, "end_hour": 20, "title": "Talk", "host": "host-a"}], default_host=None,
        )
        self.assertEqual(set(show.to_public(0, 1, {})), {
            "index", "start", "end", "start_hour", "end_hour", "title", "credit",
            "concept", "topic", "aim", "sound", "panelist_credits",
        })

    def test_an_empty_panel_list_is_not_a_panel(self):
        slots = StationConfig.parse_show_slots(
            [{"start_hour": 0, "end_hour": 2, "title": "Books", "format": "reading", "panelists": []}],
            default_host="host-a",
        )
        self.assertEqual(slots[0].panelists, ())

    def test_the_cross_channel_check_skips_the_reading_hours(self):
        station = Station(self, "reading", kst(14, 0, 10))
        lounge_at_night = {"lounge": [{"start_hour": 0, "end_hour": 2, "title": "Night Lounge", "host": "host-a"}]}
        station.config.station.with_channel_slots(lounge_at_night)
        hosted_night = {**lounge_at_night,
                        "main": [{"start_hour": 0, "end_hour": 2, "title": "Books at Night"}]}
        with self.assertRaisesRegex(ValueError, "simultaneously at 00:00"):
            station.config.station.with_channel_slots(hosted_night)


class ReadingStationCase(unittest.IsolatedAsyncioTestCase):
    def station(self, night_format, now):
        from radio_fixture import attach_station_host

        station = Station(self, night_format, now)
        attach_station_host(self, station.worker)
        return station


class ReadingSlotOnAirTest(ReadingStationCase):
    async def test_the_reading_hour_has_no_host_shift_or_relief(self):
        station = self.station("reading", kst(14, 0, 10))
        ch = station.main()
        tz = station.config.station.tz()
        show, start, _ = ch.current_show(station.clock(), tz)
        assert show is not None
        self.assertEqual(show.format, SlotFormat.READING)
        self.assertIsNone(ch.active_host(station.clock(), tz))
        self.assertEqual(station.air.effective_host(ch, station.clock(), tz)[:2], (None, None))
        await station.air.tick()
        station.clock.now += 300
        await station.air.tick()
        self.assertIsNone(station.store.get_shift("main", start))
        self.assertFalse(station.store.open_standby_offers(channel="main"))
        self.assertFalse(station.signals(SignalKind.SHIFT_START))
        self.assertFalse(station.signals(SignalKind.STANDBY_OFFER))
        spoke = await station.keeper("host-a", "radio_speak", {"channel": "main", "text": "안녕하세요.", "consent": True})
        self.assertTrue(spoke.get("isError"), spoke)

    async def test_booking_a_reading_slot_is_refused(self):
        station = self.station("reading", kst(13, 22))
        args = {"action": "book", "channel": "main", "slot_index": 0, "host": "host-b", "date": NIGHT}
        by_keeper = await station.keeper("host-a", "radio_shifts", args)
        self.assertTrue(by_keeper.get("isError"), by_keeper)
        self.assertEqual(by_keeper["structuredContent"]["code"], "reading_programme")
        by_operator = (await station.operator("radio_shifts", args))["structuredContent"]
        self.assertEqual((by_operator["status"], by_operator["result"]["code"]),
                         ("failed_before_effect", "reading_programme"))
        self.assertIsNone(station.store.get_shift("main", int(kst(14, 0))))

    async def test_a_booking_made_before_the_hour_became_a_reading_loses_effect(self):
        station = self.station(None, kst(13, 22))
        invited = await station.keeper("host-a", "radio_shifts", {
            "action": "book", "channel": "main", "slot_index": 0, "host": "host-b", "date": NIGHT,
        })
        booked = await station.keeper("host-b", "radio_shifts", {
            "action": "accept", "shift_id": invited["structuredContent"]["shift"]["id"],
        })
        self.assertEqual(booked["structuredContent"]["shift"]["status"], ShiftStatus.COMMITTED.value)
        tz = station.config.station.tz()
        self.assertEqual(station.air.effective_host(station.main(), kst(14, 0, 10), tz)[0], "host-b")

        # Same title and hours, now a reading.
        station.write("reading")
        station.config.reload_strict()
        self.assertEqual(station.air.effective_host(station.main(), kst(14, 0, 10), tz)[:2], (None, None))
        station.clock.now = kst(14, 0, 10)
        await station.air.tick()
        row = station.store.get_shift_by_id(booked["structuredContent"]["shift"]["id"])
        assert row is not None
        self.assertEqual(row["status"], ShiftStatus.SUPERSEDED.value)
        station.clock.now = kst(14, 1, 58)
        await station.air.tick()
        for kind in (SignalKind.SHIFT_START, SignalKind.SHIFT_CLOSING, SignalKind.BREAK_DUE,
                     SignalKind.BREAK_REMINDER):
            self.assertFalse(station.signals(kind), kind)

    async def test_a_runtime_switch_to_a_reading_also_drops_the_booking(self):
        station = self.station(None, kst(13, 22))
        invited = await station.keeper("host-a", "radio_shifts", {
            "action": "book", "channel": "main", "slot_index": 0, "host": "host-b", "date": NIGHT,
        })
        shift_id = invited["structuredContent"]["shift"]["id"]
        await station.keeper("host-b", "radio_shifts", {"action": "accept", "shift_id": shift_id})
        switched = await station.operator("radio_configure", {
            "action": "set_schedule", "channel_id": "main",
            "slots": [
                {"index": 0, "start_hour": 0, "end_hour": 2, "title": "Books at Night", "format": "reading"},
                {"index": 1, "start_hour": 18, "end_hour": 20, "title": "Evening Talk", "host": "host-a"},
            ],
        })
        self.assertEqual(switched["structuredContent"]["status"], "confirmed", switched)
        station.clock.now = kst(14, 0, 10)
        await station.air.tick()
        row = station.store.get_shift_by_id(shift_id)
        assert row is not None
        self.assertEqual(row["status"], ShiftStatus.SUPERSEDED.value)
        self.assertFalse(station.signals(SignalKind.SHIFT_START))

    async def test_an_invitation_made_before_the_hour_became_a_reading_cannot_be_accepted(self):
        station = self.station(None, kst(13, 22))
        invited = await station.keeper("host-a", "radio_shifts", {
            "action": "book", "channel": "main", "slot_index": 0, "host": "host-b", "date": NIGHT,
        })
        shift = invited["structuredContent"]["shift"]
        self.assertEqual(shift["status"], ShiftStatus.INVITED.value)
        [signal] = station.signals(SignalKind.SHIFT_INVITE)
        now = station.clock()
        self.assertTrue(station.air.signal_current(signal, json.loads(signal["payload_json"]), now))

        station.write("reading")
        station.config.reload_strict()
        self.assertFalse(station.air.signal_current(signal, json.loads(signal["payload_json"]), now))
        accepted = await station.keeper("host-b", "radio_shifts", {"action": "accept", "shift_id": shift["id"]})
        self.assertTrue(accepted.get("isError"), accepted)
        self.assertEqual(accepted["structuredContent"]["code"], "invalid_slot")
        row = station.store.get_shift_by_id(shift["id"])
        assert row is not None
        self.assertEqual(row["status"], ShiftStatus.INVITED.value)

    async def test_the_shift_grid_marks_the_reading_slot(self):
        station = self.station("reading", kst(13, 22))
        grid = (await station.keeper("host-a", "radio_shifts", {
            "action": "list", "channel": "main", "date": NIGHT,
        }))["structuredContent"]["shifts"]
        night = next(row for row in grid if row["slot_index"] == 0)
        day = next(row for row in grid if row["slot_index"] == 1)
        self.assertEqual((night["format"], night["status"], night["host"]), ("reading", "reading", None))
        self.assertEqual((day["format"], day["status"], day["host"]), ("hosted", "scheduled", "host-a"))

    async def test_the_schedule_credits_the_station(self):
        station = self.station("reading", kst(13, 22))
        st = station.config.station
        rows = station.air.schedule(station.main(), station.clock(), st)
        night = next(row for row in rows if row["start_hour"] == 0)
        self.assertEqual((night["format"], night["credit"]), ("reading", STATION_NAME))
        day = next(row for row in rows if row["start_hour"] == 18)
        self.assertNotIn("format", day)
        self.assertNotEqual(day["credit"], STATION_NAME)


class ReadingSlotStoreTest(ReadingStationCase):
    async def test_a_runtime_schedule_keeps_the_reading_format(self):
        station = self.station(None, kst(14, 0, 10))
        saved = await station.operator("radio_configure", {
            "action": "set_schedule", "channel_id": "main",
            "slots": [
                {"index": 0, "start_hour": 0, "end_hour": 2, "title": "Books at Night", "format": "reading"},
                {"index": 1, "start_hour": 18, "end_hour": 20, "title": "Evening Talk", "host": "host-a"},
            ],
        })
        self.assertEqual(saved["structuredContent"]["status"], "confirmed", saved)
        rows = station.store.list_channel_slots("main")["main"]
        self.assertEqual([row.get("format") for row in rows], ["reading", None])
        show, _, _ = station.main().current_show(station.clock(), station.config.station.tz())
        assert show is not None
        self.assertEqual((show.format, show.host), (SlotFormat.READING, None))

    async def test_clearing_the_runtime_schedule_restores_the_station_toml_slot(self):
        station = self.station("reading", kst(14, 0, 10))
        await station.operator("radio_configure", {
            "action": "set_schedule", "channel_id": "main",
            "slots": [{"index": 0, "start_hour": 0, "end_hour": 2, "title": "Night Talk"}],
        })
        tz = station.config.station.tz()
        self.assertEqual(station.main().active_host(station.clock(), tz), "host-a")
        await station.operator("radio_configure", {"action": "clear_schedule", "channel_id": "main"})
        show, _, _ = station.main().current_show(station.clock(), tz)
        assert show is not None
        self.assertEqual((show.title, show.format), ("Books at Night", SlotFormat.READING))
        self.assertIsNone(station.main().active_host(station.clock(), tz))

    def test_the_configure_tool_offers_the_format(self):
        _, schema = TOOL_SPECS["radio_configure"]
        slot = schema["properties"]["slots"]["items"]
        self.assertEqual(slot["properties"]["format"]["enum"], [f.value for f in SlotFormat])

    async def test_a_runtime_reading_slot_refuses_a_host(self):
        station = Station(self, None, kst(14, 0, 10))
        refused = await station.operator("radio_configure", {
            "action": "set_schedule", "channel_id": "main",
            "slots": [{"start_hour": 0, "end_hour": 2, "title": "Books", "format": "reading", "host": "host-a"}],
        })
        self.assertEqual(refused["structuredContent"]["status"], "failed_before_effect")
        self.assertEqual(station.store.list_channel_slots("main"), {})

    def test_an_older_timetable_table_gains_the_format_column_as_hosted(self):
        with tempfile.TemporaryDirectory() as tmp:
            state = Path(tmp)
            db = sqlite3.connect(state / "radio.sqlite3")
            db.executescript("""
                CREATE TABLE channel_slots (
                    channel_id TEXT NOT NULL, slot_index INTEGER NOT NULL,
                    start_hour INTEGER NOT NULL, end_hour INTEGER NOT NULL,
                    title TEXT NOT NULL, host TEXT, credit TEXT,
                    concept TEXT NOT NULL DEFAULT '', topic TEXT NOT NULL DEFAULT '',
                    sound TEXT NOT NULL DEFAULT '', panelists_json TEXT NOT NULL DEFAULT '[]',
                    updated_at REAL NOT NULL, PRIMARY KEY (channel_id, start_hour));
                INSERT INTO channel_slots(channel_id, slot_index, start_hour, end_hour, title, host, updated_at)
                VALUES ('main', 0, 0, 2, 'Night Talk', 'host-a', 1.0);
            """)
            db.close()
            store = RadioStore(state)
            try:
                [row] = store.list_channel_slots("main")["main"]
                self.assertNotIn("format", row)
                [show] = StationConfig.parse_show_slots([row], default_host=None)
                self.assertEqual((show.format, show.host), (SlotFormat.HOSTED, "host-a"))
            finally:
                store.close()


LOCAL = {"Host": "127.0.0.1"}


@unittest.skipUnless(HAS_AIOHTTP, "aiohttp is not installed")
class ReadingSlotHttpTest(unittest.IsolatedAsyncioTestCase):
    async def asyncSetUp(self):
        self.station = Station(self, "reading", kst(14, 0, 10))
        app = build_app(
            self.station.store, self.station.config, self.station.search, self.station.air,
            allowed_origin="http://127.0.0.1", local_only=True,
        )
        self.client = TestClient(TestServer(app))
        await self.client.start_server()

    async def asyncTearDown(self):
        await self.client.close()

    async def request(self) -> tuple[int, dict]:
        response = await self.client.post("/request", headers={**LOCAL, "Origin": "http://127.0.0.1"}, json={
            "channel": "main", "listener": "Min", "query": "Ryuichi Sakamoto",
        })
        return response.status, await response.json()

    async def test_requests_are_closed_while_the_station_reads(self):
        status, body = await self.request()
        self.assertEqual((status, body["reason"]), (409, "reading_programme"))
        self.assertFalse(self.station.store.db.execute("SELECT 1 FROM listener_requests").fetchall())
        self.station.clock.now = kst(14, 18, 10)
        status, _ = await self.request()
        self.assertEqual(status, 201)

    @unittest.skipUnless(voice_buffer.AESGCM, "cryptography is optional")
    async def test_a_request_left_from_the_last_programme_does_not_hold_back_timed_clips(self):
        self.station.clock.now = kst(14, 0, 29) + 51
        day = (kst(14, 0), kst(15, 0))
        clips = [
            StationClip("Station ID", "Station ID", "station-id.mp3", 9, None),
            StationClip("Our music", "Station original", "station-music.mp3", 34, 5, Rotation("original")),
            StationClip("Top of half-hour ad", "Sponsor message", "station-ad.mp3", 12, None,
                        Rotation("ad", start=day[0], end=day[1], minute=30)),
        ]
        for clip in clips:
            (self.station.store.audio_dir / clip.filename).write_bytes(b"ID3" + clip.filename.encode())
        self.station.air.breaks = StationBreaks(self.station.store.audio_dir, clips)
        # Accepted at 23:58 in the hosted hour. It waits for the 02:00 presenter.
        seed_request(self.station.store,
            channel="main", listener_name="Min", query_text="Ryuichi Sakamoto", now=kst(13, 23, 58),
        )
        await self.station.air.tick()
        first = await (await self.client.get("/on-air?ch=main", headers=LOCAL)).json()
        self.assertEqual(first["playing"]["title"], "Station ID")
        # Receivers prefetch the ad itself, not a substitute.
        self.assertEqual(self.station.air.breaks.upcoming["main"].clip.filename, "station-ad.mp3")
        self.assertIn("next_voice_id", first)
        self.station.clock.now = first["playing"]["ends_at"]
        await self.station.air.tick()
        then = await (await self.client.get("/on-air?ch=main", headers=LOCAL)).json()
        self.assertEqual(then["playing"]["title"], "Top of half-hour ad")
        self.assertTrue(self.station.store.has_pending_listener_request("main"))

    async def test_the_receiver_names_the_station_and_the_format(self):
        on_air = await (await self.client.get("/on-air?ch=main", headers=LOCAL)).json()
        self.assertEqual((on_air["show"]["format"], on_air["show"]["credit"]), ("reading", STATION_NAME))
        station = await (await self.client.get("/station", headers=LOCAL)).json()
        main = next(ch for ch in station["channels"] if ch["id"] == "main")
        self.assertEqual(main["credit"], STATION_NAME)


FORM_HARNESS = r"""
const fs = require("fs");
const vm = require("vm");
const assert = require("assert");

async function main() {
  const els = new Map();
  const makeEl = (id) => {
    const el = {
      id, hidden: false, disabled: false, value: "", textContent: "", className: "",
      href: "", type: "", dataset: {}, style: {}, children: [], listeners: {},
      classList: { toggle() {}, add() {}, remove() {}, contains() { return false; } },
      addEventListener(ev, fn) { (this.listeners[ev] ||= []).push(fn); },
      appendChild(c) { this.children.push(c); return c; },
      setAttribute() {}, getAttribute() { return null; }, removeAttribute() {}, focus() {},
    };
    if (id) els.set(id, el);
    return el;
  };
  ["request-form", "request-submit", "request-retry", "request-lookup", "req-feedback", "req-query", "req-listener", "req-note",
   "req-track-id", "req-video", "discover-results", "discover-status"].forEach(makeEl);
  const polls = [];
  let reading = false, deferred = false;
  let holdAir = null;
  const received = (repeated = false) => ({ ok: true, status: 201, json: async () => ({
    accepted: true, request_id: "test-request", channel: "main", repeated,
  }) });
  let answer = () => Promise.resolve(received());
  let previous = null, reservations = 0;
  const posts = [];
  const windowEvents = {};
  const ctx = {
    window: null,
    addEventListener(name, listener) { windowEvents[name] = listener; },
    RadioRequestReceipts: {
      async reserve() {
        reservations++;
        return { id: require("node:crypto").randomBytes(16).toString("hex"), release() {} };
      },
      async lookup() { return previous; },
    },
    document: {
      title: "", getElementById: (id) => els.get(id) || makeEl(id),
      querySelectorAll: () => [], createElement: () => makeEl(""),
    },
    location: { search: "", href: "http://127.0.0.1:19425/" },
    history: { replaceState() {} },
    navigator: { language: "en-US" },
    URL, URLSearchParams, AbortController, Date, Math, Number, String, Array, Set, JSON, Promise, Error,
    encodeURIComponent,
    setTimeout: () => 1, clearTimeout: () => {},
    setInterval: (fn, ms) => { if (ms === 3000) polls.push(fn); return 1; },
    RadioPlayer: { sync() { if (deferred) return "deferred"; }, stop() {} },
    fetch: async (path, options) => {
      if (path === "/request") {
        posts.push(JSON.parse(options.body));
        return answer();
      }
      if (path.startsWith("/station")) {
        return Promise.resolve({ ok: true, status: 200, json: async () => ({
          station: { name: "FM", motto: "", language: "ko" }, selected_channel: "main", channels: [], schedule: [] }) });
      }
      if (path.startsWith("/on-air")) {
        if (holdAir) await holdAir;
        return Promise.resolve({ ok: true, status: 200, json: async () => ({
          channel: { id: "main", name: "Main", frequency: "FM" }, state: "live",
          show: reading ? { title: "Books", start: 100, format: "reading" } : { title: "Talk", start: 100 },
          up_next: [], reactions: {} }) });
      }
      return Promise.resolve({ ok: true, status: 200, json: async () => ({ items: [], next_before: null }) });
    },
  };
  ctx.window = ctx;
  vm.runInNewContext(fs.readFileSync(process.argv[1], "utf8"), ctx);
  const settle = async () => { for (let i = 0; i < 8; i++) await new Promise((r) => setImmediate(r)); };
  const poll = async () => { polls.forEach((fn) => fn()); await settle(); };
  const submit = () => els.get("request-form").listeners.submit[0]({ preventDefault() {} });
  const button = els.get("request-submit");
  const notice = els.get("req-feedback");
  const query = els.get("req-query");
  const closed = "낭독 시간에는 신청을 받지 않습니다.";
  await settle();
  assert.deepStrictEqual([button.disabled, notice.textContent], [false, ""], "hosted");

  reading = true; await poll();
  assert.deepStrictEqual([button.disabled, notice.textContent], [true, closed], "reading began");
  query.value = "Sakamoto";
  query.listeners.input[0]({});
  assert.strictEqual(notice.textContent, closed, "typing keeps the notice");
  const checkButton = els.get("request-lookup");
  const check = () => checkButton.listeners.click[0]();
  await settle();
  assert(button.disabled && !button.hidden && checkButton.hidden);
  await submit();
  await check();
  assert.strictEqual(posts.length, 0, "nothing to look up in this browser");
  const lookup = ctx.RadioRequestReceipts.lookup;
  let finishLookup;
  ctx.RadioRequestReceipts.lookup = () => new Promise(resolve => { finishLookup = resolve; });
  query.value = "Old draft";
  query.listeners.input[0]({});
  ctx.RadioRequestReceipts.lookup = lookup;
  query.value = "Next draft";
  query.listeners.input[0]({});
  finishLookup({ id: "b".repeat(32) });
  await settle();
  assert(checkButton.hidden, "a late lookup cannot enable a different draft");
  const pending = id => ({
    id: id.repeat(32),
    release() { if (previous === this) previous = null; },
  });
  previous = pending("a");
  query.value = "Sakamoto";
  query.listeners.input[0]({});
  await settle();
  assert(button.disabled && button.hidden && !checkButton.hidden);
  // This tab only previewed the number. Another tab confirmed it and
  // reserved a second request before the check, without a focus change.
  previous = pending("c");
  answer = async () => ({ status: 404, json: async () => ({ reason: "receipt_not_found" }) });
  await check();
  assert.strictEqual(posts[0].submission_id, previous.id, "check the current reservation");
  assert(previous, "a lookup miss must retain the number");
  answer = async () => received(true);
  await check();
  assert.strictEqual(previous, null);
  assert.strictEqual(query.value, "Sakamoto");
  assert.strictEqual(posts.length, 2);
  assert(posts.every(p => p.receipt_only === true && p.submission_id === "c".repeat(32)));
  assert(button.disabled && !button.hidden && checkButton.hidden);
  const receipt = notice.textContent;
  assert.notStrictEqual(receipt, closed);
  windowEvents.focus();
  await settle();
  assert.strictEqual(notice.textContent, receipt, "a fresh local lookup cannot erase the previous receipt");
  assert.strictEqual(posts.length, 2, "tab return sends nothing");

  previous = pending("d");
  windowEvents.focus();
  await settle();
  assert(!checkButton.hidden);
  previous = null;
  await check();
  assert.strictEqual(posts.length, 2, "a released reservation must not send the old ID or reserve another");
  assert(checkButton.hidden && button.disabled);
  previous = pending("e");
  windowEvents.focus();
  await settle();
  assert(!checkButton.hidden);
  previous = null;
  windowEvents.focus();
  await settle();
  assert(checkButton.hidden && button.disabled, "returning rechecks even a visible receipt button");
  assert.strictEqual(posts.length, 2);
  assert.strictEqual(reservations, 0, "receipt checks never allocate submission IDs");

  reading = false; await poll();
  assert(checkButton.hidden && !button.hidden);
  assert.deepStrictEqual([button.disabled, notice.textContent], [false, ""], "reading ended");

  // A page that has not seen the reading begin.
  answer = () => Promise.resolve({ ok: false, status: 409,
    json: async () => ({ error: "closed", reason: "reading_programme" }) });
  await submit();
  assert.deepStrictEqual([button.disabled, notice.textContent], [true, closed], "409 closes the form");

  await poll();
  assert.strictEqual(button.disabled, false, "the next hosted snapshot reopens it");
  let release;
  answer = () => new Promise((r) => { release = r; });
  query.value = "Sakamoto";
  const sending = submit();
  reading = true; await poll();
  reading = false; await poll();
  assert.strictEqual(button.disabled, true, "a request in flight keeps Send disabled");
  release(received());
  await sending;
  assert.strictEqual(button.disabled, false, "Send returns after the answer");
  // A voice handoff can defer rendering, but requests use the current programme.
  deferred = true;
  reading = true; await poll();
  assert.deepStrictEqual([button.disabled, notice.textContent], [true, closed], "still hearing previous host");
  reading = false; await poll();
  assert.strictEqual(button.disabled, false, "still hearing the reading");
  deferred = false;

  const refused = { ok: false, status: 409, json: async () => ({ reason: "reading_programme" }) };
  query.value = "Piano";
  const edited = submit();
  let resumeAir;
  holdAir = new Promise((r) => { resumeAir = r; });
  await poll();
  query.value = "Cello";
  query.listeners.input[0]({});
  release(refused); await edited;
  assert.deepStrictEqual([button.disabled, notice.textContent, query.value], [true, closed, "Cello"]);
  holdAir = null;
  resumeAir(); await settle();
  assert.strictEqual(button.disabled, true, "a poll started before the refusal cannot reopen the form");
  await poll();
  assert.strictEqual(button.disabled, false, "a fresh hosted observation lets the listener submit again");

  const old = submit();
  reading = true; await poll();
  reading = false; await poll();
  release(refused); await old;
  assert.strictEqual(button.disabled, false, "late refusal cannot close the next programme");

  const accepted = submit();
  reading = true; await poll();
  release(received());
  await accepted; await poll();
  assert(button.disabled && notice.textContent.includes(closed) && notice.textContent.includes("보냈습니다"));
  console.log("READING_FORM_OK");
}
main().catch((e) => { console.error(e); process.exit(1); });
"""


@unittest.skipUnless(shutil.which("node"), "node is not installed")
class ReadingRequestFormTest(unittest.TestCase):
    def test_the_request_form_stays_closed_through_the_reading(self):
        node = shutil.which("node")
        assert node is not None
        done = subprocess.run([node, "-e", FORM_HARNESS, str(RADIO_DIR / "site" / "app.js")],
                              capture_output=True, text=True, timeout=60)
        self.assertEqual(done.returncode, 0, done.stderr)
        self.assertIn("READING_FORM_OK", done.stdout)


if __name__ == "__main__":
    unittest.main()
