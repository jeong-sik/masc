"""A station clocks the weather once, even if nobody opens the player."""
import asyncio
from dataclasses import replace
from datetime import datetime
import json
import os
from pathlib import Path
import shutil
import subprocess
import sys
import tempfile
import time
import unittest
from unittest.mock import AsyncMock, Mock, patch
from zoneinfo import ZoneInfo

ADDONS = Path(__file__).resolve().parents[1]
sys.path[:0] = [str(ADDONS / "radio"), str(ADDONS)]

from air import AirEngine
from fed_program import BulletinError, read_bulletin, run_fed
from models import LiveConfig, PlaybackMode, ReplyDecision
from search import TrackSearcher
from station_breaks import Rotation, StationBreaks, StationClip
from store import RadioStore
from voice_buffer import VoiceBuffer
import weather_audio
from weather_audio import ObservationAudio
from weather_desk import (
    VALID_FOR,
    _report,
    _sanitize_error_detail,
    enabled_channels,
    next_weather_retry_delay_s,
    weather_loop,
)

try:
    from aiohttp.test_utils import TestClient, TestServer
    from web import build_app
except ModuleNotFoundError:
    TestClient = None


def table(hour=14, *, date="2026.12.15", missing=(), time_in_rows=None, extra=()):
    stamp = f"{date}.{hour:02d}:00"
    rows = []
    # Supply the names as the page does, independently of the station catalogue.
    for station, name, value in [(108, "서울", "-0.3"), (105, "강릉", "1.9"), (133, "대전", "3.1"),
                                 (156, "광주", "3.0"), (159, "부산", "8"), (184, "제주", "10.5"),
                                 (251, "고창군", "4.7"), (101, "춘천", "0"), *extra]:
        if station not in missing:
            link = f"city-obs.do?tm={time_in_rows or stamp}&amp;stn={station}"
            rows.append(f'<tr><td><a href="{link}">{name}</a></td>'
                        f'<td>51</td><td>흐림</td><td>{value}</td></tr>')
    return (f'<div class="cmp-table-topinfo"><strong>기상실황표</strong>{stamp}</div>'
            '<table id="weather_table"><tr id="table_header2"><th>이름</th><th>습도<br>%</th>'
            '<th>현재일기&nbsp;</th><th>현재<br>기온</th></tr>' + "".join(rows) + '</table>').encode()


KST = ZoneInfo("Asia/Seoul")
AT = int(datetime(2026, 12, 15, 14, 0, tzinfo=KST).timestamp())


def observation_frame(raw: bytes, now: float) -> bytes:
    return json.dumps(["observe", now, raw.decode("utf-8-sig")], ensure_ascii=False, allow_nan=False).encode() + b"\n"


def parse_observations(raw: bytes, now: float):
    data = read_bulletin(["masc-addon-worker", "radio-weather"], observation_frame(raw, now), timeout=15)
    return _report(data, now)


def worker_reply(raw, now):
    """Get a complete edition before corrupting one part of the worker's reply."""
    return run_fed(["masc-addon-worker", "radio-weather"], observation_frame(raw, now), timeout=15, check=True).stdout


def weather_fetch(raw: bytes | None, now: float, *, program: str = "masc-addon-worker"):
    """Use a fixed KMA page with the real companion and the desk's normal reply reader."""
    def answer(command, source, *, timeout):
        if command != [program, "radio-weather", "--fetch"] or source != b"" or timeout != 30:
            raise AssertionError("Expected the station's own weather fetch without caller input")
        if raw is None:
            return subprocess.CompletedProcess(command, 1, stdout=b"")
        return run_fed([program, "radio-weather"], observation_frame(raw, now), timeout=timeout)

    return patch("fed_program.run_fed", side_effect=answer)


class FedProgramTests(unittest.TestCase):
    def test_a_program_reads_a_file_and_its_time_limit_holds(self):
        # A program at the end of a pipe can wait for the radio while the radio waits for it.
        kind = "import os, stat, sys; print(stat.S_ISREG(os.fstat(0).st_mode), sys.stdin.read())"
        self.assertEqual(run_fed([sys.executable, "-c", kind], "맑음".encode(), timeout=30).stdout.decode(), "True 맑음\n")
        with self.assertRaises(subprocess.TimeoutExpired):
            run_fed([sys.executable, "-c", "import time; time.sleep(60)"], bytes(1 << 20), timeout=0.2)


