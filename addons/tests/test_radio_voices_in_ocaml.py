"""What the radio's presenters say aloud, as Python (addons/radio/voice.py) and OCaml
(Radio_sounds and Radio_voices) handle it. A server and small programs on this
computer stand in for the voices. The words of a line say what each of them does."""
from __future__ import annotations

import asyncio
import base64
from collections import Counter
from collections.abc import Iterator
from concurrent.futures import ThreadPoolExecutor
import contextlib
from dataclasses import asdict, dataclass, field, replace
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer
import json
import os
from pathlib import Path
import random
import shutil
import sys
import tempfile
import threading
from types import SimpleNamespace
import unittest
import wave
from unittest import mock

try:
    import aiohttp
except ImportError as missing:
    raise unittest.SkipTest("aiohttp is not installed") from missing

HERE = Path(__file__).resolve().parent
sys.path[:0] = [str(HERE), str(HERE.parent), str(HERE.parent / "radio")]
import test_radio_store_in_ocaml as records  # noqa: E402
import local_voice  # noqa: E402
from models import SpeechProfile, StationConfig, VoiceRoute  # noqa: E402
from test_radio_briefs_in_ocaml import Driver  # noqa: E402
import voice  # noqa: E402

FILES = 1_500
LIVE = bytes((0xFF, 0xFB, 0x90, 0x00))
SLOW = bytes((0xFF, 0xF3, 0x84, 0xC0))
MONO = 0xC0

STORIES = 60
NOW = 1_800_000_000.0
FLASH, TURBO, RUNTIME, PRESET = "eleven_flash_v2_5", "eleven_v4_turbo", "runtime", "supertonic"
NUMBERS = {name: letter * 20 for name, letter in
           (("minseo", "A"), ("default", "B"), ("station", "C"), ("evening", "D"))}
LISTED = """Bad News            en_US    # Hello! My name is Bad News.
Eddy (한국어(대한민국)) ko_KR    # 안녕하세요. 제 이름은 Eddy입니다.
Kyoko               ja_JP    # こんにちは!
Samantha            en_GB    # Hello! My name is Samantha.
"""

type Json = dict[str, object] | list[object] | str | float | bool | None


def size(header: bytes) -> int:
    try:
        return voice._layer3_frame(header, 0, fixed=False)[0]
    except ValueError:
        return 40


def frame(rng: random.Random, header: bytes) -> bytes:
    """A frame with this header. Its sound is never the start of another."""
    return header + bytes(rng.randrange(0xF0) for _ in range(min(size(header) - 4, 60))).ljust(size(header) - 4, b"\0")


def header(rng: random.Random) -> bytes:
    kind = rng.random()
    if kind < 0.7:
        return LIVE[:3] + bytes((rng.choice((0, MONO)),))
    if kind < 0.97:
        layer = 0xE2 if rng.random() < 0.8 else 0xE4
        second = layer | rng.choice((0, 2, 3)) << 3 | rng.getrandbits(1)
        third = rng.randint(1, 14) << 4 | rng.randrange(3) << 2 | rng.getrandbits(1) << 1
        return bytes((0xFF, second, third, rng.choice((0, MONO))))
    return bytes((rng.choice((0xFF, 0xFF, 0xFE)), rng.getrandbits(8), rng.getrandbits(8), rng.getrandbits(8)))


def about_itself(rng: random.Random, first: bytes, frames: int, length: int) -> bytes:
    """A first frame that says how much follows, or something near it."""
    body = bytearray(frame(rng, first))
    mpeg_1, mono = first[1] & 0x18 == 0x18, first[3] >> 6 == 3
    at = 4 + ((17 if mono else 32) if mpeg_1 else (9 if mono else 17))
    if rng.random() < 0.3:
        at += 2
    flags = rng.choice((3, 3, 1, 2, 0, 7))
    said = rng.choice((b"Info", b"Xing", b"Xing", b"info")) + flags.to_bytes(4, "big")
    near = rng.choice((0, 0, 0, 0, 1, -1))
    if flags & 1:
        said += rng.choice((max(0, frames + near), frames, frames, 0)).to_bytes(4, "big")
    if flags & 2:
        said += rng.choice((max(0, length + len(body) + near), length + len(body), 0)).to_bytes(4, "big")
    body[at:at + len(said)] = said
    return bytes(body[:size(first)] if rng.random() < 0.9 else body)


