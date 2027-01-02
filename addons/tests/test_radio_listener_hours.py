"""The station records hourly audience samples for the Keeper tool and operator card."""

from __future__ import annotations

from datetime import UTC, datetime
import json
from pathlib import Path
import sys
import unittest

sys.path.insert(0, str(Path(__file__).resolve().parent))
from test_radio_listener_tally import HOUR, PERIOD, TABS, ListenerStation, body
from test_radio_web import SAMPLE_STATION_TOML
from inputs import Refusal
from models import LISTENER_REPORT_SECONDS_MIN
import radio_mcp
from worker import RadioWorker


class SampleTests(ListenerStation):
    def station_samples(self) -> list[tuple]:
        return [tuple(row) for row in self.store.db.execute(
            "SELECT hour_start, samples, low, high, total FROM listener_station_samples ORDER BY hour_start")]

    async def test_each_sample_counts_the_station_and_every_channel_still_heard(self):
        self.configure(document=SAMPLE_STATION_TOML + '\n[[channels]]\nid = "late"\nname = "Late"\n')
        audience = self.open_audience()

        async def tune(index, channel, offset, *, listening=True):
            self.now = float(HOUR + offset)
            report = body(receiver=TABS[index], channel=channel, listening=listening)
            self.assertEqual(await audience.report(report), "recorded")

        async def sample(offset):
            self.now = float(HOUR + offset)
            self.assertEqual(await audience.sample(), PERIOD)

        await sample(-3 * PERIOD)
        await tune(0, "main", 0)
        await tune(1, "main", 0)
        await tune(2, "late", 0)
        # Only the tab knows this channel once its programme has been removed.
        self.configure()
        await sample(10)
        await tune(1, "main", 20, listening=False)
        await tune(3, "main", 30)
        await tune(0, "main", 30, listening=False)
        await tune(2, "late", 30, listening=False)
        await sample(40)
        await tune(0, "main", 3590)
        await tune(3, "main", 3590)
        await sample(3600)
        self.assertEqual(self.station_samples(), [(HOUR, 2, 1, 3, 4), (HOUR + 3600, 1, 2, 2, 2)])
        channels = self.store.db.execute(
            "SELECT channel, hour_start, samples, low, high, total "
            "FROM listener_channel_samples ORDER BY channel, hour_start")
        self.assertEqual([tuple(row) for row in channels], [
            ("cinema", HOUR, 2, 0, 0, 0), ("cinema", HOUR + 3600, 1, 0, 0, 0),
            ("late", HOUR, 1, 1, 1, 1),
            ("main", HOUR, 2, 1, 2, 3), ("main", HOUR + 3600, 1, 2, 2, 2),
        ])

    async def test_a_silent_tab_is_out_of_the_sample(self):
        audience = self.open_audience()
        self.assertEqual(await audience.sample(), PERIOD)
        self.assertEqual(await audience.report(body()), "recorded")
        self.now += 3 * PERIOD + 1
        self.assertEqual(await audience.sample(), PERIOD)
        self.assertEqual(self.station_samples(), [(HOUR, 1, 0, 0, 0)])

    async def test_sampling_waits_three_periods_each_time_counting_is_enabled(self):
        self.configure(tabs=None)
        audience = self.open_audience()
        period = 90
        ready = 3 * period

        async def sample(offset, wait):
            self.now = float(HOUR + offset)
            self.assertEqual(await audience.sample(), wait)

        await sample(0, LISTENER_REPORT_SECONDS_MIN)
        self.configure(period=period)
        await sample(0, period)
        await sample(ready - 1, period)
        self.assertEqual(self.station_samples(), [])
        await sample(ready, period)
        self.assertEqual(await audience.report(body()), "recorded")
        self.configure(tabs=None)
        await sample(ready + period, LISTENER_REPORT_SECONDS_MIN)
        self.configure(period=period)
        again = ready + 2 * period
        await sample(again, period)
        self.assertEqual((await audience.observe())["listeners"], 0)
        await sample(again + ready - 1, period)
        self.assertEqual(self.station_samples(), [(HOUR, 1, 0, 0, 0)])
        await sample(again + ready, period)
        self.assertEqual(self.station_samples(), [(HOUR, 2, 0, 0, 0)])

    async def test_recovery_cannot_commit_a_false_zero_or_a_partial_return(self):
        audience = self.open_audience()
        self.assertEqual(await audience.sample(), PERIOD)
        self.now += 3 * PERIOD
        for tab in TABS[:2]:
            self.assertEqual(await audience.report(body(receiver=tab)), "recorded")
        self.assertEqual(await audience.sample(), PERIOD)
        before = [(HOUR, 1, 2, 2, 2)]
        self.assertEqual(self.station_samples(), before)

        self.station_path.unlink()
        self.now += PERIOD
        with self.assertRaises(OSError):
            await audience.report(body())
        self.now += 3 * PERIOD + 1
        self.configure()
        self.assertEqual(await audience.sample(), PERIOD)
        self.assertEqual(self.station_samples(), before)
        self.assertEqual(await audience.report(body()), "recorded")
        self.now += 3 * PERIOD - 1
        self.assertEqual(await audience.sample(), PERIOD)
        self.assertEqual(self.station_samples(), before)
        self.now += 1
        for tab in TABS[:2]:
            self.assertEqual(await audience.report(body(receiver=tab)), "recorded")
        self.assertEqual(await audience.sample(), PERIOD)
        self.assertEqual(self.station_samples(), [(HOUR, 2, 2, 2, 4)])
        self.assertEqual(self.store.db.execute(
            "SELECT samples, low, high, total FROM listener_channel_samples WHERE channel='main'"
        ).fetchone()[:], (2, 2, 2, 4))

    async def test_short_sample_interruption_keeps_tabs_and_already_open_listening_time(self):
        audience = self.open_audience()
        await audience.sample()
        self.now += 3 * PERIOD
        self.assertEqual(await audience.report(body()), "recorded")
        self.station_path.write_text("[broken")
        with self.assertRaises(OSError):
            await audience.sample()
        self.configure()
        self.now += 15
        self.assertEqual((await audience.observe())["listeners"], 1)
        self.assertEqual(await audience.report(body(listening=False)), "recorded")
        self.assertEqual(self.store.db.execute("SELECT SUM(seconds) FROM listener_hours").fetchone()[0], 15)
        self.assertEqual(await audience.sample(), PERIOD)
        self.assertEqual(self.station_samples(), [])
        self.now += 3 * PERIOD
        self.assertEqual(await audience.sample(), PERIOD)
        self.assertEqual(self.station_samples(), [(HOUR, 1, 0, 0, 0)])

    async def test_an_unavailable_read_does_not_interrupt_sampling(self):
        audience = self.open_audience()
        await audience.sample()
        self.now += 3 * PERIOD
        self.assertEqual(await audience.report(body()), "recorded")
        self.station_path.unlink()
        with self.assertRaises(OSError):
            await audience.observe()
        self.configure()
        self.assertEqual(await audience.sample(), PERIOD)
        self.assertEqual(self.station_samples(), [(HOUR, 1, 1, 1, 1)])

    async def test_restart_keeps_saved_hours_but_neither_current_tabs_nor_sampler_readiness(self):
        first = self.open_audience()
        self.assertEqual(await first.sample(), PERIOD)
        self.now += 3 * PERIOD
        self.assertEqual(await first.report(body()), "recorded")
        self.assertEqual(await first.sample(), PERIOD)
        self.assertEqual(self.station_samples(), [(HOUR, 1, 1, 1, 1)])
        await first.close()

        second = self.open_audience()
        self.now += 1
        self.assertEqual((await second.observe())["listeners"], 0)
        self.assertEqual(await second.sample(), PERIOD)
        self.assertEqual(self.station_samples(), [(HOUR, 1, 1, 1, 1)])
        self.now += 3 * PERIOD
        self.assertEqual(await second.sample(), PERIOD)
        self.assertEqual(self.station_samples(), [(HOUR, 2, 0, 1, 1)])


