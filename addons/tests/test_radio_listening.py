"""Same-recording alternatives and explicitly cleared station music at the HTTP boundary."""

import asyncio
import hashlib
import json
from pathlib import Path
import sys
import tempfile
import unittest
from unittest.mock import patch

sys.path.insert(0, str(Path(__file__).resolve().parent))
from test_radio_web import TestClient, TestServer, _load_script, radio_web, unused_port
from test_radio_addon import FakeVoice, MULTI_CHANNEL_TOML, _kst_ts
from air import AirEngine
from hub import BroadcastHub
from models import LiveConfig, PlaybackMode, SegmentKind, SegmentStatus, StationConfig, TrackSource
from search import TrackSearcher
from store import RadioStore


LOCAL = "local:" + "a" * 64
SONG = "apple:112244"
RECORDINGS = f'\n[[recordings]]\ntracks = ["{SONG}", "{LOCAL}", "ABCDEFGHIJK"]\n'


RECORDINGS += f'[recordings.local_sha256]\n"{LOCAL}" = "{hashlib.sha256(b"local-audio").hexdigest()}"\n'


class RecordingTests(unittest.TestCase):
    def test_require_unambiguous_canonical_ids(self):
        for entries in ([SONG], [SONG, SONG], [SONG, "/tmp/private.mp3"], [SONG, "https://example.org"]):
            with self.subTest(entries=entries), self.assertRaises(ValueError):
                StationConfig._parse_station_doc({"recordings": [{"tracks": entries}]})
        with self.assertRaises(ValueError):
            StationConfig._parse_station_doc({"recordings": [
                {"tracks": [LOCAL, SONG]}, {"tracks": [SONG, "ABCDEFGHIJK"]},
            ]})

    def test_immutable_installer_contains_audio_resolver_and_receiver(self):
        installer = _load_script("install-radio.py")
        with tempfile.TemporaryDirectory() as tmp:
            root = Path(tmp)
            (root / ".masc").mkdir(mode=0o700)
            cfg = root / "station.toml"
            cfg.write_text(MULTI_CHANNEL_TOML + RECORDINGS)
            cfg.chmod(0o600)
            args = installer.build_parser().parse_args([
                "--base-path", str(root), "--masc-port", "8935", "--data-dir", str(root)])
            with patch.object(installer, "_release_source", return_value="test-main"):
                installed = Path(installer.install_radio(args)["manifest_path"]).parent
            self.assertTrue((installed / "listening.py").is_file())
            self.assertTrue((installed / "site/listening.js").is_file())