def tag(rng: random.Random) -> bytes:
    version, flags, length = rng.choice((3, 4, 4)), rng.choice((0, 0x10)), rng.choice((0, 5, 200))
    sizes = bytes((length >> 21 & 0x7F, length >> 14 & 0x7F, length >> 7 & 0x7F, length & 0x7F))
    if rng.random() < 0.1:
        sizes = bytes((*sizes[:3], sizes[3] | 0x80))
    footer = 10 if version == 4 and flags else 0
    return b"ID3" + bytes((version, 0, flags)) + sizes + bytes(length + (footer if rng.random() < 0.9 else 0))


def recording(rng: random.Random) -> bytes:
    same = header(rng)
    frames = [frame(rng, same if rng.random() < 0.95 else header(rng)) for _ in range(rng.choice((0, 1, 2, 5, 9)))]
    sound = b"".join(frames)
    if rng.random() < 0.4:
        sound = about_itself(rng, same, len(frames), len(sound)) + sound
    if rng.random() < 0.3:
        sound = tag(rng) + sound
    if rng.random() < 0.3:
        sound += rng.choice((b"TAG", b"TAG", b"tag")) + bytes(rng.choice((125, 125, 124, 126)))
    if rng.random() < 0.15:
        sound = sound[:rng.randrange(len(sound) + 1)]
    return sound


def python_says(audio: bytes, live: bool) -> float | None:
    try:
        return voice._mp3_frame_duration(audio, fixed=live)
    except ValueError:
        return None


# -- Who stands in for the voices. --

FFMPEG = """#!/bin/sh
for into; do :; done
before= strictly= heard= from=
for word; do
  case "$before" in -i) from=$word ;; -af) heard=$word ;; esac
  [ "$word" = -xerror ] && strictly=" strictly"
  before=$word
done
echo "ffmpeg ${from##*.} $heard$strictly" >> "@LOG@"
if grep -q BROKEN "$from"; then echo "cannot read it" >&2; exit 1; fi
cat "$from" > "$into"
"""
# Says what the words tell it after its own name.
SPEAKS = """#!/bin/sh
words=$(cat)
if [ "@NAME@" = masc ]; then
  [ "$1" = voice-render ] && [ "$2" = --status-fd ] && [ "$3" -gt 2 ] || exit 2
  status=$3
  shift 3
  echo "masc voice-render --status-fd FD $* | $words" >> "@LOG@"
else
  echo "@NAME@ $* | $words" >> "@LOG@"
fi
kind=${words#*@NAME@=}
kind=${kind%% *}
case "$kind" in
  provider_*|http_*|invalid_audio|empty_audio|server_not_running|private_detail)
    echo "private detail provider_http_503" >&2
    printf %s "$kind" > "/dev/fd/$status"
    cat "@SOUNDS@/good"
    if [ "$kind" = provider_http_402 ]; then exit 2; fi
    exit 1;;
esac
if [ "$kind" = fails ]; then echo "no voice today" >&2; exit 3; fi
cat "@SOUNDS@/$kind"
"""
SAY = """#!/bin/sh
if [ "$2" = "?" ]; then
  echo "say lists" >> "@LOG@"
  cat "@SOUNDS@/listed"
  exit 0
fi
words=$(cat)
echo "say $1 $2 $3 $5 $6 | $words" >> "@LOG@"
kind=${words#*say=}
kind=${kind%% *}
if [ "$kind" = fails ]; then exit 1; fi
cat "@SOUNDS@/$kind" > "$4"
"""


def told(words: str, name: str) -> str:
    return words.split(f"{name}=", 1)[1].split(" ", 1)[0]


def written(value: Json) -> str:
    return json.dumps(value, ensure_ascii=False, sort_keys=True, separators=(",", ":"))


class Log:
    """Whoever is asked for a voice writes it down here."""

    def __init__(self, path: Path) -> None:
        self.path = path

    def write(self, line: str) -> None:
        with self.path.open("a", encoding="utf-8") as to:
            to.write(line + "\n")

    def lines(self) -> list[str]:
        return self.path.read_text(encoding="utf-8").splitlines() if self.path.exists() else []