class KmaTests(unittest.TestCase):
    def test_the_weather_reader_also_starts_from_a_group_writable_checkout(self):
        with tempfile.TemporaryDirectory() as folder:
            checkout = Path(folder) / "radio"
            checkout.mkdir()
            for name in ("weather_desk.py", "weather-bulletin.toml"):
                shutil.copyfile(ADDONS / "radio" / name, checkout / name)
                (checkout / name).chmod(0o664)
            checkout.chmod(0o775)
            probe = subprocess.run(
                [sys.executable, "-I", "-B", "-c",
                 "import json, sys\nsys.path[:0] = sys.argv[2:]\n"
                 "from fed_program import read_bulletin\n"
                 "from weather_desk import _report\n"
                 "data = read_bulletin(['masc-addon-worker', 'radio-weather'], sys.stdin.buffer.read(), timeout=15)\n"
                 "report = _report(data, float(sys.argv[1]))\n"
                 "print(json.dumps(report.readings[251]))",
                 str(AT), str(checkout), str(ADDONS / "radio"), str(ADDONS)],
                input=observation_frame(table(), AT), capture_output=True, timeout=30,
            )
            self.assertEqual(probe.returncode, 0, probe.stderr)
            self.assertEqual(json.loads(probe.stdout), {
                "id": 251, "name": "고창군", "lat": None, "lon": None,
                "celsius": 4.7, "humidity": 51, "sky": "흐림",
            })

    def test_joins_station_and_header_by_identity_and_time(self):
        report = parse_observations(table(extra=[(172, "고창", "10.0")]), AT)
        self.assertEqual((report.observed, report.expires, report.hour), (AT, AT + VALID_FOR, "오후 두 시"))
        self.assertEqual(report.readings[108], {
            "id": 108, "name": "서울", "lat": 37.57142, "lon": 126.9658,
            "celsius": -0.3, "humidity": 51, "sky": "흐림",
        })
        self.assertEqual(report.local[108], "서울 관측소입니다. 흐림, 기온 영하 영 점 삼 도, 습도 오십일 퍼센트입니다.")
        self.assertEqual(report.local[172], "고창 관측소입니다. 흐림, 기온 십 도, 습도 오십일 퍼센트입니다.")
        self.assertEqual(report.local[101], "춘천 관측소입니다. 흐림, 기온 영 도, 습도 오십일 퍼센트입니다.")
        self.assertEqual(report.closing, "이어서 고창군 사 점 칠 도, 고창 십 도입니다.")

    def test_the_first_available_city_in_each_area_is_read_and_recorded_first(self):
        report = parse_observations(table(missing=[105]), AT)
        self.assertEqual(report.national, (
            "전국 날씨입니다. 기상청 오후 두 시 관측입니다. 서울 영하 영 점 삼 도, 춘천 영 도입니다. "
            "대전 삼 점 일 도, 광주 삼 도입니다. 부산 팔 도, 제주 십 점 오 도입니다."
        ))
        self.assertEqual(report.batch_size, 6)
        self.assertEqual(list(report.local), [108, 101, 133, 156, 159, 184, 251])

    def test_name_only_observation_never_borrows_the_neighbouring_station_position(self):
        rows = parse_observations(table(extra=[(172, "고창", "5.2"), (999, "고창군", "9.1")]), AT).readings
        manual, located = rows[251], rows[172]
        self.assertEqual((manual["name"], manual["lat"], manual["lon"]), ("고창군", None, None))
        self.assertEqual((located["name"], located["lat"], located["lon"]), ("고창", 35.34824, 126.599))
        self.assertNotIn(999, rows)

    def test_single_digit_link_hour_refers_to_the_same_observation(self):
        for hour in (0, 1, 9):
            with self.subTest(hour=hour):
                at = AT + (hour - 14) * 3600
                raw = table(hour, time_in_rows=f"2026.12.15.{hour}:00")
                edition = parse_observations(raw, at)
                self.assertEqual(edition.observed, at)
                self.assertEqual(set(edition.readings), set(parse_observations(table(hour), at).readings))

    def test_month_day_and_hour_can_each_lose_their_leading_zero(self):
        for month, day, hour, row in (
            (1, 1, 0, "2027.1.1.0:00"), (2, 19, 9, "2027.2.19.09:00"),
            (12, 6, 17, "2027.12.6.17:00"), (9, 9, 23, "2027.09.9.23:00"),
        ):
            with self.subTest(link=row):
                issued = datetime(2027, month, day, hour, tzinfo=KST)
                at = issued.timestamp()
                date = issued.strftime("%Y.%m.%d")
                self.assertEqual(parse_observations(table(hour, date=date, time_in_rows=row), at),
                                 parse_observations(table(hour, date=date), at))

    def test_new_year_rows_cannot_supply_a_missing_region_from_a_different_observation(self):
        at = datetime(2027, 1, 1, 0, tzinfo=KST).timestamp()
        raw = table(0, date="2027.01.01", time_in_rows="2027.1.1.0:00")
        for wrong in ("2026.12.31.23:00", "2026.1.1.0:00", "2027.2.1.0:00", "2027.1.2.0:00",
                      "2027.001.1.0:00", "2027.1.001.0:00", "2027.1.1.0:01", "2027.1.1.0:00&amp;tm=2027.01.01.00:00"):
            with self.subTest(link=wrong), self.assertRaises(ValueError):
                mixed = raw.replace(b"2027.1.1.0:00&amp;stn=184", f"{wrong}&amp;stn=184".encode())
                parse_observations(mixed, at)

    def test_midnight_links_still_have_one_exact_date_and_hour(self):
        at = AT - 14 * 3600
        for wrong in ("2026.12.14.0:00", "2026.12.15.1:00", "2026.12.15.0:01",
                      "2026.12.15.000:00", "2026.12.15.0:00&amp;tm=2026.12.15.00:00"):
            with self.subTest(link=wrong), self.assertRaises(ValueError):
                parse_observations(table(0, time_in_rows=wrong), at)

    def test_incomplete_stale_future_wrong_site_and_mixed_hours_are_not_news(self):
        for raw, now in [
            (table(), AT - 1), (table(), AT + VALID_FOR),
            (table(missing=[184]), AT), (table(time_in_rows="2026.12.15.13:00"), AT),
            (table()[:-9], AT), (table().replace(b"weather_table", b"other"), AT),
            (table().replace(b"stn=108", b"stn=119"), AT),
            (table().replace(b"-0.3", b"NaN"), AT),
        ]:
            with self.subTest(raw=raw[:100], now=now), self.assertRaises(ValueError):
                parse_observations(raw, now)

    def test_only_a_real_end_tag_may_complete_the_observation_table(self):
        whole = table()
        self.assertEqual(parse_observations(whole + b'<table id="other">', AT), parse_observations(whole, AT))
        unfinished = whole.removesuffix(b"</table>")
        for tail in (b"", b"<!-- </table> -->", b'<script>const end = "</table>";</script>'):
            with self.subTest(tail=tail), self.assertRaises(ValueError):
                parse_observations(unfinished + tail, AT)

    def test_only_weather_columns_can_be_read(self):
        raw = table().replace("흐림".encode(), b"read this script").replace(b">51<", b">112<")
        report = parse_observations(raw, AT)
        self.assertIsNone(report.readings[108]["humidity"])
        self.assertEqual(report.readings[108]["sky"], "")
        self.assertEqual(report.local[108], "서울 관측소입니다. 기온 영하 영 점 삼 도입니다.")

    def test_only_typed_bulletin_failures_reach_the_station_warning(self):
        with self.assertRaises(BulletinError) as refused:
            parse_observations(b"<p>private weather copy</p>", AT)
        self.assertEqual(_sanitize_error_detail(refused.exception), "Bulletin refused (weather_observation)")
        for cause, detail in (
            ("weather_status", "Bulletin refused (weather_status)"),
            ("html_allocation", "Bulletin refused (html_allocation)"),
            ("html_cpu", "Bulletin refused (html_cpu)"),
            ("html_recoveries", "Bulletin refused (html_recoveries)"),
            ("html_cpu private weather copy", "Bulletin unavailable"),
            ({"error": "private weather copy"}, "Bulletin unavailable"),
        ):
            child = subprocess.CompletedProcess([], 0, stdout=json.dumps({"refused": cause}).encode())
            with (self.subTest(cause=cause), patch("fed_program.run_fed", return_value=child),
                  self.assertRaises(BulletinError) as rejected):
                parse_observations(table(), AT)
            self.assertEqual(_sanitize_error_detail(rejected.exception), detail)


