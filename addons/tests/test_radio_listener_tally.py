"""Operator-only listener counts: tab reports, hourly totals and the dashboard reading."""

from __future__ import annotations

import os
from pathlib import Path
import sys
import tempfile
import unittest

sys.path.insert(0, str(Path(__file__).resolve().parent))
from test_radio_web import SAMPLE_STATION_TOML, TestClient, TestServer, radio_web, unused_port
from air import AirEngine
from listener_tally import (
    REPORTS_MISSED_BEFORE_GONE, Listening, ListenerReport, ReceiverSource, hour_start, parse_report,
)
from models import LiveConfig, StationConfig, TrackSource
from search import TrackSearcher
from store import RadioStore
from voice import VoiceSynthesizer
from worker import RadioWorker

PERIOD = 60
TAB_A = "A" * 22
TAB_B = "B" * 22
TAB_C = "C" * 22
TAB_D = "D" * 22
# Four tabs whose counts all differ: listening 4, hidden 3, Apple Music 1, station 2.
MIXED = (
    (TAB_A, {"hidden": True, "apple": True, "source": "apple_music"}),
    (TAB_B, {"hidden": True, "source": "station"}),
    (TAB_C, {"hidden": True}),
    (TAB_D, {"channel": "cinema", "source": "station"}),
)
HOUR = 1_800_000_000 - 1_800_000_000 % 3600


def heard(*, channel="main", hidden=False, apple=False, source=ReceiverSource.YOUTUBE) -> Listening:
    return Listening(channel=channel, hidden=hidden, apple=apple, source=source)


def body(**changes) -> dict:
    report = {"receiver": TAB_A, "channel": "main", "listening": True, "hidden": False,
              "apple": False, "source": "youtube"}
    report.update(changes)
    return report


class SettingTests(unittest.TestCase):
    def test_report_period_is_off_unless_the_station_sets_it(self):
        self.assertIsNone(StationConfig._parse_station_doc({"station": {}}).listener_report_seconds)
        parsed = StationConfig._parse_station_doc({"station": {"listener_report_seconds": PERIOD}})
        self.assertEqual(parsed.listener_report_seconds, PERIOD)

    def test_report_period_must_be_an_integer_in_range(self):
        for value in (True, 9, 601, 60.0, "60"):
            with self.subTest(value=value), self.assertRaisesRegex(ValueError, "listener_report_seconds"):
                StationConfig._parse_station_doc({"station": {"listener_report_seconds": value}})


class ReportTests(unittest.TestCase):
    def test_every_catalog_source_is_a_receiver_source(self):
        self.assertLessEqual({s.value for s in TrackSource}, {s.value for s in ReceiverSource})

    def test_a_report_names_every_field_and_nothing_else(self):
        report = parse_report(body(hidden=True, apple=True, source="station"), lambda raw: raw)
        self.assertEqual(report, ListenerReport(TAB_A, heard(hidden=True, apple=True,
                                                             source=ReceiverSource.STATION)))
        self.assertIsNone(parse_report(body(listening=False), lambda raw: raw).state)
        bad = [
            {k: v for k, v in body().items() if k != "apple"},
            body(extra=1),
            body(receiver="short"),
            body(receiver="A" * 21 + "="),
            body(hidden=1),
            body(listening="yes"),
            body(source="radio"),
            body(channel=7),
        ]
        for report in bad:
            with self.subTest(report=report), self.assertRaises(ValueError):
                parse_report(report, lambda raw: raw)

    def test_the_channel_check_decides_the_channel(self):
        def disabled(raw: str) -> str:
            raise ValueError(f"Channel '{raw}' is currently disabled")

        with self.assertRaisesRegex(ValueError, "disabled"):
            parse_report(body(), disabled)
        self.assertEqual(parse_report(body(channel="Main"), str.lower).state.channel, "main")


