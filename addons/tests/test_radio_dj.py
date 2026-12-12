"""Exercise the worker's MCP surface and its subprocess lifecycle."""

from contextlib import closing
from http.client import HTTPResponse
from http.server import BaseHTTPRequestHandler, HTTPServer
import hashlib
import hmac
import importlib.util
from io import BytesIO
import json
import os
from pathlib import Path
import select
import signal
import sqlite3
import subprocess
import sys
import tempfile
import time
from threading import Event, Thread
import unittest
from unittest.mock import Mock, patch
from urllib.error import HTTPError
from urllib.parse import urldefrag
from urllib.request import Request, urlopen


PACKAGE = Path(__file__).resolve().parents[1] / "radio-dj"
KEEPER = "test-dj"
WRAPPER = """
import sys, subprocess
sys.path.insert(0, sys.argv.pop(1))
log_path = sys.argv.pop(1)
from server import main
from radio import Speech

class TestPlayer:
    def __init__(self, _voice, panel):
        self.log = log_path
        self.panel = panel

    def start(self, segment, catalog, *, speech_log):
        if isinstance(segment, Speech):
            body, delay, status, settle_delay = segment.text, 0.08, 0, []
            if segment.speaker is not None:
                body = self.panel[segment.speaker].voice_id + ": " + body
        else:
            body = segment.id
            delay, status, *settle_delay = catalog.audio_path(segment).read_text().split()
        child = '''
import sys, time
with open(sys.argv[1], "a") as log:
    print("begin", sys.argv[2], file=log)
time.sleep(float(sys.argv[3]))
with open(sys.argv[1], "a") as log:
    print("end", sys.argv[2], file=log)
raise SystemExit(int(sys.argv[4]))
'''
        player = subprocess.Popen([sys.executable, "-c", child, self.log, body, str(delay), str(status)])
        if settle_delay:
            wait = player.wait

            def wait_with_delayed_receipt():
                import time
                code = wait()
                with open(self.log, "a") as log:
                    print("exited", body, file=log)
                time.sleep(float(settle_delay[0]))
                return code

            player.wait = wait_with_delayed_receipt
        return player

main(TestPlayer)
"""
MAC_PLAYER_WRAPPER = """
from pathlib import Path
import sys
from unittest.mock import patch

sys.path.insert(0, sys.argv.pop(1))
afplay = Path(sys.argv.pop(1)).with_name("afplay")
from server import main

with patch("radio.shutil.which", return_value=str(afplay)):
    main()
"""


class RadioWorkerCase(unittest.TestCase):
    def setUp(self):
        directory = tempfile.TemporaryDirectory()
        self.addCleanup(directory.cleanup)
        self.root = Path(directory.name)
        self.log = self.root / "audio-events"
        self.catalog = self.root / "tracks.toml"
        self.catalog.write_text("""
[[tracks]]
id = "one"
title = "Older"
artist = "Band"
genre = "rock"
file = "one.wav"
released_on = 2024-01-01

[[tracks]]
id = "two"
title = "Fresh"
artist = "Band"
genre = "rock"
file = "two.wav"
released_on = 2026-12-11
""")
        self.one = self.root / "one.wav"
        self.two = self.root / "two.wav"
        self.one.write_text("0.12 0")
        self.two.write_text("0.12 0")
        self.worker = None
        self.addCleanup(self.close)
        self.launch()

    def launch(self, extra=(), *, wrapper=WRAPPER, keeper=KEEPER):
        self.worker = subprocess.Popen(
            [sys.executable, "-B", "-c", wrapper, str(PACKAGE), str(self.log), "--keeper", keeper,
             "--state-dir", str(self.root), "--catalog", str(self.catalog),
             "--max-reply-bytes", "65536", *extra],
            stdin=subprocess.PIPE, stdout=subprocess.PIPE, text=True,
        )
        self.seq = 0
        initialized = self.rpc("initialize")
        self.assertEqual(initialized["serverInfo"]["name"], "radio-dj")

    def close(self):
        if self.worker is not None:
            self.worker.stdin.close()
            try:
                self.assertEqual(self.worker.wait(timeout=6), 0)
            finally:
                if self.worker.poll() is None:
                    self.worker.kill()
                    self.worker.wait()
                self.worker.stdout.close()
                self.worker = None

    def rpc(self, method, **params):
        self.seq += 1
        request = {"jsonrpc": "2.0", "id": self.seq, "method": method, "params": params}
        self.worker.stdin.write(json.dumps(request) + "\n")
        self.worker.stdin.flush()
        if not select.select([self.worker.stdout], [], [], 4)[0]:
            self.fail(f"No response for {method}")
        response = json.loads(self.worker.stdout.readline())
        self.assertEqual(response["id"], self.seq)
        self.assertIn("result", response)
        return response["result"]

    def call(self, tool, args=None, *, keeper=KEEPER, error=None):
        result = self.rpc("tools/call", name="lane_call", arguments={
            "caller": {"kind": "keeper", "name": keeper}, "tool": tool, "arguments": args or {},
        })
        value = result["structuredContent"]
        self.assertEqual(result["isError"], error is not None, result)
        if error is not None:
            self.assertEqual(value["code"], error, result)
        return value

    def wait_for(self, predicate):
        stop = time.monotonic() + 5
        while time.monotonic() < stop:
            status = self.call("radio_status")
            if predicate(status):
                return status
            time.sleep(0.02)
        self.fail(f"Playback failed to reach expected state: {self.call('radio_status')}")

    def plan(self, request="show", with_closing=True):
        args = {"request_id": request, "title": "Evening show", "tracks": [
            {"intro": "hello", "track_id": "one"}, {"intro": "next", "track_id": "two"},
        ]}
        if with_closing:
            args["closing"] = "goodnight"
        return args

    def events(self):
        return self.log.read_text().splitlines() if self.log.exists() else []

    def operator(self, tool, arguments, *, failure=None):
        result = self.rpc("tools/call", name="lane_operator", arguments={"tool": tool, "arguments": arguments})
        self.assertFalse(result["isError"], result)
        reply = result["structuredContent"]
        if failure:
            self.assertEqual(reply["status"], "failed_before_effect")
            self.assertEqual(reply["result"]["code"], failure)
        else:
            self.assertEqual(reply["status"], "confirmed", reply)
        return reply["result"]

    def patchbay_act(self, program, *, source=None, attempt="first"):
        result = self.rpc("tools/call", name="lane_act", arguments={
            "context": {"instance_id": "radio", "incarnation": "radio"},
            "request_id": f"patchbay:{program}-{attempt}",
            "action": {"action_id": "radio_start", "subject_key": program, "refs": [],
                       "source_event_id": source or f"addon-tool-radio_start-{program}-{attempt}",
                       "patch_id": "radio-dj", "cable_id": "play"},
        })
        self.assertFalse(result["isError"], result)
        return result["structuredContent"]


