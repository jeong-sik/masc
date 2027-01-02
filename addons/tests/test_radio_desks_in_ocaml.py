"""Compare operator visits through the worker and through the OCaml desks.

Both editors use the published host protocol. Compare them with calls
to the desks directly. The process that renders the previews uses the
local programs and server of test_radio_voices_in_ocaml.
"""
from __future__ import annotations

import asyncio
from collections import Counter
from contextlib import closing
import fcntl
import hashlib
import json
import os
from pathlib import Path
import random
import shutil
import sys
import tempfile
from types import SimpleNamespace
import unittest
from unittest import mock

HERE = Path(__file__).resolve().parent
sys.path[:0] = [str(HERE), str(HERE.parent), str(HERE.parent / "radio")]
import test_radio_voices_in_ocaml as voices  # noqa: E402  Skips this file without aiohttp.
import aiohttp  # noqa: E402
import test_radio_edits_in_ocaml as edits  # noqa: E402
import test_radio_station_in_ocaml as stations  # noqa: E402
import test_radio_store_in_ocaml as records  # noqa: E402
from inputs import Refusal  # noqa: E402
from models import SHOW_TEXT_LIMITS, LiveConfig, SpeechProfile  # noqa: E402
from radio_station_reference import reference as station_reference  # noqa: E402
from store import RadioStore  # noqa: E402
from test_radio_briefs_in_ocaml import Driver  # noqa: E402
import tomllib  # noqa: E402
import voice  # noqa: E402
from voice_desk import VoiceDesk  # noqa: E402
from air import AirEngine, LocalPlayback  # noqa: E402
from radio_mcp import frame_bytes, response, tool_result  # noqa: E402
from search import TrackSearcher  # noqa: E402
from stdio_decider import ExchangeFailure  # noqa: E402
from test_radio_station_in_ocaml import SOURCE, TIMETABLE  # noqa: E402
from voice import VoiceSynthesizer  # noqa: E402
from worker import RadioWorker, StationHost  # noqa: E402

type Json = voices.Json
type Step = list[Json] | str

VISITS = 60
ENVELOPE = 4096
LAST = "the last"
STATUS: Json = {"action": "status"}
SETTING_KIND = {bool: "boolean", int: "integer", str: "text"}
ROUTES: tuple[Json, ...] = (
    "supertonic", "runtime", "eleven_flash_v2_5", {"model": "eleven_flash_v2_5", "voice": "default"},
    {"model": "eleven_flash_v2_5", "voice": "warm"}, {"model": "eleven_v4_turbo"},
    {"model": "eleven_v4_turbo", "voice": "warm"}, {"model": "eleven_v4_turbo", "voice": "nobody"},
    {"model": "runtime"}, {"model": "supertonic", "voice": "M3"}, {"model": "studio-box", "voice": "low"},
    {"model": "studio-box"}, {"model": "runtime", "voice": "warm"}, "no-such-model")
WRONG: tuple[Json, ...] = (
    {}, {"action": "sing"}, {"action": "status", "speaker": "sangsu"}, {"action": "save"}, {"action": 5},
    {"action": "preview_result", "preview_id": "0" * 64}, {"action": "preview_result", "preview_id": "short"},
    {"action": "save", "revision": "0" * 64, "speaker": "sangsu", "profile": {},
     "values": [{"key": "name", "text": "b"}]})
WRONG_PREVIEWS: tuple[dict[str, Json], ...] = (
    {"speaker": "nobody"}, {"route": {"model": "studio-box"}}, {"route": "no-such-model"}, {"text": "소식 " * 40},
    {"text": "[크게] 안녕"}, {"allow_paid": 1}, {"backchannel": "yes"}, {"loud": True}, {"revision": "0" * 64},
    {"route": "runtime"}, {"route": {"model": "eleven_v4_turbo", "voice": "nobody"}, "allow_paid": True})
PROGRAMMES: Json = {"action": "programmes"}
HERE: dict[str, Json] = {"channel": "main", "start_hour": 8}
TITLE: Json = {"key": "title", "text": "새 아침"}
NINE: list[Json] = [{"key": "start_hour", "hour": 9}, {"key": "end_hour", "hour": 10}]
WRONG_PROGRAMMES: tuple[Json, ...] = (
    [], ["main"], [HERE], [{"channel": "main"}], [{**HERE, "remove": False}], [{"channel": "main", "remove": True}],
    [{**HERE, "values": [TITLE], "remove": True}], [{**HERE, "values": [TITLE], "remove": False}],
    [{**HERE, "values": [TITLE]}, {**HERE, "remove": True}], [{**HERE, "values": []}], [{**HERE, "values": ["title"]}],
    [{**HERE, "values": [TITLE], "title": "아침"}], [{"start_hour": 8, "values": [TITLE]}],
    *([{**HERE, "values": [TITLE], **wrong}] for wrong in (
        {"channel": "nowhere"}, {"channel": 5}, {"start_hour": 9}, {"start_hour": "8"})),
    *([{"channel": "main", "values": values}] for values in (
        [TITLE], NINE, [*NINE, {"key": "title", "text": ""}], [*NINE, TITLE, TITLE],
        [{"key": "start_hour", "hour": 8}, {"key": "end_hour", "hour": 10}, TITLE])),
    *([{**HERE, "values": [value]}] for value in (
        {"key": "title"}, {"key": "title", "text": 5}, {"key": "title", "text": ""}, {"key": "title", "text": "x" * 121},
        {"key": "title", "names": ["sangsu"]}, {"key": "title", "text": "a", "names": []}, {"key": "title", "hour": 8},
        {"key": "panelists", "text": "sangsu"}, {"key": "panelists", "names": [5]}, {"key": "host", "text": "two..dots"},
        {"key": "start_hour", "text": "7"}, {"key": "start_hour", "hour": 9}, {"key": "end_hour", "hour": True},
        {"key": "end_hour", "hour": 25}, {"key": "format", "text": "reading"}, {"text": "이름 없음"})))
WRONG_VALUES: tuple[Json, ...] = (
    [], [{"key": "name"}], [{"key": "name", "text": "둘", "integer": 2}], [{"text": "이름 없음"}], ["name"],
    [{"key": "name", "text": 5}], [{"key": "name", "boolean": True}], [{"key": "name", "size": 5}],
    [{"key": "pre_break_seconds", "integer": 40.5}], [{"key": "song_cooldown_hours", "integer": 2**53}],
    [{"key": "channels", "text": "x"}])


# -- What the operator finds. --