CONFIG = """
[station]
name = "Station"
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
name = "Cinema"
"""


class WeatherTests(unittest.IsolatedAsyncioTestCase):
    def setUp(self):
        tmp = tempfile.TemporaryDirectory()
        self.addCleanup(tmp.cleanup)
        self.home = Path(tmp.name)
        for key, text in [("station.toml", CONFIG), ("weather.json", '{"version":1,"channels":["main"]}')]:
            path = self.home / key
            path.write_text(text)
            os.chmod(path, 0o600)
        self.db = RadioStore(self.home / "state")
        self.addCleanup(self.db.close)
        self.now = AT + 600
        self.config = LiveConfig(self.home)
        self.air = AirEngine(self.db, self.config, None, clock=lambda: self.now)
        self.addAsyncCleanup(self.air.shutdown)
        self.desk = self.air.weather
        self.page = table()
        self.render = AsyncMock(side_effect=self.make_voice)
        clips = []
        for kind in ["bumper", "original"]:
            name = f"station-{kind}.mp3"
            (self.db.audio_dir / name).write_bytes(b"ID3" + bytes(512))
            clips.append(StationClip(kind, "notice", name, 10, 2 if kind == "original" else None, Rotation(kind)))
        self.air.breaks = StationBreaks(self.db.audio_dir, clips)

    def make_voice(self, voice, report, eligible, *, reader=None, publish=None):
        self.assertTrue(eligible())
        name = f"weather-{report.observed}.mp3"
        prefix = b"ID3" + bytes(512)
        (self.db.audio_dir / name).write_bytes(prefix + b"country")
        clip = StationClip("Weather", report.national, name, 20, None, Rotation("weather", end=report.expires))
        return ObservationAudio(clip, report.national, prefix, {"108": (report.local[108], b"capital")})

    async def update(self, air=None):
        if air is None:
            air = self.air
        with (weather_fetch(self.page, self.now, program=air.weather.program) as run,
              patch("weather_desk.prepare", self.render)):
            await air.weather.refresh(air, self.home)
        return run

    async def timeout_update(self):
        command = [self.desk.program, "radio-weather", "--fetch"]
        with (patch("fed_program.run_fed", side_effect=subprocess.TimeoutExpired(command, 30)) as run,
              self.assertRaises(BulletinError)):
            await self.desk.refresh(self.air, self.home)
        run.assert_called_once_with(command, b"", timeout=30)

    async def test_rejects_ambiguous_incomplete_or_misdirected_worker_replies(self):
        self.now = AT
        reply = worker_reply(self.page, self.now)
        edition = json.loads(reply)["ok"]
        first, *others = edition["readings"]
        local = edition["local"]
        bad = {
            "two answers": reply + reply,
            "duplicate key": b'{"ok":null,"ok":' + json.dumps(edition).encode() + b"}",
            "refusal and success": json.dumps({"refused": "bad table", "ok": edition}).encode(),
            "invalid UTF-8": b"\xff",
        }
        for fault, changed in {
            "another source": {"source": "https://example.org/weather"},
            "unobserved": {"observed": AT + 1, "expires": AT + 1 + VALID_FOR},
            "extended validity": {"expires": AT + VALID_FOR + 1},
            "empty lead": {"national": ""},
            "boolean batch size": {"batch_size": True},
            "wrong number of areas": {"batch_size": 1},
            "oversized batch": {"batch_size": len(local) + 1},
            "repeated station": {"readings": [first, first, *others]},
            "boolean temperature": {"readings": [dict(first, celsius=False), *others]},
            "one coordinate": {"readings": [dict(first, lat=None), *others]},
            "missing ending": {"local": local[1:]},
            "duplicate ending": {"local": [local[0], *local]},
            "unknown station": {"local": [[999, local[0][1]], *local[1:]]},
        }.items():
            bad[fault] = json.dumps({"ok": {**edition, **changed}}).encode()
        for fault, answer in bad.items():
            result = subprocess.CompletedProcess([], 0, stdout=answer)
            with (self.subTest(fault=fault), patch("fed_program.run_fed", return_value=result) as run,
                  patch("weather_desk.prepare", self.render)):
                with self.assertRaises(ValueError):
                    await self.desk.refresh(self.air, self.home)
                run.assert_called_once_with(["masc-addon-worker", "radio-weather", "--fetch"], b"", timeout=30)
                self.render.assert_not_awaited()
                self.assertIsNone(self.desk.latest)
                self.assertEqual(self.desk.next_check, 0.0)

    async def test_selected_companion_failure_keeps_the_previous_cut_and_allows_retry(self):
        program = shutil.which("masc-addon-worker")
        self.assertIsNotNone(program)
        air = AirEngine(self.db, self.config, None, clock=lambda: self.now, companion=program)
        self.addAsyncCleanup(air.shutdown)
        air.breaks = self.air.breaks
        desk = air.weather

        await self.update(air)
        previous = desk.latest
        self.assertEqual(previous.report.observed, AT)
        self.render.reset_mock()
        self.now = AT + 3600.5
        self.page = table(15)
        command = [program, "radio-weather", "--fetch"]
        fresh = worker_reply(self.page, self.now)
        for fault, failure, exception in (
            ("failed despite valid output", subprocess.CompletedProcess(command, 1, stdout=fresh), BulletinError),
            ("timed out", subprocess.TimeoutExpired(command, 30), BulletinError),
            ("missing", FileNotFoundError(2, "unavailable", "/private/companion"), BulletinError),
            ("incomplete output", subprocess.CompletedProcess(command, 0, stdout=b'{"ok":{}}'), ValueError),
        ):
            with (self.subTest(fault=fault), patch("fed_program.run_fed", side_effect=[failure]) as worker,
                  patch("weather_desk.prepare", self.render)):
                with self.assertRaises(exception) as refused:
                    await desk.refresh(air, self.home)
                self.assertNotIn("/private/companion", _sanitize_error_detail(refused.exception))
                worker.assert_called_once_with(command, b"", timeout=30)
                self.render.assert_not_awaited()
                self.assertIs(desk.latest, previous)
                self.assertIs(desk.fill(self.db, "main", self.now, None), previous.audio.clip)

        await self.update(air)
        self.render.assert_awaited_once()
        self.assertEqual(desk.latest.report.observed, AT + 3600)

    async def test_an_edition_that_expires_during_fetch_never_reaches_the_voice(self):
        reply = worker_reply(self.page, self.now)

        def late(command, source, *, timeout):
            self.now = AT + VALID_FOR
            return subprocess.CompletedProcess(command, 0, stdout=reply)

        with (patch("fed_program.run_fed", side_effect=late) as run, patch("weather_desk.prepare", self.render),
              self.assertRaises(ValueError)):
            await self.desk.refresh(self.air, self.home)
        run.assert_called_once_with(["masc-addon-worker", "radio-weather", "--fetch"], b"", timeout=30)
        self.render.assert_not_awaited()
        self.assertIsNone(self.desk.latest)
        self.page = table(15)
        await self.update()
        self.assertEqual(self.desk.latest.report.observed, AT + 3600)

    async def test_live_weather_uses_the_selected_companion_and_never_takes_a_source_from_a_listener(self):
        reply = worker_reply(table(), self.now)
        self.desk.program = "station-companion"
        with (patch("fed_program.run_fed", return_value=subprocess.CompletedProcess([], 0, reply)) as run,
              patch("weather_desk.prepare", self.render)):
            await self.desk.refresh(self.air, self.home)
            await self.desk.refresh(self.air, self.home)
        run.assert_called_once_with(["station-companion", "radio-weather", "--fetch"], b"", timeout=30)
        self.render.assert_awaited_once()
        self.assertEqual(self.desk.latest.report.observed, AT)

    async def test_national_report_can_air_before_the_last_local_recording(self):
        ready = asyncio.Event()
        finish = asyncio.Event()

        async def phased(voice, report, eligible, *, reader, publish):
            audio = self.make_voice(voice, report, eligible)
            publish(audio)
            ready.set()
            await finish.wait()
            return replace(audio, endings={**audio.endings, "159": (report.local[159], b"seaside")})

        with weather_fetch(self.page, self.now), patch("weather_desk.prepare", phased):
            task = asyncio.create_task(self.desk.refresh(self.air, self.home))
            try:
                await asyncio.wait_for(ready.wait(), timeout=3)
                await self.air.tick()
                first = self.air.public_on_air("main")["playing"]
                self.assertIn("108", first["weather"]["endings"])
                self.assertNotIn("159", first["weather"]["endings"])
            finally:
                finish.set()
                await task
        second = self.air.public_on_air("main")["playing"]
        self.assertEqual(first["id"], second["id"])
        self.assertEqual(first["ends_at"], second["ends_at"])
        self.assertIn("159", second["weather"]["endings"])
        self.assertIsNone(self.desk.fill(self.db, "main", self.now, None))

    async def test_a_change_to_a_second_channel_keeps_preparing_the_first(self):
        for before, after in [(["main"], ["main", "cinema"]), (["main", "cinema"], ["main"])]:
            with self.subTest(after=after):
                self.desk.configure(frozenset())
                settings = self.home / "weather.json"
                settings.write_text(json.dumps({"version": 1, "channels": before}))

                async def phased(voice, report, eligible, *, reader, publish):
                    audio = self.make_voice(voice, report, eligible)
                    publish(audio)
                    settings.write_text(json.dumps({"version": 1, "channels": after}))
                    if eligible():
                        return replace(audio, endings={**audio.endings, "159": (report.local[159], b"seaside")})
                    return None

                with weather_fetch(self.page, self.now), patch("weather_desk.prepare", phased):
                    await self.desk.refresh(self.air, self.home)
                    self.now += 15
                    await self.desk.refresh(self.air, self.home)
                self.assertEqual(self.desk.channels, frozenset(after))
                readings = self.desk.catalog("main", self.now)["readings"]
                self.assertEqual({r["id"] for r in readings if r["audio"]}, {108, 159})
                if "cinema" not in after:
                    self.assertIsNone(self.desk.catalog("cinema", self.now))

    async def test_slow_closing_keeps_both_earlier_audio_cuts_until_they_expire(self):
        await self.update()
        self.now = AT + 3658
        await self.air.tick()
        current = self.air.public_on_air("main")["playing"]
        self.page = table(15)
        self.now += 2
        short = {"channel": "main", "audio_file": "weather-national.mp3"}

        async def stalled(voice, report, eligible, *, reader, publish):
            audio = self.make_voice(voice, report, eligible)
            first = replace(audio.clip, filename=short["audio_file"], duration=13)
            publish(replace(audio, clip=first, endings={}))
            self.now += 8
            return audio

        with weather_fetch(self.page, self.now), patch("weather_desk.prepare", stalled):
            await self.desk.refresh(self.air, self.home)
        still = self.air.public_on_air("main")["playing"]
        self.assertEqual(still["id"], current["id"])
        self.assertEqual(still["weather"], current["weather"])
        self.assertEqual(self.desk.playing(short, self.now).on_air()["endings"], {})
        self.assertEqual(self.desk.catalog("main", self.now)["observed_at"], AT + 3600)
        before = self.now
        self.now = AT + VALID_FOR
        await self.update()
        self.now = before
        self.assertEqual(self.air.public_on_air("main")["playing"]["weather"], current["weather"])
        self.assertIsNone(self.desk.playing(short, AT + 3600 + VALID_FOR))
        self.desk.configure(frozenset())
        self.desk.configure(frozenset({"main"}))
        self.assertIsNone(self.desk.playing(short, self.now))

    async def test_clock_correction_hides_unobserved_cuts_without_forgetting_their_audio(self):
        self.now = AT + 20
        await self.update()
        self.now = AT - 1
        await self.update()
        self.assertFalse(self.desk.catalog("main", self.now)["readings"])
        self.assertIsNone(self.desk.fill(self.db, "main", self.now, None))
        self.now = AT + 1
        await self.update()
        await self.air.tick()
        current = self.air.public_on_air("main")["playing"]
        self.assertEqual(current["weather"]["endings"]["108"]["audio_url"], self.desk.latest.alternatives["108"])

    async def test_clock_returns_from_expiry_without_a_replacement_edition(self):
        await self.update()
        self.now = AT + VALID_FOR
        await self.timeout_update()
        self.assertIsNone(self.desk.fill(self.db, "main", self.now, None))
        self.now = AT + 1
        await self.air.tick()
        current = self.air.public_on_air("main")["playing"]
        self.assertEqual(current["weather"]["observed_at"], AT)

    async def test_disabled_weather_cannot_reappear_when_a_late_region_finishes(self):
        async def withdrawn(voice, report, eligible, *, reader, publish):
            audio = self.make_voice(voice, report, eligible)
            publish(audio)
            self.assertIsNotNone(self.desk.catalog("main", self.now))
            (self.home / "weather.json").unlink()
            publish(audio)
            return audio

        with weather_fetch(self.page, self.now), patch("weather_desk.prepare", withdrawn):
            await self.desk.refresh(self.air, self.home)
        self.assertIsNone(self.desk.catalog("main", self.now))
        self.assertIsNone(self.desk.fill(self.db, "main", self.now, None))

    async def test_local_recordings_publish_in_batches_without_mastering_the_intro_again(self):
        report = parse_observations(table(), AT)
        voice = Mock(audio_dir=self.db.audio_dir, synthesize=AsyncMock(return_value=("intro.mp3", 10)))
        primary = self.make_voice(None, report, lambda: True)
        child = Mock(returncode=0, wait=AsyncMock())
        pages = []

        async def spawn(*args, **kwargs):
            folder = Path(args[-1])
            # Not in the temporary folder that a Keeper's commands share.
            self.assertEqual(folder.parent, self.db.audio_dir)
            jobs = None

            async def next_line():
                nonlocal jobs
                if jobs is None:
                    sent = json.loads(child.stdin.write.call_args.args[0])
                    self.assertEqual(list(sent), ["0", "108", "105", "133", "156", "159", "184", "101", "251"])
                    self.assertEqual(sent["0"], report.closing)
                    self.assertEqual({int(k): v for k, v in sent.items() if k != "0"}, report.local)
                    jobs = map(int, sent)
                code = next(jobs, None)
                if code is None:
                    return b""
                if code == 101:
                    self.assertEqual(len(pages), 1)
                    self.assertIn("108", pages[0].endings)
                    self.assertNotIn("101", pages[0].endings)
                (folder / f"{code}.mp3").write_bytes(bytes(86831))
                return f"{code}\n".encode()
            child.stdout.readline = next_line
            return child

        with (patch("weather_audio.asyncio.create_subprocess_exec", spawn),
              patch("weather_audio._voices", return_value=primary) as master,
              patch("weather_audio.time", wraps=time) as timer):
            timer.time.return_value = AT + 20
            final = await weather_audio.prepare(voice, report, lambda: True, publish=pages.append)
        master.assert_called_once()
        voice.synthesize.assert_awaited_once()
        self.assertEqual(voice.synthesize.await_args.args, ("station", report.national))
        self.assertEqual(set(final.endings), set(map(str, report.readings)))
        self.assertNotIn("101", pages[0].endings)
        self.assertEqual(pages[0].clip, final.clip)

    async def test_the_voice_the_station_chose_reads_the_national_report(self):
        with (self.home / "station.toml").open("a") as station:
            station.write('\n[participants.speech.station]\nmodels = ["supertonic"]\n')
        self.config.reload_strict()
        self.air.voice = Mock(audio_dir=self.db.audio_dir, voice_python=None, synthesize=AsyncMock())
        self.air.dialogue_voice = Mock(synthesize=AsyncMock(return_value=("chosen.mp3", 10)))

        def master(voice, report, national, closing, endings):
            self.assertEqual(national, "chosen.mp3")
            return self.make_voice(voice, report, lambda: True)

        with weather_fetch(self.page, self.now), patch("weather_audio._voices", master):
            await self.desk.refresh(self.air, self.home)
        self.assertEqual(self.desk.fill(self.db, "main", self.now, None).rotation.kind, "weather")
        self.air.voice.synthesize.assert_not_awaited()

    async def test_late_or_withdrawn_reading_never_starts_another_batch(self):
        report = parse_observations(table(), AT)
        voice = Mock(audio_dir=self.db.audio_dir, synthesize=AsyncMock(return_value=("intro.mp3", 10)))
        child = Mock(returncode=None, wait=AsyncMock())
        started = asyncio.Event()

        async def waiting():
            started.set()
            await asyncio.Event().wait()

        child.stdout.readline = waiting
        with (patch("weather_audio.asyncio.create_subprocess_exec", return_value=child) as spawn,
              patch("weather_audio.time", wraps=time) as timer):
            timer.time.return_value = AT + 3601
            closing = await weather_audio._endings(voice, report, lambda: True, AsyncMock())
            self.assertEqual(closing, (b"", {}))
            spawn.assert_not_awaited()
            timer.time.return_value = AT + 20
            task = asyncio.create_task(weather_audio.prepare(voice, report, lambda: True))
            try:
                await asyncio.wait_for(started.wait(), timeout=3)
            finally:
                task.cancel()
                with self.assertRaises(asyncio.CancelledError):
                    await task
        child.kill.assert_called_once()
        child.wait.assert_awaited_once()

    async def test_no_external_calls_without_opt_in_or_live_playout(self):
        self.db.set_mode(PlaybackMode.REHEARSAL, now=self.now)
        rehearsal = await self.update()
        self.db.set_mode(PlaybackMode.LIVE, now=self.now)
        (self.home / "weather.json").unlink()
        disabled = await self.update()
        self.assertIsNone(self.desk.catalog("main", self.now))
        rehearsal.assert_not_called()
        disabled.assert_not_called()
        self.render.assert_not_awaited()

    async def test_rejects_custom_source_and_withdrawal_while_rendering(self):
        path = self.home / "weather.json"
        def disable(voice, report, eligible, *, reader, publish):
            made = self.make_voice(voice, report, eligible)
            path.unlink()
            self.assertFalse(eligible())
            return made
        self.render.side_effect = disable
        await self.update()
        self.assertIsNone(self.desk.latest)
        path.write_text(json.dumps({"version": 1, "channels": ["main"], "url": "https://example.org"}))
        path.chmod(0o600)
        with self.assertRaises(ValueError):
            enabled_channels(self.home)

    async def test_once_per_channel_even_after_reselection_without_a_listener(self):
        issued = int(datetime(2027, 1, 1, 17, tzinfo=KST).timestamp())
        self.now = issued + 600
        self.page = table(17, date="2027.01.01", time_in_rows="2027.1.1.17:00")
        await self.update()
        self.assertIsNone(self.desk.fill(self.db, "main", self.now, 19.5))
        self.assertIsNone(self.desk.fill(self.db, "cinema", self.now, 200))
        self.assertIsNotNone(self.desk.fill(self.db, "main", self.now, 20))
        await self.air.tick()
        current = self.air.public_on_air("main")["playing"]
        self.assertIn("weather", current)
        self.assertIsNone(self.desk.fill(self.db, "main", self.now, 100))
        self.assertIsNone(self.db.last_station_slot("main"))
        self.now += 21
        await self.air.tick()
        self.assertNotIn("weather", self.air.public_on_air("main")["playing"])
        await self.update()
        self.render.assert_awaited_once()
        restarted = RadioStore(self.home / "state")
        self.addCleanup(restarted.close)
        self.assertIsNone(self.desk.fill(restarted, "main", self.now, 100))
        self.assertTrue(self.db.weather_aired("main", issued + VALID_FOR))

    async def test_weather_edition_replaces_a_cached_bumper_hint(self):
        await self.air.tick()
        prior = self.air.breaks.upcoming["main"]
        self.now += 1
        await self.update()
        await self.air.tick()
        ready = self.air.breaks.upcoming["main"]
        self.assertNotEqual(prior.segment_id, ready.segment_id)
        self.assertEqual(ready.clip.rotation.kind, "weather")
        buffer = VoiceBuffer(self.air)
        if buffer.available:
            self.assertIsNone(await buffer.read("main", prior.segment_id))
            self.assertTrue(await buffer.read("main", ready.segment_id))
        self.now += 9
        await self.air.tick()
        self.assertEqual(self.db.current_segment("main")["id"], ready.segment_id)

    async def test_missing_clip_and_pending_request_do_not_block_normal_programme(self):
        await self.update()
        ch = self.config.station.channel("main")
        clip = self.air._select_station_break(self.air.breaks, ch, self.config.station, self.now,
                                              self.now + 400, None, programme="example", pending_request=True)
        self.assertNotEqual(clip.rotation.kind, "weather")
        (self.db.audio_dir / self.desk.latest.audio.clip.filename).unlink()
        await self.air.tick()
        self.assertNotIn("weather", self.air.public_on_air("main")["playing"])

    async def test_a_report_must_leave_room_for_the_guest_at_handover(self):
        source = CONFIG.replace('hosts = ["host-a"]', 'hosts = ["host-a"]\npanelists = ["guest"]')
        source = source.replace('default_host = "host-a"', '''default_host = "host-a"
[[channels.shows]]
index = 0
start_hour = 14
end_hour = 15
title = "Conversation"
host = "host-a"
panelists = ["guest"]''')
        (self.home / "station.toml").write_text(source)
        self.config.reload_strict()
        folder = self.db.audio_dir

        class Speaker:
            async def synthesize(self, speaker, text, **options):
                name = f"voice_{speaker}.mp3"
                (folder / name).write_bytes(b"ID3" + bytes(512))
                return name, 8.0

        self.air.voice = Speaker()
        self.now = AT + 3600 - 29
        await self.update()
        turn = await self.air.speak(actor="host-a", channel="main", text="Which scene?",
                                    ask_guest="guest", consent=True)
        self.now += 8
        await self.air.tick()
        self.now += 0.1
        await self.air.panel_reply(actor="guest", ask_id=turn["panel_ask"]["ask_id"],
                                   decision=ReplyDecision.ACCEPT, text="The last one.", consent=True)
        self.now += 10
        await self.air.tick()
        self.assertEqual(self.db.current_segment("main")["speaker"], "guest")
        self.assertFalse(self.db.weather_aired("main", AT + VALID_FOR))

    async def test_old_data_expires_during_failed_refresh(self):
        await self.update()
        self.now = AT + VALID_FOR - 19
        await self.timeout_update()
        self.assertIsNone(self.desk.fill(self.db, "main", self.now, None))
        self.now += 19
        self.assertFalse(self.desk.catalog("main", self.now)["readings"])

    async def test_available_regional_endings_are_reported_individually(self):
        await self.update()
        cities = self.desk.catalog("main", self.now)["readings"]
        self.assertEqual([r["id"] for r in cities if r["audio"]], [108])

    async def test_withdrawing_a_channel_during_the_next_render_also_withdraws_unplayed_weather(self):
        await self.update()
        self.assertIsNotNone(self.desk.fill(self.db, "main", self.now, None))
        self.now = AT + 3600
        self.page = table(15)
        def withdraw(voice, report, eligible, *, reader, publish):
            (self.home / "weather.json").unlink()
            self.assertFalse(eligible())
            return None
        self.render.side_effect = withdraw
        await self.update()
        await self.air.tick()
        self.assertNotIn("weather", self.air.public_on_air("main")["playing"])

    async def test_an_unreadable_weather_configuration_retires_a_prepared_report(self):
        await self.update()
        (self.home / "weather.json").write_text("broken")
        await self.air.tick()
        self.assertNotIn("weather", self.air.public_on_air("main")["playing"])

    async def test_new_observation_preserves_the_current_ending(self):
        await self.update()
        self.now = AT + 3595
        await self.air.tick()
        self.now += 10
        self.page = table(15)
        await self.update()
        self.assertEqual(self.desk.latest.report.observed, AT + 3600)
        self.assertEqual(self.air.public_on_air("main")["playing"]["weather"]["observed_at"], AT)
        self.now += 20
        await self.air.tick()
        self.assertEqual(self.air.public_on_air("main")["playing"]["weather"]["observed_at"], AT + 3600)

    @unittest.skipUnless(TestClient, "aiohttp required")
    async def test_only_active_regional_voice_is_served_with_the_same_cut(self):
        await self.update()
        self.air.voice = Mock(ffmpeg=None)
        search = TrackSearcher(self.db, allow_youtube=False, allow_live_network=False)
        app = build_app(self.db, self.config, search, self.air, allowed_origin="http://127.0.0.1", local_only=True)
        url = self.desk.latest.alternatives["108"]
        async with TestClient(TestServer(app), headers={"Host": "127.0.0.1"}) as client:
            self.assertEqual((await client.get(url)).status, 404)
            await self.air.tick()
            station = await (await client.get("/station?ch=main")).json()
            self.assertEqual(station["weather"]["observed_at"], AT)
            current = (await (await client.get("/on-air?ch=main")).json())["playing"]
            self.assertEqual(current["weather"]["endings"]["108"]["audio_url"], url)
            country = await (await client.get(current["audio_url"])).read()
            region = await (await client.get(url)).read()
            self.assertEqual(region, country[:-7] + b"capital")
            part = await client.get(url, headers={"Range": "bytes=-7"})
            self.assertEqual(part.status, 206)
            self.assertEqual(await part.read(), b"capital")
            self.now += 21
            self.assertEqual((await client.get(url)).status, 404)


