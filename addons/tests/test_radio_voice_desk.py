"""Authenticated Radio speaker controls. No live station, cloud APIs or device audio."""

import asyncio
import base64
import fcntl
import json
import os
from io import BytesIO
from urllib.error import HTTPError, URLError
from pathlib import Path
import sys
import tempfile
import unittest
from unittest.mock import patch

HERE = Path(__file__).resolve().parent
sys.path[:0] = [str(HERE), str(HERE.parent), str(HERE.parent / "radio")]

from worker import RadioWorker, StationHost
from air import AirEngine, LocalPlayback
from models import LiveConfig
from radio_mcp import frame_bytes
from search import TrackSearcher
from store import RadioStore
from voice import DialogueVoices, SpeechTiming, VoiceSynthesizer
from voice_health import Engine, Reason
import local_voice
import test_radio_store_in_ocaml as records

SOURCE = """# keep this note
[station]
name = "연습실"
[participants]
hosts = ["radio.dj"]
panelists = ["collector"]
standby_hosts = ["relief"]
newsroom = ["reporter"]
[participants.speech."radio.dj"]
# keeper comment
models = [
  "supertonic"
]
supertonic_voice = "F1"

[participants.speech.collector] # keep this too
direction = "박자를 들어요"
models = ["runtime"]

[local_voices.qwen]
label = "커스텀"
voices = { sohee = "소희" }
"""
PROFILE = {"dialect": "부산", "direction": '가볍게 "안녕"으로 연다.',
           "models": [{"model": "qwen", "voice": "sohee"}, {"model": "runtime"}],
           "backchannel_models": [{"model": "supertonic", "voice": "F2"}]}


