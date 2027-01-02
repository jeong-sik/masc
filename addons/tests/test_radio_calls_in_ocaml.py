"""The station hands a reserved call to the native sender.

A server on this computer stands in for MASC. It keeps the call, says so for another
one, refuses it, or gives no whole answer. Fixed examples check the actual signed bytes.
The two outbox owners must make the same calls and leave the same signals.
"""

from __future__ import annotations

import asyncio
from collections import Counter
from collections.abc import Iterator
from concurrent.futures import ThreadPoolExecutor
import contextlib
import hashlib
import hmac
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer
import json
from pathlib import Path
import random
import shutil
import sys
import tempfile
import threading
import time
from types import SimpleNamespace
import unittest
from unittest import mock

try:
    import aiohttp  # noqa: F401
except ImportError as missing:
    raise unittest.SkipTest("aiohttp is not installed") from missing

sys.path.insert(0, str(Path(__file__).resolve().parent))
sys.path.insert(0, str(Path(__file__).resolve().parents[1]))
sys.path.insert(0, str(Path(__file__).resolve().parents[1] / "radio"))

from models import SignalKind  # noqa: E402
import patchbay_signal  # noqa: E402
import signal_delivery  # noqa: E402
import test_radio_signals_in_ocaml as signals  # noqa: E402
import test_radio_store_in_ocaml as records  # noqa: E402

FOLDERS = 5
STEPS = 70
STATION = "radio"
KEY = b"k" * 64
DAWN = 1_800_000_000
PATIENCE = 5.0
# The system gives this port to nobody who asks for a free one, as the servers here do.
NOBODY = 1
OUTPUTS = ("cue", "mic-ann", "panel-dee", "return-dee")
WITHOUT_KEY = "mic-ben"
KINDS = tuple(SignalKind)
OFTEN = (SignalKind.BREAK_DUE, SignalKind.BREAK_REMINDER, SignalKind.SHIFT_PREPARE)
SCRIPTS = (SignalKind.SCRIPT_REVIEW, SignalKind.SCRIPT_CHANGES, SignalKind.SCRIPT_QUEUED)
REASONS = ("prepare_script", "pre_break", "pre_break_reminder", "idle", "calendar_review", "news_review",
           "news_unavailable", "music_research", "day_plan", "reserve_needed", "reserve_offer", "station_fill",
           "programme_ended", "panel_timeout", "ann is ill")
# Most calls of these kinds have one of these reasons, and then say more.
FITTING = {SignalKind.BREAK_DUE: ("prepare_script", "pre_break") * 12,
           SignalKind.BREAK_REMINDER: ("station_fill",) * 24}
FLAGS = ("standby_unfilled", "prepare_panel", "check_requests", "prepare_story")
SECRETS = ("ann is ill", "밤편지", "Main Street")
MANNERS = ("kept", "kept", "kept before", "another", "no name", "no state", "not json", "a list", "bad", "conflict",
           "busy", "broken", "half", "nothing", "too long")

type Request = records.Request


class Masc(ThreadingHTTPServer):
    """Answers each call in the next of its manners."""

    daemon_threads = True

    def __init__(self, manners: list[str], *, replying: Path | None = None):
        super().__init__(("127.0.0.1", 0), Answer)
        self.manners = manners
        self.replying = replying
        self.calls: list[tuple[str, str | None, str | None, bytes]] = []
        self.received = threading.Event()
        self.over = threading.Event()

    def handle_error(self, request: object, client_address: object) -> None:
        """Some do not wait for the end of an answer."""


class Answer(BaseHTTPRequestHandler):
    server: Masc

    def log_message(self, format: str, *args: object) -> None:
        pass

    def do_POST(self) -> None:
        body = self.rfile.read(int(self.headers["Content-Length"]))
        manner = self.server.manners[len(self.server.calls)]
        self.server.calls.append((self.path, self.headers.get("Content-Type"),
                                  self.headers.get("X-MASC-Signature"), body))
        self.server.received.set()
        output = self.path.rsplit("/", 1)[1]
        event = patchbay_signal.event_id(STATION, output, json.loads(body)["delivery_id"])
        status, said = answer(manner, event)
        if manner.startswith("after "):
            self.server.over.wait(float(manner.split()[1]))
        if status:
            if self.server.replying is not None:
                self.server.replying.touch(exist_ok=False)
            self.send_response_only(status)
            self.send_header("Content-Length", str(len(said) * (2 if manner == "half" else 1)))
            self.end_headers()
            self.wfile.write(said)


def answer(manner: str, event: str) -> tuple[int, bytes]:
    """The status, or 0 for a line that ends without one."""
    kept = json.dumps({"state": "retained", "event_id": event}).encode()
    match manner:
        case "kept before":
            return 202, json.dumps({"state": "already_retained", "event_id": event}).encode()
        case "another":
            return 202, json.dumps({"state": "retained", "event_id": "webhook:" + "0" * 64}).encode()
        case "another before":
            return 202, b'{"state":"already_retained","event_id":"another"}'
        case "other state":
            return 202, b'{"state":"accepted","event_id":"another"}'
        case "other busy":
            return 503, b'{"state":"retained","event_id":"another"}'
        case "other conflict":
            return 409, b'{"state":"retained","event_id":"another"}'
        case "number":
            return 202, b'{"state":"retained","event_id":42}'
        case "duplicate":
            return 202, kept[:-1] + b',"event_id":"another"}'
        case "unauthenticated":
            return 401, kept
        case "denied":
            return 403, kept
        case "missing":
            return 404, kept
        case "no name":
            return 202, json.dumps({"state": "retained", "event_id": ""}).encode()
        case "no state":
            return 202, json.dumps({"event_id": event}).encode()
        case "not json":
            return 202, b"kept"
        case "a list":
            return 202, b"[%b]" % kept
        case "bad":
            return 400, kept
        case "conflict":
            return 409, kept
        case "busy":
            return 503, kept
        case "broken":
            return 200, kept
        case "nothing":
            return 0, b""
        case "too long":
            return 202, kept + b" " * (2049 - len(kept))
        case _:
            return 202, kept