class Service(BaseHTTPRequestHandler):
    """The voice service."""

    protocol_version = "HTTP/1.1"
    server: Services

    def do_POST(self) -> None:
        body = json.loads(self.rfile.read(int(self.headers["Content-Length"])))
        asked = [self.headers[name] for name in ("xi-api-key", "content-type", "accept")]
        self.server.log.write(f"eleven {self.path} {asked} {written(body)}")
        status, _, wait = told(body["text"], "eleven").partition(":")
        cut = status == "cut"
        if status == "stall":
            # The client ends the request when the first sound is overdue.
            self.connection.settimeout(4)
            self.close_connection = True
            try:
                self.connection.recv(1)
            except OSError:
                pass
            return
        if status == "no_voice":
            status = "404"
            sound = b'{"detail":{"status":"voice_not_found"}}'
        elif status == "invalid_key":
            status = "401"
            sound = b'{"detail":{"status":"invalid_api_key","message":"private message"}}'
        else:
            sound = (self.server.sounds / ("good" if cut else status)).read_bytes() if not status.isdigit() else b"{}"
        self.send_response(int(status) if status.isdigit() else 200)
        self.send_header("Content-Length", str(len(sound) + cut))
        self.send_header("Connection", "close")
        if wait:
            self.send_header("Retry-After", wait)
        self.end_headers()
        self.wfile.write(sound)
        self.close_connection = True

    def log_message(self, *_: object) -> None:
        pass


class Services(ThreadingHTTPServer):
    daemon_threads = True
    log: Log
    sounds: Path


class Conversation:
    """A WebSocket of the voice service, for Python."""

    def __init__(self, log: Log, frames: list[str | None]) -> None:
        self.log, self.frames = log, frames
        # Like aiohttp, a socket that has not received a close frame has no code.
        self.close_code: int | None = None

    async def __aenter__(self) -> Conversation:
        return self

    async def __aexit__(self, *_: object) -> None:
        pass

    async def send_json(self, message: Json) -> None:
        self.log.write(f"says {written(message)}")

    async def __aiter__(self):  # noqa: ANN204
        for frame in self.frames:
            if frame is None:
                await asyncio.Event().wait()
            yield aiohttp.WSMessage(aiohttp.WSMsgType.TEXT, frame, "")


# -- What happens at a station. --


@dataclass(slots=True)
class Line:
    speaker: str
    words: str
    about: str
    language: str
    timing: str
    live: str | None
    speech: dict[str, list[list[str | None]]] | str | None
    frames: list[str | None] | None
    until: int = 1_000
    first: float = 60.0
    whole: float = 60.0


@dataclass(slots=True)
class Story:
    lines: list[Line] = field(default_factory=list)
    names: dict[str, Json] | None = None
    key: str | None = "a secret"
    missing: tuple[str, ...] = ()


def turbo_frames(rng: random.Random, sounds: dict[str, bytes]) -> list[str | None] | None:
    kind = rng.choice(("good", "good", "good", "slow", "noise", "ends", "error", "text", "digits", "number", "closed"))
    if kind == "closed":
        return None
    sound = sounds.get(kind, sounds["good"])
    middle = rng.randrange(len(sound))
    parts: list[Json] = [{"audio": base64.b64encode(part).decode(), "is_final": False}
                         for part in (b"", sound[:middle], sound[middle:])]
    parts.append({"is_final": True, "audio": None} if rng.random() < 0.5 else {"is_final": True})
    match kind:
        case "ends":
            parts.pop()
        case "error":
            parts.insert(2, {"error": "voice_not_found", "message": "no such voice", "code": 1008})
        case "digits":
            parts.insert(2, {"audio": "%%%"})
        case "number":
            parts.insert(2, {"audio": 5})
    said = [json.dumps(part) for part in parts]
    return [*said[:2], "no JSON", *said[2:]] if kind == "text" else said


