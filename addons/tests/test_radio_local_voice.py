"""Real private transport and speaker plan boundaries, without any model or network."""

import asyncio
import io
import json
from pathlib import Path
import shutil
import socket
import struct
import subprocess
import sys
import tempfile
import time
import unittest
import wave
from unittest.mock import Mock, patch
from urllib.parse import urlsplit

sys.path.insert(0, str(Path(__file__).resolve().parents[1] / "radio"))

import local_voice
from models import LiveConfig, SpeechProfile, StationConfig, canonical
from voice import DialogueVoices, SpeechTiming, VoiceSynthesizer, _mp3_frame_duration

CONFIG = """
[participants]
hosts = ["dj"]
panelists = ["guest"]
[local_voices.qwen]
label = "Qwen"
voices = { sohee = "소희", ryan = "라이언" }
version = "v2"
[participants.speech.dj]
models = [{model = "qwen", voice = "sohee"}]
backchannel_models = [{model = "qwen", voice = "ryan"}]
direction = "말끝을 부드럽게"
dialect = "충청"
[participants.speech.guest]
models = [{model = "qwen", voice = "ryan"}, {model = "eleven_flash_v2_5", voice = "studio"}]
"""


class LocalVoiceTests(unittest.IsolatedAsyncioTestCase):
    def setUp(self):
        self.root = Path(self.enterContext(tempfile.TemporaryDirectory()))
        self.path = self.root / "station.toml"
        self.path.write_text(CONFIG, encoding="utf-8")
        self.config = LiveConfig(self.root)
        self.voices = DialogueVoices(self.config, "runtime", audio_dir=self.root)
        self.engine = self.config.station.local_voices["qwen"]

    def test_routes_require_distinct_registered_models_and_permitted_voices(self):
        for before, after in (
            ("local_voices.qwen", "local_voices.runtime"),
            ('voice = "sohee"', 'voice = "file.wav"'),
            ('voice = "sohee"', 'voice = "ryan", command = "echo"'),
            ('model = "qwen", voice = "sohee"', 'model = "runtime", voice = "dj"'),
            ('{model = "qwen", voice = "sohee"}', '"qwen"'),
            ('{model = "qwen", voice = "sohee"}', '"runtime", "runtime"'),
            ('voice = "studio"', 'voice = "../guest"'),
            ('version = "v2"', 'url = "https://invalid.example"'),
            ('version = "v2"', 'timeout_seconds = true'),
            ('backchannel_models = [{model = "qwen", voice = "ryan"}]', 'backchannel_models = []'),
        ):
            self.path.write_text(CONFIG.replace(before, after))
            with self.subTest(after=after), self.assertRaises(ValueError):
                StationConfig.load(self.path)
        with self.assertRaises(ValueError):
            SpeechProfile.parse({"backchannel_models": ["runtime"]})
        with self.assertRaises(ValueError):
            SpeechProfile.parse({"models": [{"model": "supertonic", "voice": "F1"}], "supertonic_voice": "M2"})

    @unittest.skipUnless(shutil.which("ffmpeg"), "requires local audio encoder")
    async def test_local_transport_mastering_voice_selection_and_cache_invalidation(self):
        heard = []

        def render(voice, words, language):
            heard.append((voice, words, language))
            return 24000, b"\x01\x08\xff\xf7" * 3000

        async def speak(timing=SpeechTiming.NORMAL):
            name, seconds = await self.voices.synthesize("dj", "반갑습니다.", timing=timing)
            self.assertTrue(name)
            self.assertGreater(seconds, 0)
            self.assertGreater(_mp3_frame_duration((self.root / name).read_bytes()), 0)
            return name

        with local_voice.reserve_model(self.root, "qwen") as slot, local_voice.listener(slot, self.engine) as server:
            server.settimeout(4)

            def serve_one():
                conn, _ = server.accept()
                with conn:
                    local_voice.serve_request(conn, "qwen", self.engine, render)

            async def uncached(timing=SpeechTiming.NORMAL):
                name, _ = await asyncio.gather(speak(timing), asyncio.to_thread(serve_one))
                return name

            first = await uncached()
            self.assertEqual(first, await speak())
            self.assertNotEqual(first, await uncached(SpeechTiming.BACKCHANNEL))
            self.path.write_text(CONFIG.replace('voice = "sohee"', 'voice = "ryan"'))
            self.config.reload_strict()
            second = await uncached()
            self.assertNotEqual(first, second)
            self.path.write_text(self.path.read_text().replace('"v2"', '"v3"'))
            self.config.reload_strict()
            self.engine = self.config.station.local_voices["qwen"]
            self.assertNotEqual(second, await uncached())
        self.assertEqual(heard, [(v, "반갑습니다.", "ko") for v in ("sohee", "ryan", "ryan", "ryan")])

    async def test_missing_local_engine_never_selects_an_unlisted_backend(self):
        with (
            patch.object(VoiceSynthesizer, "_synth_runtime_tts_sync") as runtime,
            patch.object(VoiceSynthesizer, "_synth_elevenlabs_sync", return_value=False) as paid,
            patch.object(VoiceSynthesizer, "_synth_macos_say_sync") as say,
        ):
            self.assertIsNone((await self.voices.synthesize("dj", "안녕하세요"))[0])
            paid.assert_not_called()
            self.assertIsNone((await self.voices.synthesize("guest", "안녕"))[0])
            paid.assert_called_once()
            runtime.assert_not_called()
            say.assert_not_called()

    def test_paid_alias_never_substitutes_another_speaker(self):
        path = self.root / "voices.json"
        path.write_text(json.dumps({"guest": "privateVoice1"}))
        route = self.config.station.speech["guest"].models[1]
        client = VoiceSynthesizer(self.root, dialogue_model=route, voices_path=path)
        self.assertIsNone(client._voice_id_for("guest"))
        path.write_text(json.dumps({"guest": "privateVoice1", "studio": "anotherVoice2"}))
        self.assertEqual(client._voice_id_for("guest"), "anotherVoice2")

    @unittest.skipUnless(shutil.which("ffmpeg") and shutil.which("ffprobe"), "requires audio encoding and probing")
    async def test_spot_cache_follows_the_selected_voice_model_and_mix(self):
        bed = self.root / "bed"
        bed.mkdir()
        tone = bed / "test.mp3"
        subprocess.run(["ffmpeg", "-v", "error", "-nostdin", "-f", "lavfi", "-i", "sine=frequency=330:duration=2",
                        "-c:a", "libmp3lame", str(tone)], check=True, timeout=10)
        audio = tone.read_bytes()
        voices = self.root / "voices.json"
        voices.write_text(json.dumps({"cm": "CommercialVoice1", "station": "StationVoice1"}))
        client = VoiceSynthesizer(self.root, voices_path=voices, bgm_dirs=(bed,), elevenlabs_model="first-model")
        renders = []

        def answer(request, timeout):
            renders.append((Path(urlsplit(request.full_url).path).name, json.loads(request.data)["model_id"]))
            return io.BytesIO(audio)

        async def spot(kind):
            name, duration = await client.synthesize_spot("guest", "다음 프로그램", kind=kind)
            self.assertIsNotNone(name)
            self.assertGreater(duration, 3.0)  # The two-second source now has an intro and outro.
            return name

        with patch.object(client, "_elevenlabs_key", return_value="fixture"), \
             patch("voice.urllib.request.urlopen", side_effect=answer):
            first = await spot("ad")
            self.assertEqual(first, await spot("commercial"))
            promo = await spot("promo")
            voices.write_text(json.dumps({"guest": "NewVoice1234", "cm": "CommercialVoice1"}))
            changed = await spot("ad")
            client.elevenlabs_model = "second-model"
            last = await spot("cm")
            self.assertEqual(last, await spot("ad"))
        self.assertEqual(len({first, promo, changed, last}), 4)
        self.assertEqual(renders, [("CommercialVoice1", "first-model"), ("StationVoice1", "first-model"),
                                   ("NewVoice1234", "first-model"), ("NewVoice1234", "second-model")])

    async def test_paid_voice_and_cache_use_the_same_mapping_snapshot(self):
        route = self.config.station.speech["guest"].models[1]
        client = VoiceSynthesizer(self.root, dialogue_model=route)
        audio = (b"\xff\xfb\x90\xc0" + bytes(413)) * 3
        with (
            patch.object(client, "_voice_id_for", side_effect=["studioVoice1", "studioVoice2"]),
            patch.object(client, "_elevenlabs_key", return_value="fixture"),
            patch.object(client, "_master_audio_bytes", return_value=audio),
            patch("voice.urllib.request.urlopen") as post,
        ):
            reply = post.return_value.__enter__.return_value
            reply.status, reply.headers, reply.read.return_value = 200, {}, audio
            first, _ = await client.synthesize("guest", "안녕")
            second, _ = await client.synthesize("guest", "안녕")
            self.assertTrue(first and second)
            self.assertNotEqual(first, second)
            self.assertIn("/studioVoice1/", post.call_args_list[0].args[0].full_url)
            self.assertIn("/studioVoice2/", post.call_args_list[1].args[0].full_url)

    def local_request(self, *, directory=None, **changes):
        query = {"route": {"model": "qwen", "voice": "sohee"}, "version": "v2",
                 "language": "ko", "text": "공개되지 않은 문장"}
        return subprocess.run([self.config.program, "radio-local-voice", "--data-dir", str(directory or self.root)],
                              input=canonical({**query, **changes}), capture_output=True, timeout=6)

    def test_native_client_rejects_stale_or_unknown_routes_before_sending_words(self):
        wrong = (({"route": {"model": "qwen", "voice": "other"}}, b"unregistered_route\n"),
                 ({"route": {"model": "other", "voice": "sohee"}}, b"unregistered_route\n"),
                 ({"version": "v1"}, b"unregistered_route\n"),
                 ({"route": {"model": "runtime"}}, b"unregistered_route\n"),
                 ({"text": "a" * 17000}, b"invalid_request\n"), ({"path": "/other"}, b"invalid_request\n"))
        with local_voice.reserve_model(self.root, "qwen") as slot, local_voice.listener(slot, self.engine) as server:
            # A second station can register the same names and version.
            # Its client cannot use this station's endpoint.
            other = self.root / "other"
            other.mkdir(mode=0o700)
            (other / "station.toml").write_text(CONFIG)
            refused = self.local_request(directory=other)
            self.assertNotEqual(refused.returncode, 0)
            self.assertEqual(refused.stderr, b"endpoint_unavailable\n")
            for fields, reason in wrong:
                with self.subTest(fields=list(fields)):
                    result = self.local_request(**fields)
                    self.assertNotEqual(result.returncode, 0)
                    self.assertEqual((result.stdout, result.stderr), (b"", reason))
            path = local_voice.bound_socket(self.root, "qwen")
            path.chmod(0o666)
            try:
                refused = self.local_request()
                self.assertNotEqual(refused.returncode, 0)
                self.assertEqual(refused.stderr, b"unsafe_endpoint\n")
            finally:
                path.chmod(0o600)
            server.setblocking(False)
            with self.assertRaises(BlockingIOError):
                server.accept()

    def test_only_complete_client_status_codes_reach_the_station_log(self):
        route = self.config.station.speech["dj"].models[0]
        client = VoiceSynthesizer(self.root, dialogue_model=route, config=self.config, ffmpeg="ffmpeg")
        for raw, reason in ((b"timeout\n", "timeout"), (b"timeout\nprivate text", "exit 1"),
                            (b"private text", "exit 1"), (b"\xff", "exit 1")):
            receipt = subprocess.CompletedProcess([], 1, stdout=b"private text", stderr=raw)
            with self.subTest(raw=raw), patch("voice.run_fed", return_value=receipt), self.assertLogs("radio.voice") as log:
                self.assertFalse(client._synth_local_sync("private text", self.root / "out", "ko", SpeechTiming.NORMAL))
                message, = log.records
                self.assertEqual(message.getMessage(), f"Local speech model qwen unavailable ({reason})")

    async def test_native_client_rejects_malformed_pcm_and_expires_without_a_retry(self):
        self.path.write_text(CONFIG.replace('version = "v2"', 'version = "v2"\ntimeout_seconds = 1'))
        header = local_voice.HEADER.pack
        valid = header(24000, 2) + b"\x00\x00"
        with local_voice.reserve_model(self.root, "qwen") as slot, local_voice.listener(slot, self.engine) as server:
            server.settimeout(4)

            def reply(body):
                conn, _ = server.accept()
                with conn:
                    until = time.monotonic() + 3
                    length, = struct.unpack("!I", local_voice.receive(conn, 4, until))
                    asked = json.loads(local_voice.receive(conn, length, until))
                    self.assertEqual((asked["model"], asked["voice"], asked["version"]), ("qwen", "sohee", "v2"))
                    received = time.monotonic()
                    self.assertGreater(asked["deadline"], received)
                    # A deadline made with a clock that includes macOS sleep can be too far ahead.
                    self.assertLessEqual(asked["deadline"], received + 1)
                    if body is None:
                        conn.settimeout(4)
                        self.assertEqual(conn.recv(1), b"")
                    else:
                        conn.sendall(body)

            invalid = (header(7999, 2), header(48001, 2), header(24000, 0), header(24000, 3), header(48000, 0xffffffff))
            cases = [(body, b"incomplete_pcm\n") for body in (b"", valid[:7], valid[:-1])]
            cases.extend((body, b"invalid_pcm\n") for body in invalid)
            cases.extend([(valid + b"x", b"trailing_data\n"), (None, b"timeout\n"), (valid, b"")])
            for body, reason in cases:
                with self.subTest(body=body):
                    result, _ = await asyncio.gather(asyncio.to_thread(self.local_request), asyncio.to_thread(reply, body))
                    if body == valid:
                        self.assertEqual(result.returncode, 0)
                        with wave.open(io.BytesIO(result.stdout), "rb") as output:
                            self.assertEqual((output.getframerate(), output.readframes(2)), (24000, b"\x00\x00"))
                    else:
                        self.assertNotEqual(result.returncode, 0)
                        self.assertEqual((result.stdout, result.stderr), (b"", reason))
            server.setblocking(False)
            with self.assertRaises(BlockingIOError):
                server.accept()

    def test_stale_or_unregistered_local_work_never_enters_model(self):
        render = Mock()
        for override in ({"version": "v1"}, {"model": "runtime"}, {"deadline": 0}, {"voice": "other"}):
            with self.subTest(override=override):
                client, server = socket.socketpair()
                with client, server:
                    payload = canonical(dict({"model": "qwen", "version": "v2", "voice": "sohee",
                                              "text": "한 마디", "language": "ko",
                                              "deadline": time.monotonic() + 5}, **override))
                    client.sendall(struct.pack("!I", len(payload)) + payload)
                    with self.assertRaises(ValueError):
                        local_voice.serve_request(server, "qwen", self.engine, render)
        render.assert_not_called()

    def test_longer_reloaded_timeout_is_accepted_by_a_warm_model(self):
        client, server = socket.socketpair()
        with client, server:
            request = canonical({"model": "qwen", "version": "v2", "voice": "sohee",
                                 "text": "안녕하세요", "language": "ko", "deadline": time.monotonic() + 60})
            client.sendall(struct.pack("!I", len(request)) + request)
            local_voice.serve_request(server, "qwen", self.engine, lambda *_: (24000, bytes(20)))
            self.assertEqual(client.recv(8), local_voice.HEADER.pack(24000, 20))

    def test_protocol_rejects_truncation_and_unsafe_destinations(self):
        with local_voice.reserve_model(self.root, "qwen") as slot, local_voice.listener(slot, self.engine):
            with self.assertRaises(BlockingIOError), local_voice.reserve_model(self.root, "qwen"):
                self.fail("two owners")
            path = local_voice.bound_socket(self.root, "qwen")
            path.chmod(0o666)
            with self.assertRaises(ValueError):
                local_voice.bound_socket(self.root, "qwen")
        self.assertFalse(path.exists())
        for rate, size in ((24000, 3), (24000, 0), (24000, 2 ** 32 - 2), (1, 48000)):
            with self.assertRaises(ValueError):
                local_voice.check_pcm(rate, size)
        client, server = socket.socketpair()
        with server:
            client.close()
            with self.assertRaises(ValueError):
                local_voice.receive(server, 8, time.monotonic() + 1)