class Station(signals.Station):
    """The Python station. Everything that only the broadcast knows is taken as settled."""

    async def call(self, workspace: Path, port: int, signal_id: str, now: float, back: bool) -> str:
        said: list[str] = []

        async def deliver(*args: object, **options: object) -> tuple[str | None, bool]:
            said.append("too late")
            # MASC connects again during the call.
            self.store.controller_generation += int(back)
            try:
                receipt, final = await patchbay_signal.deliver(*args, **options)
            except patchbay_signal.NotSent:
                said.append("never left")
                raise
            except patchbay_signal.ReceiptMismatch:
                said.append("taken for another")
                raise
            said.append("arrived" if receipt else "refused" if final else "unknown")
            return receipt, final

        air = SimpleNamespace(
            store=self.store, clock=lambda: now, receipt_current=lambda *_: True, wired_outputs=set(OUTPUTS),
            waiting_for_desk=lambda *_: False, signal_current=lambda *_: True, story_due=lambda *_: True,
            config=SimpleNamespace(station=SimpleNamespace(channel=lambda _: None)))
        before = self.row(signal_id)
        assert before is not None
        with mock.patch.object(signal_delivery, "deliver", deliver):
            await signal_delivery.deliver_signal(air, workspace, port, STATION, dict(before))
        if said:
            return said[-1]
        after = self.row(signal_id)
        assert after is not None
        return "not now" if after["terminal_error"] == before["terminal_error"] else "too late"

    def request(self, request: Request) -> object:
        match request:
            case ["make a call", str() as workspace, int() as port, str() as signal_id, float() as now,
                  bool() as back]:
                return asyncio.run(self.call(Path(workspace), port, signal_id, now, back))
            case _:
                return super().request(request)


def keys(folder: Path) -> Path:
    root = folder / "secrets" / "lane-webhooks" / STATION
    for directory in (folder, folder / "secrets", root.parent, root):
        directory.mkdir(mode=0o700, exist_ok=True)
    for output in OUTPUTS:
        place = root / output
        place.mkdir(mode=0o700)
        (place / "signing").write_bytes(KEY)
        (place / "signing").chmod(0o600)
    return folder


def payload(rng: random.Random, kind: SignalKind) -> dict[str, object]:
    if kind in SCRIPTS:
        return {"script_id": f"{rng.getrandbits(256):064x}", "revision": rng.randint(1, 9), "channel": "main",
                "host": "ann", "title": "밤편지", "slot_start": DAWN, "reason": "idle"}
    said: dict[str, object] = {
        "channel": rng.choice(("main", "main", "late-night-2", "Main Street", "a" * 65, "", 5, None)),
        "host": "ann", "guest": "dee", "text": "밤편지", "ask_id": "a1", "script_id": "0" * 64, "revision": 3,
        "slot_start": rng.choice((DAWN, DAWN, float(DAWN), str(DAWN), True, None)),
        "slot_end": rng.choice((DAWN + 3_600, DAWN + 3_600, None, False)),
        "reason": rng.choice((*REASONS, *FITTING.get(kind, ()), 5, None))}
    for flag in FLAGS:
        said[flag] = rng.choice((True, True, False, 1, "밤편지"))
    if kind == SignalKind.BREAK_REMINDER:
        # This one also chooses the line of the reminder. The station only ever writes true.
        said["standby_unfilled"] = said["standby_unfilled"] is True
    for word in rng.sample(("channel", "slot_start", "slot_end", "reason", *FLAGS), rng.randint(0, 3)):
        # The Python station looks for the channel of a call for music.
        if (kind, word) != (SignalKind.BREAK_DUE, "channel"):
            del said[word]
    if kind == SignalKind.SHIFT_PREPARE:
        said["slot_start"] = DAWN
    said["prepare"] = rng.random() < 0.5
    return said


