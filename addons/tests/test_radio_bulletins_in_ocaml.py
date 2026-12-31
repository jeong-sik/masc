"""The weather and the traffic that a radio station records by itself, as Python
(addons/radio/weather_audio.py, weather_desk.py and traffic.py) and OCaml
(Radio_bulletins) do it. A server stands in for the voice service, and programs for ffmpeg
and for the model that speaks the endings. Both sides read the time and the settings from
files, which the server and the programs can change while something is recorded."""
from __future__ import annotations

import asyncio
from collections import Counter
from collections.abc import Iterator, Sequence
import contextlib
from datetime import UTC, datetime, timedelta
from email.utils import format_datetime
import hashlib
import json
import logging
from pathlib import Path
import random
import shutil
import sys
import tempfile
import threading
import time
from types import SimpleNamespace
import unittest
from unittest import mock

HERE = Path(__file__).resolve().parent
sys.path[:0] = [str(HERE), str(HERE.parent), str(HERE.parent / "radio")]
import test_radio_voices_in_ocaml as voices  # noqa: E402  Skips this file without aiohttp.
import test_radio_reports_in_ocaml as reports  # noqa: E402
import test_radio_store_in_ocaml as records  # noqa: E402
from models import PlaybackMode, ReportUse  # noqa: E402
from test_radio_briefs_in_ocaml import Driver  # noqa: E402
import traffic  # noqa: E402
import voice  # noqa: E402
import weather_audio  # noqa: E402
import weather_desk  # noqa: E402
import weather_kma  # noqa: E402

type Json = voices.Json
type Step = list[Json]

DAYS = 36
CHANNELS = ("cinema", "main", "night")
# A busy computer can stop the program for part of a second. It must not count as a pause.
AGAIN = 1.0
HOUR = 3600
# 44.1 kHz, 96 kbit/s and one channel.
PLAIN = bytes((0xFF, 0xFB, 0x70, 0xC0))

FFMPEG = """#!/bin/sh
for into; do :; done
if [ "$into" = - ]; then
  cat > /dev/null
  echo "ffmpeg $*" >> "@LOG@"
  kind=$(cat "@FILES@/intro")
  [ "$kind" = fails ] && exit 1
  exec cat "@SOUNDS@/$kind"
fi
"""
# Speaks the endings as the file "plan" says, which `some_plan` makes. After each round it
# waits until the station has published it, so that both sides find the same endings.
MODEL = """#!@PYTHON@
import json, sys, time
from pathlib import Path

files, sound, frame, round_of = Path("@FILES@"), Path("@SOUNDS@/ending").read_bytes(), @FRAME@, @ROUND@
if Path(sys.argv[2]).name != "weather_voice.py":
    sys.exit("this program only speaks endings")
options, jobs = dict(zip(sys.argv[3::2], sys.argv[4::2])), json.load(sys.stdin)
folder, plan = Path(options.pop("--output")), json.loads((files / "plan").read_text())
with open("@LOG@", "a", encoding="utf-8") as log:
    print("endings", sys.argv[1], sorted(options.items()), json.dumps(jobs, ensure_ascii=False), file=log)


def published():
    path = files / "published"
    return len(path.read_text().splitlines()) if path.exists() else 0


def wait_for(count):
    until = time.monotonic() + 20
    while published() < count and time.monotonic() < until:
        time.sleep(0.005)


def speak(code, made):
    part = folder / (code + ".part.mp3")
    part.write_bytes(made)
    part.replace(folder / (code + ".mp3"))
    print(code, flush=True)


everybody, *places = jobs
closing = {"good": sound, "short": sound[:5 * frame], "long": sound * 2,
           "broken": bytes(len(sound))}.get(plan["closing"])
count, shown, heard, said = published(), None, set(), 0
if plan["held"]:
    wait_for(count + 1)
    count, shown = count + 1, set()
for number, code in enumerate([*places, None]):
    if number == plan["closing_at"] and closing:
        speak(everybody, closing)
    if number == plan["stops_at"]:
        for name, text in plan["then"].items():
            # Nobody finds half of it.
            (files / "next").write_text(text)
            (files / "next").replace(files / name)
        time.sleep(60 if plan["then"] else 0)
        sys.exit(1)
    if code is None or code in plan["skipped"]:
        continue
    # Every place says something else, and some for too short.
    odd = code in plan["odd"]
    speak(code, sound[:-frame] if odd else sound[:-20] + code.zfill(10).encode() + sound[-10:])
    said += 1
    if not odd:
        heard.add(code)
    if said % round_of == 0:
        there = {everybody, *heard} if plan["closing"] == "good" and number >= plan["closing_at"] else set()
        if shown is None or there - shown:
            count, shown = count + 1, there
            wait_for(count)
"""