def some_line(rng: random.Random, sounds: dict[str, bytes], speeches: dict[str, dict | None], live: str | None,
              last: bool) -> Line:
    kinds = {
        "eleven": rng.choice(("good", "good", "good", "slow", "noise", "broken", "small", "none", "cut", "400", "404",
                              "401", "429:60", "429:4000", "503", "500:soon", *(("429:5",) if last else ()))),
        "masc": rng.choice(("good", "good", "slow", "noise", "broken", "none", "fails")),
        "preset": rng.choice(("sound", "sound", "sound-broken", "none", "fails")),
        "say": rng.choice(("sound", "sound", "sound-broken", "fails")),
    }
    recorded = rng.random() < 0.2
    speaker = "station" if recorded else rng.choice(list(speeches))
    if recorded and kinds["eleven"] == "cut":
        kinds["eleven"] = "good"
    does = (f"{name}={kind}" for name, kind in kinds.items())
    return Line(
        speaker=speaker,
        words=" ".join((f"오늘의 {rng.randrange(100)}번째 소식", *does, "끝.")),
        about=rng.choice(("", "panel:7", "weather")),
        language=rng.choice(("ko", "ko-KR", "en_US", "en-GB", "en-AU", "JA", "xx", "kor")),
        timing=rng.choice(("NORMAL", "QUESTION", "REPLY", "BACKCHANNEL", "BACKCHANNEL", "PICKUP", "CLOSING")),
        live=live, speech="recorded" if recorded else speeches[speaker], frames=turbo_frames(rng, sounds))


def some_story(rng: random.Random, sounds: dict[str, bytes]) -> Story:
    def routes(most: int) -> list[list[str | None]]:
        return [list(route) for route in rng.sample((
            (FLASH, None), (FLASH, "evening"), (TURBO, None), (TURBO, "evening"), (TURBO, "nobody"),
            (RUNTIME, None), (PRESET, None), (PRESET, "M3")), rng.randint(1, most))]

    live = rng.choice((FLASH, TURBO, RUNTIME, PRESET))
    speeches: dict[str, dict | None] = {"minseo": None, "하늘": None, "default": None}
    for speaker in speeches:
        if rng.random() < 0.6:
            speeches[speaker] = {"models": routes(3), "short": routes(2) if rng.random() < 0.5 else []}
    count = rng.randint(3, 5)
    story = Story(names={name: number for name, number in NUMBERS.items() if rng.random() < 0.8})
    for place in range(count):
        if story.lines and rng.random() < 0.2:
            story.lines.append(rng.choice(story.lines))
            continue
        line = some_line(rng, sounds, speeches, live, place == count - 1)
        if rng.random() < 0.15:
            line.until = rng.randint(0, 6)
        story.lines.append(line)
        if rng.random() < 0.1:
            # Now every voice of this speaker rests, and the first recording is still there.
            nobody = "그다음 소식 eleven=503 masc=fails preset=fails say=fails 끝."
            story.lines += [replace(line, words=nobody, frames=None), line]
    if rng.random() < 0.3 and story.names is not None:
        story.names |= {"minseo": rng.choice((7, "short", "has a blank in it", f" {'E' * 20} ")), "": "F" * 20}
    if rng.random() < 0.1:
        story.names = None
    if rng.random() < 0.15:
        story.key = rng.choice((None, "", " another \n"))
    story.missing = tuple(name for name in ("ffmpeg", "say", "preset") if rng.random() < 0.15)
    return story