class WeatherLoopBackoffTests(unittest.IsolatedAsyncioTestCase):
    def test_retry_delay_progression_and_clamps(self):
        expected = [
            (-2, 15.0),
            (0, 15.0),
            (1, 30.0),
            (2, 60.0),
            (3, 120.0),
            (4, 240.0),
            (5, 300.0),
            (10, 300.0),
            (10000, 300.0),
        ]
        for failures, want in expected:
            with self.subTest(failures=failures):
                self.assertEqual(next_weather_retry_delay_s(failures), want)

    def test_sanitize_error_detail_strips_controls_and_caps_length(self):
        noisy = RuntimeError("line1\r\n\t\x1b[31mboom\x7f   again")
        self.assertEqual(_sanitize_error_detail(noisy), "line1 [31mboom again")
        self.assertEqual(_sanitize_error_detail(RuntimeError("x" * 200)), "x" * 160)
        self.assertEqual(_sanitize_error_detail(RuntimeError(" \n\t\r ")), "")

    def test_sanitize_error_detail_redacts_os_errors_and_paths(self):
        self.assertEqual(
            _sanitize_error_detail(
                PermissionError(13, "Permission denied", "/private/masc/station/secret.toml")
            ),
            "EACCES",
        )
        self.assertEqual(
            _sanitize_error_detail(
                FileNotFoundError(2, "No such file", "/private/masc/weather.json")
            ),
            "ENOENT",
        )
        self.assertEqual(_sanitize_error_detail(OSError("open /private/masc/a")), "io_error")
        self.assertEqual(_sanitize_error_detail(TimeoutError()), "io_error")
        cases = [
            ("failed opening /secret/dir/token.txt", "failed opening <path>"),
            ("failed opening '/private/masc/secret.toml'", "failed opening '<path>'"),
            ("path=/private/masc/secret.toml", "path=<path>"),
            ("failed opening ~/secret", "failed opening <path>"),
            (r"failed opening C:\secret\a", "failed opening <path>"),
            (r"failed opening \\server\share\secret.toml", "failed opening <path>"),
            ("bad reply [0m", "bad reply [0m"),
            ("read/write HTTP/1.1 failed", "read/write HTTP/1.1 failed"),
            ("err /" + "a" * 200, "err <path>"),
        ]
        for message, expected in cases:
            with self.subTest(message=message):
                self.assertEqual(_sanitize_error_detail(RuntimeError(message)), expected)

    async def test_weather_loop_backs_off_resets_and_logs_sanitized_warning(self):
        outcomes = [
            RuntimeError("bad\nreply\x1b[0m"),
            False,
            RuntimeError(""),
            True,
            False,
            RuntimeError("again"),
        ]
        calls = 0
        sleeps = []

        class FakeWeather:
            async def refresh(self, air, home):
                nonlocal calls
                outcome = outcomes[calls]
                calls += 1
                if isinstance(outcome, Exception):
                    raise outcome
                return outcome

        async def fake_sleep(delay):
            sleeps.append(delay)
            if len(sleeps) >= len(outcomes):
                raise asyncio.CancelledError()

        air = Mock(weather=FakeWeather())
        with (patch("weather_desk.asyncio.sleep", side_effect=fake_sleep),
              self.assertLogs("radio.weather", level="WARNING") as captured):
            with self.assertRaises(asyncio.CancelledError):
                await weather_loop(air, Path("/tmp/station"))

        self.assertEqual(sleeps, [30.0, 15.0, 60.0, 15.0, 15.0, 30.0])
        self.assertEqual(len(captured.output), 3)
        self.assertIn("RuntimeError: bad reply [0m", captured.output[0])
        self.assertIn("retrying in 30s", captured.output[0])
        self.assertNotIn("\n", captured.output[0].split("WARNING:", 1)[1])
        self.assertIn("(RuntimeError); retrying in 60s", captured.output[1])
        self.assertIn("RuntimeError: again", captured.output[2])
        self.assertIn("retrying in 30s", captured.output[2])

    async def test_weather_loop_propagates_cancellation_without_warning_or_sleep(self):
        class CancelledWeather:
            async def refresh(self, air, home):
                raise asyncio.CancelledError()

        air = Mock(weather=CancelledWeather())
        sleep = AsyncMock()
        with (patch("weather_desk.asyncio.sleep", sleep),
              patch("weather_desk.LOG.warning") as warn):
            with self.assertRaises(asyncio.CancelledError):
                await weather_loop(air, Path("/tmp/station"))
        warn.assert_not_called()
        sleep.assert_not_awaited()

    async def test_weather_loop_noop_without_home(self):
        air = Mock(weather=Mock(refresh=AsyncMock()))
        sleep = AsyncMock()
        with patch("weather_desk.asyncio.sleep", sleep):
            await weather_loop(air, None)
        air.weather.refresh.assert_not_awaited()
        sleep.assert_not_awaited()

    def _make_station(self, clock):
        tmp = tempfile.TemporaryDirectory()
        self.addCleanup(tmp.cleanup)
        home = Path(tmp.name)
        for key, text in [("station.toml", CONFIG), ("weather.json", '{"version":1,"channels":["main"]}')]:
            path = home / key
            path.write_text(text)
            os.chmod(path, 0o600)
        db = RadioStore(home / "state")
        self.addCleanup(db.close)
        air = AirEngine(db, LiveConfig(home), None, clock=clock)
        self.addAsyncCleanup(air.shutdown)
        clips = []
        for kind in ("bumper", "original"):
            name = f"station-{kind}.mp3"
            (db.audio_dir / name).write_bytes(b"ID3" + bytes(512))
            clips.append(
                StationClip(kind, "notice", name, 10, 2 if kind == "original" else None, Rotation(kind))
            )
        air.breaks = StationBreaks(db.audio_dir, clips)
        return home, db, air

    async def test_real_weather_desk_backoff_and_cooldown_skips(self):
        elapsed = 0.0
        base_now = AT + 600
        home, db, air = self._make_station(clock=lambda: base_now + elapsed)

        fetch_times = []
        sleeps = []
        refresh_results = []
        command = ["masc-addon-worker", "radio-weather", "--fetch"]

        def flaky_fetch(argv, source, *, timeout):
            fetch_times.append(elapsed)
            if len(fetch_times) == 5:
                return subprocess.CompletedProcess(argv, 0, stdout=worker_reply(table(), air.clock()))
            return subprocess.CompletedProcess(argv, 1, stdout=b"", stderr=b"private weather copy")

        def make_voice(voice, report, eligible, *, reader, publish):
            name = f"weather-{report.observed}.mp3"
            prefix = b"ID3" + bytes(512)
            (db.audio_dir / name).write_bytes(prefix + b"country")
            clip = StationClip(
                "Weather",
                report.national,
                name,
                20,
                None,
                Rotation("weather", end=report.expires),
            )
            return ObservationAudio(
                clip,
                report.national,
                prefix,
                {"108": (report.local[108], b"capital")},
            )

        orig_refresh = air.weather.refresh

        async def wrapped_refresh(engine, data_home):
            result = await orig_refresh(engine, data_home)
            refresh_results.append(result)
            return result

        async def fake_sleep(delay):
            nonlocal elapsed
            sleeps.append(delay)
            elapsed += delay
            if len(sleeps) == 7:
                # Jump to next_check so the next failure verifies consecutive_failures reset.
                elapsed = air.weather.next_check - base_now
            elif len(sleeps) >= 8:
                raise asyncio.CancelledError()

        with (patch("fed_program.run_fed", side_effect=flaky_fetch) as run,
              patch("weather_desk.prepare", side_effect=make_voice) as render,
              patch.object(air.weather, "refresh", side_effect=wrapped_refresh),
              patch("weather_desk.asyncio.sleep", side_effect=fake_sleep),
              self.assertLogs("radio.weather", level="WARNING") as captured):
            with self.assertRaises(asyncio.CancelledError):
                await weather_loop(air, home)

        self.assertEqual(fetch_times, [0.0, 30.0, 90.0, 210.0, 450.0, 3000.0])
        for args, kwargs in run.call_args_list:
            self.assertEqual((args, kwargs), ((command, b""), {"timeout": 30}))
        render.assert_awaited_once()
        self.assertEqual(air.weather.latest.report.observed, AT)
        self.assertEqual(sleeps, [30.0, 60.0, 120.0, 240.0, 15.0, 15.0, 15.0, 30.0])
        self.assertEqual(refresh_results, [True, False, False])
        self.assertEqual(len(captured.output), 5)
        for idx, want_delay in enumerate((30, 60, 120, 240)):
            self.assertIn(f"retrying in {want_delay}s", captured.output[idx])
            self.assertEqual(fetch_times[idx] + want_delay, fetch_times[idx + 1])
        for line in captured.output:
            self.assertNotIn("private weather copy", line)
        self.assertIn("retrying in 30s", captured.output[4])

    async def test_parse_failure_leaves_next_check_unbumped(self):
        home, _, air = self._make_station(clock=lambda: AT + 600)
        with weather_fetch(b"<html>bad</html>", air.clock()), self.assertRaises(ValueError):
            await air.weather.refresh(air, home)
        self.assertEqual(air.weather.next_check, 0.0)

    async def test_real_weather_desk_reconcile_permission_error_redacts_path_and_backs_off(self):
        tmp = tempfile.TemporaryDirectory()
        self.addCleanup(tmp.cleanup)
        home = Path(tmp.name)
        station = home / "station.toml"
        station.write_text(CONFIG)
        os.chmod(station, 0o600)
        db = RadioStore(home / "state")
        self.addCleanup(db.close)
        air = AirEngine(db, LiveConfig(home), None, clock=lambda: AT + 600)
        self.addAsyncCleanup(air.shutdown)
        sleeps = []

        async def fake_sleep(delay):
            sleeps.append(delay)
            if len(sleeps) >= 2:
                raise asyncio.CancelledError()

        err = PermissionError(13, "Permission denied", "/private/masc/station/secret.toml")
        with (patch("weather_desk.enabled_channels", side_effect=err),
              patch("weather_desk.asyncio.sleep", side_effect=fake_sleep),
              self.assertLogs("radio.weather", level="WARNING") as captured):
            with self.assertRaises(asyncio.CancelledError):
                await weather_loop(air, home)

        self.assertEqual(sleeps, [30.0, 60.0])
        self.assertEqual(len(captured.output), 2)
        for line, want_delay in zip(captured.output, (30, 60)):
            self.assertIn("PermissionError: EACCES", line)
            self.assertIn(f"retrying in {want_delay}s", line)
            self.assertNotIn("/private", line)
            self.assertNotIn("secret.toml", line)
            self.assertNotIn("Permission denied", line)