class Work:
    """Signals, and calls that carry them. What Python has says what is called next."""

    def __init__(self, rng: random.Random, workspace: Path) -> None:
        self.rng, self.workspace = rng, workspace
        self.now = DAWN - 200.0
        self.manners: list[str] = []
        self.requests: list[Request] = []
        self.said: list[dict[str, object]] = []

    def do(self, station: Station, request: Request) -> object:
        self.requests.append(request)
        self.said.append(station.answer(request))
        return self.said[-1].get("ok")

    def reminded(self, station: Station) -> None:
        """Only a presenter who was reminded hears that nobody filled the time."""
        for output in (*OUTPUTS, WITHOUT_KEY):
            self.do(station, ["run", "INSERT INTO signals(id, binding, kind, priority, payload_json, created_at, "
                                     f"next_attempt_at, delivered_at) VALUES('told-{output}', '{output}', "
                                     f"'radio_break_reminder', 1, '{{}}', {DAWN - 900.0}, 0.0, {DAWN - 899.0})"])

    def posted(self, station: Station, number: int) -> None:
        kind = self.rng.choice((*KINDS, *OFTEN * 3))
        output = self.rng.choice((*OUTPUTS, *OUTPUTS, WITHOUT_KEY))
        line: dict[str, object] = {"panel-dee": "return-dee"} if self.rng.random() < 0.5 else {}
        said = {**payload(self.rng, kind), "reminder_id": f"told-{output}"}
        self.do(station, ["post", output, kind.value, said, f"call:{number}", None, False, line,
                          self.now + number * signals.APART])

    def called(self, station: Station, server: Masc) -> None:
        rng = self.rng
        waiting = "delivered_at IS NULL AND terminal_error IS NULL" if rng.random() < 0.9 else "1"
        rows = station.store.db.execute(f"SELECT id FROM signals WHERE {waiting} ORDER BY rowid").fetchall()
        if not rows:
            return
        signal_id, back = rng.choice(rows)[0], rng.random() < 0.3
        port = NOBODY if rng.random() < 0.1 else server.server_port
        self.manners.append(rng.choice(MANNERS))
        self.do(station, ["make a call", str(self.workspace), port, signal_id, self.now, back])
        self.do(station, ["signal", signal_id])
        if len(self.manners) > len(server.calls):
            self.manners.pop()
        if back:
            self.do(station, ["masc is back", self.now])

    def done_by_python(self, folder: Path) -> list[tuple[str, str | None, str | None, bytes]]:
        station, server = Station(folder), Masc(self.manners)
        with answering(server):
            try:
                self.reminded(station)
                for number in range(STEPS):
                    self.now += self.rng.choice((0.25, 1.0, 9.0))
                    if DAWN - 60 < self.now < DAWN:
                        # Too little time for both to have the same luck.
                        self.now = float(DAWN)
                    if self.rng.random() < 0.1:
                        mode = self.rng.choice((*["live"] * 6, "off", "rehearsal"))
                        self.do(station, ["run", f"INSERT OR REPLACE INTO meta(key, value) VALUES('mode', '{mode}')"])
                    if self.rng.random() < 0.45:
                        self.posted(station, number)
                    self.called(station, server)
            finally:
                station.store.close()
        return server.calls


@contextlib.contextmanager
def answering(server: Masc) -> Iterator[Masc]:
    thread = threading.Thread(target=server.serve_forever, kwargs={"poll_interval": 0.02}, daemon=True)
    thread.start()
    try:
        yield server
    finally:
        server.over.set()
        server.shutdown()
        server.server_close()


def to(port: int, requests: list[Request], from_port: int) -> list[Request]:
    return [[*request[:2], port, *request[3:]] if request[0] == "make a call" and request[2] == from_port
            else request for request in requests]


class Protocol(unittest.TestCase):
    def test_only_one_integer_version_identifies_the_program(self) -> None:
        self.assertTrue(patchbay_signal.compatible(' \n { "radio_patchbay" : 10 } \r\n'))
        for invalid in (
            '', 'null', '[]', '{}', '{"version":10}', '{"radio_patchbay":1}', '{"radio_patchbay":2}',
            '{"radio_patchbay":3}', '{"radio_patchbay":4}', '{"radio_patchbay":5}', '{"radio_patchbay":6}',
            '{"radio_patchbay":7}', '{"radio_patchbay":8}', '{"radio_patchbay":9}', '{"radio_patchbay":11}',
            '{"radio_patchbay":true}', '{"radio_patchbay":10.0}', '{"radio_patchbay":10e0}', '{"radio_patchbay":"10"}',
            '{"radio_patchbay":10,"radio_patchbay":10}', '{"radio_patchbay":10,"extra":false}',
            '{"radio_patchbay":10}\n{"radio_patchbay":10}',
        ):
            with self.subTest(line=invalid):
                self.assertFalse(patchbay_signal.compatible(invalid))


