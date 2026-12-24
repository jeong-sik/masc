"""Offline contract tests for the panel conversation renderers."""

import asyncio
import base64
import http.client
import io
import json
from pathlib import Path
import shutil
import subprocess
import sys
import tempfile
import unittest
from unittest.mock import AsyncMock, MagicMock, patch

sys.path.insert(0, str(Path(__file__).resolve().parents[1] / "radio"))

import voice
from models import LiveConfig, SpeechProfile, VoiceRoute
from voice import DialogueModel, DialogueVoices, VoiceSynthesizer

try:
    import aiohttp
except ModuleNotFoundError:
    aiohttp = None

# Complete silent MPEG-1 Layer III frames, mono at 44.1 kHz and 128 kb/s.
MP3 = (b"\xff\xfb\x90\xc0" + bytes(413)) * 3
VOICE = "guestVoice01"
LINE = "베이스가 먼저 들어와요."


def response(data=MP3, *, length=None):
    stream = io.BytesIO(data)
    stream.headers = {} if length is None else {"Content-Length": str(length)}
    return stream


def chunk(data):
    return {"audio": base64.b64encode(data).decode("ascii")}


def dialogue_socket(connect, frames):
    ws = connect.return_value.__aenter__.return_value
    ws.send_json = AsyncMock()
    ws.__aiter__.return_value = [
        aiohttp.WSMessage(aiohttp.WSMsgType.TEXT, json.dumps(frame), "") for frame in frames
    ]
    return ws


class StationChimeTests(unittest.TestCase):
    @unittest.skipUnless(shutil.which("ffmpeg"), "FFmpeg unavailable")
    def test_wordless_cut_decodes_only_the_frames_for_the_actual_gap(self):
        ffmpeg = shutil.which("ffmpeg")
        station = voice.HandoverTone.prepare(ffmpeg)
        self.assertIsNotNone(station)
        for gap in (0.008, 2.047, 8.8):
            with self.subTest(gap=gap), tempfile.TemporaryDirectory() as tmp:
                cue = station.excerpt(gap)
                path = Path(tmp) / station.publish(Path(tmp), cue.audio)
                self.assertEqual(path.stat().st_mode & 0o077, 0)
                pcm = subprocess.check_output([
                    ffmpeg, "-nostdin", "-v", "error", "-xerror", "-i", str(path),
                    "-ac", "1", "-ar", "44100", "-f", "s16le", "pipe:1",
                ], timeout=30)
                seconds = len(pcm) / (2 * 44100)
                self.assertAlmostEqual(seconds, cue.duration)
                self.assertGreaterEqual(seconds, gap)
                self.assertLess(seconds - gap, (2 if gap < 1152 / 44100 else 1) * 1152 / 44100)
                self.assertTrue(any(pcm[:44100]))

    def test_no_encoder_keeps_the_regular_path(self):
        with patch("voice.subprocess.run") as encode:
            self.assertIsNone(voice.DialogueChime.prepare(None))
            encode.assert_not_called()

    @unittest.skipUnless(shutil.which("ffmpeg"), "FFmpeg unavailable")
    def test_station_id_decodes_at_the_scheduled_duration(self):
        ffmpeg = shutil.which("ffmpeg")
        cue = voice.DialogueChime.prepare(ffmpeg)
        self.assertIsNotNone(cue)
        with tempfile.TemporaryDirectory() as tmp:
            path = cue.publish(Path(tmp), "question-1")
            self.assertEqual(path.stat().st_mode & 0o077, 0)
            pcm = subprocess.check_output([
                ffmpeg, "-nostdin", "-v", "error", "-xerror", "-i", str(path),
                "-ac", "1", "-ar", "44100", "-f", "s16le", "pipe:1",
            ], timeout=5)
            self.assertTrue(any(pcm))
            self.assertAlmostEqual(len(pcm) / (2 * 44100), cue.duration)