def station_file(rng: random.Random) -> tuple[edits.Document, str]:
    """One line for each setting, with comments that edits must preserve."""
    document = edits.some_station(rng)
    settings, participants = document["station"], document["participants"]
    assert isinstance(settings, dict) and isinstance(participants, dict)
    settings.setdefault("name", "연습 방송국")
    for key in [key for key in settings if key.endswith("_timeout_seconds")]:
        # Nobody waits here for a voice that is slow because the computer is busy.
        del settings[key]
    speech = station_reference(document).speech
    parts = [f"{key} = {stations.toml(value)}\n" for key, value in document.items()
             if key not in ("station", "participants", "channels", "shows")]
    parts.append("# the station\n[station]\n")
    parts += [f"{key} = {stations.toml(value)} # {key}\n" for key, value in settings.items()]
    parts.append("\n[participants]\n")
    parts += [f"{key} = {stations.toml(value)}\n" for key, value in participants.items() if key != "speech"]
    for who, profile in speech.items():
        lines = "".join(f"{key} = {stations.toml(value)}\n" for key, value in profile.document().items())
        parts.append(f'\n# how {who} speaks\n[participants.speech."{who}"]\n{lines}')
    parts += [timetable(rng, "shows", show) for show in document.get("shows", [])]
    for channel in document.get("channels", []):
        about = "".join(f"{key} = {stations.toml(value)}\n" for key, value in channel.items() if key != "shows")
        parts.append(f"\n# a channel\n[[channels]]\n{about}")
        parts += [timetable(rng, "channels.shows", show) for show in channel["shows"]]
    return document, "".join(parts)


def timetable(rng: random.Random, header: str, show: dict[str, Json]) -> str:
    """A programme below its own header, with a panel that can take several lines."""
    text = f"\n  # {show['title']}\n  [[{header}]]\n"
    for key, value in show.items():
        if isinstance(value, list) and value and rng.random() < 0.5:
            written = "[\n" + "".join(f"    {stations.toml(name)}, # ]\n" for name in value) + "  ]"
        else:
            written = stations.toml(value)
        text += f"  {key} = {written} # {key}\n"
    return text


def some_numbers(rng: random.Random) -> dict[str, Json]:
    names = {name: letter * 20 for name, letter in zip(
        (*stations.KEEPERS, "warm", "default", "bad name", "two..dots", " blanks "), "ABCDEFGHIJKLM", strict=True)}
    numbers: dict[str, Json] = {name: number for name, number in names.items() if rng.random() < 0.8}
    return numbers | {"short": "x", "number": 5}


def presets(model: Path) -> None:
    folder = model / "voice_styles"
    (folder / "folder.json").mkdir(parents=True)
    for name in ("M3.json", "F1.json", "F2.txt", "-F3.json", "a b.json"):
        (folder / name).write_text("{}")
    (folder / "linked.json").symlink_to(folder / "F1.json")


# -- What the operator does. --


def some_words(rng: random.Random) -> str:
    if rng.random() < 0.05:
        return rng.choice(("", "소식 " * 40, "[크게] 안녕", "https://example.org/a"))
    kinds = {"eleven": rng.choice(("good", "good", "slow", "none", "401")),
             "masc": rng.choice(("good", "good", "fails")), "preset": rng.choice(("sound", "sound", "sound-broken"))}
    return " ".join(("안녕", *(f"{name}={kind}" for name, kind in kinds.items()), "끝."))


def one_deed(rng: random.Random, document: edits.Document, text: str, sounds: dict[str, bytes]) -> list[Step]:
    """Something on one of the pages, usually after they have read it again."""
    station = station_reference(document)
    hosts, panel = station.all_participants()
    speakers = hosts + panel + station.all_standby_hosts() + station.all_newsroom() + list(station.speech)
    speaker = rng.choice(speakers) if speakers and rng.random() < 0.85 else rng.choice((*stations.KEEPERS, "nobody"))
    match rng.choice(("save", "save", "preview", "preview", "preview", "settings", "settings", "programme", "programme",
                      "programme", "others")):
        case "save":
            page, steps = "radio_voices", [["radio_voices", {
                "action": "save", "revision": LAST, "speaker": speaker,
                "profile": edits.some_profile(rng, document)}]]
        case "preview":
            asked: dict[str, Json] = {
                "action": "preview", "revision": LAST, "speaker": speaker, "route": rng.choice(ROUTES),
                "text": some_words(rng)}
            if rng.random() < 0.9:
                asked["allow_paid"] = rng.random() < 0.95
            if rng.random() < 0.3:
                asked["backchannel"] = rng.choice((True, True, True, False, 1))
            page = "radio_voices"
            steps = [["frames", voices.turbo_frames(rng, sounds)], ["radio_voices", asked], "hear"]
        case "settings":
            settings = edits.settings_of(document)
            values = [
                {"key": key, SETTING_KIND[type(value)]: value}
                for key in rng.sample(sorted(settings), min(len(settings), rng.randint(1, 3)))
                if (value := edits.another(rng, settings[key])) != settings[key]]
            page, steps = "radio_settings", [["radio_settings", {"action": "save", "revision": LAST, "values": values}]]
        case "programme":
            page, steps = "radio_settings", [["radio_settings", {
                "action": "save_programmes", "revision": LAST, "programmes": some_edits(rng, document)}]]
            if rng.random() < 0.8:
                return [[page, PROGRAMMES], *steps]
        case _:
            file, written = rng.choice((
                ("station.toml", f"{text}\n# somebody was here\n"), ("voices.json", json.dumps(some_numbers(rng)))))
            return [["write", file, written]]
    return steps if rng.random() < 0.2 else [[page, STATUS], *steps]


def some_edits(rng: random.Random, document: edits.Document) -> list[Json]:
    """Something else for a few programmes of a channel, mostly what the station takes."""
    channels = document.get("channels") or [{"id": "main", "shows": document.get("shows", [])}]
    channel = rng.choice([channel for channel in channels if channel["shows"]] or channels)
    shows = channel["shows"]
    texts = (*stations.WORDS, "새 이름 # 아님", "")
    asked: list[Json] = []
    for show in rng.sample(shows, min(len(shows), rng.choice((1, 1, 2)))):
        place: dict[str, Json] = {"channel": channel["id"], "start_hour": show["start_hour"]}
        if rng.random() < 0.2:
            asked.append({**place, "remove": True})
            continue
        values: list[Json] = [{"key": key, "text": rng.choice(texts)} for key in rng.sample(sorted(SHOW_TEXT_LIMITS), 2)]
        if rng.random() < 0.3:
            values.append({"key": "host", "text": rng.choice((*stations.KEEPERS[:2], ""))})
        if rng.random() < 0.3:
            values.append({"key": "panelists", "names": stations.some(rng, stations.KEEPERS, 3)})
        if rng.random() < 0.3:
            values.append({"key": "end_hour", "hour": show["end_hour"] + rng.choice((-1, 1))})
        asked.append({**place, "values": values})
    if not asked or rng.random() < 0.4:
        free = [hour for hour in range(24) if not any(show["start_hour"] <= hour < show["end_hour"] for show in shows)]
        start = rng.choice(free or [0])
        asked.append({"channel": channel["id"], "values": [
            {"key": "start_hour", "hour": start}, {"key": "end_hour", "hour": start + 1},
            {"key": "title", "text": rng.choice(stations.WORDS)}, {"key": "aim", "text": rng.choice(texts)},
            {"key": "panelists", "names": stations.some(rng, stations.KEEPERS, 2)}]})
    return asked


def some_visit(rng: random.Random, document: edits.Document, text: str, sounds: dict[str, bytes]) -> list[Step]:
    steps = [step for _ in range(rng.randint(3, 6)) for step in one_deed(rng, document, text, sounds)]
    if rng.random() < 0.1:
        steps += [["write", "station.toml", "[station\n"], ["radio_voices", STATUS]]
    return [*steps, ["radio_settings", PROGRAMMES], ["radio_settings", STATUS], ["radio_voices", STATUS]]