class VoiceDeskTests(unittest.IsolatedAsyncioTestCase):
    def setUp(self):
        self.root = Path(self.enterContext(tempfile.TemporaryDirectory()))
        self.path = self.root / "station.toml"
        self.path.write_text(SOURCE)
        self.config = LiveConfig(self.root)
        self.store = RadioStore(self.root / "state")
        self.addCleanup(self.store.close)
        self.voice = VoiceSynthesizer(self.store.audio_dir, voices_path=self.config.voices_path)
        self.voices = DialogueVoices(self.config, "runtime", audio_dir=self.store.audio_dir,
                                     voices_path=self.config.voices_path, health=self.voice.health)
        self.air = AirEngine(self.store, self.config, self.voice, local_playback=LocalPlayback(enabled=False),
                             dialogue_voice=self.voices)
        self.addAsyncCleanup(self.air.shutdown)
        self.host = StationHost("masc-addon-worker", self.root / "state", self.root, 524288)
        self.addAsyncCleanup(self.host.close)
        self.worker = RadioWorker(self.store, self.config, TrackSearcher(self.store, allow_youtube=False),
                                  self.air, station_host=self.host)
        self.key = self.enterContext(patch.object(VoiceSynthesizer, "_elevenlabs_key", return_value="fake-private-key"))

    async def invoke(self, action, *, expected="confirmed", **kwargs):
        result = await self.worker.call("lane_operator", {
            "tool": "radio_voices", "arguments": {"action": action, **kwargs},
        })
        data = result["structuredContent"]
        self.assertEqual(data["status"], expected, data.get("result", {}).get("message"))
        return data["result"]

    async def test_health_is_an_operator_read_without_an_audition_or_provider_call(self):
        args = {"tool": "radio_voices", "arguments": {"action": "health"}}
        denied = await self.worker.call("lane_call", {"caller": {"kind": "keeper", "name": "radio.dj"}, **args})
        self.assertEqual(denied["structuredContent"]["code"], "operator_only")
        with patch("voice.urllib.request.urlopen") as provider, patch.object(VoiceSynthesizer, "_synthesize_sync") as synth:
            reply = (await self.worker.call("lane_operator", args))["structuredContent"]
            self.assertEqual(reply["io.github.jeong-sik/masc.observation-effect"], "reads_only")
            self.assertEqual(reply["result"], {"elevenlabs_key": "untested", "latest_render": None, "engines": []})
            self.key.return_value = None
            self.assertEqual((await self.invoke("health"))["elevenlabs_key"], "missing")
            await self.invoke("health", speaker="radio.dj", expected="failed_before_effect")
            provider.assert_not_called()
            synth.assert_not_called()

    def runtime_program(self):
        program = self.root / "masc"
        program.write_text("""#!/usr/bin/env python3
import os, sys
from pathlib import Path
args = sys.argv[1:]
assert args[0] == "voice-render" and "--status-fd" in args
fd = int(args[args.index("--status-fd") + 1])
assert fd > 2
root = Path(args[args.index("--base-path") + 1])
with (root / "calls").open("ab") as f:
    f.write(b"x")
code = sys.stdin.buffer.read()
print("private diagnosis provider_http_503", file=sys.stderr)
if code != b"missing":
    with open("/dev/fd/" + str(fd), "wb") as status:
        status.write(code)
sys.stdout.buffer.write(b"unusable audio on error")
sys.exit(2 if code == b"provider_http_402" else 1)
""")
        program.chmod(0o700)
        return VoiceSynthesizer(self.store.audio_dir, base_path=self.root, runtime_tts=str(program),
                                dialogue_model="runtime", health=self.voice.health)

    async def test_runtime_refusal_survives_the_fallback_and_the_rest_before_another_attempt(self):
        reader = self.runtime_program()

        def fallback(speaker, words, dest, language, **_):
            dest.write_bytes(b"fallback recording")
            return True

        with (patch.object(reader, "_synth_supertonic_sync", fallback),
              patch("voice._probe_mp3_duration", return_value=1.0),
              self.assertLogs("radio.voice", level="WARNING") as logged):
            name, _ = await reader.synthesize("collector", "provider_http_429")
            self.assertEqual((self.store.audio_dir / name).read_bytes(), b"fallback recording")
            status = await self.invoke("health")
            self.assertEqual(status["elevenlabs_key"], "untested")
            latest = status["latest_render"]
            self.assertEqual((latest["requested"], latest["used"], latest["fallback"]),
                             ("runtime", "supertonic", True))
            engines = {v["engine"]: v for v in status["engines"]}
            failure = engines["runtime"]["failure"]
            self.assertEqual((failure["reason"], failure["http_status"]), ("http", 429))
            self.assertIsNone(engines["runtime"]["last_success_at"])
            self.assertEqual(engines["supertonic"]["last_success_at"], latest["at"])
            await reader.synthesize("collector", "a different line during cooldown")
            again = await self.invoke("health")
            self.assertEqual(next(v for v in again["engines"] if v["engine"] == "runtime"), engines["runtime"])
        self.assertEqual((self.root / "calls").read_bytes(), b"x")
        self.assertIn("provider_http_429", str(logged.output))
        self.assertNotIn("provider_http_429", str(status))
        for private in ("private diagnosis", "unusable audio", "provider_http_503"):
            self.assertNotIn(private, str((status, logged.output)))

    async def test_only_an_exact_provider_status_on_exit_one_can_report_http(self):
        dest = self.root / "never.mp3"
        for code, reason, status in (
            ("provider_http_401", "http", 401), ("provider_http_200", "unavailable", None),
            ("http_429", "unavailable", None), ("provider_http_402", "unavailable", None),
            ("provider_http_429 private", "unavailable", None), ("missing", "unavailable", None),
            ("server_not_running", "unavailable", None), ("private_detail", "unavailable", None),
            ("provider_timeout", "timeout", None), ("invalid_audio", "invalid_audio", None),
        ):
            with self.subTest(code=code), self.assertLogs("radio.voice", level="WARNING") as logs:
                self.assertFalse(self.runtime_program()._synth_runtime_tts_sync("collector", code, dest))
                self.assertFalse(dest.exists())
                result = await self.invoke("health")
                self.assertEqual(result["elevenlabs_key"], "untested")
                runtime, = result["engines"]
                self.assertEqual((runtime["failure"]["reason"], runtime["failure"]["http_status"]),
                                 (reason, status))
                self.assertNotIn("private", str(result))
            if code in ("server_not_running", "http_429"):
                self.assertIn(code, str(logs.output))
            self.assertNotIn("private", str(logs.output))

    async def test_invalid_key_stops_other_station_voices_and_rotation_recovers_without_restarting(self):
        self.config.voices_path.write_text('{"collector":"privateVoiceId1","default":"privateVoiceId2"}')
        self.path.write_text(SOURCE.replace('models = ["runtime"]', 'models = ["eleven_flash_v2_5", "runtime"]'))
        self.config.reload_strict()
        private = "sensitive provider response"
        body = json.dumps({"detail": {"status": "invalid_api_key", "message": private}}).encode()
        denied = HTTPError("https://unused.invalid", 401, private, {}, BytesIO(body))

        def runtime(speaker, words, dest, **_):
            dest.write_bytes(b"runtime")
            return True

        with (patch("voice.urllib.request.urlopen", side_effect=[denied, BytesIO(b"audio")]) as provider,
              patch.object(VoiceSynthesizer, "_master_audio_bytes", return_value=b"voice"),
              patch.object(VoiceSynthesizer, "_synth_runtime_tts_sync", side_effect=runtime),
              patch("voice._probe_mp3_duration", return_value=1.0)):
            with self.assertLogs("radio.voice", level="WARNING") as logged:
                first, _ = await self.voices.synthesize("collector", "first sentence")
            self.assertIsNotNone(first)
            observed = await self.invoke("health")
            self.assertEqual(observed["elevenlabs_key"], "rejected")
            self.assertEqual(observed["latest_render"]["requested"], "flash")
            self.assertEqual(observed["latest_render"]["used"], "runtime")
            self.assertTrue(observed["latest_render"]["fallback"])
            engines = {entry["engine"]: entry for entry in observed["engines"]}
            self.assertEqual(engines["flash"]["failure"]["reason"], "invalid_api_key")
            self.assertEqual(engines["flash"]["failure"]["http_status"], 401)
            self.assertIsNone(engines["flash"]["last_success_at"])
            self.assertEqual(engines["runtime"]["last_success_at"], observed["latest_render"]["at"])
            for secret in ("first sentence", private, "fake-private-key", "privateVoiceId1", "collector", str(self.root)):
                self.assertNotIn(secret, json.dumps(observed) + str(logged.output))
            second, _ = await self.voice.synthesize("reporter", "next sentence")
            self.assertIsNotNone(second)
            self.assertEqual(provider.call_count, 1)
            self.key.return_value = "changed-key"
            self.assertEqual((await self.invoke("health"))["elevenlabs_key"], "untested")
            final, _ = await self.voice.synthesize("reporter", "new sentence")
            self.assertIsNotNone(final)
            self.assertEqual(provider.call_count, 2)
            recovered = await self.invoke("health")
            self.assertEqual(recovered["elevenlabs_key"], "accepted")
            self.assertFalse(recovered["latest_render"]["fallback"])
            self.assertEqual(recovered["latest_render"]["used"], "elevenlabs")
            # The configured Flash route did not produce the first clip.
            # Only a hit on the engine that made a recording reuses it.
            self.assertEqual((await self.voice.synthesize("reporter", "new sentence"))[0], final)
            self.assertEqual(await self.invoke("health"), recovered)
            self.assertEqual(provider.call_count, 2)

    async def test_only_an_explicit_key_refusal_disables_other_speakers(self):
        self.config.voices_path.write_text('{"default":"privateVoiceId2"}')
        for index, (status, body, reason) in enumerate((
            (401, b"not json", "http"),
            (401, b'{"detail":{"status":"quota_exceeded"}}', "quota_exceeded"),
            (401, b'{"message":"invalid_api_key"}', "http"),
            (401, b'{"detail":{"status":"invalid_api_key"}}' + b" " * 4096, "http"),
            (404, b'{"detail":{"status":"voice_not_found"}}', "voice_not_found"),
            (404, b'{"detail":{"status":"invalid_api_key"}}', "http"),
        )):
            with self.subTest(status=status, reason=reason):
                self.key.return_value = f"test-credential-{index}"
                other = VoiceSynthesizer(self.store.audio_dir, voices_path=self.config.voices_path,
                                         health=self.voice.health)
                denied = HTTPError("https://unused.invalid", status, "refused", {}, BytesIO(body))
                with (patch("voice.urllib.request.urlopen", side_effect=[denied, BytesIO(b"audio")]) as provider,
                      patch.object(VoiceSynthesizer, "_master_audio_bytes", return_value=b"voice")):
                    dest = self.root / "trial.mp3"
                    self.assertFalse(self.voice._synth_elevenlabs_sync("reporter", "words", dest, "ko"))
                    snapshot = await self.invoke("health")
                    self.assertEqual(snapshot["elevenlabs_key"], "unconfirmed" if status == 401 else "untested")
                    self.assertEqual(snapshot["engines"][0]["failure"]["http_status"], status)
                    self.assertEqual(snapshot["engines"][0]["failure"]["reason"], reason)
                    self.assertTrue(other._synth_elevenlabs_sync("reporter", "other words", dest, "ko"))
                    self.assertEqual(provider.call_count, 2)

    async def test_concurrent_renderers_keep_their_own_fallback_and_restore_it_afterwards(self):
        health = self.voices.health
        entered, go = asyncio.Event(), asyncio.Event()

        async def alternate():
            with health.route(Engine.PRESET):
                entered.set()
                await go.wait()
                # A second preset with a different voice uses the same engine.
                await asyncio.to_thread(health.rendered, Engine.PRESET, Engine.PRESET)

        job = asyncio.create_task(alternate())
        await entered.wait()
        try:
            await asyncio.to_thread(health.rendered, Engine.RUNTIME, Engine.RUNTIME)
            direct = (await self.invoke("health"))["latest_render"]
            self.assertFalse(direct["fallback"])
            self.assertEqual(direct["requested"], "runtime")
        finally:
            go.set()
            await job
        self.assertTrue((await self.invoke("health"))["latest_render"]["fallback"])
        await asyncio.to_thread(health.rendered, Engine.PRESET, Engine.PRESET)
        self.assertFalse((await self.invoke("health"))["latest_render"]["fallback"])

    async def test_a_late_refusal_cannot_disable_the_new_key(self):
        health = self.voices.health
        first_key = self.key.return_value
        previous = health.begin(first_key)
        self.assertFalse(self.voice._cooling(previous))
        self.key.return_value = "replacement"
        current = health.begin(self.key.return_value)
        self.assertFalse(self.voice._cooling(current))
        health.accepted(current)
        health.rendered(Engine.FLASH, Engine.FLASH)
        recovered = await self.invoke("health")
        self.voice._rest(previous, 120.0)
        self.assertFalse(self.voice._cooling(current))
        health.failed(Engine.FLASH, Reason.INVALID_KEY, tag=previous, status=401)
        result = await self.invoke("health")
        self.assertEqual(result["elevenlabs_key"], "accepted")
        self.assertEqual(result, recovered)
        self.assertIsNotNone(health.begin(self.key.return_value))
        # Return to the same key while a request from its first use is still outstanding.
        self.key.return_value = first_key
        restored = health.begin(first_key)
        self.assertFalse(self.voice._cooling(restored))
        health.accepted(restored)
        health.rendered(Engine.FLASH, Engine.FLASH)
        before = await self.invoke("health")
        self.voice._rest(previous, 120.0)
        health.failed(Engine.FLASH, Reason.INVALID_KEY, tag=previous, status=401)
        self.assertEqual(await self.invoke("health"), before)
        self.assertFalse(self.voice._cooling(restored))
        self.assertIsNotNone(health.begin(first_key))

    async def test_transport_timeout_including_a_wrapped_connection_timeout(self):
        self.config.voices_path.write_text('{"default":"privateVoiceId2"}')
        for failure, expected in ((TimeoutError(), "timeout"), (URLError(TimeoutError()), "timeout"),
                                  (URLError(ConnectionRefusedError()), "connection")):
            with self.subTest(failure=failure), patch("voice.urllib.request.urlopen", side_effect=failure):
                dest = self.root / "trial.mp3"
                self.assertFalse(self.voice._synth_elevenlabs_sync("reporter", "words", dest, "ko"))
                seen = await self.invoke("health")
                self.assertEqual(seen["engines"][0]["failure"]["reason"], expected)
                self.assertEqual(seen["elevenlabs_key"], "untested")

    async def test_an_in_flight_transport_failure_does_not_cover_a_new_success(self):
        self.config.voices_path.write_text('{"default":"privateVoiceId2"}')
        health = self.voices.health

        def replace_then_timeout(*_args, **_kwargs):
            self.key.return_value = "replacement"
            current = health.begin(self.key.return_value)
            health.accepted(current)
            health.rendered(Engine.RECORDED, Engine.RECORDED)
            raise TimeoutError()

        with patch("voice.urllib.request.urlopen", side_effect=replace_then_timeout):
            self.assertFalse(self.voice._synth_elevenlabs_sync("reporter", "words", self.root / "trial.mp3", "ko"))
        result = await self.invoke("health")
        self.assertEqual(result["elevenlabs_key"], "accepted")
        self.assertIsNotNone(result["engines"][0]["last_success_at"])
        self.assertIsNone(result["engines"][0]["failure"])

    async def test_only_the_operator_gets_the_catalog_and_only_aliases_are_returned(self):
        self.config.voices_path.write_text(json.dumps({"studio": "privateVoiceId1"}))
        self.assertNotIn("radio_voices", {t["name"] for t in self.worker.tools})
        refused = await self.worker.call("lane_call", {
            "caller": {"kind": "keeper", "name": "radio.dj"}, "tool": "radio_voices",
            "arguments": {"action": "status"},
        })
        self.assertEqual(refused["structuredContent"]["code"], "operator_only")
        status = await self.invoke("status")
        data = json.dumps(status)
        for hidden in ("privateVoiceId1", "fake-private-key", str(self.root)):
            self.assertNotIn(hidden, data)
        self.assertIn("studio", data)
        self.assertEqual({r["speaker"] for r in status["speakers"]}, {"radio.dj", "collector", "relief", "reporter"})
        self.assertEqual(next(m["voices"] for m in status["models"] if m["model"] == "qwen"),
                         [{"id": "sohee", "label": "소희"}])

    async def test_save_round_trip_and_reset_do_not_change_other_speakers_or_schedule(self):
        status = await self.invoke("status")
        saved = await self.invoke("save", revision=status["revision"], speaker="radio.dj", profile=PROFILE)
        self.assertNotEqual(saved["revision"], status["revision"])
        self.assertEqual(self.path.stat().st_mode & 0o777, 0o600)
        self.assertIn("# keep this note", self.path.read_text())
        self.assertIn("# keeper comment", self.path.read_text())
        self.assertTrue(self.path.read_text().endswith(SOURCE[SOURCE.index("[participants.speech.collector]"):]))
        self.assertEqual(self.config.station.speech["radio.dj"].document(), PROFILE)
        self.assertEqual(LiveConfig(self.root).station.speech["radio.dj"].document(), PROFILE)
        saved = await self.invoke("save", revision=saved["revision"], speaker="reporter", profile=PROFILE)
        self.assertEqual(self.config.station.speech["reporter"].document(), PROFILE)
        updated = {**PROFILE, "direction": "뉴스는 천천히"}
        saved = await self.invoke("save", revision=saved["revision"], speaker="reporter", profile=updated)
        self.assertEqual(LiveConfig(self.root).station.speech["reporter"].document(), updated)
        await self.invoke("save", revision=saved["revision"], speaker="radio.dj", profile={})
        self.assertIsNone(self.air.speaker_voice("radio.dj"))
        self.assertEqual(self.config.station.speech["reporter"].document(), updated)

    async def test_stale_invalid_and_unregistered_writes_never_edit_toml(self):
        original = await self.invoke("status")
        for speaker, profile in (("radio.dj", {"models": ["missing"]}), ("intruder", PROFILE),
                                 ("radio.dj", {"models": [{"model": "qwen", "voice": "not-installed"}]})):
            await self.invoke("save", revision=original["revision"], speaker=speaker, profile=profile,
                              expected="failed_before_effect")
        self.assertEqual(self.path.read_text(), SOURCE)
        changed = SOURCE + "\n# operator saved this\n"
        self.path.write_text(changed)
        with patch.object(self.air, "notify_change") as changed_file:
            await self.invoke("save", revision=original["revision"], speaker="radio.dj", profile=PROFILE,
                              expected="failed_before_effect")
            changed_file.assert_not_called()
        self.assertEqual(self.path.read_text(), changed)
        self.assertFalse(list(self.root.glob("*.tmp")))

    async def test_the_renderer_reports_capabilities_and_never_delegates_preview_or_secrets(self):
        query = {"tool": "radio_voices", "arguments": {"action": "status"}}
        self.config.voices_path.write_text('{"studio":"notForThePipe1"}')
        with (patch.dict(self.voices.options, ffmpeg="ffmpeg"),
              local_voice.reserve_model(self.root, "qwen") as slot,
              local_voice.listener(slot, self.config.station.local_voices["qwen"]) as server,
              patch.object(self.host, "_exchange", wraps=self.host._exchange) as sent):
            page = await self.invoke("status")
            frame, = sent.await_args.args
            # A stale endpoint with the right stamp and a concurrent reader
            # has no exclusive owner. Neither status read may contact the model.
            fcntl.flock(slot[1], fcntl.LOCK_SH | fcntl.LOCK_NB)
            stale = await self.invoke("status")
            self.assertIs(next(m["available"] for m in stale["models"] if m["model"] == "qwen"), False)
            server.setblocking(False)
            with self.assertRaises(BlockingIOError):
                server.accept()
        self.assertEqual(frame[:3], ["lane_operator", False, query])
        equipment = frame[3]["voice_equipment"]
        for secret in ("notForThePipe1", "fake-private-key", str(self.root)):
            self.assertNotIn(secret, json.dumps(frame))
        self.assertIs(equipment["elevenlabs_key"], True)
        self.assertEqual(page["default_model"], "runtime")
        self.assertIs(equipment["ffmpeg"], True)
        self.assertNotIn("local_running", equipment)
        self.assertIs(next(m["available"] for m in page["models"] if m["model"] == "qwen"), True)
        for invalid in (None, {}, {**equipment, "runtime": 1}, {**equipment, "ffmpeg": 1},
                        {**equipment, "local_running": ["qwen"]},
                        {**equipment, "presets": ["../bad"]}, {**equipment, "voices": {"studio": "ab"}}):
            with self.subTest(invalid=invalid):
                answer, changed = await self.host.operator(query, equipment=invalid, previous_pending=False)
                self.assertFalse(changed)
                self.assertEqual(answer["structuredContent"]["status"], "failed_before_effect")
        for action in ("health", "preview", "preview_result"):
            reply, changed = await self.host.operator(
                {"tool": "radio_voices", "arguments": {"action": action}},
                previous_pending=False, equipment=equipment)
            self.assertFalse(changed)
            self.assertEqual(reply["structuredContent"]["status"], "failed_before_effect")
        busy = await self.worker.call("lane_operator", query, previous_pending=True)
        self.assertEqual(busy["structuredContent"]["result"]["code"], "controller_busy")
        forged = await self.worker.call("lane_operator", {**query, "voice_equipment": equipment})
        self.assertEqual(forged["structuredContent"]["status"], "failed_before_effect")
        self.assertEqual(self.path.read_text(), SOURCE)

    async def test_only_a_published_profile_notifies_the_station(self):
        revision = (await self.invoke("status"))["revision"]
        with patch.object(self.air, "notify_change") as notify:
            directory = os.open(self.root, os.O_RDONLY | os.O_DIRECTORY)
            try:
                fcntl.flock(directory, fcntl.LOCK_EX | fcntl.LOCK_NB)
                refusal = await self.invoke("save", revision=revision, speaker="radio.dj", profile=PROFILE,
                                            expected="failed_before_effect")
                self.assertEqual(refusal, {"code": "refused", "message": "Another station edit is in progress"})
                notify.assert_not_called()
                self.assertEqual(self.path.read_text(), SOURCE)
            finally:
                os.close(directory)
            result = await self.invoke("save", revision=revision, speaker="radio.dj", profile=PROFILE)
            await self.invoke("save", revision=result["revision"], speaker="radio.dj", profile=PROFILE)
            notify.assert_called_once_with(None, "channel_config", category="config")

    async def test_reordering_aliases_preserves_the_revision_and_a_collision_refuses_the_save(self):
        path = self.config.voices_path
        voices = {"warm": "privateVoiceId1", "studio": "privateVoiceId2"}
        path.write_text(json.dumps(voices))
        revision = (await self.invoke("status"))["revision"]
        path.write_text(json.dumps(dict(reversed(list(voices.items())))))
        self.assertEqual((await self.invoke("status"))["revision"], revision)
        path.write_text(json.dumps({**voices, " studio ": "privateVoiceId3"}))
        result = await self.invoke("save", revision=revision, speaker="radio.dj", profile=PROFILE,
                                   expected="failed_before_effect")
        self.assertEqual(result, {"code": "refused", "message": "Choose distinct names for voice mappings in voices.json"})
        self.assertEqual(self.path.read_text(), SOURCE)

    async def test_unreadable_voice_mapping_identifies_the_file_without_exposing_its_contents(self):
        path = self.config.voices_path
        path.write_text('{"studio":"privateVoiceId1"')
        expected = {"code": "refused", "message": "Check the format and permissions of voices.json before editing"}
        self.assertEqual(await self.invoke("status", expected="failed_before_effect"), expected)
        path.unlink()
        target = self.root / "other.json"
        target.write_text('{"studio":"privateVoiceId2"}')
        path.symlink_to(target)
        self.assertEqual(await self.invoke("status", expected="failed_before_effect"), expected)
        self.assertEqual(self.path.read_text(), SOURCE)

    async def test_oversize_alias_catalog_refuses_before_editing_or_exceeding_lane_frame(self):
        self.config.voices_path.write_text(json.dumps({f"studio{i}": "privateVoiceId1" for i in range(8000)}))
        await self.invoke("status", expected="failed_before_effect")
        revision = self.worker._voice_desk._preview_inputs()[-1]
        await self.invoke("save", speaker="radio.dj", revision=revision, profile=PROFILE,
                          expected="failed_before_effect")
        self.assertEqual(self.path.read_text(), SOURCE)

    async def test_an_unmapped_exclusive_paid_voice_is_refused_before_save_or_preview(self):
        self.config.voices_path.write_text('{"studio":"voiceAliasId1"}')
        revision = (await self.invoke("status"))["revision"]
        for route in ({"model": "eleven_flash_v2_5"}, {"model": "eleven_v4_turbo", "voice": "missing"}):
            await self.invoke("preview", revision=revision, speaker="collector", text="안녕", route=route,
                              allow_paid=True, expected="failed_before_effect")
            await self.invoke("save", revision=revision, speaker="collector",
                              profile={"models": ["runtime"], "backchannel_models": [route]},
                              expected="failed_before_effect")
        self.assertEqual(self.path.read_text(), SOURCE)

    async def test_changing_only_a_voice_mapping_during_save_refuses_the_write(self):
        path = self.config.voices_path
        path.write_text('{"studio": "originalVoice1"}')
        revision = (await self.invoke("status"))["revision"]
        request = {"action": "save", "revision": revision, "speaker": "radio.dj", "profile": PROFILE}
        equipment = self.worker._voice_desk.equipment()
        for phase, effect in (("staged", "nothing"), ("published", "started")):
            with self.subTest(phase=phase):
                path.write_text('{"studio":"originalVoice1"}')
                mapping = '{"studio":"updatedVoice2"}'
                [receipt] = await asyncio.to_thread(records.ask, self.root / "driver", [
                    ["observe profile", str(self.path), equipment, request, phase, mapping]])
                self.assertEqual(receipt, {"ok": {"changed": effect, "failure": "invalid"}})
                self.assertEqual(path.read_text(), mapping)
                self.assertFalse(list(self.root.glob("*.tmp")))
                if phase == "staged":
                    self.assertEqual(self.path.read_text(), SOURCE)
                else:
                    self.assertEqual(LiveConfig(self.root).station.speech["radio.dj"].document(), PROFILE)

    async def test_only_reordering_aliases_during_staging_keeps_the_approved_mappings(self):
        path = self.config.voices_path
        path.write_text('{"studio":"originalVoice1","warm":"otherVoice2"}')
        revision = (await self.invoke("status"))["revision"]
        request = {"action": "save", "revision": revision, "speaker": "radio.dj", "profile": PROFILE}
        mapping = '{"warm":"otherVoice2","studio":"originalVoice1"}'
        [receipt] = await asyncio.to_thread(records.ask, self.root / "driver", [
            ["observe profile", str(self.path), self.worker._voice_desk.equipment(), request, "staged", mapping]])
        self.assertEqual(receipt, {"ok": {"changed": "done", "failure": None}})
        self.assertEqual(path.read_text(), mapping)
        self.assertEqual(LiveConfig(self.root).station.speech["radio.dj"].document(), PROFILE)

    async def test_approved_preview_cannot_switch_to_another_paid_voice_after_validation(self):
        path = self.config.voices_path
        path.write_text('{"studio":"originalVoice1"}')
        revision = (await self.invoke("status"))["revision"]
        ids = []

        def render(client, *args, **kwargs):
            path.write_text('{"studio":"anotherVoice2"}')
            ids.append(client._voice_id_for("collector"))
            return None, 0

        with patch.object(VoiceSynthesizer, "_synthesize_sync", render):
            await self.invoke("preview", speaker="collector", revision=revision, text="안녕하세요", allow_paid=True,
                              route={"model": "eleven_flash_v2_5", "voice": "studio"})
            await self.worker._voice_desk._preview
        self.assertEqual(ids, ["originalVoice1"])

    async def test_concurrent_writes_using_one_revision_only_apply_once(self):
        revision = (await self.invoke("status"))["revision"]

        async def change(name):
            result = await self.worker.call("lane_operator", {"tool": "radio_voices", "arguments": {
                "action": "save", "speaker": name, "profile": PROFILE, "revision": revision,
            }})
            return result["structuredContent"]["status"]

        self.assertCountEqual(await asyncio.gather(change("reporter"), change("relief")),
                              ["confirmed", "failed_before_effect"])
        self.assertEqual(len({"reporter", "relief"} & self.config.station.speech.keys()), 1)

    async def test_preview_is_single_route_and_never_queues_or_publishes_audio(self):
        status = await self.invoke("status")
        args = {"speaker": "radio.dj", "revision": status["revision"], "text": "안녕하세요",
                "route": {"model": "qwen", "voice": "sohee"}, "backchannel": True}
        cases = []

        def synth(client, speaker, words, key, language, *, timing):
            self.assertIsNot(client.health, self.voices.health)
            client.health.rendered(Engine.LOCAL, Engine.LOCAL)
            cases.append((client.route.document(), speaker, words, timing, client.exclusive, client.audio_dir))
            (client.audio_dir / "sample.mp3").write_bytes(b"private" * 30000)
            return "sample.mp3", 8.3

        with patch.object(VoiceSynthesizer, "_synthesize_sync", synth):
            pending = await self.invoke("preview", **args)
            await self.invoke("preview", **args, expected="failed_before_effect")
            self.assertEqual((await self.invoke("preview_result", preview_id=pending["preview_id"]))["state"], "pending")
            await self.worker._voice_desk._preview
            result = await self.worker.call("lane_operator", {"tool": "radio_voices", "arguments": {
                "action": "preview_result", "preview_id": pending["preview_id"],
            }})
        self.assertIsNone((await self.invoke("health"))["latest_render"])
        self.assertLess(len(frame_bytes(result)), 524288)
        data = result["structuredContent"]["result"]
        self.assertEqual(base64.b64decode(data["audio_base64"]), b"private" * 30000)
        self.assertEqual(cases[0][:-1], (args["route"], "radio.dj", "안녕하세요", SpeechTiming.BACKCHANNEL, True))
        # Not in the temporary folder that a Keeper's commands share.
        self.assertEqual(cases[0][-1].parent, self.store.audio_dir)
        self.assertFalse(cases[0][-1].exists())
        self.assertFalse(list(self.store.audio_dir.glob("*.mp3")))
        self.assertEqual(self.path.read_text(), SOURCE)
        self.worker._voice_desk.close()
        await self.invoke("preview_result", preview_id=pending["preview_id"], expected="failed_before_effect")

    async def test_paid_or_runtime_preview_needs_explicit_approval_and_does_not_fall_through(self):
        self.config.voices_path.write_text('{"collector":"voiceAliasId1"}')
        args = {"speaker": "collector", "revision": (await self.invoke("status"))["revision"], "text": "한 마디"}
        with patch.object(VoiceSynthesizer, "_synthesize_sync", return_value=(None, 0)) as synth:
            for model in ("runtime", "eleven_flash_v2_5", "eleven_v4_turbo"):
                await self.invoke("preview", **args, route={"model": model}, expected="failed_before_effect")
                await self.invoke("preview", **args, route={"model": model}, allow_paid=1, expected="failed_before_effect")
            synth.assert_not_called()
            pending = await self.invoke("preview", **args, route={"model": "runtime"}, allow_paid=True)
            await self.worker._voice_desk._preview
            result = await self.invoke("preview_result", preview_id=pending["preview_id"])
            self.assertEqual(result["state"], "failed")
            synth.assert_called_once()

    async def test_unsupported_inline_table_shape_is_preserved(self):
        raw = b'[participants]\nhosts = ["dj", "new"]\nspeech = { dj = { models = ["runtime"] } }\n'
        self.path.write_bytes(raw)
        revision = (await self.invoke("status"))["revision"]
        for speaker in ("dj", "new"):
            with self.subTest(speaker=speaker), patch.object(self.air, "notify_change") as notify:
                refusal = await self.invoke("save", speaker=speaker, profile={"models": ["supertonic"]},
                                            revision=revision, expected="failed_before_effect")
                self.assertEqual(refusal, {"code": "refused", "message":
                                 "Use a separate participants.speech table for this speaker before editing"})
                self.assertEqual(self.path.read_bytes(), raw)
                notify.assert_not_called()
