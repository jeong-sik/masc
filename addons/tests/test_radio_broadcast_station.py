"""Comprehensive tests for Full Broadcast Station capabilities on addons/radio.

Covers:
- Voice lead-in/tail mastering padding and MASC Runtime TTS fallback
- Content-addressed MediaVault (existing local + YouTube/Apple/Spotify + generated SVG/MP3/MP4 + pluggable hooks)
- Keeper path confinement vs operator authority + SHA-256 tamper detection
- StageDirector multi-channel visual/video/chyron/speaker cues + live interrupt + idempotency
- Keeper-to-Human operator approval bridge (operator-only replies, expiration, Patchbay signals)
- External Agent HMAC-SHA256 authenticated intake (timestamp skew, scopes, rate limits, untrusted fencing)
- HTTP endpoints (/media/{id} Range + SVG sandbox CSP, /stage, /on-air stage projection, /apple-token,
  loopback-only /spotify/sync & /spotify/stop returning 404 on public origins)
- Installer & operator CLI extensions + shipped preset-broadcast-station/patch.toml validation
"""

from __future__ import annotations

import asyncio
from contextlib import closing
from datetime import datetime
import hashlib
import importlib.util
import json
import os
from pathlib import Path
import shlex
import shutil
import sqlite3
import stat
import subprocess
import sys
import tempfile
import threading
import tomllib
import unittest
from unittest.mock import Mock, patch
from urllib.parse import urlencode
from zoneinfo import ZoneInfo

TESTS_DIR = Path(__file__).resolve().parent
ADDONS_DIR = TESTS_DIR.parent
REPO_ROOT = ADDONS_DIR.parent
RADIO_DIR = ADDONS_DIR / "radio"
for p in (TESTS_DIR, ADDONS_DIR, RADIO_DIR):
    if str(p) not in sys.path:
        sys.path.insert(0, str(p))

from radio_fixture import seed_request
from air import AirEngine, LocalPlayback
from hub import BroadcastHub
from models import (
    ControlCommand,
    LiveConfig,
    PlaybackMode,
    SegmentKind,
    SegmentStatus,
    SignalKind,
    Spot,
    TrackSource,
    apple_song_id,
    load_spotify_toml,
    soundcloud_track_url,
)
from search import TrackSearcher, Videos
from patchbay_signal import has_protocol
from spotify_bridge import Soloist, SpotifySync
from store import RadioStore
from test_radio_publication import PublicationFixture, publisher
from test_radio_searches_in_ocaml import where
from radio_fixture import discovery_replies
from radio_page import PLAYER_SCRIPTS
from voice import VoiceSynthesizer
from radio_tools import TOOL_SPECS
from worker import RadioWorker, import_library

try:
    from aiohttp import ClientPayloadError
    from aiohttp.test_utils import TestClient, TestServer
    import web as radio_web
except ModuleNotFoundError as exc:
    if exc.name != "aiohttp":
        raise
    ClientPayloadError = None
    TestClient = None
    TestServer = None
    radio_web = None


SAMPLE_STATION_TOML = """
[station]
name = "Broadcast Test FM"
motto = "Full station test"
timezone = "Asia/Seoul"
language = "ko"
country = "KR"

[participants]
hosts = ["host-a", "host-b"]
panelists = ["host-b", "guest-c"]

[participants.credits]
host-a = "DJ Alpha"
host-b = "DJ Beta"
guest-c = "Guest Charlie"

[[channels]]
id = "main"
name = "Main Channel"
frequency = "FM 91.9"
default_host = "host-a"

  [[channels.shows]]
  start_hour = 0
  end_hour = 24
  title = "All Day Live"
  host = "host-a"
  panelists = ["host-b", "guest-c"]

[[channels]]
id = "cinema"
name = "Cinema Wave"
frequency = "FM 98.5"
default_host = "host-b"

  [[channels.shows]]
  start_hour = 0
  end_hour = 24
  title = "Cinema Vision"
  host = "host-b"
  panelists = ["guest-c"]
"""

# Minimal valid 1x1 PNG bytes for vault tests
TINY_PNG = (
    b"\x89PNG\r\n\x1a\n\x00\x00\x00\rIHDR\x00\x00\x00\x01\x00\x00\x00\x01"
    b"\x08\x02\x00\x00\x00\x90wS\xde\x00\x00\x00\x0cIDATx\x9cc\xf8\xcf\xc0"
    b"\x00\x00\x03\x01\x01\x00\x18\xdd\x8d\xb0\x00\x00\x00\x00IEND\xaeB`\x82"
)


def _load_script(name: str):
    path = REPO_ROOT / "scripts" / name
    spec = importlib.util.spec_from_file_location(name.replace("-", "_").removesuffix(".py"), path)
    assert spec and spec.loader
    mod = importlib.util.module_from_spec(spec)
    spec.loader.exec_module(mod)
    return mod


class FakeVoice(VoiceSynthesizer):
    async def synthesize(self, speaker: str, words: str, *, key: str = "", language: str = "ko"):
        fname = f"voice_{speaker.replace('-', '_')}_test9999.mp3"
        p = self.audio_dir / fname
        p.write_bytes(b"ID30123456789ABCDEF")
        os.chmod(p, 0o600)
        return fname, 6.0


class FakeSpotify(SpotifySync):
    def __init__(self, soloist_dir: Path):
        soloist_dir.mkdir(parents=True, exist_ok=True, mode=0o700)
        os.chmod(soloist_dir, 0o700)
        bin_dir = soloist_dir / "bin"
        bin_dir.mkdir(exist_ok=True, mode=0o700)
        cli = bin_dir / "soloist"
        cli.write_text("#!/usr/bin/env python3\nprint('{\"ok\":true}')\n", encoding="utf-8")
        os.chmod(cli, 0o700)
        super().__init__(Soloist(soloist_dir))
        self.synced: list[tuple[str, str]] = []
        self.stopped = 0

    def sync(self, key: str, uri: str, *, force: bool = False) -> dict:
        self.synced.append((key, uri))
        return {"synced": True, "uri": uri, "key": key, "force": force}

    def stop(self, *, again: bool = False, only_unconfirmed: bool = False) -> dict:
        self.stopped += 1
        return {"stopped": True}


class StationProgramTests(PublicationFixture):
    """Every native reader must be usable before replacing a working broadcast."""

    def bulletin_reply(self, worker, command):
        return json.loads(subprocess.check_output(
            [worker, command, "--protocol"], cwd=self.base, env=self.env, timeout=10))

    def check_bulletin(self, package, command, *, field, version, documents):
        expected = {name: hashlib.sha256((package / name).read_bytes()).hexdigest() for name in documents}
        # Neither the working directory nor a new checkout supplies the reader's data.
        for name in documents:
            (self.base / name).write_bytes(b"# another edition\n")
        reply = self.bulletin_reply(package / "masc-addon-worker", command)
        self.assertIs(type(reply[field]), int)
        self.assertEqual(reply, {field: version, "sha256": expected})

        for name in documents:
            relative = f"addons/radio/{name}"
            path = self.repo / relative
            original = path.read_bytes()
            with self.subTest(changed=name):
                try:
                    # A comment changes the bytes while keeping the parsed TOML identical.
                    path.write_bytes(original + b"\n# another edition\n")
                    self.assertIn(command, self.refusal("--dry-run"))
                finally:
                    path.write_bytes(original)
            with self.subTest(missing=name):
                # The checkout still has the file. Only the staged package lacks it.
                self.git("rm", "-q", "--cached", relative)
                try:
                    self.assertIn(name, self.refusal("--dry-run"))
                finally:
                    self.git("add", relative)
            self.assertEqual(hashlib.sha256((package / name).read_bytes()).hexdigest(), expected[name])

    def test_bulletin_readers_identify_and_require_every_packaged_document(self):
        package = Path(self.install()["manifest_path"]).parent
        before = self.declaration.read_bytes(), self.patch.read_bytes()
        self.check_bulletin(package, "radio-weather", field="radio_weather", version=2,
                            documents=("weather-bulletin.toml", "weather-points.toml"))
        self.check_bulletin(package, "radio-traffic", field="radio_traffic", version=1,
                            documents=("traffic-bulletin.toml",))
        self.check_bulletin(package, "radio-news", field="radio_news", version=2,
                            documents=("news-sources.toml",))
        self.check_bulletin(package, "radio-discover", field="radio_discover", version=2,
                            documents=("public-search.toml", "catalogue-search.toml"))
        self.assertEqual((self.declaration.read_bytes(), self.patch.read_bytes()), before)

    def test_a_published_change_to_news_sources_requires_a_matching_reader_on_upgrade(self):
        self.check_document_upgrade("radio-news", "news-sources.toml")

    def test_a_published_change_to_public_search_requires_a_matching_reader_on_upgrade(self):
        self.check_document_upgrade("radio-discover", "public-search.toml")

    def check_document_upgrade(self, command, name):
        package = Path(self.install()["manifest_path"]).parent
        sources = package / name
        before = self.declaration.read_bytes(), self.patch.read_bytes(), sources.read_bytes()
        releases = set(package.parent.iterdir())
        # The new document really belongs to the next release. Only the
        # compiled reader still has the previous edition.
        checkout = self.repo / "addons/radio" / sources.name
        checkout.write_bytes(sources.read_bytes() + b"\n# next edition\n")
        self.git("commit", "-qam", f"Update {name}")
        self.git("push", "-q", "origin", "main")
        self.assertIn(command, self.upgrade(refused=True))
        self.assertEqual((self.declaration.read_bytes(), self.patch.read_bytes(), sources.read_bytes()), before)
        self.assertEqual(set(package.parent.iterdir()), releases)

    def test_bulletin_probes_refuse_old_readers_wrong_replies_and_changed_documents(self):
        def answer(value):
            return f"printf '%s\\n' {shlex.quote(json.dumps(value))}\nexit 0"

        weather = self.bulletin_reply(self.companion, "radio-weather")
        traffic = self.bulletin_reply(self.companion, "radio-traffic")
        news = self.bulletin_reply(self.companion, "radio-news")
        actions = {
            "radio-weather": (
                "exit 2",
                answer({"radio_weather": 1}),
                # The hashes are genuine but this reader only knows the earlier protocol.
                answer({**weather, "radio_weather": 1}),
                "printf '\\n# another edition\\n' >> weather-points.toml",
            ),
            "radio-traffic": (
                "exit 2",
                answer({**traffic, "radio_traffic": True}),
                answer({**traffic, "radio_traffic": 2}),
                answer({**traffic, "sha256": {}}),
                answer(weather),
                "printf '\\n# another edition\\n' >> traffic-bulletin.toml",
            ),
            "radio-news": (
                "exit 2",
                answer({**news, "radio_news": 1}),
                "printf '\\n# another edition\\n' >> news-sources.toml",
            ),
            "radio-discover": (
                answer({"radio_discover": 2, "sha256": {}}),
                "printf '\\n# another edition\\n' >> public-search.toml",
            ),
        }
        for command, failures in actions.items():
            for action in failures:
                probe = f'if [ "$1" = {command} ] && [ "$2" = --protocol ]; then\n{action}\nfi'
                with self.subTest(command=command, action=action), self.companion_probe(probe):
                    self.assertIn(command, self.refusal())
                    self.assertFalse(self.declaration.exists())
                    self.assertFalse(self.patch.exists())

        # Both commands return the genuine reply. The second could even put
        # back the document the first changed if the installer let it run.
        with self.companion_probe(r"""if [ "$2" = --protocol ]; then
    case "$1" in
        radio-weather)
            cp traffic-bulletin.toml saved-traffic
            printf '\n# another edition\n' >> traffic-bulletin.toml ;;
        radio-traffic)
            mv saved-traffic traffic-bulletin.toml ;;
    esac
fi"""):
            self.assertIn("radio-traffic", self.refusal())
            self.assertFalse(self.declaration.exists())
            self.assertFalse(self.patch.exists())

    def test_a_patchbay_worker_missing_a_reader_cannot_replace_an_installed_station(self):
        active = self.install()
        package = Path(active["manifest_path"]).parent
        greeting = subprocess.check_output([package / "masc-addon-worker", "radio-audience", "--protocol"],
                                           cwd=self.base, env=self.env, text=True, timeout=10)
        self.assertTrue(has_protocol(greeting, "radio_audience", 2))
        self.git("fetch", "-q", "origin")
        files = [self.declaration, self.patch, package / "lane.toml", package / "masc-addon-worker",
                 package / "public-search.toml", package / "catalogue-search.toml"]

        def installed():
            for path in files:
                with path.open("rb") as stream:
                    yield hashlib.file_digest(stream, "sha256").digest()

        def audience_probes():
            yield "radio-audience", "exit 2"
            for body in ('{"radio_audience":true}', '{"radio_audience":2,"radio_audience":2}',
                         '{"radio_archive":2}', '{"radio_audience":1}', '{"radio_audience":3}'):
                yield "radio-audience", f"echo {shlex.quote(body)}\nexit 0"

        previous = list(installed())
        releases = set(package.parent.iterdir())

        def probes():
            for command, field, version in (("radio-settings", "radio_settings", 1),
                                            ("radio-daily", "radio_daily", 1),
                                            ("radio-local-voice", "radio_local_voice", 1),
                                            ("radio-library", "radio_library", 1),
                                            ("radio-archive", "radio_archive", 3),
                                            ("radio-research", "radio_research", 1)):
                yield command, "exit 2"
                pair = f'"{field}": {version}'
                for body in (json.dumps({field: True}), "{" + pair + ", " + pair + "}",
                             json.dumps({field: version + 1})):
                    yield command, f"echo {shlex.quote(body)}\nexit 0"
            for obsolete in (1, 2):
                reply = json.dumps({"radio_archive": obsolete})
                yield "radio-archive", f"echo {shlex.quote(reply)}\nexit 0"
            yield "radio-patchbay", "echo '{\"radio_patchbay\":6}'\nexit 0"

        def discovery_probes():
            command = "radio-discover"
            reply = json.loads(subprocess.check_output([package / "masc-addon-worker", command, "--protocol"],
                                                       cwd=self.base, env=self.env, timeout=10))
            yield command, "exit 2"
            # A pipe greeting alone cannot attest to the packaged search settings.
            for invalid in ({"radio_discover": 2}, {"sha256": reply["sha256"]},
                            *({**reply, "radio_discover": version} for version in (0, 1, 3, True))):
                yield command, f"echo {shlex.quote(json.dumps(invalid))}\nexit 0"
            duplicate = '{"radio_discover":2,"radio_discover":2,"sha256":' + json.dumps(reply["sha256"]) + "}"
            yield command, f"echo {shlex.quote(duplicate)}\nexit 0"

        for command, response in (*probes(), *audience_probes(), *discovery_probes()):
            # Every other command runs the real companion.
            with self.subTest(command=command, response=response), self.companion_probe(
                    f'if [ "$1" = {command} ] && [ "$2" = --protocol ]; then\n{response}\nfi'):
                for mode, attempt in (("preview", lambda: self.refusal("--dry-run")),
                                      ("publish", self.refusal), ("upgrade", lambda: self.upgrade(refused=True))):
                    with self.subTest(mode=mode):
                        self.assertIn(command, attempt())
                        self.assertEqual(list(installed()), previous)
                        self.assertEqual(set(package.parent.iterdir()), releases)
        self.assertIn("already", self.upgrade())


class SoloistReceiptTests(unittest.IsolatedAsyncioTestCase):
    def setUp(self):
        self.temp = tempfile.TemporaryDirectory()
        self.addCleanup(self.temp.cleanup)
        self.home = Path(self.temp.name)
        (self.home / "bin").mkdir(mode=0o700)
        cli = self.home / "bin" / "soloist"
        cli.write_text(
            '#!/bin/sh\nprintf "%s\\n" "$1" >> calls\n'
            'cat "$1.reply"\nexit "$(cat "$1.exit")"\n',
            encoding="utf-8",
        )
        cli.chmod(0o700)
        self.uri = "spotify:track:" + "a" * 22
        self.reply("play")
        self.reply("pause")
        self.sync = SpotifySync(Soloist(self.home))

    def reply(self, action, body=b'{"ok":true}', exit_code=0):
        (self.home / (action + ".reply")).write_bytes(body)
        (self.home / (action + ".exit")).write_text(str(exit_code), encoding="ascii")

    def calls(self):
        return (self.home / "calls").read_text(encoding="ascii").splitlines()

    def test_no_failed_command_can_satisfy_an_identical_request(self):
        from inputs import Refusal
        for index, (reply, code) in enumerate([
            (b'{"ok":false,"error":"private text"}', 0), (b'{"ok":true}', 7),
            (b'{"ok":1}', 0), (b'{"ok":"true"}', 0), (b'{"ok":null}', 0),
            (b'{}', 0), (b'{"ok":false,"ok":true}', 0), (b'{"ok":true,"error":"private text"}', 0),
            (b'{"ok":true,"command":"pause"}', 0), (b'{"ok":true,"uri":"another"}', 0),
            (b'[]', 0), (b'', 0), (b'not JSON', 0), (b'\xff', 0), (b'{"ok":true,"rate":NaN}', 0),
        ]):
            with self.subTest(reply=reply, code=code):
                self.reply("play", reply, code)
                key = f"test-{index}"
                with self.assertRaises(Refusal) as caught:
                    self.sync.sync(key, self.uri)
                self.assertNotIn("private text", str(caught.exception))
                self.reply("play", json.dumps({"ok": True, "command": "play", "uri": self.uri,
                                               "detail": "private text"}).encode())
                accepted = self.sync.sync(key, self.uri)
                self.assertFalse(accepted.get("unchanged", False))
                self.assertEqual(accepted["receipt"], "wrapper_acknowledged")
                self.assertNotIn("private text", repr(accepted))
                self.assertTrue(self.sync.sync(key, self.uri)["unchanged"])
                self.assertEqual(self.calls(), ["play"] * (2 * (index + 1)))

    def test_refused_force_and_pause_preserve_the_right_to_try_again(self):
        from inputs import Refusal
        self.sync.sync("one", self.uri)
        self.reply("play", b'{"ok":false}')
        with self.assertRaises(Refusal):
            self.sync.sync("one", self.uri, force=True)
        self.reply("play")
        self.assertFalse(self.sync.sync("one", self.uri).get("unchanged"))
        self.assertFalse(self.sync.stop(only_unconfirmed=True)["stopped"])
        self.reply("pause", b'{"ok":false}')
        with self.assertRaises(Refusal):
            self.sync.stop()
        self.assertFalse(self.sync.stop()["stopped"])
        self.assertEqual(self.calls(), ["play", "play", "play", "pause"])
        self.reply("pause")
        self.assertTrue(self.sync.stop(again=True)["stopped"])
        self.assertTrue(self.sync.stop(again=True)["unchanged"])
        self.assertEqual(self.calls(), ["play", "play", "play", "pause", "pause"])
        self.assertFalse(self.sync.sync("one", self.uri).get("unchanged"))

    async def test_monitor_keeps_no_channel_for_a_declined_or_unanswered_start(self):
        local = LocalPlayback(spotify_sync=self.sync)
        segment = {"id": 7, "channel": "main", "track": {"source": TrackSource.SPOTIFY, "id": self.uri}}
        self.reply("play", b'{"ok":false}')
        with self.assertLogs("radio.air", "WARNING"):
            await local.play_segment_async(segment, self.home)
        self.assertIsNone(local.playing_channel)
        self.assertEqual(self.calls(), ["play"])
        self.reply("play", b'')
        with self.assertLogs("radio.air", "WARNING"):
            await local.play_segment_async(segment, self.home)
        self.assertIsNone(local.playing_channel)
        self.assertEqual(self.calls(), ["play", "play", "pause"])
        self.reply("play")
        await local.play_segment_async(segment, self.home)
        self.assertEqual(local.playing_channel, "main")
        await local.stop_async()
        self.assertEqual(self.calls(), ["play", "play", "pause", "play", "pause"])

    def test_unconfirmed_child_exit_prevents_replacement_or_successful_stop(self):
        from inputs import Refusal
        native = Mock(pid=7)
        native.poll.return_value = None
        native.wait.side_effect = subprocess.TimeoutExpired("local player", 1)
        driver = self.sync.soloist
        with patch.object(driver, "mode", "native"), patch.object(driver, "start_native_track", return_value=native) as start:
            self.sync.sync("one", self.uri)
            with self.assertRaises(Refusal):
                self.sync.sync("two", self.uri)
            start.assert_called_once()
            with self.assertRaises(Refusal):
                self.sync.stop()
            native.poll.return_value = 0
            self.assertTrue(self.sync.stop()["stopped"])
            self.assertIsNone(self.sync.ended_native_attempt())


