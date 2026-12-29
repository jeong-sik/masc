"""Offline tests for complete, stalled and refused dialogue WebSockets."""

import asyncio
import base64
import json
from pathlib import Path
import subprocess
import sys
import unittest
from unittest.mock import AsyncMock, MagicMock, patch

sys.path.insert(0, str(Path(__file__).resolve().parent))

from test_radio_dialogue_voice import DialogueCase, LINE, MP3, VOICE
import voice
from voice import DialogueIssue, DialogueModel

try:
    import aiohttp
except ModuleNotFoundError:
    aiohttp = None


def chunk(data):
    return {"audio": base64.b64encode(data).decode("ascii")}


def dialogue_socket(connect, frames):
    ws = connect.return_value.__aenter__.return_value
    ws.send_json = AsyncMock()
    ws.close_code = None
    ws.__aiter__.return_value = [
        aiohttp.WSMessage(aiohttp.WSMsgType.TEXT, json.dumps(frame), "") for frame in frames
    ]
    return ws


@unittest.skipUnless(aiohttp, "aiohttp unavailable")
class DialogueStreamTests(DialogueCase):
    async def test_close_code_survives_client_cleanup_but_partial_audio_and_reason_do_not(self):
        for reported, expected in ((1008, 1008), (1000, 1000), (0, None), ("private response", None)):
            with self.subTest(reported=reported), patch.object(aiohttp.ClientSession, "ws_connect") as connect:
                ws = dialogue_socket(connect, [chunk(MP3), {"is_final_audio_for_turn": True}])
                ws.close_code = reported

                async def cleanup(*_):
                    ws.close_code = 1000

                connect.return_value.__aexit__.side_effect = cleanup
                synth = self.renderer(DialogueModel.TURBO)
                self.fallback.reset_mock()
                with self.assertLogs("radio.voice", "WARNING") as logs:
                    filename, _ = await synth.synthesize("guest", LINE)
                self.assertIsNone(filename)
                self.fallback.assert_called_once()
                self.assertEqual(list(self.audio.iterdir()), [])
                self.assertEqual(logs.records[0].dialogue_issue, DialogueIssue.MISSING_FINAL)
                self.assertEqual(logs.records[0].ws_close_code, expected)
                self.assertIsNone(logs.records[0].http_status)
                self.assertNotIn("private response", logs.output[0])

    async def test_first_audio_deadline_also_covers_the_connection(self):
        async def pending():
            await asyncio.Event().wait()

        with (
            patch.object(aiohttp.ClientSession, "ws_connect") as connect,
            patch.object(voice, "DIALOGUE_FIRST_AUDIO_TIMEOUT", 0.05),
            self.assertLogs("radio.voice", "WARNING") as logs,
        ):
            connect.return_value.__aenter__.side_effect = pending
            async with asyncio.timeout(2):
                filename, _ = await self.renderer(DialogueModel.TURBO).synthesize("guest", LINE)
        self.assertIsNone(filename)
        self.fallback.assert_called_once()
        self.assertEqual(logs.records[0].dialogue_issue, DialogueIssue.FIRST_AUDIO_TIMEOUT)
        self.assertIsNone(logs.records[0].ws_close_code)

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

    async def test_turbo_one_utterance_commits_audio_only_after_final(self):
        with patch.object(aiohttp.ClientSession, "ws_connect") as connect:
            # The MP3 encoder may flush buffered bytes after the turn marker.
            ws = dialogue_socket(connect, [
                chunk(MP3[:8]), {"is_final_audio_for_turn": True}, chunk(MP3[8:]), {"is_final": True},
            ])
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

    async def test_turbo_distinguishes_stalls_before_and_after_the_first_audio(self):
        for data, expected in ((b"", DialogueIssue.FIRST_AUDIO_TIMEOUT), (MP3[:8], DialogueIssue.TIMEOUT)):
            async def stalled(payload=data):
                yield aiohttp.WSMessage(aiohttp.WSMsgType.TEXT, json.dumps(chunk(payload)), "")
                await asyncio.Event().wait()

            self.fallback.reset_mock()
            with (
                self.subTest(reason=expected),
                patch.object(aiohttp.ClientSession, "ws_connect") as connect,
                patch.object(voice, "DIALOGUE_FIRST_AUDIO_TIMEOUT", 0.05),
                patch.object(voice, "TTS_HTTP_TIMEOUT", 0.2),
                self.assertLogs("radio.voice", "WARNING") as logs,
            ):
                ws = dialogue_socket(connect, [])
                ws.__aiter__.side_effect = stalled
                async with asyncio.timeout(2):
                    filename, _ = await self.renderer(DialogueModel.TURBO).synthesize("guest", LINE)
                self.assertIsNone(filename)
                self.assertEqual(logs.records[0].dialogue_issue, expected)
                self.fallback.assert_called_once()
                self.assertEqual(list(self.audio.iterdir()), [])

    async def test_turbo_errors_after_connect_do_not_look_like_a_handshake_rejection(self):
        for message, expected in (
            (aiohttp.WSMessage(aiohttp.WSMsgType.ERROR, OSError("private response"), ""), DialogueIssue.CONNECTION),
            (aiohttp.WSMessage(aiohttp.WSMsgType.BINARY, b"private response", ""), DialogueIssue.INVALID_EVENT),
            (aiohttp.WSMessage(aiohttp.WSMsgType.TEXT, "{private response", ""), DialogueIssue.INVALID_EVENT),
        ):
            with self.subTest(reason=expected), patch.object(aiohttp.ClientSession, "ws_connect") as connect:
                ws = dialogue_socket(connect, [])
                ws.__aiter__.return_value = [message]
                ws.close_code = 1006
                self.fallback.reset_mock()
                with self.assertLogs("radio.voice", "WARNING") as logs:
                    filename, _ = await self.renderer(DialogueModel.TURBO).synthesize("guest", LINE)
                self.assertIsNone(filename)
                self.assertEqual(logs.records[0].dialogue_issue, expected)
                self.assertIsNone(logs.records[0].http_status)
                code = 1006 if expected == DialogueIssue.CONNECTION else None
                self.assertEqual(logs.records[0].ws_close_code, code)
                self.assertNotIn("private response", logs.output[0])
                self.fallback.assert_called_once()

    async def test_turbo_handshake_status_is_safe_and_the_next_attempt_uses_fallback(self):
        synth = self.renderer(DialogueModel.TURBO)
        failure = aiohttp.WSServerHandshakeError(
            MagicMock(), (), status=401, message=f"private response {LINE} {VOICE} fake",
        )
        with (
            patch.object(aiohttp.ClientSession, "ws_connect", side_effect=failure) as connect,
            self.assertLogs("radio.voice", "WARNING") as logs,
        ):
            for key in ("first", "second"):
                self.assertIsNone((await synth.synthesize("guest", LINE, key=key))[0])
        connect.assert_called_once()
        self.assertEqual(self.fallback.call_count, 2)
        self.assertEqual(len(logs.records), 1)
        self.assertEqual(logs.records[0].dialogue_issue, DialogueIssue.HANDSHAKE)
        self.assertEqual(logs.records[0].http_status, 401)
        self.assertIsNone(logs.records[0].ws_close_code)
        report = synth.health.snapshot("fake")
        self.assertEqual(report["elevenlabs_key"], "unconfirmed")
        turbo = next(row for row in report["engines"] if row["engine"] == "turbo")
        self.assertEqual(turbo["failure"]["http_status"], 401)
        self.assertEqual(turbo["failure"]["reason"], "websocket")
        for private in ("private response", LINE, VOICE, "fake"):
            self.assertNotIn(private, json.dumps(report, ensure_ascii=False))
        for private in ("private response", LINE, VOICE, "fake"):
            self.assertNotIn(private, logs.output[0])
        self.assertEqual(list(self.audio.iterdir()), [])

    async def test_turbo_bad_or_interrupted_stream_never_publishes_partial_voice(self):
        final = {"is_final": True}
        for frames, expected in (
            ([chunk(MP3)], DialogueIssue.MISSING_FINAL),
            ([final], DialogueIssue.EMPTY_AUDIO),
            ([chunk(MP3), {"error": f"private response {LINE} {VOICE} fake"}, final], DialogueIssue.PROVIDER_ERROR),
            ([["not an event"]], DialogueIssue.INVALID_EVENT),
            ([{"audio": "%", **final}], DialogueIssue.INVALID_CHUNK),
            ([{"audio": 42, **final}], DialogueIssue.INVALID_CHUNK),
            ([chunk(MP3), chunk(MP3), final], DialogueIssue.AUDIO_LIMIT),
            ([chunk(b"not audio" * 14), final], DialogueIssue.INVALID_MP3),
            ([chunk(MP3[:-1]), final], DialogueIssue.INVALID_MP3),
            ([chunk(MP3), {"is_final": "true"}], DialogueIssue.MISSING_FINAL),
        ):
            with self.subTest(reason=expected), patch.object(aiohttp.ClientSession, "ws_connect") as connect:
                dialogue_socket(connect, frames)
                synth = self.renderer(DialogueModel.TURBO)
                self.fallback.reset_mock()
                with patch.object(voice, "MAX_MP3_BYTES", len(MP3)), self.assertLogs("radio.voice", "WARNING") as logs:
                    for attempt in range(2):
                        filename, _ = await synth.synthesize("guest", LINE, key=str(attempt))
                        self.assertIsNone(filename)
                connect.assert_called_once()
                self.assertEqual(self.fallback.call_count, 2)
                self.assertEqual(len(logs.records), 1)
                self.assertEqual(logs.records[0].dialogue_issue, expected)
                self.assertIsNone(logs.records[0].http_status)
                for private in ("private response", LINE, VOICE, "fake", chunk(MP3)["audio"]):
                    self.assertNotIn(private, logs.output[0])
                self.assertEqual(list(self.audio.iterdir()), [])


if __name__ == "__main__":
    unittest.main()