class RadioDJTest(RadioWorkerCase):
    def test_listener_answers_wait_for_the_song_and_settle_once(self):
        self.one.write_text("30 0")
        plan = self.plan()
        self.call("radio_start", plan)
        song = self.wait_for(lambda s: s["track_id"] == "one" and "begin one" in self.events())
        message = {"kind": "question", "text": "오늘 첫 곡은요?", "message_id": "q1"}
        item = {"request_id": "show", "message": message}
        key = {"request_id": "show", "message_id": "q1"}
        self.call("media_message", item, error="invalid_request")
        self.call("radio_inbox", keeper="other", error="forbidden")
        self.operator("media_message", {**item, "request_id": "other"}, failure="show_not_live")
        first = self.operator("media_message", item)
        self.assertEqual(first, self.operator("media_message", item))
        self.operator("media_message", {**item, "message": {**message, "text": "different"}}, failure="message_conflict")
        self.assertEqual(self.call("radio_inbox")["item"], first)
        self.operator("media_message", {**item, "message": {"kind": "opinion", "text": "좋아요", "message_id": "o2"}})
        reply = {**key, "answer": "밴드의 Older입니다.", "delivery": "on_air"}
        self.call("radio_reply", reply, keeper="other", error="forbidden")
        queued = self.call("radio_reply", reply)
        self.assertEqual(queued["state"], "queued")
        self.assertEqual(self.call("radio_reply", reply), queued)
        self.call("radio_reply", {**reply, "answer": "new"}, error="answer_conflict")
        self.assertEqual(self.call("radio_inbox")["item"]["message_id"], "o2")
        self.call("radio_reply", {**reply, "message_id": "o2", "answer": "저도 좋아해요."})
        self.assertIsNone(self.call("radio_inbox")["item"])
        observation = self.rpc("tools/call", name="lane_observe", arguments={"binding": {"sources": []}, "sources": []})
        for private in (message["text"], reply["answer"], "q1"):
            self.assertNotIn(private, json.dumps(observation, ensure_ascii=False))
        self.call("radio_control", {"request_id": "show", "command": "skip", "segment_index": song["segment_index"]})
        done = self.wait_for(lambda s: s["phase"] == "completed")
        self.assertEqual((done["played"], done["skipped"], done["segments_total"]), (6, 1, 7))
        self.assertEqual([e for e in self.events() if e.startswith("begin ")],
                         ["begin hello", "begin one", "begin 밴드의 Older입니다.", "begin 저도 좋아해요.",
                          "begin next", "begin two", "begin goodnight"])
        self.assertEqual(self.call("radio_start", plan), done)
        self.close()
        self.launch()
        self.assertEqual(self.call("radio_inbox", key)["item"]["state"], "spoken")
        self.assertEqual(self.call("radio_reply", reply)["state"], "spoken")
        self.assertEqual(self.events().count("begin 밴드의 Older입니다."), 1)

    def test_listener_mail_survives_restart_without_replaying_speech(self):
        self.one.write_text("30 0")
        self.call("radio_start", self.plan())
        self.wait_for(lambda s: s["track_id"] == "one")
        key = {"request_id": "show", "message_id": "listening"}
        item = {"kind": "opinion", "message_id": "listening", "text": "keep this private"}
        for bad in ({"kind": "control"}, {"text": "  "}, {"text": "가" * 501}, {"speaker": "host"}):
            self.operator("media_message", {"request_id": "show", "message": {**item, **bad}}, failure="invalid_request")
        self.operator("media_message", {"request_id": "show", "message": item})
        self.operator("media_message", {"request_id": "show", "message": {**item, "message_id": "pending"}})
        reply = {**key, "answer": "Thanks", "delivery": "on_air"}
        self.call("radio_reply", reply)
        self.close()
        self.launch(keeper="other")
        self.assertIsNone(self.call("radio_inbox", keeper="other")["item"])
        self.assertIsNone(self.call("radio_inbox", key, keeper="other")["item"])
        self.call("radio_reply", reply, keeper="other", error="message_not_found")
        self.close()
        self.launch()
        self.assertEqual(self.call("radio_inbox", key)["item"]["state"], "unconfirmed")
        self.assertEqual(self.call("radio_inbox")["item"]["message_id"], "pending")
        late = {**reply, "message_id": "pending"}
        self.call("radio_reply", late, error="no_song_remaining")
        self.call("radio_reply", {**late, "delivery": "invalid"}, error="invalid_request")
        self.assertEqual(self.call("radio_reply", {**late, "delivery": "screen"})["state"], "answered")
        self.assertIsNone(self.call("radio_inbox")["item"])
        self.assertNotIn("begin Thanks", self.events())

    def test_mail_failure_does_not_disable_stop_or_air_the_next_answer(self):
        self.one.write_text("30 0")
        self.call("radio_start", self.plan())
        self.wait_for(lambda s: s["track_id"] == "one")
        for message_id in ("first", "second"):
            self.operator("media_message", {"request_id": "show", "message": {
                "message_id": message_id, "kind": "question", "text": "song?"}})
        reply = {"request_id": "show", "message_id": "first", "answer": "after song", "delivery": "on_air"}
        self.call("radio_reply", reply)
        with closing(sqlite3.connect(self.root / "radio.sqlite3")) as db:
            db.execute("""CREATE TRIGGER reject_mail BEFORE UPDATE OF answer ON listener_mail
                          BEGIN SELECT RAISE(ABORT, 'mail failure'); END""")
        self.call("radio_reply", {**reply, "message_id": "second"}, error="mail_unavailable")
        self.assertEqual(self.call("radio_status")["segments_total"], 6)
        self.assertEqual(self.call("radio_inbox")["item"]["message_id"], "second")
        self.call("radio_control", {"request_id": "other", "command": "stop"})
        self.assertIsNone(self.call("radio_status")["pending_control"])
        self.call("radio_control", {"request_id": "show", "command": "stop"})
        self.wait_for(lambda s: s["phase"] == "stopped")
        self.assertNotIn("begin after song", self.events())

    def test_stop_still_reaches_the_exact_player_when_receipts_fail(self):
        self.one.write_text("30 0")
        self.call("radio_start", self.plan())
        self.wait_for(lambda s: s["track_id"] == "one")
        with closing(sqlite3.connect(self.root / "radio.sqlite3")) as db:
            db.execute("ALTER TABLE shows RENAME TO inaccessible")
        self.call("radio_status", error="receipt_unavailable")
        self.call("radio_control", {"request_id": "other", "command": "stop"}, error="receipt_unavailable")
        result = self.call("radio_control", {"request_id": "show", "command": "stop"})
        self.assertEqual((result["phase"], result["error"]), ("stop_requested", "receipt_unavailable"))
        self.close()
        self.assertNotIn("begin next", self.events())

    def test_listener_wake_retries_the_same_signed_signal_without_mail_text(self):
        self.close()
        signing = self.root / "secrets/lane-webhooks/radio-dj/listener/signing"
        signing.parent.mkdir(parents=True)
        signing.write_bytes(b"local-listener-test-key\n")
        signing.chmod(0o600)
        deliveries = []

        class Receiver(BaseHTTPRequestHandler):
            def log_message(self, *_args):
                pass

            def do_POST(self):
                body = self.rfile.read(int(self.headers["Content-Length"]))
                deliveries.append((self.path, self.headers.get("X-MASC-Signature"), body))
                self.send_response(202)
                self.end_headers()
                # The first response refers to another delivery. The second
                # confirms our existing delivery using the host's receipt ID.
                binding = ["lane-webhook-event-v1", "radio-dj", "listener", json.loads(body)["delivery_id"]]
                digest = hashlib.sha256(json.dumps(binding, separators=(",", ":")).encode()).hexdigest()
                payload = {"state": "already_retained", "event_id": "webhook:" + (digest if len(deliveries) > 1 else "c"*64)}
                self.wfile.write(json.dumps(payload).encode())

        server = HTTPServer(("127.0.0.1", 0), Receiver)
        self.addCleanup(server.server_close)
        Thread(target=server.serve_forever, daemon=True).start()
        self.addCleanup(server.shutdown)
        args = ("--listener-workspace", str(self.root), "--listener-wake-port", str(server.server_port))
        self.launch(args)
        self.one.write_text("30 0")
        self.call("radio_start", self.plan())
        entry = {"request_id": "show", "message": {"kind": "question", "text": "private", "message_id": "mine"}}

        def wait_for_notice(expected):
            self.wait_for(lambda _: self.call("radio_inbox")["item"]["notification"] == expected)

        self.operator("media_message", entry)
        wait_for_notice("unconfirmed")
        self.close()
        self.launch(args, keeper="another-dj")
        self.assertIsNone(self.call("radio_inbox", keeper="another-dj")["item"])
        self.close()
        self.assertEqual(len(deliveries), 1)
        self.launch(args)
        wait_for_notice("retained")
        self.operator("media_message", entry)
        self.close()
        self.launch(args)
        wait_for_notice("retained")
        self.assertEqual(len(deliveries), 2)
        self.assertEqual(deliveries[0], deliveries[1])
        path, signature, body = deliveries[0]
        self.assertEqual(path, "/api/v1/lane-webhooks/radio-dj/listener")
        self.assertEqual(signature, "sha256=" + hmac.digest(signing.read_bytes(), body, "sha256").hex())
        self.assertNotIn(b"private", body)
        self.assertNotIn(b"mine", body)
        self.assertEqual(json.loads(body)["payload"], {"kind": "listener_mail"})

    def test_detach_releases_a_listener_wake_while_waiting_for_a_reply(self):
        self.close()
        signing = self.root / "secrets/lane-webhooks/radio-dj/listener/signing"
        signing.parent.mkdir(parents=True)
        signing.write_bytes(b"local-listener-test-key")
        signing.chmod(0o600)
        waiting, released = Event(), Event()

        class Held(BaseHTTPRequestHandler):
            def do_POST(self):
                self.rfile.read(int(self.headers["Content-Length"]))
                waiting.set()
                if self.rfile.read(1) == b"":
                    released.set()

        server = HTTPServer(("127.0.0.1", 0), Held)
        self.addCleanup(server.server_close)
        Thread(target=server.serve_forever, daemon=True).start()
        self.addCleanup(server.shutdown)
        self.launch(("--listener-workspace", str(self.root), "--listener-wake-port", str(server.server_port)))
        self.one.write_text("30 0")
        self.call("radio_start", self.plan())
        self.operator("media_message", {"request_id": "show", "message": {
            "kind": "opinion", "text": "after the song", "message_id": "held"}})
        self.assertTrue(waiting.wait(5))
        self.worker.stdin.close()
        self.worker.wait(timeout=2)  # Native worker shutdown grace.
        self.assertTrue(released.wait(2))
        self.close()

    def launch_prefetch(self, wrapper=MAC_PLAYER_WRAPPER):
        self.close()
        renderer = self.root / "masc"
        renderer.write_text(f"#!{sys.executable}\n" + """
from pathlib import Path
import os, sys, time

root = Path(__file__).parent
line = sys.stdin.read()
with (root / "rendered").open("a") as f:
    print(line, file=f)
if line == "hold":
    (root / "renderer.pid").write_text(str(os.getpid()))
    while not (root / "resume").exists():
        time.sleep(.01)
if line == "unavailable":
    os.write(int(sys.argv[sys.argv.index("--status-fd")+1]), b"provider_http_429")
    print("provider-private", file=sys.stderr)
    raise SystemExit(1)
sys.stdout.buffer.write(line.encode())
""")
        speaker = self.root / "afplay"
        speaker.write_text(f"#!{sys.executable}\n" + """
from pathlib import Path
import sys, time

root = Path(__file__).parent
clip = Path(sys.argv[1])
cue = clip.name if clip.suffix == ".wav" else clip.read_text()
with (root / "audio-events").open("a") as f:
    print(cue, file=f)
if cue == "one.wav":
    while not (root / "end-song").exists():
        time.sleep(.01)
    if (root / "fail-track").exists():
        raise SystemExit(7)
""")
        renderer.chmod(0o700)
        speaker.chmod(0o700)
        self.launch(("--prefetch-speech", "--runtime-tts", str(renderer), "--runtime-base-path", str(self.root)),
                    wrapper=wrapper)

    def test_failed_song_rejects_new_airtime_during_prefetch_cleanup(self):
        # Hold the window where the renderer is shutting down after an audio failure.
        self.launch_prefetch(MAC_PLAYER_WRAPPER.replace("from server import main", """
import asyncio
from server import main
from speech_queue import SpeechQueue
close_queue = SpeechQueue.close
async def hold_close(self):
    await close_queue(self)
    afplay.with_name("cleaning").touch()
    while not afplay.with_name("released").exists():
        await asyncio.sleep(.01)
SpeechQueue.close = hold_close
"""))
        self.call("radio_start", self.plan())
        song = self.wait_for(lambda row: "one.wav" in self.events())
        self.operator("media_message", {"request_id": "show", "message": {
            "message_id": "last", "kind": "opinion", "text": "what a tune"}})
        (self.root / "fail-track").touch()
        (self.root / "end-song").touch()
        try:
            cleaning = self.wait_for(lambda _: (self.root / "cleaning").exists())
            view = self.operator("media_playbar", {})
            self.assertEqual((view["active"], view["pending_control"]), (True, "interrupt"))
            self.operator("media_message", {"request_id": "show", "message": {
                "message_id": "too-late", "kind": "question", "text": "still there?"}}, failure="show_not_live")
            args = {"request_id": "show", "message_id": "last", "answer": "thanks"}
            self.call("radio_reply", {**args, "delivery": "on_air"}, error="no_song_remaining")
            self.assertEqual(self.call("radio_reply", {**args, "delivery": "screen"})["state"], "answered")
            self.call("radio_control", {"request_id": "show", "command": "skip",
                                       "segment_index": song["segment_index"]}, error="stale_segment")
            self.assertNotEqual(cleaning["phase"], "failed")
        finally:
            (self.root / "released").touch()
        failed = self.wait_for(lambda row: row["phase"] == "failed")
        self.assertEqual((failed["error"], failed["segments_total"]), ("audio_exit_7", song["segments_total"]))
        self.call("radio_start", self.plan(request="another"))
        self.call("radio_control", {"request_id": "another", "command": "stop"})

    def test_prefetch_rejects_messages_after_foreground_renderer_failure(self):
        self.launch_prefetch(MAC_PLAYER_WRAPPER.replace("from server import main", """
import time
from server import main
from runtime_voice_player import RuntimeVoiceProcess
wait = RuntimeVoiceProcess.wait
def hold_result(self):
    status = wait(self)
    afplay.with_name("exited").touch()
    while not afplay.with_name("resume").exists():
        time.sleep(.01)
    return status
RuntimeVoiceProcess.wait = hold_result
"""))
        plan = self.plan()
        plan["tracks"][0]["intro"] = "unavailable"
        self.call("radio_start", plan)
        try:
            self.wait_for(lambda row: (self.root / "exited").exists())
            view = self.operator("media_playbar", {})
            self.assertEqual((view["active"], view["pending_control"]), (True, "interrupt"))
            self.operator("media_message", {"request_id": "show", "message": {
                "message_id": "late", "kind": "opinion", "text": "hello"}}, failure="show_not_live")
            self.call("radio_control", {"request_id": "show", "command": "stop"})
        finally:
            (self.root / "resume").touch()
        failed = self.wait_for(lambda row: row["phase"] == "failed")
        self.assertEqual((failed["played"], failed["error"]), (0, "runtime_tts_provider_http_429"))
        self.assertIn("provider_http_429", (self.root / "speech.log").read_text())

    def test_prefetch_preserves_the_next_intro_when_listener_answers_take_its_place(self):
        self.launch_prefetch()
        plan = self.plan()
        plan["closing"] = "next"  # Equal text can appear twice in the same broadcast.
        self.call("radio_start", plan)
        rendered = self.root / "rendered"
        song = self.wait_for(lambda row: "one.wav" in self.events() and "next" in rendered.read_text())
        for mid in ("a", "b"):
            key = {"request_id": "show", "message_id": mid}
            self.operator("media_message", {"request_id": "show", "message": {
                "message_id": mid, "kind": "question", "text": "private"}})
            reply = {**key, "answer": f"reply {mid}", "delivery": "on_air"}
            for _ in range(2):
                self.assertEqual(self.call("radio_reply", reply)["state"], "queued")
        self.wait_for(lambda _: "reply a" in rendered.read_text())
        self.assertEqual(self.events(), ["hello", "one.wav"])
        self.call("radio_control", {"request_id": "show", "command": "skip", "segment_index": song["segment_index"]})
        done = self.wait_for(lambda row: row["phase"] == "completed")
        self.assertEqual((done["played"], done["skipped"]), (6, 1))
        self.assertEqual(self.events(), ["hello", "one.wav", "reply a", "reply b", "next", "two.wav", "next"])
        self.assertCountEqual(rendered.read_text().splitlines(), ["hello", "reply a", "reply b", "next", "next"])
        for mid in ("a", "b"):
            item = self.call("radio_inbox", {"request_id": "show", "message_id": mid})["item"]
            self.assertEqual(item["state"], "spoken")

    def test_prefetch_failure_waits_for_its_turn_and_does_not_repeat_the_charge(self):
        self.launch_prefetch()
        plan = self.plan()
        plan["tracks"][1]["intro"] = "unavailable"
        self.call("radio_start", plan)
        rendered = self.root / "rendered"
        song = self.wait_for(lambda row: "one.wav" in self.events() and "unavailable" in rendered.read_text())
        self.assertEqual((song["phase"], song["played"], song["track_id"]), ("playing", 1, "one"))
        (self.root / "end-song").touch()
        failed = self.wait_for(lambda row: row["phase"] == "failed")
        self.assertEqual((failed["played"], failed["error"]), (2, "runtime_tts_provider_http_429"))
        self.assertEqual(self.events(), ["hello", "one.wav"])
        self.assertEqual(rendered.read_text().splitlines(), ["hello", "unavailable"])
        self.assertNotIn("provider-private", (self.root / "speech.log").read_text())

    def test_stop_and_detach_release_the_background_renderer_without_speaking(self):
        for detach in (False, True):
            with self.subTest(detach=detach):
                self.launch_prefetch()
                plan = self.plan(request=f"stop-{detach}")
                plan["tracks"][1]["intro"] = "hold"
                self.call("radio_start", plan)
                pid = self.root / "renderer.pid"
                self.wait_for(lambda _: pid.exists() and pid.read_text())
                if detach:
                    self.close()
                else:
                    self.call("radio_control", {"request_id": plan["request_id"], "command": "stop"})
                    self.wait_for(lambda row: row["phase"] == "stopped")
                    self.close()
                with self.assertRaises(ProcessLookupError):
                    os.kill(int(pid.read_text()), 0)
                self.assertEqual(self.events(), ["hello", "one.wav"])
                pid.unlink()
                self.log.unlink()

    def test_stop_runtime_voice_during_render_and_playback(self):
        self.close()
        renderer = self.root / "masc"
        renderer.write_text(f"#!{sys.executable}\n" + """
from pathlib import Path
import sys, time
if sys.stdin.read() == "hold during render":
    Path(__file__).with_name("rendering").touch()
    time.sleep(30)
sys.stdout.buffer.write(b"clip")
""")
        player = self.root / "afplay"
        player.write_text(f"#!{sys.executable}\n" + """
from pathlib import Path
import time
Path(__file__).with_name("speaking").touch()
time.sleep(30)
""")
        renderer.chmod(0o700)
        player.chmod(0o700)
        self.launch(("--runtime-tts", str(renderer), "--runtime-base-path", str(self.root)),
                    wrapper=MAC_PLAYER_WRAPPER)
        for marker, intro in (("rendering", "hold during render"), ("speaking", "hold during playback")):
            self.call("radio_start", {"request_id": marker, "title": "Stop test",
                                     "tracks": [{"intro": intro, "track_id": "one"}]})
            self.wait_for(lambda status: (self.root / marker).exists())
            self.call("radio_control", {"request_id": marker, "command": "stop"})
            stopped = self.wait_for(lambda status: status["phase"] == "stopped")
            self.assertEqual(stopped["request_id"], marker)
            self.assertEqual(stopped["played"], 0)
            self.assertIsNone(stopped["error"])
        self.assertEqual(self.events(), [])

    def test_runtime_voice_errors_are_distinct_from_local_playback_failure(self):
        self.close()
        renderer = self.root / "masc"
        renderer.write_text(f"#!{sys.executable}\n" + """
import os, sys

text = sys.stdin.read()
if text.startswith("report "):
    status_fd = int(sys.argv[sys.argv.index("--status-fd") + 1])
    os.write(status_fd, text.removeprefix("report ").encode())
    print("renderer response body")
    print("renderer-secret", file=sys.stderr)
    raise SystemExit(1)
if text == "render failed":
    print("renderer response body")
    print("renderer-secret", file=sys.stderr)
    raise SystemExit(1)
if text != "empty render":
    sys.stdout.buffer.write(b"clip")
""")
        player = self.root / "afplay"
        player.write_text(f"#!{sys.executable}\n" + """
from pathlib import Path
import sys

assert Path(sys.argv[1]).read_bytes() == b"clip"
print("local player rejected clip", file=sys.stderr)
raise SystemExit(1)
""")
        renderer.chmod(0o700)
        player.chmod(0o700)
        self.launch(("--runtime-tts", str(renderer), "--runtime-base-path", str(self.root)),
                    wrapper=MAC_PLAYER_WRAPPER)
        for index, (intro, error, diagnostic) in enumerate((
            ("render failed", "runtime_tts_render_failed", "MASC voice-render failed (exit 1)"),
            ("report server_not_running", "runtime_tts_server_not_running", "server_not_running"),
            ("report no_tts_configured", "runtime_tts_no_tts_configured", "no_tts_configured"),
            ("report empty_message", "runtime_tts_empty_message", "empty_message"),
            ("report session_unavailable", "runtime_tts_session_unavailable", "session_unavailable"),
            ("report http_403", "runtime_tts_http_403", "http_403"),
            ("report http_503", "runtime_tts_http_503", "http_503"),
            ("report provider_http_429", "runtime_tts_provider_http_429", "provider_http_429"),
            ("report provider_timeout", "runtime_tts_provider_timeout", "provider_timeout"),
            ("report clip_unavailable", "runtime_tts_clip_unavailable", "clip_unavailable"),
            ("report http_503 renderer-secret", "runtime_tts_render_failed", "MASC voice-render failed (exit 1)"),
            ("report renderer-secret", "runtime_tts_render_failed", "MASC voice-render failed (exit 1)"),
            ("empty render", "runtime_tts_empty_audio", "empty audio clip (0 bytes)"),
            ("playback failed", "audio_exit_1", "local player rejected clip"),
        )):
            with self.subTest(intro=intro):
                request_id = f"failure-{index}"
                self.call("radio_start", {"request_id": request_id, "title": "Failure test",
                                         "tracks": [{"intro": intro, "track_id": "one"}]})
                failed = self.wait_for(lambda row: row["request_id"] == request_id and row["phase"] == "failed")
                self.assertEqual((failed["played"], failed["error"]), (0, error))
                log = (self.root / "speech.log").read_text()
                self.assertIn(diagnostic, log)
                self.assertNotIn("renderer-secret", log)
                self.assertNotIn("renderer response body", log)

    def test_patchbay_starts_the_exact_prepared_program_after_restart(self):
        self.close()
        self.launch(("--patchbay",))
        tools = self.rpc("tools/list")["tools"]
        observation = {"binding": {"sources": []}, "sources": [],
                       "context": {"instance_id": "radio", "incarnation": "radio"}}
        schema = next(t["inputSchema"] for t in tools if t["name"] == "lane_observe")
        self.assertEqual(set(schema["required"]), set(observation))
        initial = self.rpc("tools/call", name="lane_observe", arguments=observation)
        self.assertFalse(initial["isError"], initial)
        self.assertEqual(initial["structuredContent"], {"rows": [], "coverage": []})
        malformed = self.rpc("tools/call", name="lane_observe", arguments={**observation, "context": {}})
        self.assertTrue(malformed["isError"])
        action_schema = {tool["name"]: tool["inputSchema"] for tool in tools}["lane_act"]
        refs = action_schema["properties"]["action"]["properties"]["refs"]
        self.assertEqual(refs["maxItems"], 0)
        self.assertIs(refs["items"]["additionalProperties"], False)
        first = self.plan("occurrence-first")
        prepared = self.call("radio_start", first)
        self.assertEqual(prepared["phase"], "prepared")
        program = prepared["patchbay_subject"]
        second = self.call("radio_start", self.plan("occurrence-second"))
        self.assertNotEqual(second["patchbay_subject"], program)
        self.assertEqual(self.events(), [])
        self.close()
        self.launch(("--patchbay",))
        self.assertEqual(self.call("radio_start", {"request_id": "occurrence-first"})["patchbay_subject"], program)
        self.assertEqual(self.patchbay_act(program, source="another-event")["result"]["code"], "wrong_signal")
        act = self.patchbay_act(program)
        self.assertEqual(act["status"], "confirmed")
        self.assertEqual(act["result"]["phase"], "accepted")
        self.assertEqual(act["result"]["request_id"], "occurrence-first")
        self.assertEqual(act["output"]["rows"][0]["fields"]["phase"], "accepted")
        deadline = time.monotonic() + 5
        while self.call("radio_status", {"request_id": "occurrence-first"})["phase"] != "completed":
            self.assertLess(time.monotonic(), deadline)
            time.sleep(0.02)
        self.assertEqual(self.patchbay_act(program)["result"]["phase"], "completed")
        self.assertEqual(self.call("radio_status", {"request_id": "occurrence-second"})["phase"], "prepared")
        self.assertEqual([event for event in self.events() if event.startswith("begin ")],
                         ["begin hello", "begin one", "begin next", "begin two", "begin goodnight"])

    def test_prepared_program_cannot_be_replaced_by_a_panel_draft(self):
        self.close()
        voices = self.root / "panel.toml"
        voices.write_text('keepers = ["guest"]\n')
        options = ("--patchbay", "--runtime-tts", sys.executable, "--runtime-base-path", str(self.root),
                   "--panel-voices", str(voices))
        self.launch(options)
        plan = self.plan("reserved")
        program = self.call("radio_start", plan)["patchbay_subject"]
        self.close()
        self.launch(options)
        draft = {**plan, "guests": ["guest"]}
        request = draft.pop("request_id")
        self.call("radio_panel_plan", {"request_id": request, "plan": draft}, error="request_conflict")
        self.assertEqual(self.call("radio_panel_plan", {"request_id": request})["phase"], "not_found")
        # Older workers could persist a late draft for an already sealed solo show.
        self.close()
        with closing(sqlite3.connect(self.root / "radio.sqlite3")) as db, db:
            db.execute("INSERT INTO panel_drafts (request_id, plan) VALUES (?, ?)",
                       (request, json.dumps(draft)))
        self.launch(options)
        self.assertEqual(self.patchbay_act(program)["result"]["phase"], "accepted")
        self.wait_for(lambda status: status["phase"] == "completed")
        self.assertEqual(self.events().count("begin one"), 1)

    def test_patchbay_refuses_cancelled_or_changed_programs(self):
        self.close()
        self.launch(("--patchbay",))
        cancelled = self.call("radio_start", self.plan("cancelled"))["patchbay_subject"]
        self.assertEqual(self.call("radio_control", {"request_id": "cancelled", "command": "stop"})["phase"], "stopped")
        self.assertEqual(self.patchbay_act(cancelled)["result"]["code"], "program_cancelled")
        changed = self.call("radio_start", self.plan("changed"))["patchbay_subject"]
        self.catalog.write_text(self.catalog.read_text().replace('file = "one.wav"', 'file = "two.wav"'))
        refused = self.patchbay_act(changed)
        self.assertEqual(refused["status"], "failed_before_effect")
        self.assertEqual(refused["result"]["code"], "program_changed")
        self.assertIn("request_id", refused["result"]["message"])
        self.assertEqual(self.events(), [])
        self.assertEqual(self.call("radio_start", {"request_id": "changed"})["patchbay_subject"], changed)
        self.assertEqual(self.patchbay_act(changed)["result"]["code"], "program_changed")
        replacement = self.call("radio_start", self.plan("new-catalog"))["patchbay_subject"]
        self.assertNotEqual(changed, replacement)
        self.assertEqual(self.patchbay_act(replacement)["status"], "confirmed")
        completed = self.wait_for(lambda status: status["phase"] == "completed")
        self.assertEqual(completed["request_id"], "new-catalog")
        self.assertEqual(self.events().count("begin one"), 1)
        self.assertEqual(self.events().count("begin two"), 1)

    def test_patchbay_can_retry_a_program_after_the_player_was_busy(self):
        self.close()
        self.launch(("--patchbay",))
        first = self.call("radio_start", self.plan("first"))["patchbay_subject"]
        second = self.call("radio_start", self.plan("second"))["patchbay_subject"]
        self.assertEqual(self.patchbay_act(first)["status"], "confirmed")
        self.assertEqual(self.patchbay_act(second)["result"]["code"], "player_busy")
        self.wait_for(lambda status: status["request_id"] == "first" and status["phase"] == "completed")
        retry = self.call("radio_start", {"request_id": "second"})
        self.assertEqual(retry["patchbay_subject"], second)
        self.assertTrue(retry["patchbay_retry"])
        outcome = self.patchbay_act(second, attempt="retry")
        self.assertEqual(outcome["status"], "confirmed")
        self.assertEqual(outcome["result"]["request_id"], "second")
        self.wait_for(lambda status: status["request_id"] == "second" and status["phase"] == "completed")
        self.assertEqual(self.events().count("begin one"), 2)

    def test_panel_voice_plays_in_the_show_order(self):
        self.close()
        key = self.root / "elevenlabs.key"
        key.write_text("test-key")
        key.chmod(0o600)
        voices = self.root / "panel.toml"
        voices.write_text('[voices]\nguest = "guest-voice"\n')
        options = ("--elevenlabs-key-file", str(key), "--elevenlabs-voice-id", "host-voice",
                   "--panel-voices", str(voices))
        self.launch(options)
        self.assertEqual(self.call("radio_panel"), {"keepers": ["guest"]})
        plan = self.plan(request="panel")
        plan["tracks"][1]["intro"] = "welcome back"
        draft = {"title": plan["title"], "tracks": plan["tracks"], "guests": ["guest"], "closing": plan["closing"]}
        saved = self.call("radio_panel_plan", {"request_id": "panel", "plan": draft})
        self.assertEqual(saved["phase"], "preparing_panel")
        invite = {"speaker": "guest", "operation_id": "first-guest-call"}
        self.call("radio_panel_plan", {"request_id": "panel", "invite": invite})
        self.call("radio_panel_plan", {"request_id": "cancelled", "plan": draft})
        self.call("radio_panel_plan", {"request_id": "cancelled", "invite": {**invite, "operation_id": "late-guest"}})
        self.assertEqual(self.call("radio_control", {"request_id": "cancelled", "command": "stop"})["phase"], "stopped")
        self.close()
        self.launch(options)
        resumed = self.call("radio_panel_plan", {"operation_id": "first-guest-call"})
        self.assertEqual((resumed["request_id"], resumed["invites"], resumed["phase"]),
                         ("panel", [invite], "preparing_panel"))
        self.assertEqual(self.call("radio_panel_plan", {"operation_id": "late-guest"})["phase"], "stopped")
        self.assertEqual(self.call("radio_start", {**plan, "request_id": "cancelled"})["phase"], "stopped")
        self.call("radio_start", plan, error="panel_replies_pending")
        self.call("radio_start", {**plan, "title": "different episode"}, error="request_conflict")
        reply = {**invite, "text": "after the first song", "message_id": "guest-message"}
        plan["tracks"][1]["panel"] = [{**reply, "speaker": "unknown"}]
        self.call("radio_start", plan, error="panel_voice_missing")
        plan["tracks"][1]["panel"] = [{**reply, "operation_id": "late-guest"}]
        self.call("radio_start", plan, error="panel_invite_missing")
        self.assertEqual(self.call("radio_status", {"request_id": "panel"})["phase"], "preparing_panel")
        self.assertEqual(self.events(), [])
        plan["tracks"][1]["panel"] = [reply]
        self.call("radio_start", plan)
        completed = self.wait_for(lambda status: status["phase"] == "completed")
        self.assertEqual(completed["played"], 6)
        self.assertEqual(self.events()[3:9], ["end one", "begin welcome back", "end welcome back",
                                            "begin guest-voice: after the first song",
                                            "end guest-voice: after the first song", "begin two"])
        self.assertEqual(self.call("radio_start", plan), completed)

    def test_sequenced_show_and_idempotency(self):
        self.assertEqual([item["track_id"] for item in self.call("radio_catalog", {"genre": "ROCK"})["tracks"]],
                         ["two", "one"])
        plan = self.plan()
        self.assertEqual(self.call("radio_start", plan)["phase"], "accepted")
        self.call("radio_start", {**plan, "title": "Different"}, error="request_conflict")
        oversized = {**plan, "request_id": "overlap", "closing": "a" * 70_000}
        self.call("radio_start", oversized, error="player_busy")
        outcome = self.wait_for(lambda status: status["phase"] == "completed")
        self.assertEqual(outcome["played"], 5)
        self.assertEqual(self.events(), [
            "begin hello", "end hello", "begin one", "end one", "begin next", "end next",
            "begin two", "end two", "begin goodnight", "end goodnight",
        ])
        self.assertEqual(self.call("radio_start", plan), outcome)
        self.close()
        self.launch()
        self.assertEqual(self.call("radio_start", plan), outcome)
        self.assertEqual(len(self.events()), 10)
        observe = self.rpc("tools/call", name="lane_observe", arguments={"binding": {"sources": []}, "sources": []})
        self.assertEqual(observe["structuredContent"]["rows"][0]["fields"],
                         {"phase": "completed", "played": 5, "skipped": 0, "segments_total": 5})

    def test_skip_names_the_track_and_stop_waits_for_the_player(self):
        self.one.write_text("30 0")
        self.two.write_text("30 0")
        self.call("radio_start", self.plan())
        first = self.wait_for(lambda status: status.get("track_id") == "one" and "begin one" in self.events())
        self.call("radio_control", {"request_id": "show", "command": "skip",
                                    "segment_index": first["segment_index"]})
        self.wait_for(lambda status: status.get("track_id") == "two" and "begin two" in self.events())
        self.call("radio_control", {"request_id": "show", "command": "skip",
                                    "segment_index": first["segment_index"]}, error="stale_segment")
        self.call("radio_control", {"request_id": "show", "command": "stop"})
        stop = self.wait_for(lambda status: status["phase"] == "stopped")
        self.assertEqual((stop["played"], stop["skipped"]), (2, 1))
        self.assertNotIn("begin goodnight", self.events())

    def test_skip_racing_with_natural_exit_counts_the_song_as_played(self):
        self.one.write_text("0.08 0 0.5")
        self.call("radio_start", self.plan(with_closing=False))
        first = self.wait_for(lambda status: status.get("track_id") == "one" and "exited one" in self.events())
        self.call("radio_control", {"request_id": "show", "command": "skip", "segment_index": first["segment_index"]})
        completed = self.wait_for(lambda status: status["phase"] == "completed")
        self.assertEqual((completed["played"], completed["skipped"]), (4, 0))

    def test_auth_and_file_boundary_precede_audio(self):
        args = self.plan()
        self.call("radio_start", args, keeper="other", error="forbidden")
        self.call("radio_catalog", keeper="other", error="forbidden")
        direct = self.rpc("tools/call", name="radio_start", arguments=args)
        self.assertTrue(direct["isError"])
        operator = self.rpc("tools/call", name="lane_operator", arguments={
            "tool": "radio_control", "arguments": {"request_id": "unrecorded", "command": "invalid"},
        })
        self.assertFalse(operator["isError"])
        self.assertEqual(operator["structuredContent"]["status"], "failed_before_effect")
        with tempfile.NamedTemporaryFile() as outside:
            self.one.unlink()
            os.symlink(outside.name, self.one)
            self.call("radio_start", args, error="track_unavailable")
        self.assertEqual(self.call("radio_status")["phase"], "idle")
        self.assertEqual(self.call("radio_status", {"request_id": "unrecorded"}),
                         {"phase": "not_found", "request_id": "unrecorded"})
        self.assertEqual(self.events(), [])

    def test_audio_failure_keeps_evidence_and_stops_the_sequence(self):
        self.one.write_text("0.06 5")
        self.call("radio_start", self.plan())
        failed = self.wait_for(lambda status: status["phase"] == "failed")
        self.assertEqual((failed["played"], failed["error"]), (1, "audio_exit_5"))
        self.assertNotIn("begin next", self.events())

    def launch_elevenlabs(self, *options):
        self.close()
        key = self.root / "key"
        key.write_text("test-api-secret", encoding="utf-8")
        key.chmod(0o600)
        (self.root / "render-fixture.py").write_text("""
from http.client import HTTPResponse
from io import BytesIO
from pathlib import Path
import json
import runpy
import sys
from unittest.mock import Mock, patch

helper = sys.argv.pop(1)
wire = Path(sys.argv[1]).with_name("response.http").read_bytes()
with patch("http.client.HTTPSConnection") as connect:
    def record(method, path, *, body, headers):
        with Path(__file__).with_name("provider-calls").open("a") as calls:
            print(json.loads(body)["text"], file=calls)
    connect.return_value.request.side_effect = record
    if wire:
        socket = Mock()
        socket.makefile.return_value = BytesIO(wire)
        response = HTTPResponse(socket)
        response.begin()
        connect.return_value.getresponse.return_value = response
    else:
        connect.return_value.getresponse.side_effect = TimeoutError("test-api-secret")
    runpy.run_path(helper, run_name="__main__")
""")
        afplay = self.root / "afplay"
        afplay.write_text(f"#!{sys.executable}\n" + """
from pathlib import Path
import sys

assert Path(sys.argv[1]).read_bytes() == b"ID3"
print("local player rejected clip", file=sys.stderr)
raise SystemExit(1)
""")
        afplay.chmod(0o700)
        wrapper = """
from pathlib import Path
import sys
from unittest.mock import patch
sys.path.insert(0, sys.argv.pop(1))
sys.argv.pop(1)
from server import main
from elevenlabs_player import ElevenLabsVoice

command = ElevenLabsVoice.command

def with_provider_fixture(voice, afplay):
    python, flag, helper, *args = command(voice, afplay)
    fixture = voice.key_file.with_name("render-fixture.py")
    return [python, flag, str(fixture), helper, *args]

root = Path(sys.argv[sys.argv.index("--state-dir") + 1])
with patch.object(ElevenLabsVoice, "command", with_provider_fixture), \
     patch("radio.shutil.which", return_value=str(root / "afplay")):
    main()
"""
        self.launch(("--elevenlabs-key-file", str(key), "--elevenlabs-voice-id", "test-voice", *options),
                    wrapper=wrapper)

    def test_prefetch_elevenlabs_plays_only_after_browser_music_and_reuses_the_render(self):
        self.launch_elevenlabs("--prefetch-speech")
        speaker = self.root / "afplay"
        speaker.write_text(f"#!{sys.executable}\n" + """
from pathlib import Path
import sys
with Path(__file__).with_name("audio-events").open("a") as log:
    print(Path(sys.argv[1]).read_text(), file=log)
""")
        response = self.root / "response.http"

        def prepare(body):
            response.write_bytes(b"HTTP/1.1 200 OK\r\nContent-Type: audio/mpeg\r\nContent-Length: 4\r\n\r\n" + body)

        prepare(b"ID31")
        show = self.call("radio_start", {"request_id": "show", "title": "Browser show",
            "tracks": [{"intro": "opening", "url": "https://youtu.be/M7lc1UVf-VE"}], "closing": "end"})
        origin, token = urldefrag(show["listener_url"])
        origin = origin.rstrip("/")
        headers = {"X-Radio-Session": token, "X-Radio-Client": "player",
                   "Origin": origin, "Content-Type": "application/json"}

        def send(path, body):
            with urlopen(Request(origin + path, headers=headers, data=json.dumps(body).encode()), timeout=3) as r:
                return json.load(r)

        waiting = self.wait_for(lambda row: row["phase"] == "awaiting_listener")
        calls = self.root / "provider-calls"
        self.assertEqual(calls.read_text().splitlines(), ["opening"])
        prepare(b"ID32")
        send("/join", {})
        for event in ("playing", "paused", "playing"):
            send("/event", {"index": waiting["segment_index"], "event": event})
        self.wait_for(lambda row: "end" in calls.read_text())
        self.assertEqual(self.events(), ["ID31"])
        send("/event", {"index": waiting["segment_index"], "event": "ended"})
        self.wait_for(lambda row: row["phase"] == "completed")
        self.assertEqual(calls.read_text().splitlines(), ["opening", "end"])
        self.assertEqual(self.events(), ["ID31", "ID32"])

    def test_elevenlabs_errors_are_distinct_from_local_playback_failure(self):
        self.launch_elevenlabs()
        def response(status, content_type, body):
            return (f"HTTP/1.1 {status}\r\nContent-Type: {content_type}\r\n"
                    f"Content-Length: {len(body)}\r\n\r\n").encode() + body

        broken_chunk = b"HTTP/1.1 200 OK\r\nContent-Type: audio/mpeg\r\nTransfer-Encoding: chunked\r\n\r\n8\r\nID3"
        for wire, error, diagnostic in (
            (response("401 Unauthorized", "application/json", b"test-api-secret"), "elevenlabs_http_401", "HTTP 401"),
            (response("429 Too Many Requests", "application/json", b"test-api-secret"), "elevenlabs_http_429", "HTTP 429"),
            (b"", "elevenlabs_timeout", "timed out"),
            (broken_chunk, "elevenlabs_incomplete_audio", "incomplete MP3"),
            (response("200 OK", "audio/mpeg", b""), "elevenlabs_empty_audio", "empty audio (0 bytes)"),
            (response("200 OK", "application/test-api-secret", b"ID3"), "elevenlabs_invalid_audio", "did not return audio/mpeg"),
            (response("200 OK", "audio/mpeg", b"ID3"), "audio_exit_1", "local player rejected clip"),
        ):
            with self.subTest(error=error):
                (self.root / "response.http").write_bytes(wire)
                self.call("radio_start", self.plan(error))
                failed = self.wait_for(lambda row: row["request_id"] == error and row["phase"] == "failed")
                self.assertEqual((failed["played"], failed["error"]), (0, error))
                log = (self.root / "speech.log").read_text()
                self.assertIn(diagnostic, log)
                self.assertNotIn("test-api-secret", log)

    def test_detach_interrupts_and_the_original_request_does_not_replay(self):
        self.one.write_text("30 0")
        plan = self.plan()
        self.call("radio_start", plan)
        self.wait_for(lambda status: status.get("track_id") == "one" and "begin one" in self.events())
        self.close()
        self.launch()
        interrupted = self.call("radio_start", plan)
        self.assertEqual((interrupted["phase"], interrupted["played"]), ("interrupted", 1))
        self.assertEqual(self.events(), ["begin hello", "end hello", "begin one"])

    def test_listener_and_private_playbar_share_the_current_host_show(self):
        self.one.write_text("30 0")
        self.two.write_text("30 0")
        self.assertEqual(self.operator("media_playbar", {})["phase"], "idle")
        key = {"request_id": "show"}
        self.call("radio_start", self.plan())
        self.wait_for(lambda s: s["track_id"] == "one")
        self.call("radio_listen", key, keeper="other", error="forbidden")
        link = self.call("radio_listen", key)
        self.assertEqual(self.operator("media_open", key), link)
        origin, token = urldefrag(link["listener_url"])
        origin = origin.rstrip("/")

        def listen(path, body=None, *, client="player"):
            headers = {"X-Radio-Session": token, "X-Radio-Client": client,
                       "Origin": origin, "Content-Type": "application/json"}
            request = Request(origin + path, headers=headers,
                              data=None if body is None else json.dumps(body).encode())
            with urlopen(request, timeout=3) as reply:
                return json.load(reply)

        listen("/join", {})
        bar = listen("/state")["playbar"]
        self.assertEqual(bar, self.operator("media_playbar", {}))
        marker = "io.github.jeong-sik/masc.observation-effect"
        description = self.rpc("tools/call", name="lane_operator", arguments={
            "tool": "media_playbar", "arguments": {}})
        self.assertEqual(description["structuredContent"][marker], "reads_only")
        opening = self.rpc("tools/call", name="lane_operator", arguments={
            "tool": "media_open", "arguments": key})
        self.assertNotIn(marker, opening["structuredContent"])
        self.assertNotIn(token, str(bar))
        self.assertNotIn(str(self.root), str(bar))
        self.assertEqual(bar["current"], {"kind": "music", "title": "Older", "artist": "Band", "provider": "file"})
        self.assertEqual(bar["next"]["kind"], "speech")
        q = {"kind": "question", "message_id": "first", "text": "선곡 이유?" + '"' * 1100}
        for path, body, client, code in [
                ("/message", q, "unconnected", 403), ("/message", {**q, "request_id": "other"}, "player", 400),
                ("/message", {**q, "text": "\ud800"}, "player", 400),
                ("/control", {"command": "stop", "request_id": "other"}, "player", 400),
                ("/control", {"command": "skip", "segment_index": 2}, "player", 409)]:
            with self.assertRaises(HTTPError) as rejected:
                listen(path, body, client=client)
            self.assertEqual(rejected.exception.code, code)
            rejected.exception.close()
        self.assertEqual(listen("/message", q)["state"], "pending")
        self.assertEqual(self.call("radio_inbox")["item"]["text"], q["text"])
        self.operator("media_message", {**key, "message": {**q, "kind": "opinion", "message_id": "second"}})
        self.assertEqual(listen("/state")["playbar"]["mail"]["older"], "first")
        self.call("radio_reply", {**key, "message_id": "first", "answer": "your answer", "delivery": "on_air"})
        prior = listen("/state", {"message_id": "first"})["playbar"]
        self.assertEqual(prior["mail"]["newer"], "second")
        self.assertEqual(prior["next"]["kind"], "answer")
        self.assertEqual(prior, self.operator("media_playbar", {**key, "message_id": "first"}))
        skip = {"command": "skip", "segment_index": bar["segment_index"]}
        self.assertEqual(listen("/control", skip)["pending_control"], "skip")
        self.wait_for(lambda s: s["track_id"] == "two")
        self.operator("media_control", {**key, "control": skip}, failure="stale_segment")
        self.assertEqual(listen("/state", {"message_id": "first"})["playbar"]["mail"]["item"]["state"], "spoken")
        self.operator("media_control", {**key, "control": {"command": "stop"}})
        self.wait_for(lambda s: s["phase"] == "stopped")
        self.call("radio_listen", key, error="show_not_live")
        self.assertFalse(listen("/state")["playbar"]["active"])
        self.call("radio_reply", {**key, "message_id": "second", "answer": "after show", "delivery": "screen"})
        self.assertEqual(listen("/state")["playbar"]["mail"]["item"]["answer"], "after show")
        self.call("radio_start", self.plan("replacement"))
        with self.assertRaises(HTTPError) as expired:
            listen("/control", {"command": "stop"})
        self.assertEqual(expired.exception.code, 403)
        expired.exception.close()
        self.assertEqual(self.call("radio_status")["request_id"], "replacement")

    def test_browser_state_still_works_during_mail_outage_and_requires_stop_ack(self):
        self.close()
        # Make the real listener lease short for a non-acknowledging SDK.
        self.launch(wrapper=WRAPPER.replace("main(TestPlayer)", "import listener; listener.LEASE_SECONDS = 0.6; main(TestPlayer)"))
        outcome = self.call("radio_start", {"request_id": "no-ack", "title": "No ACK",
                            "tracks": [{"intro": "hello", "url": "https://youtu.be/M7lc1UVf-VE"}]})
        self.wait_for(lambda s: s["phase"] == "awaiting_listener")
        origin, token = urldefrag(outcome["listener_url"])
        origin = origin.rstrip("/")
        headers = {"X-Radio-Session": token, "X-Radio-Client": "browser",
                   "Origin": origin, "Content-Type": "application/json"}

        def send(path, data=None):
            req = Request(origin + path, headers=headers, data=json.dumps(data).encode() if data is not None else None)
            with urlopen(req, timeout=3) as response:
                return json.load(response)

        send("/join", {})
        with closing(sqlite3.connect(self.root / "radio.sqlite3")) as db:
            db.execute("ALTER TABLE listener_mail RENAME TO inaccessible")
        state = send("/state")
        self.assertEqual(state["playbar"]["mail_error"], "mail_unavailable")
        self.assertEqual(state["segment"]["provider"], "youtube")
        send("/control", {"command": "stop"})
        deadline = time.monotonic() + 3
        while self.call("radio_status")["phase"] != "failed":
            self.assertLess(time.monotonic(), deadline)
            try:
                self.assertTrue(send("/state")["segment"]["stopping"])
            except HTTPError as expired:
                self.assertEqual(expired.code, 403)
                expired.close()
                break
            time.sleep(0.05)
        self.assertEqual(self.wait_for(lambda s: s["phase"] == "failed")["error"], "listener_disconnected")

    def test_late_browser_skip_cannot_resume_a_detaching_worker(self):
        outcome = self.call("radio_start", {"request_id": "detach", "title": "End",
                            "tracks": [{"intro": "hello", "url": "https://youtu.be/M7lc1UVf-VE"}],
                            "closing": "should not air"})
        origin, token = urldefrag(outcome["listener_url"])
        origin = origin.rstrip("/")
        headers = {"X-Radio-Session": token, "X-Radio-Client": "browser",
                   "Origin": origin, "Content-Type": "application/json"}

        def send(path, data=None):
            req = Request(origin + path, headers=headers, data=json.dumps(data).encode() if data else None)
            with urlopen(req, timeout=3) as response:
                return json.load(response)

        self.wait_for(lambda s: s["phase"] == "awaiting_listener")
        send("/join", {"connect": True})
        self.worker.stdin.close()
        try:
            deadline = time.monotonic() + 3
            while not (segment := send("/state")["segment"])["stopping"]:
                self.assertLess(time.monotonic(), deadline)
            with self.assertRaises(HTTPError) as refused:
                send("/control", {"command": "skip", "segment_index": segment["index"]})
            self.assertEqual(refused.exception.code, 409)
            refused.exception.close()
        finally:
            send("/event", {"event": "stopped", "index": 1})
        self.close()
        self.assertNotIn("begin should not air", self.events())

    def test_visible_player_events_advance_the_same_show(self):
        outcome = self.call("radio_start", {
            "request_id": "stream", "title": "Streaming show",
            "tracks": [{"intro": "hello", "url": "https://youtu.be/M7lc1UVf-VE"}],
            "closing": "goodnight",
        })
        origin, token = urldefrag(outcome["listener_url"])
        origin = origin.rstrip("/")
        headers = {"X-Radio-Session": token, "X-Radio-Client": "test-player",
                   "Origin": origin, "Content-Type": "application/json"}

        def browser(path, body=None, **changes):
            request = Request(origin + path, headers={**headers, **changes},
                              data=None if body is None else json.dumps(body).encode())
            with urlopen(request, timeout=3) as response:
                return json.load(response)

        waiting = self.wait_for(lambda status: status["phase"] == "awaiting_listener")
        self.assertEqual(waiting["played"], 1)
        self.assertNotIn("begin goodnight", self.events())
        with self.assertRaises(HTTPError) as denied:
            browser("/join", {}, Origin="https://example.com")
        self.assertEqual(denied.exception.code, 403)
        denied.exception.close()
        with self.assertRaises(HTTPError) as denied:
            browser("/join", {}, **{"X-Radio-Session": "invalid"})
        self.assertEqual(denied.exception.code, 403)
        denied.exception.close()
        self.assertTrue(browser("/join", {})["connected"])
        with self.assertRaises(HTTPError) as competing:
            browser("/join", {}, **{"X-Radio-Client": "second-tab"})
        self.assertEqual(competing.exception.code, 409)
        competing.exception.close()
        segment = browser("/state")["segment"]
        self.assertEqual((segment["provider"], segment["id"]), ("youtube", "M7lc1UVf-VE"))
        with self.assertRaises(HTTPError) as premature:
            browser("/event", {"index": segment["index"], "event": "ended"})
        self.assertEqual(premature.exception.code, 409)
        premature.exception.close()
        browser("/event", {"index": segment["index"], "event": "playing"})
        self.assertEqual(self.call("radio_status")["phase"], "playing")
        browser("/event", {"index": segment["index"], "event": "paused"})
        self.assertEqual(self.call("radio_status")["phase"], "awaiting_listener")
        browser("/event", {"index": segment["index"], "event": "playing"})
        browser("/event", {"index": segment["index"], "event": "ended"})
        result = self.wait_for(lambda status: status["phase"] == "completed")
        self.assertEqual((result["played"], result["skipped"]), (3, 0))
        self.assertEqual(self.events(), ["begin hello", "end hello", "begin goodnight", "end goodnight"])
        self.assertNotIn("listener_url", result)

        late = self.call("radio_start", {
            "request_id": "skip-race", "title": "Skip race",
            "tracks": [{"intro": "second show", "url": "https://youtu.be/M7lc1UVf-VE"}],
        })
        _, token = urldefrag(late["listener_url"])
        headers["X-Radio-Session"] = token
        browser("/join", {})
        segment_index = self.wait_for(lambda status: status["phase"] == "awaiting_listener")["segment_index"]
        self.call("radio_control", {"request_id": "skip-race", "command": "skip", "segment_index": segment_index})
        self.assertFalse(browser("/event", {"index": segment_index, "event": "playing"})["recorded"])
        browser("/event", {"index": segment_index, "event": "stopped"})
        settled = self.wait_for(lambda status: status["phase"] == "completed")
        self.assertEqual((settled["played"], settled["skipped"]), (1, 1))

    def test_provider_links_and_pending_playback_can_be_stopped(self):
        spotify = "https://open.spotify.com/track/4iV5W9uYEdYUVa79Axb7Rh"
        apple = "https://music.apple.com/us/album/hello/1544491232?i=1544491266"
        self.assertEqual(self.call("radio_link", {"url": spotify.replace("/track/", "/intl-ko/track/")}), {
            "provider": "spotify", "url": spotify, "mode": "open_in_provider",
        })
        self.call("radio_link", {"url": "https://www.youtube.com.example/watch?v=M7lc1UVf-VE"}, error="invalid_request")
        plan = {"request_id": "stream", "title": "Stream", "tracks": [{"intro": "hello", "url": spotify}]}
        self.call("radio_start", plan, error="spotify_open_in_app")
        plan["tracks"][0]["url"] = apple
        self.call("radio_start", plan, error="apple_music_not_configured")
        plan["tracks"][0]["url"] = "https://www.youtube.com/watch?v=M7lc1UVf-VE"
        self.call("radio_start", plan)
        self.wait_for(lambda status: status["phase"] == "awaiting_listener")
        self.call("radio_control", {"request_id": "stream", "command": "stop"})
        outcome = self.wait_for(lambda status: status["phase"] == "stopped")
        self.assertEqual(outcome["played"], 1)

    def test_soloist_plays_exact_tracks_and_waits_for_exit(self):
        self.close()
        profile = self.root / "spotify"
        (profile / "data").mkdir(parents=True)
        binary = profile / "soloist"
        binary.write_text(f"#!{sys.executable}\n" + """
from pathlib import Path
import sys
import time

root = Path(sys.argv[0]).parent
uri = sys.argv[-1]
assert sys.argv[1:] == [
    "--device-name", "Keeper Radio DJ", "--data-dir", str(root / "data"),
    "--cache-dir", str(root / "cache"), "--single-track", uri,
]
if uri.endswith("0001"):
    print("Soloist playback failed", file=sys.stderr)
    raise SystemExit(1)
with (root.parent / "audio-events").open("a") as log:
    print("begin", uri, file=log)
time.sleep(0.12 if uri.endswith("PZu") else 30)
with (root.parent / "audio-events").open("a") as log:
    print("end", uri, file=log)
""")
        binary.chmod(0o700)
        self.launch(("--spotify-soloist-dir", str(profile)))
        first_id, second_id = "6UCFZ9ZOFRxK8oak7MdPZu", "4iV5W9uYEdYUVa79Axb7Rh"
        first_uri, second_uri = (f"spotify:track:{track_id}" for track_id in (first_id, second_id))
        plan = {"request_id": "soloist", "title": "Spotify", "closing": "goodnight", "tracks": [
            {"intro": "hello", "url": f"https://open.spotify.com/intl-ko/track/{first_id}"},
            {"intro": "next", "url": f"https://open.spotify.com/track/{second_id}"},
        ]}
        video = {"intro": "video", "url": "https://youtu.be/M7lc1UVf-VE"}
        local = {"intro": "local", "track_id": "one"}
        spotify = plan["tracks"][0]
        for tracks in ([spotify, local, video], [video, local, spotify]):
            with self.subTest(first=tracks[0]["intro"]):
                denied = self.call("radio_start", {**plan, "tracks": tracks}, error="mixed_streaming_providers")
                self.assertIn("3", denied["message"])
                self.assertIn("1", denied["message"])
                self.assertNotIn("https://", denied["message"])
                self.assertEqual(self.call("radio_status")["phase"], "idle")
                self.assertEqual(self.events(), [])
        self.assertNotIn("listener_url", self.call("radio_start", plan))
        canonical_first = {**plan["tracks"][0], "url": f"https://open.spotify.com/track/{first_id}"}
        same_request = self.call("radio_start", {**plan, "tracks": [canonical_first, plan["tracks"][1]]})
        self.assertEqual(same_request["request_id"], plan["request_id"])
        playing = self.wait_for(lambda status: f"begin {second_uri}" in self.events())
        self.assertEqual((playing["played"], playing["track_id"]), (3, f"spotify:{second_id}"))
        self.call("radio_control", {"request_id": "soloist", "command": "skip",
                                    "segment_index": playing["segment_index"]})
        completed = self.wait_for(lambda status: status["phase"] == "completed")
        self.assertEqual((completed["played"], completed["skipped"]), (4, 1))
        self.assertEqual(self.events(), [
            "begin hello", "end hello", f"begin {first_uri}", f"end {first_uri}",
            "begin next", "end next", f"begin {second_uri}", "begin goodnight", "end goodnight",
        ])

        self.call("radio_start", {**plan, "request_id": "soloist-failed", "tracks": [{
            "intro": "unable to play", "url": "https://open.spotify.com/track/0000000000000000000001",
        }]})
        failed = self.wait_for(lambda status: status["phase"] == "failed")
        self.assertEqual((failed["played"], failed["error"]), (1, "spotify_exit_1"))
        self.assertEqual(self.events()[-2:], ["begin unable to play", "end unable to play"])
        self.assertIn("Soloist playback failed", (self.root / "soloist.log").read_text())