class RuntimeWithoutFFmpegTests(unittest.IsolatedAsyncioTestCase):
    async def test_uses_native_keeper_mapping_and_validates_variable_rate_audio(self):
        # 64 and 80 kbps frames with 24 kHz sampling and a padding byte on the second frame.
        runtime_mp3 = b"\xff\xf3\x84\xc0" + bytes(188) + b"\xff\xf3\x96\xc0" + bytes(237)
        for model in (DialogueModel.RUNTIME, DialogueModel.FLASH):
            with self.subTest(model=model), tempfile.TemporaryDirectory() as tmp:
                root = Path(tmp)
                synth = VoiceSynthesizer(root, dialogue_model=model, base_path=root,
                                         runtime_tts=model == DialogueModel.FLASH)
                synth.ffmpeg = synth.ffprobe = None
                with (
                    patch.object(synth, "_elevenlabs_key", return_value=None) as key,
                    patch.object(synth, "_resolve_runtime_tts_bin", return_value="masc"),
                    patch("voice.run_fed", return_value=MagicMock(returncode=0, stdout=runtime_mp3)) as run,
                ):
                    filename, _ = await synth.synthesize("guest", LINE)
                    self.assertEqual((root / filename).read_bytes(), runtime_mp3)
                    self.assertEqual(run.call_args.args[0][-2:], ["--agent", "guest"])
                    self.assertEqual(run.call_args.args[1], LINE.encode())
                    if model == DialogueModel.RUNTIME:
                        key.assert_not_called()
                for data in (runtime_mp3[:-1], b"ID3" + b"x" * 150):
                    synth = VoiceSynthesizer(root, dialogue_model=model, base_path=root, runtime_tts=True)
                    synth.ffmpeg = synth.ffprobe = None
                    with (
                        patch.object(synth, "_resolve_runtime_tts_bin", return_value="masc"),
                        patch("voice.subprocess.run", return_value=MagicMock(returncode=0, stdout=data)),
                    ):
                        self.assertFalse(synth._synth_runtime_tts_sync("guest", LINE, root / "bad.mp3"))
                        self.assertFalse((root / "bad.mp3").exists())


class RuntimeMasteringTests(unittest.TestCase):
    def test_runtime_rejects_a_partial_frame_before_mastering(self):
        tmp = tempfile.TemporaryDirectory()
        self.addCleanup(tmp.cleanup)
        root = Path(tmp.name)
        synth = VoiceSynthesizer(root, dialogue_model=DialogueModel.RUNTIME, base_path=root, runtime_tts=True)
        synth.ffmpeg = "ffmpeg"
        frame = b"\xff\xf3\x84\xc0" + bytes(188)
        dest = root / "partial.mp3"
        with (
            patch.object(synth, "_resolve_runtime_tts_bin", return_value="masc"),
            patch("voice.subprocess.run", return_value=MagicMock(returncode=0, stdout=frame + frame[:-1])),
            patch.object(synth, "_master_audio_bytes", return_value=frame) as master,
        ):
            self.assertFalse(synth._synth_runtime_tts_sync("guest", LINE, dest))
            master.assert_not_called()
            self.assertFalse(dest.exists())


class SupertonicTimeoutTests(unittest.TestCase):
    def test_live_speech_keeps_its_limit_and_a_recording_run_sets_its_own(self):
        with tempfile.TemporaryDirectory() as tmp:
            folder = Path(tmp)
            synth = VoiceSynthesizer(folder, dialogue_model=DialogueModel.SUPERTONIC, voice_python="/bin/true",
                                     voice_model_dir=folder, ffmpeg="/bin/true")
            failed = subprocess.CompletedProcess([], 1, b"", b"")
            with patch.object(voice.subprocess, "run", return_value=failed) as run:
                synth._synth_supertonic_sync("station", "안녕하세요.", folder / "live.mp3", "ko")
                synth._synth_supertonic_sync("station", "안녕하세요.", folder / "book.mp3", "ko", timeout_seconds=600.0)
        self.assertEqual([c.kwargs["timeout"] for c in run.call_args_list],
                         [voice.SUPERTONIC_LIVE_TIMEOUT_SECONDS, 600.0])

    def test_a_preset_route_reads_with_that_preset_and_the_encode_gets_the_given_limit(self):
        with tempfile.TemporaryDirectory() as tmp:
            folder = Path(tmp)
            route = VoiceRoute.parse({"model": "supertonic", "voice": "M3"}, {})
            synth = VoiceSynthesizer(folder, dialogue_model=route, voice_python="/bin/true",
                                     voice_model_dir=folder, ffmpeg="ffmpeg")

            def run(cmd, **_kwargs):
                if cmd[0] == "ffmpeg":
                    Path(cmd[-1]).write_bytes(b"ID3")
                return subprocess.CompletedProcess(cmd, 0, b"RIFF", b"")
            with patch.object(voice.subprocess, "run", side_effect=run) as calls:
                ok = synth._synth_supertonic_sync("station", "안녕하세요.", folder / "book.mp3", "ko",
                                                  timeout_seconds=600.0, encode_timeout_seconds=300.0)
        self.assertTrue(ok)
        speak, encode = calls.call_args_list
        self.assertEqual(speak.args[0][speak.args[0].index("--style") + 1], "M3")
        self.assertEqual((speak.kwargs["timeout"], encode.kwargs["timeout"]), (600.0, 300.0))

    def test_a_refused_text_leaves_supertonic_s_reason_in_the_log(self):
        with tempfile.TemporaryDirectory() as tmp:
            folder = Path(tmp)
            synth = VoiceSynthesizer(folder, dialogue_model=DialogueModel.SUPERTONIC, voice_python="/bin/true",
                                     voice_model_dir=folder, ffmpeg="/bin/true")
            failed = subprocess.CompletedProcess([], 1, b"", b"ValueError: unsupported characters: ['\xe2\x96\xa1']")
            with patch.object(voice.subprocess, "run", return_value=failed), \
                    self.assertLogs("radio.voice", "WARNING") as logs:
                self.assertFalse(synth._synth_supertonic_sync("station", "□", folder / "x.mp3", "ko"))
        self.assertIn("unsupported characters", logs.output[0])