@unittest.skipUnless(shutil.which("masc-addon-worker"), "masc-addon-worker is not built")
class ReservedCalls(unittest.IsolatedAsyncioTestCase):
    def setUp(self) -> None:
        folder = tempfile.TemporaryDirectory()
        self.addCleanup(folder.cleanup)
        self.workspace = keys(Path(folder.name).resolve() / "masc")

    async def test_only_public_fields_reach_the_selected_line(self) -> None:
        # Programme, reserve, reminder and invitation tests exercise the
        # private outbox. Check the corresponding public bytes on the wire.
        clock = {"channel": "main", "slot_start": DAWN, "slot_end": DAWN + 3600}
        private = {"host": "ann", "guest": "dee", "note": "밤편지", "text": "Main Street",
                   "recipient": "dee", "edition": "private", "source": "editorial", "tools": ["radio_status"]}
        script = {"script_id": "a" * 64, "revision": 4, "channel": "main"}
        reminder = {**clock, "reason": "station_fill"}
        music = {**clock, "reason": "prepare_script"}
        cases = [
            (SignalKind.SHIFT_PREPARE, clock, clock),
            (SignalKind.SHIFT_START, {**clock, "kind_only": 1}, {}),
            *((SignalKind.BREAK_DUE, {"channel": channel}, {"channel": channel})
              for channel in ("main", "late-night-2", "a" * 64)),
            *((SignalKind.BREAK_DUE, {"channel": channel}, {})
              for channel in ("bad_slug", "bad-", "a--b", "a" * 65)),
            (SignalKind.STANDBY_OFFER, {"channel": "main", "topic": "private"}, {"channel": "main"}),
            (SignalKind.PANEL_REPLY, {**clock, "reason": "news_review"}, {"channel": "main"}),
            (SignalKind.PANEL_ASK, {**clock, "ask_id": "private"}, {"channel": "main"}),
            (SignalKind.BREAK_REMINDER, {**reminder, "fill_call_id": "private"}, reminder),
            (SignalKind.BREAK_REMINDER, {**reminder, "standby_unfilled": True},
             {**reminder, "standby_unfilled": True}),
            (SignalKind.BREAK_DUE, {**music, "prepare_story": 1, "prepare_panel": "private", "check_requests": 1},
             music),
            (SignalKind.BREAK_DUE, {**music, "prepare_story": True, "body": "private", "story_after_songs": 2},
             {**music, "prepare_story": True}),
            (SignalKind.BREAK_DUE, {**music, "prepare_panel": True, "previous_show_handover": {"text": "private"}},
             {**music, "prepare_panel": True}),
            (SignalKind.BREAK_DUE, {**music, "check_requests": True, "request_id": "private"},
             {**music, "check_requests": True}),
            (SignalKind.BREAK_DUE, {**music, "check_requests": True, "prepare_panel": True, "query_text": "private"},
             {**music, "prepare_panel": True, "check_requests": True}),
            *((kind, {**clock, **script, "kind_only": 1}, script) for kind in SCRIPTS),
            *((SignalKind.NEWSROOM_BRIEF, {**clock, "reason": reason}, {**clock, "reason": reason})
              for reason in ("music_research", "day_plan", "programme_ended")),
            *((SignalKind.NEWSROOM_BRIEF, {"channel": "main", "reason": reason, "replaces": "private"},
               {"channel": "main", "reason": reason}) for reason in ("reserve_needed", "reserve_offer")),
        ]
        with answering(Masc(["kept"] * len(cases))) as server:
            for number, (kind, payload, public) in enumerate(cases):
                with self.subTest(kind=kind, number=number):
                    delivery = f"reserved-{number}"
                    options = {"script_ref" if kind in SCRIPTS else "context": {**private, **payload}}
                    expected = patchbay_signal.event_id(STATION, "return-dee", delivery)
                    result = await patchbay_signal.deliver(self.workspace, server.server_port, STATION,
                                                           "return-dee", delivery, kind, **options)
                    self.assertEqual(result, (expected, False))
                    body = json.dumps({"delivery_id": delivery, "payload": {"kind": kind, **public}},
                                      separators=(",", ":")).encode()
                    signature = "sha256=" + hmac.new(KEY, body, hashlib.sha256).hexdigest()
                    self.assertEqual(server.calls[number], ("/api/v1/lane-webhooks/radio/return-dee",
                                                            "application/json", signature, body))
        self.assertEqual(len(server.calls), len(cases))

    async def test_the_station_uses_only_its_published_sender(self) -> None:
        program = shutil.which("masc-addon-worker")
        assert program is not None
        station = Station(self.workspace.parent / "state")
        self.addCleanup(station.store.close)
        signal = station.store.enqueue_signal(
            binding="mic-ann", kind=SignalKind.SCRIPT_CHANGES, dedup_key="correction", now=1.0,
            payload={"channel": "main", "script_id": "c" * 64, "revision": 3})
        with answering(Masc(["kept"])) as server:
            async def pump(sender: Path, now: float) -> None:
                count = await signal_delivery.pump_signals_once(
                    station.store, self.workspace, server.server_port, STATION, now=now, program=sender)
                self.assertEqual(count, 1)

            # The sender on PATH works, so using it after a failed launch
            # would acknowledge this signal on the first attempt.
            await pump(self.workspace / "unpublished", 1.0)
            self.assertFalse(server.calls)
            row = station.row(signal)
            assert row is not None
            self.assertIsNone(row["receipt_id"])
            self.assertEqual(row["attempts"], 1)
            await pump(Path(program), row["next_attempt_at"])
            row = station.row(signal)
            assert row is not None
            self.assertEqual(row["receipt_id"], patchbay_signal.event_id(STATION, "mic-ann", signal))
            self.assertEqual(len(server.calls), 1)

    async def test_invalid_reservations_never_reach_the_webhook(self) -> None:
        with answering(Masc(["kept"])) as server:
            request = {"workspace": str(self.workspace), "port": server.server_port, "installation": STATION,
                       "binding": "cue", "delivery_id": "first", "kind": "radio_shift_start",
                       "retry": False, "payload": {"channel": "main"}}
            invalid = [
                json.dumps({**request, **change}) for change in (
                    {"binding": "../cue"}, {"installation": "../radio"}, {"port": True}, {"retry": 1},
                    {"delivery_id": ""}, {"kind": "not_a_radio_signal"}, {"kind": "radio_script_changes"},
                    {"payload": []}, {"key": "private"})
            ]
            invalid += [json.dumps(request)[:-1] + ',"binding":"cue"}', '{"payload":']
            for body in invalid:
                process = await asyncio.create_subprocess_exec(
                    "masc-addon-worker", "radio-signal", stdin=asyncio.subprocess.PIPE,
                    stdout=asyncio.subprocess.PIPE, stderr=asyncio.subprocess.PIPE)
                output, error = await process.communicate(body.encode())
                self.assertEqual(process.returncode, 0)
                self.assertEqual(json.loads(output), {"outcome": "refused"})
                self.assertNotIn(b"private", error)
            self.assertFalse(server.calls)

    async def test_only_the_retained_id_settles_a_retry(self) -> None:
        uncertain = ["no name", "no state", "number", "duplicate", "other state", "not json", "a list",
                     "busy", "other busy", "unauthenticated", "denied", "missing", "broken", "half", "too long"]
        refused = ["bad", "conflict", "other conflict"]
        mismatched = ["another", "another before"]
        manners = [*uncertain, *refused, *mismatched, "kept before"]
        program = shutil.which("masc-addon-worker")
        assert program is not None
        with answering(Masc(manners)) as server:
            for number, manner in enumerate(manners):
                with self.subTest(manner=manner):
                    call = patchbay_signal.deliver(
                        self.workspace, server.server_port, STATION, "panel-dee", "wake", SignalKind.PANEL_ASK,
                        context={"channel": "main", "guest": "dee", "prepare": number == 0, "slot_start": number},
                        retry=number > 0, program=program)
                    if manner in mismatched:
                        with self.assertRaises(patchbay_signal.ReceiptMismatch):
                            await call
                    else:
                        event = patchbay_signal.event_id(STATION, "panel-dee", "wake") if manner == "kept before" else None
                        self.assertEqual(await call, (event, manner in refused))
        self.assertEqual(len(server.calls), len(manners))
        self.assertEqual(len(set(server.calls)), 1)

    async def test_unavailable_or_replaced_key_sends_nothing(self) -> None:
        async def send(output: str) -> tuple[str | None, bool]:
            return await patchbay_signal.deliver(self.workspace, server.server_port, STATION, output,
                                                 "wake", SignalKind.SHIFT_INVITE)

        with answering(Masc(["kept"])) as server:
            with self.assertRaises(patchbay_signal.NotSent):
                await send(WITHOUT_KEY)
            secrets = self.workspace / "secrets"
            moved = secrets.rename(self.workspace / "elsewhere")
            secrets.symlink_to(moved, target_is_directory=True)
            with self.assertRaises(patchbay_signal.NotSent):
                await send("mic-ann")
            self.assertFalse(server.calls)
            secrets.unlink()
            moved.rename(secrets)
            key = secrets / "lane-webhooks" / STATION / "mic-ann" / "signing"
            key.write_bytes(b"x" * 4097)
            with self.assertRaises(patchbay_signal.NotSent):
                await send("mic-ann")
            self.assertFalse(server.calls)
            key.write_bytes(KEY)
            self.assertEqual(await send("mic-ann"), (patchbay_signal.event_id(STATION, "mic-ann", "wake"), False))


