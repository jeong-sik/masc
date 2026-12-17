"""Hourly listener samples: lowest, highest and average tabs, for the Keeper tool and the card."""

from __future__ import annotations

from datetime import datetime
import json
import os
from pathlib import Path
import sys
import tempfile
import unittest

sys.path.insert(0, str(Path(__file__).resolve().parent))
from test_radio_web import SAMPLE_STATION_TOML
from air import AirEngine
from listener_tally import (
    PERIODS_BEFORE_GONE, SECONDS_PER_HOUR, HourRange, Listening, ListenerReport, ListenerSampler, ReceiverSource,
)
from models import LISTENER_REPORT_SECONDS_MIN, ListenerLimits, LiveConfig
import radio_mcp
from search import TrackSearcher
from store import RadioStore
from voice import VoiceSynthesizer
from worker import RadioWorker

PERIOD = 60
LIMITS = ListenerLimits(period=PERIOD, tabs=8)
HOUR = 1_800_000_000 - 1_800_000_000 % SECONDS_PER_HOUR
TABS = ["A" * 22, "B" * 22, "C" * 22, "D" * 22]


def on(channel: str) -> Listening:
    return Listening(channel=channel, hidden=False, apple=False, source=ReceiverSource.YOUTUBE)


class Desk(unittest.TestCase):
    def setUp(self):
        tmp = tempfile.TemporaryDirectory()
        self.addCleanup(tmp.cleanup)
        self.store = RadioStore(Path(tmp.name) / "state")
        self.addCleanup(self.store.close)
        self.tally = self.store.listeners

    def tune(self, key: str, channel: str | None, at: float) -> None:
        self.tally.report(ListenerReport(key, None if channel is None else on(channel)), now=at, limits=LIMITS)

    def sample(self, at: float, channels=("main", "cinema")) -> None:
        self.tally.sample(now=at, period=PERIOD, channels=channels)


class SampleTests(Desk):
    def test_each_sample_counts_the_station_and_every_channel_named(self):
        self.tune(TABS[0], "main", HOUR)
        self.tune(TABS[1], "main", HOUR)
        self.tune(TABS[2], "late", HOUR)
        self.sample(HOUR + 10)
        self.tune(TABS[1], None, HOUR + 20)
        self.tune(TABS[3], "main", HOUR + 30)
        self.tune(TABS[0], None, HOUR + 30)
        self.tune(TABS[2], None, HOUR + 30)
        self.sample(HOUR + 40)
        self.tune(TABS[0], "main", HOUR + 3590)
        self.tune(TABS[3], "main", HOUR + 3590)
        self.sample(HOUR + 3600)
        station = self.tally.station_hours(first=HOUR, last=HOUR + 3600)
        self.assertEqual(station, (HourRange(HOUR, 2, 1, 3, 4), HourRange(HOUR + 3600, 1, 2, 2, 2)))
        # A channel with no tab reads 0. A tab on a channel not named still has its channel counted.
        self.assertEqual(dict(self.tally.channel_hours(first=HOUR, last=HOUR + 3600)), {
            "cinema": (HourRange(HOUR, 2, 0, 0, 0), HourRange(HOUR + 3600, 1, 0, 0, 0)),
            "late": (HourRange(HOUR, 1, 1, 1, 1),),
            "main": (HourRange(HOUR, 2, 1, 2, 3), HourRange(HOUR + 3600, 1, 2, 2, 2)),
        })
        self.assertEqual(station[0].average, 2.0)
        self.assertEqual(self.tally.station_hours(first=HOUR + 3600, last=HOUR + 3600),
                         (HourRange(HOUR + 3600, 1, 2, 2, 2),))

    def test_a_silent_tab_is_out_of_the_sample(self):
        self.tune(TABS[0], "main", HOUR)
        self.sample(HOUR + PERIOD * PERIODS_BEFORE_GONE + 1)
        self.assertEqual(self.tally.station_hours(first=HOUR, last=HOUR), (HourRange(HOUR, 1, 0, 0, 0),))