class Service(voices.Service):
    """The voice service. The file "voice" says how it answers, and what happens meanwhile."""

    server: Services

    def do_POST(self) -> None:
        body = json.loads(self.rfile.read(int(self.headers["Content-Length"])))
        self.server.log.write(f"eleven {self.path} {self.headers['xi-api-key']} {voices.written(body)}")
        plan = json.loads((self.server.files / "voice").read_text())
        for name, text in plan["then"].items():
            (self.server.files / "meanwhile").write_text(text)
            (self.server.files / "meanwhile").replace(self.server.files / name)
        good = plan["kind"] == "good"
        sound = (self.server.sounds / "good").read_bytes() if good else b"{}"
        self.send_response(200 if good else int(plan["kind"]))
        self.send_header("Content-Length", str(len(sound)))
        self.send_header("Connection", "close")
        self.end_headers()
        self.wfile.write(sound)
        self.close_connection = True


class Services(voices.Services):
    files: Path


class Station(voices.Station):
    """The same station, once for Python and once for OCaml. Only its voice is named."""

    def __init__(self, folder: Path, sounds: Path) -> None:
        super().__init__(folder, sounds, voices.Story(names={"station": "C" * 20}, missing=("masc", "say")))
        self.files = folder / "files"
        self.files.mkdir(mode=0o700)
        for name in ("weather.json", "traffic.json"):
            path = self.files / name
            path.touch(mode=0o600)
        words = {"@LOG@": self.log.path, "@FILES@": self.files, "@SOUNDS@": sounds, "@PYTHON@": sys.executable,
                 "@FRAME@": voices.size(PLAIN), "@ROUND@": len(weather_kma.AREAS)}
        for name, program in {"ffmpeg": FFMPEG + voices.FFMPEG.split("\n", 1)[1], "preset": MODEL}.items():
            for word, meaning in words.items():
                program = program.replace(word, str(meaning))
            (self.programs / name).write_text(program, encoding="utf-8")

    @contextlib.contextmanager
    def service(self) -> Iterator[str]:
        with Services(("127.0.0.1", 0), Service) as server:
            server.log, server.sounds, server.files = self.log, self.sounds, self.files
            serving = threading.Thread(target=server.serve_forever, kwargs={"poll_interval": 0.01})
            serving.start()
            try:
                yield f"http://127.0.0.1:{server.server_address[1]}"
            finally:
                server.shutdown()
                serving.join()


# -- What happens at a station. --


def wants(*channels: str) -> dict[str, str]:
    return {"weather.json": json.dumps({"version": 1, "channels": channels})}


def asks(*channels: str, minutes: int = 30) -> dict[str, str]:
    return {"traffic.json": json.dumps({
        "version": 1, "source": "seoul_topis", "channels": channels, "interval_minutes": minutes})}


def plays(
        *, live: bool = True, enabled: tuple[str, ...] = CHANNELS, free: Sequence[str] = CHANNELS) -> dict[str, str]:
    return {"station": json.dumps({"live": live, "enabled": enabled, "free": free})}


def clock(at: float) -> dict[str, str]:
    return {"clock": json.dumps(at)}


def written(files: dict[str, str]) -> list[Step]:
    return [["write", name, text] for name, text in files.items()]


WHOLE: dict[str, Json] = {
    "closing": "good", "closing_at": 0, "skipped": [], "odd": [], "stops_at": None, "then": {}, "held": False}


