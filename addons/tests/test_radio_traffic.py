"""City road reports share a station, never a slot with a booked segment."""
import asyncio
from dataclasses import replace
from datetime import datetime
from email.utils import formatdate
import json
from pathlib import Path
import subprocess
import sys
import tempfile
import tomllib
import unittest
from unittest.mock import AsyncMock, Mock, patch
from zoneinfo import ZoneInfo

ADDONS = Path(__file__).resolve().parents[1]
sys.path[:0] = [str(ADDONS / "radio"), str(ADDONS / "tests"), str(ADDONS)]

from radio_fixture import seed_request
from air import AirEngine
from fed_program import BulletinError, read_bulletin, run_fed
from radio_traffic_fixture import observation, response, traffic_fetch
import test_radio_store_in_ocaml as records
from clock_state import world
from models import LiveConfig, PlaybackMode, SegmentStatus
from station_breaks import Rotation, StationBreaks, StationClip
from store import RadioStore
from traffic import read_plan, traffic_loop
from voice_buffer import VoiceBuffer
from weather_audio import ObservationAudio
from weather_desk import Edition
from weather_desk import VALID_FOR as WEATHER_VALID_FOR, Report as WeatherReport

KST = ZoneInfo("Asia/Seoul")
AT = datetime(2026, 12, 15, 15, 47, 13, tzinfo=KST).timestamp()
BULLETIN = (ADDONS / "radio" / "traffic-bulletin.toml").read_text(encoding="utf-8")
POLICY = tomllib.loads(BULLETIN)
LIFETIME = POLICY["valid_seconds"]
TITLE = "서울 교통 · 서울시 교통정보센터 15:47 확인"
WORDS = ("오후 세 시 사십칠 분에 서울시 교통정보센터에서 확인한 평균 통행 속도입니다. "
         "서울 전체는 시속 이십 점 이 킬로미터로 서행입니다. "
         "도심 구간은 시속 십사 점 이 킬로미터로 정체입니다.")
PLAN = {"version": 1, "source": "seoul_topis", "channels": ["main"], "interval_minutes": 15}


def read_observation(at=AT, **fields):
    return read_bulletin(["masc-addon-worker", "radio-traffic"], observation(at, **fields), timeout=15)