class SamplerTests(Desk):
    def test_sampling_waits_for_every_tab_to_report_and_restarts_the_wait_when_turned_back_on(self):
        sampler = ListenerSampler()
        ready = PERIOD * PERIODS_BEFORE_GONE
        self.assertEqual(sampler.tick(self.tally, None, ["main"], HOUR), LISTENER_REPORT_SECONDS_MIN)
        self.assertEqual(sampler.tick(self.tally, LIMITS, ["main"], HOUR), PERIOD)
        sampler.tick(self.tally, LIMITS, ["main"], HOUR + ready - 1)
        self.assertEqual(self.tally.station_hours(first=HOUR, last=HOUR), ())
        sampler.tick(self.tally, LIMITS, ["main"], HOUR + ready)
        sampler.tick(self.tally, None, ["main"], HOUR + ready + 60)
        sampler.tick(self.tally, LIMITS, ["main"], HOUR + ready + 120)
        sampler.tick(self.tally, LIMITS, ["main"], HOUR + 2 * ready + 119)
        self.assertEqual(self.tally.station_hours(first=HOUR, last=HOUR)[0].samples, 1)
        sampler.tick(self.tally, LIMITS, ["main"], HOUR + 2 * ready + 120)
        self.assertEqual(self.tally.station_hours(first=HOUR, last=HOUR)[0].samples, 2)