class SpeakerRouteTests(unittest.IsolatedAsyncioTestCase):
    def setUp(self):
        tmp = tempfile.TemporaryDirectory()
        self.addCleanup(tmp.cleanup)
        self.root = Path(tmp.name)
        self.path = self.root / "station.toml"
        self.path.write_text("""
[participants]
hosts = ["host-a"]
panelists = ["guest-c"]
[participants.speech.host-a]
models = ["supertonic"]
supertonic_voice = "F2"
[participants.speech.guest-c]
models = ["eleven_flash_v2_5", "runtime", "supertonic"]
supertonic_voice = "M2"
dialect = "경남"
""", encoding="utf-8")
        self.path.chmod(0o600)
        self.config = LiveConfig(self.root)
        self.voices = DialogueVoices(self.config, "runtime", audio_dir=self.root)

    async def test_configured_order_preserves_voice_and_does_not_fall_through_to_system_speech(self):
        attempts = []

        def renderer(client, speaker, words, target, *args, **kwargs):
            attempts.append((client.dialogue_model, client.supertonic_voice, speaker, words))
            return False

        with (
            patch.object(VoiceSynthesizer, "_synth_elevenlabs_sync", renderer),
            patch.object(VoiceSynthesizer, "_synth_supertonic_sync", renderer),
            patch.object(VoiceSynthesizer, "_synth_runtime_tts_sync", renderer),
            patch.object(VoiceSynthesizer, "_synth_macos_say_sync") as system,
        ):
            with self.assertLogs("radio.voice", "ERROR") as unvoiced:
                self.assertIsNone((await self.voices.synthesize("guest-c", LINE))[0])
            self.assertEqual(unvoiced.output, ["ERROR:radio.voice:No voice could read a line for guest-c"])
            self.assertIsNotNone(self.voices.last_unvoiced_at)
            self.assertEqual(attempts, [
                ("eleven_flash_v2_5", None, "guest-c", LINE),
                ("runtime", None, "guest-c", LINE),
                ("supertonic", "M2", "guest-c", LINE),
            ])
            attempts.clear()
            await self.voices.synthesize("host-a", LINE)
            self.assertEqual(attempts, [("supertonic", "F2", "host-a", LINE)])
            system.assert_not_called()

    async def test_explicit_flash_voice_uses_only_its_own_id_and_never_reads_directions_on_air(self):
        path = self.root / "voices.json"
        path.write_text(json.dumps({"station": "stationVoice02"}))
        path.chmod(0o600)
        client = DialogueVoices(self.config, "runtime", audio_dir=self.root, voices_path=path)
        with (
            patch.object(VoiceSynthesizer, "_elevenlabs_key", return_value="fixture"),
            patch("voice.urllib.request.urlopen", return_value=response()) as post,
            patch.object(VoiceSynthesizer, "_master_audio_bytes", return_value=MP3),
        ):
            self.assertIsNone((await client.synthesize("guest-c", LINE))[0])
            post.assert_not_called()
            path.write_text(json.dumps({"guest-c": VOICE}))
            self.assertTrue((await client.synthesize("guest-c", LINE))[0])
            post.assert_called_once()
            self.assertEqual(json.loads(post.call_args.args[0].data)["text"], LINE)

    async def test_runtime_failure_for_one_speaker_does_not_skip_another_speakers_runtime(self):
        self.path.write_text(self.path.read_text().split("[participants.speech.")[0])
        self.config.reload_strict()
        clients = DialogueVoices(self.config, "runtime", audio_dir=self.root, base_path=self.root)
        with (
            patch.object(VoiceSynthesizer, "_resolve_runtime_tts_bin", return_value="masc"),
            patch("voice._probe_mp3_duration", return_value=0.08),
            patch.object(VoiceSynthesizer, "_synth_supertonic_sync", return_value=False),
            patch.object(VoiceSynthesizer, "_synth_macos_say_sync", return_value=False),
            patch.object(VoiceSynthesizer, "_master_audio_bytes", return_value=MP3),
            patch("voice.subprocess.run", side_effect=[MagicMock(returncode=1), MagicMock(returncode=0, stdout=MP3)]) as run,
        ):
            self.assertIsNone((await clients.synthesize("host-a", LINE))[0])
            self.assertIsNone((await clients.synthesize("host-a", LINE))[0])
            self.assertTrue((await clients.synthesize("guest-c", LINE))[0])
            self.assertEqual(run.call_count, 2)
            self.assertIn("guest-c", run.call_args.args[0])

    async def test_default_chain_rechecks_guest_consent_on_the_event_loop_before_runtime(self):
        valid = True
        loop = asyncio.get_running_loop()

        def expire(*args, **kwargs):
            nonlocal valid
            valid = False
            return False

        def eligible():
            self.assertIs(asyncio.get_running_loop(), loop)
            return valid

        with (
            patch.object(VoiceSynthesizer, "_synth_elevenlabs_sync", side_effect=expire),
            patch.object(VoiceSynthesizer, "_synth_runtime_tts_sync") as fallback,
        ):
            renderer = VoiceSynthesizer(self.root, runtime_tts=True)
            self.assertIsNone((await renderer.synthesize("host-a", LINE, eligible=eligible))[0])
            fallback.assert_not_called()

    async def test_a_reloaded_plan_cannot_start_a_removed_paid_fallback(self):
        self.path.write_text(self.path.read_text().replace('"eleven_flash_v2_5", "runtime"',
                                                           '"runtime", "eleven_flash_v2_5"'))
        self.config.reload_strict()

        async def reload_then_fail(*args, **options):
            self.path.write_text(self.path.read_text().replace('"runtime", "eleven_flash_v2_5", ', ""))
            self.config.reload_strict()
            return None, 0

        with patch.object(VoiceSynthesizer, "synthesize", side_effect=reload_then_fail) as call:
            self.assertIsNone((await self.voices.synthesize("guest-c", LINE))[0])
            call.assert_awaited_once()

    async def test_presets_are_isolated_across_config_reload_and_cache_hits(self):
        calls = []

        def render(client, speaker, words, dest, *args, **kwargs):
            calls.append(client.supertonic_voice)
            dest.write_bytes(MP3)
            return True

        with patch.object(VoiceSynthesizer, "_synth_supertonic_sync", render):
            first, _ = await self.voices.synthesize("host-a", LINE)
            self.path.write_text(self.path.read_text().replace('"F2"', '"F4"'))
            self.config.reload_strict()
            second, _ = await self.voices.synthesize("host-a", LINE)
            self.assertNotEqual(first, second)
            self.assertEqual(calls, ["F2", "F4"])

    def test_invalid_profiles_never_turn_into_an_unrequested_model_or_executable(self):
        custom = "voice-".ljust(255 - len(".json"), "x")
        profile = SpeechProfile.parse({"models": ["supertonic"], "supertonic_voice": custom})
        self.assertEqual(profile.supertonic_voice, custom)
        for item in ({"models": []}, {"models": ["runtime", "runtime"]}, {"models": ["unknown"]},
                     {"models": ["supertonic"], "supertonic_voice": "../voice"},
                     {"models": ["supertonic"], "supertonic_voice": "--help"},
                     {"models": ["supertonic"], "supertonic_voice": custom + "x"},
                     {"models": ["runtime"], "supertonic_voice": "M2"}, {"direction": "[stage]"}):
            with self.subTest(profile=item), self.assertRaises(ValueError):
                SpeechProfile.parse(item)