class BroadcastStationCoreTests(unittest.IsolatedAsyncioTestCase):
    def setUp(self):
        self._tmp = tempfile.TemporaryDirectory()
        self.root = Path(self._tmp.name)
        self.data_dir = self.root / "data"
        self.data_dir.mkdir(mode=0o700)
        cfg = self.data_dir / "station.toml"
        cfg.write_text(SAMPLE_STATION_TOML, encoding="utf-8")
        os.chmod(cfg, 0o600)

        self.media_dir = self.root / "media"
        self.media_dir.mkdir(mode=0o700)
        self.state_dir = self.root / "state"
        self.now = datetime(2026, 12, 13, 17, 0, tzinfo=ZoneInfo("Asia/Seoul")).timestamp()

        self.store = RadioStore(self.state_dir)
        self.config = LiveConfig(self.data_dir, dynamic_provider=self.store.list_dynamic_channels)
        self.search = TrackSearcher(self.store, allow_youtube=False)
        self.voice = FakeVoice(self.store.audio_dir)
        self.air = AirEngine(
            self.store,
            self.config,
            self.voice,
            local_playback=LocalPlayback(enabled=False),
            wired_outputs={
                "air", "cue", "requests",
                "mic-host-a", "mic-host-b", "panel-guest-c",
            },
            clock=lambda: self.now,
        )
        self.hub = BroadcastHub(
            self.state_dir,
            clock=lambda: self.now,
            ffmpeg=shutil.which("ffmpeg"),
            allowed_roots=(self.media_dir,),
        )
        self.store.register_close(self.hub.close)
        self.worker = RadioWorker(self.store, self.config, self.search, self.air, hub=self.hub)
        from radio_fixture import attach_station_host
        attach_station_host(self, self.worker)

    def tearDown(self):
        self.store.close()
        self._tmp.cleanup()

    async def _keeper(self, name: str, tool: str, args: dict) -> dict:
        return await self.worker.call("lane_call", {
            "tool": tool,
            "arguments": args,
            "caller": {"kind": "keeper", "name": name},
        })

    async def _operator(self, tool: str, args: dict) -> dict:
        return await self.worker.call("lane_operator", {"tool": tool, "arguments": args})

    async def test_apple_music_store_search_and_public_projection(self):
        self.assertEqual(apple_song_id("https://music.apple.com/kr/song/1440857781"), "1440857781")
        self.assertEqual(apple_song_id("https://music.apple.com/us/album/foo/123?i=987654321"), "987654321")
        self.assertIsNone(apple_song_id("https://evil.example/song/1440857781"))

        tr = self.store.upsert_track(
            track_id="https://music.apple.com/us/song/1440857781",
            source=TrackSource.APPLE_MUSIC,
            artist="Ryuichi Sakamoto",
            title="Merry Christmas Mr. Lawrence",
            seconds=280,
            tags=["ost"],
        )
        self.assertEqual(tr["id"], "apple:1440857781")
        res = await self._keeper("host-a", "radio_search", {
            "query": "https://music.apple.com/us/song/1440857781",
            "source": "apple_music",
        })
        self.assertFalse(res.get("isError"))
        tracks = res["structuredContent"]["tracks"]
        self.assertEqual(len(tracks), 1)
        self.assertEqual(tracks[0]["apple_song"], "1440857781")
        self.assertEqual(tracks[0]["url"], "https://music.apple.com/us/song/1440857781")

    async def test_media_vault_confinement_existing_and_generated_media(self):
        # A failed read leaves the registration available for a clean retry.
        allowed_img = self.media_dir / "cover.png"
        registration = {
            "action": "register",
            "title": "Studio Cover",
            "file_path": str(allowed_img),
            "channel": "main",
            "tags": ["cover"],
        }
        missing = await self._keeper("host-a", "radio_media", registration)
        self.assertTrue(missing["isError"])
        self.assertEqual(missing["structuredContent"]["code"], "unreadable_media")
        self.assertEqual(missing["_meta"]["io.github.jeong-sik/masc.lane.failure"]["effect"], "proven_pre_effect")
        self.assertEqual(self.hub.vault.search(), [])

        allowed_img.write_bytes(TINY_PNG)
        os.chmod(allowed_img, 0o600)
        reg = await self._keeper("host-a", "radio_media", registration)
        self.assertFalse(reg.get("isError"))
        asset = reg["structuredContent"]["asset"]
        self.assertEqual(asset["kind"], "image")
        self.assertEqual(asset["origin"], "existing")
        self.assertEqual(asset["asset_id"], hashlib.sha256(TINY_PNG).hexdigest())
        self.assertEqual(asset["media_path"], f"/media/{asset['asset_id']}")
        vault = self.hub.vault
        png_meta = vault.lookup_file_meta(asset["asset_id"])
        assert png_meta is not None
        filename, mime, size = png_meta
        self.assertEqual((mime, size), ("image/png", len(TINY_PNG)))
        png_bytes = await asyncio.to_thread(
            vault.verify_and_read_slice, filename, size, asset["asset_id"], 0, size - 1,
        )
        self.assertEqual(png_bytes, TINY_PNG)

        # 2. Outside --media-dir is strictly forbidden for Keeper (proven_pre_effect!)
        outside_img = self.root / "secret.png"
        outside_img.write_bytes(TINY_PNG)
        bad_keeper = await self._keeper("host-a", "radio_media", {
            "action": "register",
            "title": "Outside File",
            "file_path": str(outside_img),
        })
        self.assertTrue(bad_keeper.get("isError"))
        self.assertEqual(bad_keeper["structuredContent"]["code"], "path_forbidden")
        self.assertEqual(bad_keeper["_meta"]["io.github.jeong-sik/masc.lane.failure"]["effect"], "proven_pre_effect")

        # 3. Symlink inside --media-dir pointing outside is rejected (proven_pre_effect!)
        sym = self.media_dir / "escape.png"
        sym.symlink_to(outside_img)
        bad_sym = await self._keeper("host-a", "radio_media", {
            "action": "register",
            "title": "Escape Symlink",
            "file_path": str(sym),
        })
        self.assertTrue(bad_sym.get("isError"))
        self.assertEqual(bad_sym["structuredContent"]["code"], "invalid_media")
        self.assertEqual(bad_sym["_meta"]["io.github.jeong-sik/masc.lane.failure"]["effect"], "proven_pre_effect")

        # 4. Operator CAN register owner file outside --media-dir
        op_reg = await self._operator("radio_media", {
            "action": "register",
            "title": "Operator Cover",
            "file_path": str(outside_img),
        })
        self.assertEqual(op_reg["structuredContent"]["status"], "confirmed")

        # 5. Official external URLs (YouTube, Apple Music, Spotify) register cleanly; arbitrary URL rejected
        for url, expected_kind in (
            ("https://www.youtube.com/watch?v=dQw4w9WgXcQ", "youtube"),
            ("https://music.apple.com/us/song/1440857781", "apple_music"),
            ("spotify:track:4cOdK2wGLETKBW3PvgPWqT", "spotify"),
        ):
            r = await self._keeper("host-a", "radio_media", {"action": "register", "title": expected_kind, "url": url})
            self.assertFalse(r.get("isError"))
            self.assertEqual(r["structuredContent"]["asset"]["kind"], expected_kind)

        bad_url = await self._keeper("host-a", "radio_media", {
            "action": "register", "title": "Evil", "url": "https://evil.example/a.mp4",
        })
        self.assertTrue(bad_url.get("isError"))
        self.assertEqual(bad_url["_meta"]["io.github.jeong-sik/masc.lane.failure"]["effect"], "proven_pre_effect")

        # 6. Auto-generated 16:9 SVG scene card (escapes XSS characters!)
        gen_img = await self._keeper("host-a", "radio_generate", {
            "kind": "image",
            "title": "Midnight <script>alert(1)</script> Show",
            "prompt": "Warm amber studio horizon",
            "channel": "main",
            "mood": "amber",
        })
        self.assertFalse(gen_img.get("isError"))
        svg_asset = gen_img["structuredContent"]["asset"]
        self.assertEqual(svg_asset["mime"], "image/svg+xml")
        svg_id = svg_asset["asset_id"]
        svg_meta = vault.lookup_file_meta(svg_id)
        assert svg_meta is not None
        filename, mime, size = svg_meta
        self.assertEqual((mime, size), (svg_asset["mime"], svg_asset["bytes"]))
        svg_bytes = await asyncio.to_thread(
            vault.verify_and_read_slice, filename, size, svg_id, 0, size - 1,
        )
        assert svg_bytes is not None
        self.assertEqual(hashlib.sha256(svg_bytes).hexdigest(), svg_id)
        self.assertIn(b"&lt;script&gt;", svg_bytes)
        self.assertNotIn(b"<script>", svg_bytes)

        # 7. A change to the final byte must invalidate even a request for the first byte.
        tamper_path = await vault.file_path_async(svg_id)
        assert tamper_path is not None
        tamper_path.write_bytes(svg_bytes[:-1] + bytes([svg_bytes[-1] ^ 1]))
        os.utime(tamper_path, (0, 0))  # Distinct cache stamp even on coarse filesystems.
        self.assertIsNone(await asyncio.to_thread(vault.verify_and_read_slice, filename, size, svg_id, 0, 0))
        self.assertIsNone(vault.file_path(svg_id))
        tamper_path.write_bytes(svg_bytes)
        self.assertEqual(
            await asyncio.to_thread(vault.verify_and_read_slice, filename, size, svg_id, 0, 0),
            svg_bytes[:1],
        )

        # 8. Built-in FFmpeg audio & video generation when ffmpeg is present
        if shutil.which("ffmpeg"):
            gen_aud = await self._keeper("host-a", "radio_generate", {
                "kind": "audio",
                "title": "Ambient Bed",
                "prompt": "Warm synth pad",
                "duration": 2.5,
            })
            self.assertFalse(gen_aud.get("isError"))
            aud_asset = gen_aud["structuredContent"]["asset"]
            self.assertEqual(aud_asset["mime"], "audio/mpeg")
            self.assertGreater(aud_asset["bytes"], 1000)

            gen_vid = await self._keeper("host-a", "radio_generate", {
                "kind": "video",
                "title": "Station Visual Bumper",
                "prompt": "Slow amber gradient",
                "duration": 2.0,
                "source_image": asset["asset_id"],
                "source_audio": aud_asset["asset_id"],
            })
            self.assertFalse(gen_vid.get("isError"))
            vid_asset = gen_vid["structuredContent"]["asset"]
            self.assertEqual(vid_asset["mime"], "video/mp4")
            self.assertGreater(vid_asset["bytes"], 2000)

    async def test_pluggable_generator_hook_and_stage_director_interrupt(self):
        gen_script = self.root / "gen_img.py"
        gen_script.write_text(
            "#!/usr/bin/env python3\n"
            "import argparse, pathlib\n"
            "p = argparse.ArgumentParser(); p.add_argument('--output-dir', required=True)\n"
            "out = pathlib.Path(p.parse_args().output_dir) / 'frame.png'\n"
            f"out.write_bytes({TINY_PNG!r})\n",
            encoding="utf-8",
        )
        os.chmod(gen_script, 0o700)
        self.hub.vault.image_gen = gen_script

        gen = await self._keeper("host-a", "radio_generate", {
            "kind": "image", "title": "Hooked Frame", "prompt": "Custom gen",
        })
        self.assertFalse(gen.get("isError"))
        img_id = gen["structuredContent"]["asset"]["asset_id"]
        self.assertEqual(gen["structuredContent"]["asset"]["mime"], "image/png")

        # Cue initial scripted stage on main + cinema
        c1 = await self._keeper("host-a", "radio_cue", {
            "channel": "main",
            "mode": "scripted",
            "title": "Opening Feature",
            "duration": 300,
            "visual_asset": img_id,
            "video_url": "https://www.youtube.com/watch?v=dQw4w9WgXcQ",
            "show_video": True,
            "speakers": [{"name": "DJ Alpha", "role": "Host"}],
            "chyron": {"badge": "LIVE", "headline": "Opening Feature", "ticker": "Now broadcasting"},
            "request_id": "cue-open-1",
        })
        self.assertFalse(c1.get("isError"))
        self.assertFalse(c1["structuredContent"]["cue"]["duplicate"])

        # Duplicate request_id is idempotent
        c1_dup = await self._keeper("host-a", "radio_cue", {
            "channel": "main",
            "mode": "scripted",
            "title": "Opening Feature",
            "request_id": "cue-open-1",
        })
        self.assertTrue(c1_dup["structuredContent"]["cue"]["duplicate"])

        # Cross-channel authority: host-a cannot cue cinema (hosted by host-b)
        hijack = await self._keeper("host-a", "radio_cue", {
            "channel": "cinema", "mode": "ad_lib", "title": "Hijack",
        })
        self.assertTrue(hijack.get("isError"))
        self.assertEqual(hijack["_meta"]["io.github.jeong-sik/masc.lane.failure"]["effect"], "proven_pre_effect")

        # Cinema cue from host-b stays independent
        cin = await self._keeper("host-b", "radio_cue", {
            "channel": "cinema", "mode": "talk_show", "title": "Director Commentary", "duration": 200,
        })
        self.assertFalse(cin.get("isError"))

        # Interrupt ad-lib on main truncates c1 without affecting cinema
        self.now += 15.0
        c2 = await self._keeper("host-a", "radio_cue", {
            "channel": "main",
            "mode": "ad_lib",
            "title": "Breaking Listener Call",
            "duration": 60,
            "interrupt": True,
        })
        self.assertFalse(c2.get("isError"))
        self.assertEqual(self.hub.stage.active_cue("main", now=self.now)["title"], "Breaking Listener Call")
        self.assertEqual(self.hub.stage.active_cue("cinema", now=self.now)["title"], "Director Commentary")

        # Status payload exposes active stage cue and broadcast summary
        st = await self._keeper("host-a", "radio_status", {"channel": "main"})
        self.assertEqual(st["structuredContent"]["channel"]["stage"]["title"], "Breaking Listener Call")
        self.assertGreaterEqual(st["structuredContent"]["station"]["broadcast"]["media"]["total"], 1)

    async def test_voice_mastering_padding_and_runtime_tts_fallback(self):
        # 1. Mastering passes through when ffmpeg is None
        sample = b"ID3FAKEAUDIO"
        synth_noff = VoiceSynthesizer(self.store.audio_dir, ffmpeg=None)
        synth_noff.ffmpeg = None
        self.assertEqual(synth_noff._master_audio_bytes(sample, ".mp3"), sample)

        # 2. When ffmpeg exists, mastering adds lead-in/tail padding and produces valid MP3
        ffmpeg = shutil.which("ffmpeg")
        if ffmpeg:
            with tempfile.TemporaryDirectory() as tmp:
                raw_mp3 = Path(tmp) / "raw.mp3"
                subprocess.run(
                    [
                        ffmpeg, "-v", "error", "-nostdin", "-y",
                        "-f", "lavfi", "-i", "sine=frequency=440:duration=0.4",
                        "-c:a", "libmp3lame", "-b:a", "128k", str(raw_mp3),
                    ],
                    check=True,
                )
                raw_bytes = raw_mp3.read_bytes()
                synth_ff = VoiceSynthesizer(self.store.audio_dir, ffmpeg=ffmpeg)
                padded = synth_ff._master_audio_bytes(raw_bytes, ".mp3")
                self.assertGreater(len(padded), len(raw_bytes))

        # 3. Runtime TTS fallback via mock `masc voice-render` binary writing audio to stdout
        fake_bin = self.root / "bin"
        fake_bin.mkdir(mode=0o700)
        masc_mock = fake_bin / "masc"
        marker = b"ID3RUNTIME_TTS_BYTES_" * 10
        masc_mock.write_text(
            "#!/usr/bin/env python3\n"
            "import sys\n"
            "args = sys.argv[1:]\n"
            "assert args[0] == 'voice-render'\n"
            "assert '--base-path' in args and '--agent' in args and '--port' in args\n"
            f"sys.stdout.buffer.write({marker!r})\n",
            encoding="utf-8",
        )
        os.chmod(masc_mock, 0o700)

        old_path = os.environ.get("PATH", "")
        try:
            os.environ["PATH"] = f"{fake_bin}{os.pathsep}{old_path}"
            synth = VoiceSynthesizer(
                self.store.audio_dir,
                ffmpeg=None,
                runtime_tts=True,
                base_path=self.root,
                masc_port=8935,
            )
            # Disable ffmpeg so macOS say fallback cannot mask runtime TTS failure
            synth.ffmpeg = None
            fname, dur = await synth.synthesize("host-a", "안녕하세요 테스트 방송입니다", key="rt-tts-1")
            self.assertIsNotNone(fname)
            self.assertGreater(dur, 0.0)
            audio_path = self.store.audio_dir / fname
            self.assertTrue(audio_path.is_file())
            self.assertEqual(audio_path.stat().st_mode & 0o077, 0)
            self.assertEqual(audio_path.read_bytes(), marker)
        finally:
            os.environ["PATH"] = old_path

    async def test_stop_clears_cues_and_preeffect_refusals(self):
        # 1. radio_cue accepts full Apple Music URL and radio_control(stop) clears stage_cues
        c_apple = await self._keeper("host-a", "radio_cue", {
            "channel": "main",
            "mode": "audio",
            "title": "Apple Feature",
            "apple_music": "https://music.apple.com/kr/song/1440857781",
            "duration": 120,
        })
        self.assertFalse(c_apple.get("isError"))
        self.assertEqual(c_apple["structuredContent"]["cue"]["apple_music"], "1440857781")
        self.assertIsNotNone(self.hub.stage.active_cue("main", now=self.now))

        stop_res = await self._keeper("host-a", "radio_control", {"command": "stop", "channel": "main"})
        self.assertFalse(stop_res.get("isError"))
        self.assertGreaterEqual(stop_res["structuredContent"]["cleared_cues"], 1)
        self.assertIsNone(self.hub.stage.active_cue("main", now=self.now))

        # 2. MediaVault pre-effect refusals: missing ffmpeg & SVG source_image for built-in video
        svg = await self._keeper("host-a", "radio_generate", {
            "kind": "image", "title": "Card", "prompt": "Warm sunset",
        })
        svg_id = svg["structuredContent"]["asset"]["asset_id"]
        bad_svg_vid = await self._keeper("host-a", "radio_generate", {
            "kind": "video", "title": "Bad Vid", "prompt": "Try svg", "source_image": svg_id,
        })
        self.assertTrue(bad_svg_vid.get("isError"))
        self.assertEqual(bad_svg_vid["_meta"]["io.github.jeong-sik/masc.lane.failure"]["effect"], "proven_pre_effect")

        orig_ff = self.hub.vault.ffmpeg
        try:
            self.hub.vault.ffmpeg = None
            no_ff = await self._keeper("host-a", "radio_generate", {
                "kind": "audio", "title": "No FF", "prompt": "Ambient",
            })
            self.assertTrue(no_ff.get("isError"))
            self.assertEqual(no_ff["structuredContent"]["code"], "ffmpeg_unavailable")
            self.assertEqual(no_ff["_meta"]["io.github.jeong-sik/masc.lane.failure"]["effect"], "proven_pre_effect")
        finally:
            self.hub.vault.ffmpeg = orig_ff


    async def _station_audio(self, artist="North Quartet", title="Last Train"):
        sample = self.media_dir / "song.mp3"
        sample.write_bytes(b"ID3 test station audio" * 24)
        sample.chmod(0o600)
        result = await self._keeper("host-a", "radio_media", {
            "action": "register", "title": title, "artist": artist,
            "file_path": str(sample), "duration": 184,
        })
        self.assertFalse(result["isError"], result)
        return result["structuredContent"]["track"]["id"]

    def _automatic_file_pair(self, file_id, pin=None):
        self.search.allow_live_network = False
        self.store.upsert_track(
            track_id="ytRecord001", source=TrackSource.YOUTUBE,
            seconds=184, artist="North Quartet", title="Last Train",
        )
        self.store.upsert_track(
            track_id="apple:112244", source=TrackSource.APPLE_MUSIC,
            seconds=184, artist="North Quartet", title="Last Train",
        )
        cfg = SAMPLE_STATION_TOML.replace("[station]", "[station]\nprefer_auto_sources = true")
        cfg += f'\n[[recordings]]\ntracks = ["apple:112244", "{file_id}"]\n'
        if pin:
            cfg += f'[recordings.local_sha256]\n"{file_id}" = "{pin}"\n'
        (self.data_dir / "station.toml").write_text(cfg)
        self.config.reload_strict()

    async def _first_automatic_file(self):
        result = await self._keeper("host-a", "radio_search", {
            "query": "North Quartet - Last Train", "limit": 1,
        })
        self.assertFalse(result["isError"], result)
        return result["structuredContent"]["tracks"][0]

    async def test_automatic_file_checks_local_pin_and_music_directory(self):
        path = self.media_dir / "original.mp3"
        path.write_bytes(b"original")
        path.chmod(0o600)
        tid = "local:" + "a" * 64
        self.store.upsert_track(track_id=tid, source=TrackSource.LOCAL, local_path=str(path),
                                seconds=184, artist="Station", title="Master")
        self._automatic_file_pair(tid, hashlib.sha256(path.read_bytes()).hexdigest())
        self.assertEqual((await self._first_automatic_file())["id"], "ytRecord001")
        self.search.music_dir = self.media_dir
        chosen = await self._first_automatic_file()
        self.assertEqual((chosen["id"], chosen["auto_sources"]), ("apple:112244", ["local"]))
        path.write_bytes(b"replaced")
        self.assertEqual((await self._first_automatic_file())["id"], "ytRecord001")
        exact = await self._keeper("host-a", "radio_search", {"query": "apple:112244"})
        row, = exact["structuredContent"]["tracks"]
        self.assertEqual((row["id"], row["auto_sources"]), ("apple:112244", []))
        path.unlink()
        result = await self._keeper("host-a", "radio_status", {"channel": "main"})
        tracks = result["structuredContent"]["channel"]["suggested_tracks"]
        self.assertEqual(tracks[0]["id"], "ytRecord001")
        self.assertFalse(any(t["auto_sources"] for t in tracks if t["id"] in (tid, "apple:112244")))

    async def test_automatic_file_checks_vault_content_for_declared_recordings(self):
        tid = await self._station_audio("Station", "Master")
        self._automatic_file_pair(tid)
        chosen = await self._first_automatic_file()
        self.assertEqual((chosen["id"], chosen["auto_sources"]), ("apple:112244", ["vault"]))
        path = await self.hub.vault.file_path_async(tid.removeprefix("vault:"))
        path.write_bytes(b"x" * path.stat().st_size)
        self.assertEqual((await self._first_automatic_file())["id"], "ytRecord001")
        path.unlink()
        self.assertEqual((await self._first_automatic_file())["id"], "ytRecord001")
        health = await self._keeper("host-a", "radio_status", {"channel": "main"})
        songs = health["structuredContent"]["channel"]["suggested_tracks"]
        self.assertFalse(any(t["auto_sources"] for t in songs if t["id"] in (tid, "apple:112244")))

    async def test_automatic_file_rechecks_direct_and_equivalent_after_catalog_wait(self):
        path = self.media_dir / "same.mp3"
        path.write_bytes(b"original")
        path.chmod(0o600)
        self.search.music_dir = self.media_dir
        tid = "local:" + "a" * 64
        self.store.upsert_track(track_id=tid, source=TrackSource.LOCAL, local_path=str(path),
                                seconds=184, artist="North Quartet", title="Last Train")
        self._automatic_file_pair(tid, hashlib.sha256(path.read_bytes()).hexdigest())
        self.assertEqual((await self._first_automatic_file())["id"], tid)
        catalog = self.search._mixed_catalog

        async def replace(*args, **kw):
            rows = await catalog(*args, **kw)
            path.write_bytes(b"replaced")
            return rows

        with patch.object(self.search, "_mixed_catalog", side_effect=replace):
            self.assertEqual((await self._first_automatic_file())["id"], "ytRecord001")
        self.assertEqual((await self._first_automatic_file())["id"], "ytRecord001")
        (self.data_dir / "station.toml").write_text("[[recordings")
        self.assertEqual((await self._first_automatic_file())["id"], "ytRecord001")
        path.write_bytes(b"original")
        hit = await self._keeper("host-a", "radio_search", {"query": "apple:112244"})
        self.assertEqual(hit["structuredContent"]["tracks"][0]["auto_sources"], [])

    async def test_automatic_file_refills_a_shortlist_lost_during_discovery(self):
        self.search.music_dir = self.media_dir
        self.search.allow_live_network = True
        self.store.upsert_track(track_id="apple:112244", source=TrackSource.APPLE_MUSIC,
                                seconds=184, artist="North Quartet", title="Last Train", now=self.now)
        alias = self.media_dir / "station.mp3"
        tid = "local:" + "a" * 64
        self.store.upsert_track(track_id=tid, source=TrackSource.LOCAL, local_path=str(alias),
                                seconds=184, artist="Studio", title="Master")
        cfg = SAMPLE_STATION_TOML.replace("[station]", "[station]\nprefer_auto_sources = true")
        cfg += f'\n[[recordings]]\ntracks = ["apple:112244", "{tid}"]\n'
        cfg += f'[recordings.local_sha256]\n"{tid}" = "{hashlib.sha256(b"master").hexdigest()}"\n'
        (self.data_dir / "station.toml").write_text(cfg)
        files = []
        for n in range(2):
            self.store.upsert_track(track_id="spotify:track:" + str(n) * 22, source=TrackSource.SPOTIFY,
                                    seconds=184, artist="North Quartet", title="Last Train", now=self.now + n + 1)
            path = self.media_dir / f"take-{n}.mp3"
            path.write_bytes(b"take")
            path.chmod(0o600)
            files.append(path)
            self.store.upsert_track(track_id=f"local:{n:064x}", source=TrackSource.LOCAL,
                                    local_path=str(path), seconds=184, artist="North Quartet",
                                    title="Last Train", now=self.now + n + 3)

        def remove(*args):
            for path in files:
                path.unlink()
            alias.write_bytes(b"master")
            alias.chmod(0o600)
            return []

        with patch.object(self.search, "_search_spotify_api_sync", side_effect=remove), \
                patch.object(self.search, "_discover_itunes_sync", return_value=[]):
            result = await self._keeper("host-a", "radio_search", {"query": "North Quartet", "limit": 1})
        self.assertEqual([(t["id"], t["auto_sources"]) for t in result["structuredContent"]["tracks"]],
                         [("apple:112244", ["local"])])
        self.assertFalse(any(p.exists() for p in files))

    async def test_automatic_file_rechecks_survivors_after_an_empty_refill(self):
        self.search.music_dir = self.media_dir
        self.search.allow_live_network = False
        paths = []
        for n in range(3):
            path = self.media_dir / f"take-{n}.mp3"
            path.write_bytes(b"recording")
            path.chmod(0o600)
            paths.append(path)
            self.store.upsert_track(track_id=f"local:{n:064x}", source=TrackSource.LOCAL,
                                    local_path=str(path), seconds=184, artist="North Quartet",
                                    title="Last Train", now=self.now - n)
        catalog = self.search._mixed_catalog

        async def remove(*args, **kw):
            result = await catalog(*args, **kw)
            if result:
                paths[1].unlink()
                paths[2].unlink()
            else:
                paths[0].unlink()
            return result

        with patch.object(self.search, "_mixed_catalog", side_effect=remove):
            result = await self._keeper("host-a", "radio_search", {"query": "North Quartet", "limit": 1})
        self.assertFalse(any(path.exists() for path in paths))
        self.assertEqual(result["structuredContent"]["tracks"], [])

    async def test_automatic_file_rechecks_deleted_direct_file_without_a_group(self):
        tid = await self._station_audio()
        path = await self.hub.vault.file_path_async(tid.removeprefix("vault:"))
        self.store.upsert_track(track_id="ytRecord001", source=TrackSource.YOUTUBE,
                                seconds=184, artist="North Quartet", title="Last Train")
        (self.data_dir / "station.toml").write_text(
            SAMPLE_STATION_TOML.replace("[station]", "[station]\nprefer_auto_sources = true"))
        self.search.allow_live_network = True

        def remove(*args):
            path.unlink()
            return []

        with patch.object(self.search, "_search_spotify_api_sync", side_effect=remove), \
                patch.object(self.search, "_discover_itunes_sync", return_value=[]):
            self.assertEqual((await self._first_automatic_file())["id"], "ytRecord001")
        self.assertFalse(path.exists())

    async def test_mixed_search_skips_missing_or_changed_vault_audio_before_ranking(self):
        async def first():
            result = await self._keeper("host-a", "radio_search", {
                "query": "North Quartet - Last Train", "limit": 1,
            })
            self.assertFalse(result["isError"], result)
            return result["structuredContent"]["tracks"][0]["id"]

        topic = self.store.upsert_track(
            source=TrackSource.YOUTUBE, track_id="ytRecord001", seconds=184,
            artist="North Quartet", title="Last Train", channel="North Quartet - Topic",
        )["id"]
        for i in range(41):
            self.store.upsert_track(
                source=TrackSource.VAULT, track_id=f"vault:{i:064x}", seconds=184,
                artist="North Quartet", title="Last Train",
            )
        self.assertEqual(await first(), topic)
        direct = await self._station_audio()
        self.assertEqual(await first(), direct)
        path = await self.hub.vault.file_path_async(direct.removeprefix("vault:"))
        self.assertIsNotNone(path)
        path.write_bytes(b"x" * path.stat().st_size)
        self.assertEqual(await first(), topic)
        path.unlink()
        self.assertEqual(await first(), topic)

    async def test_mixed_search_surfaces_the_requested_version_before_asking_for_player_access(self):
        offline = TrackSearcher(self.store, allow_youtube=False, allow_live_network=False)
        query = "North Quartet - Last Train"

        def register(source, track_id, *, title="Last Train", channel=""):
            return self.store.upsert_track(
                track_id=track_id, source=source, artist="North Quartet", title=title,
                seconds=184, channel=channel,
            )["id"]

        topic = register(TrackSource.YOUTUBE, "ytRecord001", channel="North Quartet - Topic")
        spotify = register(TrackSource.SPOTIFY, "spotify:track:" + "A" * 22)
        apple = register(TrackSource.APPLE_MUSIC, "apple:123456789")
        register(TrackSource.YOUTUBE, "ytTribut001", channel="Tribute - Topic")
        register(TrackSource.VAULT, "vault:" + "e" * 64, title="Last Train (Live)")
        self.assertEqual((await offline.search(query, limit=1))[0]["id"], topic)
        direct = await self._station_audio()
        hits = await offline.search(query, limit=4, vault=self.hub.vault)
        self.assertEqual([h["id"] for h in hits], [direct, topic, spotify, apple])
        self.assertEqual((await offline.search(query, source="spotify", limit=1))[0]["id"], spotify)
        self.assertEqual((await offline.search(apple))[0]["id"], apple)
        with patch.object(self.store, "recently_played_track_ids", return_value={direct, topic}):
            self.assertEqual((await offline.search(query, limit=1, vault=self.hub.vault))[0]["id"], spotify)

    async def test_mixed_search_surfaces_an_exact_artist_upload_without_claiming_an_equivalent(self):
        offline = TrackSearcher(self.store, allow_youtube=False, allow_live_network=False)
        query = "North Quartet - Last Train"
        def register(vid, uploader, title="Last Train"):
            return self.store.upsert_track(track_id=vid, source=TrackSource.YOUTUBE,
                                           artist="North Quartet", title=title, seconds=184, channel=uploader)
        paid = self.store.upsert_track(track_id="spotify:track:" + "A" * 22, source=TrackSource.SPOTIFY,
                                       artist="North Quartet", title="Last Train", seconds=183)
        register("ytCovers001", "North Quartet Covers")
        register("ytLive00001", "North Quartet", "Last Train (Live)")
        self.assertEqual((await offline.search(query, limit=1))[0]["id"], paid["id"])
        upload = register("ytArtist001", "NORTH QUARTET")
        self.assertEqual((await offline.search(query, limit=1))[0]["id"], upload["id"])
        self.assertEqual((await offline.search(query, source="spotify", limit=1))[0]["id"], paid["id"])
        with patch.object(self.store, "recently_played_track_ids", return_value={upload["id"]}):
            self.assertEqual((await offline.search(query, limit=1))[0]["id"], paid["id"])
        topic = register("ytRecord001", "North Quartet - Topic")
        self.assertEqual((await offline.search(query, limit=1))[0]["id"], topic["id"])
        # The first round gives each provider a turn. Within YouTube,
        # a matching Topic channel leads the artist's own upload.
        hits = await offline.search(query, limit=3)
        self.assertEqual([hit["id"] for hit in hits], [topic["id"], paid["id"], upload["id"]])
        with patch.object(self.store, "recently_played_track_ids", return_value={topic["id"]}):
            hits = await offline.search(query, limit=2)
            self.assertEqual([hit["id"] for hit in hits], [upload["id"], paid["id"]])

    async def test_mixed_search_keeps_artist_boundaries_and_discards_stale_local_suggestions(self):
        search = TrackSearcher(self.store, allow_youtube=False)
        for source, track_id, artist, title in (
            (TrackSource.SPOTIFY, "spotify:track:" + "B" * 22, "North Quartet", "Last Train"),
            (TrackSource.LOCAL, "local:" + "b" * 64, "North Quartet", "Last Train"),
        ):
            self.store.upsert_track(
                track_id=track_id, source=source, artist=artist, title=title,
                seconds=184, local_path=str(self.root / "missing.mp3"),
            )
        await self._station_audio("North", "Quartet Last Train")
        for root in (None, self.root):
            search.music_dir = root
            hits = await search.search("North Quartet - Last Train", limit=1, vault=self.hub.vault)
            self.assertEqual(hits[0]["source"], "spotify")
        self.assertEqual((await search.search("North - Quartet Last Train", limit=1, vault=self.hub.vault))[0]["source"], "vault")

    async def test_mixed_search_prefers_a_live_topic_over_partial_catalog_and_unrelated_uploads(self):
        self.store.upsert_track(
            track_id="otherYTube0", source=TrackSource.YOUTUBE, artist="North Quartet",
            title="Last Train (Live)", seconds=188,
        )
        self.store.upsert_track(
            track_id="spotify:track:" + "B" * 22, source=TrackSource.SPOTIFY,
            artist="North Quartet", title="Last Train", seconds=184,
        )
        search = TrackSearcher(self.store, yt_dlp="yt-dlp", allow_live_network=False)
        uploads = [
            {"id": "otherYTube1", "title": "Some other song", "channel": "Verified",
             "channel_is_verified": True, "duration": 240},
            {"id": "topicYTube1", "title": "Last Train", "channel": "North Quartet - Topic", "duration": 184},
        ]
        with patch("search.asyncio.create_subprocess_exec") as spawn, \
                patch.object(search, "_credits", return_value=[("Verified", "Some other song"), ("North Quartet", "Last Train")]):
            spawn.return_value.returncode = 0
            spawn.return_value.communicate.return_value = ("\n".join(map(json.dumps, uploads)).encode(), b"")
            hits = await search.search("North Quartet - Last Train", limit=1)
        self.assertEqual(hits[0]["id"], "topicYTube1")

    async def test_recent_artist_upload_cannot_hide_an_unplayed_take_on_one_channel(self):
        original = self.store.upsert_track(track_id="ytArtist001", source=TrackSource.YOUTUBE,
                                           artist="North Quartet", title="Last Train", channel="North Quartet",
                                           seconds=184)
        self.store.enqueue_segment(channel="main", kind=SegmentKind.TRACK, track_id=original["id"],
                                   duration=184, now=self.now)
        search = TrackSearcher(self.store, yt_dlp="yt-dlp", allow_live_network=False)
        uploads = [
            {"id": "ytLabel0001", "title": "North Quartet - Last Train", "channel": "Acme Music", "duration": 183},
            {"id": "ytArtist001", "title": "Last Train", "channel": "North Quartet", "duration": 184},
        ]
        with patch("search.asyncio.create_subprocess_exec") as spawn, \
                patch.object(search, "_credits", return_value=[("North Quartet", "Last Train")] * 2):
            spawn.return_value.returncode = 0
            spawn.return_value.communicate.return_value = ("\n".join(map(json.dumps, uploads)).encode(), b"")
            first, = await search.search("North Quartet - Last Train", channel="main", limit=1)
            other, = await search.search("North Quartet - Last Train", channel="cinema", limit=1)
        self.assertEqual((first["id"], first["recently_played"]), ("ytLabel0001", False))
        self.assertEqual((other["id"], other["recently_played"]), ("ytArtist001", False))

    async def test_short_mixed_search_does_not_pull_unrelated_catalog_rows_into_rotation(self):
        search = TrackSearcher(self.store, allow_youtube=False)
        self.store.upsert_track(
            source=TrackSource.SPOTIFY, track_id="spotify:track:" + "A" * 22, seconds=203,
            artist="North Quartet", title="A Completely Different Song",
        )
        for idx, suffix in enumerate(("Live", "Mix")):
            self.store.upsert_track(
                source=TrackSource.APPLE_MUSIC, track_id=f"apple:12345678{idx}", seconds=190,
                artist="North Quartet", title=f"Last Train ({suffix})",
            )
        hits = await search.search("North Quartet - Last Train", limit=1)
        self.assertEqual(hits[0]["source"], "apple_music")

    async def test_mixed_search_keeps_artist_boundaries_in_provider_cache(self):
        search = TrackSearcher(self.store, allow_youtube=False, allow_live_network=True)

        def provider(query, _limit, _country, _unanswered):
            artist, title = query.split(" - ")
            sid = "123456781" if artist == "North" else "123456782"
            return [{"id": f"apple:{sid}", "artist": artist, "title": title, "seconds": 190}]

        with (
            patch.object(search, "_discover_itunes_sync", side_effect=provider),
            patch.object(search, "_search_spotify_api_sync", return_value=[]),
        ):
            first = await search.search("North - Quartet Last Train", limit=1, vault=self.hub.vault)
            second = await search.search("North Quartet - Last Train", limit=1)
        self.assertEqual([first[0]["artist"], second[0]["artist"]], ["North", "North Quartet"])

    async def test_mixed_search_skips_unservable_local_audio_before_limiting_candidates(self):
        search = TrackSearcher(self.store, allow_youtube=False, music_dir=self.root)
        self.store.upsert_track(
            source=TrackSource.YOUTUBE, track_id="ytRecord001", seconds=184,
            artist="North Quartet", title="Last Train", channel="North Quartet - Topic",
        )
        path = self.root / "large.wav"
        with path.open("wb") as audio:
            audio.truncate(128 * 1024 * 1024 + 1)
        for index in range(42):
            self.store.upsert_track(
                source=TrackSource.LOCAL, track_id=f"local:{index:064x}", seconds=184,
                artist="North Quartet", title="Last Train", local_path=str(path),
            )
        for query in ("North Quartet", "North Quartet Last Train"):
            self.assertEqual((await search.search(query, limit=1))[0]["id"], "ytRecord001")
        path.write_bytes(b"RIFF-test")
        self.assertEqual((await search.search("North Quartet Last Train", limit=1))[0]["source"], "local")
        path.unlink()
        path.mkdir()
        self.assertEqual((await search.search("North Quartet Last Train", limit=1))[0]["id"], "ytRecord001")

    async def test_search_ranks_the_version_a_different_channel_keeps_on_the_air(self):
        search = TrackSearcher(self.store, yt_dlp="yt-dlp", allow_live_network=False)
        song = self.store.upsert_track(
            source=TrackSource.YOUTUBE, track_id="ytRecord001", seconds=200,
            artist="North Quartet", title="Last Train (Live)", channel="North Quartet - Topic",
        )
        self.store.enqueue_segment(kind=SegmentKind.TRACK, channel="main", track_id=song["id"],
                                   duration=200, now=self.now)
        exact = self.store.upsert_track(source=TrackSource.SPOTIFY, track_id="spotify:track:" + "A" * 22,
                                        artist="North Quartet", title="Last Train", seconds=184)
        updated = dict(id=song["id"], artist="North Quartet", title="Last Train",
                       seconds=184, channel="North Quartet - Topic")
        with patch.object(search, "_fetch_youtube_candidates", return_value=Videos([updated])):
            first, = await search.search("North Quartet Last Train", channel="cinema", limit=1)
        self.assertEqual(first["id"], exact["id"])
        self.assertEqual(self.store.get_track(song["id"])["title"], song["title"])

    async def test_search_returns_the_committed_version_on_the_first_live_refresh(self):
        search = TrackSearcher(self.store, yt_dlp="yt-dlp", allow_live_network=False)
        self.store.upsert_track(
            source=TrackSource.YOUTUBE, track_id="ytRecord001", seconds=200,
            artist="North Quartet", title="Last Train (Live)", channel="North Quartet - Topic",
        )
        self.store.upsert_track(
            source=TrackSource.SPOTIFY, track_id="spotify:track:" + "A" * 22, seconds=184,
            artist="North Quartet", title="Last Train",
        )
        updated = dict(id="ytRecord001", artist="North Quartet", title="Last Train",
                       seconds=184, channel="North Quartet - Topic")
        with patch.object(search, "_fetch_youtube_candidates", return_value=Videos([updated])):
            hits = await search.search("North Quartet Last Train")
        self.assertEqual((hits[0]["id"], hits[0]["title"], hits[0]["seconds"]), ("ytRecord001", "Last Train", 184))
        self.assertEqual(hits[0]["channel"], "North Quartet - Topic")
        self.assertEqual(sum(row["id"] == "ytRecord001" for row in hits), 1)

    async def test_mixed_search_retains_the_existing_uploader_when_a_refresh_omits_it(self):
        search = TrackSearcher(self.store, yt_dlp="yt-dlp", allow_live_network=False)
        self.store.upsert_track(source=TrackSource.YOUTUBE, track_id="ytRecord001", seconds=200,
                                artist="North Quartet", title="Last Train (Live)", channel="North Quartet - Topic")
        self.store.upsert_track(source=TrackSource.SPOTIFY, track_id="spotify:track:" + "A" * 22, seconds=184,
                                artist="North Quartet", title="Last Train")
        updated = dict(id="ytRecord001", artist="North Quartet", title="Last Train", seconds=184, channel="")
        with patch.object(search, "_fetch_youtube_candidates", return_value=Videos([updated])):
            first, = await search.search("North Quartet Last Train", limit=1)
        self.assertEqual((first["id"], first["channel"], first["seconds"]), ("ytRecord001", "North Quartet - Topic", 184))

    async def test_multi_source_live_search_interleaving_vault_tracks_and_host_spotify_sync(self):
        # 1. SoundCloud canonical URL validation rejects reserved/malformed URLs
        self.assertEqual(
            soundcloud_track_url("https://soundcloud.com/artist-one/late-night-mix?utm=1"),
            "https://soundcloud.com/artist-one/late-night-mix",
        )
        self.assertIsNone(soundcloud_track_url("https://soundcloud.com/discover/sets"))
        self.assertIsNone(soundcloud_track_url("http://soundcloud.com/artist-one/late-night-mix"))

        # 2. Online TrackSearcher verifies direct Spotify / Apple / SoundCloud URLs via zero-auth oEmbed/Lookup
        #    and interleaves Spotify + Apple Music + YouTube on source="all"!
        sp_creds = self.data_dir / "spotify.toml"
        sp_creds.write_text('[spotify]\nclient_id = "cid"\nclient_secret = "csec"\n', encoding="utf-8")
        os.chmod(sp_creds, 0o600)
        online_search = TrackSearcher(
            self.store,
            allow_youtube=True,
            allow_live_network=True,
            spotify_toml=sp_creds,
        )
        online_search.yt_dlp = "/usr/bin/true"  # stubbed below

        with (
            patch.object(online_search, "_verify_spotify_oembed_sync", return_value={
                "id": "spotify:track:4cOdK2wGLETKBW3PvgPWqT",
                "artist": "Rick Astley",
                "title": "Never Gonna Give You Up",
                "seconds": 213,
                "url": "https://open.spotify.com/track/4cOdK2wGLETKBW3PvgPWqT",
            }),
            patch.object(online_search, "_verify_apple_lookup_sync", return_value={
                "id": "apple:1440857781",
                "artist": "Ryuichi Sakamoto",
                "title": "Energy Flow",
                "seconds": 270,
                "url": "https://music.apple.com/us/song/1440857781",
            }),
            patch.object(online_search, "_verify_soundcloud_oembed_sync", return_value={
                "artist": "Lofi Artist",
                "title": "Midnight Tape",
                "seconds": 195,
                "url": "https://soundcloud.com/lofi-artist/midnight-tape",
            }),
        ):
            r_sp = await online_search.search("https://open.spotify.com/track/4cOdK2wGLETKBW3PvgPWqT", actor="host-a")
            self.assertEqual(r_sp[0]["source"], TrackSource.SPOTIFY)
            r_ap = await online_search.search("https://music.apple.com/us/song/1440857781", actor="host-a")
            self.assertEqual(r_ap[0]["source"], TrackSource.APPLE_MUSIC)
            r_sc = await online_search.search("https://soundcloud.com/lofi-artist/midnight-tape", actor="host-a")
            self.assertEqual(r_sc[0]["source"], TrackSource.SOUNDCLOUD)

        # Interleaved round-robin mix on source="all" across Spotify + Apple Music + YouTube
        with (
            patch.object(online_search, "_search_spotify_api_sync", return_value=[{
                "id": "spotify:track:1111111111111111111111",
                "artist": "Tatsuro Yamashita",
                "title": "Sparkle",
                "seconds": 254,
                "url": "https://open.spotify.com/track/1111111111111111111111",
            }]),
            patch.object(online_search, "_discover_itunes_sync", return_value=[{
                "apple_song": "999000111",
                "artist": "Anri",
                "title": "Remember Summer Days",
                "seconds": 295,
                "url": "https://music.apple.com/us/song/999000111",
            }]),
            patch.object(online_search, "_fetch_youtube_candidates", return_value=Videos([{
                "id": "abcDEF12345",
                "artist": "Miki Matsubara",
                "title": "Stay With Me",
                "seconds": 312,
                "channel": "Official Topic",
            }])),
        ):
            mixed = await online_search.search("city pop 80s", source="all", limit=6, actor="host-a")
            sources = [tr["source"] for tr in mixed]
            self.assertIn(TrackSource.SPOTIFY, sources)
            self.assertIn(TrackSource.APPLE_MUSIC, sources)
            self.assertIn(TrackSource.YOUTUBE, sources)

        # 3. Vault audio generated/registered is mirrored to catalog and playable via radio_play
        audio_sample = self.media_dir / "bed.mp3"
        audio_sample.write_bytes(b"ID3VAULT_TRACK_AUDIO_BYTES" * 16)
        os.chmod(audio_sample, 0o600)
        reg_aud = await self._keeper("host-a", "radio_media", {
            "action": "register",
            "title": "Station Lo-Fi Bed",
            "artist": "House Producer",
            "file_path": str(audio_sample),
            "duration": 18,
        })
        self.assertFalse(reg_aud.get("isError"))
        mirrored_track = reg_aud["structuredContent"]["track"]
        self.assertEqual(mirrored_track["source"], "vault")
        self.assertTrue(mirrored_track["id"].startswith("vault:"))
        self.assertTrue(mirrored_track["audio_url"].startswith("/media/"))

        play_v = await self._keeper("host-a", "radio_play", {
            "channel": "main", "track_id": mirrored_track["id"],
        })
        self.assertFalse(play_v.get("isError"))

        # 4. Host-side AirEngine + LocalPlayback automatically syncs (with seg:<id> key) and stops SpotifySync on local_channel
        fake_sp = FakeSpotify(self.root / "auto-soloist")
        local_sp = LocalPlayback(enabled=False, spotify_sync=fake_sp)
        air_sp = AirEngine(
            self.store, self.config, self.voice,
            local_playback=local_sp, local_channel="cinema", clock=lambda: self.now,
        )
        sp_track = self.store.get_track("spotify:track:4cOdK2wGLETKBW3PvgPWqT")
        assert sp_track is not None
        seg = self.store.enqueue_segment(
            channel="cinema", kind=SegmentKind.TRACK, duration=200.0, speaker="host-b",
            speaker_name="DJ Beta", title="Spotify Live", track_id=sp_track["id"], now=self.now,
        )
        await air_sp.tick(self.now)
        self.assertEqual(fake_sp.synced, [(f"seg:{seg['id']}", "spotify:track:4cOdK2wGLETKBW3PvgPWqT")])
        await air_sp.shutdown()
        self.assertGreaterEqual(fake_sp.stopped, 1)

        # 5. Native Soloist 2.0 layout (<dir>/soloist + <dir>/data/) starts managed --single-track child and stops cleanly
        native_dir = self.root / "native-soloist"
        native_dir.mkdir(mode=0o700)
        (native_dir / "data").mkdir(mode=0o700)
        (native_dir / "cache").mkdir(mode=0o700)
        argv_log = native_dir / "argv.txt"
        native_bin = native_dir / "soloist"
        native_bin.write_text(
            f"#!/bin/sh\nprintf '%s\\n' \"$@\" > {json.dumps(str(argv_log))}\nsleep 30\n",
            encoding="utf-8",
        )
        os.chmod(native_bin, 0o700)
        sync_native = SpotifySync(Soloist(native_dir, device_name="Station 24"))
        res_start = sync_native.sync("seg:nat1", "spotify:track:4cOdK2wGLETKBW3PvgPWqT")
        self.assertEqual(res_start["mode"], "native")
        self.assertTrue(res_start["synced"])
        res_dup = sync_native.sync("seg:nat1", "spotify:track:4cOdK2wGLETKBW3PvgPWqT")
        self.assertTrue(res_dup.get("unchanged"))
        res_stop = sync_native.stop()
        self.assertTrue(res_stop["stopped"])
        self.assertIsNone(sync_native._proc)
        if argv_log.exists():
            args_seen = argv_log.read_text(encoding="utf-8").splitlines()
            self.assertIn("--single-track", args_seen)
            self.assertIn("spotify:track:4cOdK2wGLETKBW3PvgPWqT", args_seen)

    async def test_multi_source_review_regressions_security_seeding_and_interleaving(self):
        from io import BytesIO
        import urllib.error
        import search as search_mod

        # P0-1: _NoRedirectHandler rejects 3xx redirects (never leaks Authorization headers)
        handler = search_mod._NoRedirectHandler()
        self.assertIsNone(handler.redirect_request(None, None, 302, "Found", {}, "http://127.0.0.1/steal"))

        # An eleven-digit Apple song number is also a syntactically valid video ID.
        library = self.data_dir / "library.json"
        library.write_text(json.dumps([
            {"apple_song": "1440857781", "artist": "Ten Digit", "title": "Apple 10", "seconds": 200},
            {"apple_song": "12345678901", "artist": "Eleven Digit", "title": "Apple 11", "seconds": 210},
            {"spotify_uri": "spotify:track:7GhIk7Il098yCjg4BQjzvb", "artist": "Sp", "title": "Sp Track", "seconds": 190},
            {"soundcloud_url": "https://soundcloud.com/MixedCase/TrackName", "artist": "SC", "title": "SC Track", "seconds": 180},
        ]), encoding="utf-8")
        library.chmod(0o600)
        counts = await import_library(
            "masc-addon-worker", self.store.state_dir, seed_file=library, music_dir=None, ffprobe=None,
        )
        self.assertEqual(counts, {"seeded_tracks": 4, "local_tracks": 0, "skipped": 0})
        t10 = self.store.get_track("apple:1440857781")
        t11 = self.store.get_track("apple:12345678901")
        self.assertIsNotNone(t10)
        self.assertIsNotNone(t11)
        self.assertEqual(t10["source"], TrackSource.APPLE_MUSIC)
        self.assertEqual(t11["source"], TrackSource.APPLE_MUSIC)
        self.assertIsNone(self.store.get_track("12345678901"))
        self.assertEqual(self.store.get_track("spotify:track:7GhIk7Il098yCjg4BQjzvb")["source"], TrackSource.SPOTIFY)
        cloud, = self.store.list_tracks(source=TrackSource.SOUNDCLOUD)
        self.assertEqual(cloud["url"], "https://soundcloud.com/mixedcase/trackname")
        # P3-2: SoundCloud URLs are canonicalized to lowercase for dedup
        self.assertEqual(
            soundcloud_track_url("https://soundcloud.com/MixedCase/TrackName"),
            "https://soundcloud.com/mixedcase/trackname",
        )
        self.assertIsNone(soundcloud_track_url("https://soundcloud.com/artist/popular-tracks"))

        # P1-4: source="all" STILL mixes live Spotify + Apple Music even when catalog already has >= limit YouTube rows!
        for idx in range(8):
            self.store.upsert_track(
                track_id=f"ytJazz0000{idx}",
                source=TrackSource.YOUTUBE,
                artist=f"YT Jazz {idx}",
                title=f"Midnight Jazz {idx}",
                seconds=210,
                added_by="seed",
            )
        online = TrackSearcher(self.store, allow_youtube=False, allow_live_network=True)
        with (
            patch.object(online, "_search_spotify_api_sync", return_value=[{
                "id": "spotify:track:2222222222222222222222",
                "artist": "Bill Evans",
                "title": "Midnight Jazz Live",
                "seconds": 240,
                "url": "https://open.spotify.com/track/2222222222222222222222",
            }]),
            patch.object(online, "_discover_itunes_sync", return_value=[{
                "apple_song": "555666777",
                "artist": "Chet Baker",
                "title": "Midnight Jazz Ballad",
                "seconds": 230,
                "url": "https://music.apple.com/us/song/555666777",
            }]),
        ):
            mixed = await online.search("Midnight Jazz", source="all", limit=6, actor="host-a")
            srcs = {tr["source"] for tr in mixed}
            self.assertIn(TrackSource.SPOTIFY, srcs)
            self.assertIn(TrackSource.APPLE_MUSIC, srcs)
            self.assertIn(TrackSource.YOUTUBE, srcs)

        # P2-3: Spotify token handles expires_in=None without crashing AND invalidates cached token on HTTP 401
        creds_path = self.data_dir / "spotify.toml"
        creds_path.write_text('[spotify]\nclient_id = "cid"\nclient_secret = "csec"\n', encoding="utf-8")
        os.chmod(creds_path, 0o600)
        sp_search = TrackSearcher(self.store, allow_youtube=False, allow_live_network=True, spotify_toml=creds_path)

        class _FakeResp:
            status = 200
            def __init__(self, payload: bytes):
                self._payload = payload
            def read(self, n=-1):
                return self._payload[:n] if n > 0 else self._payload
            def __enter__(self):
                return self
            def __exit__(self, *a):
                return False

        with patch.object(search_mod._NO_REDIRECT_OPENER, "open", return_value=_FakeResp(
            json.dumps({"access_token": "tok-123", "expires_in": None}).encode("utf-8")
        )):
            tok = sp_search._spotify_access_token_sync()
            self.assertEqual(tok, "tok-123")
            self.assertIsNotNone(sp_search._spotify_token)

        err_401 = urllib.error.HTTPError("https://api.spotify.com/v1/search", 401, "Unauthorized", {}, BytesIO(b""))
        try:
            with patch.object(search_mod._NO_REDIRECT_OPENER, "open", side_effect=err_401):
                self.assertIsNone(sp_search._search_spotify_api_sync("jazz", 4))
                self.assertIsNone(sp_search._spotify_token)
        finally:
            err_401.close()

        # P2-4: _verify_apple_lookup_sync rejects album collectionId mismatch (trackId != requested id)
        # and KR storefront falls back to US for iTunes Search API (iTunes Song Store absent in KR)
        self.assertEqual(search_mod._itunes_storefronts("KR"), ("US",))
        self.assertEqual(search_mod._itunes_storefronts("JP"), ("JP", "US"))
        with patch.object(search_mod, "_http_get_json_sync", return_value={
            "results": [
                {"wrapperType": "collection", "collectionId": 999999999, "artistName": "Album", "collectionName": "LP"},
                {"wrapperType": "track", "trackId": 111111111, "artistName": "Artist", "trackName": "Track 1", "trackTimeMillis": 180000},
            ]
        }):
            self.assertEqual(sp_search._verify_apple_lookup_sync("999999999", "KR"), {})

        # P2-5: _mirror_asset_to_catalog preserves existing verified track duration and artist
        self.store.upsert_track(
            track_id="spotify:track:3333333333333333333333",
            source=TrackSource.SPOTIFY,
            artist="Original Verified Artist",
            title="Verified Song",
            seconds=267,
            added_by="host-a",
        )
        reg_sp = await self._keeper("host-a", "radio_media", {
            "action": "register",
            "title": "Verified Song\nSubtitle",
            "url": "https://open.spotify.com/track/3333333333333333333333",
        })
        self.assertFalse(reg_sp.get("isError"))
        tr_after = self.store.get_track("spotify:track:3333333333333333333333")
        assert tr_after is not None
        self.assertEqual(tr_after["seconds"], 267)
        self.assertEqual(tr_after["artist"], "Original Verified Artist")

    def test_executable_node_player_plays_all_six_sources(self):
        node = shutil.which("node")
        if not node:
            self.skipTest("node not installed")
        script = r"""
const assert = require("assert");
const vm = require("vm");

function makeEl(id, tag = "div") {
  const el = {
    id, tagName: tag.toUpperCase(), hidden: true, _tc: "", src: "",
    get textContent() { return this._tc; },
    set textContent(v) { this._tc = String(v); if (this._tc === "") this.children = []; },
    volume: 1, muted: false, paused: true, readyState: 1, duration: 180, currentTime: 0,
    children: [], attrs: {}, listeners: {},
    appendChild(child) {
      this.children.push(child);
      child.parent = this;
      if (child.src?.includes("utm_source=iframe-api")) {
        spCalls.push(["create", child.src.split("/embed/track/")[1].split("?")[0]]);
        setImmediate(() => fromSpotify(child, { type: "ready" }));
      }
      return child;
    },
    remove() { this.parent.children = this.parent.children.filter(child => child !== this); },
    contentWindow: {
      postMessage(message, origin) {
        assert.strictEqual(origin, "https://open.spotify.com");
        spCalls.push([message.command, message.timestamp]);
      },
    },
    removeAttribute(k) { delete this.attrs[k]; if (k === "src") this.src = ""; },
    setAttribute(k, v) { this.attrs[k] = v; },
    getAttribute(k) { return this.attrs[k]; },
    addEventListener(ev, fn) { this.listeners[ev] = fn; },
    removeEventListener(ev) { delete this.listeners[ev]; },
    play() { this.paused = false; this.playCalls = (this.playCalls || 0) + 1; return Promise.resolve(); },
    pause() { this.paused = true; this.pauseCalls = (this.pauseCalls || 0) + 1; },
    load() {},
    getContext() { return { clearRect() {}, fillRect() {}, fillStyle: "" }; },
  };
  return el;
}

const elements = {
  "vu-meter": makeEl("vu-meter", "canvas"),
  "vu-mode": makeEl("vu-mode"),
  "vu-db": makeEl("vu-db"),
  "yt-stage": makeEl("yt-stage"),
  "yt-player": makeEl("yt-player"),
  "spotify-stage": makeEl("spotify-stage"),
  "spotify-player": makeEl("spotify-player"),
  "embed-stage": makeEl("embed-stage"),
  "direct-audio": makeEl("direct-audio", "audio"),
  "vault-video": makeEl("vault-video", "video"),
  "hear": makeEl("hear", "button"),
};
const fetches = [];
const spCalls = [];
const pageListeners = {};
const fromSpotify = (frame, data) =>
  pageListeners.message?.({ source: frame.contentWindow, origin: "https://open.spotify.com", data });
const mkCalls = [];
const settle = () => new Promise(resolve => setImmediate(resolve));
let releaseMusicKit;

const sandbox = {
  console,
  performance: { now: () => 1000 },
  URL,
  fetch: async (url, opts) => {
    fetches.push({ url, method: (opts && opts.method) || "GET", body: opts && opts.body });
    if (url === "/apple-token") return { ok: true, json: async () => ({ token: "eyJtest.eyJtest.sig123456" }) };
    return { ok: true, json: async () => ({ ok: true }) };
  },
  document: {
    title: "Test FM",
    _listeners: {},
    addEventListener(ev, fn) { this._listeners[ev] = fn; },
    removeEventListener(ev, fn) { if (this._listeners[ev] === fn) delete this._listeners[ev]; },
    dispatch(ev) { const fn = this._listeners[ev]; if (fn) { delete this._listeners[ev]; fn(); } },
    head: {
      appendChild(tag) {
        if (tag.src === "https://w.soundcloud.com/player/api.js") tag.onerror();
        if (tag && tag.src && tag.src.includes("musickit.js")) {
          // Simulate MusicKit JS v3 async initialization firing document 'musickitloaded' AFTER tag.onload!
          if (typeof tag.onload === "function") tag.onload();
          releaseMusicKit = () => {
            sandbox.window.MusicKit = {
              async configure(cfg) {
                mkCalls.push(["configure", cfg.developerToken]);
                return {
                  isAuthorized: false,
                  volume: 1,
                  async authorize() { this.isAuthorized = true; mkCalls.push(["authorize"]); },
                  async setQueue(q) { mkCalls.push(["setQueue", q.song]); },
                  async play() { mkCalls.push(["play"]); },
                  async seekToTime(t) { mkCalls.push(["seek", t]); },
                  stop() { mkCalls.push(["stop"]); },
                };
              },
            };
            sandbox.document.dispatch("musickitloaded");
          };
        }
      },
    },
    getElementById: (id) => elements[id] || null,
    createElement: (tag) => makeEl("", tag),
  },
  AbortController,
  window: {
    location: { origin: "http://127.0.0.1:19425" },
    setTimeout: (fn, ms) => setTimeout(fn, ms),
    clearTimeout: (id) => clearTimeout(id),
    requestAnimationFrame: () => 1,
    addEventListener: (name, listener) => { pageListeners[name] = listener; },
    removeEventListener: (name) => { delete pageListeners[name]; },
    AudioContext: function () {
      this.state = "running";
      this.currentTime = 0;
      this.destination = {};
      this.resume = () => Promise.resolve();
      this.createGain = () => ({ gain: { value: 1, setValueAtTime() {} }, connect() {} });
      this.createAnalyser = () => ({ fftSize: 256, smoothingTimeConstant: 0.65, connect() {}, getByteTimeDomainData() {} });
      this.createMediaElementSource = () => ({ connect() {} });
    },
  },
};
sandbox.window.document = sandbox.document;
sandbox.window.fetch = sandbox.fetch;
sandbox.window.performance = sandbox.performance;
for (const script of process.argv.slice(1)) {
  vm.runInNewContext(require("fs").readFileSync(script, "utf8"), sandbox);
}

// A pending Promise alone cannot keep Node alive. Require all six sources to finish.
process.exitCode = 1;
(async () => {
  const P = sandbox.window.RadioPlayer;
  P.setCapabilities({ stage: true, apple_music: true, spotify_soloist: true, local_channel: "main" });
  assert.strictEqual(P.toggleTune(), true);

  // 1a. Spotify on host local_channel syncs Soloist WITHOUT double-playing browser iframe
  P.sync({
    state: "live",
    channel: { id: "main" },
    playing: {
      id: "seg-sp-host", kind: "track", elapsed: 12,
      track: { source: "spotify", spotify_id: "4cOdK2wGLETKBW3PvgPWqT", spotify_uri: "spotify:track:4cOdK2wGLETKBW3PvgPWqT" },
    },
  });
  await settle();
  assert.strictEqual(elements["spotify-stage"].hidden, false);
  assert.ok(fetches.some((f) => f.url === "/spotify/sync"));
  assert.strictEqual(spCalls.filter((c) => c[0] === "play").length, 0);

  // 1b. Spotify on non-local channel plays via Spotify's own card without Soloist collision
  P.sync({
    state: "live",
    channel: { id: "cinema" },
    playing: {
      id: "seg-sp-web", kind: "track", elapsed: 25,
      track: { source: "spotify", spotify_id: "4cOdK2wGLETKBW3PvgPWqT", spotify_uri: "spotify:track:4cOdK2wGLETKBW3PvgPWqT" },
    },
  });
  await settle();
  assert.deepStrictEqual(spCalls, [
    ["create", "4cOdK2wGLETKBW3PvgPWqT"], ["load_complete_ack", undefined], ["seek", 25], ["play", undefined],
  ]);

  // 2. Apple Music track uses zero-auth official Embed before MusicKit authorization
  P.sync({
    state: "live",
    channel: { id: "cinema" },
    playing: {
      id: "seg-am-1", kind: "track", elapsed: 10,
      track: { source: "apple_music", apple_song: "1440857781" },
    },
  });
  await settle();
  assert.strictEqual(elements["spotify-stage"].hidden, true);
  // The script tag loaded, but the SDK has not announced readiness yet.
  assert.strictEqual(typeof releaseMusicKit, "function");
  assert.strictEqual(mkCalls.length, 0);
  assert.strictEqual(elements["embed-stage"].hidden, true);
  releaseMusicKit();
  await settle();
  assert.deepStrictEqual(mkCalls.map(([action]) => action), ["configure"]);
  assert.strictEqual(elements["embed-stage"].hidden, false);
  assert.strictEqual(elements["embed-stage"].children[0].src, "https://embed.music.apple.com/us/song/1440857781?autoplay=1");

  // 3. Connect Apple Music authorizes the configured SDK and seeks to the live offset.
  const ok = await P.connectAppleMusic();
  assert.strictEqual(ok, true);
  await settle();
  assert.deepStrictEqual(mkCalls.slice(1), [
    ["authorize"], ["setQueue", "1440857781"], ["play"], ["seek", 10],
  ]);

  // 4. SoundCloud track plays via official SoundCloud Widget iframe
  const beforeSoundCloud = mkCalls.length;
  P.sync({
    state: "live",
    channel: { id: "cinema" },
    playing: {
      id: "seg-sc", kind: "track", elapsed: 5,
      track: { source: "soundcloud", soundcloud_url: "https://soundcloud.com/lofi-artist/midnight-tape" },
    },
  });
  await settle();
  assert.ok(mkCalls.slice(beforeSoundCloud).some(([action]) => action === "stop"));
  assert.strictEqual(elements["embed-stage"].hidden, false);
  assert.ok(elements["embed-stage"].children[0].src.startsWith("https://w.soundcloud.com/player/?url="));

  // 5. Local audio track waits for loadedmetadata when readyState === 0 and plays /track/local:...
  elements["direct-audio"].readyState = 0;
  elements["direct-audio"].paused = true;
  P.sync({
    state: "live",
    channel: { id: "cinema" },
    playing: {
      id: "seg-loc", kind: "track", elapsed: 15,
      track: { source: "local", audio_url: "/track/local:abcdef1234567890" },
    },
  });
  assert.strictEqual(elements["embed-stage"].hidden, true);
  assert.strictEqual(elements["direct-audio"].src, "/track/local:abcdef1234567890");
  assert.ok(typeof elements["direct-audio"].listeners["loadedmetadata"] === "function");
  elements["direct-audio"].readyState = 1;
  elements["direct-audio"].listeners["loadedmetadata"]();
  assert.strictEqual(elements["direct-audio"].currentTime, 15);
  assert.strictEqual(elements["direct-audio"].paused, false);

  // 6. Vault generated audio track plays via direct-audio <audio> element at /media/<sha256>
  const hex64 = "a".repeat(64);
  P.sync({
    state: "live",
    channel: { id: "cinema" },
    playing: {
      id: "seg-vault", kind: "track", elapsed: 3,
      track: { source: "vault", audio_url: `/media/${hex64}` },
    },
  });
  assert.strictEqual(elements["direct-audio"].src, `/media/${hex64}`);
  assert.strictEqual(elements["direct-audio"].paused, false);
  process.exitCode = 0;
})().catch((err) => { console.error(err); process.exit(1); });
"""
        proc = subprocess.run(
            [node, "-e", script, *map(str, PLAYER_SCRIPTS)],
            capture_output=True, text=True, timeout=10, check=False,
        )
        self.assertEqual(proc.returncode, 0, msg=f"Node player test failed:\n{proc.stdout}\n{proc.stderr}")

        # P1-1 regression: app.js must register exactly ONE click listener on #apple-connect-btn across repeated /on-air polls!
        app_js = (RADIO_DIR / "site" / "app.js").read_text(encoding="utf-8")
        app_script = r"""
const assert = require("assert");
const vm = require("vm");
const elems = {};
function getEl(id) {
  if (!elems[id]) {
    elems[id] = {
      id, hidden: false, disabled: false, textContent: "", value: "", src: "", alt: "",
      style: {}, clickListeners: [],
      classList: { toggle() {}, add() {}, remove() {} },
      setAttribute() {}, getAttribute() { return ""; },
      appendChild() {}, removeAttribute() {},
      addEventListener(ev, fn) { if (ev === "click") this.clickListeners.push(fn); },
    };
  }
  return elems[id];
}
let intervals = [];
let continuity = false, apple = true;
const availability = [];
const sandbox = {
  console, URL, URLSearchParams, AbortController,
  Date,
  fetch: async (url) => {
    if (url.startsWith("/station")) {
      return { ok: true, json: async () => ({
        station: { name: "Test FM", motto: "Live" },
        continuity, capabilities: { stage: true, apple_music: apple, spotify_soloist: false, local_channel: null },
        selected_channel: "main", channels: [{ id: "main", name: "Main", state: "live" }], schedule: [],
      }) };
    }
    if (url.startsWith("/on-air")) {
      return { ok: true, json: async () => ({ state: "live", channel: { id: "main" }, playing: null, stage: null, reactions: {} }) };
    }
    return { ok: true, json: async () => ({ items: [] }) };
  },
  document: {
    title: "",
    getElementById: getEl,
    querySelectorAll: () => [],
    createElement: () => getEl("tmp-" + Math.random()),
  },
  window: {
    location: { href: "http://127.0.0.1:19425/", search: "" },
    history: { replaceState() {} },
    setInterval(fn) { intervals.push(fn); return intervals.length; },
    setTimeout: () => 1, clearTimeout: () => {},
    RadioPlayer: { setCapabilities(caps) { availability.push(caps.apple_music); }, sync() {}, stop() {}, toggleTune: () => true, connectAppleMusic: async () => true },
  },
};
sandbox.window.document = sandbox.document;
sandbox.window.fetch = sandbox.fetch;
vm.runInNewContext(APP_JS, sandbox);
(async () => {
  await new Promise((r) => setTimeout(r, 20));
  // Trigger multiple on-air polls (intervals[0] is refreshOnAir)
  for (let i = 0; i < 5; i++) {
    await intervals[0]();
  }
  assert.strictEqual(getEl("apple-connect-btn").clickListeners.length, 1);
  assert.deepStrictEqual(availability, [true]);
  continuity = true;
  apple = false;
  intervals[1]();
  await new Promise(resolve => setImmediate(resolve));
  assert.strictEqual(getEl("apple-connect-btn").hidden, true);
  assert.deepStrictEqual(availability, [true]);
  continuity = false;
  intervals[1]();
  await new Promise(resolve => setImmediate(resolve));
  assert.deepStrictEqual(availability, [true, false]);
})().catch((err) => { console.error(err); process.exit(1); });
"""
        proc_app = subprocess.run(
            [node, "-e", f"const APP_JS = {json.dumps(app_js)};\n" + app_script],
            capture_output=True, text=True, timeout=10, check=False,
        )
        self.assertEqual(proc_app.returncode, 0, msg=f"Node app.js test failed:\n{proc_app.stdout}\n{proc_app.stderr}")

    def test_installer_broadcast_flags_and_radio_ctl_subcommands(self):
        station = publisher(self)
        ctl = _load_script("radio-ctl.py")
        ws = station.base
        preview = ("--data-dir", str(self.data_dir), "--dry-run")

        apple_jwt = self.data_dir / "apple.jwt"
        apple_jwt.write_text("eyJhbGciOiJFUzI1NiJ9.eyJpc3MiOiJURVNUIn0.c2lnbmF0dXJlMTIzNA", encoding="utf-8")
        os.chmod(apple_jwt, 0o600)

        gen_hook = self.root / "img-hook"
        gen_hook.write_text("#!/bin/sh\nexit 0\n", encoding="utf-8")
        os.chmod(gen_hook, 0o700)

        soloist_dir = self.root / "soloist-dir"
        soloist_dir.mkdir(mode=0o700)
        # Missing bin/soloist fails closed during install
        station.refusal(*preview, "--spotify-soloist", str(soloist_dir))

        (soloist_dir / "bin").mkdir(mode=0o700)
        solo_cli = soloist_dir / "bin" / "soloist"
        solo_cli.write_text("#!/bin/sh\nexit 0\n", encoding="utf-8")
        os.chmod(solo_cli, 0o700)

        sp_creds = self.data_dir / "spotify.toml"
        secret = "fixture-spotify-client-secret"
        sp_creds.write_text(f'[spotify]\nclient_id = "cid"\nclient_secret = "{secret}"\n', encoding="utf-8")
        os.chmod(sp_creds, 0o600)

        bad_sp_creds = self.data_dir / "bad-spotify.toml"
        bad_sp_creds.write_text('[spotify]\nclient_id = "only-id"\n', encoding="utf-8")
        os.chmod(bad_sp_creds, 0o600)
        rejection = station.refusal(*preview, "--spotify-toml", str(bad_sp_creds))
        self.assertNotIn("only-id", rejection)

        # Preflight auto-discovered <data-dir>/spotify.toml fails closed on loose permissions
        os.chmod(sp_creds, 0o644)
        try:
            self.assertNotIn(secret, station.refusal(*preview))
        finally:
            os.chmod(sp_creds, 0o600)
        # Valid auto-discovered <data-dir>/spotify.toml passes dry-run without needing --spotify-toml
        auto_res = station.install(*preview)
        self.assertEqual(auto_res["installation"], "radio")
        self.assertFalse(station.declaration.exists())
        self.assertFalse(station.patch.exists())

        res = station.install(
            "--data-dir", str(self.data_dir),
            "--media-dir", str(self.media_dir),
            "--runtime-tts",
            "--apple-music-token-file", str(apple_jwt),
            "--spotify-toml", str(sp_creds),
            "--spotify-soloist", str(soloist_dir),
            "--image-gen", str(gen_hook),
            "--web-port", "19424",
            "--origin", "https://radio.example.org",
        )
        self.assertIn("requests", res["webhooks"])
        manifest = tomllib.loads(Path(res["manifest_path"]).read_text(encoding="utf-8"))
        cmd = manifest["command"]
        self.assertIn("--runtime-tts", cmd)
        for flag, path in (
            ("--media-dir", self.media_dir), ("--apple-music-token-file", apple_jwt),
            ("--spotify-toml", sp_creds), ("--spotify-soloist", soloist_dir), ("--image-gen", gen_hook),
        ):
            self.assertEqual(cmd[cmd.index(flag) + 1], str(path.resolve()))
        for private in (apple_jwt.read_text(), secret):
            self.assertNotIn(private, json.dumps(cmd))
            self.assertNotIn(private, json.dumps(res))
        patch_doc = tomllib.loads(Path(res["patch_path"]).read_text(encoding="utf-8"))
        cable_ids = {c["id"] for c in patch_doc["cables"]}
        self.assertIn("requests-host-a", cable_ids)
        # Personal Keepers take rows only from an operator patch.
        self.assertTrue(patch_doc["patch"]["operator_authority"])

        # Shipped preset TOML parses cleanly and matches expected structure
        preset_path = REPO_ROOT / "config" / "patch-templates" / "preset-broadcast-station" / "patch.toml"
        preset = tomllib.loads(preset_path.read_text(encoding="utf-8"))
        self.assertFalse(preset["patch"]["enabled"])
        self.assertFalse(preset["patch"]["operator_authority"])
        self.assertEqual(preset["patch"]["cover"], "goal-campaign")
        routes = {c["from"]: c["to"] for c in preset["cables"]}
        self.assertEqual(routes["addon:radio/radio.out.script_review"], "group:broadcast-editors.in.dispatch_one")
        self.assertNotIn("tool:radio_speak.out.succeeded", routes)

        # radio-ctl.py parses all new operator subcommands cleanly
        p = ctl.build_parser()
        ns_cue = p.parse_args(["--base-path", str(ws), "--masc-port", "8935", "cue",
                               "--channel", "main", "--mode", "video", "--title", "Show", "--show-video"])
        self.assertTrue(ns_cue.show_video)
        self.assertIsNone(ns_cue.interrupt)
        ns_cue_default = p.parse_args(["--base-path", str(ws), "--masc-port", "8935", "cue",
                                       "--channel", "main", "--mode", "ad_lib", "--title", "Break"])
        self.assertIsNone(ns_cue_default.show_video)
        self.assertIsNone(ns_cue_default.interrupt)

    async def test_spotify_toml_auto_discovery_strictness_hot_reload_and_no_env_fallback(self):
        import search as search_mod

        # 1. LiveConfig auto-discovers <data-dir>/spotify.toml; env vars are never read
        self.assertEqual(self.config.spotify_path, self.data_dir / "spotify.toml")
        sp_search = TrackSearcher(
            self.store,
            allow_youtube=False,
            allow_live_network=True,
            spotify_toml=self.config.spotify_path,
        )
        with patch.dict(os.environ, {"SPOTIFY_CLIENT_ID": "env-id", "SPOTIFY_CLIENT_SECRET": "env-sec"}):
            self.assertIsNone(sp_search._load_spotify_credentials())
            self.assertFalse(sp_search.has_spotify_credentials())
            self.assertIsNone(sp_search._spotify_access_token_sync())

        # 2. Strict load_spotify_toml validation: rejects loose perms, unknown keys, whitespace/empty
        sp_path = self.data_dir / "spotify.toml"
        sp_path.write_text('[spotify]\nclient_id = "cid1"\nclient_secret = "sec1"\n', encoding="utf-8")
        os.chmod(sp_path, 0o644)
        with self.assertRaises(ValueError):
            load_spotify_toml(sp_path)

        os.chmod(sp_path, 0o600)
        self.assertEqual(load_spotify_toml(sp_path), ("cid1", "sec1"))

        for bad_toml in (
            '[spotify]\nclient_id = "cid1"\nclient_secret = "sec1"\nextra = "nope"\n',
            '[other]\nclient_id = "cid1"\nclient_secret = "sec1"\n',
            '[spotify]\nclient_id = "cid 1"\nclient_secret = "sec1"\n',
            '[spotify]\nclient_id = " cid1"\nclient_secret = "sec1"\n',
            '[spotify]\nclient_id = "cid:1"\nclient_secret = "sec1"\n',
            '[spotify]\nclient_id = ""\nclient_secret = "sec1"\n',
        ):
            sp_path.write_text(bad_toml, encoding="utf-8")
            os.chmod(sp_path, 0o600)
            with self.assertRaises(ValueError):
                load_spotify_toml(sp_path)

        # Malformed TOML and swapped secret-as-key never leak secrets via str(exc) or __cause__
        secret_canary = "SUPER_SECRET_CANARY_987654321"
        for leaky_toml in (
            f'[spotify]\nclient_id = "cid1"\n{secret_canary} = "oops"\n',
            f'[spotify]\nclient_id = "{secret_canary}\n',
        ):
            sp_path.write_text(leaky_toml, encoding="utf-8")
            os.chmod(sp_path, 0o600)
            with self.assertRaises(ValueError) as ctx:
                load_spotify_toml(sp_path)
            self.assertIsNone(ctx.exception.__cause__)
            self.assertNotIn(secret_canary, str(ctx.exception))

        # 3. Hot-reload on mtime/size/mode changes invalidates cached token & cooldown automatically
        sp_path.write_text('[spotify]\nclient_id = "cid-a"\nclient_secret = "sec-a"\n', encoding="utf-8")
        os.chmod(sp_path, 0o600)

        class _TokResp:
            status = 200
            def __init__(self, tok: str):
                self._payload = json.dumps({"access_token": tok, "expires_in": 3600}).encode("utf-8")
            def read(self, n=-1):
                return self._payload[:n] if n > 0 else self._payload
            def __enter__(self):
                return self
            def __exit__(self, *a):
                return False

        calls = {"n": 0}
        def _fake_open(_req, timeout=6.0):
            calls["n"] += 1
            return _TokResp(f"tok-{calls['n']}")

        with patch.object(search_mod._NO_REDIRECT_OPENER, "open", side_effect=_fake_open):
            self.assertEqual(sp_search._spotify_access_token_sync(), "tok-1")
            self.assertEqual(sp_search._spotify_access_token_sync(), "tok-1")
            self.assertEqual(calls["n"], 1)

            # Loosening permissions (600 -> 644) immediately revokes cached token; fixing (644 -> 600) clears cooldown
            os.chmod(sp_path, 0o644)
            self.assertIsNone(sp_search._spotify_access_token_sync())
            self.assertGreater(sp_search._spotify_cooldown_until, 0.0)
            os.chmod(sp_path, 0o600)
            self.assertEqual(sp_search._spotify_access_token_sync(), "tok-2")
            self.assertEqual(calls["n"], 2)

            # Simulate cooldown active, then update spotify.toml with new credentials (different size/mtime)
            sp_search._spotify_cooldown_until = 9e12
            sp_path.write_text('[spotify]\nclient_id = "cid-rotated"\nclient_secret = "sec-rotated"\n', encoding="utf-8")
            os.chmod(sp_path, 0o600)
            self.assertEqual(sp_search._spotify_access_token_sync(), "tok-3")
            self.assertEqual(calls["n"], 3)

            # In-flight invalidate_spotify_token() prevents caching/returning stale token or arming cooldown
            sp_search.invalidate_spotify_token()
            def _open_with_midflight_invalidation(_req, timeout=6.0):
                sp_search.invalidate_spotify_token()
                return _TokResp("stale-tok")
            with patch.object(search_mod._NO_REDIRECT_OPENER, "open", side_effect=_open_with_midflight_invalidation):
                self.assertIsNone(sp_search._spotify_access_token_sync())
                self.assertIsNone(sp_search._spotify_token)
                self.assertEqual(sp_search._spotify_cooldown_until, 0.0)

            def _open_error_with_midflight_invalidation(_req, timeout=6.0):
                sp_search.invalidate_spotify_token()
                raise OSError("transient network error")
            with patch.object(search_mod._NO_REDIRECT_OPENER, "open", side_effect=_open_error_with_midflight_invalidation):
                self.assertIsNone(sp_search._spotify_access_token_sync())
                self.assertEqual(sp_search._spotify_cooldown_until, 0.0)

        # 4. Operator radio_configure status/reload exposes spotify_web_api boolean & fails closed on bad/symlink spotify.toml
        w = RadioWorker(self.store, self.config, sp_search, self.air, hub=self.hub)
        st_res = await w.call("lane_operator", {"tool": "radio_configure", "arguments": {"action": "status"}})
        self.assertEqual(st_res["structuredContent"]["status"], "confirmed")
        self.assertTrue(st_res["structuredContent"]["result"]["spotify_web_api"])
        self.assertNotIn("sec-rotated", json.dumps(st_res))

        rel_ok = await w.call("lane_operator", {"tool": "radio_configure", "arguments": {"action": "reload"}})
        self.assertEqual(rel_ok["structuredContent"]["status"], "confirmed")
        self.assertTrue(rel_ok["structuredContent"]["result"]["spotify_web_api"])
        self.assertIsNone(sp_search._spotify_token)

        os.chmod(sp_path, 0o644)
        try:
            rel_bad = await w.call("lane_operator", {"tool": "radio_configure", "arguments": {"action": "reload"}})
            self.assertEqual(rel_bad["structuredContent"]["status"], "failed_before_effect")
        finally:
            os.chmod(sp_path, 0o600)

        # Malformed TOML / swapped secret key fails closed without leaking secret in MCP response
        sp_path.write_text(f'[spotify]\nclient_id = "cid"\n{secret_canary} = "oops"\n', encoding="utf-8")
        os.chmod(sp_path, 0o600)
        rel_leaky = await w.call("lane_operator", {"tool": "radio_configure", "arguments": {"action": "reload"}})
        self.assertEqual(rel_leaky["structuredContent"]["status"], "failed_before_effect")
        self.assertNotIn(secret_canary, json.dumps(rel_leaky))

        # Valid symlink and broken symlink fail reload with failed_before_effect (not outcome_unknown)
        real_sp = self.root / "real-spotify.toml"
        real_sp.write_text('[spotify]\nclient_id = "cid-real"\nclient_secret = "sec-real"\n', encoding="utf-8")
        os.chmod(real_sp, 0o600)
        sp_path.unlink()
        sp_path.symlink_to(real_sp)
        try:
            rel_sym = await w.call("lane_operator", {"tool": "radio_configure", "arguments": {"action": "reload"}})
            self.assertEqual(rel_sym["structuredContent"]["status"], "failed_before_effect")
            real_sp.unlink()
            rel_broken = await w.call("lane_operator", {"tool": "radio_configure", "arguments": {"action": "reload"}})
            self.assertEqual(rel_broken["structuredContent"]["status"], "failed_before_effect")
        finally:
            sp_path.unlink(missing_ok=True)

    async def test_authorization_scoping_operator_asset_protection_and_gen_bounds(self):
        # 1. Panelist-only guest cannot register media or generate assets
        allowed_img = self.media_dir / "panel_try.png"
        allowed_img.write_bytes(TINY_PNG)
        os.chmod(allowed_img, 0o600)

        denied_reg = await self._keeper("guest-c", "radio_media", {
            "action": "register", "title": "Guest Upload", "file_path": str(allowed_img),
        })
        self.assertTrue(denied_reg.get("isError"))
        self.assertEqual(denied_reg["structuredContent"]["code"], "unauthorized_host")
        self.assertEqual(denied_reg["_meta"]["io.github.jeong-sik/masc.lane.failure"]["effect"], "proven_pre_effect")

        denied_gen = await self._keeper("guest-c", "radio_generate", {
            "kind": "image", "title": "Guest Card", "prompt": "Should fail",
        })
        self.assertTrue(denied_gen.get("isError"))
        self.assertEqual(denied_gen["_meta"]["io.github.jeong-sik/masc.lane.failure"]["effect"], "proven_pre_effect")

        # 2. Operator-registered asset metadata cannot be overwritten by a Keeper re-registering same bytes
        op_res = await self._operator("radio_media", {
            "action": "register",
            "title": "Official Station Seal",
            "artist": "Station Ops",
            "file_path": str(allowed_img),
            "tags": ["official"],
        })
        self.assertEqual(op_res["structuredContent"]["status"], "confirmed")
        aid = op_res["structuredContent"]["result"]["asset"]["asset_id"]

        host_res = await self._keeper("host-a", "radio_media", {
            "action": "register",
            "title": "Hijacked Title",
            "artist": "host-a",
            "file_path": str(allowed_img),
            "tags": ["hijack"],
        })
        self.assertFalse(host_res.get("isError"))
        self.assertEqual(host_res["structuredContent"]["asset"]["title"], "Official Station Seal")
        self.assertEqual(host_res["structuredContent"]["asset"]["creator"], "operator")
        self.assertEqual(host_res["structuredContent"]["asset"]["tags"], ["official"])

        # Operator CAN still update its own asset metadata
        op_upd = await self._operator("radio_media", {
            "action": "register",
            "title": "Official Station Seal v2",
            "file_path": str(allowed_img),
            "tags": ["official", "v2"],
        })
        self.assertEqual(op_upd["structuredContent"]["result"]["asset"]["title"], "Official Station Seal v2")
        self.assertEqual(self.hub.vault.require(aid)["title"], "Official Station Seal v2")

        # 3. Bounded synchronous generation durations rejected pre-effect
        too_long_aud = await self._keeper("host-a", "radio_generate", {
            "kind": "audio", "title": "Too Long", "prompt": "pad", "duration": 61,
        })
        self.assertTrue(too_long_aud.get("isError"))
        self.assertEqual(too_long_aud["_meta"]["io.github.jeong-sik/masc.lane.failure"]["effect"], "proven_pre_effect")

        too_long_vid = await self._keeper("host-a", "radio_generate", {
            "kind": "video", "title": "Too Long Vid", "prompt": "clip", "duration": 31,
        })
        self.assertTrue(too_long_vid.get("isError"))
        self.assertEqual(too_long_vid["_meta"]["io.github.jeong-sik/masc.lane.failure"]["effect"], "proven_pre_effect")

    def test_tool_specs_schemas_strictly_valid_for_lane_addon_action(self):
        """Every TOOL_SPECS schema must match lane_addon_action.ml schema_node (all arrays require items, no oneOf/anyOf)."""
        allowed_keys = {
            "type", "properties", "required", "additionalProperties", "items",
            "enum", "const", "description", "title", "minimum", "maximum",
            "exclusiveMinimum", "exclusiveMaximum", "minLength", "maxLength",
            "minItems", "maxItems",
        }

        def check_node(node: dict, path: str):
            self.assertIsInstance(node, dict, path)
            unknown = set(node) - allowed_keys
            self.assertEqual(unknown, set(), f"Unsupported schema keys at {path}: {unknown}")
            kind = node.get("type")
            self.assertIn(kind, {"object", "array", "string", "integer", "number", "boolean"}, path)
            if kind == "object":
                self.assertIn("properties", node, path)
                self.assertIs(node.get("additionalProperties"), False, path)
                props = node["properties"]
                req = node.get("required", [])
                self.assertEqual(len(req), len(set(req)), path)
                for r in req:
                    self.assertIn(r, props, f"{path}.required[{r}]")
                for k, v in props.items():
                    check_node(v, f"{path}.{k}")
            elif kind == "array":
                self.assertIn("items", node, f"Array schema missing 'items' at {path}")
                check_node(node["items"], f"{path}[]")

        for tool_name, (_desc, schema) in TOOL_SPECS.items():
            check_node(schema, tool_name)

    async def test_vault_thread_safety_generator_perms_stage_spot_and_spotify(self):
        # 1. MediaVault thread-safe _verified_cache + file_path hardlink/mode check
        assets = [
            await self.hub.vault.generate_async("host-a", {
                "kind": "image", "title": f"Card {i}", "prompt": f"Prompt {i}", "channel": "main",
            })
            for i in range(4)
        ]
        # Pre-resolve SQLite metadata on the owning thread (mirroring web.py handle_media)
        metas = []
        for a in assets:
            meta = self.hub.vault.lookup_file_meta(a["asset_id"])
            assert meta is not None
            metas.append((a["asset_id"], meta[0], meta[2]))
        errors: list[Exception] = []

        def reader_worker(idx: int):
            try:
                for step in range(25):
                    aid, fn, sz = metas[(idx + step) % len(metas)]
                    data = self.hub.vault.verify_and_read_slice(fn, sz, aid, 0, min(63, sz - 1))
                    assert data is not None and len(data) == min(64, sz)
            except Exception as exc:
                errors.append(exc)

        threads = [threading.Thread(target=reader_worker, args=(i,)) for i in range(6)]
        for t in threads:
            t.start()
        for t in threads:
            t.join(timeout=10)
        self.assertEqual(errors, [])

        # Hardlinking a vault file or loosening mode fails file_path()
        p0 = self.hub.vault.file_path(assets[0]["asset_id"])
        assert p0 is not None
        hardlink = self.root / "hl.svg"
        os.link(p0, hardlink)
        try:
            self.assertIsNone(self.hub.vault.file_path(assets[0]["asset_id"]))
        finally:
            hardlink.unlink(missing_ok=True)
        self.assertIsNotNone(self.hub.vault.file_path(assets[0]["asset_id"]))

        # 2. The vault and publisher both refuse writable hooks and parents.
        station = publisher(self)
        hook_dir = self.root / "hooks"
        hook_dir.mkdir(mode=0o700)
        hook_bin = hook_dir / "generate"
        hook_bin.write_text("#!/bin/sh\nexit 0\n", encoding="utf-8")
        preview = ("--data-dir", str(self.data_dir), "--image-gen", str(hook_bin), "--dry-run")
        os.chmod(hook_bin, 0o775)
        self.hub.vault.image_gen = hook_bin
        bad_bin = await self._keeper("host-a", "radio_generate", {
            "kind": "image", "title": "Bad Perms", "prompt": "x",
        })
        self.assertTrue(bad_bin.get("isError"))
        self.assertEqual(bad_bin["structuredContent"]["code"], "generator_invalid")
        station.refusal(*preview)

        os.chmod(hook_bin, 0o700)
        os.chmod(hook_dir, 0o775)
        try:
            bad_dir = await self._keeper("host-a", "radio_generate", {
                "kind": "image", "title": "Bad Dir", "prompt": "x",
            })
            self.assertTrue(bad_dir.get("isError"))
            self.assertEqual(bad_dir["structuredContent"]["code"], "generator_invalid")
            station.refusal(*preview)
        finally:
            os.chmod(hook_dir, 0o700)
            self.hub.vault.image_gen = None
        self.assertEqual(station.install(*preview)["installation"], "radio")
        self.assertFalse(station.declaration.exists())

        # 3. StageDirector: avatar_asset dropped, deterministic rowid tie-break, active_asset_ids scoped to winner
        bad_avatar = await self._keeper("host-a", "radio_cue", {
            "channel": "main",
            "mode": "talk_show",
            "title": "Avatar Rejected",
            "speakers": [{"name": "DJ Alpha", "avatar_asset": assets[0]["asset_id"]}],
        })
        self.assertTrue(bad_avatar.get("isError"))

        c_first = self.hub.stage.cue("host-a", {
            "channel": "main", "mode": "image_audio", "title": "First",
            "visual_asset": assets[0]["asset_id"], "duration": 300,
        }, vault=self.hub.vault)
        c_second = self.hub.stage.cue("host-a", {
            "channel": "main", "mode": "image_audio", "title": "Second",
            "visual_asset": assets[1]["asset_id"], "duration": 300, "interrupt": False,
        }, vault=self.hub.vault)
        self.assertEqual(self.hub.stage.active_cue("main", now=self.now)["id"], c_second["id"])
        active_ids = self.hub.stage.active_asset_ids({"main"}, now=self.now)
        self.assertEqual(active_ids, {assets[1]["asset_id"]})
        self.assertNotIn(assets[0]["asset_id"], active_ids)
        self.assertNotEqual(c_first["id"], c_second["id"])

        # 4. The clock declines prepared audio when a live stage cue takes over during synthesis.
        stage_live = False

        class SlowSpotVoice(FakeVoice):
            async def synthesize(self, speaker: str, words: str, *, key: str = "", language: str = "ko"):
                nonlocal stage_live
                stage_live = True
                return await super().synthesize(speaker, words, key=key, language=language)

        air_spot = AirEngine(
            self.store,
            self.config,
            SlowSpotVoice(self.store.audio_dir),
            stage_active_fn=lambda cid, now: stage_live and cid == "main",
            clock=lambda: self.now,
        )
        self.config._spots = (Spot(id="s1", title="Station ID", words="Welcome to FM"),)
        await air_spot.tick(self.now)
        await asyncio.gather(*(b.pending for b in air_spot._standby.values() if b.pending))
        await air_spot.tick(self.now + 15)
        self.assertTrue(stage_live)
        self.assertIsNone(self.store.current_segment("main"))
        self.assertEqual(self.store.queued_segments("main"), [])
        await air_spot.shutdown()

        # 5. SpotifySync compares (key, uri) and supports force=True
        solo_dir = self.root / "solo-sync"
        solo_dir.mkdir(mode=0o700)
        (solo_dir / "bin").mkdir(mode=0o700)
        cli = solo_dir / "bin" / "soloist"
        cli.write_text("#!/usr/bin/env python3\nimport json, sys\nprint(json.dumps({'ok': True, 'args': sys.argv[1:]}))\n", encoding="utf-8")
        os.chmod(cli, 0o700)
        sync = SpotifySync(Soloist(solo_dir))
        u1 = "spotify:track:4cOdK2wGLETKBW3PvgPWqT"
        u2 = "spotify:track:7GhIk7Il098yCjg4BQjzvb"
        res_a = sync.sync("k1", u1)
        self.assertFalse(res_a.get("unchanged"))
        res_same = sync.sync("k1", u1)
        self.assertTrue(res_same.get("unchanged"))
        res_force = sync.sync("k1", u1, force=True)
        self.assertFalse(res_force.get("unchanged"))
        res_new_uri = sync.sync("k1", u2)
        self.assertFalse(res_new_uri.get("unchanged"))
        self.assertEqual(res_new_uri["uri"], u2)

    def test_js_player_vault_video_audio_overlap_and_app_stage_progress_regressions(self):
        """CR P2: verify vault <video> mute/keepYouTube on !seg and non-YT track + stage.video, force resync, and app.js fixes."""
        node = shutil.which("node")
        if node is None:
            self.skipTest("node not installed")

        player_harness = r"""
const fs = require("fs");
const vm = require("vm");
const assert = require("assert");

async function main() {
  const els = new Map();
  let videoPlayCalls = 0;
  let ytStopCalls = 0;
  let ytLoads = [];
  let voiceStarts = 0;

  const makeEl = (id) => {
    const el = {
      id,
      hidden: true,
      textContent: "",
      width: 240,
      height: 20,
      children: [],
      classList: { toggle() {}, remove() {}, add() {} },
      getContext: () => ({ clearRect() {}, fillRect() {}, fillStyle: "" }),
      appendChild(c) { this.children.push(c); els.set(c.id, c); return c; },
    };
    els.set(id, el);
    return el;
  };
  ["vu-meter", "vu-mode", "vu-db", "yt-stage", "yt-player", "hear", "tune"].forEach(makeEl);

  const vaultVideo = {
    id: "vault-video",
    hidden: true,
    src: "",
    volume: 1,
    muted: false,
    paused: false,
    readyState: 1,
    duration: 60,
    currentTime: 0,
    pause() { this.paused = true; },
    load() {},
    removeAttribute(k) { if (k === "src") this.src = ""; },
    addEventListener() {},
    removeEventListener() {},
    play() { this.paused = false; videoPlayCalls += 1; return Promise.resolve(); },
  };
  els.set("vault-video", vaultVideo);

  class FakeAudioContext {
    get state() { return "running"; }
    get currentTime() { return 0; }
    createGain() { return { gain: { value: 1, setValueAtTime() {} }, connect() {} }; }
    createAnalyser() { return { fftSize: 256, smoothingTimeConstant: 0.65, connect() {}, getByteTimeDomainData() {} }; }
    createBufferSource() {
      return { buffer: null, connect() {}, start() { voiceStarts += 1; }, stop() {}, disconnect() {} };
    }
    decodeAudioData(_buf, ok) { ok({ duration: 30 }); }
    resume() { return Promise.resolve(); }
  }

  class FakeYTPlayer {
    constructor(_target, opts) {
      this.opts = opts;
      setTimeout(() => opts.events.onReady(), 0);
    }
    loadVideoById(arg) { ytLoads.push(arg); }
    setVolume() {}
    mute() {}
    unMute() {}
    isMuted() { return false; }
    playVideo() {}
    stopVideo() { ytStopCalls += 1; }
    destroy() {}
  }

  const ctx = {
    window: null,
    document: {
      getElementById: (id) => els.get(id) || null,
      createElement: (tag) => ({ id: "", tagName: tag, src: "", async: false }),
      head: { appendChild() {} },
    },
    performance: { now: () => 1000 },
    AbortController, Uint8Array, Math, Number, Boolean, Promise, Error,
    fetch: async () => ({ ok: true, status: 200, arrayBuffer: async () => new ArrayBuffer(16) }),
    AudioContext: FakeAudioContext,
    YT: { Player: FakeYTPlayer, PlayerState: { PLAYING: 1, ENDED: 0 } },
    setTimeout, clearTimeout,
    requestAnimationFrame: () => 0,
    addEventListener() {},
    location: { origin: "https://radio.example.org" },
  };
  ctx.window = ctx;
  for (const script of process.argv.slice(1)) vm.runInNewContext(fs.readFileSync(script, "utf8"), ctx);

  const P = ctx.window.RadioPlayer;
  P.toggleTune();
  const vUrl = "/media/" + "a".repeat(64);
  const aUrl = "/media/" + "b".repeat(64);

  // Case 1: Standalone stage cue (!seg) with vault <video> + stage.audio_url -> MUST mute vault <video>
  P.sync({
    state: "live",
    playing: null,
    stage: { id: "st-1", visual_kind: "video", visual_url: vUrl, audio_url: aUrl, elapsed: 2 },
  }, 0);
  await new Promise((r) => setTimeout(r, 25));
  assert.strictEqual(vaultVideo.muted, true, "vault video must be muted when standalone stage plays stage.audio_url");
  assert.strictEqual(voiceStarts, 1, "stage.audio_url must play");

  // Case 2: Standalone stage cue (!seg) with vault <video> + stage.show_video + stage.video -> MUST mute vault <video> and keep YouTube
  const stopsBeforeCase2 = ytStopCalls;
  P.sync({
    state: "live",
    playing: null,
    stage: { id: "st-2", visual_kind: "video", visual_url: vUrl, show_video: true, video: "dQw4w9WgXcQ", elapsed: 5 },
  }, 0);
  await new Promise((r) => setTimeout(r, 25));
  assert.strictEqual(vaultVideo.muted, true, "vault video must be muted when standalone stage plays YouTube");
  assert.strictEqual(ytStopCalls, stopsBeforeCase2, "playVaultVideo must keepYouTube when stage plays YouTube");
  assert.strictEqual(ytLoads.length, 1);
  assert.strictEqual(ytLoads[0].videoId, "dQw4w9WgXcQ");

  // Case 3a: Metadata-only track (no playable segment deck) + vault <video> + stage.show_video + stage.video -> MUST mute vault <video> and keep YouTube
  const stopsBeforeCase3 = ytStopCalls;
  P.sync({
    state: "live",
    playing: { id: "seg-meta-1", kind: "track", elapsed: 3, track: { source: "local" } },
    stage: { id: "st-3", visual_kind: "video", visual_url: vUrl, show_video: true, video: "9bZkp7q19f0", elapsed: 4 },
  }, 0);
  await new Promise((r) => setTimeout(r, 25));
  assert.strictEqual(vaultVideo.muted, true, "vault video must be muted on metadata-only track + stage.video");
  assert.strictEqual(ytStopCalls, stopsBeforeCase3, "keepYouTube must hold for metadata-only track + stage.video");
  assert.strictEqual(ytLoads[ytLoads.length - 1].videoId, "9bZkp7q19f0");

  // Case 3b: Playable Apple Music track + vault <video> -> MUST mute vault <video> (Apple Music owns audio!)
  P.sync({
    state: "live",
    playing: { id: "seg-am-1", kind: "track", elapsed: 3, track: { source: "apple_music", apple_song: "1440857781" } },
    stage: { id: "st-3b", visual_kind: "video", visual_url: vUrl, elapsed: 4 },
  }, 0);
  await new Promise((r) => setTimeout(r, 25));
  assert.strictEqual(vaultVideo.muted, true, "vault video must be muted while Apple Music track plays");

  // Case 4: Standalone vault <video> alone -> MUST remain unmuted
  P.sync({
    state: "live",
    playing: null,
    stage: { id: "st-4", visual_kind: "video", visual_url: vUrl, elapsed: 1 },
  }, 0);
  assert.strictEqual(vaultVideo.muted, false, "standalone vault video without competing audio must stay unmuted");

  // Case 5: opts.force=true resyncs vault video instead of short-circuiting on activeStageVideoId
  const playsBeforeForce = videoPlayCalls;
  P.sync({
    state: "live",
    playing: null,
    stage: { id: "st-4", visual_kind: "video", visual_url: vUrl, elapsed: 12 },
  }, 0, { force: true });
  assert.strictEqual(videoPlayCalls, playsBeforeForce + 1, "force:true must resync vault video");
  assert.strictEqual(vaultVideo.currentTime, 12, "force:true must seek vault video to new elapsed offset");
}

main().then(() => console.log("VAULT_OVERLAP_OK")).catch((e) => { console.error(e); process.exit(1); });
"""
        proc = subprocess.run(
            [node, "-e", player_harness, *map(str, PLAYER_SCRIPTS)],
            check=True, capture_output=True, text=True, timeout=15,
        )
        self.assertIn("VAULT_OVERLAP_OK", proc.stdout)

        app_harness = r"""
const fs = require("fs");
const vm = require("vm");
const assert = require("assert");

async function main() {
  const els = new Map();
  const makeEl = (id) => {
    const listeners = {};
    const el = {
      id, hidden: false, disabled: false, value: "", textContent: "", href: "",
      dataset: {}, style: {}, listeners,
      classList: { toggle() {}, remove() {}, add() {} },
      setAttribute() {}, getAttribute() { return null; }, appendChild() {},
      addEventListener(ev, fn) { (listeners[ev] = listeners[ev] || []).push(fn); },
    };
    els.set(id, el);
    return el;
  };
  [
    "channels", "shows", "playlist", "more", "progress-fill", "time-elapsed", "time-total",
    "live-pill", "live-state", "channel-freq", "show-title", "show-meta",
    "rc-enjoy", "rc-music", "rc-talk", "ext-link", "np-text", "np-kind", "np-speaker", "np-title",
    "up-next-wrap", "up-next", "station-name", "station-motto", "tune", "hear", "volume", "volume-pct",
    "mute", "req-query", "req-track-id", "req-video", "discover-results", "request-form",
    "request-submit", "req-feedback", "req-listener", "req-note",
  ].forEach(makeEl);

  let onAirInterval = null;
  let pollN = 0;
  const payloads = [
    // Poll 1: spoofed host "evil-youtube.com" must NOT be labeled "Open on YouTube"
    {
      channel: { id: "main", name: "Main", frequency: "FM 91.9" },
      state: "live",
      show: { title: "Show", start: 100 },
      playing: { id: "s1", kind: "track", title: "T", duration: 60, elapsed: 10, track: { url: "https://evil-youtube.com/watch?v=x" } },
      up_next: [], reactions: {},
    },
    // Poll 2: legitimate subdomain "music.youtube.com" -> "Open on YouTube"
    {
      channel: { id: "main", name: "Main", frequency: "FM 91.9" },
      state: "live",
      show: { title: "Show", start: 100 },
      playing: { id: "s2", kind: "track", title: "T2", duration: 60, elapsed: 10, track: { url: "https://music.youtube.com/watch?v=x" } },
      up_next: [], reactions: {},
    },
    // Poll 3: standalone live stage with YouTube video -> updateProgress & ext-link click use stage elapsed!
    {
      channel: { id: "main", name: "Main", frequency: "FM 91.9" },
      state: "live",
      show: { title: "Show", start: 100 },
      playing: null,
      stage: { id: "st-1", mode: "video", title: "Stage YT", video: "dQw4w9WgXcQ", started: 1000, until: 1120, elapsed: 30, remaining: 90 },
      up_next: [], reactions: {},
    },
  ];

  const ctx = {
    window: null,
    document: {
      title: "",
      getElementById: (id) => els.get(id) || makeEl(id),
      querySelectorAll: () => [],
      createElement: () => makeEl("_dyn_" + Math.random()),
    },
    location: { search: "", href: "http://127.0.0.1:19425/" },
    history: { replaceState() {} },
    URL, URLSearchParams, AbortController, Date, Math, Number, String, Array, Set, JSON, Promise, Error,
    encodeURIComponent, setTimeout, clearTimeout,
    setInterval: (fn, ms) => { if (ms === 3000) onAirInterval = fn; return 1; },
    RadioPlayer: { sync() {}, stop() {} },
    fetch: (path) => {
      if (path.startsWith("/station")) {
        return Promise.resolve({ ok: true, status: 200, json: async () => ({ station: { name: "Test FM", motto: "" }, selected_channel: "main", channels: [], schedule: [] }) });
      }
      if (path.startsWith("/playlist")) {
        return Promise.resolve({ ok: true, status: 200, json: async () => ({ items: [], next_before: null }) });
      }
      if (path.startsWith("/on-air")) {
        const p = payloads[Math.min(pollN, payloads.length - 1)];
        pollN += 1;
        return Promise.resolve({ ok: true, status: 200, json: async () => p });
      }
      return Promise.resolve({ ok: true, status: 200, json: async () => ({}) });
    },
  };
  ctx.window = ctx;
  vm.runInNewContext(fs.readFileSync(process.argv[1], "utf8"), ctx);
  await new Promise((r) => setTimeout(r, 25));

  assert.strictEqual(els.get("ext-link").textContent, "Open link", "evil-youtube.com must not match YouTube label");

  await onAirInterval();
  assert.strictEqual(els.get("ext-link").textContent, "Open on YouTube", "music.youtube.com must match YouTube label");

  await onAirInterval();
  assert.strictEqual(els.get("time-total").textContent, "2:00", "standalone stage progress total must be 2:00");
  assert.strictEqual(els.get("time-elapsed").textContent, "0:30", "standalone stage progress elapsed must be 0:30");
  const extLink = els.get("ext-link");
  assert.strictEqual(extLink.dataset.video, "dQw4w9WgXcQ");
  for (const fn of extLink.listeners.click || []) {
    fn({ currentTarget: extLink });
  }
  assert.ok(extLink.href.includes("&t=30s"), `expected &t=30s in ${extLink.href}`);
}

main().then(() => console.log("APP_STAGE_OK")).catch((e) => { console.error(e); process.exit(1); });
"""
        proc2 = subprocess.run(
            [node, "-e", app_harness, str(RADIO_DIR / "site" / "app.js")],
            check=True, capture_output=True, text=True, timeout=15,
        )
        self.assertIn("APP_STAGE_OK", proc2.stdout)

    async def test_cr_403cc4_p2_and_p3_fixes_direct_audio_ffprobe_gen_stop_soloist_shutdown(self):
        import worker as radio_worker

        # 1. P2: _mirror_asset_to_catalog probes REAL on-disk vault path off-loop (never Path("/media/<sha256>"))
        mp3_file = self.media_dir / "short-jingle.mp3"
        mp3_file.write_bytes(b"ID3SHORTJINGLEBYTES" * 16)
        os.chmod(mp3_file, 0o600)
        probed_paths: list[Path] = []

        def _fake_probe(_ffprobe, path: Path) -> int:
            probed_paths.append(path)
            self.assertTrue(path.is_file(), f"expected real on-disk vault file, got {path}")
            return 42

        with patch("song_search._probe_duration_sync", side_effect=_fake_probe):
            reg = await self._keeper("host-a", "radio_media", {
                "action": "register", "title": "Short Jingle", "file_path": str(mp3_file),
            })
        self.assertFalse(reg.get("isError"))
        self.assertEqual(len(probed_paths), 1)
        self.assertEqual(probed_paths[0].parent, self.hub.vault.root)
        self.assertEqual(reg["structuredContent"]["track"]["seconds"], 42)

        # 2. P2: LocalPlayback._stop_sync ignores stale stop generation so newer afplay is never killed
        lp = LocalPlayback(enabled=True)
        terminated: list[int] = []

        class _DummyProc:
            def poll(self):
                return None

            def terminate(self):
                terminated.append(1)

            def wait(self, timeout=None):
                return 0

        lp._gen = 2
        lp._proc = _DummyProc()  # type: ignore[assignment]
        lp._stop_sync(1)  # stale generation -> must NOT stop proc!
        self.assertEqual(terminated, [])
        self.assertIsNotNone(lp._proc)
        lp._stop_sync(2)  # current generation -> stops cleanly
        self.assertEqual(terminated, [1])
        self.assertIsNone(lp._proc)

        # 2b. P3/P2 race guard: async vault_file_fn superseded by stop_async or newer segment must NOT start stale audio
        entered = asyncio.Event()
        release = asyncio.Event()
        vault_result: list[Path | None] = [self.hub.vault.root / "dummy.mp3"]

        async def _slow_vault_file(_asset_id: str) -> Path | None:
            entered.set()
            await release.wait()
            return vault_result[0]

        started_files: list[Path] = []
        lp_race = LocalPlayback(
            enabled=True,
            vault_root=self.hub.vault.root,
            vault_file_fn=_slow_vault_file,
        )
        vault_seg = {
            "id": "seg-vault-race",
            "channel": "main",
            "track": {"id": "vault:" + "a" * 64, "source": TrackSource.VAULT},
        }
        with patch.object(lp_race, "_start_file_sync", side_effect=lambda _g, p, _r: started_files.append(p)):
            # Case A: stop_async() runs while vault SHA-256 verification is pending -> must stay stopped
            t_play = asyncio.create_task(lp_race.play_segment_async(vault_seg, self.store.audio_dir))
            await entered.wait()
            await lp_race.stop_async()
            release.set()
            await t_play
            self.assertEqual(started_files, [])
            self.assertIsNone(lp_race.playing_channel)

            # Case B: newer segment supersedes while slow vault_file_fn returns None -> must NOT kill newer segment
            entered.clear()
            release.clear()
            vault_result[0] = None
            t_play2 = asyncio.create_task(lp_race.play_segment_async(vault_seg, self.store.audio_dir))
            await entered.wait()
            newer_gen = lp_race._bump_gen("pop")
            release.set()
            await t_play2
            self.assertEqual(lp_race._current_gen(), newer_gen)
            self.assertEqual(lp_race.playing_channel, "pop")

        # 3. P2: worker.serve() stops SpotifySync in finally even when --local-audio is False
        native_dir = self.root / "native-soloist-shutdown"
        native_dir.mkdir(mode=0o700)
        (native_dir / "data").mkdir(mode=0o700)
        (native_dir / "cache").mkdir(mode=0o700)
        sb = native_dir / "soloist"
        sb.write_text("#!/bin/sh\nexit 0\n", encoding="utf-8")
        os.chmod(sb, 0o700)

        stop_calls: list[int] = []
        orig_sp_stop = SpotifySync.stop

        def _spy_sp_stop(self_sp):
            stop_calls.append(1)
            return orig_sp_stop(self_sp)

        async def _noop_requests(*_a, **_kw):
            return None

        serve_args = radio_worker.build_parser().parse_args([
            "--state-dir", str(self.root / "serve-state"),
            "--data-dir", str(self.data_dir),
            "--spotify-soloist", str(native_dir),
        ])
        self.assertFalse(serve_args.local_audio)
        with patch.object(radio_worker, "requests", side_effect=_noop_requests), \
             patch.object(SpotifySync, "stop", _spy_sp_stop):
            await radio_worker.serve(serve_args)
        self.assertGreaterEqual(len(stop_calls), 1)

        # 3b. P2 exception safety: serve() still calls SpotifySync.stop() even if air.shutdown() fails
        stop_calls.clear()

        async def _boom_shutdown(_self_air):
            raise RuntimeError("simulated air shutdown error")

        with patch.object(radio_worker, "requests", side_effect=_noop_requests), \
             patch.object(AirEngine, "shutdown", _boom_shutdown), \
             patch.object(SpotifySync, "stop", _spy_sp_stop):
            await radio_worker.serve(serve_args)
        self.assertGreaterEqual(len(stop_calls), 1)

        # 4. P3: Soloist & installer reject dangling symlink at cache/
        from inputs import Refusal
        bad_solo = self.root / "bad-soloist-dangling"
        bad_solo.mkdir(mode=0o700)
        (bad_solo / "data").mkdir(mode=0o700)
        bsb = bad_solo / "soloist"
        bsb.write_text("#!/bin/sh\nexit 0\n", encoding="utf-8")
        os.chmod(bsb, 0o700)
        (bad_solo / "cache").symlink_to(self.root / "missing-target")
        with self.assertRaises(Refusal):
            Soloist(bad_solo)
        station = publisher(self)
        preview = ("--data-dir", str(self.data_dir), "--spotify-soloist", str(bad_solo), "--dry-run")
        station.refusal(*preview)
        (bad_solo / "cache").unlink()
        self.assertEqual(station.install(*preview)["installation"], "radio")
        self.assertFalse(station.declaration.exists())

        # 5. P2: player.js pre-Tune In mute/volume does not leave directAudio muted/attenuated after Tune In + unmute
        node = shutil.which("node")
        if node is not None:
            direct_harness = r"""
const fs = require("fs");
const vm = require("vm");
const assert = require("assert");

(async () => {
  const els = new Map();
  const makeEl = (id) => {
    const el = {
      id, hidden: true, src: "", muted: false, volume: 1, paused: true,
      readyState: 1, duration: 60, currentTime: 0, textContent: "",
      width: 240, height: 20, children: [],
      classList: { toggle() {}, remove() {}, add() {} },
      getContext: () => ({ clearRect() {}, fillRect() {}, fillStyle: "" }),
      play() { this.paused = false; return Promise.resolve(); },
      pause() { this.paused = true; },
      removeAttribute(k) { if (k === "src") this.src = ""; },
      load() {}, addEventListener() {}, removeEventListener() {},
      appendChild(c) { this.children.push(c); return c; },
    };
    els.set(id, el);
    return el;
  };
  ["vu-meter", "vu-mode", "vu-db", "yt-stage", "yt-player", "embed-stage", "hear", "tune", "vault-video", "direct-audio"].forEach(makeEl);

  let gainValue = 1;
  class FakeAudioContext {
    get state() { return "running"; }
    get currentTime() { return 0; }
    createGain() {
      return {
        gain: {
          get value() { return gainValue; },
          set value(v) { gainValue = v; },
          setValueAtTime(v) { gainValue = v; },
        },
        connect() {},
      };
    }
    createAnalyser() { return { fftSize: 256, smoothingTimeConstant: 0.65, connect() {}, getByteTimeDomainData() {} }; }
    createMediaElementSource() { return { connect() {} }; }
    resume() { return Promise.resolve(); }
  }

  const ctx = {
    window: null,
    document: { getElementById: (id) => els.get(id) || null, createElement: () => ({}), head: { appendChild() {} } },
    performance: { now: () => 1000 },
    AbortController, Uint8Array, Math, Number, Promise, Error,
    AudioContext: FakeAudioContext,
    setTimeout, clearTimeout, requestAnimationFrame: () => 0, addEventListener() {},
    location: { origin: "https://radio.example.org" },
  };
  ctx.window = ctx;
  for (const script of process.argv.slice(1)) vm.runInNewContext(fs.readFileSync(script, "utf8"), ctx);

  const P = ctx.window.RadioPlayer;
  const da = els.get("direct-audio");

  // Mute and lower volume BEFORE Tune In (before directAudioConnected becomes true)
  P.setVolume(25);
  assert.strictEqual(P.toggleMute(), true);
  assert.strictEqual(da.muted, true);
  assert.strictEqual(da.volume, 0.25);

  // Now Tune In (connects MediaElementSource), unmute, restore volume, and playDirectAudio via sync()
  assert.strictEqual(P.toggleTune(), true);
  assert.strictEqual(da.muted, false, "connecting directAudio to WebAudio must clear pre-tune muted=true");
  assert.strictEqual(da.volume, 1, "connecting directAudio to WebAudio must reset directAudio.volume=1");
  assert.strictEqual(P.toggleMute(), false);
  P.setVolume(80);
  const mediaUrl = "/media/" + "a".repeat(64);
  P.sync({
    state: "live",
    channel: { id: "main" },
    playing: {
      id: "seg-da-1",
      kind: "track",
      elapsed: 4,
      track: { source: "vault", audio_url: mediaUrl },
    },
  }, 0);
  assert.strictEqual(da.src, mediaUrl, "playDirectAudio must load the vault audio URL");
  assert.strictEqual(da.paused, false, "playDirectAudio must start playback");
  assert.strictEqual(da.muted, false);
  assert.strictEqual(da.volume, 1, "applyVolume must keep directAudio.volume=1 once WebAudio gain controls output");
  assert.strictEqual(gainValue, 0.8);
  console.log("DIRECT_AUDIO_OK");
})().catch((e) => { console.error(e); process.exit(1); });
"""
            proc_da = subprocess.run(
                [node, "-e", direct_harness, *map(str, PLAYER_SCRIPTS)],
                check=True, capture_output=True, text=True, timeout=15,
            )
            self.assertIn("DIRECT_AUDIO_OK", proc_da.stdout)

            # Discovery and submission must agree on the selected recording, even after edits.
            discover_click_harness = r"""
const fs = require("fs");
const vm = require("vm");
const assert = require("assert");

async function main() {
  const els = new Map();
  const makeEl = (id) => {
    const el = {
      id, hidden: false, disabled: false, value: "", textContent: "", className: "",
      href: "", type: "", dataset: {}, children: [], listeners: {},
      classList: { toggle() {}, add() {}, remove() {} },
      addEventListener(ev, fn) { (this.listeners[ev] ||= []).push(fn); },
      appendChild(c) { this.children.push(c); return c; },
      setAttribute() {}, removeAttribute() {},
    };
    if (id) els.set(id, el);
    return el;
  };
  [
    "channels", "shows", "playlist", "more", "progress-fill", "time-elapsed", "time-total",
    "live-pill", "live-state", "channel-freq", "show-title", "show-meta",
    "rc-enjoy", "rc-music", "rc-talk", "ext-link", "np-text", "np-kind", "np-speaker", "np-title",
    "up-next-wrap", "up-next", "station-name", "station-motto", "tune", "hear", "volume", "volume-pct",
    "mute", "req-query", "req-track-id", "req-video", "discover-results", "request-form",
    "request-submit", "req-feedback", "req-listener", "req-note",
  ].forEach(makeEl);

  const discoverItems = [
    { provider: "spotify", artist: "Sp Artist", title: "Sp Song", store: "Spotify", ref: "spotify:track:4cOdK2wGLETKBW3PvgPWqT" },
    { provider: "apple_music", artist: "Ap Artist", title: "Ap Song", store: "Apple Music", ref: "https://music.apple.com/us/song/1559667895" },
    { provider: "soundcloud", artist: "Sc Artist", title: "Sc Song", store: "SoundCloud", ref: "https://soundcloud.com/user/track-name" },
    { provider: "catalog", id: "local:abc123", artist: "Cat Artist", title: "Cat Song", store: "Catalog", ref: "local:abc123" },
    { provider: "itunes", artist: "It Artist", title: "It Song", store: "Apple Music", ref: "It Artist - It Song" },
    { provider: "itunes", artist: "It Artist", title: "Live cut", apple_song: "123456789" },
    { provider: "youtube", artist: "You Artist", title: "You Song", video: "abcdefghijk" },
  ];

  // Clearing a list in the browser also detaches all previous result buttons.
  const box = els.get("discover-results");
  Object.defineProperty(box, "textContent", { set() { this.children = []; } });
  const submitted = [];
  const received = () => ({ ok: true, status: 201, json: async () => ({ accepted: true, request_id: "test-request", channel: "main", repeated: false }) });
  let post = () => Promise.resolve(received());
  let lookup = async () => ({ ok: true, json: async () => ({ items: discoverItems }) });
  let scheduledDiscover = null;
  const ctx = {
    window: null,
    RadioRequestReceipts: {
      async reserve() { return { id: require("node:crypto").randomBytes(16).toString("hex"), release() {} }; },
    },
    document: {
      title: "",
      getElementById: (id) => els.get(id) || makeEl(id),
      querySelectorAll: () => [],
      createElement: () => makeEl(""),
    },
    location: { search: "", href: "http://127.0.0.1:19425/" },
    history: { replaceState() {} },
    URL, URLSearchParams, AbortController, Date, Math, Number, String, Array, Set, JSON, Promise, Error,
    encodeURIComponent,
    setTimeout: (fn, ms) => { if (ms === 300) { scheduledDiscover = fn; return 42; } return setTimeout(fn, ms); },
    clearTimeout: () => {},
    setInterval: () => 1,
    RadioPlayer: { sync() {}, stop() {} },
    fetch: (path, options) => {
      if (path.startsWith("/discover")) return lookup(path, options);
      if (path === "/request") {
        submitted.push(JSON.parse(options.body));
        return post();
      }
      if (path.startsWith("/station")) {
        return Promise.resolve({ ok: true, status: 200, json: async () => ({ station: { name: "Test FM", motto: "" }, selected_channel: "main", channels: [], schedule: [] }) });
      }
      if (path.startsWith("/playlist")) {
        return Promise.resolve({ ok: true, status: 200, json: async () => ({ items: [], next_before: null }) });
      }
      return Promise.resolve({ ok: true, status: 200, json: async () => ({ channel: { id: "main" }, state: "live", up_next: [], reactions: {} }) });
    },
  };
  ctx.window = ctx;
  vm.runInNewContext(fs.readFileSync(process.argv[1], "utf8"), ctx);
  await new Promise((r) => setTimeout(r, 20));

  const reqQuery = els.get("req-query");
  const field = (id) => els.get(id).value;
  const input = (q) => {
    reqQuery.value = q;
    scheduledDiscover = null;
    for (const fn of reqQuery.listeners.input) fn();
  };
  const click = b => b.listeners.click.forEach(fn => fn());
  const enter = (repeat = false) => {
    let prevented = false;
    reqQuery.listeners.keydown[0]({ key: "Enter", repeat, preventDefault() { prevented = true; } });
    assert.ok(prevented);
  };
  const submit = () => els.get("request-form").listeners.submit[0]({preventDefault(){}});
  const expected = [
    ["spotify:track:4cOdK2wGLETKBW3PvgPWqT", ""],
    ["https://music.apple.com/us/song/1559667895", ""],
    ["https://soundcloud.com/user/track-name", ""],
    ["Cat Artist - Cat Song", "local:abc123"],
    ["It Artist - It Song", ""],
    ["It Artist - Live cut", "", "https://music.apple.com/us/song/123456789"],
    ["You Artist - You Song", "", "abcdefghijk"],
  ];
  for (let i = 0; i < expected.length; i++) {
    input(i ? "밤" : "https://open.spotify.com/track/4cOdK2wGLETKBW3PvgPWqT");
    assert.ok(scheduledDiscover);
    await scheduledDiscover();
    const btns = box.children;
    assert.strictEqual(btns.length, expected.length);
    click(btns[i]);
    assert.strictEqual(field("req-query"), expected[i][0]);
    assert.strictEqual(field("req-track-id"), expected[i][1]);
    assert.strictEqual(box.hidden, true);
    assert.strictEqual(submitted.length, i);
    const saved = lookup;
    lookup = async () => ({ ok: false, status: 429 });
    reqQuery.listeners.compositionstart[0]();
    reqQuery.listeners.compositionend[0]();
    enter();
    await new Promise(r => setImmediate(r));
    lookup = saved;
    await submit();
    assert.strictEqual(submitted[i].query, expected[i][2] || expected[i][0]);
    assert.strictEqual(submitted[i].track_id || "", expected[i][1]);
    assert.strictEqual(submitted[i].video || "", i === 6 ? "abcdefghijk" : "");
  }
  // Enter on the name should move to the song without submitting the form.
  let moved = 0;
  reqQuery.focus = () => { moved++; };
  const nameKey = els.get("req-listener").listeners.keydown[0];
  let prevented = 0;
  const key = { key: "Enter", preventDefault() { prevented++; } };
  nameKey({...key, isComposing: true});
  nameKey({...key, keyCode: 229});
  nameKey(key);
  assert.strictEqual(moved, 1);
  assert.strictEqual(prevented, 1);
  assert.strictEqual(submitted.length, expected.length);
  // A late lookup, detached button or composed keystroke cannot restore a stale choice.
  input("밤");
  await scheduledDiscover();
  const old = box.children[3];
  let release;
  let lookups = 0;
  lookup = () => new Promise(r => { lookups++; release = r; });
  input("next");
  assert.strictEqual(box.hidden, true);
  const earlier = scheduledDiscover();
  enter();
  enter(true);
  click(els.get("req-search"));
  assert.strictEqual(lookups, 1);
  input("last");
  click(old);
  assert.strictEqual(field("req-track-id"), "");
  assert.strictEqual(field("req-query"), "last");
  lookup = async () => { lookups++; return { ok: false, status: 429 }; };
  await scheduledDiscover();
  const afterError = els.get("discover-status").textContent;
  assert.ok(afterError);
  release({ ok: true, json: async () => ({ items: discoverItems }) });
  await earlier;
  assert.strictEqual(box.hidden, true);
  assert.strictEqual(els.get("discover-status").textContent, afterError);
  reqQuery.listeners.compositionstart[0]();
  input("ㅂ");
  assert.strictEqual(scheduledDiscover, null);
  reqQuery.value = "밤";
  reqQuery.listeners.compositionend[0]();
  assert.ok(scheduledDiscover);
  enter(true);
  assert.strictEqual(lookups, 2);
  enter();
  assert.strictEqual(lookups, 3);
  assert.strictEqual(submitted.length, expected.length);
  // Do not erase the next draft or submit the same song twice during a slow POST.
  function nextPost() {
    return new Promise(started => {
      post = () => new Promise(r => { release = r; started(); });
    });
  }
  const firstPost = nextPost();
  const pending = submit();
  await submit();
  await firstPost;
  assert.strictEqual(submitted.length, expected.length + 1);
  assert.strictEqual(submitted.at(-1).query, "밤");
  input("새 곡");
  els.get("req-note").value = "다음 신청";
  release(received());
  await pending;
  assert.strictEqual(field("req-query"), "새 곡");
  assert.strictEqual(field("req-note"), "다음 신청");
  assert.strictEqual(els.get("request-submit").disabled, false);
  const secondPost = nextPost();
  const same = submit();
  await secondPost;
  let delayed;
  lookup = () => new Promise(r => { delayed = r; });
  enter();
  release(received());
  await same;
  assert.strictEqual(field("req-query"), "");
  assert.strictEqual(field("req-note"), "");
  delayed({ ok: true, json: async () => ({ items: discoverItems }) });
  await new Promise(r => setImmediate(r));
  assert.strictEqual(box.hidden, true);
  console.log("DISCOVER_REF_OK");
}
main().catch((e) => { console.error(e); process.exit(1); });
"""
            proc_disc = subprocess.run(
                [node, "-e", discover_click_harness, str(RADIO_DIR / "site" / "app.js")],
                check=True, capture_output=True, text=True, timeout=15,
            )
            self.assertIn("DISCOVER_REF_OK", proc_disc.stdout)

    async def test_a_station_measures_its_music_with_the_ffprobe_beside_its_ffmpeg(self):
        import worker as radio_worker

        tools = self.root / "tools"
        tools.mkdir()
        probe = tools / "ffprobe"
        probe.write_text("#!/bin/sh\necho 97.2\n", encoding="utf-8")
        probe.chmod(0o700)
        (self.media_dir / "Artist - Song.mp3").write_bytes(b"ID3")
        state_dir = self.root / "serve-state"
        reader = shutil.which("masc-addon-worker")
        self.assertIsNotNone(reader)
        args = radio_worker.build_parser().parse_args([
            "--state-dir", str(state_dir), "--no-youtube",
            "--patchbay-worker", str(Path(reader).resolve()),
            "--music-dir", str(self.media_dir), "--ffmpeg", str(tools / "ffmpeg"),
        ])
        # A service manager can start the station with a PATH that has no media tools.
        with patch.dict(os.environ, {"PATH": ""}), patch.object(radio_worker, "requests"):
            await radio_worker.serve(args)
        store = RadioStore(state_dir)
        self.addCleanup(store.close)
        self.assertEqual([t["seconds"] for t in store.list_tracks(source=TrackSource.LOCAL)], [97])

    async def test_two_hour_shift_commitments_handover_and_anti_abandonment(self):
        shift_toml = """
[station]
name = "Shift FM"
motto = "Committed 2h booths"
timezone = "Asia/Seoul"
language = "ko"
country = "KR"

[participants]
hosts = ["host-a", "host-b"]
panelists = ["guest-c"]

[participants.credits]
host-a = "DJ Alpha"
host-b = "DJ Beta"
guest-c = "Guest Charlie"

[[channels]]
id = "main"
name = "Main"
frequency = "FM 91.9"
default_host = "host-a"

  [[channels.shows]]
  start_hour = 16
  end_hour = 18
  title = "Late Afternoon"
  host = "host-a"

  [[channels.shows]]
  start_hour = 18
  end_hour = 20
  title = "Evening Drive"
  host = "host-b"

  [[channels.shows]]
  start_hour = 20
  end_hour = 22
  title = "Night Glow"
  host = "host-a"

[[channels]]
id = "cinema"
name = "Cinema"
frequency = "FM 98.5"

  [[channels.shows]]
  start_hour = 20
  end_hour = 22
  title = "Cinema Night"
  host = "host-c"
"""
        tz = ZoneInfo("Asia/Seoul")
        cfg_path = self.data_dir / "station.toml"
        cfg_path.write_text(shift_toml, encoding="utf-8")
        os.chmod(cfg_path, 0o600)
        self.config.reload_strict()

        # Seed a verified track for baton handover verification
        self.store.upsert_track(
            track_id="spotify:track:4cOdK2wGLETKBW3PvgPWqT",
            source=TrackSource.SPOTIFY,
            artist="Sunset Band",
            title="Golden Hour",
            seconds=180,
            added_by="host-a",
        )

        # 1. At 17:50 KST (inside 16:00-18:00 slot), tick materializes host-a's 2-hour ON_AIR shift
        self.now = datetime(2026, 12, 13, 17, 50, tzinfo=tz).timestamp()
        await self.air.tick(self.now)

        listed = await self._keeper("host-a", "radio_shifts", {"action": "list", "channel": "main"})
        self.assertFalse(listed.get("isError"))
        shifts = listed["structuredContent"]["shifts"]
        self.assertEqual(len(shifts), 3)
        slot0 = shifts[0]
        self.assertEqual(slot0["host"], "host-a")
        self.assertEqual(slot0["scheduled_host"], "host-a")
        self.assertEqual(slot0["status"], "on_air")
        self.assertIsNotNone(slot0["shift_id"])
        self.assertIsNotNone(listed["structuredContent"]["my_active_shift"])

        due = self.store.due_signals(self.now + 1)
        start_sigs = [s for s in due if s["kind"] == SignalKind.SHIFT_START.value and s["binding"] == "mic-host-a"]
        self.assertEqual(len(start_sigs), 1)
        start_payload = json.loads(start_sigs[0]["payload_json"])
        self.assertEqual(start_payload["shift_id"], slot0["shift_id"])
        self.assertEqual(start_payload["duration_minutes"], 120)

        # 2. Host speaks & queues track -> breaks_delivered increments, radio_status & radio_inbox expose active shift
        sp = await self._keeper("host-a", "radio_speak", {
            "channel": "main",
            "text": "16시부터 18시까지 DJ Alpha가 끝까지 자리를 지킵니다. 다음 곡은 Golden Hour!",
            "consent": True,
            "track_id": "spotify:track:4cOdK2wGLETKBW3PvgPWqT",
        })
        self.assertFalse(sp.get("isError"), msg=sp)
        await self.air.tick(self.now + 1)
        self.now += 10.0  # advance past voice segment so track plays and voice finishes
        await self.air.tick(self.now)

        st_res = await self._keeper("host-a", "radio_status", {"channel": "main"})
        self.assertFalse(st_res.get("isError"))
        st_body = st_res["structuredContent"]
        self.assertEqual(st_body["my_active_shift"]["id"], slot0["shift_id"])
        self.assertGreaterEqual(st_body["channel"]["active_shift"]["breaks_delivered"], 1)
        self.assertEqual(st_body["channel"]["active_shift"]["slot_end"], start_payload["slot_end"])

        inbox_res = await self._keeper("host-a", "radio_inbox", {})
        self.assertFalse(inbox_res.get("isError"))
        self.assertEqual(inbox_res["structuredContent"]["my_active_shift"]["id"], slot0["shift_id"])

        # 3. Anti-abandonment & access guards (all proven_pre_effect!)
        abandon = await self._keeper("host-a", "radio_shifts", {
            "action": "release", "shift_id": slot0["shift_id"],
        })
        self.assertTrue(abandon.get("isError"))
        self.assertEqual(abandon["structuredContent"]["code"], "commitment_active")
        self.assertEqual(abandon["_meta"]["io.github.jeong-sik/masc.lane.failure"]["effect"], "proven_pre_effect")

        hijack = await self._keeper("host-b", "radio_shifts", {
            "action": "book", "channel": "main", "slot_index": 0, "host": "host-b",
        })
        self.assertTrue(hijack.get("isError"))
        self.assertEqual(hijack["structuredContent"]["code"], "shift_occupied")
        self.assertEqual(hijack["_meta"]["io.github.jeong-sik/masc.lane.failure"]["effect"], "proven_pre_effect")

        panel_book = await self._keeper("guest-c", "radio_shifts", {
            "action": "book", "channel": "main", "slot_index": 2, "host": "host-a",
        })
        self.assertTrue(panel_book.get("isError"))
        self.assertEqual(panel_book["structuredContent"]["code"], "unauthorized_host")
        self.assertEqual(panel_book["_meta"]["io.github.jeong-sik/masc.lane.failure"]["effect"], "proven_pre_effect")

        # 4. At 17:57 KST (final 4 minutes), tick emits SHIFT_CLOSING for handover wrap-up
        self.now = datetime(2026, 12, 13, 17, 57, tzinfo=tz).timestamp()
        await self.air.tick(self.now)
        due_close = self.store.due_signals(self.now + 1)
        close_sigs = [s for s in due_close if s["kind"] == SignalKind.SHIFT_CLOSING.value]
        self.assertEqual(len(close_sigs), 1)
        self.assertEqual(json.loads(close_sigs[0]["payload_json"])["shift_id"], slot0["shift_id"])

        # 5. Cross-host invite -> accept -> cross-channel overlap refusal -> upcoming release -> decline
        inv = await self._keeper("host-a", "radio_shifts", {
            "action": "book", "channel": "main", "slot_index": 2, "host": "host-b",
            "note": "Cover 20:00 Night Glow",
        })
        self.assertFalse(inv.get("isError"))
        inv_shift = inv["structuredContent"]["shift"]
        self.assertEqual(inv_shift["status"], "invited")
        inv_sigs = [s for s in self.store.due_signals(self.now + 1) if s["kind"] == SignalKind.SHIFT_INVITE.value]
        self.assertTrue(any(s["binding"] == "mic-host-b" for s in inv_sigs))

        # Wrong host cannot accept
        wrong_acc = await self._keeper("host-a", "radio_shifts", {
            "action": "accept", "shift_id": inv_shift["id"],
        })
        self.assertTrue(wrong_acc.get("isError"))
        self.assertEqual(wrong_acc["structuredContent"]["code"], "forbidden")
        self.assertEqual(wrong_acc["_meta"]["io.github.jeong-sik/masc.lane.failure"]["effect"], "proven_pre_effect")

        acc = await self._keeper("host-b", "radio_shifts", {
            "action": "accept", "shift_id": inv_shift["id"],
        })
        self.assertFalse(acc.get("isError"))
        self.assertEqual(acc["structuredContent"]["shift"]["status"], "committed")

        # Cross-channel overlapping booking for host-b on cinema 20:00-22:00 is blocked pre-effect!
        overlap = await self._keeper("host-b", "radio_shifts", {
            "action": "book", "channel": "cinema", "slot_index": 0, "host": "host-b",
        })
        self.assertTrue(overlap.get("isError"))
        self.assertEqual(overlap["structuredContent"]["code"], "shift_conflict")
        self.assertEqual(overlap["_meta"]["io.github.jeong-sik/masc.lane.failure"]["effect"], "proven_pre_effect")

        # Releasing an upcoming (not yet on-air) shift IS allowed
        rel_up = await self._keeper("host-b", "radio_shifts", {
            "action": "release", "shift_id": inv_shift["id"], "note": "Schedule change",
        })
        self.assertFalse(rel_up.get("isError"))
        self.assertEqual(rel_up["structuredContent"]["shift"]["status"], "released")

        # Re-invite and decline
        inv2 = await self._keeper("host-a", "radio_shifts", {
            "action": "book", "channel": "main", "slot_index": 2, "host": "host-b",
        })
        self.assertFalse(inv2.get("isError"))
        dec = await self._keeper("host-b", "radio_shifts", {
            "action": "decline", "shift_id": inv2["structuredContent"]["shift"]["id"],
        })
        self.assertFalse(dec.get("isError"))
        self.assertEqual(dec["structuredContent"]["shift"]["status"], "declined")

        # 6. Rollover at 18:01 KST: previous shift completes, host-b gets SHIFT_START with baton handover!
        self.now = datetime(2026, 12, 13, 18, 1, tzinfo=tz).timestamp()
        await self.air.tick(self.now)
        prev_after = self.store.get_shift_by_id(slot0["shift_id"])
        assert prev_after is not None
        self.assertEqual(prev_after["status"], "completed")

        due_18 = self.store.due_signals(self.now + 1)
        b_starts = [s for s in due_18 if s["kind"] == SignalKind.SHIFT_START.value and s["binding"] == "mic-host-b"]
        self.assertEqual(len(b_starts), 1)
        handover = json.loads(b_starts[0]["payload_json"])["previous_show_handover"]
        self.assertIsNotNone(handover)
        self.assertEqual(handover["previous_host"], "host-a")
        self.assertIn("DJ Alpha", handover["closing_words"])
        self.assertEqual(handover["last_track"], "Sunset Band - Golden Hour")

        # 7. Operator can override / release an active shift cleanly (effective_host becomes None instead of snapping back)
        cur_18 = self.store.active_shift_for_host("host-b", self.now)
        assert cur_18 is not None
        op_rel = await self._operator("radio_shifts", {"action": "release", "shift_id": cur_18["id"]})
        self.assertFalse(op_rel.get("isError"))
        self.assertEqual(op_rel["structuredContent"]["result"]["shift"]["status"], "released")
        eff_host, _, _, _ = self.air.effective_host(self.config.station.channel("main"), self.now, tz)
        self.assertIsNone(eff_host)

        # Operator books host-a as emergency substitute -> public_on_air reflects DJ Alpha credit!
        op_sub = await self._operator("radio_shifts", {
            "action": "book", "channel": "main", "slot_index": 1, "host": "host-a",
        })
        self.assertFalse(op_sub.get("isError"))
        self.assertEqual(op_sub["structuredContent"]["result"]["shift"]["status"], "on_air")
        pub = self.air.public_on_air("main", now=self.now)
        self.assertEqual(pub["show"]["credit"], "DJ Alpha")

    async def test_panel_ask_timeout_unblocks_booth_and_notifies_host(self):
        # The invited guest can match the signal to the pending question.
        res = await self._keeper("host-a", "radio_speak", {
            "channel": "main",
            "text": "찰리 게스트, 오늘 밤 영화 한 편 추천해 주시죠!",
            "consent": True,
            "ask_guest": "guest-c",
            "question": "오늘 밤 영화 한 편 추천해 주시죠!",
        })
        self.assertFalse(res.get("isError"), msg=res)
        ask_id = res["structuredContent"]["panel_ask"]["ask_id"]
        ask_sigs = [s for s in self.store.due_signals(self.now + 1) if s["kind"] == SignalKind.PANEL_ASK.value]
        self.assertEqual(len(ask_sigs), 1)
        ask_payload = json.loads(ask_sigs[0]["payload_json"])
        self.assertEqual(ask_payload["tools"], ["radio_inbox", "radio_panel_reply"])
        self.assertEqual((ask_payload["guest"], ask_payload["ask_id"]), ("guest-c", ask_id))

        # Advance past voice segment (6s) while ask is still fresh (< 120s): open panel holds back idle BREAK_DUE
        self.now += 15.0
        await self.air.tick(self.now)
        self.assertEqual(self.store.count_open_panel_asks("main"), 1)
        idle_before = [
            s for s in self.store.due_signals(self.now + 1)
            if s["binding"] == "mic-host-a"
            and s["kind"] == SignalKind.BREAK_DUE.value
            and json.loads(s["payload_json"]).get("reason") == "idle"
        ]
        self.assertEqual(idle_before, [])

        # 2. Advance past panel_ask_timeout_seconds (default 120s): stale ask expires and unblocks host immediately!
        self.now += 110.0  # total 125s since ask creation
        await self.air.tick(self.now)
        self.assertEqual(self.store.count_open_panel_asks("main"), 0)
        expired_row = self.store.get_panel_ask(ask_id)
        assert expired_row is not None
        self.assertEqual(expired_row["state"], "expired")
        self.assertEqual(expired_row["decline_reason"], "timeout")

        # Guest's radio_inbox no longer lists the expired ask
        inbox = await self._keeper("guest-c", "radio_inbox", {})
        self.assertFalse(inbox.get("isError"))
        self.assertEqual(inbox["structuredContent"]["questions"], [])

        # Host receives BREAK_DUE with reason="panel_timeout" + panel_missed metadata + tool hints
        due_after = self.store.due_signals(self.now + 1)
        timeout_sigs = [
            s for s in due_after
            if s["kind"] == SignalKind.BREAK_DUE.value
            and json.loads(s["payload_json"]).get("reason") == "panel_timeout"
        ]
        self.assertEqual(len(timeout_sigs), 1)
        tp = json.loads(timeout_sigs[0]["payload_json"])
        self.assertEqual(tp["panel_missed"]["guest"], "guest-c")
        self.assertEqual(tp["panel_missed"]["ask_id"], ask_id)
        self.assertIn("radio_speak", tp["tools"])

        # Late panel reply on expired ask is cleanly refused
        late = await self._keeper("guest-c", "radio_panel_reply", {
            "ask_id": ask_id,
            "decision": "accept",
            "consent": True,
            "text": "늦었지만 답변합니다!",
        })
        self.assertTrue(late.get("isError"))

    async def test_auto_dj_multi_source_rotation_and_async_audio_context_unlock(self):
        # 1. Seed verified tracks across 4 different sources (YouTube, Local, Spotify, Apple Music)
        self.store.upsert_track(
            track_id="dQw4w9WgXcQ", source=TrackSource.YOUTUBE,
            artist="YT Artist", title="YT Song", seconds=180, added_by="seed",
        )
        local_song = self.media_dir / "demo.wav"
        local_song.write_bytes(b"RIFFsample")
        self.air.local.music_dir = self.media_dir
        self.store.upsert_track(
            track_id=f"local:{'a' * 64}", source=TrackSource.LOCAL,
            artist="Local Artist", title="Local Song", seconds=180, local_path=str(local_song), added_by="seed",
        )
        self.store.upsert_track(
            track_id="spotify:track:4cOdK2wGLETKBW3PvgPWqT", source=TrackSource.SPOTIFY,
            artist="Spotify Artist", title="Spotify Song", seconds=180, added_by="seed",
        )
        self.store.upsert_track(
            track_id="apple:1440857781", source=TrackSource.APPLE_MUSIC,
            artist="Apple Artist", title="Apple Song", seconds=180, added_by="seed",
        )

        # Idle past idle_spot_delay_seconds (12s) with no spots -> Auto-DJ spins 4 consecutive tracks
        # rotating cleanly across all 4 distinct sources with ZERO dead air!
        seen_sources: list[str] = []
        await self.air.tick(self.now)
        for _ in range(4):
            self.now += 15.0
            await self.air.tick(self.now)
            cur = self.store.current_segment("main")
            self.assertIsNotNone(cur, "Auto-DJ must keep air live instead of dead silence")
            self.assertEqual(cur["kind"], SegmentKind.TRACK.value)
            self.assertEqual(cur["speaker"], "station")
            self.assertIn("Auto-DJ", cur["speaker_name"])
            seen_sources.append(cur["track"]["source"])
            # Advance past track end to verify next source rotation
            pending = self.air._standby["main"].track_task
            if pending:
                await pending
            self.now += 185.0
            await self.air.tick(self.now)
        self.assertEqual(
            seen_sources,
            [TrackSource.YOUTUBE.value, TrackSource.LOCAL.value, TrackSource.SPOTIFY.value, TrackSource.APPLE_MUSIC.value],
        )

        # 2. Verify player.js playVoice awaits async AudioContext.resume() instead of dropping voice audio!
        node = shutil.which("node")
        if node:
            async_resume_script = r"""
const assert = require("assert");
const vm = require("vm");
let started = 0;
let resumeCalls = 0;
let unlock;
const permission = new Promise(resolve => { unlock = resolve; });
const offsets = [], rates = [];
const elements = {
  "vu-meter": { getContext: () => ({ clearRect() {}, fillRect() {}, fillStyle: "" }), width: 100, height: 12 },
  "hear": { hidden: true },
};
const sandbox = {
  console, URL, AbortController, Uint8Array,
  performance: { now: () => 1000 },
  fetch: async () => ({ ok: true, arrayBuffer: async () => new ArrayBuffer(16) }),
  document: { getElementById: (id) => elements[id] || null, head: { appendChild() {} } },
  window: {
    location: { origin: "https://radio.example.com" },
    setTimeout: (fn, ms) => setTimeout(fn, ms),
    clearTimeout: (id) => clearTimeout(id),
    requestAnimationFrame: () => 1,
    addEventListener: () => {},
    AudioContext: function () {
      this.state = "suspended";
      this.currentTime = 0;
      this.destination = {};
      this.resume = () => {
        resumeCalls += 1;
        return permission.then(() => { this.state = "running"; });
      };
      this.createGain = () => ({ gain: { value: 1, setValueAtTime() {} }, connect() {} });
      this.createAnalyser = () => ({ fftSize: 256, smoothingTimeConstant: 0.65, connect() {}, getByteTimeDomainData() {} });
      this.decodeAudioData = (_buf, ok) => ok({ duration: 20, sampleRate: 100, getChannelData: () => [1] });
      this.createBufferSource = () => ({
        buffer: null,
        connect() {},
        start(_when, offset) { started += 1; offsets.push(offset); },
        playbackRate: { setValueAtTime: (rate) => rates.push(rate) },
        stop() {},
        disconnect() {},
      });
    },
  },
};
sandbox.window.document = sandbox.document;
sandbox.window.fetch = sandbox.fetch;
sandbox.window.performance = sandbox.performance;
for (const script of process.argv.slice(1)) {
  vm.runInNewContext(require("fs").readFileSync(script, "utf8"), sandbox);
}
(async () => {
  const P = sandbox.window.RadioPlayer;
  assert.strictEqual(P.toggleTune(), true);
  P.sync({
    state: "live",
    channel: { id: "main" },
    playing: { id: "seg-voice-async", kind: "voice", elapsed: 1, audio_url: "/voice/abcdef1234567890.mp3" },
  });
  // Let the mocked fetch and decode finish while the context is suspended.
  await new Promise(setImmediate);
  assert.ok(resumeCalls >= 1, "expected AudioContext.resume() to be called");
  assert.strictEqual(started, 0, "voice started before the audio context resumed");
  unlock();
  await new Promise(setImmediate);
  assert.strictEqual(started, 1, "expected playVoice to await async resume and start voiceSource!");
  rates.length = 0;
  P.sync({
    state: "live", channel: { id: "main" },
    playing: { id: "station-music", kind: "spot", elapsed: 2.6, music_after: 2, audio_url: "/voice/station-original.mp3" },
  });
  await new Promise(setImmediate);
  assert.strictEqual(offsets[1], 2.6);
  assert.strictEqual(rates.length, 0);
  assert.strictEqual(elements["hear"].hidden, true);
})().catch((err) => { console.error(err); process.exit(1); });
"""
            proc = subprocess.run(
                [node, "-e", async_resume_script, *map(str, PLAYER_SCRIPTS)],
                capture_output=True, text=True, timeout=10, check=False,
            )
            self.assertEqual(proc.returncode, 0, msg=f"Async resume test failed:\n{proc.stdout}\n{proc.stderr}")

    async def test_youtube_keeps_provider_order_when_names_claim_official_status(self):
        search = TrackSearcher(self.store, yt_dlp="yt-dlp", allow_live_network=False)
        uploads = [
            {"id": "firstSong01", "title": "Singer - Same Song", "channel": "Singer", "duration": 301},
            {"id": "otherSong02", "title": "Singer - Same Song", "channel": "Official Music", "duration": 240},
        ]
        with patch("search.asyncio.create_subprocess_exec") as spawn, \
                patch.object(search, "_credits", return_value=[("Singer", "Same Song")] * 2):
            spawn.return_value.returncode = 0
            spawn.return_value.communicate.return_value = ("\n".join(map(json.dumps, uploads)).encode(), b"")
            hits = await search.search("Singer - Same Song", source="youtube", limit=2)
        self.assertEqual([t["id"] for t in hits], [row["id"] for row in uploads])

    async def test_search_subprocess_is_reaped_on_timeout_and_cancellation(self):
        search = TrackSearcher(self.store, yt_dlp="unused")
        spawn = asyncio.create_subprocess_exec
        children = []
        started = asyncio.Event()

        async def local_child(*args, **kwargs):
            proc = await spawn(sys.executable, "-c", "import time; time.sleep(60)", **kwargs)
            children.append(proc)
            started.set()
            return proc

        with patch.object(asyncio, "create_subprocess_exec", side_effect=local_child):
            try:
                with patch("search.YOUTUBE_QUERY_TIMEOUT", 0.05):
                    hits = await search._fetch_youtube_candidates("fixture", 1)
                self.assertIsNone(hits)
                self.assertIsNotNone(children[0].returncode)
                started.clear()
                pending = asyncio.create_task(search._fetch_youtube_candidates("fixture", 1))
                await asyncio.wait_for(started.wait(), timeout=2)
                pending.cancel()
                with self.assertRaises(asyncio.CancelledError):
                    await pending
                self.assertIsNotNone(children[1].returncode)
            finally:
                for proc in children:
                    if proc.returncode is None:
                        proc.kill()
                        await proc.wait()

    async def test_auto_dj_starts_the_local_monitor_with_the_selected_song(self):
        song = self.store.upsert_track(track_id="apple:1234000011", source=TrackSource.APPLE_MUSIC,
                                       artist="Daylight", title="Original Song", seconds=180)
        self.air._buffer("main").at_boundary = True
        action = await self.air._tick_channel(self.config.station.channel("main"), self.config.station, self.now)
        self.assertEqual((action[0], action[1]["track_id"]), ("play", song["id"]))

    def test_player_declared_video_voice_cache_catchup_and_tail_handover(self):
        node = shutil.which("node")
        if not node:
            self.skipTest("node not installed")
        script = r"""
const assert = require("assert");
const vm = require("vm");

function makeEl(id, tag = "div") {
  const el = {
    id, tagName: tag.toUpperCase(), hidden: true, _tc: "", src: "",
    get textContent() { return this._tc; },
    set textContent(v) { this._tc = String(v); if (this._tc === "") this.children = []; },
    volume: 1, muted: false, paused: true, readyState: 1, duration: 180, currentTime: 0,
    children: [], attrs: {}, listeners: {},
    appendChild(child) { this.children.push(child); return child; },
    removeAttribute(k) { delete this.attrs[k]; if (k === "src") this.src = ""; },
    setAttribute(k, v) { this.attrs[k] = v; },
    getAttribute(k) { return this.attrs[k]; },
    addEventListener(ev, fn) { this.listeners[ev] = fn; },
    removeEventListener(ev, fn) { delete this.listeners[ev]; },
    play() { this.paused = false; return Promise.resolve(); },
    pause() { this.paused = true; },
    load() {},
    getContext() { return { clearRect() {}, fillRect() {}, fillStyle: "" }; },
  };
  return el;
}

const els = {
  "vu-meter": makeEl("vu-meter", "canvas"),
  "vu-mode": makeEl("vu-mode"),
  "vu-db": makeEl("vu-db"),
  "yt-stage": makeEl("yt-stage"),
  "yt-player": makeEl("yt-player"),
  "spotify-stage": makeEl("spotify-stage"),
  "spotify-player": makeEl("spotify-player"),
  "embed-stage": makeEl("embed-stage"),
  "direct-audio": makeEl("direct-audio", "audio"),
  "vault-video": makeEl("vault-video", "video"),
  "hear": makeEl("hear", "button"),
};

let audioState = "suspended";
let resolveResume;
let resumePromise = new Promise((r) => { resolveResume = () => { audioState = "running"; r(); }; });
let fakeClock = 10.0;
const voiceFetches = [];
const startedVoices = [];
const ytLoads = [];
const ytPlayers = [];
const soloistPosts = [];

function makeSynthAudio(durationSec, onsetSec, endSpeechSec) {
  const sr = 1000;
  const arr = new Float32Array(Math.floor(durationSec * sr));
  const a = Math.floor(onsetSec * sr);
  const b = Math.floor(endSpeechSec * sr);
  for (let i = a; i < b && i < arr.length; i += 1) arr[i] = 0.25;
  return { duration: durationSec, sampleRate: sr, getChannelData: () => arr };
}

class FakeAudioContext {
  constructor() {
    this.destination = {};
  }
  get state() { return audioState; }
  get currentTime() { return fakeClock; }
  createGain() { return { gain: { value: 1, setValueAtTime() {} }, connect() {} }; }
  createAnalyser() { return { fftSize: 256, smoothingTimeConstant: 0.65, connect() {}, getByteTimeDomainData() {} }; }
  createMediaElementSource() { return { connect() {} }; }
  createBufferSource() {
    const rateEvents = [];
    const src = {
      buffer: null,
      playbackRate: { setValueAtTime(val, t) { rateEvents.push({ val, t }); } },
      connect() {},
      start(when, offset) { startedVoices.push({ when, offset, rateEvents, src }); },
      stop() { this.stopped = true; },
      disconnect() {},
      onended: null,
    };
    return src;
  }
  decodeAudioData(_buf, ok) { ok(makeSynthAudio(25, 1.0, 24.0)); }
  resume() { return resumePromise; }
}

class FakeYTPlayer {
  constructor(_target, opts) {
    this.opts = opts;
    ytPlayers.push(this);
    queueMicrotask(() => opts.events.onReady());
  }
  loadVideoById(arg) { ytLoads.push(arg); }
  setVolume() {}
  mute() {}
  unMute() {}
  isMuted() { return false; }
  playVideo() { this.playCalls = (this.playCalls || 0) + 1; }
  stopVideo() {}
  destroy() {}
}

const sandbox = {
  console,
  performance: { now: () => fakeClock * 1000 },
  URL,
  AbortController,
  Uint8Array,
  Float32Array,
  Math,
  Number,
  Promise,
  Error,
  fetch: async (url, opts) => {
    if (url.startsWith("/voice/")) {
      voiceFetches.push(url);
      return { ok: true, status: 200, arrayBuffer: async () => new ArrayBuffer(16) };
    }
    if (url === "/spotify/sync") {
      soloistPosts.push(opts && opts.body);
    }
    return { ok: true, status: 200, json: async () => ({ ok: true }) };
  },
  document: {
    title: "Radio 24",
    getElementById: (id) => els[id] || null,
    createElement: (tag) => makeEl("", tag),
    head: { appendChild() {} },
  },
  window: null,
  AudioContext: FakeAudioContext,
  YT: { Player: FakeYTPlayer, PlayerState: { PLAYING: 1, ENDED: 0 } },
  setTimeout,
  clearTimeout,
  requestAnimationFrame: () => 0,
  addEventListener() {},
  location: { origin: "https://radio.example.com" },
};
sandbox.window = sandbox;
for (const script of process.argv.slice(1)) {
  vm.runInNewContext(require("fs").readFileSync(script, "utf8"), sandbox);
}

(async () => {
  const P = sandbox.window.RadioPlayer;
  P.setCapabilities({ stage: false, apple_music: false, spotify_soloist: false, local_channel: null });
  P.toggleTune();

  // 1. Fresh Tune In ("다시 들으면") 4.5s into a 25s voice ment while AudioContext is suspended:
  //    must fetch ONCE, cache decoded AudioBuffer, and on resume start at speech onset (~0.92s)
  //    instead of chopping off the first sentence!
  P.sync({
    state: "live",
    channel: { id: "main" },
    playing: { id: "seg-v1", kind: "voice", duration: 25, remaining: 20.5, elapsed: 4.5,
               audio_url: "/voice/voice_retune01.mp3" },
    up_next: [{ id: "seg-am-1", kind: "track" }],
  }, 0);
  await new Promise((r) => setTimeout(r, 25));
  assert.strictEqual(voiceFetches.length, 1, "initial suspended fetch should happen once");
  assert.strictEqual(startedVoices.length, 0);
  resolveResume();
  await new Promise((r) => setTimeout(r, 25));
  assert.strictEqual(voiceFetches.length, 1, "resumed playback MUST reuse cached decoded AudioBuffer (no double fetch)");
  assert.strictEqual(startedVoices.length, 1);
  assert.ok(startedVoices[0].offset >= 0.90 && startedVoices[0].offset <= 0.95,
    `fresh Tune In at 4.5s must catch up from speech onset ~0.92s, got ${startedVoices[0].offset}`);

  // 2. Tail-safe handover: advance fakeClock so ~2.0s of DJ speech remains, then /on-air flips to an Apple Music track
  //    with a declared video -> shouldDefer() reports true so UI stays on DJ card, voice is NOT cut off,
  //    and onended flushes BOTH UI callback (onPendingFlushed) and YouTube fallback playback in lockstep!
  const flushedUi = [];
  P.setOnPendingFlushed((onAirPayload, extraDrift) => { flushedUi.push({ id: onAirPayload.playing.id, extraDrift }); });
  const v1 = startedVoices[0];
  fakeClock = 30.8; // ~2.0s before speechEnd (~32.8s at ~1.06x catchup)
  const ytLoadsBefore = ytLoads.length;
  const amPayload = {
    state: "live",
    channel: { id: "main" },
    playing: {
      id: "seg-am-1", kind: "track", duration: 180, elapsed: 0.2, remaining: 179.8,
      track: { source: "apple_music", apple_song: "1820264341", alternatives: [{ source: "youtube", video: "dQw4w9WgXcQ" }] },
    },
  };
  assert.strictEqual(P.shouldDefer(amPayload), true, "shouldDefer must report true while DJ tail finishes");
  P.sync(amPayload, 0);
  P.sync(amPayload, 0, { force: true }); // A recovered poll must not truncate the pending outro.
  await new Promise((r) => setTimeout(r, 20));
  assert.strictEqual(v1.src.stopped, undefined, "voice must NOT be interrupted while finishing last 2s");
  assert.strictEqual(ytLoads.length, ytLoadsBefore, "next track must wait for DJ tail to finish");
  assert.strictEqual(flushedUi.length, 0, "UI flush callback must wait until voice ends");

  // Natural end of voice immediately flushes pending Apple Music track -> UI + YouTube fallback switch together!
  fakeClock = 32.8;
  v1.src.onended();
  await new Promise((r) => setTimeout(r, 25));
  assert.strictEqual(flushedUi.length, 1, "onPendingFlushed must fire once when DJ voice ends");
  assert.strictEqual(flushedUi[0].id, "seg-am-1");
  assert.ok(flushedUi[0].extraDrift >= 1.9 && flushedUi[0].extraDrift <= 2.1);
  assert.strictEqual(ytLoads.length, ytLoadsBefore + 1, "Apple Music track with a declared video must play via YT.Player");
  assert.strictEqual(ytLoads[ytLoads.length - 1].videoId, "dQw4w9WgXcQ");
  assert.ok(ytPlayers[0].playCalls >= 1, "playYouTube must call playVideo()");
  assert.strictEqual(els["embed-stage"].hidden, true, "blocked Apple embed iframe must stay hidden when fallback plays");

  // 3. If fallback YouTube video is unembeddable (error 150), falls back ONCE to Apple embed and never loops on re-poll
  const loadsBeforeErr = ytLoads.length;
  ytPlayers[0].opts.events.onError({ data: 150 });
  await new Promise((r) => setTimeout(r, 20));
  assert.strictEqual(els["embed-stage"].hidden, false, "unembeddable fallback must fall back to Apple embed");
  P.sync({
    state: "live",
    channel: { id: "main" },
    playing: {
      id: "seg-am-1", kind: "track", elapsed: 5.0,
      track: { source: "apple_music", apple_song: "1820264341", alternatives: [{ source: "youtube", video: "dQw4w9WgXcQ" }] },
    },
  }, 0);
  await new Promise((r) => setTimeout(r, 20));
  assert.strictEqual(ytLoads.length, loadsBeforeErr, "failed fallback video must not retry in an infinite loop");

  // 4. Spotify track with a declared video plays via YT.Player on public web,
  //    but STILL uses Spotify Soloist 2.0 on local host channel!
  P.sync({
    state: "live",
    channel: { id: "main" },
    playing: {
      id: "seg-sp-pub", kind: "track", elapsed: 10,
      track: { source: "spotify", spotify_id: "4cOdK2wGLETKBW3PvgPWqT", spotify_uri: "spotify:track:4cOdK2wGLETKBW3PvgPWqT", alternatives: [{ source: "youtube", video: "AbCdEfGhIjK" }] },
    },
  }, 0);
  await new Promise((r) => setTimeout(r, 20));
  assert.strictEqual(ytLoads[ytLoads.length - 1].videoId, "AbCdEfGhIjK");

  P.setCapabilities({ stage: false, apple_music: false, spotify_soloist: true, local_channel: "main" });
  P.sync({
    state: "live",
    channel: { id: "main" },
    playing: {
      id: "seg-sp-local", kind: "track", elapsed: 12,
      track: { source: "spotify", spotify_id: "4cOdK2wGLETKBW3PvgPWqT", spotify_uri: "spotify:track:4cOdK2wGLETKBW3PvgPWqT", alternatives: [{ source: "youtube", video: "AbCdEfGhIjK" }] },
    },
  }, 0);
  await new Promise((r) => setTimeout(r, 20));
  assert.strictEqual(soloistPosts.length, 1, "local host channel must keep using Spotify Soloist 2.0");

  const apple = (id, remaining = 180) => ({
    state: "live", channel: { id: "main" },
    playing: { id, kind: "track", duration: 180, elapsed: 180 - remaining, remaining,
               track: { source: "apple_music", apple_song: id, alternatives: [{ source: "youtube", video: id.repeat(11) }] } },
  });
  const currentEvents = () => ytPlayers.at(-1).opts.events;
  const settle = () => new Promise(resolve => setImmediate(resolve));
  P.sync(apple("1"));
  await settle();
  currentEvents().onError({ data: 5 });
  P.sync(apple("1"));
  await settle();
  const previous = currentEvents();
  previous.onStateChange({ data: 1 });
  P.sync(apple("2"));
  await settle();
  assert.notEqual(currentEvents(), previous, "each song owns its iframe");
  previous.onError({ data: 150 });
  currentEvents().onError({ data: 150, target: { getVideoData: () => ({ video_id: "1".repeat(11) }) } });
  assert.equal(els["embed-stage"].hidden, true, "ignore an error for the previous video");
  currentEvents().onError({ data: 5 });
  const beforeRetry = ytLoads.length;
  P.sync(apple("2"));
  await settle();
  assert.equal(ytLoads.length, beforeRetry + 1, "B has its own retry after A");
  assert.equal(ytLoads.at(-1).videoId, "2".repeat(11));
  assert.equal(els["embed-stage"].hidden, true);

  P.sync(apple("3", 0.1));
  await settle();
  fakeClock += 0.2;
  currentEvents().onError({ data: 150 });
  await settle();
  assert.equal(els["embed-stage"].hidden, true, "an expired song cannot start an autoplay embed");

  const beforeExpired = ytLoads.length;
  P.sync(apple("4", 0.1), 2.5, { force: true });
  await settle();
  assert.equal(ytLoads.length, beforeExpired, "do not start the track after its slot ends");
  P.stop();
})().then(() => console.log("FALLBACK_AND_VOICE_OK")).catch((err) => { console.error(err); process.exit(1); });
"""
        proc = subprocess.run(
            [node, "-e", script, *map(str, PLAYER_SCRIPTS)],
            capture_output=True, text=True, timeout=15, check=False,
        )
        self.assertEqual(proc.returncode, 0, msg=f"Fallback/voice player test failed:\n{proc.stdout}\n{proc.stderr}")
        self.assertIn("FALLBACK_AND_VOICE_OK", proc.stdout)