class RuntimeVoiceTest(unittest.TestCase):
    def test_stop_while_acquiring_the_renderer_reaps_it_before_exit(self):
        wrapper = """
import os, signal, subprocess, sys
from pathlib import Path
sys.path.insert(0, sys.argv.pop(1))
from runtime_voice_player import main

popen = subprocess.Popen
def interrupt_launch(*args, **kwargs):
    child = popen(*args, **kwargs)
    Path("renderer.pid").write_text(str(child.pid))
    os.kill(os.getpid(), signal.SIGTERM)
    return child
subprocess.Popen = interrupt_launch
sys.exit(main())
"""
        with tempfile.TemporaryDirectory() as directory, tempfile.TemporaryFile() as status:
            root = Path(directory)
            renderer = root / "masc"
            renderer.write_text(f"#!{sys.executable}\nimport time\ntime.sleep(30)\n")
            renderer.chmod(0o700)
            fd = status.fileno()
            result = subprocess.run([sys.executable, "-B", "-c", wrapper, str(PACKAGE), str(renderer),
                                     str(root), "guest", str(root / "afplay"), str(fd)],
                                    stdin=subprocess.DEVNULL, cwd=root, pass_fds=(fd,), timeout=5)
            self.assertEqual(result.returncode, -signal.SIGTERM)
            with self.assertRaises(ProcessLookupError):
                os.kill(int((root / "renderer.pid").read_text()), 0)

    def test_plays_audio_rendered_for_the_selected_keeper(self):
        with tempfile.TemporaryDirectory() as directory:
            root = Path(directory)
            masc = root / "masc"
            masc.write_text(f"#!{sys.executable}\n" + """
import sys
assert sys.argv[1] == "voice-render"
assert sys.argv[2] == "--base-path"
assert sys.argv[4:6] == ["--agent", "guest-keeper"]
assert sys.stdin.buffer.read() == "안녕하세요".encode("utf-8")
sys.stdout.buffer.write(b"rendered clip")
""")
            player = root / "afplay"
            player.write_text(f"#!{sys.executable}\n" + """
import sys
with open(sys.argv[1], "rb") as clip:
    assert clip.read() == b"rendered clip"
""")
            masc.chmod(0o700)
            player.chmod(0o700)
            with tempfile.TemporaryFile() as status:
                fd = status.fileno()
                subprocess.run([sys.executable, "-B", str(PACKAGE / "runtime_voice_player.py"),
                                str(masc), str(root), "guest-keeper", str(player), str(fd)],
                               input="안녕하세요".encode("utf-8"), pass_fds=(fd,), check=True, timeout=5)