class TallyTests(unittest.TestCase):
    def setUp(self):
        tmp = tempfile.TemporaryDirectory()
        self.addCleanup(tmp.cleanup)
        self.store = RadioStore(Path(tmp.name) / "state")
        self.addCleanup(self.store.close)
        self.tally = self.store.listeners

    def report(self, key: str, state: Listening | None, at: float) -> None:
        self.tally.report(ListenerReport(key, state), now=at, period=PERIOD)

    def hours(self) -> list[tuple]:
        return [tuple(row) for row in self.store.db.execute(
            "SELECT channel, hour_start, hidden, apple, source, seconds FROM listener_hours "
            "ORDER BY channel, hour_start, hidden, apple, source")]

    def peaks(self) -> list[tuple]:
        return [tuple(row) for row in self.store.db.execute(
            "SELECT channel, hour_start, listening FROM listener_peaks ORDER BY channel, hour_start")]

    def test_time_goes_to_the_state_the_previous_report_carried(self):
        self.report(TAB_A, heard(), HOUR + 10)
        self.report(TAB_A, heard(hidden=True, source=ReceiverSource.STATION), HOUR + 70)
        self.report(TAB_A, heard(hidden=True, source=ReceiverSource.STATION), HOUR + 130)
        self.report(TAB_A, None, HOUR + 150)
        self.assertEqual(self.hours(), [
            ("main", HOUR, 0, 0, "youtube", 60.0),
            ("main", HOUR, 1, 0, "station", 80.0),
        ])
        self.assertEqual(self.tally.counts(now=HOUR + 150, period=PERIOD).listening, 0)

    def test_a_channel_change_keeps_the_earlier_stretch_on_its_channel(self):
        self.report(TAB_A, heard(), HOUR)
        self.report(TAB_A, heard(channel="cinema"), HOUR + 30)
        self.report(TAB_A, heard(channel="cinema"), HOUR + 90)
        self.assertEqual(self.hours(), [
            ("cinema", HOUR, 0, 0, "youtube", 60.0),
            ("main", HOUR, 0, 0, "youtube", 30.0),
        ])

    def test_a_silent_tab_leaves_the_count_and_adds_no_guessed_time(self):
        self.report(TAB_A, heard(), HOUR)
        gone = HOUR + PERIOD * REPORTS_MISSED_BEFORE_GONE + 1
        self.assertEqual(self.tally.counts(now=gone - 2, period=PERIOD).listening, 1)
        self.assertEqual(self.tally.counts(now=gone, period=PERIOD).listening, 0)
        self.report(TAB_A, heard(), gone + 5)
        self.assertEqual(self.hours(), [])

    def test_counts_and_hourly_peak_follow_the_tabs_listening_now(self):
        for key, changes in MIXED:
            self.tally.report(parse_report(body(receiver=key, **changes), str), now=HOUR, period=PERIOD)
        counts = self.tally.counts(now=HOUR + 10, period=PERIOD)
        self.assertEqual((counts.listening, counts.hidden, counts.apple, counts.station), (4, 3, 1, 2))
        self.report(TAB_B, None, HOUR + 20)
        self.report(TAB_A, heard(), HOUR + 3600)
        self.assertEqual(self.peaks(), [("cinema", HOUR, 1), ("main", HOUR, 3), ("main", HOUR + 3600, 1)])
        self.assertEqual(hour_start(HOUR + 3599.5), HOUR)

    def test_a_clock_that_moved_back_adds_nothing(self):
        self.report(TAB_A, heard(), HOUR + 100)
        self.report(TAB_A, heard(), HOUR + 40)
        self.assertEqual(self.hours(), [])


@unittest.skipIf(TestClient is None, "aiohttp is not installed")
class ReceiverRouteTests(unittest.IsolatedAsyncioTestCase):
    async def asyncSetUp(self):
        tmp = tempfile.TemporaryDirectory()
        self.addCleanup(tmp.cleanup)
        self.root = Path(tmp.name)
        self.data_dir = self.root / "data"
        self.data_dir.mkdir(mode=0o700)
        self.now = float(HOUR)
        self.store = RadioStore(self.root / "state")
        self.addCleanup(self.store.close)

    async def serve(self, *, period: int | None):
        cfg = self.data_dir / "station.toml"
        setting = f"listener_report_seconds = {period}\n" if period is not None else ""
        cfg.write_text(SAMPLE_STATION_TOML.replace("[station]\n", "[station]\n" + setting, 1), encoding="utf-8")
        os.chmod(cfg, 0o600)
        config = LiveConfig(self.data_dir, dynamic_provider=self.store.list_dynamic_channels)
        air = AirEngine(self.store, config, VoiceSynthesizer(self.store.audio_dir), clock=lambda: self.now)
        self.addAsyncCleanup(air.shutdown)
        port = unused_port()
        self.origin = f"http://127.0.0.1:{port}"
        search = TrackSearcher(self.store, allow_youtube=False)
        app = radio_web.build_app(self.store, config, search, air, allowed_origin=self.origin, local_only=True)
        server = TestServer(app, port=port)
        await server.start_server(auto_decompress=False)
        client = TestClient(server)
        self.addAsyncCleanup(client.close)
        worker = RadioWorker(self.store, config, search, air)
        return client, worker

    def reading(self, worker: RadioWorker) -> dict:
        return worker.snapshot({"binding": {}, "sources": []})["rows"][0]["fields"]

    async def post(self, client, report: dict, origin: str | None = None):
        return await client.post("/listening", headers={"Origin": origin or self.origin}, json=report)

    async def test_without_a_period_nothing_is_counted_or_shown(self):
        client, worker = await self.serve(period=None)
        station = await (await client.get("/station")).json()
        self.assertIsNone(station["capabilities"]["listener_report_seconds"])
        self.assertEqual((await self.post(client, body())).status, 404)
        self.assertNotIn("listeners", self.reading(worker))

    async def test_reports_reach_the_operator_reading_and_hourly_totals(self):
        client, worker = await self.serve(period=PERIOD)
        station = await (await client.get("/station")).json()
        self.assertEqual(station["capabilities"]["listener_report_seconds"], PERIOD)
        for key, changes in MIXED:
            self.assertEqual((await self.post(client, body(receiver=key, **changes))).status, 204)
        fields = self.reading(worker)
        self.assertEqual((fields["listeners"], fields["listeners_hidden"], fields["listeners_apple"],
                          fields["listeners_station"]), (4, 3, 1, 2))
        self.now += 45
        self.assertEqual((await self.post(client, body(listening=False))).status, 204)
        self.assertEqual(self.reading(worker)["listeners"], 3)
        totals = self.store.db.execute(
            "SELECT channel, source, apple, seconds FROM listener_hours").fetchall()
        self.assertEqual([tuple(row) for row in totals], [("main", "apple_music", 1, 45.0)])

    async def test_a_report_from_another_origin_or_with_bad_fields_is_refused(self):
        client, worker = await self.serve(period=PERIOD)
        self.assertEqual((await self.post(client, body(), origin="https://elsewhere.example")).status, 403)
        self.assertEqual((await self.post(client, body(source="radio"))).status, 400)
        self.assertEqual((await self.post(client, body(channel="nowhere"))).status, 400)
        self.assertEqual(self.reading(worker)["listeners"], 0)


if __name__ == "__main__":
    unittest.main()