# -- Both sides. --


def voice_limit(most: int) -> int:
    """Give both desks the same page budget, including the largest host envelope on the pipe."""
    receipt = tool_result({"status": "confirmed", "result": None,
                           "io.github.jeong-sik/masc.observation-effect": "reads_only"},
                          summary="Radio voice settings")
    frame = {"jsonrpc": "2.0", "id": -2**62, "result": receipt}
    return most + len(json.dumps(frame, ensure_ascii=False, separators=(",", ":")).encode()) + 1 - len(b"null")


async def operator_page(host: StationHost, path: Path, tool: str, sent: dict[str, Json],
                        *, renderer: VoiceDesk | None = None) -> dict:
    """Check the operator receipt against the file before comparing it with the direct desk."""
    before, original = path.stat(), path.read_bytes()
    try:
        equipment = renderer.equipment() if renderer else None
    except ValueError:
        return {"refused": True, "changed": False}
    reply, changed = await host.operator({"tool": tool, "arguments": sent},
                                         previous_pending=False, equipment=equipment)
    after, raw = path.stat(), path.read_bytes()
    if reply["isError"] is not False:
        raise AssertionError(reply)
    outcome = reply["structuredContent"]
    status, result = outcome["status"], outcome["result"]
    effect = "io.github.jeong-sik/masc.observation-effect"
    reads_only = outcome.get(effect) == "reads_only"
    if changed is not (raw != original):
        raise AssertionError(("Reload signal disagrees with the file change", sent, outcome))
    if not changed and (before.st_ino, before.st_mtime_ns) != (after.st_ino, after.st_mtime_ns):
        raise AssertionError(("The operator replaced an unchanged file", sent, outcome))
    if status == "failed_before_effect":
        if changed or effect in outcome or not result["code"]:
            raise AssertionError(reply)
        return {"refused": True, "changed": changed}
    if status != "confirmed":
        raise AssertionError(reply)
    if effect in outcome and (not reads_only or changed):
        raise AssertionError(("Invalid observation marker", sent, outcome))
    if reads_only != (sent["action"] in ("status", "programmes")):
        raise AssertionError(("Wrong observation effect", sent, outcome))
    revision = renderer._preview_inputs()[-1] if renderer else hashlib.sha256(raw).hexdigest()
    if result["revision"] != revision:
        raise AssertionError(("Revision does not identify the file", sent, outcome))
    if tool == "radio_settings" and sent["action"] in ("status", "save"):
        values = edits.settings_of(tomllib.loads(raw.decode("utf-8")))
        expected = sorted((key, SETTING_KIND[type(value)], value) for key, value in values.items())
        actual = sorted((item["key"], item["kind"], item["value"]) for item in result["settings"])
        if actual != expected:
            raise AssertionError(("Settings do not match the saved values", actual, expected))
    return {"ok": result, "changed": changed, "reads only": reads_only}


async def python_visit(station: voices.Station, address: str, live: str | None, most: int,
                       steps: list[Step]) -> list[Json]:
    config = LiveConfig(station.folder)
    talking = voice.DialogueVoices(
        config, live, audio_dir=station.audio, voices_path=station.names, elevenlabs_key_file=station.key,
        voice_python=station.program("preset"), voice_model_dir=station.model if station.program("preset") else None,
        runtime_tts=station.program("masc"), base_path=station.folder, masc_port=8935)
    desk = VoiceDesk(config, talking, most + ENVELOPE)
    last = {"revision": "", "preview_id": ""}
    frames: list[Json] = [None]

    def connect(_: object, url: str, *, headers: dict[str, str]) -> voices.Conversation:
        said = frames[-1]
        if not isinstance(said, list):
            raise aiohttp.ClientConnectionError("closed")
        station.log.write(f"turbo {url} {headers['xi-api-key']}")
        return voices.Conversation(station.log, said)

    async def ask(tool: str, asked: dict[str, Json]) -> Json:
        sent = {key: last[key] if value == LAST else value for key, value in asked.items()}
        path = station.folder / "station.toml"
        if tool == "radio_settings":
            response = await operator_page(settings, path, tool, sent)
        elif sent.get("action") in ("status", "save"):
            response = await operator_page(profiles, path, tool, sent, renderer=desk)
        else:
            changed: list[bool] = []
            try:
                answer = await desk.invoke(sent, lambda: changed.append(True))
            except (Refusal, KeyError, ValueError):
                return {"refused": True, "changed": bool(changed)}
            response = {"ok": answer, "changed": bool(changed),
                        "reads only": sent["action"] in ("health", "preview_result")}
        if "ok" in response:
            answer = response["ok"]
            last.update({key: answer[key] for key in last if key in answer})
        return response

    answers: list[Json] = []
    with (
        tempfile.TemporaryDirectory() as folder,
        mock.patch.object(voice, "ELEVENLABS_BASE", f"{address}/v1/text-to-speech"),
        mock.patch.object(voice, "shutil", SimpleNamespace(
            which=lambda name, **_: station.program(name) if name != "ffprobe" else None)),
        mock.patch.object(aiohttp.ClientSession, "ws_connect", connect),
        closing(desk),
    ):
        talking.ffmpeg = station.program("ffmpeg")
        state = Path(folder).resolve()
        RadioStore(state).close()
        settings = StationHost(stations.PROGRAM, state, station.folder, 1_000_000)
        profiles = StationHost(stations.PROGRAM, state, station.folder, voice_limit(most))
        try:
            for step in steps:
                match step:
                    case [("radio_voices" | "radio_settings") as tool, dict(asked)]:
                        answers.append(await ask(tool, asked))
                    case ["frames", said]:
                        frames.append(said)
                        answers.append(None)
                    case ["write", str(path), str(text)]:
                        Path(path).write_text(text, encoding="utf-8")
                        answers.append(None)
                    case "hear":
                        if desk._preview:
                            await desk._preview
                        answers.append(await ask("radio_voices", {"action": "preview_result", "preview_id": LAST}))
                    case _:
                        raise AssertionError(step)
        finally:
            await profiles.close()
            await settings.close()
    return answers


def ocaml_visit(driver: Driver, station: voices.Station, address: str, live: str | None, most: int,
                steps: list[Step]) -> list[Json]:
    settings = dict(
        folder=str(station.audio), log=str(station.log.path), names=str(station.names), key=str(station.key),
        address=address, workspace=str(station.folder), model=str(station.model), script=voices.SCRIPT,
        masc=station.program("masc"), python=station.program("preset"), say=station.program("say"),
        ffmpeg=station.program("ffmpeg"), station=str(station.folder / "station.toml"), most=most, live=live)
    answer = driver.ask(["visit", settings, steps])
    if "ok" not in answer:
        raise AssertionError(answer)
    return answer["ok"]