@unittest.skipIf(TestClient is None, "aiohttp not installed")
class BroadcastStationHttpTests(unittest.IsolatedAsyncioTestCase):
    async def asyncSetUp(self):
        self._tmp = tempfile.TemporaryDirectory()
        self.root = Path(self._tmp.name)
        self.data_dir = self.root / "data"
        self.data_dir.mkdir(mode=0o700)
        cfg = self.data_dir / "station.toml"
        cfg.write_text(SAMPLE_STATION_TOML, encoding="utf-8")
        os.chmod(cfg, 0o600)

        self.now = datetime(2026, 12, 13, 17, 0, tzinfo=ZoneInfo("Asia/Seoul")).timestamp()
        self.store = RadioStore(self.root / "state")
        self.config = LiveConfig(self.data_dir, dynamic_provider=self.store.list_dynamic_channels)
        self.search = TrackSearcher(self.store, allow_youtube=False)
        self.air = AirEngine(
            self.store,
            self.config,
            FakeVoice(self.store.audio_dir),
            wired_outputs={"air", "cue", "requests"},
            clock=lambda: self.now,
        )
        self.hub = BroadcastHub(self.root / "state", clock=lambda: self.now)
        self.store.register_close(self.hub.close)

        self.apple_jwt_file = self.data_dir / "apple.jwt"
        self.apple_jwt_file.write_text("eyJhbGciOiJFUzI1NiJ9.eyJpc3MiOiJBRE9OIn0.c2lnbmF0dXJlOTk5OQ", encoding="utf-8")
        os.chmod(self.apple_jwt_file, 0o600)

        self.spotify = FakeSpotify(self.root / "soloist")

        # Public origin server (local_only=False -> Spotify MUST be 404!)
        self.public_origin = "https://radio.example.org"
        self.public_app = radio_web.build_app(
            self.store, self.config, self.search, self.air,
            allowed_origin=self.public_origin,
            local_only=False,
            hub=self.hub,
            apple_token_file=self.apple_jwt_file,
            spotify=self.spotify,
        )
        self.pub_client = TestClient(TestServer(self.public_app))
        await self.pub_client.start_server()

        # Local loopback server (local_only=True -> Spotify allowed with matching Origin)
        self.local_server = TestServer(radio_web.build_app(
            self.store, self.config, self.search, self.air,
            allowed_origin="http://127.0.0.1",
            local_only=True,
            hub=self.hub,
            spotify=self.spotify,
        ))
        self.loc_client = TestClient(self.local_server)
        await self.loc_client.start_server()
        # Rebuild local app with exact bound port for Origin + Host verification
        await self.loc_client.close()
        self.local_origin = "http://127.0.0.1:18999"
        self.local_app = radio_web.build_app(
            self.store, self.config, self.search, self.air,
            allowed_origin=self.local_origin,
            local_only=True,
            hub=self.hub,
            spotify=self.spotify,
        )
        self.loc_client = TestClient(TestServer(self.local_app))
        await self.loc_client.start_server()

    async def asyncTearDown(self):
        await self.pub_client.close()
        await self.loc_client.close()
        self.store.close()
        self._tmp.cleanup()

    async def test_media_range_svg_sandbox_csp_and_stage_projection(self):
        svg_asset = await self.hub.vault.generate_async("host-a", {
            "kind": "image", "title": "Stage Banner", "prompt": "Neon amber", "channel": "main",
        })
        aid = svg_asset["asset_id"]
        hdrs = {"Host": "radio.example.org"}

        # Uncued draft vault asset is NOT exposed on /media/{id} until cued on air
        self.assertEqual((await self.pub_client.get(f"/media/{aid}", headers=hdrs)).status, 404)

        self.hub.stage.cue("host-a", {
            "channel": "main",
            "mode": "image_audio",
            "title": "Stage Banner",
            "visual_asset": aid,
            "chyron": {"badge": "LIVE", "headline": "Stage Banner"},
            "speakers": ["DJ Alpha"],
            "duration": 120,
        }, vault=self.hub.vault)

        # Standalone stage cue promotes /on-air state to "live" and exposes visual metadata
        r_air = await self.pub_client.get("/on-air?ch=main", headers=hdrs)
        self.assertEqual(r_air.status, 200)
        d_air = await r_air.json()
        self.assertEqual(d_air["state"], "live")
        self.assertEqual(d_air["stage"]["visual_url"], f"/media/{aid}")
        self.assertEqual(d_air["stage"]["visual_kind"], "image")

        # /station also reflects live state for standalone stage cues
        r_sta = await self.pub_client.get("/station?ch=main", headers=hdrs)
        d_sta = await r_sta.json()
        main_ch = next(c for c in d_sta["channels"] if c["id"] == "main")
        self.assertEqual(main_ch["state"], "live")
        self.assertEqual(main_ch["playing_title"], "Stage Banner")

        r_st = await self.pub_client.get("/stage?ch=main", headers=hdrs)
        self.assertEqual(r_st.status, 200)
        self.assertEqual((await r_st.json())["stage"]["title"], "Stage Banner")

        # /media/{id} serves SVG with sandbox CSP + supports RFC 7233 Range
        r_svg = await self.pub_client.get(f"/media/{aid}", headers=hdrs)
        self.assertEqual(r_svg.status, 200)
        self.assertEqual(r_svg.content_type, "image/svg+xml")
        self.assertIn("sandbox;", r_svg.headers.get("Content-Security-Policy", ""))
        full_body = await r_svg.read()

        r_part = await self.pub_client.get(f"/media/{aid}", headers={**hdrs, "Range": "bytes=0-15"})
        self.assertEqual(r_part.status, 206)
        self.assertEqual(await r_part.read(), full_body[:16])

        r_416 = await self.pub_client.get(f"/media/{aid}", headers={**hdrs, "Range": "bytes=999999-1000000"})
        self.assertEqual(r_416.status, 416)

        # OFF AIR hides both /media/{id} and stage cue
        self.store.set_mode(PlaybackMode.OFF)
        self.assertEqual((await self.pub_client.get(f"/media/{aid}", headers=hdrs)).status, 404)
        self.assertIsNone((await (await self.pub_client.get("/on-air?ch=main", headers=hdrs)).json())["stage"])

    async def test_wrapper_acknowledgement_is_required_on_loopback(self):
        hdrs = {"Host": "127.0.0.1:18999", "Origin": self.local_origin}
        play = {"uri": "spotify:track:" + "a" * 22, "key": "seg:1"}
        cli = self.spotify.soloist.cli

        def reply(ok):
            data = json.dumps({"ok": ok, "detail": "private field"})
            cli.write_text(f"#!/bin/sh\necho '{data}'\n", encoding="utf-8")

        # Route these two requests through the actual controller.
        with patch.object(self.spotify, "sync", SpotifySync.sync.__get__(self.spotify)), \
                patch.object(self.spotify, "stop", SpotifySync.stop.__get__(self.spotify)):
            for action, body, flag in [("sync", play, "synced"), ("stop", {}, "stopped")]:
                reply(False)
                refused = await self.loc_client.post("/spotify/" + action, headers=hdrs, json=body)
                self.assertEqual(refused.status, 400)
                self.assertNotIn("private field", await refused.text())
                reply(True)
                accepted = await self.loc_client.post("/spotify/" + action, headers=hdrs, json=body)
                self.assertEqual(accepted.status, 200)
                result = await accepted.json()
                self.assertTrue(result[flag])
                self.assertFalse(result.get("unchanged", False))
                self.assertNotIn("private field", repr(result))

    async def test_soloist_exit_is_scoped_to_the_local_listener_and_the_native_attempt(self):
        uri = "spotify:track:4cOdK2wGLETKBW3PvgPWqT"
        public = {"Host": "radio.example.org"}
        local = {"Host": "127.0.0.1:18999"}

        async def poll(client, headers, channel="main"):
            response = await client.get("/on-air?ch=" + channel, headers=headers)
            self.assertEqual(response.status, 200)
            return await response.json()

        native = Mock(pid=314)
        native.poll.return_value = None
        driver = self.spotify.soloist
        with patch.object(driver, "mode", "native"), patch.object(driver, "start_native_track", return_value=native):
            result = SpotifySync.sync(self.spotify, "seg:1", uri)
            attempt = result["attempt_id"]
            self.assertTrue(attempt)
            self.assertEqual(SpotifySync.sync(self.spotify, "seg:1", uri)["attempt_id"], attempt)
            self.assertNotIn("soloist_ended", await poll(self.loc_client, local))
            native.poll.return_value = 7
            self.assertNotIn("soloist_ended", await poll(self.pub_client, public))
            self.assertNotIn("soloist_ended", await poll(self.loc_client, local, "cinema"))
            self.assertEqual((await poll(self.loc_client, local))["soloist_ended"], attempt)
            with self.spotify._lock:
                self.assertIsNone(self.spotify.ended_native_attempt())
            native.poll.return_value = None
            retry = SpotifySync.sync(self.spotify, "seg:1", uri, force=True)
            self.assertNotEqual(retry["attempt_id"], attempt)
            self.assertNotIn("soloist_ended", await poll(self.loc_client, local))
            native.poll.return_value = 0
            self.assertEqual((await poll(self.loc_client, local))["soloist_ended"], retry["attempt_id"])
            SpotifySync.stop(self.spotify)
            self.assertNotIn("soloist_ended", await poll(self.loc_client, local))

    async def test_soloist_failed_restart_preserves_the_last_confirmed_exit(self):
        from inputs import Refusal
        driver = self.spotify.soloist
        native = Mock(pid=314)
        native.poll.return_value = None
        uri = "spotify:track:4cOdK2wGLETKBW3PvgPWqT"
        failure = Refusal("spotify_failed", "start failed")
        with patch.object(driver, "mode", "native"), patch.object(driver, "start_native_track",
                side_effect=[native, failure]):
            attempt = SpotifySync.sync(self.spotify, "seg:1", uri)["attempt_id"]
            with self.assertRaises(Refusal):
                SpotifySync.sync(self.spotify, "seg:1", uri, force=True)
            self.assertIsNone(self.spotify.ended_native_attempt())
            native.poll.return_value = -15
            self.assertEqual(self.spotify.ended_native_attempt(), attempt)
            SpotifySync.stop(self.spotify)
            self.assertIsNone(self.spotify.ended_native_attempt())

    async def test_apple_token_and_loopback_only_spotify_security(self):
        pub_hdrs = {"Host": "radio.example.org"}
        # /station advertises apple_music=True and spotify_soloist=False on public origin
        st_pub = await (await self.pub_client.get("/station", headers=pub_hdrs)).json()
        self.assertTrue(st_pub["capabilities"]["apple_music"])
        self.assertFalse(st_pub["capabilities"]["spotify_soloist"])

        # /apple-token succeeds when 0600 and widens CSP with MusicKit CDN
        r_tok = await self.pub_client.get("/apple-token", headers=pub_hdrs)
        self.assertEqual(r_tok.status, 200)
        self.assertIn("https://js-cdn.music.apple.com", r_tok.headers.get("Content-Security-Policy", ""))
        self.assertTrue((await r_tok.json())["token"].startswith("eyJ"))

        # Loose permissions on JWT file fail closed with 404
        os.chmod(self.apple_jwt_file, 0o644)
        self.assertEqual((await self.pub_client.get("/apple-token", headers=pub_hdrs)).status, 404)
        os.chmod(self.apple_jwt_file, 0o600)

        # Public origin NEVER exposes /spotify/sync or /spotify/stop (always 404!)
        r_sp_pub = await self.pub_client.post(
            "/spotify/sync",
            headers={**pub_hdrs, "Origin": self.public_origin, "Content-Type": "application/json"},
            data=json.dumps({"uri": "spotify:track:4cOdK2wGLETKBW3PvgPWqT"}),
        )
        self.assertEqual(r_sp_pub.status, 404)

        # Local loopback server allows /spotify/sync & /spotify/stop with valid Origin
        loc_hdrs = {"Host": "127.0.0.1:18999", "Origin": self.local_origin, "Content-Type": "application/json"}
        st_loc = await (await self.loc_client.get("/station", headers={"Host": "127.0.0.1:18999"})).json()
        self.assertTrue(st_loc["capabilities"]["spotify_soloist"])
        self.assertEqual(st_loc["capabilities"]["local_channel"], "main")

        r_sp_loc = await self.loc_client.post(
            "/spotify/sync",
            headers=loc_hdrs,
            data=json.dumps({"uri": "spotify:track:4cOdK2wGLETKBW3PvgPWqT", "key": "seg:1"}),
        )
        self.assertEqual(r_sp_loc.status, 200)
        self.assertEqual(self.spotify.synced, [("seg:1", "spotify:track:4cOdK2wGLETKBW3PvgPWqT")])

        # P1-3: Cross-channel /spotify/stop does not kill LocalPlayback's active local_channel
        self.air.local._bump_gen("main")
        r_sp_other = await self.loc_client.post(
            "/spotify/stop", headers=loc_hdrs, data=json.dumps({"channel": "cinema"})
        )
        self.assertEqual(r_sp_other.status, 200)
        self.assertEqual((await r_sp_other.json()).get("reason"), "different_channel")
        self.assertEqual(self.spotify.stopped, 0)

        r_sp_stop = await self.loc_client.post("/spotify/stop", headers=loc_hdrs, data="{}")
        self.assertEqual(r_sp_stop.status, 200)
        self.assertEqual(self.spotify.stopped, 1)

        # OFF AIR disables /apple-token (404) and /spotify/sync (400) even with explicit URI
        self.store.set_mode(PlaybackMode.OFF)
        self.assertEqual((await self.pub_client.get("/apple-token", headers=pub_hdrs)).status, 404)
        r_sp_off = await self.loc_client.post(
            "/spotify/sync",
            headers=loc_hdrs,
            data=json.dumps({"uri": "spotify:track:4cOdK2wGLETKBW3PvgPWqT"}),
        )
        self.assertEqual(r_sp_off.status, 400)

    async def test_media_chunked_range_streaming_truncation_abort_and_apple_token_hardening(self):
        hdrs = {"Host": "radio.example.org"}
        # 1. Large (> 256 KiB) asset streams BOTH 200 and 206 Range: bytes=0- in bounded <= 256 KiB slices
        big_bytes = TINY_PNG + (b"\x00" * (600 * 1024))
        big_file = self.root / "big.png"
        big_file.write_bytes(big_bytes)
        os.chmod(big_file, 0o600)
        big_asset = await self.hub.vault.register_existing_async("operator", {
            "title": "Big Frame", "file_path": str(big_file), "channel": "main",
        }, allow_any_path=True)
        aid = big_asset["asset_id"]
        self.hub.stage.cue("host-a", {
            "channel": "main", "mode": "image_audio", "title": "Big Cue",
            "visual_asset": aid, "duration": 120,
        }, vault=self.hub.vault)

        seen_spans: list[int] = []
        orig_slice = self.hub.vault.verify_and_read_slice

        def spy_slice(filename, expected_bytes, expected_hash, start, end):
            seen_spans.append(end - start + 1)
            return orig_slice(filename, expected_bytes, expected_hash, start, end)

        with patch.object(self.hub.vault, "verify_and_read_slice", side_effect=spy_slice):
            r_rng = await self.pub_client.get(f"/media/{aid}", headers={**hdrs, "Range": "bytes=0-"})
            self.assertEqual(r_rng.status, 206)
            self.assertEqual(r_rng.headers.get("Content-Range"), f"bytes 0-{len(big_bytes) - 1}/{len(big_bytes)}")
            body_rng = await r_rng.read()
            self.assertEqual(body_rng, big_bytes)
        self.assertGreaterEqual(len(seen_spans), 3)
        self.assertTrue(all(s <= radio_web.MEDIA_CHUNK_BYTES for s in seen_spans))

        # 2. Mid-stream verification failure aborts transport instead of sending clean truncated EOF
        call_n = 0

        def fail_second_chunk(filename, expected_bytes, expected_hash, start, end):
            nonlocal call_n
            call_n += 1
            if call_n == 2:
                return None
            return orig_slice(filename, expected_bytes, expected_hash, start, end)

        with patch.object(self.hub.vault, "verify_and_read_slice", side_effect=fail_second_chunk):
            r_trunc = await self.pub_client.get(f"/media/{aid}", headers=hdrs)
            with self.assertRaises(ClientPayloadError):
                await r_trunc.read()

        # 3. Invalid/loose apple_token_file at boot suppresses CSP_WITH_APPLE AND capabilities.apple_music
        bad_jwt = self.data_dir / "bad-apple.jwt"
        bad_jwt.write_text("not-a-jwt", encoding="utf-8")
        os.chmod(bad_jwt, 0o600)
        bad_app = radio_web.build_app(
            self.store, self.config, self.search, self.air,
            allowed_origin=self.public_origin,
            local_only=False,
            hub=self.hub,
            apple_token_file=bad_jwt,
        )
        bad_client = TestClient(TestServer(bad_app))
        await bad_client.start_server()
        try:
            r_st = await bad_client.get("/station", headers=hdrs)
            self.assertNotIn("js-cdn.music.apple.com", r_st.headers.get("Content-Security-Policy", ""))
            self.assertFalse((await r_st.json())["capabilities"]["apple_music"])
            self.assertEqual((await bad_client.get("/apple-token", headers=hdrs)).status, 404)
        finally:
            await bad_client.close()

        # 4. Runtime permission loosening flips /station capabilities.apple_music to False
        os.chmod(self.apple_jwt_file, 0o644)
        try:
            st_loose = await (await self.pub_client.get("/station", headers=hdrs)).json()
            self.assertFalse(st_loose["capabilities"]["apple_music"])
        finally:
            os.chmod(self.apple_jwt_file, 0o600)

        # 5. /apple-token enforces per-IP rate limiting (429 after 30 reqs/min)
        got_429 = False
        for _ in range(35):
            r_t = await self.pub_client.get("/apple-token", headers=hdrs)
            if r_t.status == 429:
                got_429 = True
                break
        self.assertTrue(got_429, "/apple-token must enforce rate limiting")

    async def test_local_track_and_vault_track_http_streaming_and_gating(self):
        hdrs = {"Host": "radio.example.org"}
        music_dir = self.root / "music"
        music_dir.mkdir(mode=0o700)
        mp3_bytes = b"ID3LOCAL_MUSIC_STREAM_PAYLOAD_" * 16
        local_file = music_dir / "Artist - Local Song.mp3"
        local_file.write_bytes(mp3_bytes)
        os.chmod(local_file, 0o600)
        self.search.music_dir = music_dir.resolve()
        outside = self.root / "private"
        outside.mkdir(mode=0o700)
        private = outside / "Private.mp3"
        private.write_bytes(b"private")
        (music_dir / "Alias.mp3").symlink_to(private)
        (music_dir / "Linked folder").symlink_to(outside, target_is_directory=True)
        (music_dir / "Missing.mp3").symlink_to(outside / "missing")
        probe = self.root / "ffprobe"
        measured = self.root / "ffprobe.files"

        async def scan(seconds: int | None, *files: Path) -> None:
            measured.write_text("", encoding="utf-8")
            probe.write_text(
                "#!/bin/sh\nfor file; do :; done\n"
                "printf '%s\\n' \"$file\" >> \"$0.files\"\n"
                + ("exit 1\n" if seconds is None else f"echo {seconds}\n"),
                encoding="utf-8",
            )
            probe.chmod(0o700)
            counts = await import_library(
                "masc-addon-worker", self.store.state_dir, seed_file=None, music_dir=music_dir, ffprobe=str(probe),
            )
            self.assertCountEqual(measured.read_text(encoding="utf-8").splitlines(), [str(f.resolve()) for f in files])
            self.assertEqual(counts, {"seeded_tracks": 0, "local_tracks": 0 if seconds is None else len(files),
                                     "skipped": len(files) if seconds is None else 0})

        await scan(120, local_file)
        loc_track, = self.store.list_tracks(source=TrackSource.LOCAL)
        self.assertEqual((loc_track["local_path"], loc_track["seconds"]), (str(local_file.resolve()), 120))

        # Not playing yet -> /track/{id} MUST return 404!
        self.assertEqual((await self.pub_client.get(f"/track/{loc_track['id']}", headers=hdrs)).status, 404)

        # Start playing on main -> /track/{id} serves 200 + RFC 7233 206 Range!
        seg = self.store.enqueue_segment(
            channel="main", kind=SegmentKind.TRACK, duration=120.0, speaker="host-a",
            speaker_name="DJ Alpha", title="Artist - Local Song", track_id=loc_track["id"], now=self.now,
        )
        self.store.start_segment(seg["id"], self.now)

        r_full = await self.pub_client.get(f"/track/{loc_track['id']}", headers=hdrs)
        self.assertEqual(r_full.status, 200)
        self.assertEqual(r_full.content_type, "audio/mpeg")
        self.assertEqual(await r_full.read(), mp3_bytes)

        r_range = await self.pub_client.get(f"/track/{loc_track['id']}", headers={**hdrs, "Range": "bytes=0-19"})
        self.assertEqual(r_range.status, 206)
        self.assertEqual(await r_range.read(), mp3_bytes[:20])

        # Vault audio track playing on cinema -> /media/{asset_id} serves even without a stage cue!
        v_asset = await self.hub.vault.register_existing_async("operator", {
            "title": "Vault Track", "file_path": str(local_file), "duration": 30,
        }, allow_any_path=True)
        v_track = self.store.upsert_track(
            track_id=f"vault:{v_asset['asset_id']}", source=TrackSource.VAULT,
            artist="Station", title="Vault Track", seconds=30,
        )
        self.assertEqual((await self.pub_client.get(f"/media/{v_asset['asset_id']}", headers=hdrs)).status, 404)
        v_seg = self.store.enqueue_segment(
            channel="cinema", kind=SegmentKind.TRACK, duration=30.0, speaker="host-b",
            speaker_name="DJ Beta", title="Vault Track", track_id=v_track["id"], now=self.now,
        )
        self.store.start_segment(v_seg["id"], self.now)
        r_vault = await self.pub_client.get(f"/media/{v_asset['asset_id']}", headers=hdrs)
        self.assertEqual(r_vault.status, 200)
        self.assertEqual(await r_vault.read(), mp3_bytes)

        # P0-2: Large (> 256 KiB) Range: bytes=0- streams cleanly via 206 StreamResponse without OOM
        big_bytes = b"A" * (300 * 1024)
        big_file = music_dir / "Artist - Big Track.mp3"
        big_file.write_bytes(big_bytes)
        os.chmod(big_file, 0o600)
        # A failed probe cannot admit the new recording or displace the one on air.
        await scan(None, local_file, big_file)
        self.assertEqual(self.store.list_tracks(source=TrackSource.LOCAL), [loc_track])
        await scan(200, local_file, big_file)
        self.assertEqual(self.store.get_track(loc_track["id"]), loc_track)
        self.assertEqual(self.store.current_segment("main")["id"], seg["id"])
        self.assertEqual(self.store.current_segment("cinema")["id"], v_seg["id"])
        big_track = next(t for t in self.store.list_tracks(source=TrackSource.LOCAL) if t["title"] == "Big Track")
        self.assertEqual(big_track["seconds"], 200)
        self.store.finish_segment(seg["id"], SegmentStatus.FINISHED, self.now)
        big_seg = self.store.enqueue_segment(
            channel="main", kind=SegmentKind.TRACK, duration=200.0, speaker="host-a",
            speaker_name="DJ Alpha", title="Big Track", track_id=big_track["id"], now=self.now,
        )
        self.store.start_segment(big_seg["id"], self.now)
        r_big = await self.pub_client.get(f"/track/{big_track['id']}", headers={**hdrs, "Range": "bytes=0-"})
        self.assertEqual(r_big.status, 206)
        self.assertEqual(r_big.headers.get("Content-Range"), f"bytes 0-{len(big_bytes) - 1}/{len(big_bytes)}")
        self.assertEqual(await r_big.read(), big_bytes)

        # P1-5: POST /request accepts >160-char Apple Music URL with ?i=<song_id> and direct YouTube URL
        long_slug = "a-" * 90
        long_apple_url = f"https://music.apple.com/kr/album/{long_slug}/1559667891?i=1559667895"
        self.assertGreater(len(long_apple_url), 160)
        r_req_ap = await self.pub_client.post(
            "/request",
            headers={**hdrs, "Origin": self.public_origin, "Content-Type": "application/json"},
            data=json.dumps({"channel": "main", "listener": "Min", "query": long_apple_url}),
        )
        self.assertEqual(r_req_ap.status, 201)
        self.assertEqual((await r_req_ap.json())["query"], "https://music.apple.com/us/song/1559667895")

        r_req_yt = await self.pub_client.post(
            "/request",
            headers={**hdrs, "Origin": self.public_origin, "Content-Type": "application/json"},
            data=json.dumps({"channel": "main", "listener": "Min", "query": "https://youtu.be/dQw4w9WgXcQ?si=abcdef123456"}),
        )
        self.assertEqual(r_req_yt.status, 201)
        self.assertEqual((await r_req_yt.json())["query"], "dQw4w9WgXcQ")

        # OFF AIR hides /track/{id} too
        self.store.set_mode(PlaybackMode.OFF)
        self.assertEqual((await self.pub_client.get(f"/track/{big_track['id']}", headers=hdrs)).status, 404)

    async def test_head_ranged_streaming_relative_gen_and_voice_lock_hardening(self):
        hdrs = {"Host": "radio.example.org"}
        # 1. HEAD /media/{id} on >256 KiB asset returns accurate Content-Length with 1-byte probe only (no full stream)
        big_png = TINY_PNG + (b"0123456789ABCDEF" * (24 * 1024))
        big_file = self.root / "head-test.png"
        big_file.write_bytes(big_png)
        os.chmod(big_file, 0o600)
        asset = await self.hub.vault.register_existing_async("operator", {
            "title": "Head Visual", "file_path": str(big_file),
        }, allow_any_path=True)
        aid = asset["asset_id"]
        self.hub.stage.cue("host-a", {
            "channel": "main", "mode": "image_audio", "title": "Head Visual",
            "visual_asset": aid, "duration": 120,
        }, vault=self.hub.vault)

        reads: list[tuple[int, int]] = []
        orig_slice = self.hub.vault.verify_and_read_slice

        def _spy_slice(filename, expected_bytes, expected_hash, start, end):
            reads.append((start, end))
            return orig_slice(filename, expected_bytes, expected_hash, start, end)

        with patch.object(self.hub.vault, "verify_and_read_slice", side_effect=_spy_slice):
            r_head = await self.pub_client.head(f"/media/{aid}", headers=hdrs)
            self.assertEqual(r_head.status, 200)
            self.assertEqual(int(r_head.headers["Content-Length"]), len(big_png))
            self.assertEqual(await r_head.read(), b"")
            self.assertEqual(reads, [(0, 0)])

            reads.clear()
            r_head_rng = await self.pub_client.head(f"/media/{aid}", headers={**hdrs, "Range": "bytes=10-99"})
            self.assertEqual(r_head_rng.status, 206)
            self.assertEqual(int(r_head_rng.headers["Content-Length"]), 90)
            self.assertEqual(r_head_rng.headers["Content-Range"], f"bytes 10-99/{len(big_png)}")
            self.assertEqual(await r_head_rng.read(), b"")
            self.assertEqual(reads, [(10, 10)])

        # 2. Unexpected post-prepare exception aborts stream cleanly instead of splicing HTTP 500 JSON into 200 body
        calls = 0

        def _boom_second_chunk(filename, expected_bytes, expected_hash, start, end):
            nonlocal calls
            calls += 1
            if calls >= 2:
                raise RuntimeError("simulated mid-stream failure")
            return orig_slice(filename, expected_bytes, expected_hash, start, end)

        with patch.object(self.hub.vault, "verify_and_read_slice", side_effect=_boom_second_chunk):
            r_err = await self.pub_client.get(f"/media/{aid}", headers=hdrs)
            self.assertEqual(r_err.status, 200)
            with self.assertRaises(ClientPayloadError):
                await r_err.read()

        # 3. MediaVault.verify_and_read_slice catches OSError cleanly and evicts cache
        meta = self.hub.vault.lookup_file_meta(aid)
        assert meta is not None
        with patch.object(self.hub.vault, "_verify_stream_and_cache", side_effect=OSError("disk io error")):
            self.assertIsNone(self.hub.vault.verify_and_read_slice(meta[0], meta[2], aid, 0, 15))
        self.assertNotIn(aid, self.hub.vault._verified_cache)

        # 4. Bare relative generator path is rejected pre-effect (never falls back to $PATH lookup)
        from inputs import Refusal
        with self.assertRaises(Refusal) as ctx:
            self.hub.vault._validate_generator_bin(Path("gen.py"))
        self.assertEqual(ctx.exception.code, "generator_invalid")

        # 5. VoiceSynthesizer._load_voices is thread-safe and fails closed on permission loosening
        vfile = self.data_dir / "voices.json"
        vfile.write_text(json.dumps({"host-a": "VoiceId12345678"}), encoding="utf-8")
        os.chmod(vfile, 0o600)
        synth = VoiceSynthesizer(self.store.audio_dir, voices_path=vfile)
        errors: list[Exception] = []

        def _load_loop():
            try:
                for _ in range(25):
                    res = synth._load_voices()
                    assert isinstance(res, dict)
            except Exception as exc:
                errors.append(exc)

        threads = [threading.Thread(target=_load_loop) for _ in range(4)]
        for t in threads:
            t.start()
        for t in threads:
            t.join()
        self.assertEqual(errors, [])
        self.assertEqual(synth._load_voices(), {"host-a": "VoiceId12345678"})
        os.chmod(vfile, 0o666)
        self.assertEqual(synth._load_voices(), {})
        os.chmod(vfile, 0o600)
        self.assertEqual(synth._load_voices(), {"host-a": "VoiceId12345678"})

    async def test_discover_omits_private_fields_on_local_tracks(self):
        local_id = "local:" + ("a" * 64)
        self.store.upsert_track(
            track_id=local_id, source=TrackSource.LOCAL,
            artist="Local Quartet", title="Midnight Tape", seconds=190,
            local_path="/private/host/music/tape.mp3", added_by="local-scan",
        )
        with discovery_replies([]) as asked:
            found = await self.pub_client.get(
                "/discover", params={"q": "Midnight Tape"}, headers={"Host": "radio.example.org"})
            self.assertEqual(found.status, 200)
            song, = (await found.json())["items"]
            self.assertEqual(asked, [])
        self.assertEqual((song["id"], song["title"]), (local_id, "Midnight Tape"))
        self.assertNotIn("local_path", song)
        self.assertNotIn("added_by", song)

    def damage_catalogue_text(self, field, track_id):
        # A damaged on-disk row bypassed the station writer. Its temporary
        # credit trigger cannot decode malformed UTF-8 in a new title.
        with closing(sqlite3.connect(self.store.db_path, isolation_level=None)) as db:
            db.execute(f"UPDATE tracks SET {field}=CAST(? AS TEXT) WHERE id=?", (b"\xff", track_id))
            saved, = db.execute(f"SELECT CAST({field} AS BLOB) FROM tracks WHERE id=?", (track_id,)).fetchone()
            self.assertEqual(saved, b"\xff")

    async def test_discovery_skips_an_unreadable_record_before_ranking_and_limiting(self):
        for track_id in ("validSong01", "wrongSong01", "wrongSong02"):
            self.store.upsert_track(track_id=track_id, source=TrackSource.YOUTUBE, seconds=123,
                                    artist="Morning", title="Quartet", added_by="host-a")
        self.store.db.execute("UPDATE tracks SET seconds = 5.5 WHERE id = 'wrongSong01'")
        self.store.db.execute("UPDATE tracks SET release_year = 'private' WHERE id = 'wrongSong02'")

        async def found(query):
            response = await self.pub_client.get("/discover", params={"q": query, "limit": 1},
                                                 headers={"Host": "radio.example.org"})
            self.assertEqual(response.status, 200)
            return [song["id"] for song in (await response.json())["items"]]

        for bad in ("wrongSong01", "wrongSong02"):
            self.assertEqual(await found("https://www.youtube.com/watch?v=" + bad), [])
        self.assertEqual(await found("Morning Quartet"), ["validSong01"])
        self.assertEqual(await found("https://www.youtube.com/watch?v=validSong01"), ["validSong01"])
        self.store.db.execute("UPDATE tracks SET release_year = 2024 WHERE id = 'wrongSong02'")
        self.assertEqual(await found("https://www.youtube.com/watch?v=wrongSong02"), ["wrongSong02"])
        for field in ("artist", "title", "channel", "album", "url"):
            with self.subTest(field=field):
                self.damage_catalogue_text(field, "wrongSong02")
                self.assertEqual(await found("https://www.youtube.com/watch?v=wrongSong02"), [])
                self.assertEqual(await found("Morning Quartet"), ["validSong01"])
                self.store.db.execute(f"UPDATE tracks SET {field} = 'fixed' WHERE id = 'wrongSong02'")

    async def test_discovery_distinguishes_protocol_and_query_failures_without_echoing_private_data(self):
        child = await asyncio.create_subprocess_exec(
            "masc-addon-worker", "radio-discover", "--state", str(self.store.state_dir),
            stdin=asyncio.subprocess.PIPE, stdout=asyncio.subprocess.PIPE, stderr=asyncio.subprocess.PIPE)

        async def frame(value):
            child.stdin.write((json.dumps(value) + "\n").encode())
            await child.stdin.drain()
            return json.loads(await child.stdout.readline())

        try:
            async with asyncio.timeout(15):
                self.assertEqual(json.loads(await child.stdout.readline()), {"radio_discover": 2})
                unavailable = {"unavailable": "reader"}
                self.assertEqual(await frame(["private draft"]), unavailable)
                self.assertEqual(await frame(["private country", False, "private draft", None]), unavailable)
                query = ["KR", False, "private draft", None]
                listing = ["songs", "private draft", None]
                self.store.db.execute("ALTER TABLE tracks RENAME COLUMN seconds TO missing_seconds")
                try:
                    self.assertEqual(await frame(query), unavailable)
                    self.assertEqual(await frame(listing), unavailable)
                finally:
                    self.store.db.execute("ALTER TABLE tracks RENAME COLUMN missing_seconds TO seconds")
                self.assertEqual(await frame(query), {"items": []})
                self.assertEqual(await frame(listing), {"tracks": []})
                for name in ("wrongSong01", "wrongSong02"):
                    self.store.upsert_track(track_id=name, source=TrackSource.YOUTUBE, seconds=125,
                                            artist="Private artist", title="Private title", added_by="host-a")
                self.damage_catalogue_text("title", "wrongSong01")
                self.store.db.execute("UPDATE tracks SET seconds = 2.5 WHERE id = 'wrongSong02'")
                self.assertEqual(await frame(listing), {"tracks": []})
                # An unknown link has no row to reject. A broken link has exactly one.
                for name in ("validSong01", "wrongSong01"):
                    url = "https://www.youtube.com/watch?v=" + name
                    self.assertEqual(await frame(["KR", False, url, None]), {"items": []})
                self.assertEqual(await frame(["KR", False, "wrongSong01", None]), {"items": []})
                child.stdin.close()
                stdout, stderr = await child.communicate()
                self.assertEqual((child.returncode, stdout), (0, b""))
                notices = [(line[:3], json.loads(line[3:])) for line in stderr.splitlines()]
                failures = ("invalid_request", "invalid_country", "catalogue_read", "catalogue_read")
                expected = [(b"<3>", {"radio_discover": stage}) for stage in failures]
                # A bare video ID may fall through to words. Count the final
                # catalogue read once, even if the link also found an unreadable row.
                expected.extend((b"<4>", {"radio_discover": "unreadable_tracks", "count": n}) for n in (2, 1, 2))
                self.assertEqual(notices, expected)
        finally:
            if child.returncode is None:
                child.kill()
                await child.communicate()

    async def test_discover_bare_word_falls_through_on_a_cached_miss_but_a_link_stops(self):
        self.store.upsert_track(
            track_id="tchTrack999", source=TrackSource.YOUTUBE,
            artist="Tchaikovsky", title="Swan Lake Theme", seconds=210,
            channel="Classical - Topic", added_by="host-a",
        )

        def oembed(link):
            return where("https://www.youtube.com/oembed?" + urlencode({"format": "json", "url": link}))

        hdrs = {"Host": "radio.example.org"}
        address = "https://www.youtube.com/watch?v=deadbeef123"
        word = oembed("https://www.youtube.com/watch?v=Tchaikovsky")
        link = oembed(address)
        replies = [[word, [404, ""]], [link, [404, ""]]]
        with patch.object(self.search, "allow_live_network", True), discovery_replies(replies) as asked:
            # A cached miss retains the local match. One result fills this page.
            for _ in range(2):
                result = await self.pub_client.get(
                    "/discover", params={"q": "Tchaikovsky", "limit": 1}, headers=hdrs)
                self.assertEqual(result.status, 200)
                song, = (await result.json())["items"]
                self.assertEqual((song["id"], song["artist"]), ("tchTrack999", "Tchaikovsky"))
            self.assertEqual(asked, [word])
            # An explicit link is never sent to the name search on a miss.
            missing = await self.pub_client.get("/discover", params={"q": address}, headers=hdrs)
            self.assertEqual((missing.status, await missing.json()), (200, {"items": []}))
            self.assertEqual(asked, [word, link])

    async def test_discover_long_apple_url_and_dynamic_apple_csp_recovery(self):
        hdrs = {"Host": "radio.example.org"}
        # 1. P2: /discover preserves >160-char Apple Music URLs ending in ?i=<song_id>
        long_slug = "kpop-" * 36
        long_apple = f"https://music.apple.com/kr/album/{long_slug}/1559667891?i=1559667895"
        self.assertGreater(len(long_apple), 190)
        lookup = where("https://itunes.apple.com/lookup?id=1559667895&entity=song&country=US")
        # A similarly named result for the album ID cannot replace the selected song.
        songs = [
            {"trackId": 1559667891, "artistName": "Long URL Artist", "trackName": "Long URL Song (Live)",
             "trackTimeMillis": 212000},
            {"trackId": 1559667895, "artistName": "Long URL Artist", "trackName": "Long URL Song",
             "trackTimeMillis": 210000},
        ]
        with discovery_replies([[lookup, [200, json.dumps({"results": songs})]]]) as asked:
            for query in ("https://music.apple.com/us/song/1440857781", "no-such-local-track-xyz"):
                offline = await self.pub_client.get("/discover", params={"q": query}, headers=hdrs)
                self.assertEqual((offline.status, await offline.json()), (200, {"items": []}))
            self.assertEqual(asked, [])
            with patch.object(self.search, "allow_live_network", True):
                r_disc = await self.pub_client.get("/discover", params={"q": long_apple}, headers=hdrs)
            self.assertEqual(r_disc.status, 200)
            song, = (await r_disc.json())["items"]
            self.assertEqual(asked, [lookup])
            self.assertEqual((song["title"], song["ref"]),
                             ("Long URL Song", "https://music.apple.com/us/song/1559667895"))
            offline = await self.pub_client.get("/discover", params={"q": long_apple}, headers=hdrs)
            self.assertEqual((offline.status, await offline.json(), asked), (200, {"items": []}, [lookup]))

        # 2. P3: CSP updates dynamically when apple-music.jwt permissions loosen and recover after boot
        r_csp_ok = await self.pub_client.get("/station", headers=hdrs)
        self.assertIn("https://js-cdn.music.apple.com", r_csp_ok.headers.get("Content-Security-Policy", ""))
        os.chmod(self.apple_jwt_file, 0o644)
        try:
            r_csp_drop = await self.pub_client.get("/station", headers=hdrs)
            self.assertNotIn("https://js-cdn.music.apple.com", r_csp_drop.headers.get("Content-Security-Policy", ""))
        finally:
            os.chmod(self.apple_jwt_file, 0o600)
        r_csp_back = await self.pub_client.get("/station", headers=hdrs)
        self.assertIn("https://js-cdn.music.apple.com", r_csp_back.headers.get("Content-Security-Policy", ""))


