"""Same-recording alternatives and explicitly cleared station music at the HTTP boundary."""

import asyncio
import hashlib
import json
from pathlib import Path
import shutil
import subprocess
import sys
import tempfile
import unittest
from unittest.mock import patch

sys.path.insert(0, str(Path(__file__).resolve().parent))
from test_radio_web import TestClient, TestServer, _load_script, radio_web, unused_port
from test_radio_station_in_ocaml import document
from radio_fixture import (APPLE_SONG as SONG, LOCAL_MASTER as LOCAL, RECORDINGS,
                           FakeVoice, MULTI_CHANNEL_TOML, _kst_ts, seed_request)
from air import AirEngine
from hub import BroadcastHub
from models import LiveConfig, PlaybackMode, SegmentKind, SegmentStatus, StationConfig, TrackSource, identity
from listening import MusicSlot, master_path, station_interval
from search import TrackSearcher
from song_rotation import used_in_rotation
from store import RadioStore


def read_settings(**tables) -> StationConfig:
    return StationConfig.from_toml(document(tables).encode())


class RecordingTests(unittest.TestCase):
    def test_fallback_excerpt_hours_require_a_nonnegative_integer(self):
        for hours in (0, 12):
            settings = read_settings(station={"fallback_excerpt_cooldown_hours": hours})
            self.assertEqual(settings.fallback_excerpt_cooldown_hours, hours)
        for value in (True, -1, 0.5, "12"):
            with self.subTest(value=value), self.assertRaises(ValueError):
                read_settings(station={"fallback_excerpt_cooldown_hours": value})

    def test_unavailable_embeds_must_be_video_ids(self):
        settings = read_settings(station={"unavailable_youtube_embeds": ["ABCDEFGHIJK"]})
        self.assertEqual(settings.unavailable_youtube_embeds, ("ABCDEFGHIJK",))
        for values in ("ABCDEFGHIJK", ["/watch?v=ABCDEFGHIJK"], [123], ["abc"], ["apple:112244"]):
            with self.subTest(values=values), self.assertRaises(ValueError):
                read_settings(station={"unavailable_youtube_embeds": values})
        # TOML has no null value, so the entire document must be refused.
        with self.assertRaises(ValueError):
            StationConfig.from_toml(b'[station]\nunavailable_youtube_embeds = [null]\n')

    def test_require_unambiguous_canonical_ids(self):
        for entries in ([SONG], [SONG, SONG], [SONG, "/tmp/private.mp3"], [SONG, "https://example.org"]):
            with self.subTest(entries=entries), self.assertRaises(ValueError):
                read_settings(recordings=[{"tracks": entries}])
        local = {"tracks": [LOCAL, SONG]}
        with self.assertRaises(ValueError):
            read_settings(recordings=[local])
        pinned = {**local, "local_sha256": {LOCAL: hashlib.sha256(b"local-audio").hexdigest()}}
        alternate = {"tracks": [SONG, "ABCDEFGHIJK"]}
        for group in (pinned, alternate):
            recording, = read_settings(recordings=[group]).recordings
            self.assertEqual(recording.tracks, tuple(group["tracks"]))
        for first in (local, pinned):
            with self.subTest(first=first), self.assertRaises(ValueError):
                read_settings(recordings=[first, alternate])

    @unittest.skipUnless(shutil.which("ffmpeg") and shutil.which("ffprobe"), "requires audio tools")
    def test_staging_uses_only_approved_masters_and_keeps_live_catalogs(self):
        builder = _load_script("prepare-radio-breaks.py")
        with tempfile.TemporaryDirectory() as tmp:
            root = Path(tmp)
            (root / "station.toml").write_text('[station]\nlanguage="ko"\n')
            folder = builder.directory(root / "intervals")
            cache = builder.directory(builder.directory(root / "station-breaks") / "announcements")
            current = (folder / "catalog.json", root / "station-breaks.json", root / "station-breaks.next.json")
            for p in current:
                p.write_bytes(b"approved")
            def tone(frequency, duration):
                return subprocess.check_output([
                    "ffmpeg", "-nostdin", "-v", "error", "-f", "lavfi", "-i",
                    f"sine=frequency={frequency}:duration={duration}", "-f", "mp3", "pipe:1",
                ])
            source = tone(440, 5)
            digest = hashlib.sha256(source).hexdigest()
            master = folder / (digest + ".mp3")
            master.write_bytes(source)
            master.chmod(0o600)
            notice = "방송국 연주곡 첫눈입니다."
            key = "break:" + hashlib.sha256(notice.encode()).hexdigest()
            intro = cache / (identity("radio-voice-v3", "station", key, "ko", notice) + ".mp3")
            intro.write_bytes(tone(880, 1))
            row = dict(kind="original", title="첫눈", notice=notice, original_sha256=digest,
                       station_owned=True, excerpt_seconds=3, months=[12], channels=["main"])
            plan = root / "plan.json"
            def stage(mode, **overrides):
                plan.write_text(json.dumps([dict(kind="bumper", title="ID", notice="ID"), {**row, **overrides}]))
                plan.chmod(0o600)
                with patch.object(sys, "argv", ["prepare", "--data-dir", tmp, "--plan", str(plan),
                                               "--stage-listener-music", mode]):
                    asyncio.run(builder.main())
            candidate = folder / "catalog.next.json"
            stamped = None
            for mode in ("manual", "automatic"):
                stage(mode)
                record, = json.loads(candidate.read_bytes())
                self.assertEqual((record["key"], record["months"], record["channels"]), (digest, [12], ["main"]))
                self.assertIs(record["manual_only"], mode == "manual")
                path = master_path(folder, record["digest"], True)
                self.assertEqual(list(folder.glob("*.mp3")), [master])
                self.assertIsNone(builder.VoiceSynthesizer(cache, bgm_dirs=[path.parent])._pick_bgm("jazz"))
                if stamped:
                    self.assertEqual((path.stat().st_ino, path.stat().st_ctime_ns), stamped)
                stamped = (path.stat().st_ino, path.stat().st_ctime_ns)
                audio = path.read_bytes()
                self.assertEqual(record["digest"], hashlib.sha256(audio).hexdigest())
                self.assertAlmostEqual(record["music_after"], 1, delta=0.15)
                self.assertAlmostEqual(record["seconds"], 6, delta=0.2)
                self.assertEqual(record["seconds"], len(audio) / 16_000)
                self.assertEqual(candidate.stat().st_mode & 0o777, 0o600)
            # The full listener master can outlast the ten-minute station spot limit.
            # Reuse the actual headerless CBR frames to avoid encoding ten minutes here.
            full_song = audio * (int(600 / record["seconds"]) + 1)
            with patch.object(builder, "announced_master", return_value=full_song):
                stage("manual")
            long_record, = json.loads(candidate.read_bytes())
            self.assertGreater(long_record["seconds"], 600)
            self.assertEqual(long_record["seconds"], len(full_song) / 16_000)
            self.assertIsNone(builder.probe_audio_duration(
                "ffmpeg", master_path(folder, long_record["digest"], True)))
            saved = candidate.read_bytes()
            path.write_bytes(b"corrupt")
            with self.assertRaisesRegex(ValueError, "differs from its digest"):
                stage("manual")
            with self.assertRaisesRegex(ValueError, "station-owned"):
                stage("manual", station_owned=1)
            master.write_bytes(b"changed")
            with self.assertRaisesRegex(ValueError, "differs"):
                stage("manual")
            self.assertEqual(candidate.read_bytes(), saved)
            self.assertTrue(all(p.read_bytes() == b"approved" for p in current))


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
        self.introduced = master_path(self.folder, self.digest, True)
        self.introduced.parent.mkdir(mode=0o700)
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

    @unittest.skipUnless(shutil.which("node"), "requires the browser player")
    async def test_host_candidates_match_automatic_before_a_station_substitute(self):
        from worker import RadioWorker

        search = TrackSearcher(self.store, music_dir=self.music, allow_youtube=False, allow_live_network=False)
        worker = RadioWorker(self.store, self.live, search, self.air, hub=self.hub)
        await self.air.tick()
        # Use the app's selection and its actual on-air payload. No Apple or Spotify session.
        choose = """
global.window = {};
global.document = {getElementById: () => null};
require(process.argv[1]);
const player = window.RadioListening, song = JSON.parse(process.argv[2]), sources = new Set();
let next;
do {
  next = player.choose(song, {apple: false, soloist: false});
  if (next.substitute || !next.connected) break;
  sources.add(next.track.source);
} while (player.failed());
console.log(JSON.stringify({sources: [...sources], fallback: next.substitute ? "interval" : next.provider}));
"""
        player = Path(__file__).resolve().parents[1] / "radio/site/listening.js"
        for config, expected, fallback in [
            (RECORDINGS, ["local", "youtube"], "interval"), ("", [], "interval"),
            # Invalid station data also closes the interval, leaving the provider's own embed.
            ("[[recordings", [], "apple_music"),
        ]:
            self.config_file.write_text(MULTI_CHANNEL_TOML + config)
            response = await worker.call("lane_operator", {
                "tool": "radio_search", "arguments": {"query": "첫차", "source": "catalog", "channel": "main"},
            })
            hits = response["structuredContent"]["result"]["tracks"]
            hit = next(row for row in hits if row["id"] == SONG)
            self.assertEqual(hit["auto_sources"], expected)
            self.assertNotIn(str(self.root), json.dumps(hits))
            current = await self.on_air()
            self.assertNotIn("auto_sources", current["track"])
            result = await asyncio.to_thread(subprocess.check_output,
                                             ["node", "-e", choose, player, json.dumps(current)], timeout=10)
            self.assertEqual(json.loads(result), {"sources": expected, "fallback": fallback})

    @unittest.skipUnless(shutil.which("node"), "requires the browser player")
    async def test_linked_recording_plays_on_apple_in_a_hidden_tab(self):
        # Server-resolved recording_links play on Apple Music as [[recordings]] do.
        self.config_file.write_text(MULTI_CHANNEL_TOML)
        self.store.finish_segment(self.seg["id"], SegmentStatus.CANCELLED, self.now)
        video = self.store.get_track("ZYXWVUTSRQP")
        self.store.enqueue_segment(kind=SegmentKind.TRACK, track_id=video["id"], duration=190, now=self.now)
        self.store.link_recordings("isrc:KRTEST000001", [video["id"], SONG], isrc="KRTEST000001", now=self.now)
        await self.air.tick()
        current = await self.on_air()
        self.assertEqual([t["id"] for t in current["track"]["alternatives"]], [SONG])
        choose = """
global.window = {};
global.document = {getElementById: () => null};
require(process.argv[1]);
const next = window.RadioListening.choose(JSON.parse(process.argv[2]),
  {apple: true, soloist: false, videoVisible: () => false});
console.log(JSON.stringify({provider: next.provider, id: next.track.id}));
"""
        player = Path(__file__).resolve().parents[1] / "radio/site/listening.js"
        result = await asyncio.to_thread(subprocess.check_output,
                                         ["node", "-e", choose, player, json.dumps(current)], timeout=10)
        self.assertEqual(json.loads(result), {"provider": "apple_music", "id": SONG})
        self.config_file.write_text("[[recordings")
        self.assertNotIn("alternatives", (await self.on_air())["track"])

    async def test_direct_local_playback_honors_the_declared_file_digest(self):
        self.store.finish_segment(self.seg["id"], SegmentStatus.CANCELLED, self.now)
        self.store.enqueue_segment(kind=SegmentKind.TRACK, track_id=LOCAL, duration=190, now=self.now)
        await self.air.tick()
        self.assertEqual((await self.on_air())["track"]["id"], LOCAL)
        url = "/track/" + LOCAL
        self.assertEqual((await self.client.get(url)).status, 200)
        self.local.write_bytes(b"other-audio")
        self.assertEqual((await self.client.get(url)).status, 404)
        self.config_file.write_text("[[recordings")
        self.assertEqual((await self.client.get(url)).status, 404)
        self.local.write_bytes(b"local-audio")
        self.assertEqual((await self.client.get(url)).status, 200)
        self.assertNotIn("alternatives", (await self.on_air())["track"])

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
        self.assertEqual((await self.client.get("/mixer.js")).status, 200)
        self.assertEqual(self.store.current_segment("main")["track_id"], SONG)
        self.store.set_mode(PlaybackMode.OFF)
        self.assertEqual((await self.client.get(self.url)).status, 404)
        self.store.set_mode(PlaybackMode.LIVE)
        self.store.finish_segment(self.seg["id"], SegmentStatus.SKIPPED, self.now)
        self.assertEqual((await self.client.get(self.url)).status, 404)
        self.assertEqual((await self.client.get(local_url)).status, 404)

    def selective(self):
        self.config_file.write_text(self.config_file.read_text().replace(
            "[station]", '[station]\nstation_music = "on_failure"\none_play_per_day = true', 1))
        self.live.reload_strict()
        self.master.rename(self.introduced)
        self.source = hashlib.sha256(b"original").hexdigest()
        self.approved, = json.loads(self.catalog.read_text())
        self.approved.update(key=self.source, music_after=5.5, manual_only=False)
        self.catalog.write_text(json.dumps([self.approved]))

    def reserve(self, song=None):
        song = song or self.seg
        intro = self.store.enqueue_segment(kind=SegmentKind.VOICE, speaker="station",
                                           text="다음 곡입니다.", duration=3, now=self.now - 3)
        started = self.store.start_segment(intro["id"], self.now - 3)
        self.store.attach_intro(song["id"], intro["id"])
        self.store.record_station_play(started, "reserve", None, self.now + 210)
        self.store.finish_segment(intro["id"], now=self.now)
        return self.store.start_segment(song["id"], self.now)

    def listener_promos(self):
        from station_breaks import Rotation, StationBreaks, StationClip
        clips = []
        hashes = []
        for title, kind, channels in (("Listening", "promo", ("main",)), ("Cinema", "promo", ("cinema",)),
                                      ("Booked", "campaign", ()), ("Music", "original", ())):
            data = (title + " recorded").encode() * 100
            digest = hashlib.sha256(data).hexdigest()
            hashes.append(digest)
            name = "station-" + digest + ".mp3"
            (self.store.audio_dir / name).write_bytes(data)
            clip = StationClip(title, title, name, 23.5, 2 if kind == "original" else None,
                               Rotation(kind, channels=channels, minute=30 if kind == "campaign" else None))
            clips.append(clip)
        self.air.breaks = StationBreaks(self.store.audio_dir, clips)
        self.config_file.write_text(self.config_file.read_text().replace(
            "[station]", "[station]\nlistener_promos = " + json.dumps(hashes), 1))
        self.live.reload_strict()
        return clips[0]

    def reviewed_original(self):
        self.selective()
        clip = self.listener_promos()
        db = self.store.db
        db.execute("UPDATE segments SET speaker='host-a' WHERE id=?", (self.seg["id"],))
        intro = self.store.enqueue_segment(kind=SegmentKind.VOICE, speaker="host-a",
                                           text="첫차의 이 버전을 비교합니다.", duration=3, now=self.now - 3)
        self.store.start_segment(intro["id"], self.now - 3)
        self.store.attach_intro(self.seg["id"], intro["id"])
        self.store.finish_segment(intro["id"], now=self.now)
        db.execute("""INSERT INTO radio_scripts(script_id, channel, author, programme, context_json, revision,
                        state, voice_segment_id, track_segment_id)
                      VALUES('desk','main','host-a','show','{}',2,'queued',?,?)""",
                   (intro["id"], self.seg["id"]))
        choice = {"recording": {"id": SONG}, "allow_station_music": False}
        for revision, approved in ((1, True), (2, False)):
            db.execute("""INSERT INTO radio_script_versions(script_id, revision, copy_json, submitted_at, reviewer, decision)
                          VALUES('desk',?,?,?,'editor','approve')""",
                       (revision, json.dumps({**choice, "allow_station_music": approved}), self.now - 10))
        self.store.start_segment(self.seg["id"], self.now)
        self.assertIs(self.store.listener_music_choice(self.seg["id"]), False)
        return clip, choice

    def offer_speech(self):
        self.config_file.write_text(self.config_file.read_text().replace(
            "[station]", "[station]\nlistener_promos_for_originals = true", 1))
        self.live.reload_strict()

    async def test_listener_promos_for_originals_use_only_cleared_speech(self):
        clip, _ = self.reviewed_original()
        default = self.config_file.read_text()
        before = await self.on_air()
        self.assertNotIn("station_fallback", before)
        self.assertNotIn("station_promos", before)
        self.offer_speech()
        live = await self.on_air()
        self.assertIsNone(live["station_fallback"])
        self.assertEqual(live["track"], before["track"])
        self.assertEqual(live["ends_at"], before["ends_at"])
        self.assertNotIn("station_music", live)
        feature, = live["station_promos"]
        self.assertEqual(feature["title"], clip.title)
        url = feature["audio_url"]
        response = await self.client.get(url, headers={"Range": "bytes=0-8"})
        self.assertEqual(response.status, 206)
        self.assertEqual(await response.read(), b"Listening")
        self.assertIs(self.store.listener_music_choice(live["id"]), False)
        self.assertEqual((await self.client.get(self.url)).status, 404)
        self.assertIsNone(self.store.listener_interval(live["id"]))
        self.config_file.write_text(default)
        self.live.reload_strict()
        self.assertEqual((await self.client.get(url)).status, 404)
        self.assertEqual(await self.on_air(), before)

    async def test_listener_promos_for_originals_close_previous_music_offer(self):
        self.reviewed_original()
        self.offer_speech()
        db = self.store.db
        db.execute("UPDATE radio_scripts SET revision=1")
        offered = (await self.on_air())["station_fallback"]["audio_url"]
        self.assertEqual((await self.client.head(offered)).status, 200)
        db.execute("UPDATE radio_scripts SET revision=2")
        self.assertIsNone((await self.on_air())["station_fallback"])
        self.assertEqual((await self.client.get(offered, headers={"Range": "bytes=1-19"})).status, 404)
        self.assertIsNone(self.store.listener_interval(self.seg["id"]))
        db.execute("UPDATE radio_scripts SET author='someone-else'")
        self.assertNotIn("station_promos", await self.on_air())

    async def test_listener_promos_for_originals_hide_a_missing_or_replaced_clip(self):
        clip, _ = self.reviewed_original()
        self.offer_speech()
        feature, = (await self.on_air())["station_promos"]
        file = self.store.audio_dir / clip.filename
        file.unlink()
        for missing in (True, False):
            if not missing:
                file.write_bytes(b"another clip")
            current = await self.on_air()
            self.assertNotIn("station_promos", current)
            self.assertNotIn("station_fallback", current)
            self.assertEqual((await self.client.get(feature["audio_url"])).status, 404)
            self.assertIsNone(self.store.listener_interval(self.seg["id"]))

    async def test_listener_promos_for_originals_recheck_approval_and_recording(self):
        _, choice = self.reviewed_original()
        self.offer_speech()
        feature, = (await self.on_air())["station_promos"]
        db = self.store.db
        for copy in ({"recording": {"id": SONG}}, {**choice, "allow_station_music": 0},
                     {**choice, "allow_station_music": "false"}, {**choice, "request_id": "received"},
                     {**choice, "recording": {"id": LOCAL}}):
            db.execute("UPDATE radio_script_versions SET copy_json=? WHERE revision=2", (json.dumps(copy),))
            self.assertNotIn("station_promos", await self.on_air())
            self.assertEqual((await self.client.get(feature["audio_url"])).status, 404)
        db.execute("UPDATE radio_script_versions SET copy_json=? WHERE revision=2", (json.dumps(choice),))
        self.assertEqual((await self.on_air())["station_promos"], [feature])
        for reviewer, decision in (("host-a", "approve"), ("editor", "revise")):
            db.execute("UPDATE radio_script_versions SET reviewer=?, decision=? WHERE revision=2", (reviewer, decision))
            self.assertNotIn("station_promos", await self.on_air())
            self.assertEqual((await self.client.get(feature["audio_url"])).status, 404)

    async def test_listener_promos_for_originals_preserve_request_and_slot_limits(self):
        self.reviewed_original()
        self.offer_speech()
        feature, = (await self.on_air())["station_promos"]
        request = seed_request(self.store, listener_name="손님", query_text="첫차", track_id=SONG, now=self.now)
        self.store.attach_listener_request(request["id"], self.seg)
        self.assertNotIn("station_promos", await self.on_air())
        self.assertEqual((await self.client.get(feature["audio_url"])).status, 404)
        self.now += 195
        self.store.finish_segment(self.seg["id"], now=self.now)
        self.reserve(self.store.enqueue_segment(kind=SegmentKind.TRACK, track_id=SONG, duration=190, now=self.now))
        self.assertNotEqual((await self.on_air())["station_promos"][0], feature)
        self.assertEqual((await self.client.get(feature["audio_url"])).status, 404)

    async def test_listener_promos_for_originals_require_real_station_opt_in(self):
        old = self.config_file.read_text()
        revision = self.live.station.revision
        for value in (1, "false", []):
            self.config_file.write_text(old.replace(
                "[station]", "[station]\nlistener_promos_for_originals = " + json.dumps(value), 1))
            with self.subTest(value=value), self.assertRaises(ValueError):
                self.live.reload_strict()
            self.assertEqual(self.live.station.revision, revision)
        self.config_file.write_text(old.replace("[station]", "[station]\nlistener_promos_for_originals = false", 1))
        self.live.reload_strict()
        self.assertEqual(self.live.station.revision, revision)

    async def test_listener_promos_match_channel_and_song_without_claiming_music(self):
        self.selective()
        original_config = self.config_file.read_text()
        clip = self.listener_promos()
        started = self.reserve()
        current = await self.on_air()
        feature, = current["station_promos"]
        self.assertEqual(feature["title"], "Listening")
        self.assertEqual(feature["seconds"], clip.duration)
        self.assertNotIn(clip.filename, json.dumps(current))
        url = feature["audio_url"]
        self.assertNotEqual(url, current["station_fallback"]["audio_url"])
        self.assertEqual((await self.client.get("/voice/" + clip.filename)).status, 404)
        resp = await self.client.get(url, headers={"Range": "bytes=0-8"})
        self.assertEqual(resp.status, 206)
        self.assertEqual(await resp.read(), b"Listening")
        self.assertIsNone(self.store.listener_interval(started["id"]))
        self.assertEqual(self.store.current_segment("main"), started)
        self.config_file.write_text(original_config)
        self.live.reload_strict()
        self.assertNotIn("station_promos", await self.on_air())
        self.assertEqual((await self.client.get(url)).status, 404)

    async def test_listener_promos_never_grant_an_unapproved_song_or_the_next_slot(self):
        self.selective()
        self.listener_promos()
        await self.air.tick()
        self.assertNotIn("station_promos", await self.on_air())
        self.store.finish_segment(self.seg["id"], now=self.now)
        self.catalog.write_text("[]")
        other = self.store.enqueue_segment(kind=SegmentKind.TRACK, track_id="ZYXWVUTSRQP", duration=190, now=self.now)
        self.reserve(other)
        active = await self.on_air()
        self.assertIsNone(active["station_fallback"])
        feature, = active["station_promos"]
        self.assertEqual((await self.client.get(feature["audio_url"])).status, 200)
        self.now += 195
        self.store.finish_segment(other["id"], now=self.now)
        self.reserve(self.store.enqueue_segment(kind=SegmentKind.TRACK, track_id=SONG, duration=190, now=self.now))
        self.assertNotEqual((await self.on_air())["station_promos"][0], feature)
        self.assertEqual((await self.client.get(feature["audio_url"])).status, 404)

    async def test_listener_promos_stop_on_reel_suspension_and_reject_a_replaced_file(self):
        self.selective()
        clip = self.listener_promos()
        self.reserve()
        feature, = (await self.on_air())["station_promos"]
        url = feature["audio_url"]
        self.air.breaks.suspended = True
        self.assertEqual((await self.client.get(url)).status, 404)
        self.air.breaks.suspended = False
        (self.store.audio_dir / clip.filename).write_bytes(b"unexpected")
        self.assertEqual((await self.client.get(url)).status, 404)
        self.assertIsNone(self.store.listener_interval(self.seg["id"]))

    async def test_listener_promos_recheck_the_live_slot_after_loading_an_approved_clip(self):
        self.selective()
        self.listener_promos()
        self.reserve()
        feature, = (await self.on_air())["station_promos"]
        read = radio_web._read_voice_safe

        def expire(*args, **kwargs):
            result = read(*args, **kwargs)
            self.now += 191
            return result

        with patch.object(radio_web, "_read_voice_safe", side_effect=expire):
            self.assertEqual((await self.client.get(feature["audio_url"])).status, 404)
        self.assertIsNone(self.store.listener_interval(self.seg["id"]))

    async def test_listener_promos_recheck_policy_and_rotation_when_the_old_file_is_still_present(self):
        self.selective()
        clip = self.listener_promos()
        self.reserve()
        feature, = (await self.on_air())["station_promos"]
        url = feature["audio_url"]
        with patch.object(self.store, "recent_notices", return_value={clip.filename}):
            self.assertNotIn("station_promos", await self.on_air())
            self.assertEqual((await self.client.get(url)).status, 404)
        self.config_file.write_text(self.config_file.read_text().replace('"on_failure"', 'false'))
        self.live.reload_strict()
        self.assertNotIn("station_promos", await self.on_air())
        self.assertEqual((await self.client.get(url)).status, 404)

    async def test_listener_promos_reject_titles_filenames_and_untyped_pins(self):
        old = self.config_file.read_text()
        revision = self.live.station.revision
        for value in (True, ["Old title"], [self.digest + ".mp3"], [23]):
            self.config_file.write_text(old.replace(
                "[station]", "[station]\nlistener_promos = " + json.dumps(value), 1))
            with self.subTest(value=value), self.assertRaises(ValueError):
                self.live.reload_strict()
            self.assertEqual(self.live.station.revision, revision)
        self.config_file.write_text(old.replace("[station]", "[station]\nlistener_promos = []", 1))
        self.live.reload_strict()
        self.assertEqual(self.live.station.revision, revision)

    async def test_listener_fallback_claims_only_on_selected_get_and_never_reschedules_the_host(self):
        self.selective()
        started = self.reserve()
        live = await self.on_air()
        self.assertNotIn("station_music", live)
        self.assertNotIn("announced_interval", live)
        alternative = live["station_fallback"]
        self.assertEqual(alternative["music_after"], 5.5)
        url = alternative["audio_url"]
        self.assertNotEqual(url, self.url)
        self.assertEqual((await self.client.get(self.url)).status, 404)
        self.assertEqual((await self.client.head(url)).status, 200)
        self.assertEqual((await self.client.get(url, headers={"Range": "bytes=999999-"})).status, 416)
        self.assertIsNone(self.store.listener_interval(live["id"]))
        a, b = await asyncio.gather(*(self.client.get(url, headers={"Range": "bytes=0-127"}) for _ in range(2)))
        for r in (a, b):
            self.assertEqual(r.status, 206)
            self.assertEqual(await r.read(), self.body[:128])
        self.assertEqual(self.store.listener_interval(live["id"]), (self.source, self.digest))
        self.assertIn(self.source, used_in_rotation(self.store, self.live.station, None, "main", self.now).originals)
        self.assertNotIn(self.source, used_in_rotation(self.store, self.live.station, None, "other", self.now).originals)
        self.assertEqual((await self.on_air())["station_fallback"], alternative)
        self.assertEqual(self.store.current_segment("main"), started)
        other = RadioStore(self.root / "state")
        try:
            self.assertEqual(other.listener_interval(live["id"]), (self.source, self.digest))
        finally:
            other.close()
        self.now += 190
        self.store.finish_segment(live["id"], now=self.now)
        song = self.store.enqueue_segment(kind=SegmentKind.TRACK, track_id="ZYXWVUTSRQP", duration=190, now=self.now)
        self.reserve(song)
        self.assertIsNone((await self.on_air())["station_fallback"])
        self.assertEqual((await self.client.get(url)).status, 404)

    async def test_listener_fallback_skips_a_station_original_even_with_a_different_edit(self):
        self.selective()
        clip = self.store.enqueue_segment(kind=SegmentKind.SPOT, speaker="station", duration=15,
                                          audio_file="short-edit.mp3", now=self.now - 30)
        started = self.store.start_segment(clip["id"], self.now - 30)
        self.store.record_station_play(started, "original", None, None, original_sha256=self.source)
        self.store.record_interlude(clip["id"], self.now - 26)
        self.store.finish_segment(clip["id"], now=self.now - 15)
        self.reserve()
        self.assertIsNone((await self.on_air())["station_fallback"])
        self.assertIsNone(self.store.listener_interval(self.seg["id"]))

    def excerpt(self, onset, *, signal=False):
        started = onset if signal else onset - 4
        clip = self.store.enqueue_segment(kind=SegmentKind.SPOT, speaker="station", duration=12,
                                          audio_file="air-edit.mp3", now=started)
        item = self.store.start_segment(clip["id"], started)
        self.store.record_station_play(item, "signal" if signal else "original", None, None,
                                       original_sha256=self.source)
        if not signal:
            self.store.record_interlude(item["id"], onset)
        self.store.finish_segment(item["id"], now=started + 12)

    def fallback_hours(self, hours=None):
        rules = "song_cooldown_hours = 30"
        if hours is not None:
            rules += f"\nfallback_excerpt_cooldown_hours = {hours}"
        self.config_file.write_text(self.config_file.read_text().replace("one_play_per_day = true", rules))
        self.live.reload_strict()

    async def test_only_listener_fallback_may_revisit_an_older_excerpt_at_its_first_note_deadline(self):
        self.selective()
        self.excerpt(self.now - 18 * 3600 + 1)
        self.reserve()
        config = self.config_file.read_text()
        self.fallback_hours()
        self.assertIsNone((await self.on_air())["station_fallback"])
        self.config_file.write_text(config)
        self.fallback_hours(18)
        self.assertIsNone((await self.on_air())["station_fallback"])
        self.now += 1
        fallback = (await self.on_air())["station_fallback"]
        self.assertIsNotNone(fallback)
        self.assertIsNone(self.store.listener_interval(self.seg["id"]))
        rotation = used_in_rotation(self.store, self.live.station, None, "main", self.now, include_today=True)
        self.assertIn(self.source, rotation.originals)
        self.assertIn("vault:" + self.source, rotation.catalog)
        self.assertEqual(await (await self.client.get(fallback["audio_url"])).read(), self.body)
        self.assertEqual(self.store.listener_interval(self.seg["id"]), (self.source, self.digest))
        self.store.finish_segment(self.seg["id"], now=self.now + 190)
        self.now += 24 * 3600
        self.reserve(self.store.enqueue_segment(kind=SegmentKind.TRACK, track_id="ZYXWVUTSRQP",
                                                 duration=190, now=self.now))
        self.assertIsNone((await self.on_air())["station_fallback"])

    async def test_shorter_fallback_rest_never_reuses_todays_excerpt_even_without_daily_song_limits(self):
        self.selective()
        self.fallback_hours(0)
        self.excerpt(self.now - 2 * 3600)
        self.reserve()
        self.assertIsNone((await self.on_air())["station_fallback"])

    async def test_a_signal_keeps_its_normal_rest_even_when_an_excerpt_is_eligible(self):
        self.selective()
        self.fallback_hours(12)
        self.excerpt(self.now - 21 * 3600)
        self.excerpt(self.now - 19 * 3600, signal=True)
        self.reserve()
        self.assertIsNone((await self.on_air())["station_fallback"])

    async def test_full_track_keeps_its_rest_after_a_short_station_edit(self):
        self.selective()
        self.fallback_hours(12)
        self.excerpt(self.now - 21 * 3600)
        started = self.now - 19 * 3600
        track = "vault:" + self.source
        self.store.upsert_track(track_id=track, source=TrackSource.VAULT, artist="하늘", title="첫눈", seconds=20)
        song = self.store.enqueue_segment(kind=SegmentKind.TRACK, track_id=track, duration=20, now=started)
        self.store.start_segment(song["id"], started)
        self.store.finish_segment(song["id"], now=started + 20)
        self.reserve()
        self.assertIsNone((await self.on_air())["station_fallback"])

    def two_fallbacks(self):
        self.selective()
        self.fallback_hours(12)
        self.excerpt(self.now - 18 * 3600)
        self.reserve()
        audio = b"X" * len(self.body)
        second = dict(self.approved, key="e" * 64, digest=hashlib.sha256(audio).hexdigest(), title="가을", music_after=10)
        file = master_path(self.folder, second["digest"], True)
        file.write_bytes(audio)
        file.chmod(0o600)
        self.catalog.write_text(json.dumps([self.approved, second]))
        return second, file

    async def test_fresh_approved_listener_master_precedes_an_eligible_old_excerpt(self):
        second, file = self.two_fallbacks()
        for index, rows in enumerate(([self.approved, second], [second, self.approved])):
            self.catalog.write_text(json.dumps(rows))
            if index:
                # Changing the approval file withdraws the first URL before a rescan.
                self.assertIsNone((await self.on_air()).get("station_fallback"))
            self.assertEqual((await self.on_air())["station_fallback"]["title"], second["title"])
        file.write_bytes(b"unavailable")
        self.assertIsNone((await self.on_air()).get("station_fallback"))
        old = (await self.on_air())["station_fallback"]
        self.assertEqual(old["title"], self.approved["title"])
        track = "vault:" + self.source
        self.store.upsert_track(track_id=track, source=TrackSource.VAULT, artist="하늘", title="첫눈", seconds=20)
        self.store.enqueue_segment(kind=SegmentKind.TRACK, track_id=track, duration=20, now=self.now)
        self.assertEqual((await self.client.get(old["audio_url"])).status, 404)
        self.assertIsNone(self.store.listener_interval(self.seg["id"]))

    async def test_late_listener_gets_a_fitting_credit_before_issue_then_keeps_the_range(self):
        fresh, _ = self.two_fallbacks()
        first = (await self.on_air())["station_fallback"]
        self.assertEqual(first["title"], fresh["title"])
        self.now += 180  # Ten seconds left, exactly the length of the first introduction.
        alt = (await self.on_air())["station_fallback"]
        self.assertEqual(alt["title"], self.approved["title"])
        self.assertEqual((await self.client.get(first["audio_url"])).status, 404)
        self.assertIsNone(self.store.listener_interval(self.seg["id"]))
        url = alt["audio_url"]
        self.assertEqual((await self.client.get(url, headers={"Range": "bytes=0-127"})).status, 206)
        self.now += 7
        self.assertEqual((await self.on_air())["station_fallback"], alt)
        self.assertEqual((await self.client.get(url, headers={"Range": "bytes=128-255"})).status, 206)

    async def test_recovered_fresh_recording_wins_before_first_listener_get(self):
        fresh, file = self.two_fallbacks()
        source = file.read_bytes()
        file.write_bytes(b"unavailable")
        old = (await self.on_air())["station_fallback"]
        self.assertEqual(old["title"], self.approved["title"])
        file.write_bytes(source)
        self.assertEqual((await self.client.get(old["audio_url"])).status, 404)
        self.assertIsNone(self.store.listener_interval(self.seg["id"]))
        self.assertEqual((await self.on_air())["station_fallback"]["title"], fresh["title"])

    async def test_a_slow_second_choice_get_does_not_hold_the_scheduled_song_snapshot(self):
        import threading
        fresh, file = self.two_fallbacks()
        source = file.read_bytes()
        file.write_bytes(b"unavailable")
        alt = (await self.on_air())["station_fallback"]
        loop = asyncio.get_running_loop()
        entered, release = asyncio.Event(), threading.Event()

        def rescan(*args):
            loop.call_soon_threadsafe(entered.set)
            if not release.wait(5):
                raise TimeoutError("Catalog did not resume")
            return station_interval(*args)

        with patch("listening.station_interval", rescan):
            task = asyncio.create_task(self.client.get(alt["audio_url"]))
            try:
                await asyncio.wait_for(entered.wait(), timeout=5)
                snap = await asyncio.wait_for(self.on_air(), timeout=2)
                self.assertEqual(snap["track"]["id"], SONG)
                self.assertEqual(snap["station_fallback"], alt)
                file.write_bytes(source)
            finally:
                release.set()
                result = await task
        self.assertEqual(result.status, 404)
        self.assertIsNone(self.store.listener_interval(self.seg["id"]))
        self.assertEqual((await self.on_air())["station_fallback"]["title"], fresh["title"])

    async def test_a_slow_snapshot_cannot_authorize_an_old_choice_or_restore_its_url(self):
        await self.slow_second_choice_snapshot(readable=True)

    async def test_a_failed_old_file_check_cannot_evict_a_recovered_choice(self):
        await self.slow_second_choice_snapshot(readable=False)

    async def slow_second_choice_snapshot(self, *, readable):
        import threading
        from listening import Interval
        fresh, file = self.two_fallbacks()
        source = file.read_bytes()
        file.write_bytes(b"unavailable")
        alt = (await self.on_air())["station_fallback"]
        read = Interval.read_slice
        loop = asyncio.get_running_loop()
        entered, release = asyncio.Event(), threading.Event()

        def delayed(item, start, end):
            if item.original == self.source and end == 0:
                loop.call_soon_threadsafe(entered.set)
                if not release.wait(5):
                    raise TimeoutError("Snapshot did not resume")
                if not readable:
                    return None
            return read(item, start, end)

        with patch.object(Interval, "read_slice", delayed):
            pending = asyncio.create_task(self.on_air())
            try:
                await asyncio.wait_for(entered.wait(), timeout=5)
                file.write_bytes(source)
                response = await asyncio.wait_for(self.client.get(alt["audio_url"]), timeout=2)
                self.assertEqual(response.status, 404)
                # The earlier snapshot still holds the old file. New callers
                # must use the fresh choice without joining that read.
                retry = await asyncio.wait_for(self.client.get(alt["audio_url"]), timeout=2)
                self.assertEqual(retry.status, 404)
                newer = await asyncio.wait_for(self.on_air(), timeout=2)
                self.assertEqual(newer["station_fallback"]["title"], fresh["title"])
            finally:
                release.set()
                pending_result = await pending
        self.assertIsNone(self.store.listener_interval(self.seg["id"]))
        self.assertEqual(pending_result["station_fallback"]["title"], fresh["title"])
        self.assertEqual((await self.on_air())["station_fallback"]["title"], fresh["title"])

    async def test_releasing_a_fresh_master_during_the_first_read_resets_the_second_choice(self):
        fresh, _ = self.two_fallbacks()
        tid = "vault:" + fresh["key"]
        self.store.upsert_track(track_id=tid, source=TrackSource.VAULT, artist="나무", title=fresh["title"], seconds=20)
        booked = self.store.enqueue_segment(kind=SegmentKind.TRACK, track_id=tid, duration=20, now=self.now)
        alt = (await self.on_air())["station_fallback"]
        self.assertEqual(alt["title"], self.approved["title"])
        result = await self.change_during_range(
            alt["audio_url"], lambda: self.store.finish_segment(booked["id"], SegmentStatus.CANCELLED, self.now))
        self.assertEqual(result.status, 404)
        self.assertIsNone(self.store.listener_interval(self.seg["id"]))
        self.assertEqual((await self.on_air())["station_fallback"]["title"], fresh["title"])

    async def test_fresh_file_restored_during_the_first_bytes_wins_before_issue(self):
        fresh, file = self.two_fallbacks()
        good = file.read_bytes()
        file.write_bytes(b"unavailable")
        alt = (await self.on_air())["station_fallback"]
        self.assertEqual(alt["title"], self.approved["title"])
        result = await self.change_during_range(alt["audio_url"], lambda: file.write_bytes(good))
        self.assertEqual(result.status, 404)
        self.assertIsNone(self.store.listener_interval(self.seg["id"]))
        self.assertEqual((await self.on_air())["station_fallback"]["title"], fresh["title"])

    async def test_cancelling_an_unrelated_booking_does_not_revoke_the_only_playable_choice(self):
        _, file = self.two_fallbacks()
        file.write_bytes(b"unavailable")
        other = "vault:" + "d" * 64
        self.store.upsert_track(track_id=other, source=TrackSource.VAULT, artist="나무", title="여름", seconds=20)
        booked = self.store.enqueue_segment(kind=SegmentKind.TRACK, track_id=other, duration=20, now=self.now)
        alt = (await self.on_air())["station_fallback"]
        result = await self.change_during_range(
            alt["audio_url"], lambda: self.store.finish_segment(booked["id"], SegmentStatus.CANCELLED, self.now))
        self.assertEqual(result.status, 206)
        self.assertEqual(await result.read(), self.body[:128])
        self.assertEqual(self.store.listener_interval(self.seg["id"]), (self.source, self.digest))

    async def test_listener_fallback_keeps_the_same_master_out_of_both_days_during_a_midnight_notice(self):
        self.selective()
        _, midnight = self.live.station.broadcast_day(self.now)
        self.now = midnight - 3
        self.reserve()
        url = (await self.on_air())["station_fallback"]["audio_url"]
        self.assertEqual(await (await self.client.get(url)).read(), self.body)
        self.now = midnight + 2
        # A new programme owns the clock after midnight. It cannot use the old URL.
        self.assertIsNone(await self.on_air())
        self.assertEqual((await self.client.get(url)).status, 404)
        for at in (midnight - 1, midnight + 1, midnight + 3600):
            used = used_in_rotation(self.store, self.live.station, None, "main", at)
            self.assertIn(self.source, used.originals)
        next_day = used_in_rotation(self.store, self.live.station, None, "main", midnight + 86400)
        self.assertNotIn(self.source, next_day.originals)

    async def test_listener_fallback_drops_a_late_join_before_the_first_get(self):
        self.selective()
        self.reserve()
        url = (await self.on_air())["station_fallback"]["audio_url"]
        self.now += 185
        self.assertEqual((await self.client.get(url)).status, 404)
        self.assertIsNone(self.store.listener_interval(self.seg["id"]))

    async def test_listener_fallback_revalidates_station_policy_before_charging_a_slot(self):
        self.selective()
        self.reserve()
        url = (await self.on_air())["station_fallback"]["audio_url"]
        for off in ("false", "true"):
            self.config_file.write_text(self.config_file.read_text().replace('"on_failure"', off))
            self.live.reload_strict()
            self.assertEqual((await self.client.get(url)).status, 404)
            self.config_file.write_text(self.config_file.read_text().replace("station_music = " + off,
                                                                           'station_music = "on_failure"'))
            self.live.reload_strict()
        self.assertIsNone(self.store.listener_interval(self.seg["id"]))

    async def test_listener_fallback_urls_cannot_move_to_a_later_slot_even_if_nobody_listened(self):
        self.selective()
        self.reserve()
        first = (await self.on_air())["station_fallback"]
        self.now += 190
        self.store.finish_segment(self.seg["id"], now=self.now)
        new = self.store.enqueue_segment(kind=SegmentKind.TRACK, track_id="ZYXWVUTSRQP", duration=190, now=self.now)
        self.reserve(new)
        second = (await self.on_air())["station_fallback"]
        self.assertNotEqual(second["audio_url"], first["audio_url"])
        self.assertEqual((await self.client.get(first["audio_url"])).status, 404)
        self.assertIsNone(self.store.listener_interval(new["id"]))
        self.assertEqual(await (await self.client.get(second["audio_url"])).read(), self.body)

    async def test_listener_fallback_later_listener_on_continuous_channel_counts_on_the_new_day(self):
        self.selective()
        config = self.config_file.read_text()
        a = config.index("  [[channels.shows]]")
        b = config.index("[[channels]]", a + 3)
        self.config_file.write_text(config[:a] + config[b:])
        self.live.reload_strict()
        _, midnight = self.live.station.broadcast_day(self.now)
        self.now = midnight - 60
        self.reserve()
        url = (await self.on_air())["station_fallback"]["audio_url"]
        self.assertEqual(await (await self.client.get(url)).read(), self.body)
        self.now = midnight + 4
        self.assertNotIn(self.source, used_in_rotation(self.store, self.live.station, None, "main", self.now).originals)
        self.assertEqual(await (await self.client.get(url)).read(), self.body)
        self.assertIn(self.source, used_in_rotation(self.store, self.live.station, None, "main", self.now).originals)
        self.assertEqual(self.store.db.execute("SELECT count(*) FROM listener_intervals").fetchone()[0], 1)

    async def test_listener_fallback_cannot_return_as_a_break_after_a_short_cooldown(self):
        self.selective()
        self.config_file.write_text(self.config_file.read_text().replace(
            "one_play_per_day = true", "song_cooldown_hours = 1"))
        self.live.reload_strict()
        self.reserve()
        url = (await self.on_air())["station_fallback"]["audio_url"]
        self.assertEqual(await (await self.client.get(url)).read(), self.body)
        used = used_in_rotation(self.store, self.live.station, None, "main", self.now + 7200)
        self.assertIn(self.source, used.originals)

    async def test_listener_fallback_checks_the_day_of_each_first_note(self):
        from station_breaks import Rotation, StationBreaks, StationClip

        self.selective()
        config = self.config_file.read_text()
        first = config.index("  [[channels.shows]]")
        config = config[:first] + config[config.index("[[channels]]", first + 3):]
        self.config_file.write_text(config)
        self.live.reload_strict()
        self.reserve()
        url = (await self.on_air())["station_fallback"]["audio_url"]
        self.assertEqual((await self.client.get(url)).status, 200)
        self.store.finish_segment(self.seg["id"], now=self.now + 190)
        _, midnight = self.live.station.broadcast_day(self.now)
        self.now = midnight - 7

        def pick(hours, *, late_first):
            self.config_file.write_text(config.replace("one_play_per_day = true", f"song_cooldown_hours = {hours}"))
            self.live.reload_strict()
            st = self.live.station
            ch = st.channel("main")
            notice = StationClip("Notice", "News", "station-notice.mp3", 8, None)
            early = StationClip("Early", "Intro", "station-early.mp3", 37, 4, Rotation("original"),
                                self.source if late_first else "b" * 64)
            late = StationClip("Late", "Intro", "station-late.mp3", 42, 9, Rotation("original"),
                               "b" * 64 if late_first else self.source)
            clips = [notice, late, early] if late_first else [notice, early, late]
            for clip in clips:
                (self.store.audio_dir / clip.filename).write_bytes(b"ID3EXAMPLE")
            reel = StationBreaks(self.store.audio_dir, clips)
            return self.air._select_station_break(
                reel, ch, st, self.now, midnight, None, programme=self.air._programme_key(ch, self.now),
                pending_request=False, preferred=clips[-1], missed_answer=True,
            ).title

        # 23:59:57 is still reserved. 00:00:02 is clear unless the longer cooldown applies.
        self.assertEqual(pick(1, late_first=True), "Late")
        self.assertEqual(pick(1, late_first=False), "Late")
        self.assertEqual(pick(0, late_first=False), "Late")
        self.assertEqual(pick(24, late_first=False), "Early")

    async def test_listener_fallback_slow_master_recheck_can_finish_for_a_new_listener(self):
        import time
        from listening import Interval
        self.selective()
        self.reserve()
        first = (await self.on_air())["station_fallback"]
        read = Interval.read_slice

        def slow(interval, start, end):
            time.sleep(0.25)
            return read(interval, start, end)

        with patch.object(Interval, "read_slice", slow):
            self.assertEqual((await self.on_air()).get("station_fallback"), first)
            self.catalog.write_text("[]")
            self.assertIsNone((await self.on_air()).get("station_fallback"))

    async def rebook_issued_master_after_midnight(self):
        config = self.config_file.read_text()
        a = config.index("  [[channels.shows]]")
        b = config.index("[[channels]]", a + 3)
        self.config_file.write_text(config[:a] + config[b:])
        self.live.reload_strict()
        _, midnight = self.live.station.broadcast_day(self.now)
        self.now = midnight - 60
        self.reserve()
        current = await self.on_air()
        url = current["station_fallback"]["audio_url"]
        self.assertEqual(await (await self.client.get(url)).read(), self.body)
        self.now = midnight + 4
        tid = f"vault:{self.source}"
        self.store.upsert_track(track_id=tid, source=TrackSource.VAULT, artist="하늘", title="첫눈", seconds=20)
        request = seed_request(self.store, listener_name="손님", query_text="첫눈", track_id=tid, now=self.now)

        def book():
            song = self.store.enqueue_segment(kind=SegmentKind.TRACK, track_id=tid, duration=20, now=self.now)
            self.store.attach_listener_request(request["id"], song)

        self.assertEqual((await self.change_during_range(url, book)).status, 404)
        self.assertEqual((await self.client.get(url)).status, 404)
        self.assertNotIn(self.source, used_in_rotation(self.store, self.live.station, None, "main", self.now).originals)
        self.assertEqual(self.store.get_listener_request(request["id"])["status"], "pending")
        return current

    async def test_listener_fallback_cannot_reissue_over_a_new_day_booking(self):
        self.selective()
        await self.rebook_issued_master_after_midnight()
        current = await self.on_air()
        self.assertNotIn("station_fallback", current)
        self.assertNotIn("station_promos", current)

    async def test_listener_promos_survive_a_booking_but_not_withdrawal(self):
        self.selective()
        self.listener_promos()
        before = await self.rebook_issued_master_after_midnight()
        promo, = before["station_promos"]
        after = await self.on_air()
        self.assertEqual(after["id"], before["id"])
        self.assertIsNone(after["station_fallback"])
        self.assertEqual(after["station_promos"], [promo])
        self.assertEqual((await self.client.get(promo["audio_url"])).status, 200)
        self.air.breaks.suspended = True
        self.assertNotIn("station_promos", await self.on_air())
        self.assertEqual((await self.client.get(promo["audio_url"])).status, 404)

    async def test_listener_fallback_revoke_returns_before_a_cold_rescan(self):
        import threading
        release = threading.Event()
        self.selective()
        self.reserve()
        self.assertTrue((await self.on_air())["station_fallback"])
        self.catalog.write_text("[]")

        def slow(*_):
            release.wait(4)
            return None

        with patch("listening.station_interval", slow):
            try:
                row = await asyncio.wait_for(self.on_air(), timeout=1.5)
                self.assertIsNone(row.get("station_fallback"))
            finally:
                release.set()

    async def change_during_range(self, url, change):
        import threading
        from listening import Interval
        read = Interval.read_slice
        loop = asyncio.get_running_loop()
        entered = asyncio.Event()
        release = threading.Event()

        def delayed(item, start, end):
            if end == 127:
                loop.call_soon_threadsafe(entered.set)
                if not release.wait(5):
                    raise TimeoutError("Range read did not resume")
            return read(item, start, end)

        with patch.object(Interval, "read_slice", delayed):
            task = asyncio.create_task(self.client.get(url, headers={"Range": "bytes=0-127"}))
            try:
                await asyncio.wait_for(entered.wait(), timeout=5)
                change()
            finally:
                release.set()
            return await task

    async def during_fallback_get(self, *, same):
        self.selective()
        self.reserve()
        url = (await self.on_air())["station_fallback"]["audio_url"]

        def book():
            source = self.source if same else "d" * 64
            tid = f"vault:{source}"
            self.store.upsert_track(track_id=tid, source=TrackSource.VAULT, artist="하늘", title="비", seconds=20)
            self.store.enqueue_segment(kind=SegmentKind.TRACK, track_id=tid, duration=20, now=self.now)

        return await self.change_during_range(url, book)

    async def test_listener_fallback_unrelated_booking_does_not_break_the_first_read(self):
        r = await self.during_fallback_get(same=False)
        self.assertEqual(r.status, 206)
        self.assertEqual(await r.read(), self.body[:128])
        self.assertEqual(self.store.listener_interval(self.seg["id"]), (self.source, self.digest))

    async def test_listener_fallback_matching_booking_wins_during_the_first_read(self):
        r = await self.during_fallback_get(same=True)
        self.assertEqual(r.status, 404)
        self.assertIsNone(self.store.listener_interval(self.seg["id"]))

    async def test_listener_fallback_never_grants_an_already_played_request(self):
        self.selective()
        req = seed_request(self.store, listener_name="손님", query_text="첫차", track_id=SONG, now=self.now)
        self.store.attach_listener_request(req["id"], self.seg)
        self.reserve()
        self.assertEqual(self.store.get_listener_request(req["id"])["status"], "played")
        self.assertNotIn("station_fallback", await self.on_air())
        self.assertIsNone(self.store.listener_music_choice(self.seg["id"]))

    async def test_listener_fallback_unmarked_track_has_original_routes_only(self):
        self.selective()
        await self.air.tick()
        live = await self.on_air()
        self.assertEqual(live["track"]["id"], SONG)
        self.assertTrue(live["track"]["alternatives"])
        self.assertTrue({"station_music", "station_fallback", "announced_interval"}.isdisjoint(live))
        self.assertEqual((await self.client.get(self.url)).status, 404)

    async def test_listener_fallback_excludes_unannounced_manual_and_unidentified_masters(self):
        self.selective()
        self.reserve()
        for change in ({"key": "original"}, {"manual_only": True}, {"music_after": 0},
                       {"months": [12]}, {"channels": ["another"]}):
            self.catalog.write_text(json.dumps([{**self.approved, **change}]))
            self.assertIsNone((await self.on_air())["station_fallback"])
        self.catalog.write_text(json.dumps([self.approved]))
        url = (await self.on_air())["station_fallback"]["audio_url"]
        self.catalog.write_text("[]")
        self.assertEqual((await self.client.get(url)).status, 404)
        self.assertIsNone(self.store.listener_interval(self.seg["id"]))

    async def test_listener_fallback_cannot_replace_its_announcement_after_revoke_or_restart(self):
        self.selective()
        self.reserve()
        url = (await self.on_air())["station_fallback"]["audio_url"]
        self.assertEqual(await (await self.client.get(url)).read(), self.body)
        other = b"b" * len(self.body)
        digest = hashlib.sha256(other).hexdigest()
        f = master_path(self.folder, digest, True)
        f.write_bytes(other)
        f.chmod(0o600)
        self.catalog.write_text(json.dumps([{**self.approved, "digest": digest}]))
        self.assertIsNone((await self.on_air())["station_fallback"])
        self.assertEqual((await self.client.get(url)).status, 404)

    async def test_announced_original_obeys_station_month_channel_and_whole_song_window(self):
        await self.air.tick()
        row, = json.loads(self.catalog.read_text())
        row.update(music_after=5.5, manual_only=True, months=[6], channels=["main"],
                   starts_at="2026-06-15T15:05:00+09:00", ends_at="2026-06-15T15:08:10+09:00")
        self.catalog.write_text(json.dumps([row]))
        self.assertNotIn("announced_interval", await self.on_air())
        self.master.rename(self.introduced)
        current = await self.on_air()
        self.assertNotIn("station_music", current)  # Old clients cannot honour manual selection.
        announced = current["announced_interval"]
        self.assertEqual(announced["music_after"], 5.5)
        self.assertTrue(announced["manual_only"])
        self.assertEqual((await self.client.get(self.url)).status, 200)
        self.now += 18
        self.assertEqual((await self.on_air())["announced_interval"], announced)
        for rule in ({"months": [12]}, {"channels": ["cinema"]}, {"months": [True]},
                     {"starts_at": "2026-06-15T15:05:01+09:00"}, {"ends_at": "2026-06-15T15:08:09+09:00"},
                     {"music_after": 0}, {"music_after": 20}, {"music_after": "5.5"},
                     {"manual_only": 0}, {"minute": 30}, {"kind": "ad"}):
            with self.subTest(rule=rule):
                self.catalog.write_text(json.dumps([{**row, **rule}]))
                self.assertNotIn("announced_interval", await self.on_air())
                self.assertEqual((await self.client.get(self.url)).status, 404)
        self.assertEqual(self.store.current_segment("main")["track_id"], SONG)

    async def test_listeners_share_a_channel_rotation_without_replacing_the_requested_track(self):
        self.master.rename(self.introduced)
        row, = json.loads(self.catalog.read_text())
        row.update(music_after=4, manual_only=False, months=[6], channels=["main"])
        pool = [row]
        for title in ("바닷길", "그늘"):
            audio = (title.encode() + self.body)[:len(self.body)]
            digest = hashlib.sha256(audio).hexdigest()
            path = master_path(self.folder, digest, True)
            path.write_bytes(audio)
            path.chmod(0o600)
            pool.append({**row, "key": title, "title": title, "digest": digest})
        # A repeated entry or an ineligible seasonal release must not take a turn.
        self.catalog.write_text(json.dumps([*pool, row, {**row, "months": [7], "title": "7월"}]))
        offered = []
        for i in range(7):
            seg = self.store.enqueue_segment(kind=SegmentKind.TRACK, track_id=SONG, duration=190,
                                             now=self.now, seg_id=f"request-{i}") if i else self.seg
            self.store.start_segment(seg["id"], self.now)
            current = await self.on_air()
            self.assertEqual((current["id"], current["track"]["id"]), (seg["id"], SONG))
            choice = current["announced_interval"]
            self.assertEqual(choice["music_after"], 4)
            self.assertEqual((await self.on_air())["announced_interval"], choice)
            url = choice["audio_url"]
            self.assertEqual((await self.client.get(url, headers={"Range": "bytes=0-5"})).status, 206)
            if offered:
                self.assertEqual((await self.client.get(offered[-1])).status, 404)
            offered.append(url)
            self.now += 190
            self.store.finish_segment(seg["id"], now=self.now)
        self.assertEqual(len(set(offered[:3])), 3)
        self.assertEqual(offered[:-3], offered[3:])

    async def test_unplayable_masters_do_not_take_turns_or_displace_valid_music(self):
        self.master.rename(self.introduced)
        row, = json.loads(self.catalog.read_text())
        row.update(music_after=4, manual_only=False, months=[6], channels=["main"])
        b, c = (bytes([n]) * len(self.body) for n in (42, 86))
        middle = {**row, "title": "둘", "digest": hashlib.sha256(b).hexdigest()}
        last = {**row, "title": "셋", "digest": hashlib.sha256(c).hexdigest()}
        missing = master_path(self.folder, middle["digest"], True)
        other = master_path(self.folder, last["digest"], True)
        other.write_bytes(c)
        other.chmod(0o600)
        self.catalog.write_text(json.dumps([row, middle, last]))
        await self.air.tick()

        async def rotate():
            titles = []
            for _ in range(4):
                current = await self.on_air()
                shown = current["announced_interval"]
                titles.append(shown["title"])
                resp = await self.client.get(shown["audio_url"], headers={"Range": "bytes=0-1"})
                self.assertEqual(await resp.read(), self.body[:2] if shown["title"] == row["title"] else c[:2])
                self.now += 190
                self.store.finish_segment(current["id"], now=self.now)
                nxt = self.store.enqueue_segment(kind=SegmentKind.TRACK, track_id=SONG, duration=190, now=self.now)
                self.store.start_segment(nxt["id"], self.now)
            self.assertEqual(set(titles[:2]), {row["title"], last["title"]})
            self.assertEqual(titles[2:], titles[:2])

        with self.subTest(reason="missing"):
            await rotate()
        missing.write_bytes(c)
        missing.chmod(0o600)
        with self.subTest(reason="wrong digest, same size"):
            await rotate()
        missing.write_bytes(b)
        self.catalog.write_text(json.dumps([row, {**middle, "seconds": 19}, last]))
        with self.subTest(reason="wrong duration"):
            await rotate()
        self.catalog.write_text(json.dumps([row, middle, last]))
        slots = [MusicSlot("main", str(i), self.now, self.now + 190, self.live.station.tz(), i)
                 for i in (1, 2, 3)]
        opened = [station_interval(self.root, slot).title for slot in slots]
        self.assertEqual(set(opened), {row["title"], middle["title"], last["title"]})
        # A repaired master can later change again without changing its length.
        missing.write_bytes(c)
        self.assertEqual({station_interval(self.root, slot).title for slot in slots},
                         {row["title"], last["title"]})

    async def test_withdrawal_during_the_rotation_scan_does_not_advertise_a_stale_url(self):
        import listening
        a, = json.loads(self.catalog.read_text())
        other = b"0" * len(self.body)
        b = {**a, "digest": hashlib.sha256(other).hexdigest(), "title": "둘"}
        second = master_path(self.folder, b["digest"], False)
        second.write_bytes(other)
        second.chmod(0o600)
        catalog = json.dumps([a, b])
        self.catalog.write_text(catalog)
        await self.air.tick()
        slot = MusicSlot("main", self.seg["id"], self.now, self.now + 190,
                         self.live.station.tz(), self.store.interval_rotation("main"))
        first = station_interval(self.root, slot).public()["audio_url"]
        original = listening._verified
        for withdrawal in ("approval", "file"):
            def withdraw(path, digest, stamp):
                valid = original(path, digest, stamp)
                if path == second:
                    if withdrawal == "approval":
                        self.catalog.write_text("[]")
                    else:
                        (self.folder / first.rsplit("/", 1)[-1]).unlink()
                return valid

            self.catalog.write_text(catalog)
            with self.subTest(withdrawal=withdrawal), patch.object(listening, "_verified", withdraw):
                self.assertNotIn("station_music", await self.on_air())
            self.assertEqual((await self.client.get(first)).status, 404)

    async def test_two_receivers_share_cold_validation_and_can_still_tune_in(self):
        from aiohttp import ClientSession
        import listening
        import threading

        await self.air.tick()
        public = unused_port()
        local = unused_port()
        while local == public:
            local = unused_port()
        urls = [f"http://127.0.0.1:{port}" for port in (public, local)]
        search = TrackSearcher(self.store, music_dir=self.music, allow_youtube=False)
        close = await radio_web.start_web_servers(
            self.store, self.live, search, self.air, origin=urls[0], port=public, local_port=local,
        )
        self.addAsyncCleanup(close)
        ready = asyncio.Event()
        notices = []

        def cue(channel, reason, category, data):
            if reason == "interval_ready":
                notices.append(channel)
                ready.set()

        self.air.add_change_listener(cue)
        self.addCleanup(self.air.remove_change_listener, cue)
        release = threading.Event()
        resolver = listening.station_interval

        def cold(*args):
            if not release.wait(timeout=5):
                raise TimeoutError("a cold optional master blocked the scheduled track")
            return resolver(*args)

        async with ClientSession() as client:
            async def read(url):
                async with client.get(url + "/on-air?ch=main") as resp:
                    self.assertEqual(resp.status, 200)
                    return (await resp.json())["playing"]

            try:
                with patch.object(listening, "station_interval", side_effect=cold) as scan:
                    current = await asyncio.gather(*(read(url) for url in urls * 2))
                    self.assertEqual(scan.call_count, 1)
                    for row in current:
                        self.assertEqual(row["track"]["id"], SONG)
                        self.assertIs(row.get("station_music_pending"), True)
                        self.assertNotIn("station_music", row)
                    async with client.get(urls[0] + "/track/" + LOCAL, headers={"Range": "bytes=0-4"}) as part:
                        self.assertEqual(part.status, 206)
                        self.assertEqual(await part.read(), b"local")
                    release.set()
                    await asyncio.wait_for(ready.wait(), 5)
                    # A second full scan would miss the on-air deadline again.
                    release.clear()
                    for url in urls:
                        resolved = await read(url)
                        self.assertNotIn("station_music_pending", resolved)
                        self.assertEqual(resolved["station_music"]["audio_url"], self.url)
            finally:
                release.set()
            self.assertEqual(notices, ["main"])
            self.catalog.write_text("[]")
            for url in urls:
                self.assertNotIn("station_music", await read(url))

    async def test_slow_empty_catalog_releases_an_external_fallback_once(self):
        import listening
        import threading

        self.store.start_segment(self.seg["id"], self.now)
        release = threading.Event()
        ready = asyncio.Event()
        notices = []

        def observe(channel, reason, category, data):
            if reason == "interval_ready":
                notices.append(channel)
                ready.set()

        def unavailable(*args):
            if not release.wait(timeout=5):
                raise TimeoutError("catalog scan did not finish")
            return None

        self.air.add_change_listener(observe)
        self.addCleanup(self.air.remove_change_listener, observe)
        with patch.object(listening, "station_interval", side_effect=unavailable):
            try:
                self.assertIs((await self.on_air()).get("station_music_pending"), True)
                release.set()
                await asyncio.wait_for(ready.wait(), 5)
                # Another slow scan of the same empty pool must not defer
                # the fallback again or generate a loop of readiness events.
                release.clear()
                current = await self.on_air()
                self.assertNotIn("station_music_pending", current)
                self.assertNotIn("station_music", current)
                self.assertEqual(current["track"]["id"], SONG)
            finally:
                release.set()
            await self.on_air()
        self.assertEqual(notices, ["main"])
        self.assertEqual((await self.on_air())["station_music"]["audio_url"], self.url)

    async def test_rollover_uses_the_new_song_after_a_second_listener_has_already_checked_it(self):
        import listening

        self.store.start_segment(self.seg["id"], self.now)
        select = listening.IntervalChecks.select

        async def rollover(checks, folder, slot, **options):
            choice = await select(checks, folder, slot, **options)
            if slot.id == self.seg["id"]:
                self.now += 190
                self.store.finish_segment(slot.id, now=self.now)
                song = self.store.enqueue_segment(kind=SegmentKind.TRACK, track_id=SONG,
                                                  duration=190, now=self.now)
                self.store.start_segment(song["id"], self.now)
                second.append(await self.on_air())
            return choice

        second = []
        with patch.object(listening.IntervalChecks, "select", rollover):
            first = await self.on_air()
        self.assertEqual(first["id"], second[0]["id"])
        self.assertEqual(first["station_music"], second[0]["station_music"])
        self.assertNotIn("station_music_pending", first)

    async def test_withdrawal_stops_the_file_while_its_replacement_is_still_being_checked(self):
        import listening
        import threading

        self.store.start_segment(self.seg["id"], self.now)
        self.assertEqual((await self.on_air())["station_music"]["audio_url"], self.url)
        self.catalog.write_text("[]")
        release = threading.Event()

        def rescan(*args):
            if not release.wait(timeout=5):
                raise TimeoutError("replacement scan did not resume")
            return station_interval(*args)

        with patch.object(listening, "station_interval", side_effect=rescan):
            try:
                current = await self.on_air()
                self.assertNotIn("station_music_pending", current)
                self.assertNotIn("station_music", current)
            finally:
                release.set()
        self.assertEqual((await self.client.get(self.url)).status, 404)

    async def test_slow_revalidation_does_not_publish_a_stale_master_or_wait_for_a_new_scan(self):
        import listening
        import threading

        self.store.start_segment(self.seg["id"], self.now)
        self.assertEqual((await self.on_air())["station_music"]["audio_url"], self.url)
        release = threading.Event()
        read = listening.Interval.read_slice

        def slow(interval, start, end):
            if not release.wait(timeout=5):
                raise TimeoutError("revalidation did not finish")
            return read(interval, start, end)

        with patch.object(listening.Interval, "read_slice", slow):
            try:
                current = await self.on_air()
                self.assertNotIn("station_music", current)
                self.assertNotIn("station_music_pending", current)
                self.catalog.write_text("[]")
            finally:
                release.set()
            self.assertNotIn("station_music", await self.on_air())
        self.assertEqual((await self.client.get(self.url)).status, 404)

    async def test_ready_channel_can_stream_during_another_channels_cold_scan(self):
        import listening
        import threading

        self.now = _kst_ts(16, 10)
        self.store.start_segment(self.seg["id"], self.now)
        movie = self.store.enqueue_segment(channel="cinema", kind=SegmentKind.TRACK, track_id=SONG,
                                           duration=190, now=self.now)
        self.store.start_segment(movie["id"], self.now)
        data = await (await self.client.get("/on-air?ch=cinema")).json()
        self.assertEqual(data["playing"]["station_music"]["audio_url"], self.url)
        release = threading.Event()

        def cold(folder, slot):
            if slot.channel == "main" and not release.wait(timeout=5):
                raise TimeoutError("catalog blocked the ready channel")
            return station_interval(folder, slot)

        try:
            with patch.object(listening, "station_interval", side_effect=cold):
                self.assertNotIn("station_music", await self.on_air())
                part = await self.client.get(self.url, headers={"Range": "bytes=0-4"})
                self.assertEqual(part.status, 206)
                self.assertEqual(await part.read(), self.body[:5])
        finally:
            release.set()

    async def test_one_cancelled_listener_cannot_cancel_another_listeners_verification(self):
        import listening
        import threading

        checks = listening.IntervalChecks()
        self.addAsyncCleanup(checks.close)
        slot = MusicSlot("main", "slot", self.now, self.now + 190, self.live.station.tz(), 1)
        loop = asyncio.get_running_loop()
        started = asyncio.Event()
        release = threading.Event()

        def cold(*args):
            loop.call_soon_threadsafe(started.set)
            if not release.wait(timeout=5):
                raise TimeoutError("verification did not resume")
            return station_interval(*args)

        with patch.object(listening, "station_interval", side_effect=cold) as scan:
            first = asyncio.create_task(checks.select(self.root, slot))
            try:
                await asyncio.wait_for(started.wait(), 5)
                first.cancel()
                with self.assertRaises(asyncio.CancelledError):
                    await first
                second = asyncio.create_task(checks.select(self.root, slot))
                await asyncio.sleep(0)
            finally:
                release.set()
            self.assertEqual((await second).digest, self.digest)
            self.assertEqual(scan.call_count, 1)

    async def test_rotation_commits_only_when_this_channel_starts_music_and_survives_reopen(self):
        self.assertIsNone(self.store.interval_rotation("main"))
        with self.assertRaises(RuntimeError):
            with self.store.transaction():
                self.store.start_segment(self.seg["id"], self.now)
                raise RuntimeError("interrupted playout")
        self.assertIsNone(self.store.interval_rotation("main"))
        self.store.start_segment(self.seg["id"], self.now)
        self.assertIsNone(self.store.start_segment(self.seg["id"], self.now))
        for channel in ("cinema", "main"):
            item = self.store.enqueue_segment(channel=channel, kind=SegmentKind.TRACK, track_id=SONG,
                                              duration=190, now=self.now)
            if channel == "main":
                self.assertIsNone(self.store.start_segment(item["id"], self.now))
                self.store.cancel_queued(channel)
            else:
                self.store.start_segment(item["id"], self.now)
        self.store.finish_segment(self.seg["id"], now=self.now + 190)
        spot = self.store.enqueue_segment(kind=SegmentKind.SPOT, duration=8, speaker="station", now=self.now + 190)
        self.store.start_segment(spot["id"], self.now + 190)
        self.store.finish_segment(spot["id"], now=self.now + 198)
        reopened = RadioStore(self.root / "state")
        self.addCleanup(reopened.close)
        self.assertEqual(reopened.interval_rotation("main"), 1)
        self.assertEqual(reopened.interval_rotation("cinema"), 1)
        song = reopened.enqueue_segment(kind=SegmentKind.TRACK, track_id=SONG, duration=190, now=self.now + 198)
        reopened.start_segment(song["id"], self.now + 198)
        self.assertEqual(reopened.interval_rotation("main"), 2)
        self.assertEqual(reopened.interval_rotation("cinema"), 1)

    async def test_out_of_season_recordings_do_not_change_the_draw_for_an_existing_song(self):
        row, = json.loads(self.catalog.read_text())
        row.update(music_after=5, months=[6], manual_only=False)
        alternate = {**row, "title": "여름", "digest": hashlib.sha256(b"1" * len(self.body)).hexdigest()}
        self.master.rename(self.introduced)
        target = master_path(self.folder, alternate["digest"], True)
        target.write_bytes(b"1" * len(self.body))
        target.chmod(0o600)
        def draw(entries):
            self.catalog.write_text(json.dumps(entries))
            return [station_interval(self.root, MusicSlot("main", str(i), self.now, self.now + 190,
                                                         self.live.station.tz())).title for i in range(16)]
        valid = [row, alternate]
        selected = draw(valid)
        self.assertEqual(set(selected), {"첫눈", "여름"})
        self.assertEqual(draw([{**row, "months": [12]}] + valid), selected)

    async def test_manual_music_still_needs_the_entire_standalone_stage_window(self):
        row, = json.loads(self.catalog.read_text())
        self.master.rename(self.introduced)
        row.update(music_after=3, manual_only=True, months=[6], ends_at="2026-06-15T15:06:30+09:00")
        self.catalog.write_text(json.dumps([row]))
        self.hub.stage.cue("host-a", {"channel": "main", "mode": "audio", "title": "무대",
                                    "duration": 90, "apple_music": SONG[6:]})
        data = await (await self.client.get("/on-air?ch=main")).json()
        self.assertEqual(data["stage"]["announced_interval"]["music_after"], 3)
        self.assertEqual((await self.client.get(self.url)).status, 200)
        row["ends_at"] = "2026-06-15T15:06:29+09:00"
        self.catalog.write_text(json.dumps([row]))
        data = await (await self.client.get("/on-air?ch=main")).json()
        self.assertNotIn("announced_interval", data["stage"])
        self.assertEqual((await self.client.get(self.url)).status, 404)

    async def test_clipped_handover_uses_master_duration_for_selection_and_streaming(self):
        self.store.upsert_track(track_id="ABCDEFGHIJK", source=TrackSource.YOUTUBE,
                                artist="한 사람", title="첫차", seconds=90)
        self.store.start_segment(self.seg["id"], self.now, until=self.now + 90)
        current = await self.on_air()
        self.assertEqual((current["duration"], current["track"]["seconds"]), (90, 190))
        self.assertEqual([t["id"] for t in current["track"]["alternatives"]], [LOCAL])
        url = "/track/" + LOCAL
        self.assertEqual((await self.client.get(url)).status, 200)
        self.store.upsert_track(track_id=LOCAL, source=TrackSource.LOCAL, artist="한 사람", title="첫차",
                                local_path=str(self.local), seconds=90)
        self.assertNotIn("alternatives", (await self.on_air())["track"])
        self.assertEqual((await self.client.get(url)).status, 404)

    @unittest.skipUnless(shutil.which("node"), "requires the browser player")
    async def test_unavailable_primary_keeps_original_link_without_an_automatic_retry(self):
        self.store.finish_segment(self.seg["id"], SegmentStatus.CANCELLED, self.now)
        self.store.enqueue_segment(kind=SegmentKind.TRACK, track_id="ABCDEFGHIJK", duration=190, now=self.now)
        await self.air.tick()
        excluded = MULTI_CHANNEL_TOML.replace(
            "[station]", '[station]\nstation_music = false\nunavailable_youtube_embeds = ["ABCDEFGHIJK"]', 1,
        )
        self.config_file.write_text(excluded.replace("station_music = false", "station_music = true")
                                    + '\n[[recordings]]\ntracks = ["ABCDEFGHIJK", "ZYXWVUTSRQP"]\n')
        with_link = await self.on_air()
        self.config_file.write_text(excluded)
        without_link = await self.on_air()
        for item in (with_link, without_link):
            self.assertEqual(item["id"], with_link["id"])
            self.assertEqual(item["track"]["id"], "ABCDEFGHIJK")
            self.assertEqual(item["track"]["url"], "https://www.youtube.com/watch?v=ABCDEFGHIJK")
            self.assertIsNone(item["track"]["video"])
        choose = """
global.window = {};
global.document = {getElementById: () => null};
require(process.argv[1]);
const player = window.RadioListening, start = JSON.parse(process.argv[2]), end = JSON.parse(process.argv[3]);
function video(song) { return player.choose(song, {apple:false, soloist:false})?.track.video ?? null; }
const first = video(start);
const retry = player.failed();
const next = player.choose(start, {apple:false, soloist:false});
console.log(JSON.stringify([first, retry, next?.substitute, video(end)]));
"""
        player = Path(__file__).resolve().parents[1] / "radio/site/listening.js"
        result = await asyncio.to_thread(subprocess.check_output,
                                         ["node", "-e", choose, player, json.dumps(with_link),
                                          json.dumps(without_link)], timeout=10)
        self.assertEqual(json.loads(result), ["ZYXWVUTSRQP", True, True, None])
        self.config_file.write_text(MULTI_CHANNEL_TOML)
        self.assertEqual((await self.on_air())["track"]["video"], "ABCDEFGHIJK")

    async def test_unavailable_stage_video_keeps_the_link_without_reopening_an_embed(self):
        self.config_file.write_text(MULTI_CHANNEL_TOML.replace(
            "[station]", '[station]\nunavailable_youtube_embeds = ["ABCDEFGHIJK"]', 1,
        ) + RECORDINGS)
        self.hub.stage.cue("host-a", {"channel": "main", "mode": "video", "title": "무대",
                                      "duration": 90, "video_url": "ABCDEFGHIJK"})
        data = await (await self.client.get("/on-air?ch=main")).json()
        stage = data["stage"]
        self.assertEqual(stage["video"], "ABCDEFGHIJK")
        self.assertFalse(stage["show_video"])
        self.assertIsNone(stage["track"]["video"])
        self.assertIn(LOCAL, [t["id"] for t in stage["track"]["alternatives"]])
        self.assertFalse((await (await self.client.get("/stage?ch=main")).json())["stage"]["show_video"])

    async def test_withdrawn_embed_leaves_other_approved_sources_and_primary_intact(self):
        await self.air.tick()
        first = await self.on_air()
        self.assertEqual([t["id"] for t in first["track"]["alternatives"]], [LOCAL, "ABCDEFGHIJK"])
        original = self.config_file.read_text()
        self.config_file.write_text(original.replace(
            "[station]", '[station]\nunavailable_youtube_embeds = ["ABCDEFGHIJK"]', 1,
        ))
        self.live.reload_strict()
        current = await self.on_air()
        self.assertEqual(current["id"], first["id"])
        self.assertEqual(current["track"]["id"], SONG)
        self.assertEqual([t["id"] for t in current["track"]["alternatives"]], [LOCAL])
        self.config_file.write_text(original)
        self.live.reload_strict()
        self.assertEqual([t["id"] for t in (await self.on_air())["track"]["alternatives"]], [LOCAL, "ABCDEFGHIJK"])

    async def test_equal_metadata_and_a_legacy_video_cannot_choose_the_recording(self):
        self.config_file.write_text(MULTI_CHANNEL_TOML)
        self.live.reload_strict()
        # Both YouTube rows in this fixture have the exact artist, title and
        # running time of the Apple song. The old catalog guessed the wrong one.
        old_video = "ZYXWVUTSRQP"
        self.store.db.execute("ALTER TABLE tracks ADD COLUMN fallback_video TEXT")
        self.store.db.execute("UPDATE tracks SET fallback_video=? WHERE id=?", (old_video, SONG))
        await self.air.tick()
        first = await self.on_air()
        self.assertEqual(first["track"]["id"], SONG)
        self.assertNotIn("fallback_video", first["track"])
        self.assertNotIn("alternatives", first["track"])
        self.config_file.write_text(MULTI_CHANNEL_TOML + RECORDINGS)
        self.live.reload_strict()
        current = await self.on_air()
        self.assertEqual(current["id"], first["id"])
        self.assertEqual([t["id"] for t in current["track"]["alternatives"]], [LOCAL, "ABCDEFGHIJK"])
        self.assertEqual(self.store.db.execute("SELECT fallback_video FROM tracks WHERE id=?", (SONG,)).fetchone()[0],
                         old_video)

    async def import_seed(self, entries: list[dict]) -> None:
        from worker import import_library

        library = self.root / "library.json"
        library.write_text(json.dumps(entries), encoding="utf-8")
        library.chmod(0o600)
        counts = await import_library(
            "masc-addon-worker", self.store.state_dir, seed_file=library, music_dir=None, ffprobe=None,
        )
        self.assertEqual(counts, {"seeded_tracks": len(entries), "local_tracks": 0, "skipped": 0})

    async def test_seed_preserves_provider_ids_and_urls_ahead_of_an_old_video(self):
        spotify, other = "z" * 22, "y" * 22
        cases = [
            ({"id": "apple:23456789"}, "apple:23456789", TrackSource.APPLE_MUSIC),
            ({"url": "https://music.apple.com/us/song/98765432"}, "apple:98765432", TrackSource.APPLE_MUSIC),
            ({"id": "spotify:track:" + spotify}, "spotify:track:" + spotify, TrackSource.SPOTIFY),
            ({"url": "https://open.spotify.com/track/" + other}, "spotify:track:" + other, TrackSource.SPOTIFY),
        ]
        shadow = "staleMatch1"
        seed = {"artist": "Same Artist", "title": "Same Title", "seconds": 190, "video": shadow}
        # The second import updates each provider row even though its ID is already known.
        for declared, title in ((False, seed["title"]), (True, "Updated Title")):
            await self.import_seed([
                {**seed, **fields, "title": title, **({"source": source} if declared else {})}
                for fields, _, source in cases
            ])
            for fields, expected, source in cases:
                with self.subTest(fields=fields, declared=declared):
                    song = self.store.get_track(expected)
                    self.assertEqual((song["source"], song["title"]), (source, title))
            self.assertIsNone(self.store.get_track(shadow))
        await self.import_seed([seed])
        self.assertEqual(self.store.get_track(shadow)["source"], TrackSource.YOUTUBE)

    async def test_legacy_seed_video_cannot_replace_a_selected_cover_or_the_original(self):
        selected = {"apple_song": "23456789", "artist": "Original Artist", "title": "Same Title",
                    "seconds": 190, "fallback_video": "ZYXWVUTSRQP", "video": "ABCDEFGHIJK"}
        protected = (selected["video"], selected["fallback_video"], SONG)
        originals = [self.store.get_track(tid) for tid in protected]
        queued = {"id": SONG, "artist": "New Artist", "title": "New Title", "seconds": 150}
        await self.import_seed([selected, queued])
        self.assertEqual([self.store.get_track(tid) for tid in protected], originals)
        song = self.store.get_track("apple:" + selected["apple_song"])
        self.assertEqual(song["source"], TrackSource.APPLE_MUSIC)
        self.assertIsNone(song["video"])
        self.assertNotIn("fallback_video", song)
        self.store.cancel_queued("main")
        self.store.enqueue_segment(kind=SegmentKind.TRACK, track_id=song["id"], duration=190, now=self.now)
        await self.air.tick()
        current = await self.on_air()
        self.assertEqual(current["track"]["apple_song"], selected["apple_song"])
        self.assertNotIn("alternatives", current["track"])

    async def test_unreadable_recording_grants_leave_the_primary_and_close_alternates(self):
        await self.air.tick()
        self.assertIn("alternatives", (await self.on_air())["track"])
        self.config_file.write_text("[[recordings")
        current = await self.on_air()
        self.assertEqual(current["track"]["id"], SONG)
        self.assertNotIn("alternatives", current["track"])
        self.assertEqual((await self.client.get("/track/" + LOCAL)).status, 404)
        self.config_file.write_text(MULTI_CHANNEL_TOML + RECORDINGS)
        self.assertIn("alternatives", (await self.on_air())["track"])

    async def test_cue_without_a_catalog_duration_cannot_open_an_alternate(self):
        other = "23456789"
        self.config_file.write_text(MULTI_CHANNEL_TOML + RECORDINGS.replace(SONG, "apple:" + other))
        self.live.reload_strict()
        self.hub.stage.cue("host-a", {"channel": "main", "mode": "audio", "title": "무대",
                                      "duration": 90, "apple_music": other})
        data = await (await self.client.get("/on-air?ch=main")).json()
        self.assertEqual(data["stage"]["track"]["apple_song"], other)
        self.assertNotIn("alternatives", data["stage"]["track"])
        self.assertEqual((await self.client.get("/track/" + LOCAL)).status, 404)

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
        self.assertIsNone(await self.on_air())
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

    async def test_withdrawal_while_checking_a_standalone_cue_hides_the_interval(self):
        import listening
        self.hub.stage.cue("host-a", {"channel": "main", "mode": "audio", "title": "무대",
                                      "duration": 90, "apple_music": SONG[6:]})
        original = listening._verified

        def withdraw(path, digest, stamp):
            self.catalog.write_text("[]")
            return original(path, digest, stamp)

        with patch.object(listening, "_verified", side_effect=withdraw):
            data = await (await self.client.get("/on-air?ch=main")).json()
        self.assertEqual((await self.client.get(self.url)).status, 404)
        self.assertNotIn("station_music", data["stage"])
        self.assertIsNone(self.store.interval_rotation("main"))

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

    async def test_returning_stage_can_pin_after_a_later_song_ends(self):
        import listening
        import threading

        cue = self.hub.stage.cue("host-a", {"channel": "main", "mode": "audio", "title": "무대",
                                           "duration": 320, "apple_music": SONG[6:]})
        self.now += 1
        self.store.start_segment(self.seg["id"], self.now)
        self.assertEqual((await self.on_air())["station_music"]["audio_url"], self.url)
        self.now += 191
        self.store.finish_segment(self.seg["id"], now=self.now)

        ready = asyncio.Event()
        def notify(channel, reason, category, data):
            if channel == "main" and reason == "interval_ready":
                ready.set()
        self.air.add_change_listener(notify)
        self.addCleanup(self.air.remove_change_listener, notify)
        release = threading.Event()
        def slow_scan(*args):
            if not release.wait(timeout=5):
                raise TimeoutError("stage scan did not resume")
            return station_interval(*args)

        with patch.object(listening, "station_interval", side_effect=slow_scan) as scan:
            try:
                first = await (await self.client.get("/on-air?ch=main")).json()
                self.assertEqual(first["stage"]["id"], cue["id"])
                self.assertIs(first["stage"].get("station_music_pending"), True)
                self.assertNotIn("station_music", first["stage"])
            finally:
                release.set()
            await asyncio.wait_for(ready.wait(), 5)
            second = await (await self.client.get("/on-air?ch=main")).json()
            self.assertEqual(second["stage"]["station_music"]["audio_url"], self.url)
            self.assertEqual(scan.call_count, 1)

    async def test_stale_revalidation_does_not_evict_a_newer_pinned_choice(self):
        import listening
        import threading

        a, = json.loads(self.catalog.read_text())
        other = b"2" * len(self.body)
        b = {**a, "digest": hashlib.sha256(other).hexdigest(), "title": "둘"}
        second = master_path(self.folder, b["digest"], False)
        second.write_bytes(other)
        second.chmod(0o600)
        self.catalog.write_text(json.dumps([a, b]))

        checks = listening.IntervalChecks()
        self.addAsyncCleanup(checks.close)
        tz = self.live.station.tz()
        slot1 = MusicSlot("main", "song-1", self.now, self.now + 190, tz, 1)
        slot2 = MusicSlot("main", "song-2", self.now + 190, self.now + 380, tz, 2)
        first = await checks.select(self.root, slot1)
        self.assertIsNotNone(first)
        self.assertTrue(checks.matches(self.root, slot1, first.digest))

        loop = asyncio.get_running_loop()
        entered = asyncio.Event()
        release = threading.Event()
        real_read_slice = listening.Interval.read_slice

        def hold_revalidation(interval, start, end):
            if interval.digest == first.digest and not entered.is_set():
                loop.call_soon_threadsafe(entered.set)
                if not release.wait(timeout=5):
                    raise TimeoutError("revalidation did not resume")
            return real_read_slice(interval, start, end)

        with patch.object(listening.Interval, "read_slice", hold_revalidation):
            stale_task = asyncio.create_task(checks.select(self.root, slot1))
            try:
                await asyncio.wait_for(entered.wait(), 5)
                second_choice = await checks.select(self.root, slot2)
                self.assertIsNotNone(second_choice)
                self.assertNotEqual(second_choice.digest, first.digest)
                self.assertTrue(checks.matches(self.root, slot2, second_choice.digest))
            finally:
                release.set()
            self.assertEqual((await stale_task).digest, first.digest)
        # Revalidation of ended slot1 must never evict slot2's pinned choice.
        self.assertTrue(checks.matches(self.root, slot2, second_choice.digest))
        self.assertFalse(checks.matches(self.root, slot1, first.digest))
        # A stale cold scan (is_current=False or older rotation) must neither evict slot2 nor notify.
        stale_notices = []
        await checks.select(self.root, slot1, refresh=lambda: stale_notices.append("stale"),
                            is_current=lambda: False)
        self.assertTrue(checks.matches(self.root, slot2, second_choice.digest))
        self.assertEqual(stale_notices, [])

    async def test_stale_slot_in_handle_interval_does_not_evict_rolled_over_channel(self):
        import listening
        import threading

        a, = json.loads(self.catalog.read_text())
        other = b"3" * len(self.body)
        b = {**a, "digest": hashlib.sha256(other).hexdigest(), "title": "둘"}
        second = master_path(self.folder, b["digest"], False)
        second.write_bytes(other)
        second.chmod(0o600)
        self.catalog.write_text(json.dumps([a, b]))

        self.now = _kst_ts(16, 10)
        self.store.start_segment(self.seg["id"], self.now)
        movie1 = self.store.enqueue_segment(channel="cinema", kind=SegmentKind.TRACK, track_id=SONG,
                                            duration=190, now=self.now)
        self.store.start_segment(movie1["id"], self.now)

        loop = asyncio.get_running_loop()
        main_entered = asyncio.Event()
        release_main = threading.Event()
        real_resolve = listening.station_interval
        cinema_scans = []

        def controlled_scan(folder, slot):
            # active_music() yields main before cinema; hold main's cold scan while cinema rolls over.
            if slot.channel == "main" and not main_entered.is_set():
                loop.call_soon_threadsafe(main_entered.set)
                if not release_main.wait(timeout=5):
                    raise TimeoutError("main scan did not resume")
            if slot.channel == "cinema":
                cinema_scans.append(slot)
            return real_resolve(folder, slot)

        stale_digest = "0" * 64
        with patch.object(listening, "station_interval", side_effect=controlled_scan):
            stale_req = asyncio.create_task(self.client.get(f"/interval/{stale_digest}.mp3"))
            try:
                await asyncio.wait_for(main_entered.wait(), 5)
                self.store.finish_segment(movie1["id"], SegmentStatus.FINISHED, self.now + 190)
                movie2 = self.store.enqueue_segment(channel="cinema", kind=SegmentKind.TRACK, track_id=SONG,
                                                    duration=190, now=self.now + 190)
                self.now += 190
                self.store.start_segment(movie2["id"], self.now)
            finally:
                release_main.set()
            self.assertEqual((await stale_req).status, 404)
            # handle_interval must skip ended cinema movie1 instead of scanning or pinning it.
            self.assertEqual([s.id for s in cinema_scans], [])
            # Pin cinema movie2 via /on-air and verify a second read stays pinned without rescan.
            data2 = await (await self.client.get("/on-air?ch=cinema")).json()
            url2 = data2["playing"]["station_music"]["audio_url"]
            self.assertEqual([s.id for s in cinema_scans], [movie2["id"]])
            data2_again = await (await self.client.get("/on-air?ch=cinema")).json()
            self.assertEqual(data2_again["playing"]["station_music"]["audio_url"], url2)
            self.assertEqual([s.id for s in cinema_scans], [movie2["id"]])