def some_plan(rng: random.Random, observed: int, codes: list[str]) -> dict[str, Json]:
    plan = dict(WHOLE)
    match rng.choice(("whole", "whole", "whole", "late", "never", "broken", "some", "dies", "withdrawn")):
        case "late":
            # In a round with nothing new the program cannot see when the station has looked.
            plan["closing_at"] = rng.randint(1, min(len(codes), 2 * len(weather_kma.AREAS) - 1))
        case "never":
            plan["closing"] = rng.choice(("none", "short", "long"))
        case "broken":
            # Before the station has published anything, or after that.
            plan |= {"closing": "broken", "closing_at": rng.choice((0, len(weather_kma.AREAS) + 1))}
        case "some":
            plan |= {name: rng.sample(codes, rng.randint(1, 5)) for name in ("skipped", "odd")}
        case "dies":
            plan["stops_at"] = rng.randint(0, 14)
        case "withdrawn":
            plan |= {"stops_at": rng.randint(0, 14), "then": rng.choice((
                wants(), wants("reading"), plays(live=False), clock(observed + weather_kma.VALID_FOR)))}
    return plan


def meanwhile(rng: random.Random, others: list[dict[str, str]]) -> dict[str, str]:
    """What happens while the voice service works."""
    return rng.choice(others) if rng.random() < 0.2 else {}


def weather(rng: random.Random, at: float, last: bool) -> list[Step]:
    observed = int(at) // HOUR * HOUR
    if at - observed < 800 and rng.random() < 0.4:
        observed -= HOUR
    page = reports.Page(rng, datetime.fromtimestamp(observed, weather_kma.KST))
    page.stations = [code for area in weather_kma.AREAS for code in rng.sample(area, 2)]
    page.stations += rng.sample(sorted(set(reports.POINTS) - set(page.stations)), rng.randint(0, 12))
    if rng.random() < 0.05:
        reports.without_an_area(page)
    then = meanwhile(rng, [wants(), wants(*CHANNELS), plays(live=False), clock(observed + weather_kma.VALID_FOR)])
    plan = some_plan(rng, observed, [str(code) for code in page.stations])
    intro = "whole"
    if rng.random() < 0.15:
        intro, plan, then = rng.choice(("none", "noise", "slow", "fails")), WHOLE, {}
    return [
        *written({"voice": json.dumps({"kind": "401" if last and rng.random() < 0.3 else "good", "then": then}),
                  "plan": json.dumps(plan), "intro": intro}),
        ["weather", page.text() if rng.random() < 0.95 else None]]


def roads(rng: random.Random, at: float) -> list[Step]:
    steps: list[Step] = [["ask", rng.choice(CHANNELS), rng.choice((0.0, 5.0, 20.5, 60.0, 500.0, 500.0))]
                         for _ in range(rng.randint(1, 4))]
    if rng.random() < 0.3:
        at += rng.choice((4.0, 19.0, 61.0, 61.0))
        steps += written(clock(at))
    if rng.random() < 0.15:
        steps += written(plays(free=rng.sample(CHANNELS, 1)))
    then = meanwhile(rng, [asks(), asks(*CHANNELS, minutes=5), plays(live=False), plays(free=()), clock(at + 61),
                           clock(at + traffic.LIFETIME)])
    row = reports.speed(rng, 1) | reports.speed(rng, 2)
    date = format_datetime(datetime.fromtimestamp(int(at), tz=UTC), usegmt=True)
    steps += written({"voice": json.dumps({"kind": "good", "then": then})})
    body = json.dumps({"rows": [row]}) if rng.random() < 0.9 else None
    age = rng.choice(("0", "0", "0", "0", "61"))
    return [*steps, ["traffic", body, date, age], ["offer", rng.choice(CHANNELS), None]]


def looks(rng: random.Random) -> list[Step]:
    rooms = (None, None, 5.0, 8.0, 10.4, 30.0, 0.0, -1.0)
    return [["offer", rng.choice(CHANNELS), rng.choice(rooms)] for _ in range(3)] + [
        ["page", rng.choice(CHANNELS), rng.randrange(4)] for _ in range(2)]