class DialogueTests(unittest.IsolatedAsyncioTestCase):
    def setUp(self):
        tmp = tempfile.TemporaryDirectory()
        self.addCleanup(tmp.cleanup)
        self.audio = Path(tmp.name)
        self.fallback = self.enterContext(patch.object(VoiceSynthesizer, "_synth_runtime_tts_sync", return_value=False))
        self.enterContext(patch.object(VoiceSynthesizer, "_synth_supertonic_sync", return_value=False))
        self.enterContext(patch.object(VoiceSynthesizer, "_synth_macos_say_sync", return_value=False))
        self.key = self.enterContext(patch.object(VoiceSynthesizer, "_elevenlabs_key", return_value="fake"))
        self.enterContext(patch.object(VoiceSynthesizer, "_voice_id_for", return_value=VOICE))

    def renderer(self, model=None):
        synth = VoiceSynthesizer(self.audio, dialogue_model=model, base_path=self.audio)
        synth.ffmpeg = synth.ffprobe = None
        return synth

    async def test_flash_uses_speakers_voice_and_its_own_cache(self):
        with patch("voice.urllib.request.urlopen", side_effect=[response(), response()]) as post:
            default, _ = await self.renderer().synthesize("guest", LINE)
            flash = self.renderer(DialogueModel.FLASH)
            filename, _ = await flash.synthesize("guest", LINE, language="KO")
            self.assertEqual((await flash.synthesize("guest", LINE, language="KO"))[0], filename)
        self.assertNotEqual(default, filename)
        self.assertEqual(post.call_count, 2)
        regular, fast = (call.args[0] for call in post.call_args_list)
        self.assertEqual(json.loads(regular.data)["model_id"], "eleven_multilingual_v2")
        self.assertEqual(fast.full_url, f"{voice.ELEVENLABS_BASE}/{VOICE}/stream?output_format=mp3_44100_128")
        self.assertEqual(json.loads(fast.data), {"text": LINE, "model_id": "eleven_flash_v2_5", "language_code": "ko"})
        self.assertEqual((self.audio / filename).read_bytes(), MP3)
        self.fallback.assert_not_called()

    async def test_flash_rejects_non_audio_and_incomplete_data(self):
        for item in (response(b"{}" * 70), response(b"ID3" + b"x" * 150), response(MP3[:-1]),
                     response(length=len(MP3) + 1), http.client.IncompleteRead(MP3)):
            with self.subTest(item=item), patch("voice.urllib.request.urlopen", side_effect=[item]):
                filename, _ = await self.renderer("eleven_flash_v2_5").synthesize("guest", LINE)
                self.assertIsNone(filename)
                self.assertEqual(list(self.audio.iterdir()), [])
        self.assertEqual(self.fallback.call_count, 5)

    async def test_failed_mastering_does_not_publish_corrupt_dialogue(self):
        synth = self.renderer(DialogueModel.FLASH)
        synth.ffmpeg = "ffmpeg"
        with patch("voice.urllib.request.urlopen", return_value=response()), \
                patch("voice.subprocess.run", return_value=MagicMock(returncode=1)):
            filename, _ = await synth.synthesize("guest", LINE)
        self.fallback.assert_called_once()
        self.assertIsNone(filename)
        self.assertEqual(synth._cooldown_until, 0.0)
        self.assertEqual(list(self.audio.iterdir()), [])

    def test_strict_mastering_preserves_ffmpeg_timeout_expired(self):
        synth = self.renderer(DialogueModel.FLASH)
        synth.ffmpeg = "ffmpeg"
        timeout = subprocess.TimeoutExpired("ffmpeg", 20)
        with patch("voice.subprocess.run", side_effect=timeout), \
                self.assertLogs("radio.voice", "WARNING") as logs:
            with self.assertRaises(subprocess.TimeoutExpired) as ctx:
                synth._master_audio_bytes(MP3, ".mp3")
        self.assertIs(ctx.exception, timeout)
        self.assertIn("TimeoutExpired", logs.output[0])

    async def test_flash_local_ffmpeg_timeout_and_write_error_do_not_cool_down(self):
        for failure, expected_log in (
            (subprocess.TimeoutExpired("ffmpeg", 20), "TimeoutExpired"),
            (ValueError("Cannot decode dialogue audio"), "ValueError"),
        ):
            with self.subTest(failure=type(failure).__name__):
                synth = self.renderer(DialogueModel.FLASH)
                synth.ffmpeg = "ffmpeg"
                self.fallback.reset_mock()
                with (
                    patch("voice.urllib.request.urlopen", return_value=response()),
                    patch("voice.subprocess.run", side_effect=failure) if isinstance(failure, subprocess.SubprocessError)
                    else patch.object(synth, "_master_audio_bytes", side_effect=failure),
                    self.assertLogs("radio.voice", "WARNING") as logs,
                ):
                    filename, _ = await synth.synthesize("guest", LINE)
                self.assertIsNone(filename)
                self.assertEqual(synth._cooldown_until, 0.0)
                self.fallback.assert_called_once()
                self.assertTrue(any("local mastering/write failed" in msg and expected_log in msg for msg in logs.output))
                self.assertEqual(list(self.audio.iterdir()), [])

        synth = self.renderer(DialogueModel.FLASH)
        self.fallback.reset_mock()
        with (
            patch("voice.urllib.request.urlopen", return_value=response()),
            patch("voice._atomic_write_mp3", side_effect=OSError("No space left on device")),
            self.assertLogs("radio.voice", "WARNING") as logs,
        ):
            filename, _ = await synth.synthesize("guest", LINE)
        self.assertIsNone(filename)
        self.assertEqual(synth._cooldown_until, 0.0)
        self.fallback.assert_called_once()
        self.assertTrue(any("local mastering/write failed" in msg and "OSError" in msg for msg in logs.output))

    async def test_flash_remote_http_and_truncated_stream_still_cool_down(self):
        for code in (429, 503):
            with self.subTest(http_code=code):
                synth = self.renderer(DialogueModel.FLASH)
                self.fallback.reset_mock()
                err = voice.urllib.error.HTTPError(
                    "https://api.elevenlabs.io/test", code, "err", {"Retry-After": "30"}, None
                )
                try:
                    with patch("voice.urllib.request.urlopen", side_effect=err):
                        filename, _ = await synth.synthesize("guest", LINE)
                finally:
                    err.close()
                self.assertIsNone(filename)
                self.assertGreater(synth._cooldown_until, 0.0)
                self.fallback.assert_called_once()

        for remote_err in (response(length=len(MP3) + 1), http.client.IncompleteRead(MP3), response(MP3[:-1])):
            with self.subTest(remote_err=type(remote_err).__name__):
                synth = self.renderer(DialogueModel.FLASH)
                self.fallback.reset_mock()
                with patch("voice.urllib.request.urlopen", side_effect=[remote_err]):
                    filename, _ = await synth.synthesize("guest", LINE)
                self.assertIsNone(filename)
                self.assertGreater(synth._cooldown_until, 0.0)
                self.fallback.assert_called_once()

    @unittest.skipUnless(aiohttp, "aiohttp unavailable")
    async def test_turbo_local_mastering_or_write_failure_does_not_cool_down(self):
        for mode in ("timeout", "decode", "write"):
            with self.subTest(mode=mode), patch.object(aiohttp.ClientSession, "ws_connect") as connect:
                dialogue_socket(connect, [{**chunk(MP3), "is_final": True}])
                synth = self.renderer(DialogueModel.TURBO)
                self.fallback.reset_mock()
                if mode == "timeout":
                    synth.ffmpeg = "ffmpeg"
                    cm = patch("voice.subprocess.run", side_effect=subprocess.TimeoutExpired("ffmpeg", 20))
                    expected = "TimeoutExpired"
                elif mode == "decode":
                    synth.ffmpeg = "ffmpeg"
                    cm = patch("voice.subprocess.run", return_value=MagicMock(returncode=1))
                    expected = "ValueError"
                else:
                    cm = patch("voice._atomic_write_mp3", side_effect=OSError("Disk full"))
                    expected = "OSError"
                with cm, self.assertLogs("radio.voice", "WARNING") as logs:
                    filename, _ = await synth.synthesize("guest", LINE)
                self.assertIsNone(filename)
                self.assertEqual(synth._cooldown_until, 0.0)
                self.fallback.assert_called_once()
                self.assertTrue(any("local mastering/write failed" in msg and expected in msg for msg in logs.output))
                self.assertEqual(list(self.audio.iterdir()), [])

    async def test_flash_cools_down_after_empty_or_oversized_audio(self):
        for data in (b"", MP3 + b"x"):
            synth = self.renderer(DialogueModel.FLASH)
            self.fallback.reset_mock()
            with patch.object(voice, "MAX_MP3_BYTES", len(MP3)), \
                    patch("voice.urllib.request.urlopen", side_effect=lambda *a, **kw: response(data)) as post:
                for key in ("a", "b"):
                    self.assertIsNone((await synth.synthesize("guest", LINE, key=key))[0])
            post.assert_called_once()
            self.assertEqual(self.fallback.call_count, 2)

    def test_runtime_xing_crc_and_trailing_id3v1_preserve_complete_frames(self):
        tag = b"TAG" + bytes(125)
        for marker in (21, 23):
            first = bytearray(MP3)
            first[1] = 0xFA
            first[marker:marker + 12] = b"Xing" + (2).to_bytes(4, "big") + len(MP3).to_bytes(4, "big")
            audio = bytes(first)
            self.assertAlmostEqual(voice._mp3_frame_duration(audio + tag, fixed=False), 2 * 1152 / 44100)
            for corrupt in (audio[:-1] + tag, audio + tag[:-1], audio[:-417] + tag):
                with self.assertRaises(ValueError):
                    voice._mp3_frame_duration(corrupt, fixed=False)

    async def test_question_and_reply_cannot_reuse_each_others_padding(self):
        synth = self.renderer(DialogueModel.FLASH)
        with patch("voice.urllib.request.urlopen", side_effect=[response(), response()]):
            question, _ = await synth.synthesize("guest", LINE, timing=voice.SpeechTiming.QUESTION)
            reply, _ = await synth.synthesize("guest", LINE, timing=voice.SpeechTiming.REPLY)
        self.assertNotEqual(question, reply)
        self.assertEqual((self.audio / question).read_bytes(), MP3)
        self.assertEqual((self.audio / reply).read_bytes(), MP3)

    async def test_presenter_keeps_frame_time_if_probe_times_out_or_is_missing(self):
        synth = self.renderer()
        synth.ffprobe = "ffprobe"
        frames = MP3 * 48
        with patch("voice.urllib.request.urlopen", return_value=response(frames)) as post, \
                patch("voice.subprocess.run", side_effect=subprocess.TimeoutExpired("ffprobe", 6)):
            name, duration = await synth.synthesize("host", LINE)
            self.assertAlmostEqual(duration, 144 * 1152 / 44100)
            synth.ffprobe = None
            cached, seconds = await synth.synthesize("host", LINE)
        self.assertEqual(name, cached)
        self.assertAlmostEqual(seconds, duration)
        post.assert_called_once()

    def test_variable_rate_presenter_and_unreadable_audio_use_separate_fallbacks(self):
        path = self.audio / "hostline.mp3"
        # Two complete 24 kHz frames, respectively 64 and 80 kbps.
        pair = b"\xff\xf3\x84\xc0" + bytes(188) + b"\xff\xf3\x96\xc0" + bytes(237)
        path.write_bytes(pair * 160)
        measured = voice._probe_mp3_duration(None, path)
        self.assertAlmostEqual(measured, 320 * 576 / 24000)
        path.write_bytes(b"ID3")
        fallback = voice._probe_mp3_duration(None, path)
        self.assertGreater(fallback, 0)
        self.assertNotEqual(fallback, measured)

    async def test_short_reply_duration_uses_samples_on_render_and_cache_hit_without_ffprobe(self):
        synth = self.renderer(DialogueModel.FLASH)
        frames = MP3 * 18
        with patch("voice.urllib.request.urlopen", return_value=response(frames)) as post:
            for _ in range(2):
                _, seconds = await synth.synthesize("guest", LINE, timing=voice.SpeechTiming.REPLY)
                self.assertAlmostEqual(seconds, 54 * 1152 / 44100)
        post.assert_called_once()

    def test_declared_stream_length_detects_eof_between_complete_frames(self):
        # A mono Info frame declares its total byte count including the Info frame.
        stream = MP3[:21] + b"Info" + (2).to_bytes(4, "big") + len(MP3).to_bytes(4, "big") + MP3[33:]
        tagged = b"ID3\x04\0\0\0\0\0\x02ok" + stream
        self.assertAlmostEqual(voice._mp3_frame_duration(tagged), 2 * 1152 / 44100)
        with self.assertRaises(ValueError):
            voice._mp3_frame_duration(tagged[:-417])

    def test_frame_count_only_xing_detects_missing_whole_frame(self):
        sample = MP3[:21] + b"Xing" + (1).to_bytes(4, "big") + (2).to_bytes(4, "big") + MP3[33:]
        self.assertAlmostEqual(voice._mp3_frame_duration(sample), 2 * 1152 / 44100)
        with self.assertRaises(ValueError):
            voice._mp3_frame_duration(sample[:-417])

    @unittest.skipUnless(aiohttp, "aiohttp unavailable")
    async def test_turbo_one_utterance_commits_audio_only_after_final(self):
        with patch.object(aiohttp.ClientSession, "ws_connect") as connect:
            ws = dialogue_socket(connect, [chunk(MP3[:8]), {**chunk(MP3[8:]), "is_final": True}])
            filename, _ = await self.renderer("eleven_v4_turbo").synthesize("guest", LINE)
        self.assertEqual((self.audio / filename).read_bytes(), MP3)
        url = connect.call_args.args[0]
        self.assertIn("/text-to-dialogue/stream-input?model_id=eleven_v4_turbo", url)
        self.assertNotIn("fake", url)
        self.assertEqual(connect.call_args.kwargs["headers"]["xi-api-key"], "fake")
        self.assertEqual([call.args[0] for call in ws.send_json.await_args_list], [
            {"voices": [VOICE]},
            {"inputs": [{"voice_id": VOICE, "text": LINE, "new_turn": False}]},
            {"close_socket": True},
        ])
        self.fallback.assert_not_called()

    @unittest.skipUnless(aiohttp, "aiohttp unavailable")
    async def test_turbo_cannot_keep_a_turn_waiting_with_empty_frames(self):
        async def stalled():
            yield aiohttp.WSMessage(aiohttp.WSMsgType.TEXT, '{"audio":""}', "")
            await asyncio.Event().wait()

        with patch.object(aiohttp.ClientSession, "ws_connect") as connect:
            ws = dialogue_socket(connect, [])
            ws.__aiter__.side_effect = stalled
            with patch.object(voice, "DIALOGUE_FIRST_AUDIO_TIMEOUT", 0.05):
                async with asyncio.timeout(2):
                    filename, _ = await self.renderer(DialogueModel.TURBO).synthesize("guest", LINE)
        self.assertIsNone(filename)
        self.fallback.assert_called_once()

    @unittest.skipUnless(aiohttp, "aiohttp unavailable")
    async def test_turbo_bad_or_interrupted_stream_never_publishes_partial_voice(self):
        final = {"is_final": True}
        for frames in (
            [chunk(MP3)], [final], [chunk(MP3), {"error": "voice unavailable"}, final],
            [{"audio": "%", **final}], [chunk(MP3), chunk(MP3), final],
            [chunk(b"not audio" * 14), final], [chunk(MP3[:-1]), final],
            [chunk(MP3), {"is_final": "true"}],
        ):
            with self.subTest(frames=frames), patch.object(aiohttp.ClientSession, "ws_connect") as connect:
                dialogue_socket(connect, frames)
                synth = self.renderer(DialogueModel.TURBO)
                self.fallback.reset_mock()
                with patch.object(voice, "MAX_MP3_BYTES", len(MP3)):
                    for attempt in range(2):
                        filename, _ = await synth.synthesize("guest", LINE, key=str(attempt))
                        self.assertIsNone(filename)
                connect.assert_called_once()
                self.assertEqual(self.fallback.call_count, 2)
                self.assertEqual(list(self.audio.iterdir()), [])


if __name__ == "__main__":
    unittest.main()
