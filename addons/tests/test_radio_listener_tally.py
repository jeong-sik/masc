"""Operator-only listener counts: tab reports, hourly totals and the dashboard reading."""

from __future__ import annotations

from pathlib import Path
import shutil
import subprocess
import sys
import tempfile
import unittest
from unittest.mock import patch

sys.path.insert(0, str(Path(__file__).resolve().parent))
from test_radio_web import SAMPLE_STATION_TOML, TestClient, TestServer, radio_web, unused_port
from test_radio_station_in_ocaml import document
from air import AirEngine
from models import ListenerLimits, LiveConfig, StationConfig, TrackSource
from patchbay_signal import Audience
from search import TrackSearcher
from stdio_decider import exchange_line
from store import RadioStore
from voice import VoiceSynthesizer
from worker import RadioWorker

PERIOD = 60
LIMITS = ListenerLimits(period=PERIOD, tabs=8)
TABS = tuple(letter * 22 for letter in "ABCD")
TAB_A, TAB_B, TAB_C, TAB_D = TABS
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


def body(**changes) -> dict:
    report = {"receiver": TAB_A, "channel": "main", "listening": True, "hidden": False,
              "apple": False, "source": "youtube"}
    report.update(changes)
    return report


def station(settings: dict) -> StationConfig:
    return StationConfig.from_toml(document({"station": settings}).encode())


class SettingTests(unittest.TestCase):
    def test_counting_is_off_unless_the_station_sets_both_keys(self):
        self.assertIsNone(station({}).listener_counts)
        both = station({"listener_report_seconds": PERIOD, "listener_tab_limit": 8})
        self.assertEqual(both.listener_counts, LIMITS)
        for one in ({"listener_report_seconds": PERIOD}, {"listener_tab_limit": 8}):
            with self.subTest(one=one), self.assertRaises(ValueError):
                station(one)

    def test_each_key_must_be_an_integer_in_range(self):
        for key, value in (("listener_report_seconds", 59), ("listener_report_seconds", 601),
                           ("listener_report_seconds", True), ("listener_report_seconds", "60"),
                           ("listener_tab_limit", 0), ("listener_tab_limit", 10001), ("listener_tab_limit", 8.0)):
            settings = {"listener_report_seconds": PERIOD, "listener_tab_limit": 8, key: value}
            with self.subTest(key=key, value=value), self.assertRaises(ValueError):
                station(settings)


class ListenerStation(unittest.IsolatedAsyncioTestCase):
    def setUp(self):
        tmp = tempfile.TemporaryDirectory()
        self.addCleanup(tmp.cleanup)
        self.root = Path(tmp.name).resolve()
        self.data_dir = self.root / "data"
        self.data_dir.mkdir(mode=0o700)
        self.station_path = self.data_dir / "station.toml"
        self.now = float(HOUR)
        self.store = RadioStore(self.root / "state")
        self.addCleanup(self.store.close)
        self.configure()

    def configure(self, *, tabs: int | None = LIMITS.tabs, period: int = PERIOD, document: str = SAMPLE_STATION_TOML):
        limits = f"listener_report_seconds = {period}\nlistener_tab_limit = {tabs}\n" if tabs is not None else ""
        self.station_path.write_text(document.replace("[station]\n", "[station]\n" + limits, 1), encoding="utf-8")
        self.station_path.chmod(0o600)

    def open_audience(self):
        audience = Audience("masc-addon-worker", self.store.state_dir, LiveConfig(self.data_dir), lambda: self.now)
        self.addAsyncCleanup(audience.close)
        return audience

    def make_worker(self):
        config = LiveConfig(self.data_dir, dynamic_provider=self.store.list_dynamic_channels)
        air = AirEngine(self.store, config, VoiceSynthesizer(self.store.audio_dir), clock=lambda: self.now)
        self.addAsyncCleanup(air.shutdown)
        return RadioWorker(self.store, config, TrackSearcher(self.store, allow_youtube=False), air)

    async def reading(self, worker: RadioWorker) -> dict:
        snapshot = await worker.snapshot({"binding": {}, "sources": []})
        return snapshot["rows"][0]["fields"]