def some_day(rng: random.Random) -> list[Step]:
    hour = int(datetime(2026, 12, rng.randint(1, 28), rng.randrange(24), tzinfo=weather_kma.KST).timestamp())
    steps, hours = written({**wants(*CHANNELS[1:]), **asks(*CHANNELS[:2]), **plays()}), rng.randint(3, 4)
    for number in range(hours):
        at = hour + rng.choice((60.0, 700.25, 1800.5, 3400.0))
        steps += written(clock(at))
        if rng.random() < 0.6:
            steps += written(rng.choice((
                wants(*rng.sample(CHANNELS, 2)), wants("main"), wants(), {"weather.json": "{"},
                asks(*rng.sample(CHANNELS, 2)), asks("main", minutes=5), asks(), {"traffic.json": "[]"},
                plays(), plays(live=False), plays(enabled=("main",)), plays(free=("cinema",)))))
        for _ in range(rng.randint(2, 4)):
            match rng.choice(("weather", "weather", "roads", "roads", "later", "played", "lost")):
                case "weather":
                    steps += weather(rng, at, number == hours - 1)
                case "roads":
                    steps += roads(rng, at)
                case "later":
                    at += rng.choice((61.0, 121.0, 290.0, 1200.0, 3700.0))
                case "played":
                    until = hour + weather_kma.VALID_FOR + rng.choice((-1.0, 0.0))
                    steps += [["plays", "weather", rng.choice(CHANNELS), until],
                              ["plays", "traffic", rng.choice(CHANNELS), at - rng.choice((0.0, 300.0, 1799.5, 1800.5))]]
                case _:
                    steps += [["lose"]] if rng.random() < 0.3 else []
            steps += looks(rng) + written({**clock(at), **(plays() if rng.random() < 0.7 else {})})
        if rng.random() < 0.8:
            steps += written({**wants(*CHANNELS[1:]), **asks(*CHANNELS[:2])})
        hour += HOUR * rng.choice((1, 1, 1, 2))
    return steps


# -- Both sides. --