class ElevenLabsTest(unittest.TestCase):
    def test_truncated_speech_response_cannot_start_audio(self):
        spec = importlib.util.spec_from_file_location("elevenlabs_player", PACKAGE / "elevenlabs_player.py")
        player = importlib.util.module_from_spec(spec)
        spec.loader.exec_module(player)
        with tempfile.TemporaryDirectory() as directory:
            key = Path(directory) / "key"
            key.write_text("test-key", encoding="utf-8")
            key.chmod(0o600)
            voice = player.ElevenLabsVoice(key, "test-voice")

            socket = Mock()
            socket.makefile.return_value = BytesIO(
                b"HTTP/1.1 200 OK\r\nContent-Type: audio/mpeg\r\nContent-Length: 10\r\n\r\nID3"
            )
            response = HTTPResponse(socket)
            response.begin()
            with patch.object(player.http.client, "HTTPSConnection") as connect:
                connect.return_value.getresponse.return_value = response
                with self.assertRaisesRegex(ValueError, "incomplete MP3"):
                    voice.synthesize("안녕하세요", BytesIO())


class MacPlayerTest(unittest.TestCase):
    def run_in_package(self, body, *args):
        script = (
            "import sys\n"
            "from pathlib import Path\n"
            "pkg = Path(sys.argv.pop(1))\n"
            "sys.path.insert(0, str(pkg))\n"
            "sys.path.append(str(pkg.parent))\n"
            + body
        )
        result = subprocess.run(
            [sys.executable, "-B", "-c", script, str(PACKAGE), *args],
            capture_output=True, text=True, timeout=10,
        )
        self.assertEqual(result.returncode, 0, result.stderr or result.stdout)
        return result.stdout

    def test_local_say_selects_guest_command_and_preserves_host_command(self):
        with tempfile.TemporaryDirectory() as directory:
            self.run_in_package("""
import os, sys
from pathlib import Path
from unittest.mock import patch
from radio import MacPlayer, Speech

root = Path(sys.argv[1])
afplay = root / "afplay"
say = root / "say"
afplay.write_text("#!/bin/sh\\nexit 0\\n")
say.write_text(f"#!{sys.executable}\\nimport os, sys\\nwith open(os.environ['SAY_LOG'], 'a') as out:\\n    out.write(' '.join(sys.argv[1:]) + '|' + sys.stdin.read() + '\\\\n')\\n")
afplay.chmod(0o700)
say.chmod(0o700)
log = root / "calls.log"
os.environ["SAY_LOG"] = str(log)

class LocalVoice:
    def __init__(self, name):
        self.name = name
    def command(self, _afplay):
        return [str(say), "-v", self.name, "-f", "-"]

def which(name, path=None):
    return str(afplay if name == "afplay" else say)

with patch("radio.shutil.which", side_effect=which):
    player = MacPlayer(None, panel={"guest": LocalVoice("Guest")})
    for segment in (Speech("guest hello", speaker="guest"), Speech("host hello")):
        child = player.start(segment, None, speech_log=root / "speech.log")
        assert child.wait(timeout=5) == 0

assert log.read_text().splitlines() == [
    "-v Guest -f -|guest hello",
    "-f -|host hello",
], log.read_text()
""", directory)

    def test_unknown_speaker_raises_without_spawning_or_falling_back_to_host(self):
        with tempfile.TemporaryDirectory() as directory:
            self.run_in_package("""
import io, sys
from pathlib import Path
from unittest.mock import patch
from protocol import InvalidInput
from radio import ElevenLabsVoice, MacPlayer, RuntimeVoice, Speech

root = Path(sys.argv[1])
key = root / "key"
key.write_text("secret", encoding="utf-8")
key.chmod(0o600)
masc = root / "masc"
masc.write_text("#!/bin/sh\\nexit 0\\n")
masc.chmod(0o700)
speech_log = root / "speech.log"
speech_log.write_text("keep", encoding="utf-8")

def which(name, path=None):
    return f"/usr/bin/{name}"

with patch("radio.shutil.which", side_effect=which), patch("radio.subprocess.Popen") as popen:
    for player in (
        MacPlayer(None),
        MacPlayer(ElevenLabsVoice(key, "host-voice")),
        MacPlayer(RuntimeVoice(masc, root, "host-agent")),
    ):
        try:
            player.start(Speech("line", speaker="missing"), None, speech_log=speech_log)
        except InvalidInput:
            pass
        else:
            raise AssertionError("expected InvalidInput for unknown speaker")
        if player.elevenlabs or player.runtime_voice:
            try:
                player.render(Speech("line", speaker="missing"), io.BytesIO())
            except InvalidInput:
                pass
            else:
                raise AssertionError("expected InvalidInput in render for unknown speaker")
    assert not popen.called
    assert speech_log.read_text(encoding="utf-8") == "keep"
""", directory)

    def test_rejects_mismatched_host_and_panel_voice_backends(self):
        with tempfile.TemporaryDirectory() as directory:
            self.run_in_package("""
import sys
from pathlib import Path
from unittest.mock import patch
from protocol import InvalidInput
from radio import ElevenLabsVoice, MacPlayer, RuntimeVoice

root = Path(sys.argv[1])
key = root / "key"
key.write_text("secret", encoding="utf-8")
key.chmod(0o600)
masc = root / "masc"
masc.write_text("#!/bin/sh\\nexit 0\\n")
masc.chmod(0o700)
el = ElevenLabsVoice(key, "guest-voice")
rt = RuntimeVoice(masc, root, "guest-agent")

class LocalVoice:
    def command(self, _afplay):
        return ["/usr/bin/say", "-v", "Guest", "-f", "-"]

def which(name, path=None):
    return f"/usr/bin/{name}"

with patch("radio.shutil.which", side_effect=which):
    local = LocalVoice()
    for host, guest in ((None, el), (None, rt), (el, rt), (rt, el), (el, local), (rt, local)):
        try:
            MacPlayer(host, panel={"guest": guest})
        except InvalidInput:
            pass
        else:
            raise AssertionError(f"expected InvalidInput for {(host, guest)!r}")
""", directory)

    def test_speech_queue_close_suppresses_invalid_input_from_unplayed_cue(self):
        with tempfile.TemporaryDirectory() as directory:
            self.run_in_package("""
import asyncio, sys
from pathlib import Path
from unittest.mock import patch
from radio import ElevenLabsVoice, MacPlayer, Speech
from speech_queue import SpeechQueue

root = Path(sys.argv[1])
key = root / "key"
key.write_text("secret", encoding="utf-8")
key.chmod(0o600)

async def check():
    with patch("radio.shutil.which", side_effect=lambda name, path=None: f"/usr/bin/{name}"):
        player = MacPlayer(ElevenLabsVoice(key, "host-voice"))
    queue = SpeechQueue(player, root / "speech.log")
    queue.prepare(Speech("unplayed", speaker="missing"))
    await asyncio.sleep(0)
    await queue.close()
    assert not queue.jobs

asyncio.run(check())
""", directory)


if __name__ == "__main__":
    unittest.main()