def alike(answer: Json) -> Json:
    """Without what each side makes up, and why it refuses."""
    if not isinstance(answer, dict):
        return answer
    said = answer.get("ok")
    changed = answer.get("changed") in (True, "done")
    if not isinstance(said, dict):
        return {"refused": True, "changed": changed}
    kept = {key: value for key, value in said.items() if key not in ("revision", "preview_id", "message")}
    return {"ok": kept, "changed": changed, "reads only": answer["reads only"]}


def revision(answer: Json) -> Json:
    said = answer.get("ok") if isinstance(answer, dict) else None
    return said.get("revision") if isinstance(said, dict) else None


@unittest.skipUnless(shutil.which("masc-addon-worker"), "masc-addon-worker is not built")
class StationSettingsToolTests(unittest.IsolatedAsyncioTestCase):
    def setUp(self):
        self.root = Path(self.enterContext(tempfile.TemporaryDirectory())).resolve()
        self.path = self.root / "station.toml"
        self.path.write_text(SOURCE)
        self.store = RadioStore(self.root / "state")
        self.config = LiveConfig(self.root, dynamic_provider=self.store.list_dynamic_channels,
                                 schedule_provider=self.store.list_channel_slots)
        self.addCleanup(self.store.close)
        self.air = AirEngine(self.store, self.config, VoiceSynthesizer(self.store.audio_dir),
                             local_playback=LocalPlayback(enabled=False))
        self.addAsyncCleanup(self.air.shutdown)
        self.host = StationHost("masc-addon-worker", self.root / "state", self.root, 524288)
        self.addAsyncCleanup(self.host.close)
        self.worker = RadioWorker(self.store, self.config, TrackSearcher(self.store, allow_youtube=False),
                                  self.air, station_host=self.host)

    async def invoke(self, action, *, expected="confirmed", tool="radio_settings", **kwargs):
        result = await self.worker.call("lane_operator", {
            "tool": tool, "arguments": {"action": action, **kwargs},
        })
        data = result["structuredContent"]
        self.assertEqual(data["status"], expected, data.get("result", {}).get("message"))
        return data["result"]

    async def test_only_the_operator_reads_the_settings(self):
        self.assertNotIn("radio_settings", {t["name"] for t in self.worker.tools})
        refused = await self.worker.call("lane_call", {
            "caller": {"kind": "keeper", "name": "radio.dj"}, "tool": "radio_settings",
            "arguments": {"action": "status"},
        })
        self.assertEqual(refused["structuredContent"]["code"], "operator_only")
        status = await self.invoke("status")
        self.assertEqual(status["settings"], [
            {"key": "name", "kind": "text", "value": "연습실"},
            {"key": "prefer_auto_sources", "kind": "boolean", "value": True},
            {"key": "song_cooldown_hours", "kind": "integer", "value": 30},
            {"key": "station_music", "kind": "text", "value": "on_failure"},
        ])

    async def test_save_reaches_the_live_station_and_an_old_revision_is_refused(self):
        status = await self.invoke("status")
        self.assertTrue(self.config.station.prefer_auto_sources)
        saved = await self.invoke("save", revision=status["revision"], values=[{"key": "prefer_auto_sources", "boolean": False}])
        self.assertNotEqual(saved["revision"], status["revision"])
        self.assertFalse(self.config.station.prefer_auto_sources)
        self.assertEqual(self.path.stat().st_mode & 0o777, 0o600)
        self.assertIn("# station notes stay", self.path.read_text())
        written = self.path.read_bytes()
        refused = await self.invoke("save", expected="failed_before_effect", revision=status["revision"],
                                    values=[{"key": "song_cooldown_hours", "integer": 12}])
        self.assertEqual(refused["code"], "refused")
        self.assertEqual(self.path.read_bytes(), written)

    async def test_live_conflicts_leave_the_station_file_and_editor_usable(self):
        self.path.write_text(TIMETABLE)
        await self.invoke("open_channel", tool="radio_configure", channel_id="extra",
                          name="임시", host="guest.dj", start_hour=8, end_hour=10)
        await self.invoke("set_schedule", tool="radio_configure", channel_id="cinema",
                          slots=[{"start_hour": 14, "end_hour": 16, "title": "영화", "host": "radio.dj"}])
        page = await self.invoke("programmes")
        for edit in [
            {"channel": "main", "start_hour": 8, "values": [{"key": "host", "text": "guest.dj"}]},
            {"channel": "main", "start_hour": 14, "remove": True},
        ]:
            with self.subTest(edit=edit):
                refused = await self.invoke("save_programmes", expected="failed_before_effect",
                                            revision=page["revision"], programmes=[edit])
                self.assertEqual(refused["code"], "refused")
                self.assertEqual(self.path.read_text(), TIMETABLE)
                self.assertIsNone(self.config.last_error)
                self.assertEqual(await self.invoke("programmes"), page)
        saved = await self.invoke("save_programmes", revision=page["revision"], programmes=[
            {"channel": "main", "start_hour": 8, "values": [{"key": "title", "text": "새 아침"}]}])
        self.assertEqual(saved["channels"][0]["programmes"][0]["title"], "새 아침")

    async def test_cannot_offer_an_invalid_live_lineup_as_an_editable_page(self):
        self.path.write_text(TIMETABLE)
        # Seed a conflict with the morning host that the operator desk would refuse to create.
        self.store.db.execute(
            """INSERT INTO dynamic_channels(id, name, frequency, host, start_hour, end_hour, updated_at)
               VALUES ('extra', '임시', 'EXTRA', 'radio.dj', 8, 10, ?)""", (self.air.clock(),))
        for action in ("status", "programmes"):
            refused = await self.invoke(action, expected="failed_before_effect")
            self.assertEqual(refused["code"], "refused")
        self.assertEqual(self.path.read_text(), TIMETABLE)

    async def test_a_saved_programme_is_on_the_live_timetable(self):
        self.path.write_text(TIMETABLE)
        page = await self.invoke("programmes")
        self.assertEqual(page["people"], [
            {"name": "ann", "credit": "앤", "host": False, "panel": True, "newsroom": False},
            {"name": "ben", "credit": "ben", "host": True, "panel": True, "newsroom": False},
            {"name": "radio.dj", "credit": "radio.dj", "host": True, "panel": False, "newsroom": False}])
        morning = page["channels"][0]["programmes"][0]
        self.assertEqual((morning["start_hour"], morning["host"], morning["panelists"]), (8, "", ["ann", "ben"]))
        asked = [{"channel": "main", "start_hour": 8, "values": [
                     {"key": "title", "text": "새 아침"}, {"key": "panelists", "names": ["ann"]},
                     {"key": "end_hour", "hour": 9}]},
                 {"channel": "main", "start_hour": 14, "remove": True},
                 {"channel": "cinema", "values": [
                     {"key": "start_hour", "hour": 20}, {"key": "end_hour", "hour": 24}, {"key": "title", "text": "심야"}]}]
        saved = await self.invoke("save_programmes", revision=page["revision"], programmes=asked)
        self.assertEqual(saved["channels"][0]["programmes"], [
            {**morning, "title": "새 아침", "panelists": ["ann"], "end_hour": 9}])
        show, = self.config.station.channel("main").shows
        self.assertEqual((show.title, show.panelists, show.end_hour), ("새 아침", ("ann",), 9))
        self.assertEqual([show.title for show in self.config.station.channel("cinema").shows], ["첫 상영", "심야"])
        written = self.path.read_bytes()
        stale = await self.invoke("save_programmes", expected="failed_before_effect", revision=page["revision"],
                                  programmes=asked)
        self.assertEqual(stale["code"], "refused")
        here, title = {"channel": "main", "start_hour": 8}, [{"key": "title", "text": "a"}]
        for programmes in ([], [here], [{"channel": "main"}], [{**here, "values": []}], [{**here, "remove": False}],
                           [{**here, "values": title, "remove": True}], [{**here, "values": title * 2}],
                           [{**here, "values": title}, {**here, "remove": True}], [{"channel": "main", "remove": True}],
                           *([{**here, "values": [value]}] for value in (
                               {"key": "start_hour", "text": "9"}, {"key": "end_hour", "hour": True},
                               {"key": "panelists", "text": "ann"}, {"key": "title", "names": ["ann"]},
                               {"key": "format", "text": "reading"}))):
            with self.subTest(programmes=programmes):
                await self.invoke("save_programmes", expected="failed_before_effect", revision=saved["revision"],
                                  programmes=programmes)
        self.assertEqual(self.path.read_bytes(), written)

    async def test_a_new_person_joins_the_station_and_then_a_programme(self):
        self.path.write_text(TIMETABLE)
        page = await self.invoke("programmes")
        added = await self.invoke("add_person", revision=page["revision"], name="cho", roles=["panel", "newsroom"],
                                  credit="초")
        self.assertEqual([person for person in added["people"] if person not in page["people"]], [
            {"name": "cho", "credit": "초", "host": False, "panel": True, "newsroom": True}])
        self.assertEqual(self.config.station.panelists, ("ann", "ben", "cho"))
        self.assertEqual(self.config.station.newsroom, ("cho",))
        await self.invoke("save_programmes", revision=added["revision"], programmes=[
            {"channel": "main", "start_hour": 8, "values": [{"key": "panelists", "names": ["cho"]}]}])
        self.assertEqual(self.config.station.channel("main").shows[0].panelists, ("cho",))
        written = self.path.read_bytes()
        person = {"revision": hashlib.sha256(written).hexdigest(), "name": "dan", "roles": ["host"]}
        for wrong in ({"revision": page["revision"]}, {"name": "two..dots"}, {"name": None}, {"roles": []},
                      {"roles": ["director"]}, {"roles": "host"}, {"credit": "x" * 41}, {"credit": 5}, {"voice": "warm"}):
            with self.subTest(wrong=wrong):
                await self.invoke("add_person", expected="failed_before_effect", **{**person, **wrong})
        self.assertEqual(self.path.read_bytes(), written)

    async def test_native_desk_refuses_wrong_authority_and_an_unsettled_controller(self):
        revision = (await self.invoke("status"))["revision"]
        update = {"tool": "radio_settings", "arguments": {
            "action": "save", "revision": revision, "values": [{"key": "song_cooldown_hours", "integer": 22}]}}
        caller = {"kind": "keeper", "name": "operator"}
        keeper = await self.host._exchange(["lane_call", False, {"caller": caller, **update}])
        self.assertFalse(keeper.settings_changed)
        self.assertFalse(keeper.signals_ready)
        self.assertEqual(keeper.reply["structuredContent"]["code"], "operator_only")
        confused, changed = await self.host.operator({**update, "tool": "radio_configure"}, previous_pending=False)
        self.assertFalse(changed)
        self.assertEqual(confused["structuredContent"]["result"]["code"], "invalid_input")
        for action in ("status", "reload"):
            wrong_port, changed = await self.host.operator(
                {"tool": "radio_configure", "arguments": {"action": action}}, previous_pending=False)
            self.assertFalse(changed)
            self.assertEqual(wrong_port["structuredContent"]["result"]["code"], "invalid_action")
        unknown, changed = await self.host.operator({**update, "tool": "unknown_desk"}, previous_pending=False)
        self.assertFalse(changed)
        self.assertEqual(unknown["structuredContent"]["result"]["code"], "unknown_tool")
        busy = await self.worker.call("lane_operator", update, previous_pending=True)
        self.assertEqual(busy["structuredContent"]["status"], "failed_before_effect")
        self.assertEqual(busy["structuredContent"]["result"]["code"], "controller_busy")
        self.assertEqual(self.path.read_text(), SOURCE)

    async def test_only_a_write_signals_the_on_air_station(self):
        with mock.patch.object(self.air, "notify_change") as changed:
            page = await self.invoke("status")
            values = [{"key": "song_cooldown_hours", "integer": 22}]
            changed.assert_not_called()
            saved = await self.invoke("save", revision=page["revision"], values=values)
            changed.assert_called_once_with(None, "channel_config", category="config")
            changed.reset_mock()
            self.assertEqual(saved, await self.invoke("save", revision=saved["revision"], values=values))
            await self.invoke("save", expected="failed_before_effect", revision=page["revision"], values=values)
            changed.assert_not_called()

    async def test_voice_editor_excludes_a_simultaneous_settings_save(self):
        revision = (await self.invoke("status"))["revision"]
        values = [{"key": "song_cooldown_hours", "integer": 22}]
        parent = os.open(self.root, os.O_RDONLY | os.O_DIRECTORY)
        try:
            fcntl.flock(parent, fcntl.LOCK_EX | fcntl.LOCK_NB)
            with mock.patch.object(self.air, "notify_change") as changed:
                refusal = await self.invoke("save", revision=revision, values=values, expected="failed_before_effect")
                self.assertEqual(refusal, {"code": "refused", "message": "Another station edit is in progress"})
                changed.assert_not_called()
            self.assertEqual(self.path.read_text(), SOURCE)
        finally:
            os.close(parent)
        await self.invoke("save", revision=revision, values=values)
        self.assertEqual(self.config.station.song_cooldown_hours, 22)

    async def test_dropped_acknowledgement_never_replays_a_change(self):
        original = (await self.invoke("status"))["revision"]
        exchange = self.host.request_until

        async def lose_response(line, deadline):
            received = await exchange(line, deadline)
            self.assertIsInstance(received, bytes)
            return ExchangeFailure.EXITED

        with mock.patch.object(self.host, "request_until", side_effect=lose_response) as transport:
            await self.invoke("save", expected="outcome_unknown", revision=original,
                              values=[{"key": "song_cooldown_hours", "integer": 22}])
            transport.assert_awaited_once()
        self.assertEqual(self.config.station.song_cooldown_hours, 22)
        self.assertNotEqual((await self.invoke("status"))["revision"], original)

    async def test_refused_or_closed_pipe_proves_a_request_was_never_sent(self):
        for failure in (ExchangeFailure.CLOSED, ExchangeFailure.REFUSED):
            with self.subTest(failure=failure), mock.patch.object(self.host, "request_until", return_value=failure):
                reason = await self.invoke("status", expected="failed_before_effect")
                self.assertEqual(reason["code"], "unavailable")
        self.assertEqual(self.path.read_text(), SOURCE)

    async def test_no_records_then_recovery_on_the_same_operator_connection(self):
        late = self.root / "late"
        late.mkdir(mode=0o700)
        host = StationHost("masc-addon-worker", late, self.root, self.worker.max_reply_bytes)
        self.addAsyncCleanup(host.close)
        self.worker.station_host = host
        reason = await self.invoke("status", expected="failed_before_effect")
        self.assertEqual(reason["code"], "unavailable")
        self.assertFalse((late / "radio.sqlite3").exists())
        self.assertTrue(host.running)
        RadioStore(late).close()
        self.path.write_text("[station\n")
        reason = await self.invoke("status", expected="failed_before_effect")
        self.assertEqual(reason, {"code": "refused", "message": "Fix the station configuration before editing settings"})
        self.path.write_text(SOURCE)
        page = await self.invoke("status")
        self.assertEqual(page["revision"], hashlib.sha256(self.path.read_bytes()).hexdigest())

    async def test_saved_reply_fits_the_native_budget_at_the_actual_wire(self):
        async def send(revision, value, limit):
            request = {"jsonrpc": "2.0", "id": -2**62, "method": "tools/call",
                       "params": {"name": "lane_operator", "arguments": {"tool": "radio_settings",
                                  "arguments": {"action": "save", "revision": revision,
                                                "values": [{"key": "song_cooldown_hours", "integer": value}]}}}}
            reply = await response(self.worker, json.dumps(request).encode(), "radio", "test", limit=limit)
            return frame_bytes(reply)

        previous = (await self.invoke("status"))["revision"]
        reference = await send(previous, 22, self.worker.max_reply_bytes)
        size = len(json.dumps(json.loads(reference), ensure_ascii=False, separators=(",", ":")).encode()) + 1
        revision = json.loads(reference)["result"]["structuredContent"]["result"]["revision"]
        for limit, status in ((size - 1, "failed_before_effect"), (size, "confirmed")):
            with self.subTest(limit=limit):
                host = StationHost("masc-addon-worker", self.root / "state", self.root, limit)
                self.addAsyncCleanup(host.close)
                self.worker.station_host = host
                frame = await send(revision, 32, limit)
                self.assertLessEqual(len(frame), limit)
                self.assertEqual(json.loads(frame)["result"]["structuredContent"]["status"], status)
                self.assertEqual(self.config.station.song_cooldown_hours, 32 if status == "confirmed" else 22)

    async def test_no_directory_or_no_room_for_the_updated_page_leaves_the_file_alone(self):
        revision = (await self.invoke("status"))["revision"]
        for folder, limit in ((None, self.worker.max_reply_bytes), (self.root, 460)):
            with self.subTest(folder=folder, limit=limit):
                host = StationHost("masc-addon-worker", self.root / "state", folder, limit)
                self.addAsyncCleanup(host.close)
                reply, changed = await host.operator({"tool": "radio_settings", "arguments": {
                    "action": "save", "revision": revision,
                    "values": [{"key": "song_cooldown_hours", "integer": 22}]}}, previous_pending=False)
                self.assertFalse(changed)
                self.assertEqual(reply["structuredContent"]["status"], "failed_before_effect")
                self.assertEqual(self.path.read_text(), SOURCE)