class TallyTests(ListenerStation):
    async def asyncSetUp(self):
        self.audience = self.open_audience()

    async def report(self, receiver: str, at: float, *, expected="recorded", **state) -> None:
        self.now = float(at)
        report = body(receiver=receiver, **state)
        self.assertEqual(await self.audience.report(report), expected, report)

    def hours(self) -> list[tuple]:
        return [tuple(row) for row in self.store.db.execute(
            "SELECT channel, hour_start, hidden, apple, source, seconds FROM listener_hours "
            "ORDER BY channel, hour_start, hidden, apple, source")]

    async def test_every_catalog_source_can_be_reported_by_a_receiver(self):
        for source in (*TrackSource, "idle", "voice", "station"):
            with self.subTest(source=source):
                await self.report(TAB_A, HOUR, source=source)
        self.assertEqual(self.hours(), [])

    async def test_a_report_names_every_field_and_nothing_else(self):
        accepted = body(hidden=True, apple=True, source="station")
        self.assertEqual(await self.audience.report(accepted), "recorded")
        before = await self.audience.observe()
        self.assertEqual((before["listeners"], before["listeners_hidden"], before["listeners_apple"],
                          before["listeners_station"]), (1, 1, 1, 1))
        self.now += 10
        for invalid in (
            *({k: v for k, v in accepted.items() if k != field} for field in accepted),
            body(extra=1), body(receiver="short"), body(receiver="A" * 21 + "="), body(receiver=None),
            body(hidden=1), body(apple=0), body(listening="yes"), body(source="radio"), body(source=1),
            body(channel=7), body(channel=""), body(channel="Main"), body(channel="missing"),
        ):
            with self.subTest(report=invalid):
                self.assertEqual(await self.audience.report(invalid), "invalid")
        self.assertEqual(await self.audience.observe(), before)
        self.assertEqual(self.hours(), [])

    async def test_a_channel_closed_since_the_last_report_still_accepts_a_stop(self):
        await self.report(TAB_A, HOUR, channel="cinema")
        self.configure(document=SAMPLE_STATION_TOML.replace('id = "cinema"', 'id = "cinema"\nenabled = false'))
        await self.report(TAB_A, HOUR + 10, channel="cinema", expected="invalid")
        await self.report(TAB_A, HOUR + 20, channel="cinema", listening=False)
        self.assertEqual((await self.audience.observe())["listeners"], 0)
        self.assertEqual(self.hours(), [("cinema", HOUR, 0, 0, "youtube", 20.0)])

    async def test_time_goes_to_the_state_the_previous_report_carried(self):
        await self.report(TAB_A, HOUR + 10)
        await self.report(TAB_A, HOUR + 70, hidden=True, source="station")
        await self.report(TAB_A, HOUR + 130, hidden=True, source="station")
        await self.report(TAB_A, HOUR + 150, listening=False)
        self.assertEqual(self.hours(), [
            ("main", HOUR, 0, 0, "youtube", 60.0),
            ("main", HOUR, 1, 0, "station", 80.0),
        ])
        self.assertEqual((await self.audience.observe())["listeners"], 0)

    async def test_stretches_split_at_each_hour_without_counting_a_repeated_instant(self):
        self.configure(period=600)
        await self.report(TAB_A, HOUR - 5)
        await self.report(TAB_A, HOUR - 5)
        self.assertEqual(self.hours(), [])
        # At the longest report period, a tab is still present exactly 1,800 seconds later.
        for offset in (1795, 3595, 5395, 7195, 7205):
            await self.report(TAB_A, HOUR + offset)
        self.assertEqual(self.hours(), [
            ("main", HOUR - 3600, 0, 0, "youtube", 5.0),
            ("main", HOUR, 0, 0, "youtube", 3600.0),
            ("main", HOUR + 3600, 0, 0, "youtube", 3600.0),
            ("main", HOUR + 7200, 0, 0, "youtube", 5.0),
        ])

    async def test_a_channel_change_keeps_the_earlier_stretch_on_its_channel(self):
        await self.report(TAB_A, HOUR)
        await self.report(TAB_A, HOUR + 30, channel="cinema")
        await self.report(TAB_A, HOUR + 90, channel="cinema")
        self.assertEqual(self.hours(), [
            ("cinema", HOUR, 0, 0, "youtube", 60.0),
            ("main", HOUR, 0, 0, "youtube", 30.0),
        ])

    async def test_a_silent_tab_leaves_the_count_and_adds_no_guessed_time(self):
        await self.report(TAB_A, HOUR)
        self.now += 3 * PERIOD
        self.assertEqual((await self.audience.observe())["listeners"], 1)
        self.now += 1
        self.assertEqual((await self.audience.observe())["listeners"], 0)
        await self.report(TAB_A, self.now + 5)
        self.assertEqual(self.hours(), [])

    async def test_counts_follow_the_tabs_listening_now(self):
        for key, changes in MIXED:
            await self.report(key, HOUR, **changes)
        self.now += 10
        counts = await self.audience.observe()
        self.assertEqual((counts["listeners"], counts["listeners_hidden"], counts["listeners_apple"],
                          counts["listeners_station"]), (4, 3, 1, 2))
        await self.report(TAB_B, HOUR + 20, listening=False)
        counts = await self.audience.observe()
        self.assertEqual((counts["listeners"], counts["listeners_hidden"], counts["listeners_apple"],
                          counts["listeners_station"]), (3, 2, 1, 1))

    async def test_a_new_tab_beyond_the_limit_changes_nothing(self):
        self.configure(tabs=2)
        await self.report(TAB_A, HOUR)
        await self.report(TAB_B, HOUR)
        await self.report(TAB_C, HOUR + 1, expected="full")
        self.assertEqual((await self.audience.observe())["listeners"], 2)
        self.assertEqual(self.hours(), [])
        await self.report(TAB_A, HOUR + 60)
        await self.report(TAB_B, HOUR + 60, listening=False)
        await self.report(TAB_C, HOUR + 61)
        self.assertEqual((await self.audience.observe())["listeners"], 2)
        self.assertEqual(self.hours(), [("main", HOUR, 0, 0, "youtube", 120.0)])

    async def test_a_clock_that_moved_back_adds_nothing(self):
        await self.report(TAB_A, HOUR + 100)
        await self.report(TAB_A, HOUR + 40, channel="cinema")
        self.assertEqual(self.hours(), [])
        await self.report(TAB_A, HOUR + 55, listening=False)
        self.assertEqual(self.hours(), [("cinema", HOUR, 0, 0, "youtube", 15.0)])

    async def test_a_lost_stop_receipt_is_not_replayed_after_committing_listening_time(self):
        await self.report(TAB_A, HOUR)
        self.now += 42

        async def lose_receipt(process, line):
            await exchange_line(process, line)
            return b""

        with patch("stdio_decider.exchange_line", side_effect=lose_receipt) as exchanged:
            with self.assertRaises(OSError):
                await self.audience.report(body(listening=False))
            exchanged.assert_awaited_once()
        self.assertEqual((await self.audience.observe())["listeners"], 0)
        self.assertEqual(self.hours(), [("main", HOUR, 0, 0, "youtube", 42.0)])

    async def test_the_reader_distinguishes_missing_or_invalid_settings_from_counting_off(self):
        self.station_path.unlink()
        with self.assertRaises(OSError):
            await self.audience.observe()
        self.assertFalse(self.station_path.exists())
        for settings in ("listener_tab_limit = 8", "listener_report_seconds = 60",
                         "listener_report_seconds = 60.0\nlistener_tab_limit = 8",
                         "listener_report_seconds = 60\nlistener_tab_limit = 0"):
            self.configure(tabs=None, document=SAMPLE_STATION_TOML.replace("[station]", f"[station]\n{settings}"))
            with self.subTest(settings=settings), self.assertRaises(OSError):
                await self.audience.report(body())
        self.configure(tabs=None)
        self.assertEqual(await self.audience.report(body()), "off")
        self.assertEqual(await self.audience.observe(), {})
        self.assertEqual(self.hours(), [])