@unittest.skipUnless(shutil.which(records.PROGRAM), f"{records.PROGRAM} is not built")
class CallsInOcaml(unittest.TestCase):
    def setUp(self) -> None:
        folder = tempfile.TemporaryDirectory()
        self.addCleanup(folder.cleanup)
        self.folder = Path(folder.name).resolve()
        self.state = self.folder / "state"
        self.workspace = keys(self.folder / "masc")

    def signals(self, name: str, kind: SignalKind, *, output: str = "cue", now: float = DAWN - 50.0) -> Request:
        return ["post", output, kind.value, {"channel": "main", "slot_start": DAWN, "host": "ann"}, name, None,
                False, {}, now]

    def test_the_same_calls_leave_the_same_signals(self) -> None:
        ends: Counter[str] = Counter()
        words: Counter[str] = Counter()
        for number in range(FOLDERS):
            ours, theirs = self.folder / f"ocaml-{number}", self.folder / f"python-{number}"
            work = Work(random.Random(62_960 + number), self.workspace)
            expected = work.done_by_python(theirs)
            python = next((request[2] for request in work.requests
                           if request[0] == "make a call" and request[2] != NOBODY), 0)
            server = Masc(work.manners)
            with answering(server):
                answers = records.ask(ours, to(server.server_port, work.requests, python))
            for request, wanted, said in zip(work.requests, work.said, answers, strict=True):
                with self.subTest(folder=number, request=request, ocaml=said):
                    if request[0] != "make a call":
                        self.assertEqual(signals.comparable(said), signals.comparable(wanted))
                        continue
                    end, counts, trouble = said["ok"]
                    self.assertEqual(end, wanted["ok"])
                    self.assertEqual(trouble is None, end in ("arrived", "not now", "too late"))
                    self.assertTrue(end == "arrived" or not counts)
                    self.assertNotIn("밤편지", str(trouble))
                    ends[str(end)] += 1
            self.assertEqual(server.calls, expected, number)
            self.assertEqual(records.rows(ours / "radio.sqlite3"), records.rows(theirs / "radio.sqlite3"), number)
            for *_, signature, body in expected:
                self.assertEqual(signature, "sha256=" + hmac.new(KEY, body, hashlib.sha256).hexdigest())
                for secret in SECRETS:
                    self.assertNotIn(json.dumps(secret).strip('"'), body.decode())
                words.update(list(json.loads(body)["payload"]))
        # The comparison means something only while every end and every word happens.
        self.assertEqual(set(ends), {"arrived", "taken for another", "refused", "unknown", "never left", "not now",
                                     "too late"})
        self.assertGreater(min(ends.values()), 2, ends)
        self.assertEqual(set(words), {"kind", "script_id", "revision", "channel", "slot_start", "slot_end", "reason",
                                      *FLAGS})
        self.assertGreater(min(words.values()), 2, words)

    def done(self, requests: list[Request]) -> list[object]:
        return [said.get("ok") for said in records.ask(self.state, requests)]

    def called(self, server: Masc, signal_id: object, now: float) -> Request:
        return ["make a call", str(self.workspace), server.server_port, signal_id, now, False]

    def test_a_controller_return_survives_rehearsal_and_rollback_but_is_consumed_only_once(self) -> None:
        # The live call is not due during this run unless a return advances it.
        until = float(int(time.time()) + 3600)
        live, probe, fresh = self.done([
            self.signals("live", SignalKind.SHIFT_START, now=1.0),
            self.signals("edit", SignalKind.SCRIPT_CHANGES, now=1.0),
            self.signals("not tried", SignalKind.SHIFT_START, now=1.0),
        ])
        assert isinstance(live, dict) and isinstance(probe, dict) and isinstance(fresh, dict)
        with answering(Masc(["busy", "kept before"])) as server:
            first, _, _, waiting = self.done([
                self.called(server, live["id"], 2.0),
                ["put off", live["id"], until],
                ["put off", fresh["id"], until],
                ["signal", live["id"]],
            ])
            assert isinstance(first, list) and isinstance(waiting, dict)
            self.assertEqual(first[:2], ["unknown", False])
            self.assertEqual(waiting["attempts"], 1)
            self.assertIsNone(waiting["receipt"])
            [result] = records.ask(self.state, [
                ["controller return", str(self.workspace), server.server_port, live["id"], probe["id"], until],
            ])
            self.assertIn("ok", result, result)
            report = result["ok"]
            assert isinstance(report, dict)
            self.assertIn("cannot advance this call", report["refused"])
            for when in ("rehearsing", "rolled_back", "duplicate"):
                self.assertEqual(report[when], until, when)
            self.assertEqual([json.loads(body)["delivery_id"] for _, _, _, body in server.calls],
                             [live["id"], live["id"]])

        # Even another return after reopening cannot requeue a receipt or an untried call.
        _, saved, untouched = self.done([
            ["masc is back", time.time()], ["signal", live["id"]], ["signal", fresh["id"]],
        ])
        assert isinstance(saved, dict) and isinstance(untouched, dict)
        self.assertEqual(saved["receipt"], patchbay_signal.event_id(STATION, "cue", live["id"]))
        self.assertIsNone(saved["stopped"])
        self.assertEqual((untouched["attempts"], untouched["next"]), (0, until))

    def check_newsroom_receipt(self, *, dismiss: bool) -> None:
        until = float(int(time.time()) + 3600)
        with answering(Masc(["another", "kept before"])) as server:
            [result] = records.ask(self.state, [
                ["newsroom receipt", str(self.workspace), server.server_port, until, dismiss],
            ])
            self.assertIn("ok", result, result)
            report = result["ok"]
            assert isinstance(report, dict)
            self.assertEqual((report["current"], report["reassigned"], report["again"]), (1, 0, 1))
            self.assertTrue(report["unchanged"])
            self.assertFalse(report["woken"])
            self.assertFalse(report["acknowledged"])
            self.assertEqual(report["retry_at"], until)
            self.assertEqual(report["before_retry"], 1)
            self.assertEqual((report["restarted"], report["remaining"], report["final"]), (0, 0, 0))
            deliveries = [json.loads(body)["delivery_id"] for _, _, _, body in server.calls]
            self.assertEqual(deliveries, [report["id"]] * (1 if dismiss else 2))
        [saved] = self.done([["signal", report["id"]]])
        assert isinstance(saved, dict)
        if dismiss:
            self.assertIsNone(saved["receipt"])
            # Both stores count the terminal refusal. It sends no HTTP request.
            self.assertEqual((saved["stopped"], saved["attempts"]), ("superseded", 2))
            self.assertEqual(saved["next"], until)
        else:
            self.assertEqual((saved["stopped"], saved["attempts"]), (None, 1))
            self.assertEqual(saved["receipt"], patchbay_signal.event_id(STATION, "cue", report["id"]))

    def test_a_mismatched_receipt_is_counted_until_the_controller_accepts_the_notice(self) -> None:
        self.check_newsroom_receipt(dismiss=False)

    def test_dismissing_the_story_ends_the_watch_and_retires_the_due_call_without_resending(self) -> None:
        self.check_newsroom_receipt(dismiss=True)

    def test_only_a_committed_reservation_publishes_its_new_time(self) -> None:
        before, now, later = 1.0, 5.0, 60.0
        with answering(Masc(["kept"])) as server:
            for scenario in ("bad letter", "failed commit", "postpone"):
                with self.subTest(scenario=scenario):
                    [posted] = self.done([self.signals(scenario, SignalKind.SHIFT_START, now=before)])
                    assert isinstance(posted, dict)
                    signal_id = posted["id"]
                    [report] = self.done([
                        ["inspect reservation", str(self.state), str(self.workspace),
                         server.server_port, signal_id, now, later, scenario],
                    ])
                    assert isinstance(report, dict)
                    self.assertEqual(report["decisions"], 1)
                    # A new process reads the same file after the driver exits.
                    [saved] = self.done([["signal", signal_id]])
                    assert isinstance(saved, dict)
                    if scenario == "postpone":
                        self.assertEqual(report["ended"], ["not now", False, None])
                        self.assertEqual(report["published"], [later])
                        self.assertEqual(saved["next"], later)
                    else:
                        self.assertIn("error", report)
                        self.assertEqual(report["published"], [])
                        self.assertEqual(saved["next"], before)
                    self.assertIsNone(saved["receipt"])
                    self.assertIsNone(saved["stopped"])
            self.assertEqual(server.calls, [])

    def test_reassignment_sends_once_even_if_publishing_the_reservation_fails(self) -> None:
        output, group = "mic-ann", "active-shift"
        before: Request = ["post", output, SignalKind.SHIFT_START.value, {"channel": "main", "host": "ann"},
                           "first", group, False, {}, 1.0]
        [posted] = self.done([before])
        assert isinstance(posted, dict)
        original = posted["id"]
        with answering(Masc(["kept", "kept"])) as server:
            [report] = self.done([["reassign", str(self.workspace), server.server_port, original, group]])
            assert isinstance(report, dict)
            self.assertEqual(len(server.calls), 1)
            path, _, _, body = server.calls[0]
            self.assertEqual(path.rsplit("/", 1)[-1], output)
            replacement = json.loads(body)["delivery_id"]
        self.assertNotEqual(replacement, original)
        self.assertEqual(report["published"], [original, replacement])
        self.assertEqual(report["warnings"], 1)
        first, sent, pending = self.done([["signal", original], ["signal", replacement], ["how many wait"]])
        assert isinstance(first, dict) and isinstance(sent, dict)
        self.assertEqual(first["stopped"], "superseded")
        self.assertIsNone(first["receipt"])
        self.assertEqual(sent["receipt"], patchbay_signal.event_id(STATION, output, replacement))
        self.assertEqual(pending, 0)

    def test_a_shift_that_begins_is_not_announced(self) -> None:
        with answering(Masc(["after 20"])) as server:
            [posted] = self.done([self.signals("next", SignalKind.SHIFT_PREPARE)])
            assert isinstance(posted, dict)
            [end, left] = self.done([self.called(server, posted["id"], DAWN - 0.5), ["signal", posted["id"]]])
        self.assertEqual(end, ["too late", False, None])
        self.assertEqual(left["stopped"], "preparation_expired")
        self.assertEqual(len(server.calls), 1)

    def test_a_live_call_takes_the_line_without_losing_the_first_receipt(self) -> None:
        start = int(time.time()) + 60
        payload = {"channel": "main", "host": "ann", "slot_start": start}
        returns = {"mic-ann": "return-dee"}
        prepare: Request = ["post", "mic-ann", SignalKind.SHIFT_PREPARE.value, payload,
                            "next", None, True, returns, 1.0]
        live: Request = ["post", "mic-ann", SignalKind.SHIFT_START.value, payload,
                         "live", None, False, returns, 2.0]
        [first] = self.done([prepare])
        assert isinstance(first, dict)
        # The station must cancel the first HTTP request to send the second.
        # The server holds its answer until both requests have left the station.
        with ThreadPoolExecutor(max_workers=1) as pool, answering(Masc(["after 20", "kept"])) as server:
            sending = pool.submit(records.ask, self.state,
                                  [["dispatch", str(self.workspace), server.server_port]])
            self.assertTrue(server.received.wait(PATIENCE))
            [second] = self.done([live])
            assert isinstance(second, dict)
            self.assertEqual(sending.result(timeout=PATIENCE), [{"ok": None}])
            self.assertEqual([json.loads(body)["delivery_id"] for _, _, _, body in server.calls],
                             [first["id"], second["id"]])
        # Reopen the station. Neither another preparation nor a failed attempt
        # can erase the possibility that the first request reached the peer.
        event = patchbay_signal.event_id(STATION, "return-dee", first["id"])
        received = patchbay_signal.event_id(STATION, "return-dee", second["id"])
        _, before, sent, again, watching, late, after, waiting = self.done([
            ["lost", first["id"], False, None, time.time()],
            ["signal", first["id"]], ["signal", second["id"]], prepare, ["watched", [first["id"]]],
            ["delivered", first["id"], event, time.time()], ["signal", first["id"]], ["how many wait"],
        ])
        assert isinstance(before, dict) and isinstance(sent, dict) and isinstance(after, dict)
        self.assertEqual((before["stopped"], before["receipt"], before["attempts"], before["unsent"]),
                         ("preparation_unconfirmed", None, 0, False))
        self.assertEqual(sent["receipt"], received)
        self.assertEqual(again, {"id": first["id"], "wakes": False})
        self.assertEqual(watching, {first["id"]: "unconfirmed"})
        self.assertIs(late, True)
        self.assertEqual((after["receipt"], after["stopped"], waiting), (event, None, 0))

    def test_the_sender_reports_a_failed_receipt_write_after_preemption(self) -> None:
        prepare: Request = ["post", "mic-ann", SignalKind.SHIFT_PREPARE.value, {"channel": "main"},
                            "preempt", None, True, {"mic-ann": "return-dee"}, 1.0]
        [first] = self.done([prepare])
        assert isinstance(first, dict)
        with answering(Masc(["kept", "kept"])) as server:
            [result] = records.ask(self.state, [
                ["refuse interrupted receipt", str(self.workspace), server.server_port],
            ])
            self.assertEqual(json.loads(server.calls[0][3])["delivery_id"], first["id"])
        self.assertIn("interrupted receipt refused", str(result["refused"]))
        [kept] = self.done([["signal", first["id"]]])
        assert isinstance(kept, dict)
        self.assertEqual((kept["stopped"], kept["receipt"]), ("preparation_unconfirmed", None))

    def test_a_receipt_survives_preemption_during_shift_alarm_cleanup(self) -> None:
        [posted] = self.done([self.signals("handover", SignalKind.SHIFT_PREPARE)])
        assert isinstance(posted, dict)
        signal_id = posted["id"]
        assert isinstance(signal_id, str)
        # Put the shift boundary inside the first HTTP attempt's window
        # so the alarm belongs to the shift even with a single timer.
        with answering(Masc(["kept"])) as server:
            [answer] = self.done([["preempt on answer", str(self.workspace), server.server_port,
                                   signal_id, DAWN - 0.5, DAWN]])
        self.assertEqual([json.loads(body)["delivery_id"] for _, _, _, body in server.calls], [signal_id])
        self.assertEqual(answer, ["arrived", True, None])

        # A new driver opens the file. The first real receipt is already
        # durable and cannot be replaced by a repeated acknowledgement.
        duplicate, saved, watched = self.done([
            ["delivered", signal_id, "duplicate", DAWN + 1.0],
            ["signal", signal_id], ["watched", [signal_id]],
        ])
        self.assertIs(duplicate, False)
        assert isinstance(saved, dict)
        event = patchbay_signal.event_id(STATION, "cue", signal_id)
        self.assertEqual((saved["receipt"], saved["stopped"], watched), (event, None, {}))

    def test_recover_a_complete_reply_on_preemption_but_propagate_caller_cancellation(self) -> None:
        for caller, manner in ((False, "kept"), (False, "another"), (True, "kept")):
            with self.subTest(caller=caller, manner=manner):
                name = "caller" if caller else manner
                [posted] = self.done([self.signals(name, SignalKind.SHIFT_PREPARE)])
                assert isinstance(posted, dict)
                signal_id = posted["id"]
                assert isinstance(signal_id, str)
                # The driver stops in the pool's return path. It must see
                # cancellation there, before a normal HTTP return is possible.
                replying = self.folder / name
                with answering(Masc([manner], replying=replying)) as server:
                    [result] = records.ask(self.state, [
                        ["cancel on return", str(self.workspace), server.server_port,
                         signal_id, DAWN - 40.0, str(replying), caller],
                    ])
                    self.assertEqual([json.loads(body)["delivery_id"] for _, _, _, body in server.calls], [signal_id])
                # Reopen the database in another process, without a waiting peer.
                [saved] = self.done([["signal", signal_id]])
                assert isinstance(saved, dict)
                if caller:
                    self.assertEqual(result, {"ok": "caller cancelled"})
                    self.assertEqual((saved["receipt"], saved["stopped"], saved["attempts"], saved["unsent"]),
                                     (None, None, 0, False))
                elif manner == "another":
                    answer = result["ok"]
                    assert isinstance(answer, list)
                    self.assertEqual(answer[:2], ["taken for another", False])
                    self.assertEqual((saved["receipt"], saved["stopped"]), (None, "preparation_unconfirmed"))
                else:
                    self.assertEqual(result, {"ok": ["arrived", True, None]})
                    event = patchbay_signal.event_id(STATION, "cue", signal_id)
                    self.assertEqual((saved["receipt"], saved["stopped"]), (event, None))

    def test_a_second_attempt_waits_longer(self) -> None:
        slow = f"after {PATIENCE + 1}"
        with answering(Masc([slow, slow])) as server:
            [posted] = self.done([self.signals("slow", SignalKind.BREAK_DUE)])
            assert isinstance(posted, dict)
            first, second = self.done([self.called(server, posted["id"], DAWN - 40.0)] * 2)
        self.assertEqual((first[0], second[0]), ("unknown", "arrived"))
        self.assertEqual(server.calls[0], server.calls[1])

    def test_expiry_keeps_the_first_receipt_possible_after_an_unsent_retry(self) -> None:
        [posted] = self.done([self.signals("next", SignalKind.SHIFT_PREPARE)])
        assert isinstance(posted, dict)
        signal_id = posted["id"]
        assert isinstance(signal_id, str)
        with answering(Masc(["no name", "kept"])) as server:
            # The first request reaches the receiver. The next attempt
            # cannot leave a workspace with no output configured.
            first, retry, expired = self.done([
                self.called(server, signal_id, DAWN - 2 * PATIENCE),
                ["make a call", str(self.folder / "unconfigured"), server.server_port,
                 signal_id, DAWN - PATIENCE, False],
                self.called(server, signal_id, float(DAWN)),
            ])
            assert isinstance(first, list) and isinstance(retry, list)
            self.assertEqual((first[0], retry[0], expired), ("unknown", "never left", ["too late", False, None]))
            self.assertEqual(len(server.calls), 1)

        # Reopen the station after the deadline. Accept the receipt only once.
        event = patchbay_signal.event_id(STATION, "cue", signal_id)
        receipt: Request = ["delivered", signal_id, event, DAWN + PATIENCE]
        pending, watched, accepted, duplicate, final = self.done([
            ["how many wait"], ["watched", [signal_id]], receipt, receipt, ["signal", signal_id],
        ])
        self.assertEqual((pending, watched), (0, {signal_id: "unconfirmed"}))
        self.assertIs(accepted, True)
        self.assertIs(duplicate, False)
        assert isinstance(final, dict)
        self.assertEqual((final["receipt"], final["stopped"]), (event, None))

    def test_a_key_that_others_can_read_signs_nothing(self) -> None:
        key = self.workspace / "secrets" / "lane-webhooks" / STATION / "cue" / "signing"
        key.chmod(0o644)
        with answering(Masc(["kept"])) as server:
            [posted] = self.done([self.signals("open", SignalKind.BREAK_DUE)])
            assert isinstance(posted, dict)
            [before] = self.done([self.called(server, posted["id"], DAWN - 40.0)])
            self.assertEqual((before[0], server.calls), ("never left", []))
            key.chmod(0o600)
            [after] = self.done([self.called(server, posted["id"], DAWN - 30.0)])
        self.assertEqual(after, ["arrived", True, None])


if __name__ == "__main__":
    unittest.main()
