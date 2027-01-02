"""Check the limits used by on-air speech and the station clock.
No live station, cloud APIs or device audio."""

import asyncio
import math
from pathlib import Path
import sqlite3
import subprocess
import sys
import tempfile
import threading
import tomllib
import unittest
from unittest.mock import AsyncMock, MagicMock, patch

ADDONS = Path(__file__).resolve().parents[1]
sys.path[:0] = [str(ADDONS / "radio"), str(ADDONS), str(ADDONS / "tests")]

from air import AirEngine, LocalPlayback
import models
from models import LiveConfig, SegmentKind, StationConfig
from store import RadioStore
import voice
from voice import DialogueModel, DialogueVoices, VoiceSynthesizer
import voice_buffer

from test_radio_station_in_ocaml import STATION_KNOBS, document


def station(**settings) -> StationConfig:
    return StationConfig.from_toml(document({"station": {"name": "연습실", **settings}}).encode())


class OnAirStationReaderTests(unittest.IsolatedAsyncioTestCase):
    def setUp(self):
        folder = tempfile.TemporaryDirectory()
        self.addCleanup(folder.cleanup)
        self.root = Path(folder.name).resolve()
        self.install("Alpha")

    def install(self, name):
        data = f'[station]\nname = "{name}"\n'.encode()
        pending = self.root / "next.toml"
        pending.write_bytes(data)
        pending.chmod(0o600)
        pending.replace(self.root / "station.toml")
        return data

    async def test_the_air_loop_keeps_the_last_station_until_the_current_file_is_ready(self):
        loop = asyncio.get_running_loop()
        owner = threading.get_ident()
        overlays = []

        def channels():
            overlays.append(threading.get_ident())
            self.assertIs(asyncio.get_running_loop(), loop)
            return [{"id": "relay", "name": "Relay"}]

        config = LiveConfig(self.root, dynamic_provider=channels, monotonic=lambda: 10.0)
        original_permission = config.recording_access.same_recording_seconds
        self.assertIsNotNone(original_permission)
        original = models.run_fed
        waiting = {}
        reading = threading.Lock()

        def delay(command, source, **options):
            self.assertNotEqual(threading.get_ident(), owner)
            self.assertTrue(reading.acquire(blocking=False), "Two readers ran at once")
            try:
                ready, release = waiting[source]
                reply = original(command, source, **options)
                loop.call_soon_threadsafe(ready.set)
                if not release.wait(timeout=5):
                    raise AssertionError("The air loop could not release the reader")
                return reply
            finally:
                reading.release()

        requested = asyncio.Event()

        async def refresh():
            requested.set()
            await config.refresh()

        with patch.object(models, "run_fed", side_effect=delay) as reader:
            async with asyncio.timeout(10), config.on_air(), asyncio.TaskGroup() as tasks:
                try:
                    stale = self.install("Bravo")
                    stale_ready, release_stale = asyncio.Event(), threading.Event()
                    waiting[stale] = stale_ready, release_stale
                    self.assertEqual(config.station.name, "Alpha")
                    await stale_ready.wait()
                    self.assertIsNone(config.last_error)
                    self.assertIsNone(config.recording_access.same_recording_seconds)

                    current = self.install("Delta")
                    current_ready, release_current = asyncio.Event(), threading.Event()
                    waiting[current] = current_ready, release_current
                    self.assertEqual(config.station.name, "Alpha")
                    pending = tasks.create_task(refresh())
                    await requested.wait()
                    self.assertFalse(pending.done())
                    self.assertEqual(reader.call_count, 1)
                    release_stale.set()

                    await current_ready.wait()
                    self.assertFalse(pending.done())
                    self.assertEqual(config.station.name, "Alpha")
                    overlays.clear()
                    release_current.set()
                    await pending
                    self.assertTrue(overlays)
                    self.assertEqual(config.station.name, "Delta")
                    self.assertEqual(config.station.channel("relay").name, "Relay")
                    self.assertEqual(config.recording_access.same_recording_seconds, original_permission)
                    self.assertEqual(set(overlays), {owner})
                    self.assertIsNone(config.last_error)
                finally:
                    for _, release in waiting.values():
                        release.set()
            self.assertEqual([call.args[1] for call in reader.call_args_list], [stale, current])

    async def test_a_busy_lineup_during_background_validation_does_not_cancel_playout(self):
        failed = asyncio.Event()
        checking = False

        def channels():
            if checking and not failed.is_set():
                failed.set()
                raise sqlite3.OperationalError("private row detail")
            return []

        config = LiveConfig(self.root, dynamic_provider=channels, monotonic=lambda: 10.0)
        async with asyncio.timeout(10), config.on_air():
            self.install("Birch")
            self.assertEqual(config.station.name, "Alpha")
            checking = True
            await failed.wait()
            self.assertEqual(config.station.name, "Alpha")
            self.assertIn("OperationalError", config.last_error)
            self.assertNotIn("private row detail", config.last_error)
            self.install("Elm")
            await config.refresh()
            self.assertEqual(config.station.name, "Elm")
            self.assertIsNone(config.last_error)

    async def test_a_failed_background_task_keeps_listening_for_a_later_edit(self):
        config = LiveConfig(self.root)
        fault, applied = asyncio.Event(), asyncio.Event()
        refresh = config.refresh

        async def fail_once():
            if not fault.is_set():
                fault.set()
                raise RuntimeError("private diagnostics")
            await refresh()
            applied.set()

        with patch.object(config, "refresh", side_effect=fail_once):
            async with asyncio.timeout(10), config.on_air():
                self.install("Birch")
                self.assertEqual(config.station.name, "Alpha")
                await fault.wait()
                self.assertIn("RuntimeError", config.last_error)
                self.assertFalse(config.settings_rejected)
                self.assertNotIn("private diagnostics", config.last_error)
                newest = self.install("Oak")
                self.assertEqual(config.station.name, "Alpha")
                await applied.wait()
                self.assertEqual(config.station.name, "Oak")
                self.assertEqual(config.active_document, newest)
                self.assertIsNone(config.last_error)

    async def test_a_new_file_and_manual_reload_can_retry_before_the_reader_interval(self):
        with (ADDONS / "radio" / "station-reader.toml").open("rb") as source:
            times = tomllib.load(source)
        now = 10.0
        config = LiveConfig(self.root, monotonic=lambda: now)
        original = models.run_fed
        failed = subprocess.CompletedProcess([], 23, b"", b"private diagnostic")
        timeout = subprocess.TimeoutExpired(["reader"], timeout=times["timeout_seconds"], stderr=b"private diagnostic")

        with patch.object(models, "run_fed", return_value=failed) as reader:
            async with asyncio.timeout(10), config.on_air():
                first = self.install("Cedar")
                await config.refresh()
                self.assertEqual(reader.call_args.kwargs["timeout"], times["timeout_seconds"])
                self.assertIn("exited", config.last_error)
                self.assertNotIn("private diagnostic", config.last_error)
                for _ in range(50):
                    self.assertEqual(config.station.name, "Alpha")
                await config.refresh()
                self.assertEqual(reader.call_count, 1)

                # A new inode can be read straight away, even at the same instant.
                second = self.install("Maple")
                reader.side_effect = timeout
                await config.refresh()
                self.assertIn("timed out", config.last_error)
                self.assertNotIn("private diagnostic", config.last_error)
                reader.side_effect = original
                retry_at = now + times["retry_seconds"]
                now = math.nextafter(retry_at, now)
                for _ in range(50):
                    self.assertEqual(config.station.name, "Alpha")
                await config.refresh()
                self.assertEqual(reader.call_count, 2)
                self.assertIn("timed out", config.last_error)

                now = retry_at
                await config.refresh()
                self.assertEqual(config.station.name, "Maple")
                self.assertIsNone(config.last_error)

                third = self.install("Birch")
                reader.side_effect = None
                await config.refresh()
                self.assertEqual(config.station.name, "Maple")
                self.assertIn("exited", config.last_error)
                reader.side_effect = original
                loaded = await config.reload()
                self.assertEqual(config.station.name, "Birch")
                self.assertEqual(loaded["revision"], config.station.revision)
                self.assertIsNone(config.last_error)
            self.assertEqual([call.args[1] for call in reader.call_args_list], [first, second, second, third, third])