@unittest.skipIf(TestClient is None, "requires aiohttp")
class ListeningTests(unittest.IsolatedAsyncioTestCase):
    async def asyncSetUp(self):
        temp = tempfile.TemporaryDirectory()
        self.addCleanup(temp.cleanup)
        self.root = Path(temp.name)
        self.config_file = self.root / "station.toml"
        self.config_file.write_text(MULTI_CHANNEL_TOML + RECORDINGS)
        self.config_file.chmod(0o600)
        self.music = self.root / "music"
        self.music.mkdir(mode=0o700)
        self.local = self.music / "track.mp3"
        self.local.write_bytes(b"local-audio")
        self.local.chmod(0o600)
        self.store = RadioStore(self.root / "state")
        self.addCleanup(self.store.close)
        self.live = LiveConfig(self.root)
        self.now = _kst_ts(15, 5)
        search = TrackSearcher(self.store, music_dir=self.music, allow_youtube=False)
        self.air = AirEngine(self.store, self.live, FakeVoice(self.store.audio_dir), clock=lambda: self.now)
        self.hub = BroadcastHub(self.root / "state", clock=lambda: self.now)
        self.store.register_close(self.hub.close)
        self.addAsyncCleanup(self.air.shutdown)
        for source, tid in ((TrackSource.APPLE_MUSIC, SONG), (TrackSource.LOCAL, LOCAL),
                            (TrackSource.YOUTUBE, "ABCDEFGHIJK"), (TrackSource.YOUTUBE, "ZYXWVUTSRQP")):
            self.store.upsert_track(track_id=tid, source=source, artist="한 사람", title="첫차", seconds=190,
                                    local_path=str(self.local) if tid == LOCAL else None)
        self.seg = self.store.enqueue_segment(kind=SegmentKind.TRACK, track_id=SONG, duration=190, now=self.now)
        self.folder = self.root / "intervals"
        self.folder.mkdir(mode=0o700)
        self.body = b"0123456789abcdef" * 20_000
        self.digest = hashlib.sha256(self.body).hexdigest()
        self.master = self.folder / (self.digest + ".mp3")
        self.master.write_bytes(self.body)
        self.master.chmod(0o600)
        self.catalog = self.folder / "catalog.json"
        self.catalog.write_text(json.dumps([{
            "key": "original", "title": "첫눈", "genre": "jazz", "digest": self.digest, "seconds": 20.0}]))
        self.catalog.chmod(0o600)
        self.url = f"/interval/{self.digest}.mp3"
        port = unused_port()
        app = radio_web.build_app(self.store, self.live, search, self.air, allowed_origin=f"http://127.0.0.1:{port}",
                                  local_only=True, hub=self.hub)
        self.client = TestClient(TestServer(app, port=port))
        await self.client.start_server()
        self.addAsyncCleanup(self.client.close)

    async def on_air(self):
        resp = await self.client.get("/on-air?ch=main")
        self.assertEqual(resp.status, 200)
        return (await resp.json())["playing"]

    async def test_only_the_live_song_opens_declared_renditions_and_one_original(self):
        local_url = "/track/" + LOCAL
        self.assertEqual((await self.client.get(self.url)).status, 404)
        self.assertEqual((await self.client.get(local_url)).status, 404)
        await self.air.tick()
        current = await self.on_air()
        tr = current["track"]
        self.assertEqual(tr["id"], SONG)
        self.assertEqual([row["id"] for row in tr["alternatives"]], [LOCAL, "ABCDEFGHIJK"])
        self.assertEqual(current["station_music"]["audio_url"], self.url)
        self.assertNotIn(str(self.root), json.dumps(current))
        self.assertEqual((await self.on_air())["station_music"], current["station_music"])
        self.assertEqual(await (await self.client.get(local_url)).read(), self.local.read_bytes())
        partial = await self.client.get(self.url, headers={"Range": "bytes=1-100"})
        self.assertEqual(partial.status, 206)
        self.assertEqual(await partial.read(), self.body[1:101])
        self.assertEqual(await (await self.client.get(self.url)).read(), self.body)
        self.assertEqual((await self.client.get(self.url, headers={"Range": "bytes=400000-"})).status, 416)
        self.assertEqual((await self.client.get("/interval/" + "0" * 64 + ".mp3")).status, 404)
        self.assertEqual((await self.client.get("/listening.js")).status, 200)
        self.assertEqual(self.store.current_segment("main")["track_id"], SONG)
        self.store.set_mode(PlaybackMode.OFF)
        self.assertEqual((await self.client.get(self.url)).status, 404)
        self.store.set_mode(PlaybackMode.LIVE)
        self.store.finish_segment(self.seg["id"], SegmentStatus.SKIPPED, self.now)
        self.assertEqual((await self.client.get(self.url)).status, 404)
        self.assertEqual((await self.client.get(local_url)).status, 404)

    async def test_configuration_can_revoke_an_alternate_while_the_primary_is_live(self):
        await self.air.tick()
        self.assertIn("alternatives", (await self.on_air())["track"])
        self.config_file.write_text(MULTI_CHANNEL_TOML.replace("[station]", "[station]\nstation_music=false"))
        self.live.reload_strict()
        current = await self.on_air()
        self.assertNotIn("station_music", current)
        self.assertNotIn("alternatives", current["track"])
        self.assertEqual(current["track"]["id"], SONG)
        self.assertEqual((await self.client.get(self.url)).status, 404)
        self.assertEqual((await self.client.get("/track/" + LOCAL)).status, 404)

    async def test_metadata_is_not_enough_and_replaced_or_unlisted_masters_are_denied(self):
        await self.air.tick()
        self.assertIn("station_music", await self.on_air())
        self.master.write_bytes(b"X" * len(self.body))
        self.assertNotIn("station_music", await self.on_air())
        self.assertEqual((await self.client.get(self.url)).status, 404)
        self.master.write_bytes(self.body)
        self.master.chmod(0o644)
        self.assertEqual((await self.client.get(self.url)).status, 404)
        self.master.chmod(0o600)
        other = self.folder / "other.mp3"
        self.master.rename(other)
        self.master.symlink_to(other)
        self.assertEqual((await self.client.get(self.url)).status, 404)
        self.master.unlink()
        other.rename(self.master)
        self.assertEqual((await self.client.head(self.url)).status, 200)
        self.catalog.write_text("[]")
        self.assertEqual((await self.client.get(self.url)).status, 404)
        self.catalog.write_text("{")
        self.assertNotIn("station_music", await self.on_air())

    async def test_expired_segments_do_not_grant_music_before_the_next_tick(self):
        await self.air.tick()
        self.now += 191
        self.assertNotIn("station_music", await self.on_air())
        self.assertEqual((await self.client.get(self.url)).status, 404)
        self.assertEqual((await self.client.get("/track/" + LOCAL)).status, 404)


    async def test_reindex_or_replacing_a_path_does_not_silently_substitute_another_master(self):
        await self.air.tick()
        self.local.write_bytes(b"replacement")
        self.assertEqual((await self.client.get("/track/" + LOCAL)).status, 404)
        self.local.write_bytes(b"local-audio")
        self.store.upsert_track(track_id=LOCAL, source=TrackSource.LOCAL, artist="한 사람", title="첫차",
                                local_path=str(self.local), seconds=30)
        track = (await self.on_air())["track"]
        self.assertEqual([row["id"] for row in track["alternatives"]], ["ABCDEFGHIJK"])
        self.assertEqual((await self.client.get("/track/" + LOCAL)).status, 404)

    async def test_standalone_cue_authorizes_only_while_it_is_the_music_source(self):
        cue = self.hub.stage.cue("host-a", {"channel": "main", "mode": "audio", "title": "무대",
                                          "duration": 90, "apple_music": SONG[6:]})
        data = await (await self.client.get("/on-air?ch=main")).json()
        self.assertIsNone(data["playing"])
        self.assertEqual(data["stage"]["id"], cue["id"])
        self.assertEqual(data["stage"]["track"]["alternatives"][0]["id"], LOCAL)
        self.assertEqual(data["stage"]["station_music"]["audio_url"], self.url)
        self.assertEqual((await self.client.get(self.url)).status, 200)
        self.assertEqual((await self.client.get("/track/" + LOCAL)).status, 200)
        self.store.cancel_queued("main")
        await self.air.speak(actor="host-a", channel="main", text="공연이 시작됩니다.", consent=True)
        data = await (await self.client.get("/on-air?ch=main")).json()
        self.assertEqual(data["playing"]["kind"], "voice")
        self.assertNotIn("station_music", data["stage"])
        self.assertNotIn("track", data["stage"])
        self.assertEqual((await self.client.get(self.url)).status, 404)
        self.assertEqual((await self.client.get("/track/" + LOCAL)).status, 404)

    async def test_revoking_a_route_while_the_first_read_is_pending_prevents_publication(self):
        await self.air.tick()
        entered, release = asyncio.Event(), asyncio.Event()
        real = asyncio.to_thread

        async def hold_read(fn, *args, **kwargs):
            data = await real(fn, *args, **kwargs)
            if fn.__name__ == "_read_local":
                entered.set()
                await release.wait()
            return data

        with patch.object(radio_web.asyncio, "to_thread", side_effect=hold_read):
            async with asyncio.timeout(4):
                response = asyncio.ensure_future(self.client.get("/track/" + LOCAL))
                await entered.wait()
                self.store.finish_segment(self.seg["id"], SegmentStatus.SKIPPED, self.now)
                release.set()
                self.assertEqual((await response).status, 404)
