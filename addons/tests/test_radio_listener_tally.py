"""Operator-only listener counts: tab reports, hourly totals and the dashboard reading."""

from __future__ import annotations

import os
from pathlib import Path
import shutil
import subprocess
import sys
import tempfile
import unittest

sys.path.insert(0, str(Path(__file__).resolve().parent))
from test_radio_web import SAMPLE_STATION_TOML, TestClient, TestServer, radio_web, unused_port
from air import AirEngine
from listener_tally import (
    PERIODS_BEFORE_GONE, Admission, Listening, ListenerReport, ReceiverSource, hour_spans, parse_report,
    reports_per_address_minute,
)
from models import ListenerLimits, LiveConfig, StationConfig, TrackSource
from search import TrackSearcher
from store import RadioStore
from voice import VoiceSynthesizer
from worker import RadioWorker

PERIOD = 60
LIMITS = ListenerLimits(period=PERIOD, tabs=8)
TAB_A = "A" * 22
TAB_B = "B" * 22
TAB_C = "C" * 22
TAB_D = "D" * 22
HOUR = 1_800_000_000 - 1_800_000_000 % 3600
APP_JS = Path(__file__).resolve().parents[1] / "radio" / "site" / "app.js"
NODE = shutil.which("node")
# Four tabs whose counts all differ: listening 4, hidden 3, Apple Music 1, station 2.
MIXED = (
    (TAB_A, {"hidden": True, "apple": True, "source": "apple_music"}),
    (TAB_B, {"hidden": True, "source": "station"}),
    (TAB_C, {"hidden": True}),
    (TAB_D, {"channel": "cinema", "source": "station"}),
)


def heard(*, channel="main", hidden=False, apple=False, source=ReceiverSource.YOUTUBE) -> Listening:
    return Listening(channel=channel, hidden=hidden, apple=apple, source=source)


def body(**changes) -> dict:
    report = {"receiver": TAB_A, "channel": "main", "listening": True, "hidden": False,
              "apple": False, "source": "youtube"}
    report.update(changes)
    return report


def station(settings: dict) -> StationConfig:
    return StationConfig._parse_station_doc({"station": settings})


class SettingTests(unittest.TestCase):
    def test_counting_is_off_unless_the_station_sets_both_keys(self):
        self.assertIsNone(station({}).listener_counts)
        both = station({"listener_report_seconds": PERIOD, "listener_tab_limit": 8})
        self.assertEqual(both.listener_counts, LIMITS)
        for one in ({"listener_report_seconds": PERIOD}, {"listener_tab_limit": 8}):
            with self.subTest(one=one), self.assertRaisesRegex(ValueError, "go together"):
                station(one)

    def test_each_key_must_be_an_integer_in_range(self):
        for key, value in (("listener_report_seconds", 59), ("listener_report_seconds", 601),
                           ("listener_report_seconds", True), ("listener_report_seconds", "60"),
                           ("listener_tab_limit", 0), ("listener_tab_limit", 10001), ("listener_tab_limit", 8.0)):
            settings = {"listener_report_seconds": PERIOD, "listener_tab_limit": 8, key: value}
            with self.subTest(key=key, value=value), self.assertRaisesRegex(ValueError, key):
                station(settings)


class ReportTests(unittest.TestCase):
    def test_every_catalog_source_is_a_receiver_source(self):
        self.assertLessEqual({s.value for s in TrackSource}, {s.value for s in ReceiverSource})

    def test_a_report_names_every_field_and_nothing_else(self):
        report = parse_report(body(hidden=True, apple=True, source="station"), lambda raw: raw)
        self.assertEqual(report, ListenerReport(TAB_A, heard(hidden=True, apple=True,
                                                             source=ReceiverSource.STATION)))
        bad = [
            {k: v for k, v in body().items() if k != "apple"},
            body(extra=1),
            body(receiver="short"),
            body(receiver="A" * 21 + "="),
            body(hidden=1),
            body(listening="yes"),
            body(source="radio"),
            body(channel=7),
            body(channel=""),
        ]
        for report in bad:
            with self.subTest(report=report), self.assertRaises(ValueError):
                parse_report(report, lambda raw: raw)

    def test_the_channel_check_decides_a_listening_channel_but_not_a_stop(self):
        def disabled(raw: str) -> str:
            raise ValueError(f"Channel '{raw}' is currently disabled")

        with self.assertRaisesRegex(ValueError, "disabled"):
            parse_report(body(), disabled)
        self.assertEqual(parse_report(body(listening=False), disabled), ListenerReport(TAB_A, None))
        self.assertEqual(parse_report(body(channel="Main"), str.lower).state.channel, "main")


