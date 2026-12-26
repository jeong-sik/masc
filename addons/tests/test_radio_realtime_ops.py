"""Tests for real-time broadcast guarantees, 3-way panel callout routing,
1-song standby relief failover, per-channel schedules, and newsroom Patchbay
inside the unified addons/radio/ architecture.
"""

from __future__ import annotations

import asyncio
from datetime import datetime
import json
import logging
import os
from pathlib import Path
import shutil
import sqlite3
import subprocess
import sys
import tempfile
import unittest
from unittest.mock import patch
from zoneinfo import ZoneInfo

REPO_ROOT = Path(__file__).resolve().parents[2]
ADDONS_DIR = REPO_ROOT / "addons"
RADIO_DIR = ADDONS_DIR / "radio"
INSTALL_SCRIPT = REPO_ROOT / "scripts" / "install-radio.py"
for p in (str(RADIO_DIR), str(ADDONS_DIR)):
    if p not in sys.path:
        sys.path.insert(0, p)

from air import AirEngine, LocalPlayback
from hub import BroadcastHub
from models import (
    AskState,
    LiveConfig,
    NewsroomKind,
    NewsroomStatus,
    PlaybackMode,
    ReplyDecision,
    SegmentKind,
    SegmentStatus,
    SignalKind,
    StandbyState,
    StationConfig,
    TrackSource,
)
from search import TrackSearcher
from store import MAX_SIGNAL_ATTEMPTS, RadioStore
from signal_delivery import SIGNAL_POLL_SECONDS, pump_signals_once, signal_loop
from worker import HostLogFormatter, RadioWorker

try:
    from aiohttp.test_utils import TestClient, TestServer
    from web import EventBroadcaster, build_app
    HAS_AIOHTTP = True
except ModuleNotFoundError:
    HAS_AIOHTTP = False


STATION_TOML = """
[station]
name = "Unified Station"
motto = "Always live"
timezone = "Asia/Seoul"
outlet = "https://radio.example.test"
language = "ko"
country = "KR"
pre_break_seconds = 120
max_pre_break_seconds = 240
break_reminder_seconds = 60
standby_failover_seconds = 90
standby_offer_timeout_seconds = 120
idle_spot_delay_seconds = 12
auto_dj_enabled = false

[participants]
hosts = ["host-a", "host-b"]
panelists = ["guest-c", "guest-d"]
standby_hosts = ["relief-e"]
newsroom = ["news-cal", "news-ed"]

[participants.credits]
host-a = "Host Alpha"
host-b = "Host Beta"
guest-c = "Panel Charlie"
guest-d = "Panel Delta"
relief-e = "Relief Echo"
news-cal = "News Calendar"
news-ed = "News Editor"

[[channels]]
id = "main"
name = "Main FM"
frequency = "FM 91.9"
default_host = "host-a"

[[channels.shows]]
index = 0
start_hour = 18
end_hour = 20
title = "Evening Talk"
host = "host-a"
panelists = ["guest-c", "guest-d"]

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
panelists = ["guest-c"]
"""


class FakeVoice:
    ffmpeg = None

    def __init__(self, audio_dir: Path):
        self.audio_dir = audio_dir
        self.calls: list[tuple[str, str]] = []

    async def synthesize(self, speaker: str, text: str, *, key: str, language: str = "ko"):
        self.calls.append((speaker, text))
        name = f"voice_{len(self.calls):04d}_{abs(hash(key)) % 100000:05d}.mp3"
        (self.audio_dir / name).write_bytes(b"ID3" + b"\x00" * 512)
        return name, 8.0

    async def synthesize_spot(self, voice: str, text: str, *, key: str, language: str = "ko", kind: str = "promo", mood: str = "bright"):
        self.calls.append((f"spot:{voice}", text))
        name = f"spot_{len(self.calls):04d}_{abs(hash(key)) % 100000:05d}.mp3"
        (self.audio_dir / name).write_bytes(b"ID3" + b"\x00" * 512)
        return name, 10.0


class FakeClock:
    def __init__(self, ts: float):
        self.now = float(ts)

    def __call__(self) -> float:
        return self.now

    def advance(self, seconds: float) -> float:
        self.now += float(seconds)
        return self.now


