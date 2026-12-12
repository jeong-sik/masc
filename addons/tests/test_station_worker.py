"""Exercise the packaged worker on MCP stdio and signed loopback Patchbay input."""

from contextlib import closing
import hashlib
import hmac
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer
import json
import os
from pathlib import Path
import select
import subprocess
import sys
import tempfile
from threading import Event, Thread
import time
import tomllib
import unittest
from urllib.error import HTTPError
from urllib.parse import urldefrag
from urllib.request import Request, urlopen

sys.path.insert(0, str(Path(__file__).parent))
from test_radio_station import ADDONS, STATION, submission
from editorial import Step
from protocol import stable_id
from reel import FRAME_BYTES, RATE

INSTALL = ADDONS.parent / "scripts/install-radio-station.py"


class TestPackage(unittest.TestCase):
    def setUp(self):
        tmp = tempfile.TemporaryDirectory()
        self.addCleanup(tmp.cleanup)
        self.root = Path(tmp.name)
        self.config = self.root / ".masc/config"
        self.config.mkdir(parents=True)
        self.catalog = self.root / "tracks.toml"
        self.state = self.root / "state"
        self.state.mkdir()
        self.news = []
        self.observed = Event()
        self.receiver = ThreadingHTTPServer(("127.0.0.1", 0), self.handler())
        Thread(target=self.receiver.serve_forever, daemon=True).start()
        self.addCleanup(self.receiver.server_close)
        self.addCleanup(self.receiver.shutdown)
        # The worker sees real child exits and PCM. Codecs and voices have their
        # own installed-host checks; this fixture needs neither speech nor music rights.
        self.converter = self.root / "converter"
        self.converter.write_text(f"""#!{sys.executable}
from pathlib import Path
import sys
source = Path(sys.argv[sys.argv.index('-i') + 1])
Path(sys.argv[-1]).write_bytes(source.read_bytes()[:1] * {FRAME_BYTES * RATE})
""")
        self.converter.chmod(0o700)
        self.speech = self.root / "voice"
        self.speech.write_text('#!/bin/sh\ncat\n')
        self.speech.chmod(0o700)
        with self.catalog.open("w") as file:
            roster = tomllib.loads((STATION / "station.toml").read_text())
            for index, (track, genre) in enumerate(zip(roster["reserve"], ("ambient", "funk", "folk", "soul", "jazz"))):
                (self.root / f"{track}.wav").write_bytes(bytes([index + 1]))
                print(f'[[tracks]]\nid = "{track}"\ntitle = "Track"\nartist = "Artist"\n'
                      f'genre = "{genre}"\nfile = "{track}.wav"\n', file=file)
        self.install()
        self.declaration = tomllib.loads((self.config / "lane-addons/radio-station.toml").read_text())
        self.package = Path(self.declaration["manifest_path"]).parent
        self.manifest = tomllib.loads((self.package / "lane.toml").read_text())

    def handler(self):
        owner = self

        class Handler(BaseHTTPRequestHandler):
            def log_message(self, *_):
                pass

            def do_POST(self):
                packet = self.rfile.read(int(self.headers["Content-Length"]))
                message = json.loads(packet)
                key = self.path.split("/")[-1]
                signature = self.headers["X-MASC-Signature"]
                owner.news.append((self.path, packet, signature))
                event = "webhook:" + stable_id("lane-webhook-event-v1", "radio-station", key,
                                               message["delivery_id"])
                self.send_response(202)
                self.end_headers()
                self.wfile.write(json.dumps({"event_id": event, "state": "retained"}).encode())
                owner.observed.set()

        return Handler

    def install(self, *, check=True):
        return subprocess.run(
            [sys.executable, "-B", str(INSTALL), "--base-path", str(self.root), "--catalog", str(self.catalog),
             "--masc-port", str(self.receiver.server_port), "--runtime-tts", str(self.speech),
             "--ffmpeg", str(self.converter), "--new-crew", "docker", "--write"],
            env={k: v for k, v in os.environ.items() if k != "MASC_CONFIG_DIR"},
            text=True, capture_output=True, check=check)

    def launch(self):
        replacements = {"{state_dir}": str(self.state),
                        "{max_reply_bytes}": str(self.manifest["resources"]["max_reply_bytes"])}
        cmd = [replacements.get(arg, arg) for arg in self.manifest["command"]]
        self.worker = subprocess.Popen(cmd, cwd=self.package, stdin=subprocess.PIPE,
                                       stdout=subprocess.PIPE, stderr=subprocess.PIPE)
        self.addCleanup(self.stop, self.worker)
        self.assertEqual(self.rpc("initialize")["serverInfo"]["name"], "radio-station")

    @staticmethod
    def stop(child):
        if child.stdin.closed:
            return
        child.stdin.close()
        try:
            child.wait(timeout=10)
        finally:
            if child.poll() is None:
                child.kill()
                child.wait()
            child.stdout.close()
            error = child.stderr.read().decode()
            child.stderr.close()
        if child.returncode:
            raise AssertionError(error)

    def rpc(self, method, **params):
        message = {"jsonrpc": "2.0", "id": 1, "method": method, "params": params}
        self.worker.stdin.write(json.dumps(message).encode() + b"\n")
        self.worker.stdin.flush()
        self.assertTrue(select.select([self.worker.stdout], [], [], 15)[0], "No MCP reply")
        raw = self.worker.stdout.readline()
        if not raw:
            self.fail(self.worker.stderr.read().decode())
        reply = json.loads(raw)
        self.assertNotIn("error", reply)
        return reply["result"]

    def call(self, keeper, name, args=None):
        control = {"tool": name, "arguments": {} if args is None else args,
                   "caller": {"kind": "keeper", "name": keeper}}
        return self.rpc("tools/call", name="lane_call", arguments=control)["structuredContent"]

    def operate(self, tool, **args):
        value = self.rpc("tools/call", name="lane_operator",
                         arguments={"tool": tool, "arguments": args})["structuredContent"]
        self.assertEqual(value["status"], "confirmed")
        return value["result"]

    def test_actual_patch_bindings_secrets_and_safe_reinstall(self):
        patch = tomllib.loads((self.config / "patches/radio-station.toml").read_text())
        keepers = {p.stem for p in (self.config / "keepers").glob("*.toml")}
        self.assertEqual({c["to"] for c in patch["cables"]}, {f"keeper:{k}.in.inbox" for k in keepers})
        hooks = {h["output_id"] for h in self.declaration["webhooks"]}
        self.assertEqual({c["from"] for c in patch["cables"]},
                         {f"addon:radio-station/radio-station.out.{key}" for key in hooks})
        self.assertTrue(hooks <= self.manifest["world"]["outputs"].keys())
        self.install()
        self.launch()
        self.assertTrue(self.observed.wait(10))
        for path, packet, signature in self.news.copy():
            key = path.split("/")[-1]
            self.assertIn(key, hooks)
            secret = (self.root / ".masc/secrets/lane-webhooks/radio-station" / key / "signing").read_bytes()
            self.assertEqual(signature, "sha256=" + hmac.digest(secret, packet, "sha256").hex())
            self.assertEqual(set(json.loads(packet)["payload"]), {"kind"})
        calendar = self.config / "keepers/fm-calendar.toml"
        calendar.write_text("# human edit")
        self.assertNotEqual(self.install(check=False).returncode, 0)
        self.assertEqual(calendar.read_text(), "# human edit")

    def test_private_monitor_and_complete_mediated_roles(self):
        self.launch()
        exports = {x["name"] for x in self.rpc("tools/list")["tools"]}
        self.assertTrue(set(self.manifest["world"]["tools"]["export"]) <= exports)
        self.assertTrue(self.rpc("tools/call", name="station_desk")["isError"])
        self.assertEqual(self.call("outsider", "station_desk")["code"], "forbidden")
        self.assertNotIn("listener_url", self.call("fm-chief", "station_listen"))
        private = self.operate("station_listen")["listener_url"]
        url, token = urldefrag(private)
        with self.assertRaises(HTTPError) as denied:
            urlopen(url + "now", timeout=5)
        self.assertEqual(denied.exception.code, 403)
        denied.exception.close()
        with closing(urlopen(Request(url + "stream", headers={"Authorization": f"Bearer {token}"}), timeout=5)) as stream:
            self.assertEqual(len(stream.read(RATE * FRAME_BYTES)), RATE * FRAME_BYTES)
        grid = self.operate("station_grid")["editions"]
        self.assertEqual(grid[0]["feed"], "reserve")
        start = grid[-1]["start"]
        self.assertEqual(self.call("fm-chief", "station_log", {"start": start})["code"], "unknown_edition")
        # Pick the farther scheduled edition, independent of a test crossing an hour.
        edition = grid[2]
        start = edition["start"]
        reminder = {"start": start, "revision": edition["revision"], "reason": "reconnected",
                    "request_id": "calendar-return"}
        sent = self.call("fm-chief", "station_remind", reminder)
        self.assertEqual(sent["keeper"], "fm-calendar")
        self.assertEqual(self.call("fm-chief", "station_remind", reminder), sent)
        self.assertEqual(self.call("fm-writer", "station_remind", reminder)["code"], "forbidden")
        self.assertEqual(self.call("fm-calendar", "station_remind", reminder)["code"], "self_reminder")
        for step in Step:
            actor = edition["waiting_for"]
            queue = self.call(actor, "station_desk")["assignments"]
            task = next(x for x in queue if x["start"] == start)
            self.assertEqual(task["step"], step)
            args = submission(task)
            forged = {"tool": "station_submit", "arguments": args}
            self.assertEqual(self.rpc("tools/call", name="lane_operator",
                                      arguments=forged)["structuredContent"]["status"], "failed_before_effect")
            self.assertEqual(self.call("fm-chief" if actor != "fm-chief" else "fm-grid",
                                       "station_submit", args)["code"], "not_assigned")
            edition = self.call(actor, "station_submit", args)["edition"]
        deadline = time.monotonic() + 30
        while True:
            log = self.operate("station_log", start=start)
            if log["edition"]["phase"] != "approved":
                break
            self.assertLess(time.monotonic(), deadline)
            time.sleep(0.1)
        self.assertEqual(log["edition"]["phase"], "ready")
        self.assertEqual(log["coverage"]["primary_seconds"], 0)
        self.assertEqual(log["draft"]["close"]["agreement"], "주최 측 부담")
        self.assertTrue(any(p["event"] for p in log["pages"]))
        observed = self.rpc("tools/call", name="lane_observe",
                            arguments={"binding": {"sources": []}, "sources": []})["structuredContent"]
        self.assertEqual(observed["rows"][0]["fields"]["source"], "reserve")
        self.assertNotIn(log["draft"]["close"]["agreement"], str(observed))
        self.stop(self.worker)
        self.launch()
        self.assertNotEqual(self.operate("station_listen")["listener_url"], private)
        self.assertEqual(self.operate("station_log", start=start)["draft"], log["draft"])


if __name__ == "__main__":
    unittest.main()