@unittest.skipUnless(shutil.which("masc-addon-worker"), "masc-addon-worker is not built")
class StationDeskCase(unittest.IsolatedAsyncioTestCase):
    """Use the actual private host and inspect its commits from the broadcast connection."""
    tool: str

    def make_worker(self, config):
        from worker import StationHost

        air = AirEngine(self.store, config, FakeVoice(self.store.audio_dir), local_playback=LocalPlayback(enabled=False))
        self.addAsyncCleanup(air.shutdown)
        host = StationHost("masc-addon-worker", self.store.state_dir, config.data_dir, 524288)
        self.addAsyncCleanup(host.close)
        return RadioWorker(self.store, config, TrackSearcher(self.store, allow_youtube=False), air, station_host=host)

    def open_station(self, document):
        root = Path(self.enterContext(tempfile.TemporaryDirectory())).resolve()
        station = root / "station.toml"
        station.write_text(document, encoding="utf-8")
        station.chmod(0o600)
        self.store = RadioStore(root / "state")
        self.addCleanup(self.store.close)
        self.worker = self.make_worker(LiveConfig(root))
        self.host = self.worker.station_host
        self.air = self.worker.air

    def envelope(self, who, arguments):
        name = "lane_operator" if who is None else "lane_call"
        call = {"tool": self.tool, "arguments": arguments}
        if who is not None:
            call["caller"] = {"kind": "keeper", "name": who}
        return name, call

    async def request(self, who, arguments, *, previous=False, **context):
        name, call = self.envelope(who, arguments)
        return await self.worker.call(name, call | context, previous_pending=previous)

    async def ask(self, who, arguments, *, refusal=None, **context):
        reply = await self.request(who, arguments, **context)
        return self.checked_reply(reply, operator=who is None, refusal=refusal)

    def checked_reply(self, reply, *, operator, refusal):
        from radio_mcp import HostResult

        if not refusal:
            self.assertIsInstance(reply, HostResult)
        result = reply["structuredContent"]
        if operator:
            self.assertFalse(reply["isError"])
            self.assertEqual(result["status"], "failed_before_effect" if refusal else "confirmed")
            result = result["result"]
        else:
            self.assertIs(reply["isError"], refusal is not None)
            if refusal:
                failure = reply["_meta"]["io.github.jeong-sik/masc.lane.failure"]
                self.assertEqual(failure["effect"], "proven_pre_effect")
        if refusal:
            self.assertEqual(result["code"], refusal)
        return result

    def check_unavailable_before_effect(self, reply, *, operator):
        self.checked_reply(reply, operator=operator, refusal="unavailable")
        if not operator:
            failure = reply["_meta"]["io.github.jeong-sik/masc.lane.failure"]
            self.assertEqual(failure["class"], "runtime_failure")

    def check_unknown(self, reply, *, operator):
        self.assertIs(reply["isError"], not operator)
        result = reply["structuredContent"]
        if operator:
            self.assertEqual(result["status"], "outcome_unknown")
            result = result["result"]
        else:
            failure = reply["_meta"]["io.github.jeong-sik/masc.lane.failure"]
            self.assertEqual(failure["effect"], "effect_outcome_unknown")
        self.assertEqual(result["code"], "unavailable")

    async def lose_acknowledgement(self, who, arguments):
        from stdio_decider import ExchangeFailure

        exchange = self.host.request_until
        frames = []

        async def lose_reply(line, deadline):
            received = await exchange(line, deadline)
            self.assertIsInstance(received, bytes)
            frames.append((json.loads(line), json.loads(received)))
            return ExchangeFailure.EXITED

        with patch.object(self.host, "request_until", side_effect=lose_reply) as transport:
            lost = await self.request(who, arguments)
            transport.assert_awaited_once()
        self.check_unknown(lost, operator=who is None)
        frame, = frames
        return frame