class RadioRealtimeOpsTests(unittest.IsolatedAsyncioTestCase):
    def setUp(self):
        self._tmp = tempfile.TemporaryDirectory()
        self.root = Path(self._tmp.name)
        self.data_dir = self.root / "data"
        self.data_dir.mkdir(mode=0o700)
        self.state_dir = self.root / "state"
        self.state_dir.mkdir(mode=0o700)
        self._write_station(STATION_TOML)

        # 2026-12-13 18:10 KST (inside 18:00-20:00 Evening Talk)
        ts = datetime(2026, 12, 13, 18, 10, 0, tzinfo=ZoneInfo("Asia/Seoul")).timestamp()
        self.clock = FakeClock(ts)
        self.store = RadioStore(self.state_dir)
        self.config = LiveConfig(
            self.data_dir,
            dynamic_provider=self.store.list_dynamic_channels,
            schedule_provider=self.store.list_channel_slots,
        )
        self.voice = FakeVoice(self.store.audio_dir)
        self.search = TrackSearcher(self.store, allow_youtube=False, allow_live_network=False)
        self.hub = BroadcastHub(self.state_dir, clock=self.clock)
        self.store.register_close(self.hub.close)
        self.local = LocalPlayback(enabled=False)
        self.air = AirEngine(
            self.store,
            self.config,
            self.voice,
            local_playback=self.local,
            local_channel="main",
            stage_active_fn=lambda cid, now: self.hub.stage.active_cue(cid, now=now) is not None,
            clock=self.clock,
        )
        self.worker = RadioWorker(self.store, self.config, self.search, self.air, hub=self.hub)
        self.track = self.store.upsert_track(
            track_id="dQw4w9WgXcQ",
            source=TrackSource.YOUTUBE,
            artist="Test Artist",
            title="Test Anthem",
            seconds=260,
            channel="main",
        )

    def tearDown(self):
        self.store.close()
        self._tmp.cleanup()

    def _write_station(self, text: str):
        p = self.data_dir / "station.toml"
        p.write_text(text, encoding="utf-8")
        os.chmod(p, 0o600)

    async def _keeper(self, actor: str, tool: str, arguments: dict) -> dict:
        resp = await self.worker.call("lane_call", {
            "tool": tool,
            "arguments": arguments,
            "caller": {"kind": "keeper", "name": actor},
        })
        return resp

    async def _operator(self, tool: str, arguments: dict) -> dict:
        return await self.worker.call("lane_operator", {"tool": tool, "arguments": arguments})

    async def test_first_minute_after_opening_does_not_inherit_overnight_silence(self):
        self.clock.now = datetime(2026, 12, 13, 17, 57, tzinfo=ZoneInfo("Asia/Seoul")).timestamp()
        await self.air.tick()
        self.clock.advance(180)
        await self.air.tick()
        self.assertFalse(self.store.open_standby_offers(channel="main"))
        self.assertEqual(self.air.realtime_status()["channels"]["main"]["idle_seconds"], 0)
        self.clock.advance(90)
        await self.air.tick()
        self.assertTrue(self.store.open_standby_offers(channel="main"))

    def _channels_quiet(self) -> int:
        return self.worker.snapshot({"binding": {}, "sources": []})["rows"][0]["fields"]["channels_quiet"]

    async def test_a_channel_with_nothing_on_the_air_is_reported_once_and_again_when_it_returns(self):
        await self.air.tick()
        with self.assertNoLogs("radio.air", "WARNING"):
            self.clock.advance(59)
            await self.air.tick()
        self.assertEqual(self._channels_quiet(), 0)
        with self.assertLogs("radio.air", "WARNING") as quiet:
            for _ in range(2):
                self.clock.advance(1)
                await self.air.tick()
        self.assertEqual([line for line in quiet.output if "Nothing on the air" in line],
                         ["WARNING:radio.air:Nothing on the air on main for 60 s",
                          "WARNING:radio.air:Nothing on the air on lounge for 60 s"])
        self.assertEqual(self._channels_quiet(), 2)
        with self.assertLogs("radio.air", "INFO") as back:
            response = await self._keeper("host-a", "radio_play", {"channel": "main", "track_id": self.track["id"]})
            self.assertFalse(response.get("isError"), response)
            await self.air.tick()
        self.assertTrue(any("On the air again on main" in line for line in back.output))
        self.assertEqual(self._channels_quiet(), 1)

    async def test_a_quiet_channel_leaves_the_count_when_it_is_closed_or_removed(self):
        opened = await self._operator("radio_configure", {
            "action": "open_channel", "channel_id": "popup", "name": "Popup",
            "host": "guest-c", "start_hour": 0, "end_hour": 24,
        })
        self.assertFalse(opened.get("isError"), opened)
        for _ in range(2):
            await self.air.tick()
            self.clock.advance(61)
        self.assertEqual(self._channels_quiet(), 3)

        closed = await self._operator("radio_configure", {"action": "close_channel", "channel_id": "popup"})
        self.assertFalse(closed.get("isError"), closed)
        await self.air.tick()
        self.assertEqual(self._channels_quiet(), 2)

        self._write_station(STATION_TOML[:STATION_TOML.index('[[channels]]\nid = "lounge"')])
        self.config.reload_strict()
        await self.air.tick()
        self.assertEqual(self._channels_quiet(), 1)

    async def test_a_channel_with_no_programme_is_not_reported(self):
        self.clock.now = datetime(2026, 12, 13, 3, 0, tzinfo=ZoneInfo("Asia/Seoul")).timestamp()
        with self.assertNoLogs("radio.air", "WARNING"):
            for _ in range(3):
                await self.air.tick()
                self.clock.advance(300)
        self.assertEqual(self._channels_quiet(), 0)

    def test_every_log_line_names_its_priority_for_the_host(self):
        formatter = HostLogFormatter("%(name)s %(message)s")
        lines = {level: formatter.format(logging.LogRecord("radio", level, "", 0, "one\ntwo", (), None))
                 for level in (logging.DEBUG, logging.INFO, logging.WARNING, logging.ERROR)}
        self.assertEqual(lines, {
            logging.DEBUG: "<7>radio one\n<7>two", logging.INFO: "<6>radio one\n<6>two",
            logging.WARNING: "<4>radio one\n<4>two", logging.ERROR: "<3>radio one\n<3>two",
        })

    async def test_previous_stop_is_not_silence_attributed_to_the_new_presenter(self):
        self.clock.now = datetime(2026, 12, 13, 17, 57, tzinfo=ZoneInfo("Asia/Seoul")).timestamp()
        response = await self._operator("radio_control", {"channel": "main", "command": "stop"})
        self.assertFalse(response.get("isError"))
        # No clock tick between the operator stop and the next presenter's shift.
        self.clock.advance(180)
        await self.air.tick()
        shift = self.store.get_shift("main", int(self.clock()))
        self.assertEqual(shift["missed_breaks"], 0)
        self.assertEqual(self.air.realtime_status()["channels"]["main"]["idle_seconds"], 0)
        self.assertFalse(self.store.open_standby_offers(channel="main"))

    def _arm_returns(self):
        self.air.wired_outputs = {
            "mic-host-a", "mic-host-b", "panel-guest-c",
            "return-host-a", "return-host-b", "return-guest-c",
        }
        self.store.configure_returns(self.config.station, self.air.wired_outputs)

    async def test_replaced_break_receipt_mismatch_keeps_a_disconnected_wire_but_not_a_queued_song(self):
        import patchbay_signal

        self._arm_returns()
        await self._keeper("host-a", "radio_play", {"channel": "main", "track_id": self.track["id"]})
        await self.air.tick()
        await self._try_returns()
        self.clock.advance(160)
        await self.air.tick()

        async def pending():
            status = await self._operator("radio_status", {"channel": "main"})
            return status["structuredContent"]["result"]["station"]["realtime"]["receipt_mismatches_pending"]

        samples = []

        async def respond(_ws, _port, station, wire, delivery, kind, **kwargs):
            if kind == SignalKind.BREAK_DUE and wire == "return-host-a":
                if not kwargs.get("retry"):
                    raise patchbay_signal.ReceiptMismatch
                song = self.store.upsert_track(track_id="abcdeFGHIJK", source=TrackSource.YOUTUBE,
                                              artist="Dawn", title="New", seconds=213, channel="main")
                await self._keeper("host-a", "radio_play", {"channel": "main", "track_id": song["id"]})
                samples.append(await pending())
                await self._operator("radio_control", {"channel": "main", "command": "pause"})
                samples.append(await pending())
            return patchbay_signal.event_id(station, wire, delivery), False

        with (patch("signal_delivery.deliver", respond), self.assertLogs("radio.store", level="INFO") as logs):
            await pump_signals_once(self.store, self.root, 8935, "radio", air=self.air)
            self.air.wired_outputs.discard("return-host-a")
            self.air.wired_outputs.discard("mic-host-a")
            self.assertEqual(await pending(), 1)
            self.air.wired_outputs.update({"mic-host-a", "return-host-a"})
            self.clock.advance(3)
            await pump_signals_once(self.store, self.root, 8935, "radio", air=self.air)
        self.assertEqual(samples, [0, 0])
        self.assertEqual([r.levelname for r in logs.records], ["WARNING"])

    async def test_paused_receipt_mismatch_keeps_a_valid_track_until_its_end(self):
        self._arm_returns()
        await self._keeper("host-a", "radio_play", {"channel": "main", "track_id": self.track["id"]})
        await self.air.tick()
        await self._try_returns()
        self.clock.advance(160)
        await self.air.tick()
        await self._paused_receipt_lifetime(SignalKind.BREAK_DUE, self.store.current_segment("main")["ends_at"])

    async def test_paused_receipt_mismatch_respects_an_aired_question_deadline(self):
        self._arm_returns()
        await self._keeper("host-a", "radio_speak", {
            "channel": "main", "text": "Your opinion?", "ask_guest": "guest-c", "consent": True,
        })
        end = self.clock() + self.config.station.panel_ask_timeout_seconds
        self.clock.advance(10)
        await self.air.tick()
        await self._paused_receipt_lifetime(SignalKind.PANEL_ASK, end)

    async def test_paused_receipt_mismatch_retires_the_finished_shift(self):
        cut = self._handover_to()
        await self.air.tick()
        await self._paused_receipt_lifetime(SignalKind.SHIFT_CLOSING, cut)

    async def _paused_receipt_lifetime(self, kind, expires):
        import patchbay_signal
        from signal_delivery import deliver_signal

        signal, = [s for s in self.store.due_signals(self.clock(), limit=30) if s["kind"] == kind
                   and (kind != SignalKind.BREAK_DUE or json.loads(s["payload_json"]).get("reason") == "pre_break")]
        with patch("signal_delivery.deliver", side_effect=patchbay_signal.ReceiptMismatch):
            await deliver_signal(self.air, self.root, 8935, "radio", signal)

        def count():
            return self.store.receipt_mismatches_pending(self.air.receipt_current)

        self.assertEqual(count(), 1)
        await self._operator("radio_control", {"channel": "main", "command": "pause"})
        self.assertEqual(count(), 1)
        self.clock.now = expires
        self.assertEqual(count(), 0)
        self.assertTrue(self.store.signal_pending(signal["id"]))

    async def _try_returns(self):
        with patch("signal_delivery.deliver", return_value=("webhook:ok", False)) as send:
            await pump_signals_once(self.store, self.root, 8935, "radio", air=self.air)
        return [(c.args[3], c.args[5]) for c in send.call_args_list if c.args[3].startswith("return-")]

    def _handover_to(self, who="host-b", *, lounge=False, start=20):
        from air import HANDOVER_SECONDS
        schedule = STATION_TOML.replace(
            '[[channels]]\nid = "lounge"',
            f'''[[channels.shows]]
index = 1
start_hour = {start}
end_hour = {start + 2}
title = "After Eight"
host = "{who}"
panelists = ["guest-c"]

[[channels]]
id = "lounge"
enabled = {str(lounge).lower()}''')
        self._write_station(schedule.replace('default_host = "host-b"', ''))
        self.config.reload_strict()
        self._arm_returns()
        self.air.wired_outputs.update({"mic-relief-e", "return-relief-e"})
        self.store.configure_returns(self.config.station, self.air.wired_outputs)
        boundary = datetime(2026, 12, 13, 20, tzinfo=self.config.station.tz()).timestamp()
        self.clock.now = boundary - HANDOVER_SECONDS
        return int(boundary)

    def _preparations(self):
        return [dict(r) for r in self.store.db.execute(
            "SELECT * FROM signals WHERE kind='radio_shift_prepare' ORDER BY rowid")]

    async def test_incoming_host_has_one_private_cue_and_no_early_microphone(self):
        cut = self._handover_to()
        self.clock.advance(-1)
        await self.air.tick()
        self.assertFalse(self._preparations())
        self.clock.advance(1)
        await self.air.tick()
        signal, = self._preparations()
        self.assertEqual((signal["binding"], signal["return_binding"]), ("mic-host-b", "return-host-b"))
        self.assertIsNone(self.store.get_shift("main", cut))
        self.assertIsNone(self.air.active_shift("host-b", self.clock()))
        status = await self._keeper("host-b", "radio_status", {"channel": "main"})
        self.assertEqual(status["structuredContent"]["channel"]["next_show"]["host"], "host-b")
        rejected = await self._keeper("host-b", "radio_speak", {
            "channel": "main", "text": "I cannot present this earlier show.", "consent": True,
        })
        self.assertTrue(rejected["isError"])
        self.assertIsNone(self.store.next_queued("main"))
        self.assertIn(("return-host-b", "radio_shift_prepare"), await self._try_returns())
        self.clock.advance(1)
        await self.air.tick()
        self.assertNotIn(("return-host-b", "radio_shift_prepare"), await self._try_returns())
        self.assertEqual(len(self._preparations()), 1)
        self.clock.now = cut
        await self.air.tick()
        self.assertEqual(self.store.get_shift("main", cut)["host"], "host-b")
        self.assertIn(("return-host-b", SignalKind.SHIFT_START), await self._try_returns())

    async def test_incoming_shift_waits_for_the_accepted_reply_on_its_own_channel(self):
        self._handover_to()
        cfg = (self.data_dir / "station.toml").read_text()
        self._write_station(cfg.replace('panelists = ["guest-c", "guest-d"]',
                                        'panelists = ["guest-c", "guest-d", "host-b"]'))
        self.config.reload_strict()
        self.air.wired_outputs.add("panel-host-b")
        self.store.configure_returns(self.config.station, self.air.wired_outputs)
        asked = await self._keeper("host-a", "radio_speak", {
            "channel": "main", "text": "Ready?", "ask_guest": "host-b", "consent": True,
        })
        cue = ("return-host-b", SignalKind.SHIFT_PREPARE)
        self.assertNotIn(cue, await self._try_returns())
        result = await self._keeper("host-b", "radio_panel_reply", {
            "ask_id": asked["structuredContent"]["panel_ask"]["ask_id"],
            "decision": "accept", "consent": True, "text": "Here I am.",
        })
        self.assertFalse(result["isError"], result)
        self.clock.advance(2)
        await self.air.tick()
        self.assertEqual(self.store.next_queued("main")["speaker"], "host-b")
        self.assertNotIn(cue, await self._try_returns())
        self.clock.now = self.store.current_segment("main")["ends_at"]
        await self.air.tick()
        self.assertEqual(self.store.current_segment("main")["speaker"], "host-b")
        self.assertNotIn(cue, await self._try_returns())
        self.clock.now = self.store.current_segment("main")["ends_at"]
        await self.air.tick()
        self.assertIn(cue, await self._try_returns())

    async def test_incoming_shift_no_shared_wire_or_other_channel_interruption(self):
        self._handover_to(lounge=True)
        await self.air.tick()
        waiting, = self._preparations()
        self.assertIsNone(self.air.return_ready(waiting, json.loads(waiting["payload_json"]), self.clock()))
        self.assertNotIn(("return-host-b", "radio_shift_prepare"), await self._try_returns())
        self.assertNotIn(("return-host-b", "radio_shift_prepare"), await self._try_returns())
        self.assertFalse(any(r["delivered_at"] for r in self._preparations()))
        self._handover_to()
        self.air.wired_outputs.discard("return-host-b")
        self.store.configure_returns(self.config.station, self.air.wired_outputs)
        await self.air.tick()
        with patch("signal_delivery.deliver", return_value=("webhook:ok", False)) as send:
            await pump_signals_once(self.store, self.root, 8935, "radio", air=self.air)
        self.assertFalse(any(c.args[5] == "radio_shift_prepare" for c in send.call_args_list))

    async def test_incoming_shift_reassigns_a_waiting_cue_to_the_accepted_cover(self):
        cut = self._handover_to()
        await self.air.tick()
        self.store.upsert_shift(channel="main", slot_start=cut, slot_end=cut + 7200, show_title="After Eight",
                                host="relief-e", now=self.clock())
        self.clock.advance(1)
        await self.air.tick()
        sends = await self._try_returns()
        self.assertNotIn(("return-host-b", "radio_shift_prepare"), sends)
        self.assertIn(("return-relief-e", "radio_shift_prepare"), sends)
        first, actual = self._preparations()
        self.assertEqual(first["terminal_error"], "superseded")
        self.assertIsNotNone(actual["delivered_at"])

    async def test_incoming_shift_expires_at_the_handover_even_before_the_clock_ticks(self):
        cut = self._handover_to()
        await self.air.tick()
        signal, = self._preparations()
        self.clock.now = cut
        self.assertNotIn(("return-host-b", "radio_shift_prepare"), await self._try_returns())
        self.assertFalse(self.store.signal_pending(signal["id"]))

    async def test_incoming_shift_slow_retry_yields_the_return_wire_at_the_cut(self):
        cut = self._handover_to()
        await self.air.tick()
        self.clock.now = cut - 3
        with patch("signal_delivery.deliver", return_value=(None, False)):
            await pump_signals_once(self.store, self.root, 8935, "radio", air=self.air)
        self.clock.now = cut - 0.08
        retry = asyncio.Event()
        released = asyncio.Event()
        opened = asyncio.Event()

        async def stalled(_ws, _port, _inst, binding, sig, kind, **options):
            if kind == "radio_shift_prepare":
                self.assertTrue(options.get("retry"))
                retry.set()
                try:
                    await asyncio.Future()
                finally:
                    released.set()
            if binding == "return-host-b" and kind == "radio_shift_start":
                opened.set()
            return "webhook:ok", False

        with patch("signal_delivery.deliver", new=stalled):
            loop = asyncio.create_task(signal_loop(self.air, self.root, 8935, "radio"))
            try:
                await asyncio.wait_for(retry.wait(), 2)
                self.clock.now = cut
                await self.air.tick()
                await asyncio.wait_for(opened.wait(), 2)
                self.assertTrue(released.is_set())
                event, = self._preparations()
                self.assertIsNone(event["delivered_at"])
                self.assertIsNotNone(event["terminal_error"])
            finally:
                loop.cancel()
                await asyncio.gather(loop, return_exceptions=True)

    async def _incoming_during_question(self, guest):
        self._handover_to()
        cfg = self.data_dir / "station.toml"
        self._write_station(cfg.read_text().replace('panelists = ["guest-c", "guest-d"]',
                                                   'panelists = ["guest-c", "guest-d", "host-b"]'))
        self.config.reload_strict()
        self.air.wired_outputs.add("panel-host-b")
        self.store.configure_returns(self.config.station, self.air.wired_outputs)
        await self.air.tick()
        with patch("signal_delivery.deliver", return_value=(None, False)):
            await pump_signals_once(self.store, self.root, 8935, "radio", air=self.air)
        self.clock.advance(3)
        waiting = asyncio.Event()
        question = asyncio.Event()
        release = asyncio.Event()
        calls = []

        async def deliver(_ws, _port, _inst, binding, sig, kind, **options):
            if kind == "radio_shift_prepare":
                calls.append("prepare")
                waiting.set()
                try:
                    await release.wait()
                finally:
                    calls.append("released")
            if kind == "radio_panel_ask":
                calls.append(binding)
                question.set()
            return "webhook:ok", False

        with patch("signal_delivery.deliver", new=deliver):
            loop = asyncio.create_task(signal_loop(self.air, self.root, 8935, "radio"))
            try:
                await asyncio.wait_for(waiting.wait(), 2)
                ask = await self._keeper("host-a", "radio_speak", {
                    "channel": "main", "text": "What did you hear?", "ask_guest": guest, "consent": True,
                })
                self.assertFalse(ask.get("isError"), ask)
                await self.air.tick()
                await asyncio.wait_for(question.wait(), 2)
                if guest == "host-b":
                    self.assertEqual(calls, ["prepare", "released", "return-host-b"])
                    row, = self._preparations()
                    self.assertIsNone(row["delivered_at"])
                    self.assertIsNotNone(row["terminal_error"])
                    self.clock.advance(20)
                    await self.air.tick()
                    self.assertFalse(self.store.signal_pending(row["id"]))
                else:
                    self.assertEqual(calls, ["prepare", "return-guest-c"])
            finally:
                release.set()
                loop.cancel()
                await asyncio.gather(loop, return_exceptions=True)

    async def test_incoming_shift_yields_to_an_actual_guest_on_the_same_wire(self):
        await self._incoming_during_question("host-b")

    async def test_incoming_shift_does_not_cancel_a_different_guests_wire(self):
        await self._incoming_during_question("guest-c")

    async def test_incoming_shift_cannot_prepare_a_completed_slot_after_clock_rollback(self):
        cut = self._handover_to()
        # First start at the cut, so no earlier receipt can mask a stale wake.
        self.clock.now = cut
        await self.air.tick()
        shift = self.store.get_shift("main", cut)
        self.clock.now = shift["slot_end"]
        await self.air.tick()
        self.assertEqual(self.store.get_shift("main", cut)["status"], "completed")
        self.clock.now = cut - 30
        await self.air.tick()
        self.assertFalse(self._preparations())

    async def test_incoming_shift_reboot_keeps_the_same_receipt(self):
        self._handover_to()
        await self.air.tick()
        self.assertIn(("return-host-b", "radio_shift_prepare"), await self._try_returns())
        before, = self._preparations()
        self.air = AirEngine(self.store, self.config, self.voice, clock=self.clock,
                             wired_outputs=self.air.wired_outputs)
        self.addAsyncCleanup(self.air.shutdown)
        self.clock.advance(20)
        self.air.reconcile_on_boot()
        await self.air.tick()
        self.assertNotIn(("return-host-b", "radio_shift_prepare"), await self._try_returns())
        self.assertEqual(self._preparations(), [before])

    async def _book_successor(self, host):
        book = await self._operator("radio_shifts", {
            "action": "book", "channel": "main", "slot_index": 1, "host": host,
        })
        self.assertFalse(book.get("isError"), book)
        return book["structuredContent"]["result"]["shift"]["id"]

    async def test_incoming_shift_recovers_an_unsent_cue_when_a_cover_releases_between_ticks(self):
        self._handover_to()
        self.air.wired_outputs.discard("return-relief-e")
        self.store.configure_returns(self.config.station, self.air.wired_outputs)
        await self.air.tick()
        original, = self._preparations()
        replacement = await self._book_successor("relief-e")
        self.assertNotIn(("return-host-b", "radio_shift_prepare"), await self._try_returns())
        lost, = self._preparations()
        self.assertEqual(lost["terminal_error"], "superseded")
        release = await self._operator("radio_shifts", {"action": "release", "shift_id": replacement})
        self.assertFalse(release.get("isError"), release)
        self.clock.advance(2)
        await self.air.tick()
        self.assertIn(("return-host-b", "radio_shift_prepare"), await self._try_returns())
        restored, = self._preparations()
        self.assertEqual(restored["id"], original["id"])

    async def test_incoming_shift_reconfirming_the_same_presenter_does_not_repeat_the_cue(self):
        self._handover_to()
        await self.air.tick()
        self.assertIn(("return-host-b", "radio_shift_prepare"), await self._try_returns())
        await self._book_successor("host-b")
        self.clock.advance(1)
        await self.air.tick()
        self.assertNotIn(("return-host-b", "radio_shift_prepare"), await self._try_returns())
        self.assertEqual(len(self._preparations()), 1)

    async def _incoming_superseded_receipt(self, *, accepted):
        self._handover_to()
        await self.air.tick()
        original, = self._preparations()
        self.assertTrue(self.store.begin_signal_delivery(original))
        cover = await self._book_successor("relief-e")
        self.clock.advance(1)
        await self.air.tick()
        self.assertFalse(self.store.signal_pending(original["id"]))
        if accepted:
            self.store.mark_signal_delivered(original["id"], "late:accepted", self.clock())
        else:
            self.store.fail_signal(original["id"], self.clock(), terminal="rejected_or_unconfigured")
        await self._operator("radio_shifts", {"action": "release", "shift_id": cover})
        self.clock.advance(1)
        await self.air.tick()
        self.assertNotIn(("return-host-b", "radio_shift_prepare"), await self._try_returns())
        row = self._preparations()[0]
        self.assertEqual(row["id"], original["id"])
        if accepted:
            self.assertEqual(row["receipt_id"], "late:accepted")
        else:
            self.assertEqual(row["terminal_error"], "rejected_or_unconfigured")

    async def test_a_paused_preparation_mismatch_still_expires_at_handover(self):
        import patchbay_signal
        from signal_delivery import deliver_signal

        cut = self._handover_to()
        await self.air.tick()
        first, = self._preparations()

        async def pause(*_args, **_kwargs):
            await self._operator("radio_control", {"channel": "main", "command": "pause"})
            raise patchbay_signal.ReceiptMismatch

        with patch("signal_delivery.deliver", pause):
            await deliver_signal(self.air, self.root, 8935, "radio", first)
        self.assertTrue(self.store.signal_pending(first["id"]))
        self.assertEqual(self.store.receipt_mismatches_pending(self.air.receipt_current), 1)
        self.clock.now = cut
        self.assertEqual(self.store.receipt_mismatches_pending(self.air.receipt_current), 0)

    async def test_paused_receipt_mismatch_respects_a_new_successor_before_handover(self):
        import patchbay_signal
        from signal_delivery import deliver_signal

        self._handover_to()
        await self.air.tick()
        first, = self._preparations()
        with patch("signal_delivery.deliver", side_effect=patchbay_signal.ReceiptMismatch):
            await deliver_signal(self.air, self.root, 8935, "radio", first)
        await self._operator("radio_control", {"channel": "main", "command": "pause"})
        self.assertEqual(self.store.receipt_mismatches_pending(self.air.receipt_current), 1)
        await self._book_successor("relief-e")
        self.assertEqual(self.store.receipt_mismatches_pending(self.air.receipt_current), 0)
        self.assertTrue(self.store.signal_pending(first["id"]))

    async def test_paused_late_mismatch_follows_a_reinstated_successor_on_the_same_wire(self):
        import patchbay_signal
        from signal_delivery import deliver_signal

        self._handover_to()
        await self.air.tick()
        original, = self._preparations()
        cover = None

        async def delay(*_args, **_kwargs):
            nonlocal cover
            await self._operator("radio_control", {"channel": "main", "command": "pause"})
            cover = await self._book_successor("relief-e")
            raise patchbay_signal.ReceiptMismatch

        def pending():
            return self.store.receipt_mismatches_pending(self.air.receipt_current)

        with patch("signal_delivery.deliver", delay), self.assertNoLogs("radio.store", level="WARNING"):
            await deliver_signal(self.air, self.root, 8935, "radio", original)
            self.assertEqual(pending(), 0)
        await self._operator("radio_shifts", {"action": "release", "shift_id": cover})
        with self.assertLogs("radio.store", level="INFO") as logs:
            self.assertEqual(pending(), 1)
            self.clock.advance(3)
            self.assertEqual(await self._try_returns(), [])
            await self._operator("radio_control", {"channel": "main", "command": "resume"})
            self.assertEqual(pending(), 1)
            self.assertIn(("return-host-b", SignalKind.SHIFT_PREPARE), await self._try_returns())
            self.assertEqual(pending(), 0)
        sent, = self._preparations()
        self.assertEqual(sent["id"], original["id"])
        self.assertIsNotNone(sent["delivered_at"])
        self.assertEqual([r.levelname for r in logs.records], ["WARNING", "INFO"])

    async def test_incoming_shift_late_receipt_is_final_for_a_reinstated_successor(self):
        await self._incoming_superseded_receipt(accepted=True)

    async def test_incoming_shift_terminal_rejection_is_not_retried_on_release(self):
        await self._incoming_superseded_receipt(accepted=False)

    async def test_incoming_shift_does_not_page_the_current_presenter_or_an_unscheduled_hour(self):
        self._handover_to("host-a")
        await self.air.tick()
        self.assertFalse(self._preparations())
        self._handover_to(start=21)
        await self.air.tick()
        self.assertFalse(self._preparations())
        self._handover_to()
        self.store.set_mode(PlaybackMode.REHEARSAL, now=self.clock())
        await self.air.tick()
        self.assertFalse(self._preparations())

    async def test_incoming_shift_the_original_mic_is_not_a_fallback_route(self):
        self._handover_to()
        self.air.wired_outputs.discard("return-host-b")
        self.store.configure_returns(self.config.station, self.air.wired_outputs)
        await self.air.tick()
        self.assertFalse(self._preparations())
        self._arm_returns()
        await self.air.tick()
        original, = self._preparations()
        self.air.wired_outputs.discard("return-host-b")
        with patch("signal_delivery.deliver", return_value=("webhook:ok", False)) as send:
            await pump_signals_once(self.store, self.root, 8935, "radio", air=self.air)
        self.assertFalse(any(c.args[5] == "radio_shift_prepare" for c in send.call_args_list))
        self._arm_returns()
        self.clock.advance(2)
        self.assertIn(("return-host-b", "radio_shift_prepare"), await self._try_returns())
        sent, = self._preparations()
        self.assertEqual(sent["id"], original["id"])

    async def test_incoming_shift_revalidate_assignment_even_before_next_clock_tick(self):
        cut = self._handover_to()
        await self.air.tick()
        self.store.upsert_shift(channel="main", slot_start=cut, slot_end=cut + 7200, show_title="After Eight",
                                host="relief-e", now=self.clock())
        self.assertNotIn(("return-host-b", "radio_shift_prepare"), await self._try_returns())
        expired, = self._preparations()
        self.assertEqual(expired["terminal_error"], "superseded")

    async def test_incoming_shift_pending_invitation_grants_neither_cue_nor_microphone(self):
        from models import ShiftStatus
        cut = self._handover_to()
        self.store.upsert_shift(channel="main", slot_start=cut, slot_end=cut + 7200, show_title="After Eight",
                                host="relief-e", status=ShiftStatus.INVITED, now=self.clock())
        await self.air.tick()
        prep, = self._preparations()
        self.assertEqual(prep["return_binding"], "return-host-b")
        self.assertIsNone(self.air.active_shift("relief-e", self.clock()))

    async def test_incoming_shift_cancels_a_wake_when_the_new_slot_becomes_a_reading(self):
        self._handover_to()
        await self.air.tick()
        cfg = self.data_dir / "station.toml"
        self._write_station(cfg.read_text().replace('host = "host-b"\npanelists = ["guest-c"]',
                                                   'format = "reading"', 1))
        self.config.reload_strict()
        self.assertNotIn(("return-host-b", "radio_shift_prepare"), await self._try_returns())
        expired, = self._preparations()
        self.assertEqual(expired["terminal_error"], "superseded")

    async def test_incoming_shift_return_transmits_only_the_channel_and_schedule(self):
        import patchbay_signal
        cut = self._handover_to()
        await self.air.tick()
        event, = self._preparations()
        payloads = []

        class OfflineWebhook:
            returncode = 0

            async def communicate(_, data):
                request = json.loads(json.loads(data.decode().splitlines()[1].split(" = ", 1)[1]))
                payloads.append(request["payload"])
                return b"body\n403", b""

        with patch.object(patchbay_signal, "signing_key", return_value=b"k" * 32), \
             patch.object(patchbay_signal.shutil, "which", return_value="/usr/bin/curl"), \
             patch.object(patchbay_signal.asyncio, "create_subprocess_exec", return_value=OfflineWebhook()):
            await patchbay_signal.deliver(self.root, 8935, "radio", event["return_binding"], event["id"],
                                          event["kind"], context=json.loads(event["payload_json"]))
        self.assertEqual(payloads, [{"kind": "radio_shift_prepare", "channel": "main",
                                     "slot_start": cut, "slot_end": cut + 7200}])

    async def test_queued_return_waits_for_actual_question_playout(self):
        self._arm_returns()
        await self._keeper("host-a", "radio_speak", {
            "channel": "main", "text": "First line.", "consent": True,
        })
        asked = await self._keeper("host-a", "radio_speak", {
            "channel": "main", "text": "What did you hear?", "ask_guest": "guest-c", "consent": True,
        })
        self.assertFalse(asked.get("isError"), asked)
        call = ("return-guest-c", SignalKind.PANEL_ASK)
        self.assertNotIn(call, await self._try_returns())
        self.clock.advance(8)
        await self.air.tick()
        self.assertIn(call, await self._try_returns())
        self.assertNotIn(call, await self._try_returns())

    async def test_steer_cannot_wake_an_expired_guest_or_yesterdays_host_between_ticks(self):
        self._arm_returns()
        await self._keeper("host-a", "radio_speak", {
            "channel": "main", "text": "Tell me more.", "ask_guest": "guest-c", "consent": True,
        })
        self.clock.advance(self.config.station.panel_ask_timeout_seconds)
        self.assertNotIn(("return-guest-c", SignalKind.PANEL_ASK), await self._try_returns())
        self.assertFalse(self.store.db.execute(
            "SELECT 1 FROM signals WHERE kind=? AND terminal_error IS NULL", (SignalKind.PANEL_ASK,)
        ).fetchone())
        self.clock.advance(86400)
        await self.air.tick()
        self.clock.advance(86400)
        self.assertFalse(await self._try_returns())

    async def test_controller_recovery_retries_the_same_live_call_once_and_preserves_backoff(self):
        self._arm_returns()
        await self._keeper("host-a", "radio_play", {"channel": "main", "track_id": self.track["id"]})
        await self.air.tick()
        await self._try_returns()
        self.clock.advance(160)
        await self.air.tick()
        call, = [row["id"] for row in self.store.due_signals(self.clock())
                 if row["kind"] == SignalKind.BREAK_DUE and row["binding"] == "mic-host-a"]
        now = self.clock()
        other = self.store.enqueue_signal(binding="mic-host-a", kind=SignalKind.SCRIPT_CHANGES,
                                          dedup_key="other", now=now, payload={"channel": "main"})
        for _ in range(8):
            for sid in (call, other):
                self.store.fail_signal(sid, now)
        self.clock.advance(60)
        self.assertFalse(await self._try_returns())
        self.air.controller_attached()
        with patch("signal_delivery.deliver", return_value=(None, False)) as send:
            for _ in range(2):
                await pump_signals_once(self.store, self.root, 8935, "radio", air=self.air)
        send.assert_awaited_once()
        self.assertEqual(send.call_args.args[3:5], ("return-host-a", call))
        self.assertTrue(send.call_args.kwargs["retry"])
        self.assertEqual(self.store.db.execute("SELECT attempts FROM signals WHERE id=?", (call,)).fetchone()[0], 9)
        self.air.controller_attached()
        self.assertEqual(await self._try_returns(), [("return-host-a", SignalKind.BREAK_DUE)])
        self.air.controller_attached()
        self.assertFalse(await self._try_returns())
        self.assertTrue(self.store.signal_pending(other))
        self.assertFalse(self.store.signal_pending(call))

    async def test_controller_recovery_rechecks_guest_airtime_before_delivery(self):
        self._arm_returns()
        await self._keeper("host-a", "radio_speak", {
            "channel": "main", "text": "Tell me more.", "ask_guest": "guest-c", "consent": True,
        })
        row = self.store.db.execute("SELECT id FROM signals WHERE kind=?", (SignalKind.PANEL_ASK,)).fetchone()
        for _ in range(8):
            self.store.fail_signal(row["id"], self.clock())
        self.clock.advance(self.config.station.panel_ask_timeout_seconds)
        self.air.controller_attached()
        self.assertNotIn(("return-guest-c", SignalKind.PANEL_ASK), await self._try_returns())
        self.assertFalse(self.store.signal_pending(row["id"]))
        self.air.controller_attached()
        self.assertNotIn(("return-guest-c", SignalKind.PANEL_ASK), await self._try_returns())

    async def test_controller_recovery_respects_rehearsal_missing_outputs_and_rejection(self):
        self._arm_returns()
        await self.air.tick()
        call, = [r for r in self.store.due_signals(self.clock())
                 if r["kind"] == SignalKind.SHIFT_START and r["binding"] == "mic-host-a"]
        self.store.fail_signal(call["id"], self.clock())
        self.store.set_mode(PlaybackMode.REHEARSAL, now=self.clock())
        self.air.controller_attached()
        self.assertFalse(await self._try_returns())
        self.store.set_mode(PlaybackMode.LIVE, now=self.clock())
        self.air.wired_outputs.discard("return-host-a")
        self.assertNotIn(("return-host-a", SignalKind.SHIFT_START), await self._try_returns())
        self.assertTrue(self.store.signal_pending(call["id"]))
        self.air.wired_outputs.add("return-host-a")
        self.clock.advance(2)
        with patch("signal_delivery.deliver", return_value=(None, True)) as send:
            await pump_signals_once(self.store, self.root, 8935, "radio", air=self.air)
            self.assertIn(call["id"], [item.args[4] for item in send.call_args_list])
        self.air.controller_attached()
        self.assertNotIn(("return-host-a", SignalKind.SHIFT_START), await self._try_returns())
        self.assertFalse(self.store.signal_pending(call["id"]))

    async def test_controller_recovery_does_not_duplicate_an_outstanding_panel_receipt(self):
        self._arm_returns()
        await self._keeper("host-a", "radio_speak", {
            "channel": "main", "text": "Your opinion?", "ask_guest": "guest-c", "consent": True,
        })
        entered, release, retried = asyncio.Event(), asyncio.Event(), asyncio.Event()
        calls = []

        async def send(_ws, _port, _inst, binding, signal_id, kind, **kw):
            if kind == SignalKind.PANEL_ASK:
                calls.append((binding, signal_id, kw.get("retry", False)))
                if len(calls) == 1:
                    entered.set()
                    await release.wait()
                    return None, False
                retried.set()
            return "receipt-" + signal_id, False

        with patch("signal_delivery.deliver", send):
            task = asyncio.create_task(signal_loop(self.air, self.root, 8935, "radio"))
            try:
                await asyncio.wait_for(entered.wait(), 3)
                self.air.controller_attached()
                await asyncio.sleep(0)
                self.assertEqual(len(calls), 1)
                release.set()
                await asyncio.wait_for(retried.wait(), 3)
                self.assertEqual(calls, [("return-guest-c", calls[0][1], retry) for retry in (False, True)])
                self.assertFalse(self.store.signal_pending(calls[0][1]))
            finally:
                release.set()
                task.cancel()
                await asyncio.gather(task, return_exceptions=True)

    async def test_controller_recovery_keeps_a_late_receipt_and_the_failure_limit(self):
        self._arm_returns()
        await self.air.tick()
        cue = SignalKind.SHIFT_START
        call, = [r for r in self.store.due_signals(self.clock())
                 if r["kind"] == cue and r["binding"] == "mic-host-a"]
        for _ in range(MAX_SIGNAL_ATTEMPTS - 1):
            self.store.fail_signal(call["id"], self.clock())
        self.air.controller_attached()

        async def reconnect(_ws, _port, _inst, _binding, signal_id, _kind, **kw):
            self.air.controller_attached()
            if signal_id == call["id"]:
                return None, False
            return "late-" + signal_id, False

        with patch("signal_delivery.deliver", reconnect):
            await pump_signals_once(self.store, self.root, 8935, "radio", air=self.air)
        self.air.controller_attached()
        self.assertFalse(await self._try_returns())
        row = self.store.db.execute(
            "SELECT attempts, terminal_error FROM signals WHERE id=?", (call["id"],),
        ).fetchone()
        self.assertEqual(tuple(row), (MAX_SIGNAL_ATTEMPTS, "max_attempts"))
        self.assertTrue(self.store.db.execute(
            "SELECT 1 FROM signals WHERE kind=? AND delivered_at IS NOT NULL AND receipt_id='late-'||id",
            (cue,),
        ).fetchone())

    async def test_controller_recovery_rotates_a_timed_out_offer_before_the_next_tick(self):
        await self.air.tick()
        self.clock.advance(95)
        await self.air.tick()
        first, = self.store.open_standby_offers(channel="main")
        call, = [r for r in self.store.due_signals(self.clock())
                 if r["kind"] == SignalKind.STANDBY_OFFER
                 and json.loads(r["payload_json"])["offer_id"] == first["id"]]
        for _ in range(8):
            self.store.fail_signal(call["id"], self.clock())
        self.clock.advance(first["expires_at"] - self.clock())
        self.air.controller_attached()
        with patch("signal_delivery.deliver", return_value=("webhook:ok", False)) as send:
            await pump_signals_once(self.store, self.root, 8935, "radio", air=self.air)
            self.assertNotIn(call["id"], [c.args[4] for c in send.call_args_list])
        await self.air.tick()
        previous = self.store.get_standby_offer(first["id"])
        self.assertEqual((previous["state"], previous["decline_reason"]), ("expired", "timeout"))
        following, = self.store.open_standby_offers(channel="main")
        self.assertNotEqual(following["relief_host"], first["relief_host"])

    async def test_controller_recovery_between_selection_and_send_keeps_the_new_failure_delay(self):
        from patchbay_signal import NotSent
        from signal_delivery import _SignalDeliveries
        self._arm_returns()
        await self.air.tick()
        call, = [r for r in self.store.due_signals(self.clock())
                 if r["kind"] == SignalKind.SHIFT_START and r["binding"] == "mic-host-a"]
        for _ in range(MAX_SIGNAL_ATTEMPTS - 2):
            self.store.fail_signal(call["id"], self.clock())
        self.clock.advance(256)
        deliveries = _SignalDeliveries(asyncio.Event())
        self.addAsyncCleanup(deliveries.close)
        with patch("signal_delivery.deliver", side_effect=NotSent()) as send:
            await pump_signals_once(self.store, self.root, 8935, "radio", air=self.air, deliveries=deliveries)
            self.air.controller_attached()
            await asyncio.gather(*deliveries.jobs.values())
            deliveries.collect()
            await pump_signals_once(self.store, self.root, 8935, "radio", air=self.air)
        self.assertEqual([c.args[4] for c in send.call_args_list].count(call["id"]), 1)
        self.assertTrue(self.store.signal_pending(call["id"]))
        self.assertNotIn(call["id"], [r["id"] for r in self.store.due_signals(self.clock())])

    async def test_withdrawn_return_wire_holds_the_original_retry(self):
        self._arm_returns()
        await self.air.tick()
        self.air.wired_outputs.discard("return-host-a")
        cue = ("return-host-a", SignalKind.SHIFT_START)
        self.assertNotIn(cue, await self._try_returns())
        row = self.store.db.execute(
            "SELECT * FROM signals WHERE binding=? AND kind=?", ("mic-host-a", SignalKind.SHIFT_START),
        ).fetchone()
        self.assertIsNone(row["terminal_error"])
        self.assertEqual(row["attempts"], 0)
        self.air.wired_outputs.add("return-host-a")
        self.clock.advance(2)
        self.assertIn(cue, await self._try_returns())

    async def test_one_delivery_with_the_original_wire_across_reinstalls(self):
        from models import binding_id
        mic = binding_id("mic", "host-a")
        urgent = binding_id("return", "host-a")
        active = {mic, urgent}
        for initial, through, final, target in (
            (active, {mic}, active, urgent),
            ({mic}, active, {mic}, mic),
        ):
            def send(store, outputs):
                store.configure_returns(self.config.station, outputs)
                return store.enqueue_signal(
                    binding=mic, kind=SignalKind.BREAK_DUE, dedup_key=f"come-back:{target}",
                    payload={"channel": "main", "host": "host-a", "reason": "prepare_script"},
                    now=self.clock(),
                )
            event = send(self.store, initial)
            self.store.fail_signal(event, self.clock())
            self.clock.advance(3)
            reopened = RadioStore(self.state_dir)
            try:
                self.assertEqual(send(reopened, through), event)
                row, = reopened.due_signals(self.clock())
                self.assertEqual(row["attempts"], 1)
                self.assertEqual(row["binding"], mic)
                self.assertEqual(send(reopened, final), event)
                with patch("signal_delivery.deliver", return_value=("webhook:receipt", False)) as deliver:
                    await pump_signals_once(reopened, self.root, 8935, "radio", now=self.clock())
                    self.assertEqual([c.args[3:5] for c in deliver.call_args_list], [(target, event)])
                    self.assertEqual(send(reopened, through), event)
                    self.assertFalse(reopened.due_signals(self.clock()))
            finally:
                reopened.close()

    async def test_active_return_does_not_redirect_editorial_or_listener_work(self):
        self.store.configure_returns(self.config.station, {"mic-host-a", "return-host-a", "panel-guest-c"})
        for kind, reason, expected in (
            (SignalKind.BREAK_REMINDER, "pre_break_reminder", "return-host-a"),
            (SignalKind.BREAK_DUE, "idle", "mic-host-a"),
            (SignalKind.BREAK_DUE, "station_fill", "mic-host-a"),
            (SignalKind.BREAK_DUE, "panel_timeout", "return-host-a"),
            (SignalKind.BREAK_DUE, "panel_unavailable", "return-host-a"),
            (SignalKind.SHIFT_INVITE, "invite", "mic-host-a"),
            (SignalKind.NEWSROOM_BRIEF, "news_review", "mic-host-a"),
            (SignalKind.LISTENER_REQUEST, "request", "mic-host-a"),
        ):
            self.store.enqueue_signal(binding="mic-host-a", kind=kind, dedup_key=reason,
                                      payload={"host": "host-a", "reason": reason}, now=self.clock())
            with patch("signal_delivery.deliver", return_value=("webhook:ok", False)) as deliver:
                await pump_signals_once(self.store, self.root, 8935, "radio", now=self.clock())
                self.assertEqual([c.args[3] for c in deliver.call_args_list], [expected])

    async def test_onair_cable_targets_only_the_presenter_and_guest_with_live_work(self):
        self.air.wired_outputs = {
            "return-host-a", "mic-host-a", "mic-host-b", "return-guest-c", "panel-guest-c",
            "desk-news-ed", "requests",
        }
        self.store.configure_returns(self.config.station, self.air.wired_outputs)
        await self.air.tick()
        signals = self.store.due_signals(self.clock(), limit=50)
        starts = {row["return_binding"] or row["binding"] for row in signals if row["kind"] == SignalKind.SHIFT_START}
        self.assertEqual(starts, {"return-host-a", "mic-host-b"})
        self.assertFalse(any(row["return_binding"] for row in signals
                             if row["kind"] == SignalKind.BREAK_DUE))
        asked = await self._keeper("host-a", "radio_speak", {
            "channel": "main", "text": "Your thoughts?", "consent": True,
            "ask_guest": "guest-c", "question": "What stood out?",
        })
        self.assertFalse(asked.get("isError"), asked)
        await self.air.tick()
        invitations = [row for row in self.store.due_signals(self.clock(), limit=50)
                       if row["kind"] == SignalKind.PANEL_ASK]
        self.assertEqual([row["return_binding"] for row in invitations], ["return-guest-c"])
        reply = await self._keeper("guest-c", "radio_panel_reply", {
            "ask_id": asked["structuredContent"]["panel_ask"]["ask_id"],
            "decision": "decline", "reason": "Unavailable",
        })
        self.assertFalse(reply.get("isError"), reply)
        replies = [row for row in self.store.due_signals(self.clock(), limit=50)
                   if row["kind"] == SignalKind.PANEL_REPLY]
        self.assertEqual([row["return_binding"] for row in replies], ["return-host-a"])

    async def test_panel_timeout_gives_the_presenter_the_full_relief_window(self):
        asked = await self._keeper("host-a", "radio_speak", {
            "channel": "main", "text": "Your thoughts?", "consent": True,
            "ask_guest": "guest-c", "question": "What stood out?",
        })
        self.assertFalse(asked.get("isError"), asked)
        self.clock.advance(10)
        await self.air.tick()
        self.clock.advance(111)
        await self.air.tick()
        self.assertEqual(self.store.count_open_panel_asks("main"), 0)
        self.assertFalse(self.store.open_standby_offers(channel="main"))
        self.assertEqual(self.air.realtime_status()["channels"]["main"]["idle_seconds"], 0)
        self.clock.advance(90)
        await self.air.tick()
        self.assertTrue(self.store.open_standby_offers(channel="main"))

    async def test_stage_keeps_the_mic_but_still_reports_a_panel_timeout(self):
        asked = await self._keeper("host-a", "radio_speak", {
            "channel": "main", "text": "A question", "consent": True, "ask_guest": "guest-c",
        })
        ask_id = asked["structuredContent"]["panel_ask"]["ask_id"]
        self.clock.advance(100)
        await self.air.tick()
        cue = await self._keeper("host-a", "radio_cue", {
            "channel": "main", "mode": "talk_show", "title": "Live", "duration": 130,
        })
        self.assertFalse(cue.get("isError"), cue)
        self.clock.advance(21)
        await self.air.tick()
        notices = [json.loads(s["payload_json"]) for s in self.store.due_signals(self.clock())
                   if s["kind"] == SignalKind.BREAK_DUE]
        self.assertEqual([n["panel_missed"]["ask_id"] for n in notices if n["reason"] == "panel_timeout"], [ask_id])
        self.clock.advance(100)
        await self.air.tick()
        self.assertFalse(self.store.open_standby_offers(channel="main"))
        self.assertEqual(self.air.realtime_status()["channels"]["main"]["idle_seconds"], 0)

    async def test_expired_guest_notifies_host_while_another_invite_keeps_the_booth(self):
        async def ask(guest):
            response = await self._keeper("host-a", "radio_speak", {
                "channel": "main", "text": "What stood out?", "consent": True, "ask_guest": guest,
            })
            return response["structuredContent"]["panel_ask"]["ask_id"]

        first = await ask("guest-c")
        self.clock.advance(100)
        await self.air.tick()
        second = await ask("guest-d")
        self.clock.advance(21)
        await self.air.tick()
        notices = [json.loads(s["payload_json"]) for s in self.store.due_signals(self.clock())
                   if s["kind"] == SignalKind.BREAK_DUE]
        self.assertEqual([n["panel_missed"]["ask_id"] for n in notices if n["reason"] == "panel_timeout"], [first])
        self.clock.advance(90)
        await self.air.tick()
        self.assertEqual(self.store.get_panel_ask(second)["state"], AskState.OPEN)
        self.assertFalse(self.store.open_standby_offers(channel="main"))
        self.assertEqual(self.air.realtime_status()["channels"]["main"]["idle_seconds"], 0)
        self.clock.advance(10)
        await self.air.tick()
        self.assertFalse(self.store.open_standby_offers(channel="main"))
        self.clock.advance(90)
        await self.air.tick()
        self.assertTrue(self.store.open_standby_offers(channel="main"))

    async def test_slot_change_restarts_idle_timing_even_for_the_same_host(self):
        self._write_station(STATION_TOML.replace('end_hour = 20', 'end_hour = 19', 1).replace(
            '[[channels]]\nid = "lounge"', '''[[channels.shows]]
index = 1
start_hour = 19
end_hour = 20
title = "Second hour"
host = "host-a"

[[channels]]
id = "lounge"''',
        ))
        self.config.reload_strict()
        self.clock.now = datetime(2026, 12, 13, 18, 58, tzinfo=ZoneInfo("Asia/Seoul")).timestamp()
        await self.air.tick()
        self.clock.advance(120)
        await self.air.tick()
        self.assertEqual(self.air.realtime_status()["channels"]["main"]["idle_seconds"], 0)
        self.assertFalse(self.store.open_standby_offers(channel="main"))

    async def test_stage_cue_closes_standby_before_reply_and_starts_fresh_after_airtime(self):
        await self.air.tick()
        self.clock.advance(95)
        await self.air.tick()
        offer = self.store.open_standby_offers(channel="main")[0]
        cue = await self._keeper("host-a", "radio_cue", {
            "channel": "main", "mode": "talk_show", "title": "At the festival", "duration": 110,
        })
        self.assertFalse(cue.get("isError"), cue)
        self.assertEqual(self.store.get_standby_offer(offer["id"])["state"], StandbyState.CANCELLED)
        self.clock.advance(100)
        await self.air.tick()
        self.assertFalse(self.store.open_standby_offers(channel="main"))
        self.clock.advance(11)
        await self.air.tick()
        self.assertEqual(self.air.realtime_status()["channels"]["main"]["idle_seconds"], 0)
        self.assertFalse(self.store.open_standby_offers(channel="main"))

    async def test_only_a_fresh_stage_cue_counts_as_a_host_response(self):
        args = {"channel": "main", "mode": "talk_show", "title": "At the festival",
                "duration": 12, "request_id": "stage-one"}
        await self.air.tick()
        self.clock.advance(95)
        await self.air.tick()
        first = await self._keeper("host-a", "radio_cue", args)
        self.assertFalse(first["structuredContent"]["cue"]["duplicate"])
        metrics = self.air.realtime_status()
        self.assertEqual(metrics["last_host_latency"].get("host-a"), 95)
        self.assertEqual(metrics["channels"]["main"]["adaptive_pre_break_seconds"], 140)

        self.clock.advance(15)
        await self.air.tick()
        self.clock.advance(110)
        await self.air.tick()
        offer = self.store.open_standby_offers(channel="main")[0]
        duplicate = await self._keeper("host-a", "radio_cue", args)
        self.assertTrue(duplicate["structuredContent"]["cue"]["duplicate"])
        self.assertEqual(self.store.get_standby_offer(offer["id"])["state"], StandbyState.OPEN)
        self.assertEqual(self.air.realtime_status()["last_host_latency"]["host-a"], 95)
        self.clock.advance(10)
        await self._keeper("host-a", "radio_cue", {**args, "request_id": "stage-two"})
        self.assertEqual(self.air.realtime_status()["last_host_latency"]["host-a"], 120)
        self.assertEqual(self.store.get_standby_offer(offer["id"])["state"], StandbyState.CANCELLED)

    async def test_stage_response_after_a_long_pause_uses_only_the_new_wake(self):
        await self.air.tick()
        self.clock.advance(80)
        await self._operator("radio_control", {"channel": "main", "command": "pause"})
        self.clock.advance(600)
        await self._operator("radio_control", {"channel": "main", "command": "resume"})
        self.assertFalse(self.store.open_standby_offers(channel="main"))
        self.clock.advance(12)
        await self._keeper("host-a", "radio_cue", {"channel": "main", "mode": "talk_show", "title": "Back"})
        self.assertEqual(self.air.realtime_status()["last_host_latency"].get("host-a"), 12)

    async def test_adaptive_lookahead_and_mid_window_reminder(self):
        # Play a 260s track on main
        await self._keeper("host-a", "radio_play", {"channel": "main", "track_id": self.track["id"]})
        await self.air.tick()
        cur = self.store.current_segment("main")
        self.assertIsNotNone(cur)
        self.assertEqual(cur["kind"], SegmentKind.TRACK.value)

        # Advance to 100s remaining (inside base pre_break_seconds=120) -> BREAK_DUE fires for main
        self.clock.advance(160)
        await self.air.tick()
        sigs = self.store.due_signals(self.clock(), limit=20)
        pre_sigs = [
            s for s in sigs
            if s["kind"] == SignalKind.BREAK_DUE.value and json.loads(s["payload_json"]).get("channel") == "main"
        ]
        self.assertEqual(len(pre_sigs), 1)
        self.assertEqual(json.loads(pre_sigs[0]["payload_json"])["adaptive_lead_seconds"], 120)

        # Advance 65s (>= break_reminder_seconds=60, 35s remaining > 5s) -> BREAK_REMINDER fires once
        self.clock.advance(65)
        await self.air.tick()
        sigs2 = self.store.due_signals(self.clock(), limit=20)
        rem_sigs = [s for s in sigs2 if s["kind"] == SignalKind.BREAK_REMINDER.value]
        self.assertEqual(len(rem_sigs), 1)
        rem_payload = json.loads(rem_sigs[0]["payload_json"])
        self.assertEqual(rem_payload["reason"], "pre_break_reminder")
        self.assertGreaterEqual(rem_payload["elapsed_since_wake_seconds"], 60)

        # Tick again: reminder must NOT duplicate for the same track
        self.clock.advance(5)
        await self.air.tick()
        rem_sigs_again = [s for s in self.store.due_signals(self.clock(), limit=20) if s["kind"] == SignalKind.BREAK_REMINDER.value]
        self.assertEqual(len(rem_sigs_again), 1)

        # Now host responds after 165s total wake latency (simulate slow host on second response)
        # First response elapsed = 70s -> EMA = 70s -> lead = max(120, 70+45=115) = 120
        await self._keeper("host-a", "radio_speak", {
            "channel": "main",
            "text": "돌아왔습니다! 다음 곡 가볼게요.",
            "consent": True,
            "track_id": self.track["id"],
        })
        rt = self.air.realtime_status()
        self.assertIn("host-a", rt["host_latency_ema"])
        self.assertAlmostEqual(rt["host_latency_ema"]["host-a"], 70.0, delta=1.0)

        # Simulate a slow wake (210s response) inside the SAME slot -> EMA rises -> adaptive lead expands above 120 up to 240
        _, slot_s, _ = self.config.station.channel("main").current_show(self.clock(), self.config.station.tz())
        self.air._pending_wake_at[("main", "host-a")] = (slot_s, self.clock() - 210.0)
        self.air.record_host_response("main", "host-a", self.clock(), slot_start=slot_s)
        self.air._pending_wake_at[("main", "host-a")] = (slot_s, self.clock() - 210.0)
        self.air.record_host_response("main", "host-a", self.clock(), slot_start=slot_s)
        lead_after = self.air.adaptive_pre_break_seconds("host-a", self.config.station)
        self.assertGreater(lead_after, 120.0)
        self.assertLessEqual(lead_after, 240.0)

        # P2-5 regression: stale wake from a different slot must NOT poison EMA
        ema_before = self.air.realtime_status()["host_latency_ema"]["host-a"]
        self.air._pending_wake_at[("main", "host-a")] = (slot_s - 7200, self.clock() - 5000.0)
        self.assertIsNone(self.air.record_host_response("main", "host-a", self.clock(), slot_start=slot_s))
        self.assertEqual(self.air.realtime_status()["host_latency_ema"]["host-a"], ema_before)

    async def test_auto_dj_triggers_local_play_action(self):
        # Enable auto_dj on station.toml
        self._write_station(STATION_TOML.replace("auto_dj_enabled = false", "auto_dj_enabled = true"))
        self.config.reload_strict()
        played_segments: list[dict] = []

        async def _fake_play(seg: dict, _audio_dir: Path):
            played_segments.append(seg)

        self.local.enabled = True
        self.local.play_segment_async = _fake_play  # type: ignore[method-assign]
        await self.air.tick()
        self.clock.advance(15)
        await self.air.tick()
        self.assertEqual(len(played_segments), 1)
        self.assertEqual(played_segments[0]["kind"], SegmentKind.TRACK.value)
        self.assertEqual(played_segments[0]["speaker"], "station")

    async def test_three_way_panel_callout_routing_and_guards(self):
        # Host invites guest-c on main (both guest-c and guest-d are on-shift panelists)
        speak_res = await self._keeper("host-a", "radio_speak", {
            "channel": "main",
            "text": "찰리 씨, 오늘 오프닝 주제 어떻게 보세요?",
            "consent": True,
            "ask_guest": "guest-c",
            "question": "오늘 오프닝 주제 어떻게 보세요?",
        })
        self.assertFalse(speak_res.get("isError", False))
        ask = speak_res["structuredContent"]["panel_ask"]
        ask_id = ask["ask_id"]
        thread_id = ask["thread_id"]

        # guest-c inspects inbox -> sees co_panelists=[guest-d] and thread_participants
        inbox = (await self._keeper("guest-c", "radio_inbox", {}))["structuredContent"]
        self.assertEqual(len(inbox["questions"]), 1)
        q0 = inbox["questions"][0]
        self.assertEqual([p["handle"] for p in q0["co_panelists"]], ["guest-d"])
        self.assertEqual(q0["ask_id"], ask_id)
        self.assertEqual([p["handle"] for p in q0["thread_participants"]], ["host-a", "guest-c"])

        # Negative guards on callout_guest
        bad_decline = await self._keeper("guest-c", "radio_panel_reply", {
            "ask_id": ask_id, "decision": "decline", "callout_guest": "guest-d",
        })
        self.assertTrue(bad_decline.get("isError"))

        bad_self = await self._keeper("guest-c", "radio_panel_reply", {
            "ask_id": ask_id, "decision": "accept", "consent": True,
            "text": "내 자신 호출", "callout_guest": "guest-c",
        })
        self.assertTrue(bad_self.get("isError"))

        bad_host = await self._keeper("guest-c", "radio_panel_reply", {
            "ask_id": ask_id, "decision": "accept", "consent": True,
            "text": "호스트 호출", "callout_guest": "host-a",
        })
        self.assertTrue(bad_host.get("isError"))

        # guest-c accepts and passes the mic to guest-d via typed callout_guest
        rep = await self._keeper("guest-c", "radio_panel_reply", {
            "ask_id": ask_id,
            "decision": "accept",
            "consent": True,
            "text": "저는 인트로 베이스가 핵심이라 봐요. 델타 씨 생각도 궁금하네요!",
            "callout_guest": "guest-d",
        })
        self.assertFalse(rep.get("isError", False))
        self.assertEqual(rep["structuredContent"]["callout_guest"], "guest-d")

        # The host can continue this exact exchange with the named guest.
        sigs = self.store.due_signals(self.clock(), limit=20)
        reply_sigs = [s for s in sigs if s["kind"] == SignalKind.PANEL_REPLY.value]
        self.assertEqual(len(reply_sigs), 1)
        rp = json.loads(reply_sigs[0]["payload_json"])
        self.assertEqual(rp["called_by"], "guest-c")
        self.assertEqual(rp["callout_guest"], "guest-d")
        self.assertEqual(rp["callout_credit"], "Panel Delta")
        self.assertEqual((rp["ask_id"], rp["thread_id"]), (ask_id, thread_id))

        # radio_status exposes pending_panel_callout for host-a
        st_payload = (await self._keeper("host-a", "radio_status", {"channel": "main"}))["structuredContent"]
        callout = st_payload["channel"]["pending_panel_callout"]
        self.assertIsNotNone(callout)
        self.assertEqual(callout["called_by"], "guest-c")
        self.assertEqual(callout["callout_guest"], "guest-d")
        self.assertEqual(callout["suggested_call"]["ask_guest"], "guest-d")
        bystander = await self._keeper("guest-d", "radio_status", {"channel": "main"})
        self.assertIsNone(bystander["structuredContent"]["channel"]["pending_panel_callout"])
        self.assertEqual(callout["suggested_call"]["thread_id"], thread_id)

        # Host follows up on the SAME thread_id inviting guest-d -> pending_panel_callout clears!
        self.clock.advance(10)
        follow = await self._keeper("host-a", "radio_speak", {
            "channel": "main",
            "text": "찰리 씨가 델타 씨에게 공을 넘겼네요! 델타 씨, 어떻게 보세요?",
            "consent": True,
            "thread_id": thread_id,
            "ask_guest": "guest-d",
            "question": "인트로 베이스에 대해 어떻게 보세요?",
        })
        self.assertFalse(follow.get("isError", False))
        st_after = (await self._keeper("host-a", "radio_status", {"channel": "main"}))["structuredContent"]
        self.assertIsNone(st_after["channel"]["pending_panel_callout"])

        # A question becomes visible to the invited guest at its actual start.
        self.assertFalse((await self._keeper("guest-d", "radio_inbox", {}))["structuredContent"]["questions"])
        target = follow["structuredContent"]["voice_segment"]["id"]
        for _ in range(3):
            playing = self.store.current_segment("main")
            if playing["id"] == target:
                break
            self.clock.advance(playing["ends_at"] - self.clock())
            await self.air.tick()
        self.assertEqual(self.store.current_segment("main")["id"], target)
        # guest-d sees all 3 participants in thread_participants & full thread history
        d_inbox = (await self._keeper("guest-d", "radio_inbox", {}))["structuredContent"]
        self.assertEqual(len(d_inbox["questions"]), 1)
        self.assertEqual(
            [p["handle"] for p in d_inbox["questions"][0]["thread_participants"]],
            ["host-a", "guest-c", "guest-d"],
        )
        self.assertGreaterEqual(len(d_inbox["questions"][0]["thread_history"]), 3)

    async def test_same_tick_callout_survives_an_already_queued_song_but_not_a_later_host_turn(self):
        turn = await self._keeper("host-a", "radio_speak", {
            "channel": "main", "text": "What do you hear?", "consent": True,
            "ask_guest": "guest-c", "track_id": self.track["id"],
        })
        ask = turn["structuredContent"]["panel_ask"]
        reply = await self._keeper("guest-c", "radio_panel_reply", {
            "ask_id": ask["ask_id"], "decision": "accept", "consent": True,
            "text": "The bass. What about you?", "callout_guest": "guest-d",
        })
        self.assertFalse(reply.get("isError"))
        status = await self._keeper("host-a", "radio_status", {"channel": "main"})
        callout = status["structuredContent"]["channel"]["pending_panel_callout"]
        self.assertIsNotNone(callout)
        self.assertEqual(callout["suggested_call"]["ask_guest"], "guest-d")
        self.assertEqual(callout["thread_id"], ask["thread_id"])
        self.assertEqual([s["kind"] for s in self.store.queued_segments("main")], ["voice", "track"])

        # A real host turn admitted later should clear the callout even at the same timestamp.
        resumed = await self._keeper("host-a", "radio_speak", {
            "channel": "main", "text": "On to our next story.", "consent": True,
        })
        self.assertFalse(resumed.get("isError"))
        status = await self._keeper("host-a", "radio_status", {"channel": "main"})
        self.assertIsNone(status["structuredContent"]["channel"]["pending_panel_callout"])

    def _issue_question(self, thread=None):
        question = self.store.enqueue_segment(
            kind=SegmentKind.VOICE, speaker="host-a", duration=1,
            thread_id=thread or os.urandom(8).hex(), now=self.clock())
        return self.store.create_panel_ask(
            guest="guest-c", prompt="Your take?", ask_segment_id=question["id"], now=self.clock())

    def _answer_with_callout(self, ask):
        reply = self.store.enqueue_segment(
            kind=SegmentKind.VOICE, speaker="guest-c", is_panel=True, duration=1, now=self.clock())
        self.assertTrue(self.store.resolve_panel_ask(
            ask["id"], AskState.ANSWERED, reply_segment_id=reply["id"],
            callout_guest="guest-d", now=self.clock()))

    def test_tied_callouts_use_the_latest_reply_across_threads(self):
        first = self._issue_question()
        self._answer_with_callout(first)
        self._answer_with_callout(self._issue_question(first["thread_id"]))
        latest = self._issue_question()
        self._answer_with_callout(latest)
        callout = self.store.latest_panel_callout("main")
        self.assertIsNotNone(callout)
        self.assertEqual(callout["ask_id"], latest["id"])

    def test_out_of_order_answers_cannot_revive_an_earlier_turn_in_one_thread(self):
        first = self._issue_question()
        latest = self._issue_question(first["thread_id"])
        self._answer_with_callout(latest)
        self._answer_with_callout(first)
        callout = self.store.latest_panel_callout("main")
        self.assertIsNotNone(callout)
        self.assertEqual(callout["ask_id"], latest["id"])

    async def test_callout_excludes_booked_shift_hosts(self):
        # Book guest-d onto lounge for the current 18-20 slot (via operator) -> guest-d is busy hosting lounge!
        op_book = await self._operator("radio_shifts", {
            "action": "book", "channel": "lounge", "host": "guest-d", "slot_index": 0,
        })
        self.assertEqual(op_book["structuredContent"]["status"], "failed_before_effect")
        # guest-d is not in hosts -> book host-b's slot only if host; add guest-d as host on station.toml to test shift exclusion
        self._write_station(STATION_TOML.replace('hosts = ["host-a", "host-b"]', 'hosts = ["host-a", "host-b", "guest-d"]'))
        self.config.reload_strict()
        booked = await self._operator("radio_shifts", {
            "action": "book", "channel": "lounge", "host": "guest-d", "slot_index": 0,
        })
        self.assertEqual(booked["structuredContent"]["status"], "confirmed")

        speak_res = await self._keeper("host-a", "radio_speak", {
            "channel": "main", "text": "찰리 씨 안녕하세요!", "consent": True,
            "ask_guest": "guest-c", "question": "어떻게 보세요?",
        })
        ask_id = speak_res["structuredContent"]["panel_ask"]["ask_id"]
        # guest-d is actively hosting lounge via booked shift -> excluded from co_panelists and refused as callout_guest!
        inbox = (await self._keeper("guest-c", "radio_inbox", {}))["structuredContent"]
        self.assertEqual([p["handle"] for p in inbox["questions"][0]["co_panelists"]], [])
        busy_callout = await self._keeper("guest-c", "radio_panel_reply", {
            "ask_id": ask_id, "decision": "accept", "consent": True,
            "text": "델타 씨 나와주세요!", "callout_guest": "guest-d",
        })
        self.assertTrue(busy_callout.get("isError"))

    async def test_standby_slot_rollover_preauth_guard_and_auto_dj_failover(self):
        # Enable Auto-DJ and trigger standby failover even while Auto-DJ fills air
        self._write_station(STATION_TOML.replace("auto_dj_enabled = false", "auto_dj_enabled = true"))
        self.config.reload_strict()
        await self.air.tick()
        self.clock.advance(15)
        await self.air.tick()  # Auto-DJ starts 260s track on main
        cur = self.store.current_segment("main")
        self.assertIsNotNone(cur)
        self.assertTrue(cur["is_fill"])

        # Advance into pre_break window (160s elapsed > standby_failover_seconds=90, 100s remaining <= 120)
        self.clock.advance(160)
        await self.air.tick()
        offers = self.store.open_standby_offers(channel="main", active_at=self.clock())
        self.assertEqual(len(offers), 1)
        offer = offers[0]
        self.assertEqual(offer["relief_host"], "relief-e")

        # P1-4 pre-auth DB guard: unauthorized caller on expired offer must NOT mutate DB state
        self.clock.advance(125)  # past expires_at (120s)
        unauth_exp = await self._keeper("guest-c", "radio_standby_reply", {
            "offer_id": offer["id"], "decision": "decline",
        })
        self.assertTrue(unauth_exp.get("isError"))
        self.assertEqual(self.store.get_standby_offer(offer["id"])["state"], StandbyState.OPEN.value)

        # Show rollover (18-20 -> 20-22) cancels open standby offers and prevents stale-slot hijack
        ts_1959 = datetime(2026, 12, 13, 19, 59, 0, tzinfo=ZoneInfo("Asia/Seoul")).timestamp()
        self.clock.now = ts_1959
        await self.air.tick()
        offer_late = self.store.create_standby_offer(
            channel="main",
            slot_start=int(datetime(2026, 12, 13, 18, 0, 0, tzinfo=ZoneInfo("Asia/Seoul")).timestamp()),
            primary_host="host-a",
            relief_host="relief-e",
            expires_at=ts_1959 + 180.0,
            now=ts_1959,
        )
        # Roll clock to 20:00:10 (outside 18-20 slot) -> standby_reply must refuse even before tick!
        self.clock.now = ts_1959 + 70.0
        stale_accept = await self._keeper("relief-e", "radio_standby_reply", {
            "offer_id": offer_late["id"], "decision": "accept", "consent": True, "text": "지난 쇼 대타",
        })
        self.assertTrue(stale_accept.get("isError"))
        await self.air.tick()
        self.assertEqual(self.store.get_standby_offer(offer_late["id"])["state"], StandbyState.CANCELLED.value)

    async def test_standby_skips_a_guest_who_owes_a_panel_answer_until_it_is_resolved(self):
        self._write_station(STATION_TOML.replace(
            'standby_hosts = ["relief-e"]', 'standby_hosts = ["guest-c", "relief-e"]',
        ))
        asked = await self._keeper("host-a", "radio_speak", {
            "channel": "main", "ask_guest": "guest-c", "text": "Which scene?", "consent": True,
        })
        self.assertFalse(asked.get("isError"), asked)
        self.clock.advance(95)
        await self.air.tick()
        self.assertEqual(self.store.count_open_panel_asks("main"), 1)
        offers = self.store.open_standby_offers(channel="lounge")
        self.assertEqual([o["relief_host"] for o in offers], ["relief-e"])
        inbox = (await self._keeper("guest-c", "radio_inbox", {}))["structuredContent"]
        self.assertEqual(inbox["standby_offers"], [])
        declined = await self._keeper("guest-c", "radio_panel_reply", {
            "ask_id": inbox["questions"][0]["ask_id"], "decision": "decline",
        })
        self.assertFalse(declined.get("isError"), declined)
        self.clock.advance(125)
        await self.air.tick()
        self.assertIn("guest-c", self.store.open_standby_relief_hosts(now=self.clock()))

    async def test_stopping_the_channel_withdraws_queued_questions_and_releases_the_guest(self):
        self.air.wired_outputs.add("panel-guest-c")
        self.air.prepare_panel = True
        self._write_station(STATION_TOML.replace(
            'standby_hosts = ["relief-e"]', 'standby_hosts = ["guest-c"]',
        ))
        await self._keeper("host-a", "radio_play", {"channel": "main", "track_id": self.track["id"]})
        self.clock.advance(1)
        asked = await self._keeper("host-a", "radio_speak", {
            "channel": "main", "ask_guest": "guest-c", "text": "Which scene?", "consent": True,
        })
        self.assertFalse(asked.get("isError"), asked)
        ask_id = asked["structuredContent"]["panel_ask"]["ask_id"]
        self.assertEqual(self.store.get_panel_ask(ask_id)["state"], AskState.OPEN)
        self.assertEqual(self.store.current_segment("main")["kind"], SegmentKind.TRACK)

        other = self.store.enqueue_signal(
            binding="panel-guest-d", kind=SignalKind.PANEL_ASK, now=self.clock(),
            dedup_key="other-channel", payload={"channel": "lounge", "ask_id": "other"},
        )

        def queued_asks():
            return {item["id"] for item in self.store.due_signals(self.clock())
                    if item["kind"] == SignalKind.PANEL_ASK}

        pending, = [s["id"] for s in self.store.due_signals(self.clock(), prepare_panel=True)
                    if s["kind"] == SignalKind.PANEL_ASK and json.loads(s["payload_json"])["ask_id"] == ask_id]
        self.assertTrue(self.store.signal_pending(pending))
        self.assertEqual(queued_asks(), {other})
        self.clock.advance(1)
        stopped = await self._keeper("host-a", "radio_control", {"channel": "main", "command": "stop"})
        self.assertFalse(stopped.get("isError"), stopped)
        self.assertFalse(self.store.signal_pending(pending))
        self.assertEqual(queued_asks(), {other})
        self.assertEqual(self.store.get_panel_ask(ask_id)["state"], AskState.WITHDRAWN)
        self.clock.advance(93)
        await self.air.tick()
        self.assertEqual([o["relief_host"] for o in self.store.open_standby_offers(channel="lounge")], ["guest-c"])
        late = await self._keeper("guest-c", "radio_panel_reply", {
            "ask_id": ask_id, "decision": "accept", "consent": True, "text": "A late answer.",
        })
        self.assertTrue(late.get("isError"), late)
        self.assertFalse(any(s["is_panel"] for s in self.store.queued_segments("main")))

    async def test_standby_ignores_questions_on_disabled_and_removed_channels(self):
        self._write_station(STATION_TOML.replace(
            'standby_hosts = ["relief-e"]', 'standby_hosts = ["guest-c", "relief-e"]',
        ).replace('id = "lounge"', 'id = "lounge"\nenabled = false'))
        for channel in ("lounge", "retired"):
            line = self.store.enqueue_segment(channel=channel, kind=SegmentKind.VOICE, speaker="host-b",
                                              thread_id=channel, duration=6, now=self.clock())
            self.store.create_panel_ask(
                ask_segment_id=line["id"], guest="guest-c", prompt="Left open", now=self.clock(),
            )
        await self.air.tick()
        self.clock.advance(95)
        await self.air.tick()
        self.assertEqual(self.store.open_standby_offers(channel="main")[0]["relief_host"], "guest-c")

    async def test_standby_at_other_channels_question_deadline_does_not_depend_on_tick_order(self):
        self._write_station(STATION_TOML.replace(
            'standby_hosts = ["relief-e"]', 'standby_hosts = ["guest-c", "relief-e"]',
        ))
        asked = await self._keeper("host-b", "radio_speak", {
            "channel": "lounge", "ask_guest": "guest-c", "text": "Which scene?", "consent": True,
        })
        self.assertFalse(asked.get("isError"), asked)
        self.clock.advance(self.config.station.panel_ask_timeout_seconds)
        await self.air.tick()
        self.assertEqual(self.store.open_standby_offers(channel="main")[0]["relief_host"], "guest-c")
        self.assertEqual(self.store.count_open_panel_asks("lounge"), 0)

    async def _accept_main_relief(self):
        offer, = self.store.open_standby_offers(channel="main")
        reply = await self._keeper("relief-e", "radio_standby_reply", {
            "offer_id": offer["id"], "decision": "accept", "consent": True,
            "text": "잠깐 인사드려요. {song} 같이 들어요.", "track_id": self.track["id"],
        })
        self.assertFalse(reply.get("isError"), reply)
        return reply["structuredContent"]

    async def test_a_relief_host_uses_server_linked_recordings_without_manual_field(self):
        apple = "apple:1440857781"
        self.store.upsert_track(track_id=apple, source=TrackSource.APPLE_MUSIC, artist="Test Artist",
                                title="Test Anthem", seconds=260, isrc="USTEST260001")
        self.store.link_recordings("isrc:USTEST260001", [self.track["id"], apple], isrc="USTEST260001")
        await self.air.tick()
        self.clock.advance(95)
        await self.air.tick()
        offer, = self.store.open_standby_offers(channel="main")
        rejected = await self._keeper("relief-e", "radio_standby_reply", {
            "offer_id": offer["id"], "decision": "accept", "consent": True,
            "text": "잠깐 인사드려요. {song} 같이 들어요.", "track_id": self.track["id"],
            "same_recording": [apple]})
        self.assertTrue(rejected.get("isError"), rejected)
        reply = await self._keeper("relief-e", "radio_standby_reply", {
            "offer_id": offer["id"], "decision": "accept", "consent": True,
            "text": "잠깐 인사드려요. {song} 같이 들어요.", "track_id": self.track["id"]})
        self.assertFalse(reply.get("isError"), reply)
        self.assertNotIn("same_recording", reply["structuredContent"])
        alts = [t["id"] for t, _ in self.store.other_recordings(self.track, self.config.recording_access)]
        self.assertEqual(alts, [apple])

    async def test_accepted_relief_stays_busy_through_intro_and_track(self):
        await self.air.tick()
        self.clock.advance(95)
        await self.air.tick()
        reply = await self._accept_main_relief()
        first, = self.store.open_standby_offers(channel="lounge")
        await self._keeper("guest-c", "radio_standby_reply", {"offer_id": first["id"], "decision": "decline"})
        self.clock.advance(2)
        await self.air.tick()
        second, = self.store.open_standby_offers(channel="lounge")
        self.assertEqual(second["relief_host"], "guest-d")
        self.assertEqual(self.store.current_segment("main")["id"], reply["voice_segment"]["id"])
        self.clock.advance(6)
        await self.air.tick()
        song = self.store.current_segment("main")
        self.assertEqual(song["id"], reply["track_segment"]["id"])
        self.clock.advance(120)
        await self.air.tick()
        self.assertEqual(self.air.standby_offers(self.clock(), channel="lounge"), [])
        self.clock.now = song["ends_at"]
        self.assertNotIn("relief-e", self.air.busy_hosts(self.config.station, self.clock(), "lounge"))
        await self.air.tick()
        released, = self.store.open_standby_offers(channel="lounge")
        self.assertEqual(released["relief_host"], "relief-e")

    async def test_stale_relief_offer_rechecked_after_synthesis_and_before_delivery(self):
        await self.air.tick()
        self.clock.advance(95)
        await self.air.tick()
        ch = self.config.station.channel("lounge")
        first, = self.store.open_standby_offers(channel=ch.id)
        self.store.cancel_open_standby_offers(ch.id, now=self.clock())
        # Replay an invitation issued on an older station while its reply is being rendered.
        old = self.store.create_standby_offer(
            channel=ch.id, slot_start=first["slot_start"], primary_host="host-b", relief_host="relief-e",
            programme_key=first["programme_key"], expires_at=first["expires_at"], now=self.clock(),
        )
        synth = self.voice.synthesize

        async def accept_elsewhere(speaker, words, **kwargs):
            if "lounge" in words:
                await self._accept_main_relief()
            return await synth(speaker, words, **kwargs)

        args = {"offer_id": old["id"], "decision": "accept", "consent": True, "text": "Hello lounge"}
        with patch.object(self.voice, "synthesize", side_effect=accept_elsewhere):
            refused = await self._keeper("relief-e", "radio_standby_reply", args)
        self.assertTrue(refused.get("isError"), refused)
        self.assertEqual(len(self.voice.calls), 2)
        self.assertFalse(self.air.standby_current(old, self.clock()))
        self.assertEqual(self.air.standby_offers(self.clock(), relief_host="relief-e"), [])
        again = await self._keeper("relief-e", "radio_standby_reply", args)
        self.assertTrue(again.get("isError"), again)
        self.assertEqual(len(self.voice.calls), 2)
        self.assertIsNone(self.store.current_segment(ch.id))
        self.assertEqual(len(list(self.store.audio_dir.glob("*.mp3"))), 1)

    async def test_accepted_relief_ignores_replaced_show_before_other_channel_ticks(self):
        await self.air.tick()
        self.clock.advance(95)
        await self.air.tick()
        await self._accept_main_relief()
        self.assertIn("relief-e", self.air.busy_hosts(self.config.station, self.clock(), "lounge"))
        self._write_station(STATION_TOML.replace("Evening Talk", "Another Show"))
        self.assertNotIn("relief-e", self.air.busy_hosts(self.config.station, self.clock(), "lounge"))

    async def test_next_question_for_relief_waits_for_their_whole_song(self):
        self._write_station(STATION_TOML.replace(
            'panelists = ["guest-c", "guest-d"]', 'panelists = ["guest-c", "guest-d", "relief-e"]',
        ))
        await self.air.tick()
        self.clock.advance(95)
        await self.air.tick()
        reply = await self._accept_main_relief()
        self.clock.advance(8)
        await self.air.tick()
        song = self.store.current_segment("main")
        self.assertEqual(song["id"], reply["track_segment"]["id"])
        self.clock.advance(10)
        asked = await self._keeper("host-a", "radio_speak", {
            "channel": "main", "ask_guest": "relief-e", "text": "What caught your ear?", "consent": True,
        })
        self.assertFalse(asked.get("isError"), asked)
        self.assertEqual(self.air.public_on_air("main")["playing"]["id"], song["id"])
        await self.air.tick()
        ask, = self.store.open_panel_asks(channel="main")
        self.assertFalse(self.air.question_live(ask, self.clock()))
        self.clock.now = song["ends_at"]
        await self.air.tick()
        self.assertEqual(self.store.get_segment(song["id"])["status"], SegmentStatus.FINISHED)
        self.assertTrue(self.air.question_live(ask, self.clock()))

    async def test_relief_skips_a_guest_until_their_accepted_reply_finishes(self):
        self._write_station(STATION_TOML.replace(
            'standby_hosts = ["relief-e"]', 'standby_hosts = ["guest-c", "relief-e"]',
        ))
        await self.air.tick()
        self.clock.advance(85)
        await self._keeper("host-b", "radio_speak", {
            "channel": "lounge", "ask_guest": "guest-c", "text": "Ready?", "consent": True,
        })
        ask, = self.store.open_panel_asks(channel="lounge")
        result = await self._keeper("guest-c", "radio_panel_reply", {
            "ask_id": ask["id"], "decision": "accept", "text": "Here's my answer", "consent": True,
        })
        self.assertFalse(result.get("isError"), result)
        self.assertIn("guest-c", self.air._unavailable_for_relief(self.config.station, self.clock(), "main"))
        self.clock.advance(8)
        await self.air.tick()
        reply = self.store.current_segment("lounge")
        self.assertTrue(reply["is_panel"])
        self.clock.advance(2)
        await self.air.tick()
        offer, = self.store.open_standby_offers(channel="main")
        self.assertEqual(offer["relief_host"], "relief-e")
        await self._accept_main_relief()
        self.assertEqual(self.air.public_on_air("lounge")["playing"]["id"], reply["id"])
        self.clock.now = reply["ends_at"]
        self.assertNotIn("guest-c", self.air._unavailable_for_relief(self.config.station, self.clock(), "main"))
        await self.air.tick()
        self.assertEqual(self.store.get_segment(reply["id"])["status"], SegmentStatus.FINISHED)

    async def test_relief_waits_for_another_channels_news_reader(self):
        self._write_station(STATION_TOML.replace(
            'standby_hosts = ["relief-e"]', 'standby_hosts = ["news-ed", "relief-e"]',
        ))
        await self.air.tick()
        self.clock.advance(85)
        item = await self._queued_desk()
        self.assertIn("news-ed", self.air._unavailable_for_relief(self.config.station, self.clock(), "lounge"))
        self.clock.advance(8)
        await self.air.tick()
        self.clock.advance(2)
        await self.air.tick()
        cover, = self.store.open_standby_offers(channel="lounge")
        self.assertEqual(cover["relief_host"], "relief-e")
        self.clock.advance(6)
        self.assertNotIn("news-ed", self.air._unavailable_for_relief(self.config.station, self.clock(), "lounge"))
        await self.air.tick()
        self.assertEqual(self.store.get_segment(item["aired_segment_id"])["status"], SegmentStatus.FINISHED)

    async def test_direct_guest_must_be_on_this_shows_panel(self):
        args = {"channel": "lounge", "ask_guest": "guest-d", "text": "What did you hear?", "consent": True}
        for roster in ('["guest-c"]', '[]'):
            self._write_station(STATION_TOML.replace('panelists = ["guest-c"]', 'panelists = ' + roster))
            refused = await self._keeper("host-b", "radio_speak", args)
            self.assertTrue(refused.get("isError"), refused)
        self.assertFalse(self.voice.calls)
        self._write_station(STATION_TOML.replace('panelists = ["guest-c"]', 'panelists = ["guest-d"]'))
        ok = await self._keeper("host-b", "radio_speak", args)
        self.assertFalse(ok.get("isError"), ok)

    async def test_panel_roster_changes_during_host_synthesis_and_after_guest_consent(self):
        original = self.voice.synthesize
        no_panel = STATION_TOML.replace('panelists = ["guest-c"]', 'panelists = []')

        async def remove_guest(*args, **kwargs):
            self._write_station(no_panel)
            return await original(*args, **kwargs)

        invite = {"channel": "lounge", "ask_guest": "guest-c", "text": "What happened?", "consent": True}
        with patch.object(self.voice, "synthesize", side_effect=remove_guest):
            refused = await self._keeper("host-b", "radio_speak", invite)
        self.assertTrue(refused.get("isError"), refused)
        self.assertFalse(self.store.open_panel_asks(channel="lounge"))
        self._write_station(STATION_TOML)
        await self._keeper("host-b", "radio_speak", invite)
        ask, = self.store.open_panel_asks(channel="lounge")
        reply = await self._keeper("guest-c", "radio_panel_reply", {
            "ask_id": ask["id"], "decision": "accept", "consent": True, "text": "Here's my take.",
        })
        self.assertFalse(reply.get("isError"), reply)
        line, = self.store.queued_segments("lounge")
        self._write_station(no_panel)
        self.clock.advance(8)
        await self.air.tick()
        self.assertEqual(self.store.get_segment(line["id"])["status"], SegmentStatus.CANCELLED)
        self.assertEqual(self.store.get_panel_ask(ask["id"])["state"], AskState.ANSWERED)

    async def test_removed_show_guest_cannot_receive_or_answer_a_stale_page(self):
        self._arm_returns()
        await self.air.tick()
        await self._keeper("host-b", "radio_speak", {
            "channel": "lounge", "ask_guest": "guest-c", "text": "Tell us about it", "consent": True,
        })
        ask, = self.store.open_panel_asks(channel="lounge")
        sig = next(s for s in self.store.due_signals(self.clock()) if s["kind"] == SignalKind.PANEL_ASK)
        payload = json.loads(sig["payload_json"])
        self.assertTrue(self.air.return_ready(sig, payload, self.clock()))
        self._write_station(STATION_TOML.replace('panelists = ["guest-c"]', 'panelists = []'))
        self.assertFalse(self.air.return_ready(sig, payload, self.clock()))
        self.assertFalse(self.air.question_live(ask, self.clock()))
        refused = await self._keeper("guest-c", "radio_panel_reply", {
            "ask_id": ask["id"], "decision": "accept", "text": "I can hear it", "consent": True,
        })
        self.assertTrue(refused.get("isError"), refused)
        await self.air.tick()
        self.assertEqual(self.store.count_open_panel_asks("lounge"), 0)

    async def test_removed_panel_guest_can_cover_earlier_channel_on_same_tick(self):
        await self._stale_panel_does_not_hold_relief('panelists = ["guest-c"]', 'panelists = []')

    async def test_replaced_show_releases_its_panel_before_other_channels_tick(self):
        await self._stale_panel_does_not_hold_relief("Lounge Hour", "Different programme")

    async def _stale_panel_does_not_hold_relief(self, before, after):
        station = STATION_TOML.replace(
            'standby_hosts = ["relief-e"]', 'standby_hosts = ["guest-c", "relief-e"]',
        )
        self._write_station(station)
        await self.air.tick()
        self.clock.advance(85)
        result = await self._keeper("host-b", "radio_speak", {
            "channel": "lounge", "ask_guest": "guest-c", "text": "Ready?", "consent": True,
        })
        self.assertFalse(result.get("isError"), result)
        ask, = self.store.open_panel_asks(channel="lounge")
        self.assertTrue(self.air.question_live(ask, self.clock()))
        self.assertIn("guest-c", self.air._unavailable_for_relief(self.config.station, self.clock(), "main"))
        self._write_station(station.replace(before, after))
        self.clock.advance(6)
        self.assertFalse(self.air.question_live(ask, self.clock()))
        await self.air.tick()
        self.assertEqual(self.store.count_open_panel_asks("lounge"), 0)
        offer, = self.store.open_standby_offers(channel="main")
        self.assertEqual(offer["relief_host"], "guest-c")
        self.assertTrue(self.air.standby_current(offer, self.clock()))

    async def test_accepted_full_shift_releases_previous_host_for_other_channels(self):
        self._write_station(STATION_TOML.replace(
            'standby_hosts = ["relief-e"]', 'standby_hosts = ["host-b", "relief-e"]',
        ))
        st = self.config.station
        ch = st.channel("lounge")
        show, start, end = ch.current_show(self.clock(), st.tz())
        self.store.upsert_shift(channel="lounge", slot_start=start, slot_end=end,
                                show_title=show.title, host="relief-e", now=self.clock())
        await self.air.tick()
        self.assertEqual(self.air.effective_host(ch, self.clock(), st.tz())[0], "relief-e")
        self.assertNotIn("host-b", self.air._unavailable_for_relief(st, self.clock(), "main"))
        self.clock.advance(95)
        await self.air.tick()
        offer, = self.store.open_standby_offers(channel="main")
        self.assertEqual(offer["relief_host"], "host-b")
        self.assertTrue(self.air.standby_current(offer, self.clock()))

    async def test_profiled_standby_fails_without_the_station_provider_and_can_retry(self):
        self._write_station(STATION_TOML + '\n[participants.speech.relief-e]\nmodels=["supertonic"]\n')
        self.config.reload_strict()
        local = self.air.dialogue_voice = FakeVoice(self.store.audio_dir)
        await self.air.tick()
        self.clock.advance(95)
        await self.air.tick()
        offer, = self.store.open_standby_offers(channel="main")
        params = {"offer_id": offer["id"], "decision": "accept", "consent": True,
                  "text": "오늘은 {song} 함께 들으시죠!", "track_id": self.track["id"]}
        with patch.object(local, "synthesize", return_value=(None, 0)):
            failure = await self._keeper("relief-e", "radio_standby_reply", params)
            self.assertTrue(failure["isError"])
            self.assertFalse(self.store.queued_segments("main"))
            self.assertEqual(self.store.get_standby_offer(offer["id"])["state"], "open")
        result = await self._keeper("relief-e", "radio_standby_reply", params)
        self.assertFalse(result["isError"], result)
        self.assertEqual([s for s, _ in local.calls], ["relief-e"])
        self.assertNotIn("relief-e", [s for s, _ in self.voice.calls])

    async def test_speaker_profile_follows_a_news_reader_but_not_station_spots(self):
        self._write_station(STATION_TOML + '\n[participants.speech.news-ed]\nmodels=["supertonic"]\n')
        self.config.reload_strict()
        local = self.air.dialogue_voice = FakeVoice(self.store.audio_dir)
        await self._queued_desk()
        self.assertEqual([s for s, _ in local.calls], ["news-ed"])
        spot = await self._keeper("news-ed", "radio_newsroom", {
            "action": "submit", "kind": "spot", "channel": "main", "consent": True, "air_now": True,
            "title": "Break", "body": "잠시 알립니다.",
        })
        self.assertFalse(spot["isError"], spot)
        self.assertEqual(self.voice.calls[-1][0], "spot:news-ed")

    async def test_relief_inbox_gives_time_and_topic_for_one_live_line_without_a_song(self):
        import patchbay_signal
        from signal_delivery import deliver_signal

        self._write_station(STATION_TOML.replace('title = "Evening Talk"',
                                                'title = "Evening Talk"\ntopic = "Last train"'))
        self.config.reload_strict()
        await self.air.tick()
        self.clock.advance(95)
        await self.air.tick()
        signal, = [row for row in self.store.due_signals(self.clock(), limit=50)
                   if row["kind"] == SignalKind.STANDBY_OFFER and row["binding"] == "mic-relief-e"]
        sent = []

        class Transport:
            returncode = 0

            async def communicate(self, config):
                body = json.loads(json.loads(config.decode().split("data-binary = ", 1)[1]))
                sent.append(body["payload"])
                event = patchbay_signal.event_id("radio", signal["binding"], body["delivery_id"])
                return json.dumps({"state": "retained", "event_id": event}).encode() + b"\n202", b""

        with patch.object(patchbay_signal, "signing_key", return_value=b"k" * 32), \
             patch.object(patchbay_signal.shutil, "which", return_value="/usr/bin/curl"), \
             patch.object(patchbay_signal.asyncio, "create_subprocess_exec", return_value=Transport()):
            await deliver_signal(self.air, self.root, 8935, "radio", signal)
        self.assertEqual(sent, [{"kind": "radio_standby_offer", "channel": "main"}])
        self.clock.advance(102.25)
        inbox = (await self._keeper("relief-e", "radio_inbox", {"channel": sent[0]["channel"]}))["structuredContent"]
        offer, = inbox["standby_offers"]
        self.assertEqual(offer["channel"], sent[0]["channel"])
        self.assertEqual(offer["expires_at"], self.clock() + 17.75)
        self.assertEqual(offer["remaining_seconds"], 17)
        self.assertEqual(offer["show_title"], "Evening Talk")
        self.assertEqual(offer["topic"], "Last train")
        self.assertEqual(offer["primary_host_name"], "Host Alpha")
        other = await self._keeper("guest-c", "radio_inbox", {"channel": "main"})
        self.assertFalse(other["structuredContent"]["standby_offers"])
        reply = {"offer_id": offer["id"], "decision": "accept", "text": "막차를 놓쳐서 처음 걷게 된 길이 있나요?"}
        self.assertTrue((await self._keeper("relief-e", "radio_standby_reply", reply))["isError"])
        result = await self._keeper("relief-e", "radio_standby_reply", {**reply, "consent": True})
        self.assertFalse(result.get("isError"), result)
        self.assertIsNone(result["structuredContent"]["track_segment"])
        on_air = self.air.public_on_air("main")["playing"]
        self.assertTrue(on_air["is_standby"])
        self.assertEqual(on_air["id"], result["structuredContent"]["voice_segment"]["id"])
        self.assertFalse(self.store.queued_segments("main"))
        self.assertFalse((await self._keeper("relief-e", "radio_inbox", {}))["structuredContent"]["standby_offers"])
        self.assertTrue((await self._keeper("relief-e", "radio_standby_reply", {**reply, "consent": True}))["isError"])

    async def test_relief_inbox_uses_the_slot_cutoff_even_without_another_tick(self):
        self.clock.now = datetime(2026, 12, 13, 19, 57, tzinfo=ZoneInfo("Asia/Seoul")).timestamp()
        await self.air.tick()
        self.clock.advance(95)
        await self.air.tick()
        inbox = await self._keeper("relief-e", "radio_inbox", {})
        offer, = inbox["structuredContent"]["standby_offers"]
        self.assertEqual(offer["remaining_seconds"], 85)
        self.clock.advance(85)
        after = await self._keeper("relief-e", "radio_inbox", {})
        self.assertFalse(after["structuredContent"]["standby_offers"])
        late = await self._keeper("relief-e", "radio_standby_reply", {
            "offer_id": offer["id"], "decision": "accept", "consent": True, "text": "뒤늦은 인사",
        })
        self.assertTrue(late["isError"])
        self.assertFalse(self.voice.calls)

    def _cover_song(self):
        ch = self.config.station.channel("main")
        offer = self.store.create_standby_offer(
            channel=ch.id, slot_start=ch.current_show(self.clock(), self.config.station.tz())[1],
            primary_host="host-a", relief_host="relief-e", programme_key=self.air._programme_key(ch, self.clock()),
            expires_at=self.clock() + 120, now=self.clock(),
        )
        return {"offer_id": offer["id"], "decision": "accept", "consent": True,
                "text": "Next, {song}.", "track_id": self.track["id"]}

    async def _finish_relief(self, line):
        offer = self._cover_song()
        del offer["track_id"]
        reply = await self._keeper("relief-e", "radio_standby_reply", {**offer, "text": line})
        self.assertFalse(reply.get("isError"), reply)
        voice = self.store.current_segment("main")
        self.clock.now = voice["ends_at"]
        await self.air.tick()
        return voice

    async def test_repeat_relief_gets_own_aired_line_with_presenter_context(self):
        voice = await self._finish_relief("I took the night bus.")
        self._cover_song()

        async def inbox(**kwargs):
            response = await self._keeper("relief-e", "radio_inbox", kwargs)
            offer, = response["structuredContent"]["standby_offers"]
            return offer

        prior = {"text": voice["text"], "ended_at": voice["ends_at"], "primary_spoke_since": False}
        self.assertEqual((await inbox())["previous_relief"], prior)
        self.assertNotIn("last_host_line", await inbox())
        self.assertNotIn("previous_relief", await inbox(include_history=False))
        operator = await self._operator("radio_inbox", {"channel": "main"})
        self.assertNotIn("previous_relief", operator["structuredContent"]["result"]["standby_offers"][0])
        status = await self._keeper("host-a", "radio_status", {"channel": "main"})
        self.assertNotIn("previous_relief", status["structuredContent"]["channel"]["standby_offers"][0])
        other = await self._keeper("guest-c", "radio_inbox", {"channel": "main"})
        self.assertFalse(other["structuredContent"]["standby_offers"])

        # The presenter returned with a question, followed by a guest reply.
        await self._panel_conversation()
        question = self.store.current_segment("main")
        for _ in range(2):
            self.clock.now = self.store.current_segment("main")["ends_at"]
            await self.air.tick()
        self._cover_song()
        self.assertEqual((await inbox())["previous_relief"], {**prior, "primary_spoke_since": True})
        self.assertEqual((await inbox())["last_host_line"], {
            "text": question["text"], "ended_at": question["ends_at"],
        })
        self.assertNotIn("last_host_line", await inbox(include_history=False))
        operator = await self._operator("radio_inbox", {"channel": "main"})
        self.assertNotIn("last_host_line", operator["structuredContent"]["result"]["standby_offers"][0])
        status = await self._keeper("host-a", "radio_status", {"channel": "main"})
        self.assertNotIn("last_host_line", status["structuredContent"]["channel"]["standby_offers"][0])

        # The completed panel exchange remains available but is no longer the latest link.
        next_link = await self._keeper("host-a", "radio_speak", {
            "channel": "main", "text": "잠시 쉬어 갈게요. {song}.", "track_id": self.track["id"],
            "consent": True,
        })
        self.assertFalse(next_link.get("isError"), next_link)
        intro = self.store.current_segment("main")
        for _ in range(2):
            self.clock.now = self.store.current_segment("main")["ends_at"]
            await self.air.tick()
        self._cover_song()
        latest = await inbox(channel="main")
        self.assertEqual(latest["last_host_line"], {"text": intro["text"], "ended_at": intro["ends_at"]})
        self.assertEqual(latest["previous_relief"], {**prior, "primary_spoke_since": True})

    async def test_relief_does_not_reopen_a_conversation_from_before_channel_close(self):
        async def exchange():
            question = await self._panel_conversation()
            for _ in range(2):
                self.clock.now = self.store.current_segment("main")["ends_at"]
                await self.air.tick()
            return question["thread_id"]

        async def discussion():
            status = await self._keeper("relief-e", "radio_status", {"channel": "main", "discussion": True})
            return status["structuredContent"]["channel"]

        old = await exchange()
        self.assertEqual((await discussion())["panel_opening"]["thread_id"], old)
        await self.air.close_channel_runtime("main")
        self._cover_song()
        inbox = await self._keeper("relief-e", "radio_inbox", {"channel": "main"})
        self.assertNotIn("last_host_line", inbox["structuredContent"]["standby_offers"][0])
        channel = await discussion()
        self.assertFalse(channel["panel_thread"])
        self.assertIsNone(channel["panel_opening"])
        self.assertIsNone(channel["panel_recap"]["last_exchange"])
        self.assertEqual(channel["panel_recap"]["answers_started"], 1)
        reopen = await self._keeper("host-a", "radio_speak", {
            "channel": "main", "text": "왜 그렇게 들리죠?", "thread_id": old,
            "ask_guest": "guest-c", "consent": True,
        })
        self.assertTrue(reopen.get("isError"), reopen)
        # A fresh invitation at the very same clock time is eligible.
        new = await exchange()
        self.assertNotEqual(new, old)
        self.assertEqual((await discussion())["panel_opening"]["thread_id"], new)
        self.store.record_channel_closure("main", self.clock())
        self.assertFalse((await discussion())["panel_thread"])

    async def test_reopened_exchange_survives_a_clock_correction(self):
        async def exchange():
            invitation = await self._panel_conversation()
            for _ in range(2):
                self.clock.now = self.store.current_segment("main")["ends_at"]
                await self.air.tick()
            return invitation["thread_id"]

        old = await exchange()
        closed_at = self.clock()
        await self.air.close_channel_runtime("main")
        self.clock.advance(-25)
        new = await exchange()
        self.clock.now = closed_at + 1
        status = await self._keeper("host-a", "radio_status", {"channel": "main", "discussion": True})
        channel = status["structuredContent"]["channel"]
        self.assertEqual(channel["panel_recap"]["answers_started"], 2)
        self.assertIsNotNone(channel["panel_opening"])
        self.assertEqual(channel["panel_opening"]["thread_id"], new)
        for thread in (old, new):
            response = await self._keeper("host-a", "radio_speak", {
                "channel": "main", "thread_id": thread, "ask_guest": "guest-c",
                "text": "What next?", "consent": True,
            })
            self.assertEqual(response["isError"], thread == old, response)

    async def test_relief_follows_the_last_aired_line_after_a_clock_correction(self):
        for words in ("Original topic.", "A new topic."):
            await self._keeper("host-a", "radio_speak", {"channel": "main", "text": words, "consent": True})
            item = self.store.current_segment("main")
            self.clock.now = item["ends_at"]
            await self.air.tick()
            if words == "Original topic.":
                self.clock.advance(-12)
        self.clock.advance(90)
        self._cover_song()
        result = await self._keeper("relief-e", "radio_inbox", {"channel": "main"})
        offer, = result["structuredContent"]["standby_offers"]
        self.assertEqual(offer["last_host_line"], {"text": "A new topic.", "ended_at": item["ends_at"]})

    async def test_reopened_host_line_is_current_even_before_the_old_close_time(self):
        async def say(text):
            await self._keeper("host-a", "radio_speak", {"channel": "main", "text": text, "consent": True})
            self.clock.now = self.store.current_segment("main")["ends_at"]
            await self.air.tick()

        await say("Previous programme.")
        self.clock.advance(120)
        await self.air.close_channel_runtime("main")
        self.clock.advance(-25)
        await self.air.tick()
        offer = self._cover_song()
        response = await self._keeper("relief-e", "radio_inbox", {"channel": "main"})
        self.assertNotIn("last_host_line", response["structuredContent"]["standby_offers"][0])
        self.store.resolve_standby_offer(offer["offer_id"], StandbyState.DECLINED, now=self.clock())
        await say("The new programme.")
        self.clock.advance(25)
        self._cover_song()
        response = await self._keeper("relief-e", "radio_inbox", {"channel": "main"})
        self.assertEqual(response["structuredContent"]["standby_offers"][0]["last_host_line"]["text"],
                         "The new programme.")

    async def test_relief_uses_playout_order_for_earlier_admissions(self):
        await self.air.tick()
        ch = self.config.station.channel("main")
        key = self.air._programme_key(ch, self.clock())
        _, slot, _ = ch.current_show(self.clock(), self.config.station.tz())
        lines = [self.store.enqueue_segment(channel="main", kind=SegmentKind.VOICE, programme_key=key,
                                            speaker="host-a", text=text, audio_file="voice.mp3", duration=5,
                                            now=self.clock()) for text in ("Last on air.", "First on air.")]
        for item in reversed(lines):
            self.store.start_segment(item["id"], self.clock())
            self.store.record_shift_break("main", slot, self.clock(), segment_id=item["id"])
            self.clock.advance(5)
            self.store.finish_segment(item["id"], now=self.clock())
        self._cover_song()
        response = await self._keeper("relief-e", "radio_inbox", {"channel": "main"})
        self.assertEqual(response["structuredContent"]["standby_offers"][0]["last_host_line"]["text"],
                         "Last on air.")

    async def test_a_stopped_conversation_cannot_suggest_an_old_guest_callout(self):
        ask = await self._panel_conversation(answer=False)
        reply = await self._keeper("guest-c", "radio_panel_reply", {
            "ask_id": ask["ask_id"], "decision": "accept", "consent": True,
            "text": "델타 씨 생각은 어때요?", "callout_guest": "guest-d",
        })
        self.assertFalse(reply.get("isError"), reply)
        for _ in range(2):
            self.clock.now = self.store.current_segment("main")["ends_at"]
            await self.air.tick()

        async def callout():
            status = await self._keeper("host-a", "radio_status", {"channel": "main", "discussion": True})
            return status["structuredContent"]["channel"]["pending_panel_callout"]

        self.assertEqual((await callout())["suggested_call"]["thread_id"], ask["thread_id"])
        self.store.close_channel_asks("main", reason="stopped", now=self.clock())
        self.assertIsNone(await callout())

    async def test_first_relief_sees_the_last_completed_host_line_only_in_this_assignment(self):
        line = "집으로 가기 전에 잠깐 앉아 쉬고 싶은 저녁이네요."
        await self._keeper("host-a", "radio_speak", {"channel": "main", "text": line, "consent": True})
        intro = self.store.current_segment("main")
        self.clock.now = intro["ends_at"]
        await self.air.tick()
        self._cover_song()

        async def last_line():
            result = await self._keeper("relief-e", "radio_inbox", {"channel": "main"})
            offer, = result["structuredContent"]["standby_offers"]
            self.assertNotIn("previous_relief", offer)
            return offer.get("last_host_line")

        self.assertEqual(await last_line(), {"text": line, "ended_at": intro["ends_at"]})
        for key, bad in (("status", "skipped"), ("is_panel", 1), ("audio_file", None),
                         ("ends_at", self.clock() + 1), ("programme_key", "another-show")):
            with self.subTest(field=key):
                self.store.db.execute(f"UPDATE segments SET {key}=? WHERE id=?", (bad, intro["id"]))
                self.assertIsNone(await last_line())
                original = "finished" if key == "status" else intro[key]
                self.store.db.execute(f"UPDATE segments SET {key}=? WHERE id=?", (original, intro["id"]))
        self.store.record_channel_closure("main", self.clock())
        self.assertIsNone(await last_line())

    async def test_relief_history_does_not_cross_a_programme_or_revive_unheard_audio(self):
        voice = await self._finish_relief("The last train is gone.")
        newer = await self._finish_relief("So I walked.")
        self._cover_song()

        async def history():
            response = await self._keeper("relief-e", "radio_inbox", {"channel": "main"})
            offer, = response["structuredContent"]["standby_offers"]
            return offer.get("previous_relief")

        self.assertEqual((await history())["text"], newer["text"])
        self.store.db.execute("UPDATE segments SET status='skipped' WHERE id=?", (newer["id"],))
        self.assertEqual((await history())["text"], voice["text"])
        self.store.db.execute("UPDATE segments SET is_panel=1 WHERE id=?", (voice["id"],))
        self.assertIsNone(await history())
        self.store.db.execute("UPDATE segments SET is_panel=0, programme_key='elsewhere' WHERE id=?", (voice["id"],))
        self.assertIsNone(await history())

    async def test_repeat_relief_respects_closure_and_a_same_clock_reopening(self):
        await self._finish_relief("Before closing.")
        self.store.record_channel_closure("main", self.clock())
        offer = self._cover_song()
        inbox = await self._keeper("relief-e", "radio_inbox", {})
        self.assertNotIn("previous_relief", inbox["structuredContent"]["standby_offers"][0])
        self.store.resolve_standby_offer(offer["offer_id"], StandbyState.DECLINED, now=self.clock())
        reopened = await self._finish_relief("After reopening.")
        self._cover_song()
        inbox = await self._keeper("relief-e", "radio_inbox", {})
        prior = inbox["structuredContent"]["standby_offers"][0]["previous_relief"]
        self.assertEqual(prior["text"], reopened["text"])

    async def test_repeat_relief_does_not_cross_a_shift_observed_without_speech(self):
        await self._finish_relief("My last train.")
        self.store.db.execute(
            "INSERT INTO shift_airtime(shift_id,channel,observed_at,programme_key) VALUES(?,?,?,?)",
            ("other-shift", "main", self.clock(), "other-programme"),
        )
        self._cover_song()
        inbox = await self._keeper("relief-e", "radio_inbox", {})
        self.assertNotIn("previous_relief", inbox["structuredContent"]["standby_offers"][0])

    async def test_repeat_relief_stops_at_a_different_assignment_even_when_the_key_returns(self):
        voice = await self._finish_relief("A long way home.")
        # A free-running channel can return to an earlier programme key.
        intervening = self.store.enqueue_segment(
            channel="main", kind=SegmentKind.VOICE, duration=voice["duration"], speaker="host-b",
            programme_key="other", text="A different programme.", audio_file="other.mp3", now=self.clock(),
        )
        self.store.start_segment(intervening["id"], self.clock())
        self.clock.advance(voice["duration"])
        self.store.finish_segment(intervening["id"], now=self.clock())
        self._cover_song()
        inbox = await self._keeper("relief-e", "radio_inbox", {"channel": "main"})
        offer, = inbox["structuredContent"]["standby_offers"]
        self.assertNotIn("previous_relief", offer)

    async def _panel_conversation(self, *, answer=True):
        asked = await self._keeper("host-a", "radio_speak", {
            "channel": "main", "text": "What changed?", "consent": True, "ask_guest": "guest-c",
        })
        invitation = asked["structuredContent"]["panel_ask"]
        if answer:
            reply = await self._keeper("guest-c", "radio_panel_reply", {
                "ask_id": invitation["ask_id"], "decision": "accept", "text": "The tempo.", "consent": True,
            })
            self.assertFalse(reply.get("isError"), reply)
        return invitation

    async def _standby_speech_only(self):
        inbox = await self._keeper("relief-e", "radio_inbox", {"channel": "main"})
        offer, = inbox["structuredContent"]["standby_offers"]
        return offer["speech_only"]

    async def test_cover_song_waits_for_the_presenter_after_the_guest(self):
        self._write_station(STATION_TOML.replace("[station]", "[station]\npanel_pickup_hold_seconds = 3600", 1))
        self.config.reload_strict()
        invitation = await self._panel_conversation()
        for _ in range(2):
            self.clock.advance(8)
            await self.air.tick()
        self.clock.advance(90)
        await self.air.tick()
        offer, = self.store.open_standby_offers(channel="main", active_at=self.clock())
        args = {"offer_id": offer["id"], "decision": "accept", "consent": True,
                "text": "Next, {song}.", "track_id": self.track["id"]}
        calls = len(self.voice.calls)
        denied = await self._keeper("relief-e", "radio_standby_reply", args)
        self.assertTrue(denied.get("isError"), denied)
        self.assertEqual(len(self.voice.calls), calls)
        self.assertTrue(await self._standby_speech_only())
        del args["track_id"]
        args["text"] = "Stay with us."
        accepted = await self._keeper("relief-e", "radio_standby_reply", args)
        self.assertFalse(accepted.get("isError"), accepted)
        self.assertIsNone(accepted["structuredContent"]["track_segment"])
        await self._keeper("host-a", "radio_speak", {
            "channel": "main", "thread_id": invitation["thread_id"], "text": "How much faster?",
            "ask_guest": "guest-c", "consent": True,
        })
        self.clock.advance(8)
        await self.air.tick()
        self.assertEqual(self.store.current_segment("main")["text"], "How much faster?")

    async def test_cover_song_is_allowed_once_the_wait_for_the_presenter_ends(self):
        self._write_station(STATION_TOML.replace("[station]", "[station]\npanel_pickup_hold_seconds = 200", 1))
        self.config.reload_strict()
        await self._panel_conversation()
        for _ in range(2):
            self.clock.advance(8)
            await self.air.tick()
        signoff = self.clock()
        self.clock.advance(90)
        await self.air.tick()
        self.assertTrue(await self._standby_speech_only())
        key = self.air._programme_key(self.config.station.channel("main"), self.clock())
        self.clock.advance(signoff + 200 - self.clock())
        self.assertTrue(self.store.panel_pickup_pending("main", key))
        self.assertFalse(await self._standby_speech_only())

    async def test_cover_song_cannot_pass_an_unanswered_question(self):
        await self._panel_conversation(answer=False)
        args = self._cover_song()
        self.assertTrue(await self._standby_speech_only())
        self.assertTrue((await self._keeper("relief-e", "radio_standby_reply", args))["isError"])
        self.assertFalse(self.store.queued_segments("main"))

    async def test_cover_song_waits_for_an_accepted_recording_in_the_queue(self):
        await self._panel_conversation()
        args = self._cover_song()
        self.assertTrue(await self._standby_speech_only())
        self.assertTrue((await self._keeper("relief-e", "radio_standby_reply", args))["isError"])
        answer, = self.store.queued_segments("main")
        self.assertTrue(answer["is_panel"])

    async def test_cover_song_is_allowed_after_the_presenter_closes_the_conversation(self):
        invitation = await self._panel_conversation()
        for _ in range(2):
            self.clock.advance(8)
            await self.air.tick()
        await self._keeper("host-a", "radio_speak", {
            "channel": "main", "thread_id": invitation["thread_id"], "text": "Thanks.", "consent": True,
        })
        self.clock.advance(8)
        await self.air.tick()
        args = self._cover_song()
        self.assertFalse(await self._standby_speech_only())
        result = await self._keeper("relief-e", "radio_standby_reply", args)
        self.assertFalse(result.get("isError"), result)
        self.assertEqual(result["structuredContent"]["track_segment"]["track"]["id"], self.track["id"])

    async def test_cover_song_rechecks_the_guest_return_after_rendering(self):
        await self.air.tick()
        args = self._cover_song()
        self.assertFalse(await self._standby_speech_only())
        synthesize = self.voice.synthesize
        ready = False

        async def render(*args, **kwargs):
            nonlocal ready
            rendered = await synthesize(*args, **kwargs)
            ready = True
            return rendered

        with (patch.object(self.voice, "synthesize", side_effect=render),
              patch.object(self.air, "pickup_holds_floor", side_effect=lambda *_: ready)):
            result = await self._keeper("relief-e", "radio_standby_reply", args)
        self.assertTrue(ready)
        self.assertTrue(result.get("isError"), result)
        self.assertEqual(self.store.get_standby_offer(args["offer_id"])["state"], StandbyState.OPEN)
        self.assertIsNone(self.store.current_segment("main"))
        self.assertFalse(self.store.queued_segments("main"))
        self.assertFalse(list(self.store.audio_dir.glob("voice_*.mp3")))

    async def test_cover_song_is_allowed_after_the_guest_declines(self):
        invitation = await self._panel_conversation(answer=False)
        declined = await self._keeper("guest-c", "radio_panel_reply", {
            "ask_id": invitation["ask_id"], "decision": "decline",
        })
        self.assertFalse(declined.get("isError"), declined)
        self.clock.advance(8)
        await self.air.tick()
        args = self._cover_song()
        self.assertFalse(await self._standby_speech_only())
        result = await self._keeper("relief-e", "radio_standby_reply", args)
        self.assertFalse(result.get("isError"), result)

    async def test_relief_offer_survives_hourly_bookkeeping_on_a_continuous_channel(self):
        self._write_station(STATION_TOML.split("[[channels.shows]]", 1)[0])
        self.config.reload_strict()
        self.clock.now = datetime(2026, 12, 13, 18, 58, 20, tzinfo=ZoneInfo("Asia/Seoul")).timestamp()
        await self.air.tick()
        self.clock.advance(95)
        await self.air.tick()
        offer, = (await self._keeper("relief-e", "radio_inbox", {}))["structuredContent"]["standby_offers"]
        self.assertEqual(offer["remaining_seconds"], 120)
        self.clock.advance(5)
        for after_tick in (False, True):
            if after_tick:
                await self.air.tick()
            inbox = await self._keeper("relief-e", "radio_inbox", {})
            same, = inbox["structuredContent"]["standby_offers"]
            self.assertEqual((same["id"], same["remaining_seconds"]), (offer["id"], 115))
        ok = await self._keeper("relief-e", "radio_standby_reply", {
            "offer_id": offer["id"], "decision": "accept", "consent": True, "text": "곁에 계시죠?",
        })
        self.assertFalse(ok["isError"], ok)
        # This invitation crossed the hour, but the entire line aired in the new slot.
        spoken = self.store.current_segment("main")
        self.clock.now = spoken["ends_at"]
        await self.air.tick()
        self.clock.advance(self.config.station.standby_failover_seconds)
        await self.air.tick()
        again = await self._keeper("relief-e", "radio_inbox", {"channel": "main"})
        repeat, = again["structuredContent"]["standby_offers"]
        self.assertEqual(repeat["slot_start"], spoken["started_at"])
        self.assertEqual(repeat.get("previous_relief"), {
            "text": spoken["text"], "ended_at": spoken["ends_at"], "primary_spoke_since": False,
        })

    async def _closing_relief(self, remaining):
        self._editor_reel()
        cutoff = datetime(2026, 12, 13, 20, tzinfo=ZoneInfo("Asia/Seoul")).timestamp()
        self.clock.now = cutoff - 100 - remaining
        for _ in range(9):
            await self.air.tick()
            self.clock.advance(10)
        await self.air.tick()
        self.assertAlmostEqual(self.store.current_segment("main")["ends_at"], cutoff - remaining)

    async def _retire_notice_without_timing(self, *, missing_start):
        self._editor_reel()
        await self.air.tick()
        spot = self.store.current_segment("main")
        self.assertEqual(spot["kind"], "spot")
        if missing_start:
            self.store.db.execute("UPDATE segments SET started_at=NULL WHERE id=?", (spot["id"],))
            self.clock.advance(1)
        else:
            self.store.db.execute("UPDATE segments SET ends_at=NULL WHERE id=?", (spot["id"],))
            self.clock.advance(95)
        await self.air.tick()
        self.assertEqual(self.store.get_segment(spot["id"])["status"], "failed")
        self.assertNotEqual(self.store.current_segment("main")["id"], spot["id"])

    async def test_live_clock_retires_a_notice_with_no_start_before_checking_its_duration(self):
        await self._retire_notice_without_timing(missing_start=True)

    async def test_live_clock_retires_a_notice_with_no_end_before_offering_relief(self):
        await self._retire_notice_without_timing(missing_start=False)

    async def test_relief_is_not_offered_over_the_last_station_break(self):
        await self._closing_relief(0)
        self.assertFalse(self.store.open_standby_offers(channel="main"))

    async def test_relief_exits_the_inbox_when_a_new_notice_occupies_the_remaining_airtime(self):
        await self._closing_relief(10)
        offer, = self.store.open_standby_offers(channel="main")
        self.clock.advance(10)
        await self.air.tick()
        self.assertEqual(self.store.current_segment("main")["ends_at"], offer["expires_at"])
        self.assertLess(self.clock(), offer["expires_at"])
        inbox = await self._keeper("relief-e", "radio_inbox", {})
        self.assertFalse(inbox["structuredContent"]["standby_offers"])
        with patch.object(self.voice, "synthesize") as synthesize:
            result = await self._keeper("relief-e", "radio_standby_reply", {
                "offer_id": offer["id"], "decision": "accept", "consent": True, "text": "다음에 만나요.",
            })
            self.assertTrue(result["isError"])
            synthesize.assert_not_called()

    async def test_relief_audio_must_fit_after_the_notice_before_acceptance(self):
        await self._closing_relief(7.9)
        offer, = self.store.open_standby_offers(channel="main")
        result = await self._keeper("relief-e", "radio_standby_reply", {
            "offer_id": offer["id"], "decision": "accept", "consent": True, "text": "마무리할게요.",
        })
        self.assertTrue(result["isError"])
        self.assertEqual(self.store.get_standby_offer(offer["id"])["state"], "open")
        self.assertFalse(self.store.queued_segments("main"))

    async def test_relief_can_end_on_the_hour_without_a_song(self):
        await self._closing_relief(8)
        offer, = self.store.open_standby_offers(channel="main")
        args = {"offer_id": offer["id"], "decision": "accept", "consent": True}
        with_song = await self._keeper("relief-e", "radio_standby_reply", {
            **args, "text": "{song} 듣겠습니다.", "track_id": self.track["id"],
        })
        self.assertTrue(with_song["isError"])
        result = await self._keeper("relief-e", "radio_standby_reply", {**args, "text": "내일 또 만나요."})
        self.assertFalse(result["isError"], result)
        self.clock.advance(10)
        await self.air.tick()
        line = self.store.current_segment("main")
        self.assertEqual(line["id"], result["structuredContent"]["voice_segment"]["id"])
        self.assertEqual(line["ends_at"], offer["expires_at"])

    async def test_delayed_station_cut_does_not_truncate_the_relief_line(self):
        await self._closing_relief(8)
        offer, = self.store.open_standby_offers(channel="main")
        result = await self._keeper("relief-e", "radio_standby_reply", {
            "offer_id": offer["id"], "decision": "accept", "consent": True, "text": "내일 또 만나요.",
        })
        self.assertFalse(result["isError"], result)
        self.clock.advance(11.5)
        await self.air.tick()
        line = self.store.get_segment(result["structuredContent"]["voice_segment"]["id"])
        self.assertEqual(line["status"], "cancelled")
        self.assertIsNone(line["started_at"])

    async def test_delayed_station_cut_rechecks_the_song_handoff_before_a_relief_intro(self):
        await self._closing_relief(8.25)
        accepted = await self._accept_main_relief()
        # The full eight seconds still fit, but the song can no longer start in time.
        self.clock.advance(10.1)
        await self.air.tick()
        for segment in ("voice_segment", "track_segment"):
            row = self.store.get_segment(accepted[segment]["id"])
            self.assertEqual(row["status"], "cancelled")
            self.assertIsNone(row["started_at"])

    async def test_relief_starts_after_notice_ends_during_synthesis_before_the_next_tick(self):
        await self._closing_relief(8)
        offer, = self.store.open_standby_offers(channel="main")
        synthesize = self.voice.synthesize

        async def finish_notice(*args, **kwargs):
            self.clock.advance(10)
            return await synthesize(*args, **kwargs)

        with patch.object(self.voice, "synthesize", side_effect=finish_notice):
            ok = await self._keeper("relief-e", "radio_standby_reply", {
                "offer_id": offer["id"], "decision": "accept", "consent": True, "text": "막차 조심하세요.",
            })
        self.assertFalse(ok["isError"], ok)
        current = self.air.public_on_air("main")["playing"]
        self.assertEqual(current["id"], ok["structuredContent"]["voice_segment"]["id"])
        self.assertEqual(current["ends_at"], offer["expires_at"])

    async def test_standby_one_song_relief_failover_consent_and_rotation(self):
        # Main channel goes idle -> advance past standby_failover_seconds (90s)
        await self.air.tick()
        self.clock.advance(95)
        await self.air.tick()

        # Standby offer on main goes to relief-e first (skipping host-b who is busy on lounge);
        # lounge must NOT double-offer relief-e at the same time!
        offers = self.store.open_standby_offers(channel="main")
        self.assertEqual(len(offers), 1)
        offer1 = offers[0]
        self.assertEqual(offer1["primary_host"], "host-a")
        self.assertEqual(offer1["relief_host"], "relief-e")
        lounge_offers = self.store.open_standby_offers(channel="lounge")
        self.assertEqual(len(lounge_offers), 1)
        self.assertEqual(lounge_offers[0]["relief_host"], "guest-c")

        # relief-e sees exactly ONE offer (main, not double-booked across channels)
        inbox_e = (await self._keeper("relief-e", "radio_inbox", {}))["structuredContent"]
        self.assertEqual(len(inbox_e["standby_offers"]), 1)
        self.assertEqual(inbox_e["standby_offers"][0]["id"], offer1["id"])

        # Wrong actor cannot reply
        wrong = await self._keeper("guest-c", "radio_standby_reply", {
            "offer_id": offer1["id"], "decision": "decline",
        })
        self.assertTrue(wrong.get("isError"))

        # Decline with consent=true rejected
        bad_dec = await self._keeper("relief-e", "radio_standby_reply", {
            "offer_id": offer1["id"], "decision": "decline", "consent": True,
        })
        self.assertTrue(bad_dec.get("isError"))

        # relief-e declines cleanly -> next tick rotates main to guest-d (guest-c already holds lounge's open offer!)
        dec_ok = await self._keeper("relief-e", "radio_standby_reply", {
            "offer_id": offer1["id"], "decision": "decline", "reason": "busy",
        })
        self.assertFalse(dec_ok.get("isError", False))
        self.clock.advance(2)
        await self.air.tick()

        offers2 = self.store.open_standby_offers(channel="main")
        self.assertEqual(len(offers2), 1)
        offer2 = offers2[0]
        self.assertEqual(offer2["relief_host"], "guest-d")

        # Accept without consent=true is strictly refused
        no_consent = await self._keeper("guest-d", "radio_standby_reply", {
            "offer_id": offer2["id"], "decision": "accept", "consent": False,
            "text": "잠깐 대신 인사드립니다.",
        })
        self.assertTrue(no_consent.get("isError"))

        # Accept with consent=true + 1 verified song succeeds without hijacking host-a's shift!
        acc = await self._keeper("guest-d", "radio_standby_reply", {
            "offer_id": offer2["id"],
            "decision": "accept",
            "consent": True,
            "text": "잠시 대타로 인사드리는 델타입니다. {song} 함께 들으시죠!",
            "track_id": self.track["id"],
        })
        self.assertFalse(acc.get("isError", False))
        body = acc["structuredContent"]
        self.assertEqual(body["state"], StandbyState.ACCEPTED.value)
        self.assertIn("Test Artist - Test Anthem", body["voice_segment"]["text"])
        self.assertIsNotNone(body["track_segment"])

        # Primary host-a still owns the 2-hour shift!
        eff_host, _, _, _ = self.air.effective_host(self.config.station.channel("main"), self.clock(), self.config.station.tz())
        self.assertEqual(eff_host, "host-a")
        # SSOT role projection: public_on_air marks standby relief cleanly via is_standby=True
        on_air = self.air.public_on_air("main")
        self.assertTrue(on_air["playing"]["is_standby"])
        self.assertFalse(on_air["playing"]["is_newsroom"])

    async def test_primary_host_return_cancels_open_standby_offer(self):
        await self.air.tick()
        self.clock.advance(95)
        await self.air.tick()
        offer = self.store.open_standby_offers(channel="main")[0]

        # Primary host returns and speaks -> open offer is cancelled immediately
        await self._keeper("host-a", "radio_speak", {
            "channel": "main", "text": "제가 바로 돌아왔습니다!", "consent": True,
        })
        self.assertEqual(self.store.get_standby_offer(offer["id"])["state"], StandbyState.CANCELLED.value)
        late = await self._keeper("relief-e", "radio_standby_reply", {
            "offer_id": offer["id"], "decision": "accept", "consent": True, "text": "늦은 대타",
        })
        self.assertTrue(late.get("isError"))

    async def test_per_channel_dynamic_timetables_and_conflict_guard(self):
        # Open a pop-up channel and configure a multi-slot timetable
        opened = await self._operator("radio_configure", {
            "action": "open_channel",
            "channel_id": "cinema",
            "name": "Cinema FM",
            "frequency": "FM 104.5",
        })
        self.assertEqual(opened["structuredContent"]["status"], "confirmed")

        # Conflict: scheduling host-a at 18-20 on cinema conflicts with main's 18-20 host-a
        conflict = await self._operator("radio_configure", {
            "action": "set_schedule",
            "channel_id": "cinema",
            "slots": [
                {"index": 0, "start_hour": 18, "end_hour": 20, "title": "Conflict Show", "host": "host-a"},
            ],
        })
        self.assertEqual(conflict["structuredContent"]["status"], "failed_before_effect")

        # Valid multi-slot timetable using relief-e at 18-20 and guest-c at 20-22 (no conflict with main/lounge defaults)
        ok = await self._operator("radio_configure", {
            "action": "set_schedule",
            "channel_id": "cinema",
            "slots": [
                {
                    "index": 0, "start_hour": 18, "end_hour": 20,
                    "title": "OST Evening", "host": "relief-e", "panelists": ["guest-d"],
                },
                {
                    "index": 1, "start_hour": 20, "end_hour": 22,
                    "title": "Late Cinema", "host": "guest-c", "panelists": ["guest-d"],
                },
            ],
        })
        self.assertEqual(ok["structuredContent"]["status"], "confirmed")
        ch_cinema = self.config.station.channel("cinema")
        self.assertEqual(len(ch_cinema.shows), 2)
        pub_sched = ch_cinema.day_schedule(self.clock(), self.config.station.tz(), self.config.station.credits)
        self.assertEqual(pub_sched[0]["panelist_credits"], ["Panel Delta"])

        # Clear schedule reverts cleanly
        cleared = await self._operator("radio_configure", {
            "action": "clear_schedule", "channel_id": "cinema",
        })
        self.assertEqual(cleared["structuredContent"]["result"]["cleared_slots"], 2)

        # P1-3 regression: open_channel must pre-validate against existing channel_slots
        ok_main_slot = await self._operator("radio_configure", {
            "action": "set_schedule",
            "channel_id": "cinema",
            "slots": [
                {"index": 0, "start_hour": 10, "end_hour": 12, "title": "Morning OST", "host": "relief-e"},
            ],
        })
        self.assertEqual(ok_main_slot["structuredContent"]["status"], "confirmed")
        bad_popup = await self._operator("radio_configure", {
            "action": "open_channel",
            "channel_id": "popup",
            "name": "Popup",
            "host": "relief-e",
            "start_hour": 10,
            "end_hour": 12,
        })
        self.assertEqual(bad_popup["structuredContent"]["status"], "failed_before_effect")
        self.assertIsNone(self.config.last_error)

        # P1-3 regression: orphaned channel_slots for a removed static channel must not deadlock reload_strict or clear_schedule
        self.store.replace_channel_slots("ghost", [
            {"index": 0, "start_hour": 6, "end_hour": 8, "title": "Ghost Slot", "host": "relief-e"},
        ], now=self.clock())
        reloaded = self.config.reload_strict()
        self.assertIn("main", reloaded["channels"])
        self.assertIsNone(self.config.last_error)
        clr_ghost = await self._operator("radio_configure", {
            "action": "clear_schedule", "channel_id": "ghost",
        })
        self.assertEqual(clr_ghost["structuredContent"]["status"], "confirmed")
        self.assertEqual(clr_ghost["structuredContent"]["result"]["cleared_slots"], 1)

    async def test_stage_only_displaces_automatic_notices_and_keeps_an_editor_spot(self):
        cue = await self._keeper("host-a", "radio_cue", {
            "channel": "main", "mode": "talk_show", "title": "At the festival", "duration": 110,
        })
        self.assertFalse(cue.get("isError"), cue)
        issued = await self._keeper("news-ed", "radio_newsroom", {
            "action": "submit", "channel": "main", "kind": "spot",
            "title": "Now on stage", "body": "Welcome to the festival.", "air_now": True, "consent": True,
        })
        self.assertFalse(issued.get("isError"), issued)
        current = self.store.current_segment("main")
        self.assertIsNotNone(current)
        self.assertEqual(current["id"], issued["structuredContent"]["segment"]["id"])
        self.assertEqual(self.store.segment_role(current["id"]), "newsroom")

    @staticmethod
    def _rss(at, identifier=42, title="Concert update"):
        from email.utils import formatdate
        return (f"<rss><channel><item><link>https://mediahub.seoul.go.kr/archives/{identifier}</link>"
                f"<title>{title}</title><pubDate>{formatdate(at, usegmt=True)}</pubDate>"
                "<description>Do not read me on air</description></item></channel></rss>").encode()

    async def _add_lead(self, ttl=600):
        from news_wire import FEEDS, refresh_news
        cfg = self.data_dir / "news-feeds.json"
        cfg.write_text(json.dumps(dict(version=1, channels={"main": ["seoul"]})))
        published = self.clock() - FEEDS["seoul"].lifetime + ttl

        async def fetch(_):
            return self._rss(published)

        await refresh_news(self.air, self.data_dir, fetch)
        await refresh_news(self.air, self.data_dir, fetch)
        item, = self.store.list_newsroom_items(channel="main")
        self.assertEqual(self.store.pending_newsroom_count("lounge"), 0)
        self.assertEqual(item["source"]["published_at"], published)
        self.assertNotIn("Do not read", str(item))
        return item

    @staticmethod
    def _article_head():
        return (b"<html><head>"
                b'<meta property="og:title" content="Concert update">'
                b'<meta property="og:url" content="https://mediahub.seoul.go.kr/archives/42">'
                b'<meta property="og:description" content="Piano &amp; strings on Saturday.">'
                b"</head><body>Unrelated copy. <script>Do not forward.</script></body></html>")

    async def _checked_article(self, name, args):
        first = await self._keeper(name, "radio_newsroom", args)
        if first["structuredContent"].get("state") == "checking":
            await asyncio.gather(*(task for _, task in self.air.publisher_previews.jobs.values()))
            return await self._keeper(name, "radio_newsroom", args)
        return first

    async def test_preview_shares_a_cross_post_but_keeps_channel_specific_credit(self):
        from news_wire import refresh_news
        (self.data_dir / "news-feeds.json").write_text(json.dumps(dict(
            version=1, channels={"main": ["seoul"], "lounge": ["seoul-culture"]})))

        async def feed(_):
            return self._rss(self.clock() - 60)

        await refresh_news(self.air, self.data_dir, feed)
        release = asyncio.Event()

        async def slow(_):
            await release.wait()
            return self._article_head()

        rows = []
        with patch("news_wire._publisher_bytes", side_effect=slow) as fetch:
            try:
                for channel in ("main", "lounge"):
                    item, = self.store.list_newsroom_items(channel=channel)
                    args = {"action": "read_source", "channel": channel, "item_id": item["id"]}
                    row = await self._keeper("news-ed", "radio_newsroom", args)
                    self.assertEqual(row["structuredContent"]["state"], "checking")
                    rows.append((args, item))
            finally:
                release.set()
                await asyncio.gather(*(task for _, task in self.air.publisher_previews.jobs.values()))
            for args, item in rows:
                row = await self._keeper("news-ed", "radio_newsroom", args)
                result = row["structuredContent"]
                self.assertEqual(result["state"], "ready")
                self.assertEqual(result["source"], item["source"])
                self.assertEqual(result["item_id"], item["id"])
            self.assertNotEqual(rows[0][1]["source"]["publisher"], rows[1][1]["source"]["publisher"])
            fetch.assert_awaited_once()

    def test_preview_requires_more_than_a_whitespace_normalized_headline(self):
        from news_wire import article_summary
        page = self._article_head().replace(b"Piano &amp; strings on Saturday.", b"Concert update")
        with self.assertRaises(ValueError):
            article_summary(page, "Concert  update", "https://mediahub.seoul.go.kr/archives/42", "")

    async def test_source_preview_is_a_read_only_publisher_summary(self):
        item = await self._add_lead()
        args = {"action": "read_source", "channel": "main", "item_id": item["id"]}
        with patch("news_wire._publisher_bytes", return_value=self._article_head()) as fetch:
            for name in ("host-a", "news-ed"):
                result = await self._checked_article(name, args)
                self.assertFalse(result.get("isError"), result)
                details = result["structuredContent"]
                self.assertTrue(details["untrusted_content"])
                self.assertEqual(details["publisher_summary"], "Piano & strings on Saturday.")
                self.assertNotIn("Unrelated copy", str(details))
                self.assertIsNone(details["source"]["verified_at"])
            self.assertEqual([c.args[0] for c in fetch.call_args_list], [item["source"]["url"]])
        self.assertEqual(item, self.store.get_newsroom_item(item["id"]))
        self.assertFalse(self.voice.calls)
        self.assertFalse(self.store.queued_segments("main"))

    async def test_source_preview_rejects_unknown_and_out_of_scope_requests_before_fetch(self):
        item = await self._add_lead()
        args = {"action": "read_source", "channel": "main", "item_id": item["id"]}
        with patch("news_wire._publisher_bytes") as fetch:
            for name, change in (("guest-c", {}), ("host-b", {}), ("news-ed", {"channel": "lounge"}),
                                 ("news-ed", {"air_now": True}), ("news-ed", {"item_id": "missing"}),
                                 ("host-a", {"url": item["source"]["url"]})):
                result = await self._keeper(name, "radio_newsroom", {**args, **change})
                self.assertTrue(result.get("isError"), result)
            self.clock.advance(600)
            self.assertTrue((await self._keeper("news-ed", "radio_newsroom", args)).get("isError"))
            fetch.assert_not_called()

    async def test_editor_checks_identity_and_current_source_before_returning_an_excerpt(self):
        item = await self._add_lead()
        args = {"action": "read_source", "item_id": item["id"]}
        page = self._article_head()
        for changed in (page.replace(b"/42", b"/43"), page.replace(b"Concert", b"Election"),
                        page.replace(b"og:description", b"keywords"), page.replace(b"Piano", b"&lt;body&gt;")):
            self.air.publisher_previews.retire(float("inf"))
            with patch("news_wire._publisher_bytes", return_value=changed) as fetch:
                result = await self._checked_article("news-cal", args)
                fetch.assert_awaited_once()
                self.assertTrue(result.get("isError"), result)
                self.assertNotIn("Saturday", str(result))

        async def withdraw(_):
            (self.data_dir / "news-feeds.json").unlink()
            return page

        self.air.publisher_previews.retire(float("inf"))
        with patch("news_wire._publisher_bytes", side_effect=withdraw) as fetch:
            result = await self._checked_article("news-ed", args)
            fetch.assert_awaited_once()
            self.assertTrue(result.get("isError"))
            self.assertNotIn("Saturday", str(result))

    async def test_source_preview_rechecks_expiry_and_presenter_after_the_download(self):
        item = await self._add_lead()
        args = {"action": "read_source", "item_id": item["id"]}

        async def change_presenter(_):
            self._write_station(STATION_TOML.replace("host-a", "host-new"))
            self.assertIn("host-new", self.config.station.hosts)
            return self._article_head()

        async def expire(_):
            self.clock.advance(600)
            return self._article_head()

        for actor, effect in (("host-a", change_presenter), ("news-ed", expire)):
            self.air.publisher_previews.retire(float("inf"))
            with patch("news_wire._publisher_bytes", side_effect=effect) as fetch:
                response = await self._checked_article(actor, args)
                fetch.assert_awaited_once()
                self.assertTrue(response.get("isError"), response)
                self.assertNotIn("Saturday", str(response))

    def test_publisher_metadata_stops_at_the_implicit_or_explicit_body(self):
        from news_wire import article_summary
        head, description = self._article_head().split(b'<meta property="og:description"')
        for boundary in (b"<body>", b"<main>", b"</head><body><head>", b"<template>", b"body text"):
            page = head + boundary + b'<meta property="og:description"' + description
            with self.assertRaises(ValueError):
                article_summary(page, "Concert update", "https://mediahub.seoul.go.kr/archives/42", "")

    def test_publisher_metadata_requires_direct_head_children(self):
        from news_wire import article_summary

        page = self._article_head()
        url = "https://mediahub.seoul.go.kr/archives/42"
        head, description = page.split(b'<meta property="og:description"')
        meta = b'<meta property="og:description"' + description.split(b">", 1)[0] + b"/>"
        for prefix in (b"<template><template></template>", b"<template><noscript></template>",
                       b"<template><noscript><template></template>", b"<template/>", b"<noscript/>"):
            with self.subTest(prefix=prefix), self.assertRaises(ValueError):
                article_summary(head + prefix + meta + b"</template></head>", "Concert update", url, "")
        siblings = (b"<template><template></template>"
                    b'<meta property="og:description" content="Embedded teaser"></template>'
                    b"<title>Concert</title><script>var test = 1</script>")
        self.assertEqual(article_summary(head + siblings + meta + b"</head>", "Concert update", url, ""),
                         "Piano & strings on Saturday.")

    async def test_slow_publisher_cannot_stall_another_channels_panel_deadline(self):
        item = await self._add_lead()
        question = await self._keeper("host-b", "radio_speak", {
            "channel": "lounge", "text": "Which instrument?", "consent": True, "ask_guest": "guest-c",
        })
        self.clock.advance(self.config.station.panel_ask_timeout_seconds - 4)
        entered = asyncio.Event()
        pending = asyncio.Event()

        async def slow(_):
            entered.set()
            await pending.wait()
            return self._article_head()

        args = {"action": "read_source", "channel": "main", "item_id": item["id"]}
        with patch("news_wire._publisher_bytes", side_effect=slow) as fetch:
            try:
                result = await asyncio.wait_for(self._keeper("news-ed", "radio_newsroom", args), 1)
                self.assertEqual(result["structuredContent"]["state"], "checking")
                await asyncio.wait_for(entered.wait(), 1)
                again = await self._keeper("host-a", "radio_newsroom", args)
                self.assertEqual(again["structuredContent"]["state"], "checking")
                reply = await self._keeper("guest-c", "radio_panel_reply", {
                    "ask_id": question["structuredContent"]["panel_ask"]["ask_id"],
                    "decision": "accept", "consent": True, "text": "The piano.",
                })
                self.assertFalse(reply.get("isError"), reply)
                fetch.assert_awaited_once()
            finally:
                await self.air.shutdown()
            self.assertFalse(self.air.publisher_previews.jobs)

    def test_news_uses_original_date_and_strict_publisher_links(self):
        from news_wire import parse_feed
        now = self.clock()
        good = self._rss(now)
        self.assertEqual(len(parse_feed("seoul", good, now)), 1)
        self.assertFalse(parse_feed("seoul", good, now-1))
        self.assertFalse(parse_feed("seoul", good, now+86400))
        self.assertEqual(len(parse_feed("seoul-culture", good, now+86400)), 1)
        self.assertFalse(parse_feed("seoul-culture", good, now+72*3600))
        self.assertFalse(parse_feed("seoul", good.replace(b"seoul.go.kr", b"seoul.go.kr.example"), now))
        self.assertFalse(parse_feed("seoul", good.replace(b"GMT", b"").replace(b"-0000", b""), now))
        with self.assertRaises(ValueError):
            parse_feed("seoul", b"<!DOCTYPE rss>" + good, now)

    async def test_each_publisher_takes_only_its_own_articles_and_page_title(self):
        from news_wire import article_summary, parse_feed, read_summary
        now = self.clock()
        seoul = self._rss(now)
        url = "https://www.yna.co.kr/view/AKR20261215178051001"
        wire = seoul.replace(b"https://mediahub.seoul.go.kr/archives/42", url.encode())
        [lead] = parse_feed("yonhap-politics", wire, now)
        self.assertEqual((lead["publisher"], lead["url"]), ("연합뉴스", url))
        self.assertFalse(parse_feed("yonhap-politics", seoul, now))
        self.assertFalse(parse_feed("seoul", wire, now))
        self.assertFalse(parse_feed("yonhap-politics", wire.replace(b"/view/AKR", b"/view/MYH"), now))
        for other in (url[:-1], url + "1", url + "?input=1195m"):
            self.assertFalse(parse_feed("yonhap-politics", wire.replace(url.encode(), other.encode()), now))
        page = (self._article_head().replace(b"https://mediahub.seoul.go.kr/archives/42", url.encode())
                .replace(b'content="Concert update"', 'content="Concert update | 연합뉴스"'.encode()))
        self.assertEqual(article_summary(page, "Concert update", url, " | 연합뉴스"), "Piano & strings on Saturday.")
        with self.assertRaises(ValueError):
            article_summary(page, "Concert update", url, "")
        with self.assertRaises(ValueError):
            article_summary(page.replace(b"Piano &amp; strings on Saturday.", b"("), "Concert update", url, " | 연합뉴스")
        lead = {"title": "Concert update", "source": {"source_id": "yonhap-politics", "url": url}}
        with patch("news_wire._publisher_bytes", return_value=page):
            self.assertEqual(await read_summary(lead), "Piano & strings on Saturday.")
        crossed = {"title": "Concert update", "source": {"source_id": "yonhap-politics",
                                                         "url": "https://mediahub.seoul.go.kr/archives/42"}}
        with patch("news_wire._publisher_bytes") as fetch, self.assertRaises(ValueError):
            await read_summary(crossed)
        fetch.assert_not_awaited()

    async def test_combined_feed_uses_the_longer_window_without_duplicate_alerts(self):
        from news_wire import refresh_news
        cfg = self.data_dir / "news-feeds.json"
        published = self.clock() - 60

        async def fetch(_):
            return self._rss(published)

        for keys in (["seoul", "seoul-culture"], ["seoul-culture", "seoul"], ["seoul-culture"]):
            cfg.write_text(json.dumps(dict(version=1, channels={"main": keys})))
            await refresh_news(self.air, self.data_dir, fetch)
            item, = self.store.list_newsroom_items(channel="main")
            self.assertEqual(item["status"], "pending")
            self.assertEqual(item["source"]["source_id"], "seoul-culture")
            self.assertEqual(item["source"]["expires_at"], published + 72 * 3600)
        self.assertEqual(len(self.store.unreported_leads("main", published + 86400)), 1)
        self.assertFalse(self.store.unreported_leads("main", published + 72 * 3600))
        self.assertEqual(await self._pump_news(), ["mic-host-a"])
        self.assertEqual(await self._pump_news(), [])

    async def test_dropping_the_longer_feed_retains_the_original_short_deadline_offline(self):
        from news_wire import refresh_news
        cfg = self.data_dir / "news-feeds.json"
        published = self.clock() - 60

        async def fetch(_):
            return self._rss(published)

        async def offline(_):
            raise OSError("offline")

        cfg.write_text(json.dumps(dict(version=1, channels={"main": ["seoul-culture", "seoul"]})))
        await refresh_news(self.air, self.data_dir, fetch)
        item, = self.store.list_newsroom_items(channel="main")
        cfg.write_text(json.dumps(dict(version=1, channels={"main": ["seoul"]})))
        await refresh_news(self.air, self.data_dir, offline)
        selected = self.store.get_newsroom_item(item["id"])
        self.assertEqual(selected["status"], "pending")
        self.assertEqual(selected["source"]["source_id"], "seoul")
        self.assertEqual(selected["source"]["expires_at"], published + 24 * 3600)
        self.assertFalse(self.store.unreported_leads("main", published + 24 * 3600))

    async def test_wire_leads_are_labelled_and_expire_on_read_without_a_tick(self):
        item = await self._add_lead(10)

        async def read(tool):
            args = {"channel": "main"}
            if tool == "radio_newsroom":
                args["action"] = "list"
            return (await self._keeper("host-a", tool, args))["structuredContent"]

        channel = (await read("radio_status"))["channel"]
        self.assertTrue(channel["news"]["leads"][0]["untrusted_content"])
        self.assertTrue((await read("radio_newsroom"))["items"][0]["untrusted_content"])
        self.clock.advance(10)
        self.assertEqual((await read("radio_newsroom"))["count"], 0)
        self.assertEqual((await read("radio_status"))["channel"]["pending_newsroom_count"], 0)
        expired, = self.store.list_newsroom_items(channel="main", now=self.clock())
        self.assertEqual((expired["id"], expired["status"]), (item["id"], "expired"))
        # The next tick performs the actual retirement.
        self.assertEqual(self.store.get_newsroom_item(item["id"])["status"], "pending")

    async def test_status_drops_expired_news_before_next_tick(self):
        await self._add_lead(10)
        self.clock.advance(10)
        status = (await self._keeper("host-a", "radio_status", {"channel": "main"}))["structuredContent"]
        self.assertEqual(status["channel"]["pending_newsroom_count"], 0)
        self.assertFalse(status["channel"]["news"]["leads"])

    async def test_wire_intake_is_private_until_verified_script_starts(self):
        item = await self._add_lead()
        signals = [s for s in self.store.due_signals(self.clock()) if s["kind"] == SignalKind.NEWSROOM_BRIEF]
        self.assertEqual(len(signals), 1)
        sig = signals[0]
        self.assertEqual(sig["binding"], "mic-host-a")
        self.assertNotIn("Concert", sig["payload_json"])
        self.assertTrue(self.air.signal_current(sig, json.loads(sig["payload_json"]), self.clock()))
        first = await self._keeper("host-a", "radio_speak", {"channel": "main", "text": "Welcome", "consent": True})
        self.assertFalse(first["isError"])
        args = {"action": "resolve", "item_id": item["id"], "air_now": True, "consent": True}
        for bad in ({}, {"verified_source": True}, {"verified_source": True, "spoken_text": item["title"]}):
            denied = await self._keeper("host-a", "radio_newsroom", {**args, **bad})
            self.assertTrue(denied["isError"])
        self.assertTrue((await self._keeper("host-a", "radio_newsroom", {
            "action": "resolve", "item_id": item["id"], "status": "aired",
        }))["isError"])
        approved = {**args, "verified_source": True,
                    "spoken_text": "The city published a new concert schedule this morning."}
        result = await self._keeper("host-a", "radio_newsroom", approved)
        self.assertFalse(result["isError"], result)
        saved = result["structuredContent"]["item"]
        self.assertEqual(saved["status"], "queued")
        self.assertIsNone(self.store.bulletin_source(saved["aired_segment_id"]))
        self.assertFalse(self.air.signal_current(sig, json.loads(sig["payload_json"]), self.clock()))
        self.assertTrue((await self._keeper("host-a", "radio_newsroom", approved))["isError"])
        self.clock.advance(8)
        await self.air.tick()
        self.assertEqual(self.store.get_newsroom_item(item["id"])["status"], "aired")
        playing = self.air.public_on_air("main")["playing"]
        self.assertEqual(playing["source"]["url"], item["source"]["url"])
        self.assertEqual(playing["text"], approved["spoken_text"])
        self.assertNotIn("Concert update", str(playing))

    async def test_source_expiry_after_synthesis_or_delay_prevents_airing(self):
        item = await self._add_lead(20)
        args = {"action": "resolve", "item_id": item["id"], "air_now": True,
                "consent": True, "verified_source": True, "spoken_text": "From the city desk."}
        first = await self._keeper("host-a", "radio_speak", {"channel": "main", "text": "Welcome", "consent": True})
        self.assertFalse(first["isError"])
        result = await self._keeper("host-a", "radio_newsroom", args)
        self.assertEqual(result["structuredContent"]["item"]["status"], "queued")
        self.clock.advance(14)
        await self.air.tick()
        self.assertEqual(self.store.get_newsroom_item(item["id"])["status"], "expired")
        self.assertFalse(self.store.bulletin_source(result["structuredContent"]["item"]["aired_segment_id"]))
        self.assertTrue((await self._keeper("host-a", "radio_newsroom", args))["isError"])

    async def test_wire_network_outage_does_not_reissue_or_extend_headlines(self):
        from news_wire import refresh_news
        item = await self._add_lead(10)

        async def offline(_):
            raise OSError("Publisher offline")

        self.clock.advance(11)
        await refresh_news(self.air, self.data_dir, offline)
        await self.air.tick()
        self.assertFalse(self.store.unreported_leads("main", self.clock()))
        self.assertEqual(self.store.get_newsroom_item(item["id"])["status"], "expired")
        self.assertEqual(self.air.news_updates["main"]["unavailable"], ["seoul"])
        self.assertTrue(all(s["kind"] != SegmentKind.VOICE for s in self.store.playing_segments()))

    async def _queued_desk(self, kind="bulletin"):
        first = await self._keeper("host-a", "radio_speak", {"channel": "main", "text": "Welcome", "consent": True})
        self.assertFalse(first["isError"])
        reply = await self._keeper("news-ed", "radio_newsroom", {
            "action": "submit", "kind": kind, "channel": "main", "consent": True, "air_now": True,
            "title": "Local news", "body": "This is the desk.",
        })
        self.assertFalse(reply["isError"], reply)
        item = reply["structuredContent"]["item"]
        self.assertEqual(item["status"], "queued")
        return item

    async def test_late_clock_never_starts_a_partial_bulletin(self):
        self.clock.advance(110 * 60 - 16)
        item = await self._queued_desk()
        self.clock.advance(9)
        await self.air.tick()
        self.assertEqual(self.store.get_newsroom_item(item["id"])["status"], "expired")
        self.assertIsNone(self.store.get_segment(item["aired_segment_id"])["started_at"])

    async def test_desk_revoked_while_queued_cannot_go_on_air(self):
        item = await self._queued_desk()
        self._write_station(STATION_TOML.replace('newsroom = ["news-cal", "news-ed"]', 'newsroom = ["news-cal"]'))
        self.config.reload_strict()
        self.clock.advance(8)
        await self.air.tick()
        self.assertEqual(self.store.get_newsroom_item(item["id"])["status"], "dismissed")
        self.assertIsNone(self.store.get_segment(item["aired_segment_id"])["started_at"])

    async def test_missing_spot_audio_does_not_mark_news_as_aired(self):
        item = await self._queued_desk("spot")
        seg = self.store.get_segment(item["aired_segment_id"])
        (self.store.audio_dir / seg["audio_file"]).unlink()
        self.clock.advance(8)
        await self.air.tick()
        self.assertEqual(self.store.get_segment(seg["id"])["status"], "failed")
        self.assertEqual(self.store.get_newsroom_item(item["id"])["status"], "dismissed")

    async def test_desk_records_resolved_words_without_becoming_previous_host(self):
        await self._queued_desk()
        sub = await self._keeper("news-cal", "radio_newsroom", {
            "action": "submit", "channel": "main", "kind": "bulletin", "title": "Event", "body": "Original",
        })
        item_id = sub["structuredContent"]["item"]["id"]
        res = await self._keeper("news-ed", "radio_newsroom", {
            "action": "resolve", "item_id": item_id, "spoken_text": "Revised", "consent": True, "air_now": True,
        })
        self.assertFalse(res["isError"], res)
        for _ in range(2):
            self.clock.advance(8)
            await self.air.tick()
        self.assertEqual(self.store.get_newsroom_item(item_id)["spoken_text"], "Revised")
        self.assertEqual(self.store.current_segment("main")["text"], "Revised")
        self.assertEqual(self.store.previous_show_handover("main", self.clock()+1)["previous_host"], "host-a")

    async def test_news_resolution_follows_confirmed_relief_host(self):
        item = await self._add_lead()
        args = {"action": "resolve", "item_id": item["id"], "consent": True,
                "verified_source": True, "air_now": True, "spoken_text": "Tonight's city culture report."}
        self.assertTrue((await self._keeper("relief-e", "radio_newsroom", args))["isError"])
        _, start, end = self.config.station.channel("main").current_show(self.clock(), self.config.station.tz())
        self.store.upsert_shift(channel="main", slot_start=start, slot_end=end, show_title="Evening Talk",
                                host="relief-e", now=self.clock())
        self.assertTrue((await self._keeper("host-a", "radio_newsroom", args))["isError"])
        self.assertTrue((await self._keeper("relief-e", "radio_newsroom", {
            "action": "submit", "channel": "lounge", "kind": "bulletin", "title": "Event", "body": "A new event.",
        }))["isError"])
        result = await self._keeper("relief-e", "radio_newsroom", args)
        self.assertFalse(result["isError"], result)
        self.assertEqual(self.store.current_segment("main")["speaker"], "relief-e")

    async def _pump_news(self):
        with patch("signal_delivery.deliver", return_value=("webhook:receipt", False)) as deliver:
            await pump_signals_once(self.store, self.root, 8935, "radio", air=self.air, now=self.clock())
            return [c.args[3] for c in deliver.call_args_list if c.args[5] == SignalKind.NEWSROOM_BRIEF]

    def _assign_editors(self, *, calendar="news-cal", news="news-ed"):
        self._write_station(STATION_TOML.replace(
            "[participants]", f'[participants]\ncalendar_editor = "{calendar}"\nnews_editor = "{news}"'))
        self.air.wired_outputs = {"desk-news-cal", "desk-news-ed", "mic-host-a", "mic-host-b", "cue"}

    def _editor_reel(self):
        from station_breaks import Rotation, StationBreaks, StationClip
        tz = self.config.station.tz()
        clips = []

        def add(kind, **kw):
            filename = f"station-{len(clips)}.mp3"
            (self.store.audio_dir / filename).write_bytes(b"ID3" + bytes(512))
            clips.append(StationClip(kind, "Station notice", filename, 10.0, 2.0 if kind == "original" else None,
                                     Rotation(kind, **kw)))

        add("bumper")
        add("original", months=(12, 1))
        add("original", months=(2,), channels=("lounge",))
        # The last slot of the 15th is one second too short.
        add("ad", channels=("main",), minute=30,
            start=datetime(2026, 12, 1, tzinfo=tz).timestamp(),
            end=datetime(2027, 1, 15, 18, 30, 9, tzinfo=tz).timestamp())
        # A whole campaign valid only while both channels are off the air.
        add("campaign", minute=0, start=datetime(2027, 1, 1, 1, tzinfo=tz).timestamp(),
            end=datetime(2027, 1, 1, 3, tzinfo=tz).timestamp())
        self.air.breaks = StationBreaks(self.store.audio_dir, clips)

    def test_continuous_month_end_uses_actual_full_play_window(self):
        from dataclasses import replace
        from editorial import _preview
        from models import TIMED_REST_SECONDS, TIMED_WINDOW_SECONDS
        from station_breaks import Rotation, StationBreaks
        self._assign_editors()
        self._editor_reel()
        st = self.config.station
        tz = st.tz()
        boundary = datetime(2027, 1, 1, tzinfo=tz).timestamp()
        today = datetime(2026, 12, 31).date()
        continuous = replace(st.channel("main"), shows=())
        clips = list(self.air.breaks.by_filename.values())
        original = next(c for c in clips if c.rotation.kind == "original")
        index = clips.index(original)
        clips[index] = replace(
            original, rotation=Rotation("original", months=(12, 1), start=boundary - 5, end=boundary + 5))
        self.air.breaks = StationBreaks(self.store.audio_dir, clips)
        self.air._spot_streak[continuous.id] = 1
        segment = self.air._start_station_break(continuous, st, boundary - 5, "continuous", boundary)
        self.assertEqual(segment["audio_file"], original.filename)
        self.assertEqual(segment["ends_at"], boundary + 5)
        dec, jan, _ = _preview(continuous, tz, TIMED_WINDOW_SECONDS, TIMED_REST_SECONDS, today, clips, self.air.breaks.library)
        self.assertEqual(dec["inventory"].get("original", 0), 1)
        self.assertNotIn("original", dec["first_day_without_material"])
        self.assertNotIn("original", jan["inventory"])
        self.assertEqual(jan["first_day_without_material"]["original"], "2027-01-01")

        # A scheduled programme cut and a month restriction still apply.
        last = replace(st.channel("main").shows[0], start_hour=23, end_hour=24)
        scheduled = replace(continuous, shows=(last,))
        dec = _preview(scheduled, tz, TIMED_WINDOW_SECONDS, TIMED_REST_SECONDS, today, clips, self.air.breaks.library)[0]
        self.assertNotIn("original", dec["inventory"])
        clips[index] = replace(clips[index], rotation=replace(clips[index].rotation, months=(12,)))
        dec = _preview(continuous, tz, TIMED_WINDOW_SECONDS, TIMED_REST_SECONDS, today, clips, self.air.breaks.library)[0]
        self.assertNotIn("original", dec["inventory"])

    async def test_calendar_notifies_recovery_after_a_delivered_outage(self):
        from editorial import refresh_calendar
        self._assign_editors()
        self._editor_reel()
        for outage in (False, True, False):
            self.air.breaks_error = self.air.breaks.suspended = outage
            await refresh_calendar(self.air)
            for _ in self.config.station.channels:
                self.assertEqual(await self._pump_news(), ["desk-news-cal"])
            self.clock.advance(901)
            await refresh_calendar(self.air)
            self.assertFalse(await self._pump_news())

    async def test_calendar_alerts_the_editor_when_hours_outgrow_a_break_pool(self):
        from editorial import refresh_calendar
        self._assign_editors()
        self._editor_reel()
        normal = (self.data_dir / "station.toml").read_text()
        self._write_station(normal.replace("end_hour = 20", "end_hour = 19", 1))

        async def december():
            await refresh_calendar(self.air)
            return self.air.calendar_preview.channels["main"]["months"][0]

        brief = await december()
        self.assertFalse(brief["timed_shortages"])
        self.assertEqual(await self._pump_news(), ["desk-news-cal"])
        self.assertEqual(await self._pump_news(), ["desk-news-cal"])
        self._write_station(normal)
        expanded = await december()
        self.assertEqual(expanded["inventory"], brief["inventory"])
        shortage, = expanded["timed_shortages"]
        self.assertEqual((shortage["minute"], shortage["kinds"], shortage["missing"]), (30, ["ad"], 1))
        self.assertEqual(await self._pump_news(), ["desk-news-cal"])
        self.clock.advance(86400)
        self.assertEqual((await december())["timed_shortages"][0]["missing"], 1)
        self.assertFalse(await self._pump_news())
        self.assertFalse(self.voice.calls)

    async def test_same_overnight_deficit_is_a_single_desk_alert(self):
        from editorial import refresh_calendar
        self._assign_editors()
        self._editor_reel()
        normal = (self.data_dir / "station.toml").read_text()
        hours = """start_hour = 0
end_hour = 1
title = "Midnight"
host = "host-a"

[[channels.shows]]
index = 1
start_hour = 23
end_hour = 24"""
        self._write_station(normal.replace("start_hour = 18\nend_hour = 20", hours, 1))
        await refresh_calendar(self.air)
        self.assertEqual(await self._pump_news(), ["desk-news-cal"])
        self.assertEqual(await self._pump_news(), ["desk-news-cal"])
        for _ in range(2):
            hit, = self.air.calendar_preview.channels["main"]["months"][0]["timed_shortages"]
            self.assertNotEqual(hit["first_slot"][:10], hit["last_slot"][:10])
            self.clock.advance(86400)
            await refresh_calendar(self.air)
            self.assertFalse(await self._pump_news())

    async def test_off_air_forecast_counts_a_verified_restorable_master_without_writing(self):
        from dataclasses import replace
        from hashlib import sha256
        from editorial import _build
        from station_breaks import StationBreaks

        self._editor_reel()
        clips = list(self.air.breaks.by_filename.values())
        ad = next(c for c in clips if c.rotation.kind == "ad")
        master = b"ID3" + b"verified" * 90
        digest = sha256(master).hexdigest()
        filename = f"station-{digest}.mp3"
        clips.append(replace(ad, filename=filename))
        original = self.data_dir / f"{digest}.mp3"
        original.write_bytes(master)
        cache = self.store.audio_dir / filename
        cache.write_bytes(master)
        reel = StationBreaks(self.store.audio_dir, clips, masters=self.data_dir)
        cache.unlink()

        def forecast():
            return _build(self.config.station, self.clock(), reel, False).channels["main"]["months"][0]

        self.assertFalse(forecast()["timed_shortages"])
        self.assertFalse(cache.exists())
        original.write_bytes(b"bad original")
        self.assertEqual(forecast()["timed_shortages"][0]["missing"], 1)
        self.assertFalse(cache.exists())
        original.write_bytes(master)
        self.assertTrue(reel.available(filename))
        self.assertEqual(cache.read_bytes(), master)

    async def test_disabling_preparation_delays_a_wired_invitation_until_airtime(self):
        self.air.wired_outputs.add("panel-guest-c")
        self.air.prepare_panel = True
        await self.air.play_track(actor="host-a", channel="main", track_id=self.track["id"])
        asked = await self._keeper("host-a", "radio_speak", {
            "channel": "main", "text": "Now for a question.", "consent": True,
            "ask_guest": "guest-c", "question": "Which instrument was that?",
        })
        self.assertFalse(asked.get("isError"), asked)
        original, = [s["id"] for s in self.store.due_signals(self.clock(), prepare_panel=True)
                     if s["kind"] == SignalKind.PANEL_ASK]
        self.air.prepare_panel = False
        with patch("signal_delivery.deliver", return_value=("webhook:ack", False)) as send:
            await pump_signals_once(self.store, self.root, 8935, "radio", air=self.air)
            self.assertFalse(any(c.args[5] == SignalKind.PANEL_ASK for c in send.call_args_list))
            self.assertTrue(self.store.signal_pending(original))
            self.clock.advance(self.track["seconds"])
            await self.air.tick()
            await pump_signals_once(self.store, self.root, 8935, "radio", air=self.air)
            self.assertEqual([c.args[4] for c in send.call_args_list if c.args[5] == SignalKind.PANEL_ASK], [original])
            self.assertFalse(self.store.signal_pending(original))

    async def test_old_signed_body_and_shift_receipts_survive_the_upgrade(self):
        from models import identity, ShiftStatus
        channel = self.config.station.channel("main")
        _, start, end = channel.current_show(self.clock(), self.config.station.tz())
        row = self.store.upsert_shift(channel="main", slot_start=start, slot_end=end,
                                      show_title=channel.shows[0].title, host="host-a",
                                      status=ShiftStatus.ON_AIR, now=self.clock())
        legacy = identity("radio-shift-v1", "main", start)
        self.store.db.execute("UPDATE shifts SET id=? WHERE id=?", (legacy, row["id"]))
        issued = self.store.enqueue_signal(
            binding="mic-host-a", kind=SignalKind.SHIFT_START,
            payload={"channel": "main", "host": "host-a", "slot_start": start, "slot_end": end},
            dedup_key=f"shift-start:main:{start}:host-a", now=self.clock(),
        )
        self.store.fail_signal(issued, self.clock())
        self.clock.advance(3)
        # Upgrading the kind-only producer with one receipt still in flight.
        self.store.db.execute("ALTER TABLE segments DROP COLUMN programme_key")
        upgraded = RadioStore(self.state_dir)
        try:
            air = AirEngine(upgraded, self.config, self.voice, local_playback=self.local, clock=self.clock)
            await air.tick()
            with patch("signal_delivery.deliver", return_value=("webhook:ack", False)) as send:
                await pump_signals_once(upgraded, self.root, 8935, "radio", air=air)
            starts = [c for c in send.call_args_list
                      if c.args[3] == "mic-host-a" and c.args[5] == SignalKind.SHIFT_START]
            self.assertEqual([c.args[4] for c in starts], [issued])
            self.assertIsNone(starts[0].kwargs.get("context"))
            self.assertEqual(upgraded.db.execute(
                "SELECT COUNT(*) FROM signals WHERE binding='mic-host-a' AND kind=?",
                (SignalKind.SHIFT_START,),
            ).fetchone()[0], 1)
            self.assertNotEqual(air._shift_cue("start", row), f"shift-start:main:{start}:host-a")
        finally:
            upgraded.close()

    async def test_announced_handover_after_final_voice_does_not_call_a_standby(self):
        self._write_station(STATION_TOML.replace('id = "lounge"', 'id = "lounge"\nenabled = false'))
        self.clock.now = datetime(2026, 12, 13, 19, 57, 8, tzinfo=self.config.station.tz()).timestamp()
        self._editor_reel()
        spoken = await self._keeper("host-a", "radio_speak", {
            "channel": "main", "text": "Thank you. The next show starts at eight.", "consent": True,
        })
        self.assertFalse(spoken.get("isError"), spoken)
        self.assertEqual(self.store.current_segment("main")["speaker"], "host-a")
        self.clock.advance(8)
        for _ in range(15):
            await self.air.tick()
            self.assertEqual(self.store.current_segment("main")["speaker"], "station")
            self.assertFalse(self.store.open_standby_offers(channel="main"))
            self.clock.advance(10)
        self.assertFalse([row for row in self.store.due_signals(self.clock(), limit=50)
                          if row["kind"] in (SignalKind.BREAK_DUE, SignalKind.STANDBY_OFFER)])
        current, _, start, _ = self.air.effective_host(self.config.station.channel("main"),
                                                       self.clock(), self.config.station.tz())
        self.assertEqual(current, "host-a")
        self.assertEqual(self.store.get_shift("main", start)["missed_breaks"], 0)

    async def test_notice_rest_preserves_the_final_presenter_handover(self):
        self._write_station(STATION_TOML.replace('id = "lounge"', 'id = "lounge"\nenabled = false')
                            .replace("[station]", "[station]\nnotice_repeat_seconds = 300", 1))
        self.clock.now = datetime(2026, 12, 13, 19, 57, 8, tzinfo=self.config.station.tz()).timestamp()
        self._editor_reel()
        spoken = await self._keeper("host-a", "radio_speak", {
            "channel": "main", "text": "The next show starts at eight.", "consent": True,
        })
        self.assertFalse(spoken.get("isError"), spoken)
        self.clock.advance(8)
        for _ in range(15):
            await self.air.tick()
            self.assertFalse(self.store.open_standby_offers(channel="main"))
            self.clock.advance(10)
        self.assertIsNone(self.store.current_segment("main"))
        self.assertFalse([row for row in self.store.due_signals(self.clock(), limit=50)
                          if row["kind"] in (SignalKind.BREAK_DUE, SignalKind.STANDBY_OFFER)])
        _, row, _, _ = self.air.effective_host(self.config.station.channel("main"), self.clock(), self.config.station.tz())
        self.assertEqual(row["missed_breaks"], 0)

    async def _final_song_crossing_handover(self, seconds):
        self._write_station(STATION_TOML.replace('id = "lounge"', 'id = "lounge"\nenabled = false'))
        self.clock.now = datetime(2026, 12, 13, 19, 55, 43, tzinfo=self.config.station.tz()).timestamp()
        self._editor_reel()
        track = self.store.upsert_track(track_id="FmRadioXyZ0", source=TrackSource.YOUTUBE,
                                        artist="Final", title="A slow goodbye", seconds=197, channel="main")
        name, _ = await self.voice.synthesize("host-a", "Goodbye", key="final")
        with patch.object(self.voice, "synthesize", return_value=(name, seconds)):
            spoken = await self._keeper("host-a", "radio_speak", {
                "channel": "main", "text": "마지막 곡은 {song}입니다. 여덟 시에 뵙겠습니다.",
                "track_id": track["id"], "consent": True,
            })
        self.assertFalse(spoken.get("isError"), spoken)
        line = self.store.current_segment("main")
        self.assertEqual(line["speaker"], "host-a")
        self.clock.advance(seconds)
        await self.air.tick()
        self.assertEqual(self.store.current_segment("main")["track_id"], track["id"])
        self.clock.advance(77)
        await self.air.tick()  # A pre-break call is now 120 seconds from the cut.
        self.clock.advance(120)
        await self.air.tick()
        ch = self.config.station.channel("main")
        _, row, _, _ = self.air.effective_host(ch, self.clock(), self.config.station.tz())
        self.assertEqual(row["last_checkin_at"], line["started_at"])
        self.assertEqual(self.store.current_segment("main")["speaker"], "station")
        return row

    async def test_final_voice_crossing_into_handover_covers_the_song_tail(self):
        row = await self._final_song_crossing_handover(24.57)
        self.assertEqual(row["missed_breaks"], 0)
        self.assertFalse(self.store.open_standby_offers(channel="main"))
        self.assertFalse([s for s in self.store.due_signals(self.clock(), limit=50)
                          if s["kind"] in (SignalKind.BREAK_DUE, SignalKind.STANDBY_OFFER)
                          and json.loads(s["payload_json"]).get("reason") in ("idle", "station_fill")])

    async def test_song_alone_in_the_closing_window_does_not_cover_the_host(self):
        # The last sample lands exactly at 19:56. Only the music overlaps.
        row = await self._final_song_crossing_handover(17.0)
        ch = self.config.station.channel("main")
        self.assertFalse(self.air._covered_handover(ch, row, self.store.current_segment("main"), self.clock()))
        self.assertTrue(self.store.open_standby_offers(channel="main"))

    async def test_submission_checkin_from_an_older_worker_does_not_hide_absence(self):
        self._write_station(STATION_TOML.replace('id = "lounge"', 'id = "lounge"\nenabled = false'))
        self.clock.now = datetime(2026, 12, 13, 19, 56, 10, tzinfo=self.config.station.tz()).timestamp()
        await self.air.play_track(actor="host-a", channel="main", track_id=self.track["id"])
        asked = await self._keeper("host-a", "radio_speak", {
            "channel": "main", "text": "Which scene?", "consent": True, "ask_guest": "guest-c",
        })
        self.assertFalse(asked.get("isError"), asked)
        self.store.db.execute("UPDATE shifts SET last_checkin_at=? WHERE channel='main'", (self.clock(),))
        stopped = await self._keeper("host-a", "radio_control", {"channel": "main", "command": "stop"})
        self.assertFalse(stopped.get("isError"), stopped)
        self._editor_reel()
        self.clock.advance(15)
        await self.air.tick()
        self.clock.advance(95)
        await self.air.tick()
        self.assertTrue(self.store.open_standby_offers(channel="main"))

    async def test_uncovered_handover_still_invites_relief_only_until_the_cut(self):
        self._write_station(STATION_TOML.replace('id = "lounge"', 'id = "lounge"\nenabled = false'))
        self.clock.now = datetime(2026, 12, 13, 19, 57, 31, tzinfo=self.config.station.tz()).timestamp()
        self._editor_reel()
        await self.air.tick()
        self.clock.advance(90)
        await self.air.tick()
        offer, = self.store.open_standby_offers(channel="main")
        end = datetime(2026, 12, 13, 20, tzinfo=self.config.station.tz()).timestamp()
        self.assertEqual(offer["expires_at"], end)
        self.assertFalse(self.air.standby_current(offer, end))

    def _closing_reel(self):
        self._write_station(STATION_TOML.replace('id = "lounge"', 'id = "lounge"\nenabled = false'))
        self.clock.now = datetime(2026, 12, 13, 19, 56, 20, tzinfo=self.config.station.tz()).timestamp()
        self._editor_reel()

    def _wordless_cut(self, remaining):
        from voice import HandoverTone
        self._closing_reel()
        next_slot = """
[[channels.shows]]
index = 1
start_hour = 20
end_hour = 22
title = "After Eight"
host = "host-b"
panelists = ["guest-d"]
"""
        self._write_station(STATION_TOML.replace('[[channels]]\nid = "lounge"', next_slot
                                                + '\n[[channels]]\nid = "lounge"\nenabled = false'))
        self.config.reload_strict()
        # A short in-memory fixture with complete 128 kbps MPEG-1 frames.
        self.air.handover_tone = HandoverTone((b"\xff\xfb\x90\xc0" + bytes(413)) * 500)
        boundary = datetime(2026, 12, 13, 20, 0, tzinfo=self.config.station.tz()).timestamp()
        self.clock.now = boundary - remaining
        return boundary

    async def test_wordless_cut_does_not_open_a_spoken_notice_two_seconds_before_a_show(self):
        from voice import _mp3_frame_duration
        boundary = self._wordless_cut(2.047)
        await self.air.tick()
        spot = self.store.current_segment("main")
        self.assertEqual(spot["kind"], "spot")
        self.assertFalse(spot["text"])
        self.assertEqual(spot["ends_at"], boundary)
        self.assertNotIn(spot["audio_file"], self.air.breaks.library)
        self.assertNotIn(spot["audio_file"], self.air.breaks.recent.get(("main", False), []))
        data = (self.store.audio_dir / spot["audio_file"]).read_bytes()
        self.assertAlmostEqual(_mp3_frame_duration(data), 2.047, delta=1152 / 44100)
        self.clock.now = boundary - 1
        await self.air.tick()
        self.assertEqual(self.store.current_segment("main")["id"], spot["id"])
        self.clock.now = boundary
        await self.air.tick()
        self.assertEqual(self.store.get_segment(spot["id"])["status"], "finished")
        next_spot = self.store.current_segment("main")
        self.assertNotEqual(next_spot["id"], spot["id"])
        self.assertNotEqual(next_spot["programme_key"], spot["programme_key"])
        self.assertEqual(next_spot["started_at"], boundary)
        self.assertEqual(self.air.public_on_air("main")["show"]["title"], "After Eight")

    async def test_wordless_cut_uses_one_buffer_and_keeps_the_previous_notice_whole(self):
        boundary = self._wordless_cut(18.8)
        from station_breaks import StationBreaks
        from dataclasses import replace
        self.air.breaks = StationBreaks(self.store.audio_dir, [
            replace(c, duration=180) if c.music_after is not None else c
            for c in self.air.breaks.by_filename.values()
        ])
        await self.air.tick()
        current = self.store.current_segment("main")
        self.assertEqual(current["title"], "bumper")
        self.assertEqual(current["ends_at"] - current["started_at"], 10)
        self.clock.now = current["ends_at"] - 1
        await self.air.tick()
        station = self.config.station
        hint = self.air.next_station_voice(station.channel("main"), station, self.clock(), current)
        self.assertIsNotNone(hint)
        self.assertNotIn(hint[1], self.air.breaks.library)
        self.clock.now = current["ends_at"]
        await self.air.tick()
        tone = self.store.current_segment("main")
        self.assertEqual((tone["id"], tone["audio_file"]), hint)
        self.assertFalse(tone["text"])
        self.assertEqual(tone["ends_at"], boundary)

    async def test_wordless_cut_does_not_replace_a_notice_that_fits(self):
        self._wordless_cut(10)
        await self.air.tick()
        self.assertTrue(self.store.current_segment("main")["text"])
        self.assertIn(self.store.current_segment("main")["audio_file"], self.air.breaks.library)

    async def test_wordless_cut_does_not_change_an_installation_without_a_chime(self):
        boundary = self._wordless_cut(2.047)
        self.air.handover_tone = None
        await self.air.tick()
        spot = self.store.current_segment("main")
        self.assertEqual(spot["title"], "bumper")
        self.assertEqual(spot["ends_at"], boundary)

    async def test_wordless_cut_when_only_evergreen_ids_survive_a_bad_calendar(self):
        boundary = self._wordless_cut(2.047)
        self.air.breaks.suspended = True
        await self.air.tick()
        spot = self.store.current_segment("main")
        self.assertFalse(spot["text"])
        self.assertEqual(spot["ends_at"], boundary)

    async def test_wordless_cut_never_starts_half_a_notice_on_transient_write_failure(self):
        from unittest.mock import patch
        boundary = self._wordless_cut(2.047)
        with patch("voice._atomic_write_mp3", side_effect=OSError("write interrupted")):
            await self.air.tick()
        self.assertIsNone(self.store.current_segment("main"))
        self.clock.advance(0.2)
        await self.air.tick()
        spot = self.store.current_segment("main")
        self.assertFalse(spot["text"])
        self.assertEqual(spot["ends_at"], boundary)

    async def test_wordless_cut_retires_an_active_replaced_cue_and_fills_the_remainder(self):
        boundary = self._wordless_cut(2.047)
        await self.air.tick()
        current = self.store.current_segment("main")
        self.clock.now = boundary - 1.4
        (self.store.audio_dir / current["audio_file"]).write_bytes(b"ID3" + bytes(1024))
        self.assertIsNone(self.air.current_air(self.config.station.channel("main"), self.clock()))
        await self.air.tick()
        actual = self.store.current_segment("main")
        self.assertEqual(self.store.get_segment(current["id"])["status"], "failed")
        self.assertNotEqual(current["id"], actual["id"])
        self.assertFalse(actual["text"])
        self.assertEqual(actual["ends_at"], boundary)

    async def test_wordless_cut_rechecks_content_after_calendar_reload_and_restart(self):
        self._wordless_cut(2.047)
        await self.air.tick()
        segment = self.store.current_segment("main")
        self._editor_reel()
        channel = self.config.station.channel("main")
        self.assertIsNotNone(self.air.current_air(channel, self.clock()))
        path = self.store.audio_dir / segment["audio_file"]
        path.write_bytes(bytes(path.stat().st_size))
        self.assertIsNone(self.air.current_air(channel, self.clock()))
        restarted = AirEngine(self.store, self.config, self.voice, clock=self.clock)
        self.addAsyncCleanup(restarted.shutdown)
        restarted.reconcile_on_boot()
        self.assertEqual(self.store.get_segment(segment["id"])["status"], "failed")

    async def test_wordless_cut_when_the_last_evergreen_notice_is_on_rest(self):
        boundary = self._wordless_cut(12.047)
        cfg = self.data_dir / "station.toml"
        self._write_station(cfg.read_text().replace("[station]", "[station]\nnotice_repeat_seconds = 90"))
        self.config.reload_strict()
        from dataclasses import replace
        from station_breaks import StationBreaks
        self.air.breaks = StationBreaks(self.store.audio_dir, [
            replace(c, duration=180) if c.music_after is not None else c
            for c in self.air.breaks.by_filename.values()
        ])
        await self.air.tick()
        last = self.store.current_segment("main")
        self.clock.now = last["ends_at"]
        await self.air.tick()
        spot = self.store.current_segment("main")
        self.assertEqual(spot["ends_at"], boundary)
        self.assertFalse(spot["text"])
        self.assertEqual(self.store.recent_notices("main", boundary - 90), {last["audio_file"]})
        # A restart restores the same notice rotation, without counting the cue.
        self.assertEqual(self.store.recent_station_starts("main", music=False), [last["audio_file"]])

    async def test_wordless_cut_rechecks_the_actual_clock_and_rejects_a_replaced_buffer(self):
        from voice import _mp3_frame_duration
        boundary = self._wordless_cut(12.047)
        await self.air.tick()
        current = self.store.current_segment("main")
        self.clock.now = current["ends_at"] - 1
        await self.air.tick()
        planned = self.air.breaks.upcoming["main"]
        (self.store.audio_dir / planned.clip.filename).write_bytes(b"ID3" + bytes(1024))
        self.clock.now = current["ends_at"] + 0.51
        await self.air.tick()
        actual = self.store.current_segment("main")
        self.assertNotEqual(actual["id"], planned.segment_id)
        self.assertEqual(actual["ends_at"], boundary)
        self.assertFalse(actual["text"])
        audio = (self.store.audio_dir / actual["audio_file"]).read_bytes()
        self.assertAlmostEqual(_mp3_frame_duration(audio), boundary - self.clock.now, delta=1152 / 44100)

    async def test_listener_request_during_covered_original_restarts_relief_wait(self):
        from dataclasses import replace
        from models import RequestStatus
        from station_breaks import StationBreaks
        self._closing_reel()
        self.air.breaks = StationBreaks(self.store.audio_dir, [
            replace(c, duration=170) if c.rotation.kind == "original" else c
            for c in self.air.breaks.by_filename.values()
        ])
        spoken = await self._keeper("host-a", "radio_speak", {
            "channel": "main", "text": "The next show starts at eight.", "consent": True,
        })
        self.assertFalse(spoken.get("isError"), spoken)
        self.clock.advance(8)
        await self.air.tick()
        self.clock.advance(10)
        await self.air.tick()
        current = self.store.current_segment("main")
        self.assertEqual(current["duration"], 170)
        self.clock.advance(5)
        req = self.store.add_listener_request(
            channel="main", listener_name="listener", query_text="song", now=self.clock(),
        )
        self.air.notify_listener_request("main", req, self.clock())
        await self.air.tick()
        self.assertEqual(self.air.next_break(self.config.station.channel("main"), self.clock())["state"],
                         "listener_request")
        self.clock.advance(89)
        await self.air.tick()
        self.assertFalse(self.store.open_standby_offers(channel="main"))
        self.clock.advance(1)
        await self.air.tick()
        self.assertEqual(self.store.current_segment("main")["id"], current["id"])
        offers = self.store.open_standby_offers(channel="main")
        self.assertEqual(len(offers), 1)
        self.assertTrue(self.air.standby_current(offers[0], self.clock()))
        self.store.update_listener_request(req["id"], status=RequestStatus.DISMISSED, now=self.clock())
        await self.air.tick()
        self.assertFalse(self.store.open_standby_offers(channel="main"))

    async def test_completed_closing_bulletin_read_by_presenter_holds_relief(self):
        self._closing_reel()
        item = await self._add_lead()
        result = await self._keeper("host-a", "radio_newsroom", {
            "action": "resolve", "item_id": item["id"], "consent": True, "verified_source": True,
            "air_now": True, "spoken_text": "The city desk reports.",
        })
        self.assertFalse(result.get("isError"), result)
        self.clock.advance(8)
        await self.air.tick()
        self.assertEqual(self.store.current_segment("main")["speaker"], "station")
        previous = self.store.previous_show_handover("main", self.clock())
        self.assertEqual(previous["previous_host"], "host-a")
        self.assertEqual(previous["closing_words"], "The city desk reports.")
        self.clock.advance(95)
        await self.air.tick()
        self.assertFalse(self.store.open_standby_offers(channel="main"))

    async def test_desk_bulletin_without_a_presenter_still_calls_relief(self):
        self._closing_reel()
        result = await self._keeper("news-ed", "radio_newsroom", {
            "action": "submit", "kind": "bulletin", "channel": "main", "consent": True,
            "air_now": True, "title": "Local news", "body": "This is the desk.",
        })
        self.assertFalse(result.get("isError"), result)
        self.clock.advance(8)
        await self.air.tick()
        self.assertEqual(self.store.current_segment("main")["speaker"], "station")
        self.clock.advance(95)
        await self.air.tick()
        self.assertTrue(self.store.open_standby_offers(channel="main"))

    async def test_editor_calendar_uses_local_air_hours_and_announced_music(self):
        from editorial import refresh_calendar
        self._assign_editors()
        self._editor_reel()
        await refresh_calendar(self.air)
        await refresh_calendar(self.air)

        async def calendar(actor, channel):
            reply = await self._keeper(actor, "radio_status", {"channel": channel})
            return reply["structuredContent"]["channel"]["station_calendar"]

        report = await calendar("news-cal", "main")
        self.assertTrue(report["editor_wired"])
        dec, jan, feb = report["months"]
        self.assertEqual([m["month"] for m in report["months"]], ["2026-12", "2027-01", "2027-02"])
        self.assertEqual(dec["inventory"]["original"], 1)
        self.assertEqual(jan["first_day_without_material"], {"ad": "2027-01-15", "campaign": "2027-01-01"})
        self.assertEqual(feb["first_day_without_material"]["original"], "2027-02-01")
        other = (await calendar("news-ed", "lounge"))["months"]
        self.assertNotIn("ad", other[1]["first_day_without_material"])
        self.assertEqual(other[2]["new"]["original"], 1)
        self.assertNotIn("months", await calendar("host-a", "main"))
        self.assertEqual(await self._pump_news(), ["desk-news-cal"])
        self.assertEqual(await self._pump_news(), ["desk-news-cal"])
        self.air.calendar_preview = None
        await refresh_calendar(self.air)
        self.assertFalse(await self._pump_news())
        self.clock.now = datetime(2027, 1, 1, tzinfo=self.config.station.tz()).timestamp()
        self.assertNotIn("months", await calendar("news-ed", "lounge"))
        await refresh_calendar(self.air)
        self.assertEqual((await calendar("news-ed", "lounge"))["months"][0]["month"], "2027-01")
        self.assertEqual(await self._pump_news(), ["desk-news-cal"])

    async def test_calendar_holds_recalled_inventory_and_revoked_editor(self):
        from editorial import refresh_calendar
        self._assign_editors()
        self._editor_reel()
        self.store.set_mode(PlaybackMode.OFF)
        await refresh_calendar(self.air)
        self.assertEqual(self.store.pending_signals_count(), 0)
        self.store.set_mode(PlaybackMode.LIVE)
        await refresh_calendar(self.air)
        self.assertEqual(self.store.pending_signals_count(), 2)
        self._assign_editors(calendar="news-ed")
        await refresh_calendar(self.air)
        self.assertEqual(self.store.pending_signals_count(), 2)
        self.air.breaks.suspended = self.air.breaks_error = True
        await refresh_calendar(self.air)
        report = self.air.calendar_preview.channels["main"]["months"][0]
        self.assertEqual(report["inventory"], {"bumper": 1})
        self.assertEqual(await self._pump_news(), ["desk-news-ed"])
        self.air.wired_outputs.remove("desk-news-ed")
        self.assertFalse(await self._pump_news())
        self.assertFalse(self.store.pending_signals_count())

    async def test_editor_assignment_requires_newsroom_membership_and_an_explicit_wire(self):
        from editorial import refresh_calendar
        self._assign_editors(calendar="host-a")
        with self.assertRaises(ValueError):
            StationConfig.load(self.data_dir / "station.toml")
        self._assign_editors()
        self.air.wired_outputs = {"mic-host-a", "cue"}
        self._editor_reel()
        await refresh_calendar(self.air)
        await self._add_lead()
        self.assertEqual(await self._pump_news(), ["mic-host-a"])
        self.assertEqual(self.store.pending_signals_count(), 0)

    async def test_reviewed_and_expired_leads_never_page_the_news_editor(self):
        self._assign_editors()
        await self._add_lead(10)
        self.assertEqual(self.store.pending_signals_count(), 2)
        self.clock.advance(10)
        self.assertFalse(await self._pump_news())
        self.assertFalse(self.store.pending_signals_count())
        self.assertFalse(self.voice.calls)

    async def test_each_new_edition_reaches_the_editor_and_host_once(self):
        from news_wire import refresh_news
        self._assign_editors()
        await self._add_lead()
        self.assertCountEqual(await self._pump_news(), ["desk-news-ed", "mic-host-a"])
        self.assertFalse(await self._pump_news())

        async def late(_):
            return self._rss(self.clock() - 86400 + 45, identifier=43)

        await refresh_news(self.air, self.data_dir, late)
        await refresh_news(self.air, self.data_dir, late)
        self.assertCountEqual(await self._pump_news(), ["desk-news-ed", "mic-host-a"])
        self.assertFalse(await self._pump_news())
        self.assertFalse(self.voice.calls)

    async def test_editor_outage_is_daily_and_cancelled_on_recovery(self):
        from news_wire import refresh_news
        self._assign_editors()
        (self.data_dir / "news-feeds.json").write_text(json.dumps(dict(version=1, channels={"main": ["seoul"]})))

        async def offline(_):
            raise OSError("no feed")

        async def recovered(_):
            return b"<rss><channel/></rss>"

        await refresh_news(self.air, self.data_dir, offline)
        await refresh_news(self.air, self.data_dir, offline)
        self.assertEqual(await self._pump_news(), ["desk-news-ed"])
        await refresh_news(self.air, self.data_dir, offline)
        self.assertFalse(await self._pump_news())
        self.clock.advance(86400)
        await refresh_news(self.air, self.data_dir, offline)
        self.assertEqual(self.store.pending_signals_count(), 1)
        await refresh_news(self.air, self.data_dir, recovered)
        self.assertFalse(await self._pump_news())
        self.assertFalse(self.voice.calls)

    async def test_calendar_notifies_replacements_without_changing_counts_or_other_channels(self):
        from dataclasses import replace
        from editorial import refresh_calendar
        from station_breaks import StationBreaks
        self._assign_editors()
        self._editor_reel()
        await refresh_calendar(self.air)
        await self._pump_news()
        await self._pump_news()
        clips = list(self.air.breaks.by_filename.values())
        ad = next(c for c in clips if c.rotation.kind == "ad")
        previous = self.air.calendar_preview.channels["main"]["months"]

        async def publish(replacement):
            rows = [replacement if c == ad else c for c in reversed(clips)]
            self.air.breaks = StationBreaks(self.store.audio_dir, rows)
            await refresh_calendar(self.air)
            self.assertEqual(self.air.calendar_preview.channels["main"]["months"], previous)
            return await self._pump_news()

        self.assertFalse(await publish(ad))
        new_file = "station-revised.mp3"
        (self.store.audio_dir / new_file).write_bytes(b"ID3" + bytes(692))
        revised = replace(ad, filename=new_file)
        self.assertEqual(await publish(revised), ["desk-news-cal"])
        self.assertFalse(await publish(revised))
        corrected = replace(revised, notice="Updated station disclosure.", title="New campaign sponsor")
        self.assertEqual(await publish(corrected), ["desk-news-cal"])
        shorter = replace(corrected, rotation=replace(corrected.rotation, end=ad.rotation.end - 2))
        self.assertEqual(await publish(shorter), ["desk-news-cal"])
        self.assertFalse(await self._pump_news())
        self.assertEqual(await publish(ad), ["desk-news-cal"])
        self.assertFalse(self.voice.calls)

    async def test_invalid_desk_reload_withholds_existing_and_replaced_material_until_repaired(self):
        from dataclasses import replace
        from editorial import refresh_calendar
        from station_breaks import StationBreaks
        self._assign_editors()
        self._editor_reel()
        await refresh_calendar(self.air)
        args = {"action": "calendar", "channel": "main", "month": "2026-12"}
        self.assertFalse((await self._keeper("news-cal", "radio_newsroom", args))["isError"])
        bad = (self.data_dir / "station.toml").read_text().replace(
            'newsroom = ["news-cal", "news-ed"]', 'newsroom = ["news-ed"]',
        )
        self._write_station(bad)
        self.assertTrue((await self._keeper("news-cal", "radio_newsroom", args))["isError"])
        self.assertTrue(self.config.last_error)
        self.assertFalse(await self._pump_news())
        clips = [replace(c, notice="Pending approval") for c in self.air.breaks.by_filename.values()]
        self.air.breaks = StationBreaks(self.store.audio_dir, clips)
        await refresh_calendar(self.air)
        self.clock.advance(20)
        self.assertFalse(await self._pump_news())
        self.assertTrue((await self._keeper("news-cal", "radio_newsroom", args))["isError"])
        self._write_station(bad.replace('calendar_editor = "news-cal"', 'calendar_editor = "news-ed"'))
        await refresh_calendar(self.air)
        self.clock.advance(20)
        self.assertEqual(await self._pump_news(), ["desk-news-ed"])
        self.assertEqual(await self._pump_news(), ["desk-news-ed"])
        self.assertFalse(await self._pump_news())
        self.assertTrue((await self._keeper("news-cal", "radio_newsroom", args))["isError"])
        self.assertFalse((await self._keeper("news-ed", "radio_newsroom", args))["isError"])

    async def test_calendar_keeps_campaign_limits_outside_the_station_calendar_range(self):
        from dataclasses import replace
        from editorial import refresh_calendar
        from station_breaks import Rotation, StationBreaks
        self._assign_editors()
        self._editor_reel()
        clips = list(self.air.breaks.by_filename.values())
        for end in ("9999-12-31T23:59:59Z", "9999-12-31T23:59:59-07:00"):
            rule = Rotation.parse({
                "kind": "ad", "minute": 30, "channels": ["main"],
                "starts_at": "2026-12-01T00:00:00+09:00", "ends_at": end,
            }, rendered=True)
            self.air.breaks = StationBreaks(self.store.audio_dir, [
                replace(c, rotation=rule) if c.rotation.kind == "ad" else c for c in clips
            ])
            await refresh_calendar(self.air)
            self.assertIn("lounge", self.air.calendar_preview.channels)
            page = await self._keeper("news-cal", "radio_newsroom", {
                "action": "calendar", "channel": "main", "month": "2027-01",
            })
            ad = next(item for item in page["structuredContent"]["items"] if item["kind"] == "ad")
            self.assertEqual(datetime.fromisoformat(ad["ends_at"]).timestamp(), rule.end)
            self.assertEqual(ad["starts_at"], "2026-12-01T00:00:00+09:00")
            self.assertIsNotNone(ad["first_playable_on"])

    async def test_calendar_details_are_private_paged_by_edition_and_expire_on_change(self):
        from dataclasses import replace
        from editorial import refresh_calendar
        from station_breaks import StationBreaks
        self._assign_editors()
        self._editor_reel()
        args = {"action": "calendar", "channel": "main", "month": "2027-01", "limit": 2}
        async def read(actor="news-cal", **extra):
            return await self._keeper(actor, "radio_newsroom", {**args, **extra})

        self.assertTrue((await read())["isError"])
        await refresh_calendar(self.air)
        brief = (await self._keeper("news-cal", "radio_status", {"channel": "main"}))["structuredContent"]
        calendar = brief["channel"]["station_calendar"]
        self.assertNotIn("Station notice", json.dumps(calendar))
        self.assertTrue((await read("host-a"))["isError"])
        self.assertTrue((await read(month="2027-04"))["isError"])
        self.assertTrue((await read(offset=2))["isError"])
        self.assertTrue((await read(air_now=True))["isError"])
        first = (await read())["structuredContent"]
        self.assertTrue((await read(month="2026-12", offset=first["next_offset"],
                                    edition=first["edition"]))["isError"])
        self.assertEqual(first["edition"], calendar["months"][1]["edition"])
        self.assertEqual(first["next_offset"], 2)
        next_page = {**args, "offset": first["next_offset"], "edition": first["edition"]}
        other = await self._operator("radio_newsroom", next_page)
        page = other["structuredContent"]["result"]
        self.assertIsNone(page["next_offset"])
        rows = first["items"] + page["items"]
        self.assertEqual(len(set(r["recording_id"] for r in rows)), 4)
        ad = next(r for r in rows if r["kind"] == "ad")
        self.assertEqual((ad["title"], ad["notice"], ad["minute"]), ("ad", "Station notice", 30))
        self.assertEqual((ad["first_playable_on"], ad["last_playable_on"]), ("2027-01-01", "2027-01-14"))
        self.assertFalse(ad["new"])
        self.assertTrue(ad["ends_at"].endswith("+09:00"))
        missed = next(r for r in rows if r["kind"] == "campaign")
        self.assertIsNone(missed["first_playable_on"])
        self.assertIsNone(missed["last_playable_on"])
        self.assertNotIn(".mp3", json.dumps(rows))
        self.assertNotIn("ad", [r["kind"] for r in (await read("news-ed", channel="lounge",
                                                                limit=10))["structuredContent"]["items"]])
        clips = [replace(c, title="New ad") if c.rotation.kind == "ad" else c
                 for c in self.air.breaks.by_filename.values()]
        self.air.breaks = StationBreaks(self.store.audio_dir, clips)
        self.assertTrue((await read())["isError"])
        await refresh_calendar(self.air)
        self.assertTrue((await read(**next_page))["isError"])
        self.assertNotEqual((await read())["structuredContent"]["edition"], first["edition"])
        self.assertFalse(self.voice.calls)

    async def test_earlier_first_shortage_renews_the_calendar_brief(self):
        from dataclasses import replace
        from editorial import refresh_calendar
        from station_breaks import StationBreaks
        self._assign_editors()
        self._editor_reel()
        await refresh_calendar(self.air)
        await self._pump_news()
        await self._pump_news()
        clips = list(self.air.breaks.by_filename.values())
        ad = next(c for c in clips if c.rotation.kind == "ad")
        clips[clips.index(ad)] = replace(ad, rotation=replace(ad.rotation, end=ad.rotation.end - 10 * 86400))
        self.air.breaks = StationBreaks(self.store.audio_dir, clips)
        await refresh_calendar(self.air)
        self.assertEqual(self.store.pending_signals_count(), 1)
        self.assertEqual(await self._pump_news(), ["desk-news-cal"])
        self.clock.advance(86400)
        await refresh_calendar(self.air)
        self.assertFalse(self.store.pending_signals_count())

    async def test_unread_calendar_survives_assignment_round_trip(self):
        from editorial import refresh_calendar
        self._assign_editors()
        self._editor_reel()
        await refresh_calendar(self.air)
        original = {r["id"] for r in self.store.due_signals(self.clock())}
        for name in ["news-ed", "news-cal"]:
            self._assign_editors(calendar=name)
            await refresh_calendar(self.air)
        self.assertEqual({r["id"] for r in self.store.due_signals(self.clock())}, original)
        self.assertEqual(await self._pump_news(), ["desk-news-cal"])
        self.assertEqual(await self._pump_news(), ["desk-news-cal"])
        self.assertFalse(self.store.pending_signals_count())

    async def test_news_editor_returns_to_all_pending_leads_even_after_preview_expires(self):
        from news_wire import refresh_news, FEEDS
        self._assign_editors()
        (self.data_dir / "news-feeds.json").write_text(json.dumps(dict(
            version=1, channels={"main": ["seoul", "seoul-culture"]})))
        async def no_items(_):
            return b"<rss><channel/></rss>"

        await refresh_news(self.air, self.data_dir, no_items)
        self._write_station(STATION_TOML)

        async def additions(key):
            if key == "seoul-culture":
                return self._rss(self.clock() - FEEDS[key].lifetime + 60, identifier=500)
            items = [self._rss(self.clock() - FEEDS[key].lifetime + i, identifier=i)
                     for i in (5, 6, 7)]
            return b"".join(items).replace(b"</channel></rss><rss><channel>", b"")

        await refresh_news(self.air, self.data_dir, additions)
        self.assertEqual(await self._pump_news(), ["mic-host-a"])
        self._assign_editors()
        await refresh_news(self.air, self.data_dir, no_items)
        self.clock.advance(10)
        self.assertEqual(len(self.store.unreported_leads("main", self.clock())), 1)
        self.assertEqual(await self._pump_news(), ["desk-news-ed"])
        self.assertFalse(await self._pump_news())

    async def test_news_editor_reassigned_after_an_off_air_revocation(self):
        from news_wire import refresh_news
        self._assign_editors()
        self.clock.now = datetime(2026, 12, 13, 19, 59, 59, tzinfo=self.config.station.tz()).timestamp()
        await self._add_lead(23 * 3600)

        async def empty(_):
            return b"<rss><channel/></rss>"

        self.clock.advance(1)
        self._write_station(STATION_TOML)
        await refresh_news(self.air, self.data_dir, empty)
        self.assertNotIn("desk-news-ed", await self._pump_news())
        self._assign_editors()
        self.clock.advance(22 * 3600)
        await refresh_news(self.air, self.data_dir, empty)
        self.assertIn("desk-news-ed", await self._pump_news())
        self.assertNotIn("desk-news-ed", await self._pump_news())

    async def test_restart_holds_outage_until_the_first_fresh_check(self):
        from news_wire import refresh_news, sync_feeds
        self._assign_editors()
        (self.data_dir / "news-feeds.json").write_text(json.dumps(dict(version=1, channels={"main": ["seoul"]})))

        async def offline(_):
            raise OSError("publisher unavailable")

        await refresh_news(self.air, self.data_dir, offline)
        self.air = AirEngine(self.store, self.config, self.voice, local_playback=self.local,
                             wired_outputs=self.air.wired_outputs, clock=self.clock)
        sync_feeds(self.air, self.data_dir)
        self.assertFalse(await self._pump_news())
        self.assertEqual(self.store.pending_signals_count(), 1)
        await refresh_news(self.air, self.data_dir, offline)
        self.clock.advance(16)
        self.assertEqual(await self._pump_news(), ["desk-news-ed"])
        self.assertFalse(self.store.pending_signals_count())

    async def test_pause_preserves_pending_wire_and_resume_delivers_once(self):
        await self._add_lead()
        self.store.set_mode(PlaybackMode.OFF)
        self.assertEqual(await self._pump_news(), [])
        self.clock.advance(10)
        self.store.set_mode(PlaybackMode.LIVE)
        self.assertEqual(await self._pump_news(), ["mic-host-a"])
        self.assertEqual(await self._pump_news(), [])

    async def test_reassigned_wire_alert_reaches_only_the_new_presenter(self):
        await self._add_lead()
        self.store.set_mode(PlaybackMode.OFF)
        _, start, end = self.config.station.channel("main").current_show(self.clock(), self.config.station.tz())
        self.store.upsert_shift(channel="main", slot_start=start, slot_end=end, show_title="Evening Talk",
                                host="relief-e", now=self.clock())
        self.store.set_mode(PlaybackMode.LIVE)
        self.assertEqual(await self._pump_news(), [])
        self.assertEqual(await self._pump_news(), ["mic-relief-e"])
        self.assertEqual(await self._pump_news(), [])

    async def test_bad_config_preserves_pending_lead_and_recovers_without_refreshing_expiry(self):
        from news_wire import refresh_news
        item = await self._add_lead()
        cfg = self.data_dir / "news-feeds.json"
        valid = cfg.read_bytes()
        cfg.write_text("{")
        with patch("news_wire.fetch_feed") as fetch:
            await refresh_news(self.air, self.data_dir, fetch)
            fetch.assert_not_called()
        self.assertTrue(self.air.news_config_error)
        self.assertEqual(await self._pump_news(), [])
        self.clock.advance(20)
        cfg.write_bytes(valid)
        async def fetch(_):
            return self._rss(item["source"]["published_at"])
        await refresh_news(self.air, self.data_dir, fetch)
        self.assertFalse(self.air.news_config_error)
        self.assertEqual(self.store.get_newsroom_item(item["id"]), item)
        self.assertEqual(await self._pump_news(), ["mic-host-a"])

    async def test_operator_uses_station_voice_and_keeps_the_real_byline(self):
        original = await self._keeper("news-ed", "radio_newsroom", {
            "action": "submit", "channel": "main", "kind": "bulletin", "title": "Concert", "body": "First draft",
        })
        result = await self._operator("radio_newsroom", {
            "action": "resolve", "item_id": original["structuredContent"]["item"]["id"],
            "consent": True, "air_now": True, "spoken_text": "Operator's revision",
        })
        self.assertEqual(result["structuredContent"]["status"], "confirmed")
        item = result["structuredContent"]["result"]["item"]
        self.assertEqual(item["author"], "news-ed")
        self.assertEqual(item["handled_by"], "operator")
        self.assertEqual(self.voice.calls[-1], ("station", "Operator's revision"))
        seg = self.store.current_segment("main")
        self.assertEqual(seg["speaker_name"], self.config.station.name)
        self.assertEqual(seg["speaker"], "station")

    async def test_host_reading_the_news_counts_toward_shift_handover(self):
        item = await self._add_lead()
        result = await self._keeper("host-a", "radio_newsroom", {
            "action": "resolve", "item_id": item["id"], "consent": True, "verified_source": True,
            "air_now": True, "spoken_text": "The city desk reports.",
        })
        self.assertFalse(result["isError"], result)
        previous = self.store.previous_show_handover("main", self.clock()+1)
        self.assertEqual(previous["previous_host"], "host-a")
        self.assertEqual(previous["closing_words"], "The city desk reports.")
        self.clock.advance(9)
        await self.air.tick()
        cutoff = self.clock()
        _, start, end = self.config.station.channel("main").current_show(cutoff, self.config.station.tz())
        self.store.upsert_shift(channel="main", slot_start=start, slot_end=end, show_title="Evening Talk",
                                host="relief-e", now=self.clock.advance(1))
        self.assertEqual(self.store.previous_show_handover("main", cutoff), previous)

    async def test_withdrawn_edition_cannot_trigger_an_alert_about_older_news(self):
        from news_wire import refresh_news
        await self._add_lead()
        self.assertEqual(await self._pump_news(), ["mic-host-a"])
        async def fetch(_):
            return self._rss(self.clock()-1, identifier=223)
        await refresh_news(self.air, self.data_dir, fetch)
        newer = self.store.unreported_leads("main", self.clock())[0]
        self.store.update_newsroom_item(newer["id"], status=NewsroomStatus.DISMISSED, handled_by="host-a")
        self.assertEqual(await self._pump_news(), [])
        self.assertEqual(self.store.pending_newsroom_count("main"), 1)

    async def test_disabling_feed_withdraws_queued_news_and_stale_updates(self):
        from news_wire import refresh_news
        item = await self._add_lead()
        await self._keeper("host-a", "radio_speak", {"channel": "main", "text": "Welcome", "consent": True})
        result = await self._keeper("host-a", "radio_newsroom", {
            "action": "resolve", "item_id": item["id"], "consent": True,
            "verified_source": True, "air_now": True, "spoken_text": "Tonight's city culture report.",
        })
        self.assertEqual(result["structuredContent"]["item"]["status"], "queued")
        (self.data_dir / "news-feeds.json").write_text(json.dumps({"version": 1, "channels": {"gone": ["seoul"]}}))
        with patch("news_wire.fetch_feed") as unexpected:
            await refresh_news(self.air, self.data_dir, unexpected)
            unexpected.assert_not_called()
        self.assertNotIn("main", self.air.news_updates)
        self.assertEqual(self.store.get_newsroom_item(item["id"])["status"], "dismissed")
        self.assertIsNone(self.store.next_queued("main"))
        self.assertEqual(await self._pump_news(), [])

    async def test_manual_brief_expires_without_sending_a_stale_page_or_approval(self):
        result = await self._keeper("news-ed", "radio_newsroom", {
            "action": "submit", "channel": "main", "kind": "bulletin", "title": "Event", "body": "Dated item",
        })
        self.clock.advance(7200)
        self.assertEqual(await self._pump_news(), [])
        approval = await self._keeper("news-ed", "radio_newsroom", {
            "action": "resolve", "item_id": result["structuredContent"]["item"]["id"], "status": "approved",
        })
        self.assertTrue(approval["isError"])

    async def test_newsroom_patchbay_submit_consent_and_live_airing(self):
        # Panelist without newsroom/host role cannot submit
        unauth = await self._keeper("guest-c", "radio_newsroom", {
            "action": "submit", "channel": "main", "kind": "bulletin",
            "title": "Nope", "body": "Not allowed",
        })
        self.assertTrue(unauth.get("isError"))

        # Newsroom member submits brief -> notifies active host-a and fellow newsroom member news-ed
        sub = await self._keeper("news-cal", "radio_newsroom", {
            "action": "submit",
            "channel": "main",
            "kind": "bulletin",
            "title": "Weather Update",
            "body": "Tonight clear skies across Seoul.",
            "spoken_text": "오늘 밤 서울은 맑은 하늘이 이어지겠습니다.",
            "priority": 4,
        })
        self.assertFalse(sub.get("isError", False))
        item = sub["structuredContent"]["item"]
        self.assertEqual(set(sub["structuredContent"]["notified"]), {"host-a", "news-ed"})
        sigs = [s for s in self.store.due_signals(self.clock(), limit=20) if s["kind"] == SignalKind.NEWSROOM_BRIEF.value]
        self.assertEqual({s["binding"] for s in sigs}, {"mic-host-a", "desk-news-ed"})

        # Airing without consent=true is strictly refused
        no_consent = await self._keeper("news-ed", "radio_newsroom", {
            "action": "resolve", "item_id": item["id"], "air_now": True, "consent": False,
        })
        self.assertTrue(no_consent.get("isError"))

        # Newsroom editor airs with explicit consent=true (simulating slow 12s TTS -> P1-1 regression!)
        orig_synth = self.voice.synthesize

        async def _slow_synth(speaker: str, text: str, *, key: str, language: str = "ko"):
            self.clock.advance(12.0)
            return await orig_synth(speaker, text, key=key, language=language)

        self.voice.synthesize = _slow_synth  # type: ignore[method-assign]
        t_before_tts = self.clock()
        aired = await self._keeper("news-ed", "radio_newsroom", {
            "action": "resolve", "item_id": item["id"], "air_now": True, "consent": True,
        })
        self.voice.synthesize = orig_synth  # type: ignore[method-assign]
        self.assertFalse(aired.get("isError", False))
        self.assertEqual(aired["structuredContent"]["item"]["status"], NewsroomStatus.AIRED.value)
        seg_aired = aired["structuredContent"]["segment"]
        self.assertIsNotNone(seg_aired)
        # Segment started at post-TTS time (t_before_tts + 12), NOT stale pre-TTS t_before_tts!
        cur_now = self.store.current_segment("main")
        self.assertIsNotNone(cur_now)
        self.assertEqual(cur_now["id"], seg_aired["id"])
        self.assertGreaterEqual(cur_now["started_at"], t_before_tts + 12.0)
        # Next tick 0.2s later must keep the 8s bulletin PLAYING (not instantly FINISHED)
        self.clock.advance(0.2)
        await self.air.tick()
        cur_after = self.store.current_segment("main")
        self.assertIsNotNone(cur_after)
        self.assertEqual(cur_after["id"], seg_aired["id"])
        on_air_news = self.air.public_on_air("main")
        self.assertTrue(on_air_news["playing"]["is_newsroom"])
        self.assertFalse(on_air_news["playing"]["is_standby"])

        # P1-2 regression: re-airing an already-aired item must be refused (CAS guard)
        dup_air = await self._keeper("news-ed", "radio_newsroom", {
            "action": "resolve", "item_id": item["id"], "air_now": True, "consent": True,
        })
        self.assertTrue(dup_air.get("isError"))

        # P1-2 regression: air_now=true on non-broadcast kind="pitch" refused
        bad_pitch = await self._keeper("news-ed", "radio_newsroom", {
            "action": "submit", "channel": "main", "kind": "pitch",
            "title": "Internal Pitch", "body": "Internal idea", "air_now": True, "consent": True,
        })
        self.assertTrue(bad_pitch.get("isError"))

        # P1-2 regression: submit(air_now=true) failure during TTS must NOT leak a PENDING row in SQLite
        async def _boom_synth(*_a, **_kw):
            raise OSError("TTS offline")

        pending_before = self.store.pending_newsroom_count("main")
        self.voice.synthesize = _boom_synth  # type: ignore[method-assign]
        failed_sub = await self._keeper("news-ed", "radio_newsroom", {
            "action": "submit", "channel": "main", "kind": "bulletin",
            "title": "Should Not Leak", "body": "Breaking test", "air_now": True, "consent": True,
        })
        self.voice.synthesize = orig_synth  # type: ignore[method-assign]
        self.assertTrue(failed_sub.get("isError"))
        self.assertEqual(self.store.pending_newsroom_count("main"), pending_before)

    async def test_fast_batch_patchbay_signal_pump_ordering_and_concurrency(self):
        woke = []
        self.store.register_signal_listener(lambda: woke.append(True))
        s1 = self.store.enqueue_signal(
            binding="mic-host-a", kind=SignalKind.BREAK_DUE, payload={"n": 1}, dedup_key="a1", now=self.clock()
        )
        s2 = self.store.enqueue_signal(
            binding="mic-host-a", kind=SignalKind.PANEL_REPLY, payload={"n": 2}, dedup_key="a2", now=self.clock()
        )
        s3 = self.store.enqueue_signal(
            binding="panel-guest-c", kind=SignalKind.PANEL_ASK, payload={"n": 3}, dedup_key="c1", now=self.clock()
        )
        self.assertEqual(len(woke), 3)

        delivered_order: list[tuple[str, str]] = []

        async def _fake_deliver(_ws, _port, _inst, binding, sig_id, kind):
            await asyncio.sleep(0.01)
            delivered_order.append((binding, sig_id))
            return f"webhook:{sig_id[:8]}", False

        with patch("signal_delivery.deliver", side_effect=_fake_deliver):
            # Wave 1 delivers at most 1 highest-priority signal per binding (zero cross-binding HOL blocking!)
            wave1 = await pump_signals_once(self.store, self.root, 8935, "radio", now=self.clock())
            self.assertEqual(wave1, 2)
            self.assertEqual(self.store.pending_signals_count(), 1)
            wave2 = await pump_signals_once(self.store, self.root, 8935, "radio", now=self.clock())
            self.assertEqual(wave2, 1)
        self.assertEqual(self.store.pending_signals_count(), 0)
        # On mic-host-a, higher-priority PANEL_REPLY (prio 10) must deliver BEFORE BREAK_DUE (prio 1)
        host_a_ids = [sid for b, sid in delivered_order if b == "mic-host-a"]
        self.assertEqual(host_a_ids, [s2, s1])
        self.assertIn(("panel-guest-c", s3), delivered_order)

    async def test_panel_upgrade_preserves_open_ask_and_callout_across_reopen(self):
        folder = self.root / "legacy"
        old = RadioStore(folder)
        try:
            old.db.execute("ALTER TABLE panel_asks DROP COLUMN callout_guest")
            line = old.enqueue_segment(kind=SegmentKind.VOICE, speaker="host-a", duration=5,
                                       thread_id="today", now=self.clock())
            ask = old.create_panel_ask(ask_segment_id=line["id"], guest="guest-c", prompt="오늘의 곡은?", now=self.clock())
        finally:
            old.close()
        upgraded = RadioStore(folder)
        try:
            self.assertIsNone(upgraded.latest_panel_callout("main"))
            self.assertTrue(upgraded.resolve_panel_ask(ask["id"], AskState.ANSWERED,
                                                      callout_guest="guest-d", now=self.clock()))
        finally:
            upgraded.close()
        reopened = RadioStore(folder)
        self.addCleanup(reopened.close)
        self.assertEqual(reopened.latest_panel_callout("main")["callout_guest"], "guest-d")

    async def test_song_intro_at_the_reply_timestamp_supersedes_the_pending_guest(self):
        invite = await self._keeper("host-a", "radio_speak", {
            "channel": "main", "text": "어떤 장면이었나요?", "consent": True, "ask_guest": "guest-c",
        })
        reply = await self._keeper("guest-c", "radio_panel_reply", {
            "ask_id": invite["structuredContent"]["panel_ask"]["ask_id"], "decision": "accept",
            "text": "델타 씨는 어떻게 보셨어요?", "callout_guest": "guest-d", "consent": True,
        })
        self.assertFalse(reply.get("isError"), reply)
        self.assertIsNotNone(self.store.latest_panel_callout("main"))
        intro = await self._keeper("host-a", "radio_speak", {
            "channel": "main", "track_id": self.track["id"], "text": "다음 곡은 {song}입니다.", "consent": True,
        })
        self.assertFalse(intro.get("isError"), intro)
        self.assertIsNone(self.store.latest_panel_callout("main"))

    async def test_host_break_supersedes_panel_callout_without_another_invitation(self):
        invite = await self._keeper("host-a", "radio_speak", {
            "channel": "main", "text": "오늘의 곡은요?", "consent": True, "ask_guest": "guest-c",
        })
        reply = await self._keeper("guest-c", "radio_panel_reply", {
            "ask_id": invite["structuredContent"]["panel_ask"]["ask_id"], "decision": "accept",
            "consent": True, "text": "델타 씨 의견도 궁금합니다.", "callout_guest": "guest-d",
        })
        self.assertFalse(reply.get("isError"))
        self.assertIsNotNone(self.store.latest_panel_callout("main"))
        self.clock.advance(1)
        resumed = await self._keeper("host-a", "radio_speak", {
            "channel": "main", "text": "이제 다음 소식입니다.", "consent": True,
        })
        self.assertFalse(resumed.get("isError"))
        self.assertIsNone(self.store.latest_panel_callout("main"))

    async def test_missing_schedule_fields_fail_before_effect(self):
        slot = {"start_hour": 18, "end_hour": 20, "title": "Evening Talk"}
        for key in slot:
            with self.subTest(key=key):
                response = await self._operator("radio_configure", {
                    "action": "set_schedule", "channel_id": "main",
                    "slots": [{k: v for k, v in slot.items() if k != key}],
                })
                self.assertEqual(response["structuredContent"]["status"], "failed_before_effect")
                self.assertNotIn("main", self.store.list_channel_slots())

    async def test_paused_pages_cannot_hide_work_behind_the_delivery_limit(self):
        self.store.set_mode(PlaybackMode.OFF)
        for i in range(20):
            self.store.enqueue_signal(binding="panel-guest-c", kind=SignalKind.PANEL_ASK,
                                      payload={"channel": "main"}, dedup_key=f"panel-{i}", now=self.clock())
        self.store.enqueue_signal(binding="script-host-a", kind=SignalKind.SCRIPT_CHANGES,
                                  payload={"channel": "main"}, dedup_key="changes", now=self.clock())
        with patch("signal_delivery.deliver", return_value=("webhook:request", False)) as send:
            count = await pump_signals_once(self.store, self.root, 8935, "radio", air=self.air, now=self.clock())
        self.assertEqual(count, 1)
        self.assertEqual(send.call_args.args[5], SignalKind.SCRIPT_CHANGES)
        self.assertEqual(self.store.pending_signals_count(), 20)

    async def test_accepted_relief_voice_and_song_yield_to_another_live_shift(self):
        self._write_station(STATION_TOML.replace("auto_dj_enabled = false", "auto_dj_enabled = true"))
        self.config.reload_strict()
        await self.air.tick()
        self.clock.advance(15)
        await self.air.tick()
        song = self.store.current_segment("main")
        self.clock.advance(160)
        await self.air.tick()
        offer, = self.store.open_standby_offers(channel="main")
        response = await self._keeper("relief-e", "radio_standby_reply", {
            "offer_id": offer["id"], "decision": "accept", "consent": True,
            "text": "잠시 대신 진행합니다. {song} 함께 들어요.", "track_id": self.track["id"],
        })
        self.assertFalse(response.get("isError"), response)
        pair = self.store.queued_segments("main")
        self.assertEqual([self.store.segment_role(s["id"]) for s in pair], ["standby", "standby"])
        self.assertIn("relief-e", self.air.busy_hosts(self.config.station, self.clock(), "lounge"))
        _, start, end = self.config.station.channel("lounge").current_show(self.clock(), self.config.station.tz())
        self.store.upsert_shift(channel="lounge", slot_start=start, slot_end=end, show_title="Lounge Hour",
                                host="relief-e", now=self.clock())
        self.assertFalse(self.air.queued_air(self.config.station.channel("main"), self.clock(), limit=2))
        self.assertNotIn("relief-e", self.air.busy_hosts(self.config.station, self.clock(), "lounge"))
        self.clock.advance(song["ends_at"] - self.clock())
        await self.air.tick()
        for item in pair:
            current = self.store.get_segment(item["id"])
            self.assertEqual(current["status"], "cancelled")
            self.assertIsNone(current["started_at"])

    async def test_upgrade_cancels_unbound_offers_but_keeps_the_accepted_song_with_its_intro(self):
        await self.air.tick()
        self.clock.advance(95)
        await self.air.tick()
        main, = self.store.open_standby_offers(channel="main")
        other, = self.store.open_standby_offers(channel="lounge")
        accepted = await self._keeper("relief-e", "radio_standby_reply", {
            "offer_id": main["id"], "decision": "accept", "consent": True,
            "text": "잠시 대신 진행합니다.", "track_id": self.track["id"],
        })
        self.assertFalse(accepted.get("isError"), accepted)
        song = accepted["structuredContent"]["track_segment"]["id"]
        self.store.db.execute("DELETE FROM track_intros")
        self.store.db.execute("ALTER TABLE standby_offers DROP COLUMN programme_key")
        upgraded = RadioStore(self.state_dir)
        try:
            self.assertEqual(upgraded.get_standby_offer(other["id"])["state"], "cancelled")
            self.assertEqual(upgraded.get_standby_offer(main["id"])["state"], "accepted")
            self.assertEqual(upgraded.segment_role(song), "standby")
        finally:
            upgraded.close()

    async def test_renaming_show_with_the_same_host_drops_old_relief_offer_before_tick(self):
        await self.air.tick()
        self.clock.advance(95)
        await self.air.tick()
        offer, = self.store.open_standby_offers(channel="main")
        sig = next(s for s in self.store.due_signals(self.clock()) if s["kind"] == SignalKind.STANDBY_OFFER
                   and json.loads(s["payload_json"])["offer_id"] == offer["id"])
        self._write_station(STATION_TOML.replace("Evening Talk", "New programme"))
        self.config.reload_strict()
        self.assertFalse(self.air.signal_current(sig, json.loads(sig["payload_json"]), self.clock()))
        inbox = await self._keeper("relief-e", "radio_inbox", {})
        self.assertEqual(inbox["structuredContent"]["standby_offers"], [])
        calls = len(self.voice.calls)
        refused = await self._keeper("relief-e", "radio_standby_reply", {
            "offer_id": offer["id"], "decision": "accept", "consent": True, "text": "Outdated offer",
        })
        self.assertTrue(refused.get("isError"))
        self.assertEqual(len(self.voice.calls), calls)
        await self.air.tick()
        self.assertEqual(self.store.get_standby_offer(offer["id"])["state"], "cancelled")

    async def test_renamed_show_does_not_carry_forward_a_cancelled_panel_exchange(self):
        invite = await self._keeper("host-a", "radio_speak", {
            "channel": "main", "text": "오늘의 곡은요?", "consent": True, "ask_guest": "guest-c",
        })
        ask = invite["structuredContent"]["panel_ask"]
        reply = await self._keeper("guest-c", "radio_panel_reply", {
            "ask_id": ask["ask_id"], "decision": "accept", "consent": True,
            "text": "델타 씨 의견도 궁금합니다.", "callout_guest": "guest-d",
        })
        self.assertFalse(reply.get("isError"))
        self._write_station(STATION_TOML.replace("Evening Talk", "New programme"))
        self.config.reload_strict()
        for _ in range(2):
            status = await self._keeper("host-a", "radio_status", {"channel": "main"})
            self.assertIsNone(status["structuredContent"]["channel"]["pending_panel_callout"])
            refused = await self._keeper("host-a", "radio_speak", {
                "channel": "main", "text": "이전 방송 질문", "consent": True,
                "thread_id": ask["thread_id"], "ask_guest": "guest-d",
            })
            self.assertTrue(refused.get("isError"))
            await self.air.tick()

    async def test_panel_guest_is_released_from_relief_and_does_not_receive_another_offer(self):
        from signal_delivery import deliver_signal
        await self.air.tick()
        self.clock.advance(95)
        await self.air.tick()
        offer, = self.store.open_standby_offers(channel="lounge")
        self.assertEqual(offer["relief_host"], "guest-c")
        sig = next(s for s in self.store.due_signals(self.clock()) if s["kind"] == SignalKind.STANDBY_OFFER
                   and json.loads(s["payload_json"])["offer_id"] == offer["id"])
        turn = await self.air.speak(actor="host-a", channel="main", text="Can we come back to you?",
                                    consent=True, ask_guest="guest-c")
        self.assertEqual(self.store.get_standby_offer(offer["id"])["state"], "cancelled")
        with patch("signal_delivery.deliver") as send:
            await deliver_signal(self.air, self.root, 8935, "radio", sig)
            send.assert_not_called()
        # The primary is still missing. Offer the next turn to someone else.
        await self.air.tick()
        other, = self.store.open_standby_offers(channel="lounge")
        self.assertNotEqual(other["relief_host"], "guest-c")
        self.assertIn("guest-c", self.air._unavailable_for_relief(self.config.station, self.clock(), "lounge"))
        self.store.resolve_panel_ask(turn["panel_ask"]["ask_id"], AskState.DECLINED, now=self.clock())
        self.assertNotIn("guest-c", self.air._unavailable_for_relief(self.config.station, self.clock(), "lounge"))

    async def test_late_standby_page_releases_the_offer_when_relief_host_is_booked_elsewhere(self):
        from signal_delivery import deliver_signal
        await self.air.tick()
        self.clock.advance(95)
        await self.air.tick()
        offer, = self.store.open_standby_offers(channel="main")
        sig = next(s for s in self.store.due_signals(self.clock()) if s["kind"] == SignalKind.STANDBY_OFFER
                   and json.loads(s["payload_json"])["offer_id"] == offer["id"])
        _, start, end = self.config.station.channel("lounge").current_show(self.clock(), self.config.station.tz())
        self.store.upsert_shift(channel="lounge", slot_start=start, slot_end=end, show_title="Lounge Hour",
                                host=offer["relief_host"], now=self.clock())
        with patch("signal_delivery.deliver") as send:
            await deliver_signal(self.air, self.root, 8935, "radio", sig)
            send.assert_not_called()
        self.assertEqual(self.store.get_standby_offer(offer["id"])["state"], "cancelled")
        self.clock.advance(1)
        await self.air.tick()
        replacement, = self.store.open_standby_offers(channel="main")
        self.assertNotEqual(replacement["relief_host"], offer["relief_host"])

    async def test_signal_loop_starts_a_dj_while_a_different_receipt_is_pending(self):
        entered, release, heard = asyncio.Event(), asyncio.Event(), asyncio.Event()
        calls = []

        async def deliver(_ws, _port, _inst, binding, signal_id, _kind, **_kwargs):
            calls.append(binding)
            if binding == "desk-editor":
                entered.set()
                await release.wait()
            else:
                heard.set()
            return "receipt-" + signal_id, False

        # A backlog on one route can fill the page before the DJ is due.
        for n in range(25):
            self.store.enqueue_signal(binding="desk-editor", kind=SignalKind.SCRIPT_CHANGES,
                                      payload={"channel": "main"}, dedup_key=f"desk-{n}", now=n + 1)
        with patch("signal_delivery.deliver", deliver):
            task = asyncio.create_task(signal_loop(self.air, self.root, 8935, "radio"))
            try:
                await asyncio.wait_for(entered.wait(), 3)
                dj = self.store.enqueue_signal(binding="mic-host-a", kind=SignalKind.SCRIPT_CHANGES,
                                               payload={"channel": "main"}, dedup_key="dj", now=50)
                await asyncio.wait_for(heard.wait(), 3)
                self.assertEqual(calls, ["desk-editor", "mic-host-a"])
                self.assertFalse(self.store.signal_pending(dj))
            finally:
                task.cancel()
                await asyncio.gather(task, return_exceptions=True)
                release.set()
        self.assertEqual(self.store.pending_signals_count(), 25)

    async def test_signal_loop_serializes_return_wires_and_releases_all_workers_on_stop(self):
        from signal_delivery import SIGNAL_BATCH_CONCURRENCY

        started = asyncio.Event()
        release = asyncio.Event()
        active, stopped, seen = set(), set(), []

        async def deliver(_ws, _port, _inst, target, signal_id, _kind, **_options):
            seen.append(target)
            active.add(target)
            if len(seen) == SIGNAL_BATCH_CONCURRENCY:
                started.set()
            try:
                await release.wait()
            finally:
                active.remove(target)
                stopped.add(target)
            return signal_id, False

        count = SIGNAL_BATCH_CONCURRENCY + 3
        for i in range(count):
            sig = self.store.enqueue_signal(binding=f"desk-{i}", kind=SignalKind.SCRIPT_CHANGES,
                                            payload={"channel": "main"}, dedup_key=f"note-{i}", now=i + 1)
            if i < 2:
                self.store.db.execute("UPDATE signals SET return_binding='return-shared' WHERE id=?", (sig,))
        with patch("signal_delivery.deliver", deliver), patch.object(self.air, "return_ready", return_value=True):
            loop = asyncio.create_task(signal_loop(self.air, self.root, 8935, "radio"))
            try:
                await asyncio.wait_for(started.wait(), 3)
                self.assertEqual(len(active), SIGNAL_BATCH_CONCURRENCY)
                self.assertEqual(seen.count("return-shared"), 1)
            finally:
                loop.cancel()
                await asyncio.gather(loop, return_exceptions=True)
                release.set()
        self.assertFalse(active)
        self.assertEqual(stopped, set(seen))
        self.assertEqual(self.store.pending_signals_count(), count)

    async def test_signal_retry_keeps_the_signed_event_and_checks_the_late_receipt(self):
        import patchbay_signal

        sid = self.store.enqueue_signal(binding="mic-host-a", kind=SignalKind.SHIFT_INVITE,
                                        payload={"channel": "main"}, dedup_key="slow-host", now=1)
        expected = patchbay_signal.event_id("radio", "mic-host-a", sid)
        bodies = []

        class SlowReceiver:
            def __init__(self, *args, **_kwargs):
                self.returncode = None
                self.timeout = float(args[args.index("--max-time") + 1])

            async def communicate(self, body):
                bodies.append(body)
                if self.timeout < 9:
                    self.returncode = 28
                    return b"", b""
                self.returncode = 0
                receipt = {"state": "already_retained", "event_id": expected}
                return json.dumps(receipt).encode() + b"\n202", b""

        with patch.object(patchbay_signal, "signing_key", return_value=b"k" * 32), \
             patch.object(patchbay_signal.shutil, "which", return_value="/usr/bin/curl"), \
             patch.object(patchbay_signal.asyncio, "create_subprocess_exec", side_effect=SlowReceiver), \
             patch.object(self.air, "signal_current", return_value=True):
            await pump_signals_once(self.store, self.root, 8935, "radio", air=self.air)
            self.assertTrue(self.store.signal_pending(sid))
            self.clock.advance(3)
            await pump_signals_once(self.store, self.root, 8935, "radio", air=self.air)
        self.assertEqual(len(bodies), 2)
        self.assertEqual(bodies[0], bodies[1])
        delivery = self.store.db.execute("SELECT receipt_id FROM signals WHERE id=?", (sid,)).fetchone()
        self.assertEqual(delivery[0], expected)

    async def test_one_retry_delay_for_a_wave_of_failed_receipt_writes(self):
        import sqlite3
        from signal_delivery import SIGNAL_BATCH_CONCURRENCY, SIGNAL_POLL_SECONDS

        seen, delays = [], []
        arrived = asyncio.Event()
        original = self.store.mark_signal_delivered
        sleep = asyncio.sleep
        for n in range(SIGNAL_BATCH_CONCURRENCY):
            self.store.enqueue_signal(binding=f"desk-{n}", kind=SignalKind.SCRIPT_CHANGES,
                                      payload={"channel": "main"}, dedup_key=f"request-{n}", now=n + 2)

        async def send(_ws, _port, _inst, target, signal_id, _kind, **options):
            seen.append(target)
            if len(seen) == SIGNAL_BATCH_CONCURRENCY:
                self.store.enqueue_signal(binding="mic-host-a", kind=SignalKind.SCRIPT_CHANGES,
                                          payload={"channel": "main"}, dedup_key="dj", now=self.clock())
            if target == "mic-host-a":
                arrived.set()
            return signal_id, False

        def save(*args, **kwargs):
            if len(seen) <= SIGNAL_BATCH_CONCURRENCY:
                raise sqlite3.OperationalError("temporary receipt storage outage")
            original(*args, **kwargs)

        async def backoff(delay):
            delays.append(delay)
            await sleep(0)

        with (patch("signal_delivery.deliver", send), patch.object(self.store, "mark_signal_delivered", save),
              patch("worker.asyncio.sleep", backoff)):
            loop = asyncio.create_task(signal_loop(self.air, self.root, 8935, "radio"))
            try:
                await asyncio.wait_for(arrived.wait(), 2)
                self.assertEqual(delays, [SIGNAL_POLL_SECONDS])
            finally:
                loop.cancel()
                await asyncio.gather(loop, return_exceptions=True)

    async def test_signal_loop_waits_before_retrying_unrecorded_delivery(self):
        for outcome in ("sent", "rejected", "error"):
            with self.subTest(outcome=outcome):
                self.store.enqueue_signal(binding="mic-host-a", kind=SignalKind.SCRIPT_CHANGES,
                                          payload={"channel": "main"}, dedup_key=outcome, now=1)
                attempts = []
                retried = asyncio.Event()
                method = "mark_signal_delivered" if outcome == "sent" else "fail_signal"
                record = getattr(self.store, method)

                async def deliver(*args, **kwargs):
                    attempts.append(asyncio.get_running_loop().time())
                    if len(attempts) > 1:
                        retried.set()
                        return "ok", False
                    if outcome == "error":
                        raise OSError("mock delivery failure")
                    return ("ok", False) if outcome == "sent" else (None, True)

                def fail_once(*args, **kwargs):
                    if len(attempts) == 1:
                        # A concurrent wake must not bypass the failed write's retry delay.
                        self.store._notify_signal_listeners()
                        raise sqlite3.OperationalError("mock write failure")
                    return record(*args, **kwargs)

                with patch("signal_delivery.deliver", deliver), patch.object(self.store, method, fail_once):
                    task = asyncio.create_task(signal_loop(self.air, self.root, 8935, "radio"))
                    try:
                        await asyncio.wait_for(retried.wait(), timeout=2.0)
                    finally:
                        task.cancel()
                        with self.assertRaises(asyncio.CancelledError):
                            await task
                self.assertGreaterEqual(attempts[1] - attempts[0], SIGNAL_POLL_SECONDS * 0.95)
                self.assertEqual(self.store.pending_signals_count(), 0)

    async def test_installer_wires_newsroom_desk_and_standby_outputs(self):
        ws = self.root / "ws"
        (ws / ".masc").mkdir(parents=True, mode=0o700)
        proc = subprocess.run(
            [
                sys.executable, str(INSTALL_SCRIPT),
                "--base-path", str(ws),
                "--masc-port", "8935",
                "--data-dir", str(self.data_dir),
                "--dry-run",
            ],
            capture_output=True, text=True, check=True,
        )
        out = proc.stdout
        self.assertIn("desk-news-cal", out)
        self.assertIn("desk-news-ed", out)
        self.assertIn("mic-relief-e", out)