class Source(unittest.TestCase):
    def assert_refused(self, reason, **fields):
        with self.assertRaises(BulletinError) as failure:
            read_observation(**fields)
        self.assertEqual(failure.exception.args, (f"Bulletin refused ({reason})",))

    def test_the_published_traffic_document_controls_the_source_and_each_time_limit(self):
        changed = dict(source="https://example.org/traffic", valid_seconds=127, ahead_seconds=0,
                       behind_seconds=47, retry_seconds=19, demand_seconds=23)

        def encode(fields):
            return "".join(f"{key} = {json.dumps(value)}\n" for key, value in fields.items())

        wrong = [encode({k: v for k, v in POLICY.items() if k != key}) for key in POLICY]
        wrong.extend(encode({**POLICY, key: value}) for key, value in (
            ("source", "http://example.org/data"), ("valid_seconds", 0), ("ahead_seconds", -1),
            ("behind_seconds", False), ("retry_seconds", 0), ("demand_seconds", -1), ("unknown", 4)))
        with tempfile.TemporaryDirectory() as folder:
            original, revised, *rejected = records.ask(Path(folder), [
                ["traffic policy", text] for text in (BULLETIN, encode(changed), *wrong)])
        self.assertEqual(original, {"ok": POLICY})
        self.assertEqual(revised, {"ok": changed})
        for reply in rejected:
            self.assertEqual(set(reply), {"refused"})

    def test_two_distinct_measures_and_time_of_lookup(self):
        self.assertEqual(read_observation(), {"source": POLICY["source"], "checked": AT, "expires": AT + LIFETIME,
                                              "city": 202, "centre": 142, "title": TITLE, "words": WORDS})

    def test_traffic_check_distinguishes_exact_noon_and_midnight_from_later_minutes(self):
        for hour, minute, spoken in (
            (0, 0, "자정"), (0, 1, "밤 열두 시 일 분"),
            (12, 0, "정오"), (12, 15, "낮 열두 시 십오 분"),
        ):
            with self.subTest(hour=hour, minute=minute):
                checked = datetime(2026, 12, 15, hour, minute, tzinfo=KST).timestamp()
                self.assertEqual(read_observation(checked)["words"],
                                 f"{spoken}에 서울시 교통정보센터에서 확인한 평균 통행 속도입니다. "
                                 "서울 전체는 시속 이십 점 이 킬로미터로 서행입니다. "
                                 "도심 구간은 시속 십사 점 이 킬로미터로 정체입니다.")

    def test_never_reads_upstream_text_or_a_placeholder(self):
        good = read_observation(body=response(val1="23", val2="23.0", trfClsCd1="1", trfClsCd2="1",
                                              more="not for air"))
        self.assertEqual(good["words"], "오후 세 시 사십칠 분에 서울시 교통정보센터에서 확인한 평균 통행 속도입니다. "
                                       "서울 전체는 시속 이십삼 킬로미터, 도심은 시속 이십삼 킬로미터입니다. 두 곳 모두 원활입니다.")
        for bad in ["{}", "[]", '{"rows":[0]}', '{"rows":[],"rows":[]}', "broken",
                    response(val1="0.0"), response(val2="5 km/h"), response(val1="88.99"),
                    response(val2="-2"), response(trfClsCd1=0), response(trfClsCd2="alert")]:
            with self.subTest(bad=bad):
                self.assert_refused("traffic_observation", body=bad)

    def test_stale_and_undated_summaries(self):
        too_old, too_early = POLICY["behind_seconds"] + 1, POLICY["ahead_seconds"] + 1
        for d, age in [(-too_old, "0"), (too_early, "0"), (0, str(too_old)), (0, "-1"), (0, "bad")]:
            with self.subTest(offset=d, age=age):
                self.assert_refused("traffic_freshness", date=formatdate(AT + d, usegmt=True), age=age)
        for date in ["", "Tue, 15 Dec 2026 07:00:00"]:
            with self.subTest(date=date):
                self.assert_refused("traffic_freshness", date=date)