class Air:
    """What the desks need of the Python station."""

    def __init__(self, station: Station, voices_of: voice.VoiceSynthesizer) -> None:
        self.station, self.voices, self.unvoiced = station, voices_of, False
        self.played: list[tuple[str, str, float]] = []
        self.recorded: list[str] = []
        self.said: list[Json] = []
        self.breaks = SimpleNamespace(suspended=False)
        self.store = SimpleNamespace(
            mode=lambda: PlaybackMode.LIVE if self.kept("station")["live"] else None, audio_dir=station.audio,
            weather_aired=lambda channel, until: any(
                report == "weather" and at == channel and held >= until for report, at, held in self.played),
            traffic_since=lambda channel, since: any(
                report == "traffic" and at == channel and began > since for report, at, began in self.played))
        self.voice = SimpleNamespace(
            synthesize=self.synthesize, audio_dir=station.audio, ffmpeg=station.program("ffmpeg"),
            voice_python=station.program("preset"), voice_model_dir=station.model)
        self.weather, self.traffic = weather_desk.WeatherDesk(), traffic.TrafficDesk()

    def station_voice(self) -> SimpleNamespace:
        return self.voice

    def kept(self, name: str) -> Json:
        return json.loads((self.station.files / name).read_text())

    def clock(self) -> float:
        return float(self.kept("clock"))

    @property
    def config(self) -> SimpleNamespace:
        return SimpleNamespace(station=SimpleNamespace(channels=[
            SimpleNamespace(id=channel, enabled=channel in self.kept("station")["enabled"]) for channel in CHANNELS]))

    def report_gap(self, channel: SimpleNamespace, _: float) -> bool:
        return channel.id in self.kept("station")["free"]

    async def synthesize(self, *words: str, eligible, **how: str) -> tuple[str | None, float]:  # noqa: ANN001
        name, seconds = await self.voices.synthesize(*words, eligible=eligible, **how)
        self.unvoiced = not name and eligible()
        return name, seconds

    # -- What it hears of its desks. --

    def notify_change(self, channel: str, report: str) -> None:
        if report == "traffic":
            self.said.append(channel)
        elif channel == min(self.weather.channels):
            self.published(channel)

    report_ready = notify_change

    def published(self, channel: str) -> None:
        unheard = SimpleNamespace(audio_dir=self.station.audio, weather_aired=lambda *_: False)
        made = self.weather.fill(unheard, channel, self.clock(), None, use=ReportUse.OBSERVE)
        if made is None:
            self.said.append(None)
        else:
            if made.filename not in self.recorded:
                self.recorded.append(made.filename)
            self.said.append([sorted(self.weather.channels), self.clip(made), self.page(channel, made.filename)])
        with (self.station.files / "published").open("a") as to:
            to.write(channel + "\n")

    # -- What everybody else sees. --

    def clip(self, clip: weather_audio.StationClip | None) -> Json:
        return clip and {"title": clip.title, "words": clip.notice, "file": clip.filename, "seconds": clip.duration,
                         "from": clip.rotation.start, "until": clip.rotation.end}

    def page(self, channel: str, file: str) -> Json:
        readings = self.weather.catalog(channel, self.clock())
        edition = self.weather.playing({"channel": channel, "audio_file": file}, self.clock())
        if edition is None:
            return [readings]
        names = list(edition.variants)
        few = [*([names[0], names[-1]] if names else []), "weather-nobody.mp3"]
        sounds = [edition.audio.prefix + edition.variants[name] if name in edition.variants else None for name in few]
        return [readings, edition.on_air(), [sound and hashlib.sha256(sound).hexdigest() for sound in sounds]]

    async def ended(self, refresh) -> Json:  # noqa: ANN001
        """OCaml calls it a failure when nobody had a voice."""
        self.said, self.unvoiced = [], False
        try:
            done = await refresh
        except (ValueError, OSError, weather_audio.subprocess.SubprocessError):
            return "refused"
        return "refused" if self.unvoiced else done

    async def step(self, step: Step) -> Json:
        now, observe = self.clock() if (self.station.files / "clock").exists() else 0.0, ReportUse.OBSERVE
        match step:
            case ["weather", page]:
                async def fetch() -> bytes:
                    if not isinstance(page, str):
                        raise ValueError("nobody answers")
                    return page.encode()
                ended = await self.ended(self.weather.refresh(self, self.station.files, fetch=fetch))
                return [ended, *self.said]
            case ["traffic", body, str(date), str(age)]:
                async def ask(at) -> traffic.Report:  # noqa: ANN001
                    if not isinstance(body, str):
                        raise ValueError("nobody answers")
                    return traffic.parse(body.encode(), date, age, at())
                ended = await self.ended(self.traffic.refresh(self, self.station.files, fetch=ask))
                return [ended or sorted(self.said), 2.0 if self.traffic.plan else 15.0]
            case ["ask", str(channel), float(room)]:
                # The clock asks only for settings that a refresh has seen (RFC, stage 2).
                try:
                    same = self.traffic.home and traffic.read_plan(self.station.files) == self.traffic.plan
                except ValueError:
                    same = False
                if same:
                    self.traffic.fill(self.store, channel, now, room)
            case ["offer", str(channel), room]:
                return [self.clip(desk.fill(self.store, channel, now, room, use=observe))
                        for desk in (self.weather, self.traffic)]
            case ["page", str(channel), int(which)]:
                return self.page(channel, self.recorded[which] if which < len(self.recorded) else "weather-nobody.mp3")
            case ["plays", str(report), str(channel), float(at)]:
                self.played.append((report, channel, at))
            case ["write", str(name), str(text)]:
                (self.station.files / name).write_text(text)
            case ["lose"]:
                for name in self.recorded:
                    (self.station.audio / name).unlink(missing_ok=True)
            case _:
                raise AssertionError(step)
        return None


