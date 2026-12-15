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
import sqlite3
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

from air import AirEngine
from models import LiveConfig, ShiftStatus, SignalKind, SlotFormat, StationConfig
from search import TrackSearcher
from store import RadioStore
from worker import TOOL_SPECS, RadioWorker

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


class ReadingSlotOnAirTest(unittest.IsolatedAsyncioTestCase):
    async def test_the_reading_hour_has_no_host_shift_or_relief(self):
        station = Station(self, "reading", kst(14, 0, 10))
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
        station = Station(self, "reading", kst(13, 22))
        args = {"action": "book", "channel": "main", "slot_index": 0, "host": "host-b", "date": NIGHT}
        by_keeper = await station.keeper("host-a", "radio_shifts", args)
        self.assertTrue(by_keeper.get("isError"), by_keeper)
        self.assertEqual(by_keeper["structuredContent"]["code"], "reading_programme")
        by_operator = (await station.operator("radio_shifts", args))["structuredContent"]
        self.assertEqual((by_operator["status"], by_operator["result"]["code"]),
                         ("failed_before_effect", "reading_programme"))
        self.assertIsNone(station.store.get_shift("main", int(kst(14, 0))))

    async def test_a_booking_made_before_the_hour_became_a_reading_loses_effect(self):
        station = Station(self, None, kst(13, 22))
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
        self.assertFalse(station.signals(SignalKind.SHIFT_START))

    async def test_an_invitation_made_before_the_hour_became_a_reading_cannot_be_accepted(self):
        station = Station(self, None, kst(13, 22))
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
        station = Station(self, "reading", kst(13, 22))
        grid = (await station.keeper("host-a", "radio_shifts", {
            "action": "list", "channel": "main", "date": NIGHT,
        }))["structuredContent"]["shifts"]
        night = next(row for row in grid if row["slot_index"] == 0)
        day = next(row for row in grid if row["slot_index"] == 1)
        self.assertEqual((night["format"], night["status"], night["host"]), ("reading", "reading", None))
        self.assertEqual((day["format"], day["status"], day["host"]), ("hosted", "scheduled", "host-a"))

    async def test_the_schedule_credits_the_station(self):
        station = Station(self, "reading", kst(13, 22))
        st = station.config.station
        rows = station.air.schedule(station.main(), station.clock(), st)
        night = next(row for row in rows if row["start_hour"] == 0)
        self.assertEqual((night["format"], night["credit"]), ("reading", STATION_NAME))
        day = next(row for row in rows if row["start_hour"] == 18)
        self.assertEqual(day["format"], "hosted")
        self.assertNotEqual(day["credit"], STATION_NAME)


class ReadingSlotStoreTest(unittest.IsolatedAsyncioTestCase):
    async def test_a_runtime_schedule_keeps_the_reading_format(self):
        station = Station(self, None, kst(14, 0, 10))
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

    async def test_the_receiver_names_the_station_and_the_format(self):
        on_air = await (await self.client.get("/on-air?ch=main", headers=LOCAL)).json()
        self.assertEqual((on_air["show"]["format"], on_air["show"]["credit"]), ("reading", STATION_NAME))
        station = await (await self.client.get("/station", headers=LOCAL)).json()
        main = next(ch for ch in station["channels"] if ch["id"] == "main")
        self.assertEqual(main["credit"], STATION_NAME)


if __name__ == "__main__":
    unittest.main()