class StationShiftDeskTests(StationDeskCase):
    tool = "radio_shifts"

    def setUp(self):
        from datetime import timedelta
        from models import binding_id

        self.open_station("""
[station]
timezone = "Asia/Seoul"
[participants]
hosts = ["host-a", "cover.fm"]
panelists = ["guest"]
[[channels]]
id = "main"
name = "Requests"
[[channels.shows]]
title = "The morning hour"
start_hour = 9
end_hour = 10
host = "host-a"
""")
        config = self.worker.config
        self.mic = binding_id("mic", "cover.fm")
        self.back = binding_id("return", "cover.fm")
        self.slot = (datetime.now(config.station.tz()) + timedelta(days=2)).replace(hour=9, minute=0, second=0, microsecond=0)
        self.book = dict(action="book", channel="main", date=self.slot.date().isoformat(), slot_index=0, host="cover.fm")
        self.wakes = []
        self.store.register_signal_listener(self.observe_invitations)
        self.addCleanup(self.store.unregister_signal_listener, self.observe_invitations)

    def observe_invitations(self):
        # Read from the playout connection at wake time, before the caller gets its reply.
        self.wakes.append([
            (signal, self.store.get_shift_by_id(json.loads(signal["payload_json"])["shift_id"]))
            for signal in self.store.due_signals(self.air.clock()) if signal["kind"] == SignalKind.SHIFT_INVITE
        ])

    async def test_only_the_authenticated_port_authorizes_a_booking(self):
        # The worker rejects these before sending them. The private port must also refuse them.
        for lane, caller, pending, code in (
                ("lane_call", {"kind": "operator"}, False, "invalid_caller"),
                ("lane_call", {"kind": "keeper", "name": "host-a"}, True, "controller_busy"),
                ("lane_operator", None, True, "controller_busy")):
            call = {"tool": "radio_shifts", "arguments": self.book}
            if caller is not None:
                call["caller"] = caller
            reply, wake = await self.host.operation(lane, call, previous_pending=pending, outputs=self.air.wired_outputs)
            self.assertFalse(wake)
            self.checked_reply(reply, operator=caller is None, refusal=code)
        await self.ask("operator", self.book, refusal="unauthorized_participant")
        await self.ask("guest", self.book, refusal="unauthorized_host")
        await self.ask("host-a", self.book, webhook_event_id="webhook:" + "a" * 64, refusal="unexpected_delivery")
        db = self.store.db
        before = db.total_changes, db.execute("PRAGMA data_version").fetchone()[0]
        for who in ("host-a", None):
            await self.ask(who, self.book, previous=True, refusal="controller_busy")
        self.assertEqual((db.total_changes, db.execute("PRAGMA data_version").fetchone()[0]), before)
        for who in ("host-a", None):
            await self.ask(who, {"action": "list", "chanel": "main"}, refusal="invalid_fields")
            await self.ask(who, self.book | {"station_outputs": [self.mic]}, refusal="invalid_fields")
            await self.ask(who, {"channel": "main"}, refusal="invalid_fields")
        for bad in ({"slot_index": True}, {"date": "2027-02-30"}):
            await self.ask("host-a", self.book | bad, refusal="invalid_input")
        self.air.wired_outputs = {" "}
        await self.ask("host-a", self.book, refusal="invalid_input")
        self.air.wired_outputs = set()
        self.assertIsNone(self.store.get_shift("main", self.slot.timestamp()))
        self.assertFalse(self.store.due_signals(self.slot.timestamp()))
        shift = (await self.ask(None, self.book))["shift"]
        self.assertEqual(shift["status"], "committed")
        self.assertEqual(self.store.get_shift_by_id(shift["id"]), shift)
        self.assertFalse(self.store.due_signals(self.slot.timestamp()))
        self.assertEqual(self.wakes, [])

    async def test_an_invitation_wakes_only_after_the_shift_and_its_mic_signal_are_visible(self):
        from datetime import timedelta

        # No reported wiring uses the personal mic. An explicit roster without
        # that mic selects cue, even if the station has no cable on cue yet.
        for offset, (outputs, binding) in enumerate((
            ({self.mic, self.back, "cue"}, self.mic), ({self.mic}, self.mic),
            ({self.back, "cue"}, "cue"), ({self.back}, "cue"), (set(), self.mic),
        )):
            with self.subTest(outputs=outputs):
                self.air.wired_outputs = outputs
                self.store.configure_returns(self.air.config.station, outputs)
                slot = self.slot + timedelta(days=offset)
                asked = self.book | {"date": slot.date().isoformat()}
                shift = (await self.ask("host-a", asked))["shift"]
                self.assertEqual(shift["status"], "invited")
                visible, = self.wakes
                self.wakes.clear()
                (signal, stored), = [(s, row) for s, row in visible if row is not None and row["id"] == shift["id"]]
                self.assertEqual(stored, shift)
                self.assertEqual((signal["kind"], signal["binding"], signal["return_binding"]),
                                 (SignalKind.SHIFT_INVITE, binding, None))
                payload = json.loads(signal["payload_json"])
                self.assertEqual(payload, {"shift_id": shift["id"], "channel": "main", "host": "cover.fm",
                                           "show_title": "The morning hour", "invited_by": "host-a",
                                           "slot_start": int(slot.timestamp()), "slot_end": int(slot.timestamp()) + 3600})
                self.assertTrue(self.air.signal_current(signal, payload, self.air.clock()))
                accept = {"action": "accept", "shift_id": shift["id"]}
                await self.ask("host-a", accept, refusal="forbidden")
                accepted = (await self.ask("cover.fm", accept))["shift"]
                self.assertEqual((accepted["id"], accepted["status"]), (shift["id"], "committed"))
                self.assertEqual(self.store.get_shift_by_id(shift["id"]), accepted)
                self.assertFalse(self.air.signal_current(signal, payload, self.air.clock()))
                self.assertEqual(self.wakes, [])

    async def test_a_lost_acknowledgement_cannot_repeat_a_committed_invitation(self):
        await self.lose_acknowledgement("host-a", self.book)
        signal, = self.store.due_signals(self.slot.timestamp())
        page = await self.ask("host-a", {"action": "list", "date": self.book["date"]})
        row, = page["shifts"]
        self.assertEqual((row["shift_id"], row["status"]), (json.loads(signal["payload_json"])["shift_id"], "invited"))
        # A separate request by the host finds its existing invitation, even after a lost reply.
        repeated = (await self.ask("host-a", self.book))["shift"]
        self.assertEqual((repeated["id"], repeated["status"]), (row["shift_id"], "invited"))
        invitations = self.store.db.execute("SELECT id FROM signals WHERE kind=?", (SignalKind.SHIFT_INVITE,))
        self.assertEqual([item["id"] for item in invitations], [signal["id"]])
        self.assertEqual(self.wakes, [])
        await self.lose_acknowledgement(None, {"action": "accept", "shift_id": row["shift_id"]})
        self.assertEqual(self.store.get_shift_by_id(row["shift_id"])["status"], "committed")
        # A closed connection can prove that the following release was never sent.
        await self.host.close()
        await self.ask("cover.fm", {"action": "release", "shift_id": row["shift_id"]}, refusal="unavailable")
        self.assertEqual(self.store.get_shift_by_id(row["shift_id"])["status"], "committed")

    async def test_standalone_roster_opens_the_grid_but_cannot_be_edited(self):
        from models import STANDALONE_ROSTER

        # Give the editor a real revision and a writable test copy. A misrouted
        # save would succeed without ever touching the package on disk.
        template = STANDALONE_ROSTER.read_bytes()
        roster = self.store.state_dir / STANDALONE_ROSTER.name
        roster.write_bytes(template)
        roster.chmod(0o600)
        with patch("worker.STANDALONE_ROSTER", roster), patch("models.STANDALONE_ROSTER", roster):
            standalone = self.make_worker(LiveConfig(None))
            reply = await standalone.call("lane_call", {
                "caller": {"kind": "keeper", "name": "visiting.dj"}, "tool": "radio_shifts",
                "arguments": {"action": "list", "channel": "main", "date": self.book["date"]},
            })
            page = self.checked_reply(reply, operator=False, refusal=None)
            self.assertEqual(page["date"], self.book["date"])
            self.assertIsNone(page["my_active_shift"])
            self.assertEqual(page["shifts"], [])
            save = await standalone.call("lane_operator", {"tool": "radio_settings", "arguments": {
                "action": "save", "revision": hashlib.sha256(template).hexdigest(),
                "values": [{"key": "allow_open_hosting", "boolean": False}],
            }})
        self.checked_reply(save, operator=True, refusal="refused")
        self.assertEqual(roster.read_bytes(), template)
        self.assertEqual(self.wakes, [])

    async def test_losing_a_configured_roster_does_not_open_the_station_or_authorize_an_old_booking(self):
        grid = {"action": "list", "date": self.book["date"], "channel": "main"}
        scheduled, = (await self.ask("host-a", grid))["shifts"]
        self.assertEqual(scheduled["scheduled_host"], "host-a")
        path = self.worker.config.station_path
        saved = path.rename(path.with_suffix(".offline"))
        try:
            # A permissive template would admit the visitor. A cached roster
            # would still let the old presenter invite a substitute.
            for who, arguments in (("visiting.dj", grid), ("host-a", self.book), (None, self.book)):
                reply = await self.request(who, arguments)
                self.check_unavailable_before_effect(reply, operator=who is None)
        finally:
            saved.rename(path)
        self.assertIsNone(self.store.get_shift("main", self.slot.timestamp()))
        self.assertFalse(self.store.due_signals(self.slot.timestamp()))
        self.assertEqual(self.wakes, [])
        await self.ask("visiting.dj", grid, refusal="unauthorized_participant")
        self.assertEqual((await self.ask("host-a", grid))["shifts"], [scheduled])

    async def test_the_broadcast_worker_observes_playout_while_the_shift_desk_waits_for_a_writer(self):
        from models import HOST_PIPE_TIMEOUT_SECONDS

        await self.ask("host-a", {"action": "list", "date": self.book["date"]})
        self.store.enqueue_segment(channel="main", kind=SegmentKind.TRACK, duration=10, now=self.air.clock())
        writer = self.host._process.stdin
        drain, sent = writer.drain, asyncio.Event()

        async def flushed():
            await drain()
            sent.set()

        async with asyncio.TaskGroup() as group:
            with self.store.transaction(), patch.object(writer, "drain", new=flushed):
                winner = self.store.upsert_shift(channel="main", host="host-a", show_title="The morning hour",
                                                 slot_start=int(self.slot.timestamp()), slot_end=int(self.slot.timestamp()) + 3600)
                pending = group.create_task(self.ask("host-a", self.book, refusal="shift_occupied"))
                await asyncio.wait_for(sent.wait(), HOST_PIPE_TIMEOUT_SECONDS)
                observed = await self.worker.call("lane_observe", {"binding": {"sources": []}, "sources": []})
                self.assertEqual(observed["structuredContent"]["rows"][0]["fields"]["queued_segments"], 1)
                self.assertFalse(pending.done())
            # The transaction commits before the group waits for the desk's reply.
        self.assertEqual(self.store.get_shift("main", self.slot.timestamp()), winner)
        self.assertFalse(self.store.due_signals(self.slot.timestamp()))


