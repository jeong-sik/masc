"""Exercise the packaged worker on MCP stdio and signed loopback Patchbay input."""

from contextlib import closing
from dataclasses import replace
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
from types import SimpleNamespace
import unittest
from urllib.error import HTTPError
from urllib.parse import urldefrag
from urllib.request import Request, urlopen

sys.path.insert(0, str(Path(__file__).parent))
from test_radio_station import ADDONS, STATION, StationFixture, submission
from broadcast import Station
from station_worker import MAX_CURSOR, Worker, frame_size
from transmitter import Transmitter
from editorial import Step
from protocol import InvalidInput, stable_id
from reel import FRAME_BYTES, RATE

INSTALL = ADDONS.parent / "scripts/install-radio-station.py"


def form(task):
    args = submission(task)
    return {"start": args["start"], "ticket": args["ticket"], **args["content"]}


class TestDesk(StationFixture):
    def test_unobserved_date_has_no_invented_programme_or_outage(self):
        station = Station(self.room, None, None, None, None, clock=lambda: self.now)
        station.air = Transmitter(self.room, None, None)
        worker = Worker(station, 32768)
        day = self.start - 2 * 86400
        changes = self.room.db.total_changes
        grid = worker.dispatch("fm-chief", "station_grid", {"at": day})["editions"]
        for slot in grid:
            log = worker.dispatch("fm-chief", "station_log", {"start": slot["start"]})
            self.assertEqual(log["edition"]["phase"], "unobserved")
            self.assertNotIn("programme", slot)
            self.assertNotIn("dj", log["edition"])
            self.assertEqual(log["coverage"]["outages"], [])
            self.assertEqual(log["coverage"]["unobserved_seconds"], 7200)
        self.assertEqual(self.room.db.total_changes, changes)

    def test_only_closed_aligned_slots_allow_a_log_without_an_edition(self):
        station = Station(self.room, None, None, None, None, clock=lambda: self.now)
        station.air = Transmitter(self.room, None, None)
        worker = Worker(station, 32768)
        past = self.now - 7200
        future = self.start + 86400
        self.assertEqual(worker.dispatch(None, "station_grid", {"at": future})["editions"][0]["phase"], "scheduled")
        for start in (self.now, future, past - 1, True, str(past), -10**30):
            with self.subTest(start=start), self.assertRaises(InvalidInput):
                worker.dispatch(None, "station_log", {"start": start})
        with self.assertRaises(InvalidInput):
            worker.dispatch(None, "station_log", {"start": past, "cursor": {"history": 0, "pages": 0}})

    def test_skipped_draft_keeps_history_but_stops_waiting_at_airtime(self):
        actor, task = self.task()
        self.room.submit(actor, submission(task), self.now)
        before = self.room.log(self.start)
        self.assertEqual(before["edition"]["waiting_for"], "fm-grid")
        self.now = self.start
        self.assertIsNone(self.room.submit(actor, submission(task), self.now)["edition"]["waiting_for"])
        self.now += 7200
        for name in (self.lineup.name, "새 방송국"):
            self.lineup = replace(self.lineup, name=name)
            self.restart()
            station = Station(self.room, None, None, None, None, clock=lambda: self.now)
            station.air = Transmitter(self.room, None, None)
            worker = Worker(station, 32768)
            changes = self.room.db.total_changes
            grid = worker.dispatch(None, "station_grid", {"at": self.start})["editions"]
            self.assertEqual(grid[0]["step"], "grid")
            self.assertIsNone(grid[0]["waiting_for"])
            log = worker.dispatch(None, "station_log", {"start": self.start})
            self.assertEqual(log["edition"], {**before["edition"], "waiting_for": None})
            for key in ("draft", "history", "pages"):
                self.assertEqual(log[key], before[key])
            self.assertEqual(self.room.db.total_changes, changes)

    def test_emergency_status_and_role_forms(self):
        dial = SimpleNamespace(now={"edition": None, "next": None, "source": "memory"})
        station = Station(self.room, None, dial, None, None, clock=lambda: self.now)
        station.air = Transmitter(self.room, None, None)
        worker = Worker(station, 32768)
        self.assertEqual(worker.dispatch(None, "station_status", {})["on_air"], dial.now)
        task, = worker.dispatch("fm-calendar", "station_desk", {})["assignments"]
        self.assertEqual(task["tool"], "station_schedule")
        self.assertEqual(task["content_fields"], ["commission"])
        with self.assertRaises(InvalidInput):
            worker.dispatch("fm-calendar", "station_desk", {"start": 0})
        with self.assertRaises(InvalidInput):
            worker.dispatch("fm-calendar", "station_schedule", submission(task))
        self.assertEqual(self.room.log(task["start"])["draft"], {})

    def test_reminder_receipt_cannot_approve_or_interrupt_an_edition(self):
        station = Station(self.room, None, None, None, None, clock=lambda: self.now)
        station.air = Transmitter(self.room, None, None)
        worker = Worker(station, 32768)

        def call(tool, args):
            caller = {"kind": "keeper", "name": "fm-chief"}
            return worker.call("lane_call", {"tool": tool, "arguments": args, "caller": caller})["structuredContent"]

        reminder = {"start": self.start, "revision": 0, "reason": "reconnected", "request_id": "r1"}
        receipt = call("station_remind", reminder)
        self.assertEqual(receipt["keeper"], "fm-calendar")
        self.advance(Step.REVIEW)
        _, task = self.task()
        approval = form(task)
        wrong = {**approval, "ticket": stable_id("reminder", "fm-chief", "r1")}
        self.assertEqual(call("station_approve", wrong)["code"], "ticket_conflict")
        self.assertEqual(call("station_remind", reminder), receipt)
        self.assertFalse(call("station_approve", approval)["duplicate"])
        self.assertTrue(call("station_approve", approval)["duplicate"])

    def test_delayed_render_alerts_have_no_keeper_to_remind(self):
        row = self.advance()
        self.now = self.start - 60
        self.room.tick(self.now)
        for actor in ("fm-chief", "fm-calendar"):
            notice, = [n for n in self.room.desk(actor, self.now)["notices"] if n["start"] == self.start]
            self.assertEqual(notice["purpose"], "escalate")
            self.assertNotIn("station_remind", notice["tools"])
            self.assertEqual("station_return" in notice["tools"], actor == "fm-chief")
        self.room.rendered(self.start, row["revision"], self.now, reel="ready")
        for actor in ("fm-chief", "fm-calendar"):
            self.assertFalse(any(n["start"] == self.start for n in self.room.desk(actor, self.now)["notices"]))

    def test_final_window_handoff_alerts_follow_the_current_assignment(self):
        self.start += 86400
        self.now = self.start - 240
        self.restart()
        self.advance(Step.GRID)
        self.now = self.start - 1
        self.room.tick(self.now)
        self.assertEqual(sorted((p["keeper"], p["purpose"]) for p in self.outbound()),
                         [("fm-calendar", "escalate"), ("fm-chief", "escalate"), ("fm-grid", "assign")])
        for actor in ("fm-chief", "fm-calendar"):
            notice, = [n for n in self.room.desk(actor, self.now)["notices"] if n["start"] == self.start]
            self.assertEqual(notice["revision"], self.room.get(self.start)["revision"])
            self.assertIn("station_remind", notice["tools"])
        self.advance(Step.REVIEW)
        self.assertEqual(sorted((p["keeper"], p["purpose"]) for p in self.outbound()),
                         [("fm-calendar", "escalate"), ("fm-chief", "assign")])
        self.advance()
        self.assertEqual(self.outbound(), [])
        self.room.take(self.start)
        for actor in ("fm-chief", "fm-calendar"):
            notice, = [n for n in self.room.desk(actor, self.start)["notices"] if n["start"] == self.start]
            self.assertEqual(notice["purpose"], "substitute")

    def test_combined_status_does_not_truncate_shared_listener(self):
        topics = {"edition": {"topic": "x" * 9000}, "next": {"topic": "y" * 9000}}
        station = Station(self.room, None, SimpleNamespace(now=topics), None, None, clock=lambda: self.now)
        station.air = Transmitter(self.room, None, None)
        worker = Worker(station, 32768)
        status = worker.dispatch(None, "station_status", {})
        self.assertTrue(status["on_air"]["edition"]["topic_in_log"])
        self.assertTrue(status["on_air"]["next"]["topic_in_log"])
        self.assertIn("topic", station.dial.now["edition"])
        self.assertIn("topic", station.dial.now["next"])

    def test_replan_keeps_every_history_row_when_text_copy_would_overflow(self):
        self.advance(Step.REVIEW)
        actor, review = self.task()
        station = Station(self.room, None, None, None, None, clock=lambda: self.now)
        station.air = Transmitter(self.room, None, None)
        worker = Worker(station, 32768)
        receipt = worker.dispatch(actor, review["tool"], {**form(review), "note": "승인" * 1000})
        # Scale the transport envelope to the exact pre-air response, then
        # verify that this same contribution would have passed preflight.
        header = {**self.room.log_header(self.start), "coverage": station.air.coverage(self.start, self.now),
                  "history": [], "pages": [], "next_cursor": MAX_CURSOR}
        worker.limit = frame_size(header, operator=True)
        worker.preflight(self.start, self.now, receipt)
        self.room.rendered(self.start, receipt["edition"]["revision"], self.now, reel="f" * 64)
        self.lineup = replace(self.lineup, name="새 편성")
        self.restart()
        station.room = worker.room = self.room
        station.air = Transmitter(self.room, None, None)
        actor, schedule = self.task()
        worker.dispatch(actor, schedule["tool"], form(schedule))
        expected = self.room.log(self.start)
        for port in ("lane_operator", "lane_call"):
            rows, args = [], {"start": self.start}
            while True:
                params = {"tool": "station_log", "arguments": args}
                if port == "lane_call":
                    params["caller"] = {"kind": "keeper", "name": "fm-chief"}
                reply = worker.call(port, params)
                wire = {"jsonrpc": "2.0", "id": -sys.maxsize - 1, "result": reply}
                self.assertLessEqual(len(json.dumps(wire, ensure_ascii=False).encode()) + 1, worker.limit)
                page = reply["structuredContent"]
                if port == "lane_operator":
                    self.assertEqual(page["status"], "confirmed")
                    page = page["result"]
                rows.extend(page["history"])
                if "next_cursor" not in page:
                    break
                self.assertNotEqual(args.get("cursor"), page["next_cursor"])
                args["cursor"] = page["next_cursor"]
            self.assertEqual(rows, expected["history"])

    def test_shared_desk_and_growing_coverage(self):
        station = Station(self.room, None, None, None, None, clock=lambda: self.now)
        station.air = Transmitter(self.room, None, None)
        worker = Worker(station, 32768)
        queue = self.room.desk("fm-calendar", self.now)["assignments"]
        for task in queue:
            args = form(task)
            args["commission"] = "x" * 10000
            worker.dispatch("fm-calendar", task["tool"], args)
        narrowed = worker.dispatch("fm-grid", "station_desk", {})
        self.assertEqual(narrowed["additional_assignments"], 1)
        self.assertEqual([item["start"] for item in narrowed["assignments"]], [queue[0]["start"]])
        focused = worker.dispatch("fm-grid", "station_assignment", {"start": self.start})
        self.assertEqual([item["start"] for item in focused["assignments"]], [self.start])
        self.now = self.start + 900
        with self.room.db:
            self.room.db.executemany("INSERT INTO outages VALUES (?,?)",
                                     [(self.start + n, self.start + n + 1) for n in range(0, 300, 2)])
        first = worker.dispatch(None, "station_log", {"start": self.start})
        self.assertEqual(len(first["coverage"]["outages"]), 150)
        self.assertNotIn("draft", first)
        more = worker.dispatch(None, "station_log", {"start": self.start, "cursor": first["next_cursor"]})
        self.assertEqual(more["draft"], focused["assignments"][0]["draft"])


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
        self.assertLessEqual(len(raw), self.manifest["resources"]["max_reply_bytes"])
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
        key = self.root / ".masc/secrets/lane-webhooks/radio-station/page-fm-calendar/signing"
        key.unlink()
        self.assertNotEqual(self.install(check=False).returncode, 0)
        self.assertFalse(key.exists())
        self.assertEqual(calendar.read_text(), "# human edit")

    def test_unreadable_handoff_rolls_back_and_preserves_ticket(self):
        self.launch()
        start = self.operate("station_grid")["editions"][2]["start"]
        task, = self.call("fm-calendar", "station_assignment", {"start": start})["assignments"]
        args = form(task)
        limit = self.manifest["resources"]["max_reply_bytes"]
        # A legal request can still create an unreadable result. MCP sends
        # structuredContent and a second, JSON-escaped text representation.
        args["commission"] = "x" * (limit // 2)
        rejected = self.call("fm-calendar", task["tool"], args)
        self.assertEqual(rejected["code"], "reply_too_large")
        log = self.operate("station_log", start=start)
        self.assertEqual(log["draft"], {})
        self.assertEqual(log["history"], [])
        self.assertNotIn("fm-grid", {p["keeper"] for p in log["pages"]})
        self.assertEqual(self.call("fm-calendar", "station_assignment", {"start": start})["assignments"], [task])
        args["commission"] = "x" * (limit // 3)
        self.assertEqual(self.call("fm-calendar", task["tool"], args)["recorded"], "schedule")
        grid, = self.call("fm-grid", "station_assignment", {"start": start})["assignments"]
        contribution = form(grid)
        contribution["reason"] = "y" * (limit // 4)
        self.assertEqual(self.call("fm-grid", grid["tool"], contribution)["code"], "reply_too_large")
        self.assertEqual(self.call("fm-grid", grid["tool"], form(grid))["recorded"], "grid")
        # A return note and a reminder also have to be readable after acceptance.
        recall = {"start": start, "revision": 2, "step": "grid", "reason": "z" * (limit // 3)}
        self.assertEqual(self.call("fm-chief", "station_return", recall)["code"], "reply_too_large")
        remind = {"start": start, "revision": 2, "request_id": "too-big", "reason": "z" * (limit // 2)}
        self.assertEqual(self.call("fm-chief", "station_remind", remind)["code"], "reply_too_large")
        self.assertEqual(self.operate("station_log", start=start)["edition"]["waiting_for"], "fm-editor")

    def test_each_log_page_fits_both_ports_after_repeated_returns(self):
        # This deliberately selects a smaller resource envelope than the installation.
        self.manifest["resources"]["max_reply_bytes"] = 32768
        self.launch()
        start = self.operate("station_grid")["editions"][2]["start"]
        commission = '쉼표, "따옴표"\\줄바꿈\n' * 120
        for i in range(6):
            task, = self.call("fm-calendar", "station_assignment", {"start": start})["assignments"]
            args = form(task)
            args["commission"] = commission + str(i)
            result = self.call("fm-calendar", task["tool"], args)
            returned = self.call("fm-chief", "station_return", {
                "start": start, "revision": result["edition"]["revision"], "step": "schedule", "reason": str(i)})
            self.assertEqual(returned["waiting_for"], "fm-calendar")
        for actor in (None, "fm-chief"):
            def read(**kwargs):
                if actor is None:
                    return self.operate("station_log", start=start, **kwargs)
                return self.call(actor, "station_log", {"start": start, **kwargs})
            page = read()
            self.assertIn("next_cursor", page)
            self.assertEqual(page["edition"]["revision"], 12)
            self.assertIn("coverage", page)
            self.assertEqual(page["draft"], {})
            history, notices = page["history"], page["pages"]
            while "next_cursor" in page:
                cursor = page["next_cursor"]
                page = read(cursor=cursor)
                self.assertNotEqual(page.get("next_cursor"), cursor)
                history.extend(page["history"])
                notices.extend(page["pages"])
            self.assertEqual([h["action"] for h in history], ["schedule", "return"] * 6)
            self.assertEqual([h["body"]["commission"] for h in history[::2]],
                             [commission + str(i) for i in range(6)])
            self.assertEqual(len({p["delivery"] for p in notices}), len(notices))
            self.assertTrue(any(p["keeper"] == "fm-grid" for p in notices))
        for cursor in (None, {"history": -1, "pages": 0}, {"history": True, "pages": 0}, {}):
            result = self.call("fm-grid", "station_log", {"start": start, "cursor": cursor})
            self.assertEqual(result["code"], "invalid_request")

    def test_private_monitor_and_complete_mediated_roles(self):
        self.launch()
        tools = {x["name"]: x["inputSchema"] for x in self.rpc("tools/list")["tools"]}
        self.assertEqual(set(self.manifest["world"]["tools"]["export"]),
                         tools.keys() - {"lane_call", "lane_observe", "lane_operator"})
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
            queue = self.call(actor, "station_assignment", {"start": start})["assignments"]
            task = next(x for x in queue if x["start"] == start)
            self.assertEqual(task["step"], step)
            args = form(task)
            schema = tools[task["tool"]]
            self.assertFalse(schema["additionalProperties"])
            self.assertEqual(set(schema["required"]), {"start", "ticket", *task["content_fields"]})
            self.assertEqual(set(args), set(schema["required"]))
            forged = {"tool": task["tool"], "arguments": args}
            self.assertEqual(self.rpc("tools/call", name="lane_operator",
                                      arguments=forged)["structuredContent"]["status"], "failed_before_effect")
            self.assertEqual(self.call("fm-chief" if actor != "fm-chief" else "fm-grid",
                                       task["tool"], args)["code"], "not_assigned")
            edition = self.call(actor, task["tool"], args)["edition"]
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