class TallyTests(unittest.TestCase):
    def setUp(self):
        tmp = tempfile.TemporaryDirectory()
        self.addCleanup(tmp.cleanup)
        self.store = RadioStore(Path(tmp.name) / "state")
        self.addCleanup(self.store.close)
        self.tally = self.store.listeners

    def report(self, key: str, state: Listening | None, at: float, limits: ListenerLimits = LIMITS) -> Admission:
        return self.tally.report(ListenerReport(key, state), now=at, limits=limits)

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

    def test_a_stretch_across_the_hour_is_split_at_the_hour(self):
        self.report(TAB_A, heard(), HOUR + 3590)
        self.report(TAB_A, heard(), HOUR + 3650)
        self.assertEqual(self.hours(), [
            ("main", HOUR, 0, 0, "youtube", 10.0),
            ("main", HOUR + 3600, 0, 0, "youtube", 50.0),
        ])
        self.assertEqual(list(hour_spans(HOUR + 10, HOUR + 10)), [])
        self.assertEqual(list(hour_spans(HOUR - 5, HOUR + 7205)),
                         [(HOUR - 3600, 5), (HOUR, 3600), (HOUR + 3600, 3600), (HOUR + 7200, 5)])

    def test_a_channel_change_keeps_the_earlier_stretch_on_its_channel(self):
        self.report(TAB_A, heard(), HOUR)
        self.report(TAB_A, heard(channel="cinema"), HOUR + 30)
        self.report(TAB_A, heard(channel="cinema"), HOUR + 90)
        self.assertEqual(self.hours(), [
            ("cinema", HOUR, 0, 0, "youtube", 60.0),
            ("main", HOUR, 0, 0, "youtube", 30.0),
        ])
        self.assertEqual(self.peaks(), [("cinema", HOUR, 1), ("main", HOUR, 1)])

    def test_a_silent_tab_leaves_the_count_and_adds_no_guessed_time(self):
        self.report(TAB_A, heard(), HOUR)
        gone = HOUR + PERIOD * PERIODS_BEFORE_GONE + 1
        self.assertEqual(self.tally.counts(now=gone - 2, period=PERIOD).listening, 1)
        self.assertEqual(self.tally.counts(now=gone, period=PERIOD).listening, 0)
        self.report(TAB_A, heard(), gone + 5)
        self.assertEqual(self.hours(), [])

    def test_counts_and_hourly_peak_follow_the_tabs_listening_now(self):
        for key, changes in MIXED:
            self.tally.report(parse_report(body(receiver=key, **changes), str), now=HOUR, limits=LIMITS)
        counts = self.tally.counts(now=HOUR + 10, period=PERIOD)
        self.assertEqual((counts.listening, counts.hidden, counts.apple, counts.station), (4, 3, 1, 2))
        self.report(TAB_B, None, HOUR + 20)
        self.report(TAB_A, heard(), HOUR + 30)
        self.report(TAB_A, heard(), HOUR + 3600)
        self.assertEqual(self.peaks(), [("cinema", HOUR, 1), ("main", HOUR, 3), ("main", HOUR + 3600, 1)])

    def test_a_new_tab_beyond_the_limit_changes_nothing(self):
        two = ListenerLimits(period=PERIOD, tabs=2)
        self.assertIs(self.report(TAB_A, heard(), HOUR, two), Admission.COUNTED)
        self.assertIs(self.report(TAB_B, heard(), HOUR, two), Admission.COUNTED)
        self.assertIs(self.report(TAB_C, heard(), HOUR + 1, two), Admission.FULL)
        self.assertEqual(self.tally.counts(now=HOUR + 1, period=PERIOD).listening, 2)
        # A counted tab keeps reporting, and a stop frees its place.
        self.assertIs(self.report(TAB_A, heard(), HOUR + 60, two), Admission.COUNTED)
        self.assertIs(self.report(TAB_B, None, HOUR + 60, two), Admission.COUNTED)
        self.assertIs(self.report(TAB_C, heard(), HOUR + 61, two), Admission.COUNTED)
        self.assertEqual(self.peaks(), [("main", HOUR, 2)])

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

    async def serve(self, *, tabs: int | None):
        cfg = self.data_dir / "station.toml"
        setting = f"listener_report_seconds = {PERIOD}\nlistener_tab_limit = {tabs}\n" if tabs is not None else ""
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

    async def test_without_the_keys_nothing_is_counted_or_shown(self):
        client, worker = await self.serve(tabs=None)
        station = await (await client.get("/station")).json()
        self.assertIsNone(station["capabilities"]["listener_report_seconds"])
        self.assertEqual((await self.post(client, body())).status, 404)
        self.assertNotIn("listeners", self.reading(worker))

    async def test_reports_reach_the_operator_reading_and_hourly_totals(self):
        client, worker = await self.serve(tabs=8)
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

    async def test_a_full_count_and_a_busy_address_are_refused(self):
        client, worker = await self.serve(tabs=1)
        self.assertEqual((await self.post(client, body())).status, 204)
        full = await self.post(client, body(receiver=TAB_B))
        self.assertEqual(full.status, 503)
        self.assertEqual(self.reading(worker)["listeners"], 1)
        per_minute = reports_per_address_minute(ListenerLimits(period=PERIOD, tabs=1))
        statuses = [(await self.post(client, body())).status for _ in range(per_minute)]
        self.assertEqual(statuses[-1], 429)

    async def test_a_report_from_another_origin_or_with_bad_fields_is_refused(self):
        client, worker = await self.serve(tabs=8)
        self.assertEqual((await self.post(client, body(), origin="https://elsewhere.example")).status, 403)
        self.assertEqual((await self.post(client, body(source="radio"))).status, 400)
        self.assertEqual((await self.post(client, body(channel="nowhere"))).status, 400)
        self.assertEqual(self.reading(worker)["listeners"], 0)