async def python_day(station: Station, address: str, steps: list[Step]) -> list[Json]:
    settings = SimpleNamespace(speech={}, **{f"{name}_timeout_seconds": 60 for name in (
        "tts_http", "dialogue_first_audio", "ffmpeg_encode", "local_tts")})
    in_time = asyncio.wait_for

    def seconds(_: str, path: Path) -> float | None:
        # As the station counts all other recordings. ffprobe would ask the file for its bit rate.
        return voices.python_says(path.read_bytes(), live=False)

    with (
        mock.patch.object(voice, "ELEVENLABS_BASE", f"{address}/v1/text-to-speech"),
        mock.patch.object(voice, "time", SimpleNamespace(time=lambda: voices.NOW)),
        mock.patch.object(voice, "shutil", SimpleNamespace(
            which=lambda name, **_: station.program(name) if name != "ffprobe" else None)),
        mock.patch.object(weather_audio, "probe_audio_duration", seconds),
        mock.patch.object(weather_audio, "time", SimpleNamespace(
            time=lambda: float((station.files / "clock").read_text()), monotonic=time.monotonic)),
        mock.patch.object(weather_audio, "asyncio", SimpleNamespace(
            create_subprocess_exec=asyncio.create_subprocess_exec, subprocess=asyncio.subprocess,
            to_thread=asyncio.to_thread, wait_for=lambda what, most: in_time(what, min(most, AGAIN)))),
    ):
        # It never speaks with the model that has the endings.
        air = Air(station, voice.VoiceSynthesizer(
            audio_dir=station.audio, voices_path=station.names, elevenlabs_key_file=station.key, voice_python=None,
            voice_model_dir=None, runtime_tts=None, base_path=station.folder, masc_port=8935,
            config=SimpleNamespace(station=settings, last_error=None, data_dir=station.folder)))
        return [await air.step(step) for step in steps]


def ocaml_day(driver: Driver, station: Station, address: str, steps: list[Step], *, soon: float = 60.0) -> list[Json]:
    settings = dict(
        folder=str(station.audio), log=str(station.log.path), names=str(station.names), key=str(station.key),
        address=address, workspace=str(station.folder), model=str(station.model), script="say_live.py", masc=None,
        python=station.program("preset"), say=None, ffmpeg=station.program("ffmpeg"), files=str(station.files),
        endings="weather_voice.py", soon=soon, again=AGAIN, first=60.0, whole=60.0)
    answer = driver.ask(["a day", settings, [step if step != ["lose"] else "lose" for step in steps]])
    if "ok" not in answer:
        raise AssertionError(answer)
    return answer["ok"]