@unittest.skipIf(TestClient is None, "aiohttp is not installed")
class ReceiverRouteTests(ListenerStation):
    async def serve(self, *, tabs: int | None):
        self.configure(tabs=tabs)
        worker = self.make_worker()
        port = unused_port()
        self.origin = f"http://127.0.0.1:{port}"
        app = radio_web.build_app(self.store, worker.config, worker.search, worker.air,
                                  allowed_origin=self.origin, local_only=True)
        server = TestServer(app, port=port)
        await server.start_server(auto_decompress=False)
        client = TestClient(server)
        self.addAsyncCleanup(client.close)
        return client, worker

    async def post(self, client, report: dict, origin: str | None = None):
        return await client.post("/listening", headers={"Origin": origin or self.origin}, json=report)

    async def test_without_the_keys_nothing_is_counted_or_shown(self):
        client, worker = await self.serve(tabs=None)
        station = await (await client.get("/station")).json()
        self.assertIsNone(station["capabilities"]["listener_report_seconds"])
        self.assertEqual((await self.post(client, body())).status, 404)
        self.assertNotIn("listeners", await self.reading(worker))

    async def test_a_failed_count_preserves_the_rest_of_the_station_card(self):
        client, worker = await self.serve(tabs=8)

        async def observe():
            frame = await worker.call("lane_observe", {"binding": {"sources": []}, "sources": []})
            self.assertFalse(frame["isError"], frame)
            return frame["structuredContent"]["rows"][0]["fields"]

        empty = await observe()
        self.assertEqual(empty["listeners"], 0)
        self.assertNotIn("listeners_state", empty)
        self.assertEqual((await self.post(client, body())).status, 204)
        before = await observe()
        self.assertEqual(before["listeners"], 1)
        self.station_path.write_text("[station", encoding="utf-8")
        for error in ("damaged", "missing", "wrong reply"):
            with self.subTest(error=error):
                if error == "missing":
                    self.station_path.unlink()
                if error == "wrong reply":
                    with patch.object(worker.air.audience, "_ask", return_value={"mode": "off", "listeners": 0}):
                        failed = await observe()
                else:
                    failed = await observe()
                    self.assertEqual((await self.post(client, body())).status, 503)
                self.assertEqual(failed.pop("listeners_state"), "unavailable")
                for name in ("listeners", "listeners_hidden", "listeners_apple", "listeners_station"):
                    self.assertNotIn(name, failed)
                for name in ("mode", "channels_active", "playing_segments", "queued_segments", "pending_requests"):
                    self.assertEqual(failed[name], before[name])
        self.configure()
        restored = await observe()
        self.assertEqual(restored["listeners"], 1)
        self.assertNotIn("listeners_state", restored)

    async def test_reports_reach_the_operator_reading_and_hourly_totals(self):
        client, worker = await self.serve(tabs=8)
        station = await (await client.get("/station")).json()
        self.assertEqual(station["capabilities"]["listener_report_seconds"], PERIOD)
        for key, changes in MIXED:
            self.assertEqual((await self.post(client, body(receiver=key, **changes))).status, 204)
        fields = await self.reading(worker)
        self.assertEqual((fields["listeners"], fields["listeners_hidden"], fields["listeners_apple"],
                          fields["listeners_station"]), (4, 3, 1, 2))
        self.now += 45
        self.assertEqual((await self.post(client, body(listening=False))).status, 204)
        self.assertEqual((await self.reading(worker))["listeners"], 3)
        totals = self.store.db.execute(
            "SELECT channel, source, apple, seconds FROM listener_hours").fetchall()
        self.assertEqual([tuple(row) for row in totals], [("main", "apple_music", 1, 45.0)])

    async def test_a_full_count_and_a_busy_address_are_refused(self):
        client, worker = await self.serve(tabs=1)
        self.assertEqual((await self.post(client, body())).status, 204)
        full = await self.post(client, body(receiver=TAB_B))
        self.assertEqual(full.status, 503)
        # One tab allows two reports per address in a minute, including the refused attempt.
        self.assertEqual((await self.post(client, body())).status, 429)
        self.assertEqual((await self.reading(worker))["listeners"], 1)

    async def test_a_report_from_another_origin_or_with_bad_fields_is_refused(self):
        client, worker = await self.serve(tabs=8)
        self.assertEqual((await self.post(client, body(), origin="https://elsewhere.example")).status, 403)
        self.assertEqual((await self.post(client, body(source="radio"))).status, 400)
        self.assertEqual((await self.post(client, body(channel="nowhere"))).status, 400)
        self.assertEqual((await self.reading(worker))["listeners"], 0)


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