@unittest.skipUnless(HAS_AIOHTTP, "aiohttp not installed")
class RadioRealtimeHttpTests(unittest.IsolatedAsyncioTestCase):
    async def asyncSetUp(self):
        self._tmp = tempfile.TemporaryDirectory()
        self.root = Path(self._tmp.name)
        self.data_dir = self.root / "data"
        self.data_dir.mkdir(mode=0o700)
        self.state_dir = self.root / "state"
        self.state_dir.mkdir(mode=0o700)
        p = self.data_dir / "station.toml"
        p.write_text(STATION_TOML, encoding="utf-8")
        os.chmod(p, 0o600)

        ts = datetime(2026, 12, 13, 18, 10, 0, tzinfo=ZoneInfo("Asia/Seoul")).timestamp()
        self.clock = FakeClock(ts)
        self.store = RadioStore(self.state_dir)
        self.config = LiveConfig(
            self.data_dir,
            dynamic_provider=self.store.list_dynamic_channels,
            schedule_provider=self.store.list_channel_slots,
        )
        self.voice = FakeVoice(self.store.audio_dir)
        self.search = TrackSearcher(self.store, allow_youtube=False, allow_live_network=False)
        self.hub = BroadcastHub(self.state_dir, clock=self.clock)
        self.store.register_close(self.hub.close)
        self.air = AirEngine(self.store, self.config, self.voice, clock=self.clock)
        self.app = build_app(
            self.store, self.config, self.search, self.air,
            allowed_origin="http://127.0.0.1",
            local_only=True,
            hub=self.hub,
            sse_keepalive_seconds=0.15,
        )
        self.server = TestServer(self.app)
        self.client = TestClient(self.server)
        await self.client.start_server()

    async def asyncTearDown(self):
        await self.client.close()
        self.store.close()
        self._tmp.cleanup()

    async def test_health_watchdog_ok_and_degraded(self):
        hdrs = {"Host": "127.0.0.1"}
        # P2-4 regression: if air_loop never finished tick #1 past 15s from boot, /health must be 503 degraded
        self.air._last_tick_at = None
        self.air._started_at = self.clock() - 20.0
        r_boot_stuck = await self.client.get("/health", headers=hdrs)
        self.assertEqual(r_boot_stuck.status, 503)

        # Recover with a live tick -> 200 ok
        await self.air.tick()
        r_ok = await self.client.get("/health", headers=hdrs)
        self.assertEqual(r_ok.status, 200)
        body = await r_ok.json()
        self.assertEqual(body["status"], "ok")
        self.assertTrue(body["config_ok"])
        self.assertEqual(body["channels_enabled"], 2)
        self.assertIn("heartbeat_age_s", body)
        self.assertIn("signals_pending", body)

        # Advance clock > 15s without ticking -> degraded 503
        self.clock.advance(25)
        r_bad = await self.client.get("/health", headers=hdrs)
        self.assertEqual(r_bad.status, 503)
        body_bad = await r_bad.json()
        self.assertEqual(body_bad["status"], "degraded")
        self.assertGreater(body_bad["heartbeat_age_s"], 15.0)

    async def test_channel_schedule_endpoint_and_public_panelist_credits(self):
        hdrs = {"Host": "127.0.0.1"}
        r = await self.client.get("/channels/main/schedule", headers=hdrs)
        self.assertEqual(r.status, 200)
        data = await r.json()
        self.assertEqual(data["channel"], "main")
        self.assertEqual(data["schedule_mode"], "scheduled")
        self.assertTrue(data["on_schedule"])
        self.assertEqual(data["schedule"][0]["panelist_credits"], ["Panel Charlie", "Panel Delta"])
        self.assertTrue(data["schedule"][0]["is_current"])
        # Internal handles must NOT leak into public schedule
        self.assertNotIn("host", data["schedule"][0])
        self.assertNotIn("panelists", data["schedule"][0])

        # SSOT: booked shift override reflects identically in both /station and /channels/{id}/schedule
        _, slot_s, slot_e = self.config.station.channel("main").current_show(self.clock(), self.config.station.tz())
        self.store.upsert_shift(
            channel="main", slot_start=slot_s, slot_end=slot_e,
            show_title="Evening Talk", host="relief-e", now=self.clock(),
        )
        r_sched = await self.client.get("/channels/main/schedule", headers=hdrs)
        r_stat = await self.client.get("/station?ch=main", headers=hdrs)
        self.assertEqual((await r_sched.json())["schedule"][0]["credit"], "Relief Echo")
        self.assertEqual((await r_stat.json())["schedule"][0]["credit"], "Relief Echo")

        r400 = await self.client.get("/channels/nonexistent/schedule", headers=hdrs)
        self.assertEqual(r400.status, 400)

    async def test_sse_events_push_filtering_keepalive_and_clean_shutdown(self):
        hdrs = {"Host": "127.0.0.1"}
        async with self.client.get("/events?ch=main", headers=hdrs) as resp:
            self.assertEqual(resp.status, 200)
            self.assertIn("text/event-stream", resp.headers.get("Content-Type", ""))
            self.assertIn("no-transform", resp.headers.get("Cache-Control", ""))
            # Read hello event
            line1 = (await asyncio.wait_for(resp.content.readline(), timeout=2.0)).decode()
            line2 = (await asyncio.wait_for(resp.content.readline(), timeout=2.0)).decode()
            _ = await asyncio.wait_for(resp.content.readline(), timeout=2.0)
            self.assertEqual(line1.strip(), "event: hello")
            self.assertEqual(json.loads(line2.removeprefix("data: "))["channel"], "main")

            # Publish unrelated lounge event (should be filtered out) then main event
            self.air.notify_change("lounge", "speak")
            self.air.notify_change("main", "speak")
            # Next frame should be the main cue (or keepalive if timer raced; skip comments)
            event_line = ""
            data_line = ""
            for _ in range(5):
                ln = (await asyncio.wait_for(resp.content.readline(), timeout=2.0)).decode()
                if ln.startswith(":"):
                    continue
                if ln.startswith("event:"):
                    event_line = ln.strip()
                    data_line = (await asyncio.wait_for(resp.content.readline(), timeout=2.0)).decode().strip()
                    break
            self.assertEqual(event_line, "event: cue")
            ev_data = json.loads(data_line.removeprefix("data: "))
            self.assertEqual(ev_data["channel"], "main")
            self.assertEqual(ev_data["reason"], "speak")

        # P1-5 regression: global + per-IP subscriber cap enforcement on EventBroadcaster
        hub_sse = EventBroadcaster(max_subscribers=3, max_per_client=2)
        q1, err1 = hub_sse.subscribe("main", client_key="1.2.3.4")
        q2, err2 = hub_sse.subscribe("main", client_key="1.2.3.4")
        q3, err3 = hub_sse.subscribe("main", client_key="1.2.3.4")
        q4, err4 = hub_sse.subscribe("main", client_key="5.6.7.8")
        q5, err5 = hub_sse.subscribe("main", client_key="9.9.9.9")
        self.assertIsNotNone(q1)
        self.assertIsNotNone(q2)
        self.assertIsNone(q3)
        self.assertEqual(err3, "ip_cap")
        self.assertIsNotNone(q4)
        self.assertIsNone(q5)
        self.assertEqual(err5, "global_cap")
        hub_sse.close_all()

    async def test_show_credit_survives_scheduled_host_shift_materialization(self):
        path = self.data_dir / "station.toml"
        path.write_text(STATION_TOML.replace('title = "Evening Talk"', 'title = "Evening Talk"\ncredit = "Evening DJ"'))
        self.config.reload_strict()
        await self.air.tick()
        headers = {"Host": "127.0.0.1"}
        for url in ("/station?ch=main", "/channels/main/schedule"):
            res = await self.client.get(url, headers=headers)
            self.assertEqual((await res.json())["schedule"][0]["credit"], "Evening DJ")

    async def test_head_events_does_not_open_a_subscription(self):
        headers = {"Host": "127.0.0.1"}
        res = await self.client.head("/events?ch=main", headers=headers)
        self.assertEqual(res.status, 405)
        self.assertEqual(await res.read(), b"")
        health = await self.client.get("/health", headers=headers)
        self.assertEqual((await health.json())["sse_subscribers"], 0)

    async def test_sse_closes_when_channel_disabled_or_station_shuts_down(self):
        headers = {"Host": "127.0.0.1"}
        async with self.client.get("/events?ch=main", headers=headers) as resp:
            await asyncio.wait_for(resp.content.readuntil(b"\n\n"), timeout=2)
            self.assertEqual(await asyncio.wait_for(resp.content.readuntil(b"\n\n"), timeout=2), b": keepalive\n\n")
            path = self.data_dir / "station.toml"
            path.write_text(STATION_TOML.replace('id = "main"', 'id = "main"\nenabled = false'))
            self.config.reload_strict()
            self.air.notify_change(None, "channel_config", category="config")
            tail = await asyncio.wait_for(resp.content.read(), timeout=2)
            self.assertIn(b'"reason":"channel_disabled"', tail)
            self.assertTrue(resp.content.at_eof())
        health = await self.client.get("/health", headers=headers)
        self.assertEqual((await health.json())["sse_subscribers"], 0)
        async with self.client.get("/events?ch=lounge", headers=headers) as resp:
            await asyncio.wait_for(resp.content.readuntil(b"\n\n"), timeout=2)
            await self.app.shutdown()
            await asyncio.wait_for(resp.content.read(), timeout=2)
            self.assertTrue(resp.content.at_eof())

    async def test_app_js_eventsource_instant_push_and_channel_switch(self):
        node = shutil.which("node")
        if not node:
            self.skipTest("node not available")
        harness = r"""
const fs = require("fs");
const vm = require("vm");
const assert = require("assert");

async function run() {
  const els = new Map();
  const makeEl = (id) => {
    const listeners = {};
    const el = {
      id, hidden: false, disabled: false, value: "", href: "", text: "",
      get textContent() { return this.text; },
      set textContent(value) { this.text = String(value); this.children.length = 0; },
      dataset: {}, style: {}, children: [],
      classList: { toggle() {}, remove() {}, add() {} },
      setAttribute() {}, getAttribute() { return null; },
      appendChild(c) { this.children.push(c); },
      addEventListener(type, fn) { listeners[type] = fn; },
      click() { return listeners.click(); },
    };
    els.set(id, el);
    return el;
  };
  [
    "channels", "shows", "playlist", "more", "progress-fill", "time-elapsed", "time-total",
    "live-pill", "live-state", "sse-pill", "sse-state", "channel-freq", "show-title", "show-meta",
    "rc-enjoy", "rc-music", "rc-talk", "ext-link", "np-text", "np-kind", "np-speaker", "np-title",
    "up-next-wrap", "up-next", "station-name", "station-motto", "tune", "hear", "volume", "volume-pct",
    "mute", "req-query", "req-track-id", "req-video", "discover-results", "request-form",
    "request-submit", "req-feedback", "req-listener", "req-note",
  ].forEach(makeEl);

  const openedSources = [];
  class FakeEventSource {
    constructor(url) {
      this.url = url;
      this.readyState = 1;
      this.closed = false;
      this.listeners = new Map();
      openedSources.push(this);
    }
    addEventListener(type, fn) {
      if (!this.listeners.has(type)) this.listeners.set(type, []);
      this.listeners.get(type).push(fn);
    }
    emit(type, payload) {
      for (const fn of (this.listeners.get(type) || [])) fn(payload);
    }
    close() { this.closed = true; this.readyState = 2; }
  }

  const react = makeEl("react");
  react.getAttribute = () => "enjoy";
  const events = {}, intervals = {};
  const turn = () => new Promise((resolve) => setImmediate(resolve));
  let onAirCalls = 0, playlistCalls = 0;
  let failNext = false, holdAir = false, releaseAir, releaseReact;
  let continuity = false;
  const ctx = {
    window: null,
    document: {
      title: "",
      getElementById: (id) => els.get(id) || makeEl(id),
      querySelectorAll: (selector) => selector === "[data-react]" ? [react] : [],
      createElement: () => makeEl("_dyn_" + Math.random()),
    },
    location: { search: "", href: "http://127.0.0.1:19425/" },
    history: { replaceState() {} },
    EventSource: FakeEventSource,
    URL, URLSearchParams, AbortController, Date, Math, Number, String, Array, Set, JSON, Promise, Error,
    encodeURIComponent, setTimeout, clearTimeout,
    setInterval(fn, ms) { intervals[ms] = fn; },
    addEventListener(type, fn) { events[type] = fn; },
    RadioPlayer: { sync() {}, stop() {}, setOnTrackEnded(fn) { this.ended = fn; } },
    fetch: (path) => {
      const channel = new URL(path, ctx.location.href).searchParams.get("ch") || "main";
      if (path === "/react") {
        return Promise.resolve({ ok: true, json: () => new Promise((resolve) => {
          releaseReact = () => resolve({ reactions: { enjoy: 3 } });
        }) });
      }
      if (path.startsWith("/station")) {
        return Promise.resolve({
          ok: true, status: 200,
          json: async () => ({
            station: { name: "Test FM", motto: "" },
            capabilities: { sse: true },
            selected_channel: channel,
            channels: [
              { id: "main", name: "Main FM", frequency: "FM 91.9", state: "waiting", schedule_mode: "scheduled" },
              { id: "next", name: "Next FM", frequency: "FM 92.1", state: "live" },
            ],
            schedule: [{
              start: 100, end: 200, start_hour: 18, end_hour: 20, title: "Evening Talk",
              credit: "Host Alpha", panelist_credits: ["Panel Charlie", "Panel Delta"], is_current: true,
            }],
          }),
        });
      }
      if (path.startsWith("/playlist")) {
        playlistCalls += 1;
        return Promise.resolve({ ok: true, status: 200, json: async () => ({ items: [{ id: 1, title: channel }], next_before: null }) });
      }
      if (path.startsWith("/on-air")) {
        onAirCalls += 1;
        if (failNext) {
          failNext = false;
          return Promise.resolve({ ok: false, status: 503 });
        }
        return Promise.resolve({
          ok: true, status: 200,
          json: async () => {
            if (holdAir) await new Promise((resolve) => { releaseAir = resolve; });
            return {
              channel: { id: channel, name: channel, frequency: "FM 91.9", schedule_mode: "scheduled", on_schedule: true },
              state: "live", continuity, show: { title: "Evening Talk", start: 100 },
              playing: { id: "s" + onAirCalls, kind: "voice", is_standby: onAirCalls > 1, title: "Break " + onAirCalls, duration: 10, elapsed: 1 },
              up_next: [{ title: channel, duration: 5 }], reactions: { enjoy: 1 },
            };
          },
        });
      }
      return Promise.resolve({ ok: true, status: 200, json: async () => ({}) });
    },
  };
  ctx.window = ctx;
  vm.runInNewContext(fs.readFileSync(process.argv[1], "utf8"), ctx);
  await new Promise((r) => setTimeout(r, 30));

  assert.strictEqual(openedSources.length, 1, "EventSource must connect once");
  assert.strictEqual(openedSources[0].url, "/events?ch=main");
  openedSources[0].emit("hello", {});
  assert.strictEqual(els.get("sse-state").textContent, "LIVE PUSH");
  assert.strictEqual(els.get("sse-pill").hidden, false);

  // Queue updates can arrive more often than a slow snapshot. Keep both
  // in-flight reads alive and take one fresh sample after the last update.
  const oldFetch = ctx.fetch;
  const delays = new Map(), pending = [];
  ctx.setTimeout = (fn, ms) => { delays.set(fn, ms); return fn; };
  ctx.clearTimeout = fn => delays.delete(fn);
  ctx.fetch = (path, options) => {
    if (!path.startsWith("/on-air")) return oldFetch(path, options);
    return new Promise(resolve => pending.push({
      signal: options.signal,
      fail() { resolve({ ok: false, status: 503 }); },
      ending(id) {
        resolve({ ok: true, json: async () => ({
          channel: { id: "main", name: "Main" }, state: "waiting", show: { title: "Talk", start: 100 },
          playing: null, ending_voice_id: id, reactions: {},
        }) });
      },
      reply(title) {
        resolve({ ok: true, json: async () => ({
          channel: { id: "main", name: "Main" }, state: "live", show: { title: "Talk", start: 100 },
          playing: { id: title, kind: "voice", title, duration: 20, elapsed: 1 }, reactions: {},
        }) });
      },
    }));
  };
  function cue(reason) {
    openedSources[0].emit("cue", { data: JSON.stringify({ category: "playback", reason }) });
    const [tick] = [...delays].find(([, ms]) => ms === 150);
    delays.delete(tick);
    tick();
  }
  for (const reason of ["station_buffer", "interval_ready", "panel_reply", "speak"]) cue(reason);
  assert.strictEqual(pending.length, 2);
  assert.ok(!pending[0].signal.aborted && !pending[1].signal.aborted);
  pending[0].reply("On air");
  await turn();
  assert.strictEqual(els.get("np-title").textContent, "On air");
  assert.strictEqual(pending.length, 3, "run one trailing refresh");
  cue("segment_start");
  assert.ok(pending[1].signal.aborted && pending[2].signal.aborted);
  pending[1].reply("stale");
  pending[2].reply("stale");

  // A radio announcement can finish locally after the station cuts to
  // a short voice. The first read after that cut may be our only chance
  // to hear it. The old deck draining must not cancel it.
  const ended = ctx.RadioPlayer.ended({ finishedVoiceId: "On air" });
  assert.ok(!pending[3].signal.aborted, "keep the read started by the new segment");
  assert.strictEqual(pending.length, 5, "do not wait for a stalled first read");
  pending[3].reply("New voice");
  await turn();
  assert.strictEqual(els.get("np-title").textContent, "New voice");
  pending[4].reply("On air");
  await ended;
  await turn();
  assert.strictEqual(els.get("np-title").textContent, "New voice");
  assert.strictEqual(delays.size, 0);

  const atCut = pending.length;
  cue("segment_start");
  cue("station_buffer");
  const drained = ctx.RadioPlayer.ended({ finishedVoiceId: "New voice" });
  assert.strictEqual(pending.length, atCut + 2, "at most two reads at the cut");
  assert.ok(!pending[atCut].signal.aborted);
  pending[atCut].reply("Last words");
  await turn();
  assert.strictEqual(els.get("np-title").textContent, "Last words");
  const later = pending.length;
  cue("segment_start");
  for (const request of pending.slice(atCut + 1, later)) {
    assert.ok(request.signal.aborted, "a newer station cut supersedes both");
    request.reply("stale");
  }
  pending[later].reply("Next song");
  await drained;
  await turn();
  assert.strictEqual(els.get("np-title").textContent, "Next song");
  assert.strictEqual(delays.size, 0);

  // A cut may sample the station just before its next item starts.
  // In that case still perform the refresh owed by the local completion.
  const early = pending.length;
  cue("segment_end");
  ctx.RadioPlayer.ended({ finishedVoiceId: "Next song" });
  assert.strictEqual(pending.length, early + 2);
  pending[early].reply("Next song");
  await turn();
  assert.strictEqual(pending.length, early + 2);
  pending[early + 1].reply("End of break");
  await turn();
  assert.strictEqual(els.get("np-title").textContent, "End of break");

  // The playout clock may close the old item after its airtime expires.
  // A late response with that marker must not cancel the following voice.
  const atEnd = pending.length;
  cue("segment_end");
  pending[atEnd].ending("End of break");
  await turn();
  cue("segment_start");
  ctx.RadioPlayer.ended({ finishedVoiceId: "End of break" });
  assert.ok(!pending[atEnd + 1].signal.aborted);
  pending[atEnd + 2].ending("End of break");
  await turn();
  assert.ok(!pending[atEnd + 1].signal.aborted, "ending marker arrived before the reply");
  pending[atEnd + 1].reply("After the tick");
  await turn();
  assert.strictEqual(els.get("np-title").textContent, "After the tick");

  // A faster poll does not disqualify an earlier read of the new item
  // if it only saw the old item or missed the server altogether.
  for (const result of ["old", "503", "next"]) {
    const i = pending.length;
    const previous = els.get("np-title").textContent;
    const next = "Voice after " + result;
    cue("segment_start");
    cue("station_buffer");
    ctx.RadioPlayer.ended({ finishedVoiceId: previous });
    if (result === "503") pending[i + 1].fail();
    else pending[i + 1].reply(result === "old" ? previous : next);
    await turn();
    assert.strictEqual(pending[i].signal.aborted, result === "next");
    pending[i].reply(result === "next" ? "stale" : next);
    await turn();
    assert.strictEqual(els.get("np-title").textContent, next);
    assert.strictEqual(delays.size, 0);
  }

  // Either response can also arrive immediately before the local end.
  for (const result of ["first", "second", "503"]) {
    const i = pending.length;
    const previous = els.get("np-title").textContent;
    const next = result === "503" ? "End of break" : "Next after " + result;
    cue("segment_start");
    cue("station_buffer");
    const faster = result === "first" ? i : i + 1;
    const slower = faster === i ? i + 1 : i;
    if (result === "503") pending[faster].fail();
    else pending[faster].reply(previous);
    await turn();
    ctx.RadioPlayer.ended({ finishedVoiceId: previous });
    assert.ok(!pending[slower].signal.aborted, "keep the other read of the same cut");
    pending[i + 2].reply(next);
    await turn();
    assert.ok(pending[slower].signal.aborted);
    pending[slower].reply("stale");
    await turn();
    assert.strictEqual(els.get("np-title").textContent, next);
  }

  // Only a matching voice with a fresh station cut can reuse the read.
  for (const [reason, event] of [
    ["station_buffer", { finishedVoiceId: "End of break" }],
    ["segment_start", { finishedVoiceId: "Previous channel" }],
    ["segment_start", undefined],
    ["segment_start", { discardSnapshot: true, finishedVoiceId: "End of break" }],
  ]) {
    const before = pending.length;
    cue(reason);
    const done = ctx.RadioPlayer.ended(event);
    assert.ok(pending[before].signal.aborted);
    pending[before].reply("stale");
    pending[before + 1].reply("End of break");
    await done;
    await turn();
    assert.strictEqual(els.get("np-title").textContent, "End of break");
    assert.strictEqual(delays.size, 0);
  }
  // Both polls failing still reaches the normal reconnect threshold.
  const broken = pending.length;
  cue("segment_start");
  ctx.RadioPlayer.ended({ finishedVoiceId: "End of break" });
  pending[broken + 1].fail();
  await turn();
  assert.ok(!pending[broken].signal.aborted);
  pending[broken].fail();
  await turn();
  assert.strictEqual(els.get("live-state").textContent, "RECONNECTING");
  assert.strictEqual(delays.size, 0);
  cue("segment_start");
  pending[broken + 2].reply("On air");
  await turn();
  assert.strictEqual(els.get("np-title").textContent, "On air");
  ctx.fetch = oldFetch;
  ctx.setTimeout = setTimeout;
  ctx.clearTimeout = clearTimeout;

  // P1-5 regression: reaction SSE updates DOM directly without calling /on-air
  const beforeReact = onAirCalls;
  openedSources[0].emit("cue", {
    data: JSON.stringify({ channel: "main", category: "reaction", reason: "reaction", reactions: { enjoy: 7, music: 3, talk: 2 } }),
  });
  await new Promise((r) => setTimeout(r, 200));
  assert.strictEqual(onAirCalls, beforeReact, "reaction SSE must NOT trigger /on-air storm");
  assert.strictEqual(els.get("rc-enjoy").textContent, "7");

  // P1-5 regression: burst of 3 cue events coalesces into 1 /on-air refresh and shows STANDBY RELIEF badge
  const before = onAirCalls;
  openedSources[0].emit("cue", { data: JSON.stringify({ channel: "main", category: "playback", reason: "speak" }) });
  openedSources[0].emit("cue", { data: JSON.stringify({ channel: "main", category: "playback", reason: "speak" }) });
  openedSources[0].emit("cue", { data: JSON.stringify({ channel: "main", category: "playback", reason: "speak" }) });
  await new Promise((r) => setTimeout(r, 220));
  assert.strictEqual(onAirCalls, before + 1, "burst SSE cue events must coalesce into one /on-air refresh");
  assert.strictEqual(els.get("np-kind").textContent, "STANDBY RELIEF");
  const dialStatus = (i) => els.get("channels").children[i].children.find(c => c.className.includes("ch-state-pill"));
  assert.strictEqual(dialStatus(0).textContent, els.get("live-state").textContent,
    "the active channel follows pushed playout even when the station catalog said waiting");

  // Schedule summary highlights current slot + NOW tag + public panelist chips
  const showsBox = els.get("shows");
  const firstDetails = showsBox.children[0];
  assert.strictEqual(firstDetails.className, "is-current");
  assert.strictEqual(firstDetails.open, true);
  const sumChildren = firstDetails.children[0].children;
  assert.strictEqual(sumChildren[2].children[0].textContent, "NOW");
  assert.ok(sumChildren[1].textContent.includes("Panel: Panel Charlie, Panel Delta"), "schedule must render panelist_credits");

  // Keep playback from the delayed snapshot but prefer newer pushed counters.
  holdAir = true;
  const air = ctx.RadioPlayer.ended();
  const post = react.click();
  await turn();
  openedSources[0].emit("cue", { data: JSON.stringify({ category: "reaction", reactions: { enjoy: 8 } }) });
  holdAir = false;
  releaseAir();
  await air;
  assert.strictEqual(els.get("rc-enjoy").textContent, "8");
  assert.strictEqual(els.get("np-title").textContent, "Break " + onAirCalls);
  releaseReact();
  await post;
  assert.strictEqual(els.get("rc-enjoy").textContent, "8");

  // End and start arrive in the same server tick. A non-segment cue may arrive first.
  const beforeList = playlistCalls;
  const beforeAir = onAirCalls;
  for (const reason of ["speak", "segment_end", "segment_start"]) {
    openedSources[0].emit("cue", { data: JSON.stringify({ reason }) });
  }
  await new Promise((r) => setTimeout(r, 220));
  assert.strictEqual(playlistCalls, beforeList + 1);
  assert.strictEqual(onAirCalls, beforeAir + 1);
  assert.strictEqual(els.get("rc-enjoy").textContent, "1", "later snapshots still update counters");

  // A reconnected stream does not repeat the item started before hello.
  continuity = true;
  await ctx.RadioPlayer.ended();
  const duringBreak = onAirCalls;
  await intervals[3000]();
  assert.strictEqual(onAirCalls, duringBreak + 1);
  continuity = false;
  openedSources[0].emit("hello", {});
  await new Promise((r) => setTimeout(r, 220));
  assert.strictEqual(onAirCalls, duringBreak + 2);
  await intervals[3000]();
  assert.strictEqual(onAirCalls, duringBreak + 2, "regular live polling resumes");

  // While a voice drains, retuning must use the newer station snapshot.
  let tuned = true, holdVoice = true;
  const synced = [];
  ctx.RadioPlayer.toggleTune = () => (tuned = !tuned);
  ctx.RadioPlayer.sync = (data) => {
    if (holdVoice) return "deferred";
    synced.push(data.playing.id);
  };
  const displayed = els.get("np-title").textContent;
  await ctx.RadioPlayer.ended();
  assert.strictEqual(els.get("np-title").textContent, displayed);
  holdVoice = false;
  els.get("tune").click();
  els.get("tune").click();
  assert.deepStrictEqual(synced, ["s" + onAirCalls]);
  assert.strictEqual(els.get("np-title").textContent, "Break " + onAirCalls);

  for (let i = 0; i < 2; i++) {
    failNext = true;
    await ctx.RadioPlayer.ended();
  }
  els.get("tune").click();
  await intervals[30000]();
  await turn();
  assert.strictEqual(els.get("live-state").textContent, "RECONNECTING");
  assert.strictEqual(dialStatus(0).textContent, "RECONNECTING");
  assert.strictEqual(els.get("np-title").textContent, "");
  assert.strictEqual(els.get("ext-link").hidden, true);
  assert.ok(els.get("shows").children.length && els.get("playlist").children.length);
  els.get("tune").click();
  await turn();
  assert.strictEqual(dialStatus(0).textContent, "ON AIR");
  assert.strictEqual(synced.at(-1), "s" + onAirCalls);

  // A new station has no usable snapshot until its first successful response.
  const oldPost = react.click();
  await turn();
  openedSources[0].emit("error", {});
  holdAir = true;
  const oldChannel = ctx.RadioPlayer.ended();
  await turn();
  const olderBody = releaseAir;
  const lastPoll = intervals[3000]();
  await turn();
  const newerBody = releaseAir;
  assert.notStrictEqual(olderBody, newerBody);
  holdAir = false;
  failNext = true;
  els.get("channels").children[1].click();
  assert.strictEqual(openedSources[0].closed, true);
  assert.strictEqual(els.get("sse-state").textContent, "POLLING");
  assert.strictEqual(els.get("np-title").textContent, "");
  assert.strictEqual(els.get("playlist").children.length, 0);
  assert.strictEqual(els.get("up-next").children.length, 0);
  await turn();
  assert.strictEqual(openedSources[1].url, "/events?ch=next");
  openedSources[1].emit("hello", {});
  const beforeLate = synced.length;
  newerBody();
  olderBody();
  await Promise.all([lastPoll, oldChannel]);
  assert.strictEqual(synced.length, beforeLate, "neither body can restore the previous station");
  assert.strictEqual(els.get("np-title").textContent, "");
  releaseReact();
  await oldPost;
  assert.strictEqual(els.get("rc-enjoy").textContent, "0");
  const afterFailure = onAirCalls;
  await intervals[3000]();
  assert.strictEqual(onAirCalls, afterFailure + 1);
  assert.strictEqual(els.get("up-next").children[0].children[0].textContent, "next");
  await intervals[3000]();
  assert.strictEqual(onAirCalls, afterFailure + 1, "healthy push should suppress polling");

  const cachedPost = react.click();
  await turn();
  events.pagehide({ persisted: true });
  assert.strictEqual(openedSources[1].closed, true);
  assert.strictEqual(els.get("sse-state").textContent, "POLLING");
  events.pageshow({ persisted: true });
  await turn();
  assert.strictEqual(openedSources.length, 3);
  assert.strictEqual(openedSources[2].url, "/events?ch=next");
  assert.strictEqual(onAirCalls, afterFailure + 2, "recover changes missed while cached");
  openedSources[2].emit("hello", {});
  assert.strictEqual(els.get("sse-state").textContent, "LIVE PUSH");
  releaseReact();
  await cachedPost;
  assert.strictEqual(els.get("rc-enjoy").textContent, "1", "pre-cache response must not rewind the restored page");

  // P2-2 regression: terminal CLOSED (readyState=2) error must schedule reconnect
  openedSources[2].readyState = 2;
  openedSources[2].emit("error", {});
  assert.strictEqual(openedSources[2].closed, true);
  assert.strictEqual(els.get("sse-state").textContent, "RECONNECT");
  events.pagehide({ persisted: false });
}

run().then(() => console.log("SSE_APP_JS_OK")).catch((e) => { console.error(e); process.exit(1); });
"""
        proc = subprocess.run(
            [node, "-e", harness, str(RADIO_DIR / "site" / "app.js")],
            capture_output=True, text=True, check=True,
        )
        self.assertIn("SSE_APP_JS_OK", proc.stdout)


if __name__ == "__main__":
    unittest.main()