@unittest.skipUnless(shutil.which(records.PROGRAM), f"{records.PROGRAM} is not built")
class BulletinsInOcaml(unittest.TestCase):
    def setUp(self) -> None:
        folder = tempfile.TemporaryDirectory()
        self.addCleanup(folder.cleanup)
        self.folder = Path(folder.name).resolve()
        self.driver = Driver(self.folder / "ocaml")
        self.addCleanup(self.driver.close)
        logging.disable(logging.WARNING)
        self.addCleanup(logging.disable, logging.NOTSET)
        rng = random.Random(68_000)
        sounds = {
            "good": voices.frame(rng, voices.LIVE) * 400, "whole": voices.frame(rng, PLAIN) * 60, "none": b"",
            "slow": voices.frame(rng, voices.LIVE) * 60, "noise": bytes(range(200)),
            "ending": voices.frame(rng, PLAIN) * 275}
        (self.folder / "sounds").mkdir()
        for name, sound in sounds.items():
            (self.folder / "sounds" / name).write_bytes(sound)

    def station(self, name: str) -> Station:
        return Station(self.folder / name, self.folder / "sounds")

    def test_the_same_reports_are_recorded_and_offered(self) -> None:
        rng, seen = random.Random(68_100), Counter[str]()
        for number in range(DAYS):
            self.live_through(f"day{number}", some_day(rng), seen)
        self.assertGreater(min(seen[name] for name in (
            "published", "with endings", "again", "for the country", "weather True", "weather False", "weather refused",
            "roads", "no roads", "roads refused", "weather offered", "roads offered", "page")), 8, seen)

    def live_through(self, name: str, steps: list[Step], seen: Counter[str]) -> None:
        python, ocaml = self.station(f"{name}-python"), self.station(f"{name}-ocaml")
        with python.service() as address:
            wanted = asyncio.run(python_day(python, address, steps))
        with ocaml.service() as address:
            said, _ = ocaml_day(self.driver, ocaml, address, steps)
        for number, (step, mine, theirs) in enumerate(zip(steps, said, wanted, strict=True)):
            with self.subTest(day=name, number=number, step=str(step)[:200]):
                self.assertEqual(mine, theirs)
            self.count(step, theirs, seen)
        with self.subTest(day=name):
            self.look_behind(python, ocaml)

    def look_behind(self, python: Station, ocaml: Station) -> None:
        # OCaml has the words for everybody ready before anybody speaks an ending. So it asks
        # for no endings when ffmpeg fails, and may have asked ffmpeg when Python had to stop.
        intro, endings = (lambda line: line.startswith("ffmpeg -nostdin")), (lambda line: line.startswith("endings"))
        theirs, mine = python.asked(), ocaml.asked()
        self.assertEqual([line for line in mine if not intro(line) and not endings(line)],
                         [line for line in theirs if not intro(line) and not endings(line)])
        self.assertLessEqual(set(filter(intro, theirs)), set(filter(intro, mine)))
        self.assertLessEqual(Counter(filter(endings, mine)), Counter(filter(endings, theirs)))
        # Python also leaves a recording in the folder that has another length than its size says.
        kept = {file: sound for file, sound in python.recordings().items()
                if not file.startswith("weather-") or self.right_length(sound)}
        self.assertEqual(sorted(ocaml.recordings()), sorted(kept))
        self.assertTrue(ocaml.recordings() == kept)

    def right_length(self, sound: bytes) -> bool:
        seconds = voices.python_says(sound, live=False)
        return seconds is not None and abs(seconds - len(sound) / 12_000) <= 0.1

    def count(self, step: Step, answer: Json, seen: Counter[str]) -> None:
        match step[0], answer:
            case "weather", [ended, *published]:
                seen[f"weather {ended}"] += 1
                for number, one in enumerate(published):
                    seen["published" if one else "too late"] += 1
                    if one:
                        endings = len(one[2][1]["endings"])
                        seen["with endings" if endings else "for the country"] += 1
                        seen["again"] += number > 0
            case "traffic", [ended, _]:
                seen["roads refused" if ended == "refused" else "roads" if ended else "no roads"] += 1
            case "offer", [report, roads]:
                seen["weather offered"] += report is not None
                seen["roads offered"] += roads is not None
            case "page", [_, _, _]:
                seen["page"] += 1

    def test_the_country_does_not_wait_for_its_cities(self) -> None:
        station, at = self.station("held"), datetime(2026, 12, 26, 9, 10, tzinfo=weather_kma.KST)
        page = reports.Page(random.Random(68_200), at)
        page.stations = [code for area in weather_kma.AREAS for code in area]
        start = [*written({**wants("main"), **plays(), **clock(at.timestamp()), "intro": "whole",
                           "voice": json.dumps({"kind": "good", "then": {}})})]
        steps: list[Step] = [
            *start, *written({"plan": json.dumps(WHOLE | {"held": True})}), ["weather", page.text()]]
        with station.service() as address:
            answers, warnings = ocaml_day(self.driver, station, address, steps, soon=0.2)
        [asked, first, *_, last] = answers[-1]
        self.assertEqual((asked, first[2][1]["endings"], warnings), (True, {}, []))
        self.assertNotIn(last[1]["words"], first[1]["words"])
        self.assertEqual(sum(reading["audio"] for reading in last[2][0]["readings"]), len(last[2][1]["endings"]))
        self.assertGreater(len(last[2][1]["endings"]), 12)
        page.at = at + timedelta(hours=1)
        page.headings = [f"<strong>기상실황표</strong>{page.at:%Y.%m.%d.%H}:00"]
        steps = [*start, *written({**clock(page.at.timestamp()), "plan": json.dumps(WHOLE | {"stops_at": 3})}),
                 ["weather", page.text()]]
        with station.service() as address:
            answers, warnings = ocaml_day(self.driver, station, address, steps)
        self.assertEqual(len(answers[-1][-1][2][1]["endings"]), 3)
        self.assertEqual(len(warnings), 1, warnings)

    def test_the_same_pauses_after_failures(self) -> None:
        self.assertEqual(self.driver.ask(["pauses", 40])["ok"],
                         [weather_desk.next_weather_retry_delay_s(failures) for failures in range(40)])


if __name__ == "__main__":
    unittest.main()