class Station:
    """The same station, once for Python and once for OCaml."""

    def __init__(self, folder: Path, sounds: Path, story: Story) -> None:
        self.folder, self.sounds, self.story = folder, sounds, story
        self.audio, self.programs, self.model = folder / "audio", folder / "programs", folder / "model"
        for made in (folder, self.audio, self.programs, self.model):
            made.mkdir(mode=0o700)
        self.log = Log(folder / "log")
        texts = {"ffmpeg": FFMPEG, "masc": SPEAKS, "preset": SPEAKS, "say": SAY}
        for name, script in texts.items():
            if name not in story.missing:
                path = self.programs / name
                path.write_text(script.replace("@NAME@", name).replace("@LOG@", str(self.log.path))
                                .replace("@SOUNDS@", str(sounds)), encoding="utf-8")
                path.chmod(0o700)
        self.names = self.kept("voices.json", None if story.names is None else json.dumps(story.names))
        self.key = self.kept("key", story.key)

    def kept(self, name: str, text: str | None) -> Path:
        path = self.folder / name
        if text is not None:
            path.write_text(text, encoding="utf-8")
            path.chmod(0o600)
        return path

    def program(self, name: str) -> str | None:
        return None if name in self.story.missing else str(self.programs / name)

    @contextlib.contextmanager
    def service(self) -> Iterator[str]:
        with Services(("127.0.0.1", 0), Service) as server:
            server.log, server.sounds = self.log, self.sounds
            serving = threading.Thread(target=server.serve_forever, kwargs={"poll_interval": 0.01})
            serving.start()
            try:
                yield f"http://127.0.0.1:{server.server_address[1]}"
            finally:
                server.shutdown()
                serving.join()

    def recordings(self) -> dict[str, bytes]:
        return {path.name: path.read_bytes() for path in self.audio.iterdir()}

    def asked(self) -> list[str]:
        return [line.replace(str(self.folder), "") for line in self.log.lines()]


SCRIPT = str(HERE.parent / "radio" / "say_live.py")


async def python_reads(station: Station, address: str) -> list[Json]:
    settings = SimpleNamespace(speech={}, **{f"{name}_timeout_seconds": 60 for name in (
        "tts_http", "dialogue_first_audio", "ffmpeg_encode", "local_tts")})
    config = SimpleNamespace(station=settings, last_error=None, data_dir=station.folder)
    options = dict(
        audio_dir=station.audio, voices_path=station.names, elevenlabs_key_file=station.key,
        voice_python=station.program("preset"), voice_model_dir=station.model, runtime_tts=station.program("masc"),
        base_path=station.folder, masc_port=8935)
    live = station.story.lines[0].live
    recorded = voice.VoiceSynthesizer(**options, config=config)
    talking = voice.DialogueVoices(config, live, **options)
    frames: list[str | None] | None = None

    def connect(_: object, url: str, *, headers: dict[str, str]) -> Conversation:
        if frames is None:
            raise aiohttp.ClientConnectionError("closed")
        station.log.write(f"turbo {url} {headers['xi-api-key']}")
        return Conversation(station.log, frames)

    def rests() -> dict[object, float]:
        clients = {"recorded": recorded, **talking.clients}
        return {(name, kind): getattr(client, kind) for name, client in clients.items()
                for kind in ("_cooldown_until", "_runtime_cooldown_until")}

    def which(name: str, **_: object) -> str | None:
        return station.program(name) if name != "ffprobe" else None

    said: list[Json] = []
    with (
        mock.patch.object(voice, "ELEVENLABS_BASE", f"{address}/v1/text-to-speech"),
        mock.patch.object(voice, "time", SimpleNamespace(time=lambda: NOW)),
        mock.patch.object(voice, "shutil", SimpleNamespace(which=which)),
        mock.patch.object(aiohttp.ClientSession, "ws_connect", connect),
    ):
        recorded = voice.VoiceSynthesizer(**options, config=config)
        talking = voice.DialogueVoices(config, live, **options)
        for line in station.story.lines:
            frames, before, talking.last_unvoiced_at = line.frames, rests(), None
            settings.tts_http_timeout_seconds = line.whole
            settings.dialogue_first_audio_timeout_seconds = line.first
            if isinstance(line.speech, dict):
                settings.speech[line.speaker] = SpeechProfile(
                    models=tuple(VoiceRoute(*route) for route in line.speech["models"]),
                    backchannel_models=tuple(VoiceRoute(*route) for route in line.speech["short"]))
            how = dict(key=line.about, language=line.language, timing=voice.SpeechTiming[line.timing],
                       eligible=lambda line=line: len(station.log.lines()) < line.until)
            name, seconds = await (recorded if line.speech == "recorded" else talking).synthesize(
                line.speaker, line.words, **how)
            silent: Json = "unvoiced" if talking.last_unvoiced_at else None
            rested = sorted(until - NOW for one, until in rests().items() if until and until != before.get(one))
            said.append([[name, seconds] if name else silent, rested])
    return said