class StationRequestReplyTests(StationDeskCase):
    tool = "radio_request_reply"

    @staticmethod
    def roster(host):
        # A single presenter has this channel at every instant of the real clock.
        return f"""
[station]
allow_open_hosting = false
[participants]
hosts = ["{host}"]
panelists = ["guest"]
[[channels]]
id = "main"
name = "Requests"
default_host = "{host}"
"""

    def setUp(self):
        self.open_station(self.roster("host-a"))
        self.air.wired_outputs = {"cue", "requests"}

    def mail(self, *, track_id=None):
        return seed_request(self.store,
            listener_name="Private listener", query_text="My request", note="Not for the host response",
            track_id=track_id, now=self.air.clock())

    async def test_only_an_authorized_bare_call_may_answer(self):
        original = self.mail()
        answer = {"request_id": original["id"], "status": "replied"}
        for who in ("host-a", None):
            with self.subTest(who=who):
                lane, call = self.envelope(who, answer)
                await self.ask(who, answer, previous=True, refusal="controller_busy")
                reply, wake = await self.host.operation(lane, call, previous_pending=True)
                self.assertFalse(wake)
                self.checked_reply(reply, operator=who is None, refusal="controller_busy")
                # A real station attachment belongs to another desk. Neither
                # port may reinterpret it as part of a listener's answer.
                for attachment in ({"station_outputs": ["requests"]}, {"voice_equipment": {}}):
                    result = await self.host._exchange([lane, False, call, attachment])
                    self.assertFalse(result.settings_changed or result.signals_ready)
                    self.checked_reply(result.reply, operator=who is None, refusal="invalid_input")
                await self.ask(who, answer | {"handled_by": "operator"}, refusal="invalid_fields")
                await self.ask(who, answer | {"status": "pending"}, refusal="invalid_input")
        await self.ask("operator", answer, refusal="unauthorized_participant")
        await self.ask("guest", answer, refusal="refused")
        await self.ask("host-a", answer, webhook_event_id="webhook:" + "a" * 64, refusal="unexpected_delivery")
        await self.ask(None, answer | {"request_id": "f" * 64}, refusal="not_found")
        self.assertEqual(self.store.get_listener_request(original["id"]), original)

    async def test_only_a_real_start_can_confirm_a_requested_play(self):
        song = self.store.upsert_track(track_id="0123456789a", source=TrackSource.YOUTUBE,
                                       title="One song", artist="One artist", seconds=90)
        rid = self.mail(track_id=song["id"])["id"]
        played = {"request_id": rid, "status": "played"}
        await self.ask(None, played, refusal="not_played")
        segment = self.store.enqueue_segment(kind=SegmentKind.TRACK, track_id=song["id"], duration=90,
                                             speaker="host-a", now=self.air.clock())
        self.store.attach_listener_request(rid, segment)
        reserved = self.store.get_listener_request(rid)
        await self.ask("host-a", played, refusal="not_played")
        await self.ask(None, played | {"status": "dismissed"}, refusal="already_handled")
        self.assertEqual(self.store.get_listener_request(rid), reserved)

        when = self.air.clock()
        self.store.start_segment(segment["id"], when)
        aired = self.store.get_listener_request(rid)
        self.assertEqual((aired["status"], aired["handled_by"], aired["updated_at"]), ("played", "host-a", when))
        self.assertEqual(await self.ask(None, played), played | {"channel": "main"})
        await self.ask("host-a", played | {"status": "replied"}, refusal="already_handled")
        self.assertEqual(self.store.get_listener_request(rid), aired)

    async def test_a_lost_reply_never_resends_or_takes_credit_for_an_earlier_answer(self):
        wake = Mock()
        self.store.register_signal_listener(wake)
        self.addCleanup(self.store.unregister_signal_listener, wake)
        for who, status, other in (("host-a", "replied", None), (None, "dismissed", "host-a")):
            with self.subTest(who=who):
                original = self.mail()
                rid = original["id"]
                answer = {"request_id": rid, "status": status}
                lane, call = self.envelope(who, answer)
                sent, received = await self.lose_acknowledgement(who, answer)
                self.assertEqual(sent, [lane, False, call])
                self.assertFalse(received["signals_ready"] or received["settings_changed"])
                self.assertFalse(received["reply"]["isError"])
                page = answer | {"channel": "main"}
                expected = {"status": "confirmed", "result": page} if who is None else page
                self.assertEqual(received["reply"]["structuredContent"], expected)
                for private in ("listener_name", "query_text", "note"):
                    self.assertNotIn(original[private], json.dumps(received))
                saved = self.store.get_listener_request(rid)
                self.assertEqual((saved["status"], saved["handled_by"]), (status, who or "operator"))
                # A deliberate acknowledgement by the other port must not
                # replace the original presenter's name or the resolution time.
                self.assertEqual(await self.ask(other, answer), page)
                await self.ask(other, answer | {"status": "played"}, refusal="not_played")
                self.assertEqual(self.store.get_listener_request(rid), saved)
        wake.assert_not_called()

    async def test_the_roster_at_the_write_decides_who_can_reply(self):
        from models import HOST_PIPE_TIMEOUT_SECONDS

        original = self.mail()
        answer = {"request_id": original["id"], "status": "replied"}
        await self.ask("host-a", answer | {"status": "played"}, refusal="not_played")
        writer = self.host._process.stdin
        drain, sent = writer.drain, asyncio.Event()

        async def flushed():
            await drain()
            sent.set()

        async with asyncio.TaskGroup() as group:
            with self.store.transaction(), patch.object(writer, "drain", new=flushed):
                pending = group.create_task(self.ask("host-a", answer, refusal="unauthorized_participant"))
                await asyncio.wait_for(sent.wait(), HOST_PIPE_TIMEOUT_SECONDS)
                station = self.worker.config.station_path
                replacement = station.with_suffix(".next")
                replacement.write_text(self.roster("cover.fm"), encoding="utf-8")
                replacement.chmod(0o600)
                replacement.replace(station)
                self.assertFalse(pending.done())
        self.assertEqual(self.store.get_listener_request(original["id"]), original)
        self.assertEqual(await self.ask("cover.fm", answer), answer | {"channel": "main"})
        self.assertEqual(self.store.get_listener_request(original["id"])["handled_by"], "cover.fm")

    async def test_a_missing_roster_stops_both_ports_before_a_listener_reply(self):
        original = self.mail()
        answer = {"request_id": original["id"], "status": "dismissed"}
        # Start a real session with a valid roster before withdrawing it.
        await self.ask("host-a", answer | {"status": "played"}, refusal="not_played")
        path = self.worker.config.station_path
        saved = path.rename(path.with_suffix(".offline"))
        try:
            for who in ("host-a", None):
                reply = await self.request(who, answer)
                self.check_unavailable_before_effect(reply, operator=who is None)
                self.assertNotIn(str(path), json.dumps(reply))
                self.assertEqual(self.store.get_listener_request(original["id"]), original)
        finally:
            saved.rename(path)
        await self.ask("host-a", answer)
        self.assertEqual(self.store.get_listener_request(original["id"])["handled_by"], "host-a")

    async def test_a_database_abort_preserves_the_listener_request_without_leaking_the_cause(self):
        original = self.mail()
        answer = {"request_id": original["id"], "status": "dismissed"}
        self.store.db.execute("""CREATE TRIGGER reject_reply AFTER UPDATE OF status ON listener_requests
                              BEGIN SELECT RAISE(ABORT, 'private database detail'); END""")
        for who in (None, "host-a"):
            with self.subTest(who=who):
                reply = await self.request(who, answer)
                self.check_unknown(reply, operator=who is None)
                self.assertNotIn("private database detail", json.dumps(reply))
                self.assertEqual(self.store.get_listener_request(original["id"]), original)
        self.store.db.execute("DROP TRIGGER reject_reply")
        self.assertEqual(await self.ask(None, answer), answer | {"channel": "main"})
        saved = self.store.get_listener_request(original["id"])
        self.assertEqual((saved["status"], saved["handled_by"]), ("dismissed", "operator"))


if __name__ == "__main__":
    unittest.main()