class KeeperAndCardTests(ListenerStation):
    async def listeners(self, worker: RadioWorker, **args) -> dict:
        return await worker.call("lane_call", {"tool": "radio_listeners", "arguments": args,
                                               "caller": {"kind": "keeper", "name": "host-a"}})

    async def test_without_counting_the_tool_is_refused_and_the_card_has_no_hour(self):
        self.configure(tabs=None)
        worker = self.make_worker()
        reply = await self.listeners(worker)
        self.assertTrue(reply["isError"])
        self.assertEqual(reply["structuredContent"]["code"], "listener_counts_off")
        self.assertNotIn("listeners_last_hour_low", await self.reading(worker))

    async def test_an_empty_hour_and_invalid_arguments_are_distinct(self):
        worker = self.make_worker()
        with self.assertRaises(Refusal) as refused:
            await worker.air.audience.hours("outsider", {})
        self.assertEqual(refused.exception.code, "unauthorized_participant")
        denied = await worker.call("lane_call", {"tool": "radio_listeners", "arguments": {},
                                                 "caller": {"kind": "keeper", "name": "outsider"}})
        self.assertTrue(denied["isError"], denied)
        self.assertEqual(denied["structuredContent"]["code"], "unauthorized_participant")
        for arguments in ({}, {"hours": 1}, {"hours": 168}):
            with self.subTest(arguments=arguments):
                reply = await self.listeners(worker, **arguments)
                self.assertFalse(reply["isError"], reply)
                self.assertEqual(reply["structuredContent"]["hours"], [])
        for arguments, code in (
            *(({"hours": hours}, "invalid_input") for hours in (0, 169, -1, True, 2.0, "2", None)),
            ({"channel": ""}, "invalid_input"), ({"channel": None}, "invalid_input"),
            ({"channel": "nowhere"}, "refused"), ({"unknown": 1}, "invalid_fields"),
        ):
            with self.subTest(arguments=arguments):
                reply = await self.listeners(worker, **arguments)
                self.assertTrue(reply["isError"], reply)
                self.assertEqual(reply["structuredContent"]["code"], code)

    async def test_the_same_utc_hours_survive_a_repeated_local_hour_and_a_zone_change(self):
        self.configure(document=SAMPLE_STATION_TOML.replace("Asia/Seoul", "America/New_York"))
        repeated = datetime(2026, 11, 1, 6, tzinfo=UTC).timestamp()
        self.now = repeated - 3 * PERIOD - 30
        worker = self.make_worker()
        audience = worker.air.audience
        await audience.sample()
        self.now = repeated - 30
        self.assertEqual(await audience.report(body(channel="cinema")), "recorded")
        await audience.sample()
        self.now = repeated
        self.assertEqual(await audience.report(body(receiver=TABS[1])), "recorded")
        await audience.sample()
        first, second = (await self.listeners(worker, hours=2))["structuredContent"]["hours"]
        self.assertEqual((first["hour"], first["complete"], first["station"]["low"]),
                         ("2026-11-01T01:00-04:00", True, 1))
        self.assertEqual((second["hour"], second["complete"], second["station"]["low"]),
                         ("2026-11-01T01:00-05:00", False, 2))
        self.assertEqual((await self.reading(worker))["listeners_last_hour_low"], 1)
        self.configure(document=SAMPLE_STATION_TOML.replace("Asia/Seoul", "Asia/Kathmandu"))
        local = (await self.listeners(worker, hours=2))["structuredContent"]["hours"]
        self.assertEqual(local, [{**first, "hour": "2026-11-01T10:45+05:45"},
                                 {**second, "hour": "2026-11-01T11:45+05:45"}])

    async def test_a_keeper_reads_each_hour_and_the_card_shows_the_last_full_hour(self):
        self.now = float(HOUR + 3000 - 3 * PERIOD)
        worker = self.make_worker()
        audience = worker.air.audience
        self.assertNotIn("listeners_last_hour_low", await self.reading(worker))
        channels = [ch.id for ch in worker.config.station.channels if ch.enabled]

        def label(hour):
            return datetime.fromtimestamp(hour, worker.config.station.tz()).isoformat(timespec="minutes")

        async def report(key, *, listening=True):
            value = body(receiver=key, channel=channels[0], listening=listening)
            self.assertEqual(await audience.report(value), "recorded")

        await audience.sample()
        self.now = float(HOUR + 3000)
        for key in TABS[:3]:
            await report(key)
        await audience.sample()
        self.now = float(HOUR + 3100)
        await report(TABS[2], listening=False)
        await audience.sample()
        self.now = float(HOUR + 3650)
        await report(TABS[0])
        await report(TABS[1], listening=False)
        await audience.sample()
        self.now = float(HOUR + 4150)
        await report(TABS[0])
        self.now += 50
        fields = await self.reading(worker)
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
            {"hour": label(HOUR), "complete": True, "station": first,
             "channels": {channels[0]: first, **{c: {"low": 0, "high": 0, "average": 0.0, "samples": 2}
                                                 for c in channels[1:]}}},
            {"hour": label(HOUR + 3600), "complete": False, "station": second,
             "channels": {channels[0]: second, **{c: {"low": 0, "high": 0, "average": 0.0, "samples": 1}
                                                  for c in channels[1:]}}},
        ])
        only = (await self.listeners(worker, hours=1, channel=channels[0]))["structuredContent"]["hours"]
        self.assertEqual(only, [{"hour": label(HOUR + 3600), "complete": False, "station": second,
                                 "channels": {channels[0]: second}}])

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