@unittest.skipUnless(shutil.which(records.PROGRAM), f"{records.PROGRAM} is not built")
class DesksInOcaml(unittest.TestCase):
    def setUp(self) -> None:
        folder = tempfile.TemporaryDirectory()
        self.addCleanup(folder.cleanup)
        self.folder = Path(folder.name).resolve()
        self.diagnostics = self.folder / "driver.log"
        with self.diagnostics.open("xb") as log:
            self.driver = Driver(self.folder / "ocaml", stderr=log.fileno())
        self.addCleanup(self.driver.close)
        self.sounds = voices.VoicesInOcaml.sounds(self, random.Random(64_000))

    def stations(self, name: str, text: str, story: voices.Story) -> list[voices.Station]:
        made = []
        for side in ("python", "ocaml"):
            station = voices.Station(self.folder / f"{name}-{side}", self.folder / "sounds", story)
            station.kept("station.toml", text)
            presets(station.model)
            made.append(station)
        return made

    def visit(self, sides: list[voices.Station], live: str | None, most: int, steps: list[Step]) -> list[Json]:
        """What both answer."""
        answers = []
        for number, station in enumerate(sides):
            own = [["write", str(station.folder / str(step[1])), step[2]] if step[0] == "write" else step
                   for step in steps]
            with station.service() as address:
                answers.append(ocaml_visit(self.driver, station, address, live, most, own) if number
                               else asyncio.run(python_visit(station, address, live, most, own)))
        python, ocaml = answers
        for place, step in enumerate(steps):
            with self.subTest(place=place, step=step, ocaml=ocaml[place]):
                self.assertEqual(alike(ocaml[place]), alike(python[place]))
        files = [(station.folder / "station.toml").read_text() for station in sides]
        if revision(python[-1]):
            self.assertEqual(revision(ocaml[-1]) == revision(python[-1]), files[0] == files[1])
        self.assertEqual([re_read(text) for text in files[1:]], [re_read(files[0])])
        self.assertEqual(sides[1].asked(), sides[0].asked())
        for station in sides:
            self.assertEqual(list(station.audio.iterdir()), [])
            left = [path.name for path in station.folder.iterdir() if path.name.endswith((".new", ".tmp"))]
            self.assertEqual(left, [])
        return ocaml

    def test_saved_settings_reach_the_voice_page_and_programme_edits_keep_them(self) -> None:
        text = ('[station]\nname = "Morning"\nlanguage = "ko"\n[participants]\nhosts = ["sangsu"]\n'
                '[[shows]]\nstart_hour = 8\nend_hour = 9\ntitle = "아침"\n')
        sides = self.stations("settings", text, voices.Story(names={"sangsu": "A" * 20}))
        save = {"action": "save", "revision": LAST, "values": [{"key": "language", "text": "en"}]}
        change = {"action": "save_programmes", "revision": LAST, "programmes": [{**HERE, "values": [TITLE]}]}
        stale = {"action": "save", "revision": hashlib.sha256(text.encode()).hexdigest(),
                 "values": [{"key": "name", "text": "Outdated"}]}
        seen = self.visit(sides, None, 500_000, [
            ["radio_settings", STATUS], ["radio_settings", save], ["radio_settings", save],
            ["radio_settings", change], ["radio_settings", stale], ["radio_settings", PROGRAMMES],
            ["radio_voices", STATUS],
        ])
        self.assertTrue(alike(seen[1])["changed"])
        self.assertFalse(alike(seen[2])["changed"])
        self.assertEqual(revision(seen[1]), revision(seen[2]))
        self.assertTrue(alike(seen[3])["changed"])
        self.assertEqual(alike(seen[4]), {"refused": True, "changed": False})
        self.assertEqual(seen[5]["ok"]["channels"][0]["programmes"][0]["title"], TITLE["text"])
        self.assertEqual(seen[6]["ok"]["language"], "en")
        expected = tomllib.loads(text)
        expected["station"]["language"] = "en"
        expected["shows"][0]["title"] = TITLE["text"]
        for station in sides:
            self.assertEqual(tomllib.loads((station.folder / "station.toml").read_text()), expected)

    def test_both_pages_say_and_change_the_same(self) -> None:
        seen = Counter[str]()
        for number in range(VISITS):
            rng = random.Random(64_100 + number)
            document, text = station_file(rng)
            story = voices.Story(names=None if rng.random() < 0.1 else some_numbers(rng),
                                 key=rng.choice(("a secret", "a secret", "a secret", None, "")),
                                 missing=tuple(name for name in ("ffmpeg", "preset", "masc") if rng.random() < 0.1))
            steps = some_visit(rng, document, text, self.sounds)
            most = rng.choice((*[500_000] * 7, 30_000, 30_000, 1_800))
            live = rng.choice((None, voices.FLASH, voices.TURBO, voices.RUNTIME, voices.PRESET))
            with self.subTest(number=number, text=text):
                answers = self.visit(self.stations(f"{number}", text, story), live, most, steps)
                for step, answer in zip(steps, answers, strict=True):
                    self.count(step, answer, seen)
        self.assertGreater(min(seen[f"{what} {how}"] for what in ("save", "preview", "settings", "save_programmes")
                               for how in ("done", "refused")), 8, seen)
        self.assertGreater(min(seen["ready"], seen["failed"], seen["status done"], seen["status refused"]), 8, seen)

    def count(self, step: Step, answer: Json, seen: Counter[str]) -> None:
        if not isinstance(answer, dict):
            return
        said = answer.get("ok")
        if step == "hear":
            seen[said["state"] if isinstance(said, dict) else "nothing to hear"] += 1
        elif isinstance(step[1], dict):
            action = step[1].get("action")
            what = "settings" if (step[0], action) == ("radio_settings", "save") else action
            seen[f"{what} {'done' if said else 'refused'}"] += 1

    def test_the_pages_refuse_the_same(self) -> None:
        text = ('[station]\nname = "하나"\npre_break_seconds = 40\nsong_cooldown_hours = 30\n[participants]\nhosts = ["sangsu"]\n'
                '[local_voices.studio-box]\nvoices = { low = "낮은 목소리" }\n'
                '[[shows]]\nstart_hour = 8\nend_hour = 9\ntitle = "아침"\n')
        good: dict[str, Json] = {"action": "preview", "revision": LAST, "speaker": "sangsu", "route": "supertonic",
                                 "text": "안녕 preset=sound 끝."}
        asked = [("radio_voices", {**good, **wrong}) for wrong in WRONG_PREVIEWS]
        save: dict[str, Json] = {"action": "save", "revision": LAST, "profile": {"models": ["runtime"]}}
        asked += [("radio_voices", {**save, "speaker": who}) for who in ("nobody", "two..dots", 5)]
        asked += [("radio_settings", {"action": "save", "revision": LAST, "values": values}) for values in WRONG_VALUES]
        asked += [("radio_settings", {"action": "save_programmes", "revision": LAST, "programmes": programmes})
                  for programmes in WRONG_PROGRAMMES]
        asked += [("radio_settings", {"action": "save_programmes", "revision": "0" * 64,
                                      "programmes": [{**HERE, "values": [TITLE]}]}),
                  ("radio_settings", {"action": "save_programmes", "revision": LAST, **HERE, "values": [TITLE]})]
        asked += [(page, wrong) for page in ("radio_voices", "radio_settings") for wrong in WRONG]
        steps = [step for page, wrong in asked for step in ([page, STATUS], [page, wrong])]
        story = voices.Story(names={"sangsu": "A" * 20})
        heard: list[Step] = [["radio_voices", STATUS], ["radio_voices", good], "hear"]
        answers = self.visit(self.stations("wrong", text, story), None, 500_000,
                             [*steps, *heard, ["radio_voices", {"action": "preview_result", "preview_id": "0" * 64}]])
        self.assertEqual([answer for answer in answers[1:2 * len(asked):2] if alike(answer) != alike({})], [])
        self.assertEqual((answers[-2]["ok"]["state"], "ok" in answers[-1]), ("ready", False))
        # A recording that is too large for an answer.
        answers = self.visit(self.stations("small", text, story), None, 30_000, heard)
        self.assertEqual(answers[-1]["ok"]["state"], "failed")

    @staticmethod
    def broadcast(who: str, answer: str, about: str, *, first: float = 10) -> Step:
        return ["broadcast", {"speaker": who, "words": f"안녕 eleven={answer} masc=good 끝.",
                "about": about, "language": "ko", "timing": "NORMAL", "live": "eleven_flash_v2_5",
                "speech": None, "first": first, "whole": 30, "frames": None, "until": 1000}]

    def test_runtime_speech_refuses_with_a_separate_code_even_when_it_prints_audio(self) -> None:
        text = '[station]\nname = "하나"\n[participants]\nhosts = ["sangsu"]\n'
        station = self.stations("runtime-health", text, voices.Story(names={}))[1]
        health = ["radio_voices", {"action": "health"}]

        def read(who, outcome, n):
            line = self.broadcast(who, "good", str(n))[1]
            return ["broadcast", {**line, "live": "runtime", "words": f"안녕 masc={outcome} preset=good 끝."}]

        cases = [
            ("provider_http_429", "http", 429), ("provider_http_401", "http", 401),
            ("http_429", "unavailable", None), ("provider_http_402", "unavailable", None),
            ("provider_http_200", "unavailable", None), ("provider_timeout", "timeout", None),
            ("invalid_audio", "invalid_audio", None), ("provider_http_429other", "unavailable", None),
            ("server_not_running", "unavailable", None), ("private_detail", "unavailable", None),
        ]
        steps = [step for i, (code, _, _) in enumerate(cases)
                 for step in [read(f"speaker-{i}", code, i), health]]
        steps.extend([read(f"speaker-{len(cases) - 1}", "good", len(cases)), health])
        answers = ocaml_visit(self.driver, station, "http://127.0.0.1:1", None, 500_000, steps)
        log = self.diagnostics.read_text()
        prefix = "MASC voice rendering failed "
        mapped = {"private_detail": "unknown", "provider_http_429other": "unknown", "provider_http_200": "unknown",
                  "provider_http_402": "command_unavailable"}  # This fixture exits with 2.
        expected = [mapped.get(code, code) for code, _, _ in cases]
        self.assertEqual([line for line in log.splitlines() if line.startswith(prefix)],
                         [f"{prefix}({code})" for code in expected])
        for secret in ("안녕", "preset=good", "private", "provider_http_503"):
            self.assertNotIn(secret, log)
        for i, (code, reason, status) in enumerate(cases):
            answer = answers[2 * i + 1]
            why = answers[2 * i][1][0]["why"]
            if code in ("server_not_running", "provider_http_429", "http_429"):
                self.assertIn(code, why)
            self.assertNotIn("private", why)
            report = answer["ok"]
            engines = {v["engine"]: v for v in report["engines"]}
            failure = engines["runtime"]["failure"]
            self.assertEqual((failure["reason"], failure["http_status"]), (reason, status))
            self.assertIsNone(engines["runtime"]["last_success_at"])
            latest = report["latest_render"]
            self.assertEqual((latest["requested"], latest["used"], latest["fallback"]),
                             ("runtime", "supertonic", True))
            self.assertEqual(report["elevenlabs_key"], "untested")
            self.assertNotIn("private", str(report))
        failures = [next(e["failure"] for e in ans["ok"]["engines"] if e["engine"] == "runtime")
                    for ans in answers[1::2]]
        self.assertEqual(failures[-2], failures[-1])
        self.assertEqual(sum(req.startswith("masc ") for req in station.asked()), len(cases))

    def test_voice_health_distinguishes_a_missing_voice_timeout_and_unconfigured_service(self) -> None:
        text = '[station]\nname = "하나"\n[participants]\nhosts = ["sangsu"]\n'
        station = self.stations("service-health", text, voices.Story(names={"sangsu": "A" * 20, "other": "B" * 20}))[1]
        health = ["radio_voices", {"action": "health"}]
        steps = [self.broadcast("sangsu", "no_voice", "missing"), health,
                 self.broadcast("other", "stall", "timeout", first=0.25), health,
                 ["write", str(station.key), ""], self.broadcast("nobody", "good", "both missing"), health]
        with station.service() as address:
            answers = ocaml_visit(self.driver, station, address, None, 500_000, steps)
        for idx, key, reason, code in ((1, "untested", "voice_not_found", 404),
                                       (3, "untested", "timeout", None),
                                       (6, "missing", "unavailable", None)):
            report = answers[idx]["ok"]
            failure = next(e["failure"] for e in report["engines"] if e["engine"] == "flash")
            self.assertEqual((report["elevenlabs_key"], failure["reason"], failure["http_status"]), (key, reason, code))
        self.assertEqual(len([req for req in station.asked() if req.startswith("eleven ")]), 2)

    def test_health_follows_the_on_air_reader_across_speakers_and_key_rotation(self) -> None:
        text = '[station]\nname = "하나"\n[participants]\nhosts = ["sangsu"]\n'
        story = voices.Story(names={"sangsu": "A" * 20, "other": "B" * 20})
        station = self.stations("live-health", text, story)[1]
        health = ["radio_voices", {"action": "health"}]

        retry = self.broadcast("sangsu", "good", "new-key")
        steps = [health, self.broadcast("sangsu", "invalid_key", "first"), health,
                 self.broadcast("other", "good", "second"), health, ["write", str(station.key), "replacement"],
                 health, ["write", str(station.key), "a secret"], health,
                 ["write", str(station.key), "replacement"], health, retry, health, retry, health]
        with station.service() as address:
            answers = ocaml_visit(self.driver, station, address, None, 500_000, steps)
        snapshots = []
        for index in range(0, len(steps), 2):
            answer = answers[index]
            self.assertEqual((answer["changed"], answer["reads only"]), ("nothing", True))
            snapshots.append(answer["ok"])
        initial, refused, skipped, rotated, original, observed, restored, cached = snapshots
        self.assertEqual(initial, {"elevenlabs_key": "untested", "latest_render": None, "engines": []})
        self.assertEqual(refused["elevenlabs_key"], "rejected")
        engines = {item["engine"]: item for item in refused["engines"]}
        self.assertEqual(engines["flash"]["failure"]["http_status"], 401)
        self.assertEqual(engines["flash"]["failure"]["reason"], "invalid_api_key")
        for item in (refused, skipped):
            latest = item["latest_render"]
            self.assertEqual((latest["requested"], latest["used"], latest["fallback"]), ("flash", "runtime", True))
        self.assertEqual(rotated["elevenlabs_key"], "untested")
        self.assertEqual(original, skipped)  # Health reads alone cannot reset a refusal.
        self.assertEqual(observed, rotated)
        self.assertEqual(restored["elevenlabs_key"], "accepted")
        self.assertEqual((restored["latest_render"]["used"], restored["latest_render"]["fallback"]), ("flash", False))
        self.assertEqual(cached, restored)
        for private in ("a secret", "replacement", "private message", "A" * 20, "sangsu", "안녕"):
            self.assertNotIn(private, json.dumps(snapshots, ensure_ascii=False))
        self.assertEqual(len([request for request in station.asked() if request.startswith("eleven ")]), 2)

    def test_preview_does_not_validate_the_on_air_credential(self) -> None:
        text = '[station]\nname = "하나"\n[participants]\nhosts = ["sangsu"]\n'
        station = self.stations("preview-health", text, voices.Story(names={"sangsu": "A" * 20}))[1]
        health = ["radio_voices", {"action": "health"}]
        preview = ["radio_voices", {"action": "preview", "revision": LAST, "speaker": "sangsu",
                   "route": "eleven_flash_v2_5", "text": "안녕 eleven=good 끝.", "allow_paid": True}]
        with station.service() as address:
            answers = ocaml_visit(self.driver, station, address, None, 500_000,
                                  [health, ["radio_voices", STATUS], preview, "hear", health])
        self.assertEqual(answers[3]["ok"]["state"], "ready")
        self.assertEqual(answers[0], answers[4])
        self.assertEqual(answers[4]["ok"]["engines"], [])

    def test_one_line_is_read_at_a_time_and_only_its_page_hears_it(self) -> None:
        text = '[station]\nname = "하나"\n[participants]\nhosts = ["sangsu"]\n'
        story = voices.Story(names={"sangsu": "A" * 20})
        sides = self.stations("held", text, story)
        for station in sides:
            program = station.programs / "masc"
            held = f'while [ ! -e "{station.folder}/go" ]; do sleep 0.02; done\n'
            program.write_text(program.read_text().replace("words=$(cat)\n", f"words=$(cat)\n{held}"))
        ask: dict[str, Json] = {"action": "preview", "revision": LAST, "speaker": "sangsu", "route": "runtime",
                                "text": "안녕 masc=good 끝.", "allow_paid": True}
        result: dict[str, Json] = {"action": "preview_result", "preview_id": LAST}
        answers = self.visit(sides, None, 500_000, [
            ["radio_voices", STATUS], ["radio_voices", ask], ["radio_voices", ask], ["radio_voices", result],
            ["write", "go", ""], "hear", ["radio_voices", result], ["radio_voices", {**result, "preview_id": "0" * 64}],
            ["radio_voices", ask], "hear", ["radio_voices", STATUS]])
        states = [answer["ok"].get("state") if "ok" in answer else "refused"
                  for answer in answers if isinstance(answer, dict)]
        self.assertEqual(states, [None, "pending", "refused", "pending", "ready", "ready", "refused", "pending",
                                  "ready", None])


def re_read(text: str) -> tuple[Json, list[str]]:
    """What the file says, with everybody's voices in one way, and its comments."""
    try:
        document = tomllib.loads(text)
    except tomllib.TOMLDecodeError:
        return text, []
    engines = station_reference(document).local_voices
    speech = document.get("participants", {}).get("speech", {})
    for who, profile in speech.items():
        speech[who] = SpeechProfile.parse(profile, engines).document()
    return document, sorted(line.strip() for line in text.splitlines() if line.strip().startswith("#"))


if __name__ == "__main__":
    unittest.main()