# Runs the receiver page script with a stand-in player and records its reports.
RECEIVER_HARNESS = r"""
const fs = require("fs");
const vm = require("vm");
const assert = require("assert");

async function boot(startTuned) {
  const els = new Map();
  const makeEl = (id) => {
    const el = {
      id, hidden: false, disabled: false, value: "", textContent: "", className: "", href: "", type: "",
      dataset: {}, style: {}, children: [], listeners: {},
      classList: { toggle() {}, add() {}, remove() {} },
      addEventListener(ev, fn) { (this.listeners[ev] ||= []).push(fn); },
      appendChild(c) { this.children.push(c); return c; },
      setAttribute() {}, removeAttribute() {}, getAttribute() { return null; }, focus() {},
    };
    if (id) els.set(id, el);
    return el;
  };
  const posts = [];
  const doc = {};
  const win = {};
  const state = { tuned: startTuned, stopped: false, timer: null };
  const station = {
    station: { name: "Test FM", motto: "" }, selected_channel: "main",
    capabilities: { listener_report_seconds: 60 },
    channels: [
      { id: "main", name: "Main", frequency: "FM 91.9", state: "live" },
      { id: "cinema", name: "Cinema", frequency: "FM 98.5", state: "live" },
    ],
    schedule: [],
  };
  const ctx = {
    window: null,
    document: {
      title: "", visibilityState: "visible",
      getElementById: (id) => els.get(id) || makeEl(id),
      querySelectorAll: () => [], createElement: () => makeEl(""),
      addEventListener(ev, fn) { (doc[ev] ||= []).push(fn); },
    },
    location: { search: "", href: "http://127.0.0.1:19425/" },
    history: { replaceState() {} },
    URL, URLSearchParams, AbortController, Date, Math, Number, String, Array, Set, Map, JSON, Promise, Error,
    Uint8Array, encodeURIComponent, setTimeout, clearTimeout,
    btoa: (s) => Buffer.from(s, "binary").toString("base64"),
    crypto: { getRandomValues(a) { for (let i = 0; i < a.length; i++) a[i] = 250 - i; return a; } },
    setInterval: (fn, ms) => { if (ms === 60000) state.timer = fn; return 1; },
    clearInterval() {},
    addEventListener(ev, fn) { (win[ev] ||= []).push(fn); },
    RadioPlayer: {
      // Like the real player, stop keeps the tab tuned and clears the source.
      sync() {}, stop() { state.stopped = true; }, isTuned: () => state.tuned,
      toggleTune() { state.tuned = !state.tuned; state.stopped = false; return state.tuned; },
      listeningState: () => ({
        listening: state.tuned, source: state.tuned && !state.stopped ? "youtube" : "idle", apple: false,
      }),
    },
    fetch: (path, options) => {
      if (path === "/listening") {
        posts.push({ ...JSON.parse(options.body), keepalive: options.keepalive });
        return Promise.resolve({ ok: true, status: 204 });
      }
      if (path.startsWith("/station")) return Promise.resolve({ ok: true, status: 200, json: async () => station });
      if (path.startsWith("/playlist")) {
        return Promise.resolve({ ok: true, status: 200, json: async () => ({ items: [], next_before: null }) });
      }
      return Promise.resolve({ ok: true, status: 200,
        json: async () => ({ channel: { id: "main" }, state: "live", up_next: [], reactions: {} }) });
    },
  };
  ctx.window = ctx;
  vm.runInNewContext(fs.readFileSync(process.argv[1], "utf8"), ctx);
  await new Promise((r) => setTimeout(r, 25));
  return { els, posts, doc, win, state, ctx };
}

const brief = (p) => [p.channel, p.listening, p.hidden].join(":");

async function main() {
  // A tab restored to listening reports as soon as the period is known.
  const restored = await boot(true);
  assert.deepStrictEqual(restored.posts.map(brief), ["main:true:false"]);

  const page = await boot(false);
  const { els, posts, doc, win, state, ctx } = page;
  assert.ok(state.timer, "the period starts a timer");
  state.timer();
  assert.strictEqual(posts.length, 0, "a tab that is not listening sends nothing");

  els.get("tune").listeners.click.forEach((fn) => fn());
  state.timer();
  ctx.document.visibilityState = "hidden";
  doc.visibilitychange.forEach((fn) => fn());
  const cinema = els.get("channels").children.find((b) => b.children[1]?.textContent === "FM 98.5");
  cinema.listeners.click.forEach((fn) => fn());
  els.get("tune").listeners.click.forEach((fn) => fn());
  state.timer();
  assert.deepStrictEqual(posts.map(brief),
    ["main:true:false", "main:true:false", "main:true:true", "cinema:true:true", "cinema:false:true"]);
  assert.strictEqual(posts[3].source, "idle", "a switch reports after the old channel's player stops");

  els.get("tune").listeners.click.forEach((fn) => fn());
  win.pagehide.forEach((fn) => fn({ persisted: true }));
  assert.deepStrictEqual(posts.slice(-2).map(brief), ["cinema:true:true", "cinema:false:true"]);
  assert.strictEqual(posts.at(-1).keepalive, true);
  win.pageshow.forEach((fn) => fn({ persisted: true }));
  assert.strictEqual(brief(posts.at(-1)), "cinema:true:true");

  assert.strictEqual(new Set(posts.map((p) => p.receiver)).size, 1, "one key per page load");
  assert.match(posts[0].receiver, /^[A-Za-z0-9_-]{22}$/);
  console.log("LISTENER_REPORTS_OK");
}

main().catch((e) => { console.error(e); process.exit(1); });
"""


@unittest.skipIf(NODE is None, "node is not installed")
class ReceiverPageTests(unittest.TestCase):
    def test_the_page_reports_on_each_listening_change(self):
        assert NODE is not None
        proc = subprocess.run([NODE, "-e", RECEIVER_HARNESS, str(APP_JS)],
                              capture_output=True, text=True, timeout=60)
        self.assertEqual(proc.returncode, 0, proc.stderr)
        self.assertIn("LISTENER_REPORTS_OK", proc.stdout)


if __name__ == "__main__":
    unittest.main()