class KeeperAndCardTests(unittest.IsolatedAsyncioTestCase):
    async def asyncSetUp(self):
        tmp = tempfile.TemporaryDirectory()
        self.addCleanup(tmp.cleanup)
        root = Path(tmp.name)
        self.data_dir = root / "data"
        self.data_dir.mkdir(mode=0o700)
        self.now = float(HOUR + 3600 + 600)
        self.store = RadioStore(root / "state")
        self.addCleanup(self.store.close)

    def serve(self, *, counting: bool) -> RadioWorker:
        cfg = self.data_dir / "station.toml"
        setting = f"listener_report_seconds = {PERIOD}\nlistener_tab_limit = 8\n" if counting else ""
        cfg.write_text(SAMPLE_STATION_TOML.replace("[station]\n", "[station]\n" + setting, 1), encoding="utf-8")
        os.chmod(cfg, 0o600)
        self.config = LiveConfig(self.data_dir, dynamic_provider=self.store.list_dynamic_channels)
        air = AirEngine(self.store, self.config, VoiceSynthesizer(self.store.audio_dir), clock=lambda: self.now)
        self.addAsyncCleanup(air.shutdown)
        return RadioWorker(self.store, self.config, TrackSearcher(self.store, allow_youtube=False), air)

    async def listeners(self, worker: RadioWorker, **args) -> dict:
        return await worker.call("lane_call", {"tool": "radio_listeners", "arguments": args,
                                               "caller": {"kind": "keeper", "name": "host-a"}})

    def card(self, worker: RadioWorker) -> dict:
        return worker.snapshot({"binding": {}, "sources": []})["rows"][0]["fields"]

    def label(self, hour: int) -> str:
        return datetime.fromtimestamp(hour, self.config.station.tz()).isoformat(timespec="minutes")

    async def test_without_counting_the_tool_is_refused_and_the_card_has_no_hour(self):
        worker = self.serve(counting=False)
        reply = await self.listeners(worker)
        self.assertTrue(reply["isError"])
        self.assertEqual(reply["structuredContent"]["code"], "listener_counts_off")
        self.assertNotIn("listeners_last_hour_low", self.card(worker))

    async def test_a_keeper_reads_each_hour_and_the_card_shows_the_last_full_hour(self):
        worker = self.serve(counting=True)
        tally = self.store.listeners
        self.assertNotIn("listeners_last_hour_low", self.card(worker))
        channels = [ch.id for ch in self.config.station.channels if ch.enabled]
        for key in TABS[:3]:
            tally.report(ListenerReport(key, on(channels[0])), now=HOUR + 3000, limits=LIMITS)
        tally.sample(now=HOUR + 3000, period=PERIOD, channels=channels)
        tally.report(ListenerReport(TABS[2], None), now=HOUR + 3100, limits=LIMITS)
        tally.sample(now=HOUR + 3100, period=PERIOD, channels=channels)
        tally.report(ListenerReport(TABS[0], on(channels[0])), now=HOUR + 3650, limits=LIMITS)
        tally.report(ListenerReport(TABS[1], None), now=HOUR + 3650, limits=LIMITS)
        tally.sample(now=HOUR + 3650, period=PERIOD, channels=channels)
        tally.report(ListenerReport(TABS[0], on(channels[0])), now=HOUR + 4150, limits=LIMITS)
        fields = self.card(worker)
        self.assertEqual((fields["listeners_last_hour_low"], fields["listeners_last_hour_high"],
                          fields["listeners_last_hour_average"]), (2, 3, 2.5))

        reply = await self.listeners(worker, hours=2)
        self.assertFalse(reply["isError"], reply)
        result = reply["structuredContent"]
        self.assertEqual(json.loads(reply["content"][0]["text"]), result)
        self.assertEqual(result["sample_seconds"], PERIOD)
        self.assertEqual(result["now"]["listening"], 1)
        first = {"low": 2, "high": 3, "average": 2.5, "samples": 2}
        second = {"low": 1, "high": 1, "average": 1.0, "samples": 1}
        self.assertEqual(result["hours"], [
            {"hour": self.label(HOUR), "complete": True, "station": first,
             "channels": {channels[0]: first, **{c: {"low": 0, "high": 0, "average": 0.0, "samples": 2}
                                                 for c in channels[1:]}}},
            {"hour": self.label(HOUR + 3600), "complete": False, "station": second,
             "channels": {channels[0]: second, **{c: {"low": 0, "high": 0, "average": 0.0, "samples": 1}
                                                  for c in channels[1:]}}},
        ])
        only = (await self.listeners(worker, hours=1, channel=channels[0]))["structuredContent"]["hours"]
        self.assertEqual(only, [{"hour": self.label(HOUR + 3600), "complete": False, "station": second,
                                 "channels": {channels[0]: second}}])
        self.assertTrue((await self.listeners(worker, hours=169))["isError"])
        self.assertTrue((await self.listeners(worker, channel="nowhere"))["isError"])

        # A frame too small for both hours keeps the newer one and says how many were left out.
        args = {"tool": "radio_listeners", "arguments": {"hours": 2}, "caller": {"kind": "keeper", "name": "host-a"}}
        raw = radio_mcp.frame_bytes({"jsonrpc": "2.0", "id": 1, "method": "tools/call",
                                     "params": {"name": "lane_call", "arguments": args}})
        newest = {**result, "hours": result["hours"][1:], "older_hours_omitted": 1}
        limit = len(radio_mcp.frame_bytes({"jsonrpc": "2.0", "id": 1, "result": radio_mcp.tool_result(newest)}))
        frame = await radio_mcp.response(worker, raw, "radio", "test", limit=limit)
        self.assertEqual(frame["result"]["structuredContent"], newest)
        whole = await radio_mcp.response(worker, raw, "radio", "test", limit=limit * 2)
        self.assertEqual(whole["result"]["structuredContent"], result)
        # Not even the newest hour fits: the reply stays whole so the frame error still applies.
        tight = await radio_mcp.response(worker, raw, "radio", "test", limit=limit - 1)
        self.assertEqual(tight["result"]["structuredContent"], result)

        # The operator's read is trimmed the same way inside its confirmed result.
        op = {"tool": "radio_listeners", "arguments": {"hours": 2}}
        raw = radio_mcp.frame_bytes({"jsonrpc": "2.0", "id": 1, "method": "tools/call",
                                     "params": {"name": "lane_operator", "arguments": op}})
        full = (await worker.call("lane_operator", op))["structuredContent"]
        self.assertEqual(full["status"], "confirmed")
        trimmed = {**full, "result": {**full["result"], "hours": full["result"]["hours"][1:],
                                      "older_hours_omitted": 1}}
        limit = len(radio_mcp.frame_bytes({"jsonrpc": "2.0", "id": 1, "result": radio_mcp.tool_result(trimmed)}))
        frame = await radio_mcp.response(worker, raw, "radio", "test", limit=limit)
        self.assertEqual(frame["result"]["structuredContent"], trimmed)


if __name__ == "__main__":
    unittest.main()