class StationOperationalKnobsTests(unittest.IsolatedAsyncioTestCase):
    def test_defaults_and_revision_compatibility_when_omitted_or_equal_default(self):
        base = station()
        explicit_defaults = station(**{key: default for key, default, *_ in STATION_KNOBS})
        for key, default, *_ in STATION_KNOBS:
            self.assertEqual(getattr(base, key), default)
            self.assertEqual(getattr(explicit_defaults, key), default)
        self.assertEqual(base.revision, explicit_defaults.revision)
        # Dynamic/schedule overlay paths share _revision_fields() and keep the same identity.
        self.assertEqual(base._revision_fields(), explicit_defaults._revision_fields())
        for key, default, *_ in STATION_KNOBS:
            self.assertNotIn(key, base._revision_fields())

    def test_explicit_overrides_and_out_of_range_rejection(self):
        base = station()
        for key, default, minimum, maximum, override in STATION_KNOBS:
            with self.subTest(key=key):
                for value in (minimum, maximum, override):
                    parsed = station(**{key: value})
                    self.assertEqual(getattr(parsed, key), value)
                    if value != default:
                        self.assertNotEqual(parsed.revision, base.revision)
                for bad in (minimum - 1, maximum + 1, True, float(override)):
                    with self.subTest(value=bad), self.assertRaises(ValueError):
                        station(**{key: bad})

    async def test_voice_synthesizer_and_dialogue_voices_forward_live_station_timeouts(self):
        with tempfile.TemporaryDirectory() as tmp:
            root = Path(tmp)
            station_path = root / "station.toml"
            station_path.write_text(
                "[station]\n"
                'name = "연습실"\n'
                "tts_http_timeout_seconds = 60\n"
                "dialogue_first_audio_timeout_seconds = 12\n"
                "ffmpeg_encode_timeout_seconds = 55\n"
                "local_tts_timeout_seconds = 180\n",
                encoding="utf-8",
            )
            station_path.chmod(0o600)
            voices_path = root / "voices.json"
            voices_path.write_text('{"guest": "guestVoice01"}\n', encoding="utf-8")
            voices_path.chmod(0o600)
            config = LiveConfig(root)

            # REST ElevenLabs receives tts_http_timeout_seconds; Flash receives dialogue_first_audio_timeout_seconds.
            mp3 = (b"\xff\xfb\x90\xc0" + bytes(413)) * 3
            rest_synth = VoiceSynthesizer(root / "audio", voices_path=voices_path, config=config)
            rest_synth.ffmpeg = rest_synth.ffprobe = None
            flash_voices = DialogueVoices(config, DialogueModel.FLASH, audio_dir=root / "audio-flash",
                                          voices_path=voices_path)
            def fake_resp():
                resp = MagicMock()
                resp.status = 200
                resp.headers = {}
                resp.read.return_value = mp3
                resp.__enter__.return_value = resp
                return resp

            with (
                patch.object(VoiceSynthesizer, "_elevenlabs_key", return_value="fixture"),
                patch("voice.urllib.request.urlopen", side_effect=[fake_resp(), fake_resp()]) as urlopen,
            ):
                await rest_synth.synthesize("guest", "안녕하세요.", key="rest")
                await flash_voices.synthesize("guest", "안녕하세요.", key="flash")
            self.assertEqual([call.kwargs["timeout"] for call in urlopen.call_args_list], [60.0, 12.0])

            # Turbo forwards both tts_http_timeout_seconds and dialogue_first_audio_timeout_seconds.
            turbo_voices = DialogueVoices(config, DialogueModel.TURBO, audio_dir=root / "audio-turbo",
                                          voices_path=voices_path)
            with (
                patch.object(VoiceSynthesizer, "_elevenlabs_key", return_value="fixture"),
                patch("voice._turbo_dialogue", new=AsyncMock(return_value=mp3)) as turbo,
                patch.object(VoiceSynthesizer, "_master_audio_bytes", return_value=mp3),
            ):
                await turbo_voices.synthesize("guest", "안녕하세요.", key="turbo")
            self.assertEqual(turbo.await_args.kwargs, {"http_timeout": 60.0, "first_audio_timeout": 12.0})

            # Supertonic forwards local_tts_timeout_seconds and ffmpeg_encode_timeout_seconds, and honors hot-reload.
            audio_st = root / "audio-st"
            audio_st.mkdir()
            st_synth = VoiceSynthesizer(
                audio_st, dialogue_model=DialogueModel.SUPERTONIC, voice_python="/bin/true",
                voice_model_dir=root, ffmpeg="ffmpeg", config=config,
            )
            st_synth.ffprobe = None

            def encode(cmd, **_kwargs):
                self.assertEqual(cmd[0], st_synth.ffmpeg)
                Path(cmd[-1]).write_bytes(b"ID3")
                return subprocess.CompletedProcess(cmd, 0, b"", b"")

            # Keep subprocess.run available to the station reader during hot reload.
            with (
                patch.object(voice, "run_fed", return_value=subprocess.CompletedProcess(
                    ["/bin/true"], 0, b"RIFF", b"",
                )) as synthesize,
                patch.object(voice, "subprocess", wraps=subprocess) as encoder,
            ):
                encoder.run.side_effect = encode
                await st_synth.synthesize("guest", "첫 줄입니다.", key="st1")
                station_path.write_text(
                    "[station]\n"
                    'name = "연습실"\n'
                    "local_tts_timeout_seconds = 240\n"
                    "ffmpeg_encode_timeout_seconds = 75\n",
                    encoding="utf-8",
                )
                station_path.chmod(0o600)
                await st_synth.synthesize("guest", "둘째 줄입니다.", key="st2")
            self.assertEqual([call.kwargs["timeout"] for call in synthesize.call_args_list], [180.0, 240.0])
            self.assertEqual([call.kwargs["timeout"] for call in encoder.run.call_args_list], [55.0, 75.0])

    def test_air_and_voice_buffer_honor_handover_and_lookahead_knobs(self):
        with tempfile.TemporaryDirectory() as tmp:
            root = Path(tmp)
            station_path = root / "station.toml"
            station_path.write_text(
                "[station]\n"
                'name = "연습실"\n'
                "timezone = \"UTC\"\n"
                "handover_seconds = 420\n"
                "voice_lookahead_seconds = 45\n"
                "[[shows]]\n"
                "start_hour = 0\n"
                "end_hour = 1\n"
                'title = "첫 방송"\n'
                'host = "host-a"\n'
                "[[shows]]\n"
                "start_hour = 1\n"
                "end_hour = 2\n"
                'title = "둘째 방송"\n'
                'host = "host-b"\n',
                encoding="utf-8",
            )
            station_path.chmod(0o600)
            config = LiveConfig(root)
            store = RadioStore(root / "state")
            self.addCleanup(store.close)
            now = [3600.0 - 300.0]  # 300s left: inside 420s handover, outside default 240s.
            air = AirEngine(store, config, VoiceSynthesizer(store.audio_dir, config=config),
                            local_playback=LocalPlayback(enabled=False), clock=lambda: now[0])
            ch = config.station.channel("main")
            incoming = air._incoming_shift(ch, now[0])
            self.assertIsNotNone(incoming)
            self.assertEqual(incoming["host"], "host-b")

            # VoiceBuffer._next uses station.voice_lookahead_seconds (45s > default 20s).
            buf = voice_buffer.VoiceBuffer(air)
            cur = store.enqueue_segment(
                channel="main", kind=SegmentKind.TRACK, programme_key="p", duration=60.0,
                speaker="host-a", speaker_name="A", text="", title="Song", audio_file=None, now=now[0],
            )
            store.start_segment(cur["id"], now[0])
            queued = store.enqueue_segment(
                channel="main", kind=SegmentKind.VOICE, programme_key="p", duration=10.0,
                speaker="host-a", speaker_name="A", text="Hi", title="", audio_file="next.mp3", now=now[0],
            )
            now[0] += 25.0  # 35s left: inside 45s lookahead, outside default 20s.
            with patch.object(voice_buffer, "AESGCM", object()):
                self.assertEqual(buf._next("main"), (queued["id"], "next.mp3"))

    def test_runtime_tts_local_mastering_timeout_does_not_cooldown_runtime(self):
        with tempfile.TemporaryDirectory() as tmp:
            root = Path(tmp)
            mp3 = (b"\xff\xfb\x90\xc0" + bytes(413)) * 3
            synth = VoiceSynthesizer(
                root / "audio",
                dialogue_model=DialogueModel.RUNTIME,
                runtime_tts=True,
                base_path=root,
            )
            self.assertEqual(synth._runtime_cooldown_until, 0.0)
            timeout_exc = subprocess.TimeoutExpired(cmd=["ffmpeg"], timeout=55)
            with (
                patch.object(VoiceSynthesizer, "_resolve_runtime_tts_bin", return_value="/bin/true"),
                patch.object(
                    voice.subprocess,
                    "run",
                    return_value=subprocess.CompletedProcess(["/bin/true"], 0, mp3, b""),
                ),
                patch.object(VoiceSynthesizer, "_master_audio_bytes", side_effect=timeout_exc),
            ):
                ok = synth._synth_runtime_tts_sync(
                    "guest", "안녕하세요.", root / "audio" / "out.mp3", encode_timeout_seconds=55
                )
            self.assertFalse(ok)
            self.assertEqual(synth._runtime_cooldown_until, 0.0)


if __name__ == "__main__":
    unittest.main()