class Inserts(unittest.IsolatedAsyncioTestCase):
    def setUp(self):
        tmp = tempfile.TemporaryDirectory()
        self.addCleanup(tmp.cleanup)
        self.home = Path(tmp.name)
        self.config = self.home / "traffic.json"
        self.write_plan()
        station = self.home / "station.toml"
        station.write_text("""[station]
name = "Studio"
timezone = "Asia/Seoul"
language = "ko"
country = "KR"
[participants]
hosts = ["host-a"]
[[channels]]
id = "main"
name = "Main"
default_host = "host-a"
[[channels]]
id = "cinema"
name = "Other"
""")
        station.chmod(0o600)
        self.store = RadioStore(self.home / "state")
        self.addCleanup(self.store.close)
        self.now = AT
        self.voice = Mock(synthesize=AsyncMock(side_effect=self.render))
        self.air = AirEngine(self.store, LiveConfig(self.home), self.voice, clock=lambda: self.now,
                             companion="station-companion")
        self.addAsyncCleanup(self.air.shutdown)
        clips = []
        for key, music_at in [("bumper", None), ("original", 2)]:
            name = f"station-{key}.mp3"
            self.write_audio(name)
            clips.append(StationClip(key, "notice", name, 10, music_at, Rotation(key)))
        self.air.breaks = StationBreaks(self.store.audio_dir, clips)
        self.desk = self.air.traffic
        self.fetch = self.enterContext(traffic_fetch(self.air.clock, program="station-companion"))

    def write_plan(self, **overrides):
        self.config.write_text(json.dumps({**PLAN, **overrides}))
        self.config.chmod(0o600)

    def write_audio(self, name):
        (self.store.audio_dir / name).write_bytes(b"ID3" + bytes(512))

    def render(self, speaker, words, **kw):
        self.assertTrue(kw["eligible"]())
        self.assertEqual(speaker, "station")
        self.assertEqual(kw["language"], "ko")
        self.write_audio("sample-traffic.mp3")
        return "sample-traffic.mp3", 23

    def pick(self, *, channel="main", remaining=60):
        return self.desk.fill(self.store, channel, self.now, remaining)

    async def refresh(self):
        await self.desk.refresh(self.air, self.home)

    async def prepare(self):
        await self.refresh()
        self.assertIsNone(self.pick())
        await self.refresh()
        self.assertEqual(self.pick().rotation.kind, "traffic")

    async def test_traffic_only_fetches_when_requested_and_rechecks_the_result_before_recording(self):
        await self.refresh()
        self.fetch.assert_not_called()
        self.assertIsNone(self.pick())
        await self.refresh()
        self.fetch.assert_called_once_with(["station-companion", "radio-traffic", "--fetch"], b"", timeout=30)
        self.voice.synthesize.assert_awaited_once()
        self.assertEqual(self.voice.synthesize.await_args.args, ("station", WORDS))
        clip = self.pick()
        self.assertEqual((clip.title, clip.notice, clip.rotation.start, clip.rotation.end),
                         (TITLE, WORDS, AT, AT + LIFETIME))

    async def test_invalid_live_traffic_reply_never_reaches_the_synthesizer(self):
        await self.refresh()
        raw = run_fed(["masc-addon-worker", "radio-traffic"], observation(self.now), timeout=15, check=True)
        fields = json.loads(raw.stdout)["ok"]
        for invalid in ({"centre": True}, {"city": 0}, {"expires": None},
                        {"title": None}, {"source": "https://example.org"}, {"words": ""}):
            with self.subTest(keys=list(invalid)):
                self.now += POLICY["retry_seconds"]
                self.assertIsNone(self.pick())
                fresh = {**fields, "checked": self.now, "expires": self.now + LIFETIME}
                result = subprocess.CompletedProcess([], 0, stdout=json.dumps({"ok": {**fresh, **invalid}}).encode())
                with patch("fed_program.run_fed", return_value=result), self.assertRaises(ValueError):
                    await self.desk.refresh(self.air, self.home)
                self.voice.synthesize.assert_not_awaited()
                self.assertIsNone(self.desk.latest)

    async def test_future_or_expired_observations_do_not_reach_the_voice(self):
        await self.refresh()
        for offset in (0.25, -LIFETIME):
            with self.subTest(offset=offset):
                self.assertIsNone(self.pick())
                with traffic_fetch(lambda: self.now + offset, program=self.desk.program) as fetch:
                    await self.refresh()
                fetch.assert_called_once()
                self.voice.synthesize.assert_not_awaited()
                self.assertIsNone(self.desk.latest)
                self.now += POLICY["retry_seconds"]

    async def test_failed_updates_protect_source_details_and_retry_at_the_station_deadline(self):
        await self.refresh()
        private = "private-road-copy"

        def refused(reason):
            return subprocess.CompletedProcess([], 0, json.dumps({"refused": reason}).encode(), private.encode())

        for failure, detail in (
            (refused("traffic_content_type"), "Bulletin refused (traffic_content_type)"),
            (refused("traffic_source " + private), "Bulletin unavailable"),
            (subprocess.CompletedProcess([], 1, private.encode(), private.encode()), "Bulletin command failed"),
            (subprocess.TimeoutExpired(private, 30), "Bulletin command unavailable"),
            (ValueError(private), "ValueError"),
        ):
            with self.subTest(detail=detail):
                self.assertIsNone(self.pick())
                with (patch("fed_program.run_fed", side_effect=[failure]) as command,
                      patch("traffic.asyncio.sleep", side_effect=asyncio.CancelledError),
                      self.assertLogs("radio.traffic", level="WARNING") as warnings,
                      self.assertRaises(asyncio.CancelledError)):
                    await traffic_loop(self.air, self.home)
                command.assert_called_once_with(["station-companion", "radio-traffic", "--fetch"], b"", timeout=30)
                warning, = warnings.records
                self.assertEqual(warning.args, (detail,))
                self.assertNotIn(private, warnings.output[0])
                self.assertIsNone(self.desk.latest)
                self.voice.synthesize.assert_not_awaited()
                retry = self.now + POLICY["retry_seconds"]
                self.now = retry - 0.25
                self.assertIsNone(self.pick())
                await self.refresh()
                self.fetch.assert_not_called()
                self.now = retry
        await self.refresh()
        self.fetch.assert_called_once()
        self.voice.synthesize.assert_awaited_once()
        self.assertEqual(self.pick().rotation.start, self.now)

    def prepare_weather(self):
        desk = self.air.weather
        desk.home = self.home
        path = self.home / "weather.json"
        path.write_text(json.dumps({"version": 1, "channels": ["main"]}))
        path.chmod(0o600)
        desk.configure(frozenset({"main"}))
        # The scheduling tests need a current, ready cut, without fetching weather.
        observed = int(datetime(2026, 12, 15, 15, tzinfo=KST).timestamp())
        report = WeatherReport(
            observed=observed, expires=observed + WEATHER_VALID_FOR, hour="오후 세 시",
            national="전국 날씨입니다.", closing="서울 영 도입니다.",
            readings={108: {"id": 108, "name": "서울", "lat": 37.57142, "lon": 126.9658,
                            "celsius": 0, "humidity": None, "sky": ""}},
            local={108: "서울 관측소입니다. 기온 영 도입니다."}, batch_size=1,
        )
        name = "station-weather.mp3"
        self.write_audio(name)
        clip = StationClip("Weather", report.national, name, 25, None, Rotation("weather", end=report.expires))
        desk.latest = Edition.build(report, ObservationAudio(clip, report.national, b"ID3", {}))
        desk.cuts[name] = desk.latest
        return path

    def observed_report(self):
        st = self.air.config.station
        return world(self.air, st.channel("main"), st, self.now, None, None).world

    async def test_the_voice_the_station_chose_reads_the_report(self):
        with (self.home / "station.toml").open("a") as station:
            station.write('[participants.speech.station]\nmodels = ["supertonic"]\n')
        self.air.config.reload_strict()
        self.air.dialogue_voice = Mock(synthesize=AsyncMock(side_effect=self.render))
        self.write_plan()
        await self.prepare()
        self.air.dialogue_voice.synthesize.assert_awaited_once()
        self.voice.synthesize.assert_not_awaited()

    async def test_the_state_names_the_report_playout_would_air(self):
        station = self.home / "station.toml"
        station.write_text(station.read_text().replace("[station]", "[station]\ntimed_minutes = [48]"))
        self.air.config.reload_strict()
        await self.prepare()
        self.prepare_weather()
        # Weather goes first, even where it runs past the minute and the shorter traffic would not.
        self.now += 22
        observed = self.observed_report()
        self.assertEqual((observed.left, observed.report), (25, 25))
        self.now += 2
        observed = self.observed_report()
        self.assertEqual((observed.left, observed.report), (23, 25))
        # Playout skips weather that an approved script leaves no airtime for.
        with patch.object(self.air.scripts, "fill_deadline", return_value=self.now + 24):
            observed = self.observed_report()
        self.assertEqual((observed.left, observed.report), (23, 23))

    async def test_the_state_names_no_report_that_would_outlast_the_programme(self):
        station = self.home / "station.toml"
        station.write_text(station.read_text().replace('default_host = "host-a"\n', """default_host = "host-a"
[[channels.shows]]
start_hour = 15
end_hour = 16
title = "Afternoon"
host = "host-a"
"""))
        self.air.config.reload_strict()
        self.now = datetime(2026, 12, 15, 15, 59, 35, 500000, tzinfo=KST).timestamp()
        await self.prepare()
        self.prepare_weather()
        # 24.5 s are left: playout skips the 25 s weather and airs the 23 s traffic.
        observed = self.observed_report()
        self.assertEqual((observed.left, observed.report), (24, 23))
        self.now += 1
        # Rounded up it would be 24 s against 23 s left, but on air it ends before the programme does.
        self.desk.latest = replace(self.desk.latest, duration=23.4)
        observed = self.observed_report()
        self.assertEqual((observed.left, observed.report), (23, 23))

    async def test_observation_does_not_start_a_traffic_request(self):
        await self.refresh()
        self.assertIsNotNone(self.desk.plan)
        self.assertIsNone(self.observed_report().report)
        self.assertFalse(self.desk.demand)
        self.assertIsNone(self.pick())
        self.assertIn("main", self.desk.demand)

    async def test_observation_respects_withdrawal_without_updating_either_desk(self):
        await self.prepare()
        weather = self.air.weather
        path = self.prepare_weather()
        active, traffic, plan = weather.latest, self.desk.latest, self.desk.plan
        self.desk.demand["main"] = self.now + 23
        self.desk.next_try = self.now + 1
        path.unlink()
        self.config.unlink()
        self.assertIsNone(self.observed_report().report)
        self.assertIs(weather.latest, active)
        self.assertTrue(weather.cuts)
        self.assertIs(self.desk.latest, traffic)
        self.assertEqual(self.desk.plan, plan)
        self.assertEqual(self.desk.demand, {"main": self.now + 23})
        self.assertEqual(self.desk.next_try, self.now + 1)
        # The real cut still withdraws both reports.
        self.assertIsNone(self.air._report(self.air.config.station.channel("main"), self.now, 60))
        self.assertFalse(weather.cuts)
        self.assertIsNone(self.desk.plan)
        self.assertFalse(self.desk.demand)

    def start_show_with_old_request(self, *, reading=False):
        station = self.home / "station.toml"
        role = 'format = "reading"' if reading else 'host = "host-a"'
        station.write_text(station.read_text().replace('default_host = "host-a"', f'''
default_host = "host-a"
[[channels.shows]]
index = 0
start_hour = 14
end_hour = 16
title = "Afternoon"
{role}
'''))
        self.air.config.reload_strict()
        seed_request(self.store, channel="main", listener_name="Min", query_text="A song",
                                        now=self.now - 7200)

    async def test_waiting_requests_do_not_suppress_the_reading_slot_report(self):
        self.start_show_with_old_request(reading=True)
        await self.prepare()
        await self.air.tick()
        self.assertEqual(self.store.current_segment("main")["audio_file"], self.desk.latest.filename)
        self.assertTrue(self.store.has_pending_listener_request("main"))

    async def test_carryover_allows_the_hosted_report_but_current_requests_defer_it(self):
        self.start_show_with_old_request()
        await self.prepare()
        seed_request(self.store, channel="main", listener_name="Lee", query_text="Another song",
                                        now=self.now)
        await self.air.tick()
        self.assertNotEqual(self.store.current_segment("main")["audio_file"], self.desk.latest.filename)
        self.assertEqual(self.store.count_pending_requests("main"), 2)

    async def test_new_listener_before_traffic_fetch_cancels_earlier_demand(self):
        self.start_show_with_old_request()
        await self.refresh()
        self.assertIsNone(self.pick())
        seed_request(self.store, channel="main", listener_name="Lee", query_text="Another song",
                                        now=self.now)
        await self.refresh()
        self.fetch.assert_not_called()
        self.voice.synthesize.assert_not_awaited()

    async def test_no_fetch_without_config_demand_or_live_station(self):
        self.config.unlink()
        await self.refresh()
        self.assertIsNone(self.pick())
        self.write_plan()
        await self.refresh()
        self.assertIsNone(self.pick(channel="cinema"))
        await self.refresh()
        self.pick()
        self.store.set_mode(PlaybackMode.REHEARSAL, now=self.now)
        await self.refresh()
        self.store.set_mode(PlaybackMode.LIVE, now=self.now)
        self.air.breaks.suspended = True
        await self.refresh()
        self.fetch.assert_not_called()
        self.voice.synthesize.assert_not_awaited()

    async def test_opt_in_rejects_external_urls_and_ambiguous_settings(self):
        for data in [dict(version=True), dict(source="custom"), dict(url="http://example.invalid"),
                     dict(interval_minutes=True), dict(interval_minutes=0), dict(channels=["A"]),
                     dict(channels=[None])]:
            self.write_plan(**data)
            with self.assertRaises(ValueError):
                read_plan(self.home)
        self.write_plan(channels=[])
        self.assertIsNone(read_plan(self.home))
        self.config.write_text('{"channels":[],' + json.dumps(PLAN)[1:])
        with self.assertRaises(ValueError):
            read_plan(self.home)

    async def test_new_report_replaces_the_old_buffer_hint_before_start(self):
        buffer = VoiceBuffer(self.air)
        await self.refresh()
        await self.air.tick()
        plan = self.air.breaks.upcoming["main"]
        self.assertEqual(plan.clip.rotation.kind, "original")
        self.now += 1
        await self.refresh()
        self.now += 1
        await self.air.tick()
        ready = self.air.breaks.upcoming["main"]
        self.assertNotEqual(plan.segment_id, ready.segment_id)
        self.assertEqual(ready.clip.rotation.kind, "traffic")
        with patch.object(self.air, "_select_station_break", wraps=self.air._select_station_break) as select:
            await self.air.tick()
            self.assertFalse(any(call.args[1].id == "main" for call in select.call_args_list))
        if buffer.available:
            self.assertIsNone(await buffer.read("main", plan.segment_id))
            self.assertTrue(await buffer.read("main", ready.segment_id))
            with patch.object(self.store, "has_pending_listener_request", return_value=True):
                self.assertIsNone(await buffer.read("main", ready.segment_id))
        self.now += 8
        await self.air.tick()
        current = self.air.public_on_air("main")
        self.assertEqual(current["playing"]["id"], ready.segment_id)
        if buffer.available:
            buffer.describe("main", current)
            self.assertTrue(current["playing"]["buffer_key"])

    async def test_a_withdrawn_report_is_no_longer_advertised(self):
        await self.refresh()
        await self.air.tick()
        self.now += 1
        await self.refresh()
        await self.air.tick()
        ch = self.air.config.station.channel("main")
        current = self.store.current_segment("main")
        plan = self.air.breaks.upcoming["main"]
        self.assertEqual(plan.clip.rotation.kind, "traffic")
        self.config.unlink()
        self.assertIsNone(self.air.next_station_voice(ch, self.air.config.station, self.now, current))
        self.now += 9
        await self.air.tick()
        self.assertNotEqual(self.store.current_segment("main")["id"], plan.segment_id)

    def add_ad(self, window, *, lead=10, hours=0):
        self.now += 47 - lead  # The next booked minute is 15:48.
        name = "station-scheduled.mp3"
        self.write_audio(name)
        ad = StationClip("ad", "copy", name, 10, None,
                         Rotation("ad", start=self.now + lead - 3600 * hours, end=self.now + lead + window, minute=48))
        self.air.breaks = StationBreaks(self.store.audio_dir, [*self.air.breaks.short, ad, *self.air.breaks.music])

    async def test_a_long_ad_window_allows_both_the_report_and_the_ad(self):
        self.add_ad(50)
        await self.prepare()
        await self.air.tick()
        self.assertEqual(self.store.current_segment("main")["audio_file"], self.desk.latest.filename)
        self.now += 23
        await self.air.tick()
        self.assertEqual(self.store.current_segment("main")["title"], "ad")

    async def test_a_short_ad_window_is_not_lost_during_the_report(self):
        self.add_ad(20)
        await self.prepare()
        await self.air.tick()
        self.assertEqual(self.store.current_segment("main")["title"], "bumper")
        planned = self.air.breaks.upcoming["main"]
        self.assertEqual(planned.clip.title, "ad")
        self.now += 10
        await self.air.tick()
        self.assertEqual(self.store.current_segment("main")["id"], planned.segment_id)
        self.now += 10
        await self.air.tick()
        self.assertEqual(self.store.current_segment("main")["audio_file"], self.desk.latest.filename)

    async def check_two_cuts(self, window, delay):
        self.add_ad(window, lead=15)
        await self.prepare()
        await self.air.tick()
        for _ in range(2):
            self.now += 10 + delay
            await self.air.tick()
        self.assertEqual(self.store.current_segment("main")["title"], "ad")

    async def test_two_cuts_can_still_reach_a_short_window(self):
        await self.check_two_cuts(17, 0)

    async def test_leave_one_playout_tick_for_the_next_start(self):
        await self.check_two_cuts(18, 0.1)

    async def test_the_regular_order_can_land_on_the_slot(self):
        self.add_ad(15, lead=15)
        self.variation(7, 8)
        await self.prepare()
        for elapsed, title in [(0, "bumper"), (7, "original"), (8, "ad")]:
            self.now += elapsed
            await self.air.tick()
            self.assertEqual(self.store.current_segment("main")["title"], title)

    def variation(self, bumper_seconds, music_seconds):
        reel = self.air.breaks
        self.air.breaks = StationBreaks(self.store.audio_dir, [
            StationClip("bumper", "notice", reel.short[0].filename, bumper_seconds, None, Rotation("bumper")),
            StationClip("original", "notice", reel.music[0].filename, music_seconds, 2, Rotation("original")),
            reel.short[-1],
        ])

    async def test_a_long_original_cannot_use_the_last_opening(self):
        self.add_ad(15, lead=15)
        self.variation(5, 34)
        await self.prepare()
        for elapsed in (0, 5, 5, 5):
            self.now += elapsed
            await self.air.tick()
        self.assertEqual(self.store.current_segment("main")["title"], "ad")

    def hold_repeated_notices(self):
        station = self.home / "station.toml"
        station.write_text(station.read_text().replace("[station]", "[station]\nnotice_repeat_seconds = 120"))
        self.air.config.reload_strict()

    async def test_a_long_bumper_is_not_a_cooldown(self):
        self.hold_repeated_notices()
        self.add_ad(15, lead=7)
        self.variation(34, 8)
        await self.prepare()
        await self.air.tick()
        self.assertEqual(self.store.current_segment("main")["title"], "original")
        self.now += 8
        await self.air.tick()
        self.assertEqual(self.store.current_segment("main")["title"], "ad")

    async def test_no_short_route_keeps_the_existing_playable_rotation(self):
        self.hold_repeated_notices()
        self.add_ad(15, lead=15)
        self.variation(5, 34)
        await self.prepare()
        await self.air.tick()
        self.now += 5
        await self.air.tick()
        self.assertEqual(self.store.current_segment("main")["title"], "original")

    async def test_ad_rest_ends_at_the_upcoming_slot(self):
        self.add_ad(20, hours=4)
        now = self.now
        self.now = now + 10 - 4 * 3600
        await self.air.tick()
        self.assertEqual(self.store.current_segment("main")["title"], "ad")
        self.now = now
        await self.prepare()
        await self.air.tick()
        self.now += 10
        await self.air.tick()
        self.assertEqual(self.store.last_station_slot("main"), self.now)

    async def test_ad_rest_can_end_inside_a_window_but_never_extend_it(self):
        self.add_ad(17, lead=15, hours=4)
        await self.prepare()
        ad = self.air.breaks.short[-1]
        for offset, expected in [(3, "bumper"), (20, "traffic")]:
            prior = self.now + 15 + offset - 4 * 3600
            with patch.object(self.store, "recent_timed_starts", return_value={ad.filename: prior}):
                ch = self.air.config.station.channel("main")
                chosen = self.air._select_station_break(self.air.breaks, ch, self.air.config.station,
                                                        self.now, self.now + 300, None,
                                                        programme="test", pending_request=False)
                self.assertEqual(chosen.rotation.kind, expected)

    async def test_midnight_campaign_uses_the_new_month(self):
        self.now = datetime(2026, 11, 30, 23, 59, 50, tzinfo=KST).timestamp()
        await self.prepare()
        name = "station-midnight.mp3"
        self.write_audio(name)
        reel = self.air.breaks
        for month, expected in [(11, "traffic"), (12, "bumper")]:
            rule = Rotation("campaign", months=(month,), start=self.now + 10, end=self.now + 30, minute=0)
            ad = StationClip("midnight", "copy", name, 10, None, rule)
            with_ad = StationBreaks(self.store.audio_dir, [*reel.short, ad, *reel.music])
            ch = self.air.config.station.channel("main")
            chosen = self.air._select_station_break(with_ad, ch, self.air.config.station, self.now,
                                                    self.now + 300, None, programme="test", pending_request=False)
            self.assertEqual(chosen.rotation.kind, expected)

    async def test_stage_or_panel_pickup_after_demand_avoids_unnecessary_calls(self):
        await self.refresh()
        self.pick()
        self.air.stage_active_fn = lambda *_: True
        await self.refresh()
        self.air.stage_active_fn = None
        with patch.object(self.store, "panel_pickup",
                          return_value={"status": SegmentStatus.PLAYING, "ends_at": None}):
            await self.refresh()
        self.fetch.assert_not_called()

    async def test_withdrawal_after_render_keeps_the_same_upcoming_id(self):
        await self.refresh()
        await self.air.tick()
        old = self.air.breaks.upcoming["main"]
        self.now += 1
        await self.refresh()
        self.config.unlink()
        self.now += 1
        await self.air.tick()
        self.assertEqual(self.air.breaks.upcoming["main"].segment_id, old.segment_id)

    async def test_demand_from_a_real_notice_does_not_block_playout(self):
        await self.refresh()
        await self.air.tick()
        self.assertEqual(self.store.current_segment("main")["title"], "bumper")
        self.fetch.assert_not_called()
        await self.refresh()
        self.now += 10
        await self.air.tick()
        spot = self.air.public_on_air("main")["playing"]
        self.assertEqual((spot["title"], spot["text"]), (TITLE, WORDS))
        self.assertFalse(self.store.weather_aired("main", self.now))
        self.assertIsNone(self.store.last_station_slot("main"))
        self.assertIsNone(self.pick(channel="cinema"))
        self.assertIsNone(self.pick())
        reopened = RadioStore(self.home / "state")
        self.addCleanup(reopened.close)
        self.assertIsNone(self.desk.fill(reopened, "main", self.now, 100))
        self.assertTrue(reopened.traffic_since("main", AT))
        self.now += 899
        self.pick()
        await self.refresh()
        self.fetch.assert_called_once()
        self.now += 1
        self.pick()
        await self.refresh()
        self.assertEqual(self.fetch.call_count, 2)
        self.assertIsNotNone(self.pick())

    async def test_both_channels_can_use_the_same_render_and_have_their_own_history(self):
        self.write_plan(channels=["main", "cinema"])
        await self.prepare()
        await self.air.tick()
        for ch in ["main", "cinema"]:
            self.assertEqual(self.store.current_segment(ch)["audio_file"], self.desk.latest.filename)
            self.assertTrue(self.store.traffic_since(ch, self.now - 1))
        self.voice.synthesize.assert_awaited_once()

    async def test_slot_end_expiration_file_loss_and_withdrawal(self):
        await self.prepare()
        self.assertIsNone(self.pick(remaining=22.99))
        self.now = AT + LIFETIME - 23
        self.assertIsNotNone(self.pick(remaining=23))
        self.now += 0.1
        self.assertIsNone(self.pick())
        self.now = AT + 1
        (self.store.audio_dir / self.pick().filename).unlink()
        self.assertIsNone(self.pick())
        self.config.unlink()
        self.assertIsNone(self.pick())
        self.assertIsNone(self.desk.latest)

    async def test_late_source_and_withdrawal_during_render(self):
        await self.refresh()
        self.pick(remaining=None)
        self.now += POLICY["demand_seconds"]
        await self.refresh()
        self.fetch.assert_not_called()
        self.pick()

        def disable(*args, **kw):
            made = self.render(*args, **kw)
            self.config.unlink()
            self.assertFalse(kw["eligible"]())
            return made
        self.voice.synthesize.side_effect = disable
        await self.refresh()
        self.voice.synthesize.assert_awaited_once()
        self.assertIsNone(self.desk.latest)

    async def test_weather_guest_intro_and_listener_take_priority(self):
        await self.prepare()
        ch = self.air.config.station.channels[0]
        def select(*, queued=None, pending=False):
            return self.air._select_station_break(
                self.air.breaks, ch, self.air.config.station, self.now, int(self.now+90),
                queued, programme="show", pending_request=pending)
        self.assertEqual(select().rotation.kind, "traffic")
        self.assertNotEqual(select(pending=True).rotation.kind, "traffic")
        self.assertNotEqual(select(queued={"id": "reserved"}).rotation.kind, "traffic")
        with patch.object(self.store, "count_open_panel_asks", return_value=1):
            self.assertEqual(select().rotation.kind, "bumper")
        with patch.object(self.air.weather, "fill", return_value=self.air.breaks.short[0]):
            self.assertEqual(select().rotation.kind, "bumper")