def ocaml_reads(driver: Driver, station: Station, address: str) -> list[Json]:
    settings = dict(
        folder=str(station.audio), log=str(station.log.path), names=str(station.names), key=str(station.key),
        address=address, workspace=str(station.folder), model=str(station.model), script=SCRIPT,
        masc=station.program("masc"), python=station.program("preset"), say=station.program("say"),
        ffmpeg=station.program("ffmpeg"))
    answer = driver.ask(["read aloud", settings, [asdict(line) for line in station.story.lines]])
    if "ok" not in answer:
        raise AssertionError(answer)
    return answer["ok"]


def tag_of_nothing() -> bytes:
    return b"ID3" + bytes((4, 0, 0, 0, 0, 0, 0))


def python_tones(folder: Path, ffmpeg: str, question: str, lengths: list[float]) -> list[Json]:
    chime = voice.DialogueChime.prepare(ffmpeg)
    if chime:
        chime.publish(folder, question)
    tone = voice.HandoverTone.prepare(ffmpeg)
    cuts = [tone.excerpt(length) for length in lengths] if tone else []
    return [[chime.segment_id(question), chime.filename(question), chime.duration] if chime else None,
            [[tone.publish(folder, cut.audio), cut.duration] for cut in cuts] if tone else None]


@unittest.skipUnless(shutil.which(records.PROGRAM), f"{records.PROGRAM} is not built")
class VoicesInOcaml(unittest.TestCase):
    def setUp(self) -> None:
        folder = tempfile.TemporaryDirectory()
        self.addCleanup(folder.cleanup)
        self.folder = Path(folder.name).resolve()
        self.driver = Driver(self.folder / "ocaml")
        self.addCleanup(self.driver.close)

    def test_local_models_with_one_voice_name_are_separate_routes(self) -> None:
        station = Station(self.folder / "studio", self.folder, Story(names={}, key=None))
        settings = station.kept("station.toml", """
[participants]
hosts = ["dj"]
[local_voices.offline]
version = "v1"
voices = { day = "Morning" }
[local_voices.onsite]
version = "v2"
voices = { day = "Afternoon" }
[participants.speech.dj]
models = [{model = "offline", voice = "day"}, {model = "onsite", voice = "day"}]
""")
        config = StationConfig.load(settings)
        engine = config.local_voices["onsite"]
        equipment = dict(folder=str(station.audio), log=str(station.log.path), names=str(station.names),
                         key=None, address="", workspace=str(station.folder), model=str(station.model),
                         script=SCRIPT, masc=None, python=None, say=None, ffmpeg=station.program("ffmpeg"),
                         station=str(settings), most=1048576, live=None, local_directory=str(station.folder))
        line = Line("dj", "반갑습니다.", "", "ko", "NORMAL", None, "station", None)
        status = ["radio_voices", {"action": "status"}]
        read = ["broadcast", asdict(line)]
        said = []
        pcm = b"\x02\x00\xfe\xff" * 3000

        def render(voice, words, language):
            said.append((voice, words, language))
            return 24000, pcm

        def available(answer):
            return {m["model"]: m["available"] for m in answer["ok"]["models"]}

        with local_voice.reserve_model(station.folder, "onsite") as slot, local_voice.listener(slot, engine) as server:
            server.settimeout(6)

            def answer_one():
                conn, _ = server.accept()
                with conn:
                    local_voice.serve_request(conn, "onsite", engine, render)

            with ThreadPoolExecutor(max_workers=1) as caller:
                rendering = caller.submit(answer_one)
                result = self.driver.ask(["visit", equipment, [status, read, read]])
                rendering.result(timeout=7)
            page, first, repeated = result["ok"]
            self.assertIs(available(page)["offline"], False)
            self.assertIs(available(page)["onsite"], True)
            self.assertEqual(said, [("day", line.words, line.language)])
            failure = {"by": "engine", "why": "endpoint_unavailable", "rest": None}
            self.assertEqual(first[1], [failure])
            self.assertEqual(repeated[1], [failure])
            self.assertEqual(first[0], repeated[0])
            name, _seconds = first[0]
            # The test encoder copies its input unchanged, so we can inspect the WAV.
            with wave.open(str(station.audio / name), "rb") as source:
                self.assertEqual((source.getnchannels(), source.getsampwidth(), source.getframerate()), (1, 2, 24000))
                self.assertEqual(source.readframes(source.getnframes()), pcm)
            original = settings.read_text()
            settings.write_text(original.replace('"v2"', '"v3"'))
            stale, = self.driver.ask(["visit", equipment, [status]])["ok"]
            self.assertIs(available(stale)["onsite"], False)
            settings.write_text(original)
        stopped, = self.driver.ask(["visit", equipment, [status]])["ok"]
        self.assertIs(available(stopped)["onsite"], False)

    def test_the_same_recordings_are_whole_and_as_long(self) -> None:
        rng, seen = random.Random(63_000), Counter[str]()
        file = self.folder / "voice.mp3"
        for number in range(FILES):
            audio, live = recording(rng), rng.random() < 0.5
            file.write_bytes(audio)
            wanted = python_says(audio, live)
            with self.subTest(number=number, live=live, audio=audio[:60].hex()):
                self.assertEqual(self.driver.ask(["how long", live, str(file)]).get("ok"), wanted)
            told = any(word in audio for word in (b"Info", b"Xing"))
            seen[f"{'whole' if wanted else 'refused'}{', says' if told else ''}{', live' if live else ''}"] += 1
        self.assertGreater(min(seen.values()), 30, seen)
        self.assertEqual(len(seen), 8, seen)

    def sounds(self, rng: random.Random) -> dict[str, bytes]:
        """What the voices can give, and the files in which their programs find it."""
        good = frame(rng, LIVE) * 3
        sounds = {
            "good": good, "slow": frame(rng, SLOW) * 2, "noise": bytes(range(200)),
            "broken": good.replace(good[40:46], b"BROKEN"), "small": good[:10], "none": b"",
            "sound": b"RIFF" + bytes(range(256)) * 200, "sound-broken": b"RIFF BROKEN" + bytes(200),
            "listed": LISTED.encode(),
        }
        (self.folder / "sounds").mkdir()
        for name, sound in sounds.items():
            (self.folder / "sounds" / name).write_bytes(sound)
        return sounds

    def test_the_same_voices_are_asked_and_give_the_same_recordings(self) -> None:
        rng, seen = random.Random(63_100), Counter[str]()
        sounds = self.sounds(rng)
        for number in range(STORIES):
            self.tell(some_story(rng, sounds), f"{number}", seen)
        self.assertGreater(min(seen[name] for name in (
            "read", "again", "unvoiced", "withdrawn", "paid", "flash", "turbo", "masc", "preset", "system")), 3, seen)

    def test_a_service_that_goes_quiet_loses_its_turn_and_a_recording_in_use_stays_young(self) -> None:
        self.sounds(random.Random(63_200))
        line = Line("minseo", "첫 소식 masc=good 끝.", "", "ko", "NORMAL", TURBO, None,
                    [json.dumps({"audio": ""}), None], first=0.2)
        station = Station(self.folder / "quiet", self.folder / "sounds", Story([line], dict(NUMBERS)))
        [[[name, _], [failure]]] = ocaml_reads(self.driver, station, "http://127.0.0.1:1")
        self.assertEqual((failure["by"], failure["rest"]), ("turbo", 120))
        recording = station.audio / name
        os.utime(recording, (0, 0))
        asked = station.asked()
        [[again, failures]] = ocaml_reads(self.driver, station, "http://127.0.0.1:1")
        self.assertEqual((again[0], failures, station.asked()), (name, [], asked))
        self.assertGreater(recording.stat().st_mtime, NOW / 2)

    def test_a_recording_that_is_cut_short_leaves_no_files(self) -> None:
        made, log, ffmpeg = self.folder / "made", self.folder / "log", self.folder / "ffmpeg"
        made.mkdir()
        ffmpeg.write_text(f'#!/bin/sh\necho started >> "{log}"\nexec sleep 60\n', encoding="utf-8")
        ffmpeg.chmod(0o700)
        answer = self.driver.ask(["cut short", str(made), str(log), str(ffmpeg)])
        self.assertEqual((answer, list(made.iterdir())), ({"ok": "cancelled"}, []))

    def test_the_same_tones_are_made_and_cut_alike(self) -> None:
        rng, question = random.Random(63_300), "앞 질문"
        whole = frame(rng, LIVE) * 40
        lengths = [0.0, 0.03, 0.06, 0.5, 1.0, 1.05, 60.0, rng.random()]
        for name, sound in {"whole": whole, "tagged": tag_of_nothing() + whole, "slow": frame(rng, SLOW) * 40,
                            "cut": whole[:-1], "short": whole[:size(LIVE)], "none": b""}.items():
            with self.subTest(sound=name):
                # A tone with a tag is refused before anybody cuts it.
                self.make_tones(name, sound, question, [] if name == "tagged" else lengths)

    def test_music_that_others_could_change_is_not_kept(self) -> None:
        sound, ffmpeg, folder = (self.folder / name for name in ("sound", "ffmpeg", "open"))
        sound.write_bytes(frame(random.Random(63_400), LIVE) * 40)
        ffmpeg.write_text(f'#!/bin/sh\ncat "{sound}"\n', encoding="utf-8")
        ffmpeg.chmod(0o700)
        folder.mkdir()
        folder.chmod(0o777)
        # The Python station plays from such a folder. This one reads none of its files.
        _, said = self.driver.ask(["tones", str(folder), str(ffmpeg), "앞 질문", [1.0]])["ok"]
        self.assertEqual(list(said), ["refused"])

    def make_tones(self, name: str, sound: bytes, question: str, lengths: list[float]) -> None:
        said, answers = [], []
        (self.folder / name).write_bytes(sound)
        for side in ("python", "ocaml"):
            folder, log = self.folder / f"{name}-{side}", self.folder / f"{name}-{side}.log"
            folder.mkdir(mode=0o700)
            ffmpeg = self.folder / f"{name}-{side}-ffmpeg"
            ffmpeg.write_text(f'#!/bin/sh\necho "$*" >> "{log}"\ncat "{self.folder / name}"\n', encoding="utf-8")
            ffmpeg.chmod(0o700)
            if side == "python":
                answers.append(python_tones(folder, str(ffmpeg), question, lengths))
            else:
                answer = self.driver.ask(["tones", str(folder), str(ffmpeg), question, lengths])
                answers.append([one.get("ok") for one in answer["ok"]])
            said.append((log.read_text(encoding="utf-8"), {path.name: path.read_bytes() for path in folder.iterdir()}))
        self.assertEqual(answers[1], answers[0])
        self.assertEqual(said[1], said[0])
        for path in (self.folder / f"{name}-ocaml").iterdir():
            for changed in (False, True):
                if changed:
                    path.write_bytes(path.read_bytes() + b"x")
                self.assertEqual(self.driver.ask(["is a handover", str(path.parent), path.name])["ok"],
                                 voice.HandoverTone.available(path.parent, path.name))

    def tell(self, story: Story, name: str, seen: Counter[str]) -> None:
        python = Station(self.folder / f"{name}-python", self.folder / "sounds", story)
        ocaml = Station(self.folder / f"{name}-ocaml", self.folder / "sounds", story)
        with python.service() as address:
            wanted = asyncio.run(python_reads(python, address))
        with ocaml.service() as address:
            answers = ocaml_reads(self.driver, ocaml, address)
        heard: set[str] = set()
        for place, (line, (outcome, failures), (expected, rests)) in enumerate(
                zip(story.lines, answers, wanted, strict=True)):
            with self.subTest(story=name, place=place, line=line, failures=failures):
                self.assertEqual(outcome if isinstance(outcome, list) else None,
                                 expected if isinstance(expected, list) else None)
                self.assertEqual(sorted(one["rest"] for one in failures if one["rest"] is not None), rests)
                if line.speech != "recorded":
                    self.assertEqual(outcome == "unvoiced", expected == "unvoiced")
            seen.update(one["by"] for one in failures)
            if isinstance(outcome, list):
                seen["again" if outcome[0] in heard else "read"] += 1
                heard.add(outcome[0])
            else:
                seen[outcome] += 1
        with self.subTest(story=name):
            self.assertEqual(ocaml.asked(), python.asked())
            self.assertEqual(ocaml.recordings(), python.recordings())


if __name__ == "__main__":
    unittest.main()
