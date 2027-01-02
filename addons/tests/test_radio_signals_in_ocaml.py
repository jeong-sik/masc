"""The OCaml station keeps its signals to the presenters as the Python station does.

As in test_radio_store_in_ocaml.py, radio-store-driver and store.py do the same
random work in a folder each, and must answer alike and leave the same rows. The
id of a signal follows from what it is, so both sides have the same ones.
"""

from __future__ import annotations

from collections.abc import Callable
import json
from pathlib import Path
import random
import shutil
import sqlite3
import sys
import tempfile
import unittest

sys.path.insert(0, str(Path(__file__).resolve().parent))
sys.path.insert(0, str(Path(__file__).resolve().parents[1]))
sys.path.insert(0, str(Path(__file__).resolve().parents[1] / "radio"))

import test_radio_store_in_ocaml as records  # noqa: E402
from models import AskState, SignalKind, binding_id  # noqa: E402
from store import RadioStore  # noqa: E402

FOLDERS = 24
STEPS = 170
# Instants of 2027. A signal's own instant is never that of another.
DAWN = 1_800_000_000.0
APART = 2.0 ** -20
CHANNEL = "main"
HOSTS = ("ann", "ben.b")
GUESTS = ("dee", "eva")
KEYS = 3
ASKS = 6
REASONS = ("idle", "station_fill", "prepare_script", "pre_break", "pre_break_reminder", "panel_timeout",
           "panel_unavailable", "stage_open")
BRIEFS = ("music_research", "day_plan", "reserve_needed", "news_review")
OTHERS = tuple(SignalKind(kind) for kind in (
    "radio_script_review", "radio_script_changes", "radio_script_queued", "radio_shift_start",
    "radio_shift_closing", "radio_shift_invite", "radio_listener_request"))

type Request = records.Request
type Payload = dict[str, object]


def signal(row: sqlite3.Row | dict | None) -> dict[str, object] | None:
    if row is None:
        return None
    return {
        "id": row["id"], "line": row["return_binding"] or row["binding"], "kind": row["kind"],
        "payload": json.loads(row["payload_json"]), "attempts": row["attempts"], "unsent": bool(row["reserved"]),
        "next": row["next_attempt_at"], "stopped": row["terminal_error"], "receipt": row["receipt_id"]}


def in_order(rows: list[dict]) -> list[dict[str, object] | None]:
    return [signal(row) for row in sorted(rows, key=lambda row: (-row["priority"], row["created_at"]))]


def names(value: object) -> list[str]:
    assert isinstance(value, list)
    return [str(name) for name in value]


class Station:
    """The Python store, and whether it woke the sender since the last request."""

    def __init__(self, folder: Path) -> None:
        self.store = RadioStore(folder)
        self.woken = False
        self.store.register_signal_listener(self.wake)

    def wake(self) -> None:
        self.woken = True

    def row(self, signal_id: str) -> sqlite3.Row | None:
        return self.store.db.execute("SELECT * FROM signals WHERE id = ?", (signal_id,)).fetchone()

    def wired(self, returns: Payload) -> None:
        self.store._return_outputs = {normal: str(target) for normal, target in returns.items()}

    def answer(self, request: Request) -> dict[str, object]:
        self.woken = False
        try:
            return {"ok": self.request(request)}
        except (ValueError, sqlite3.IntegrityError) as error:
            return {"refused": str(error)}

    def request(self, request: Request) -> object:
        store = self.store
        match request:
            case ["run", str() as sql]:
                with store.transaction():
                    return store.db.execute(sql).rowcount
            case ["post", str() as binding, str() as kind, dict() as payload, str() as key, coalesce, bool() as again,
                  dict() as returns, float() as at]:
                self.wired(returns)
                posted = store.enqueue_signal(
                    binding=binding, kind=SignalKind(kind), payload=payload, dedup_key=key, now=at,
                    coalesce_key=coalesce if isinstance(coalesce, str) else None, restore_superseded=again)
                return {"id": posted, "wakes": self.woken}
            case ["needed", str() as binding, str() as kind, str() as key]:
                return store.needs_signal(binding, SignalKind(kind), key)
            case ["prepare shift", str(), int(), int(), str(), dict() as payload, dict() as returns, float() as at]:
                self.wired(returns)
                store.prepare_incoming_shift(payload, at)
                return self.woken
            case ["call in voice", str() as binding, str(), str(), dict() as payload, str() as key, dict() as returns,
                  float() as at]:
                self.wired(returns)
                store.prepare_during_voice(binding, payload, key, at)
                return self.woken
            case ["open", str() as guest, str() as key, list() as outputs, dict() as returns, float() as at]:
                self.wired(returns)
                early = store.activate_prepared_invitation(guest, key, at, outputs=set(names(outputs)))
                return "wakes" if self.woken else "stays" if early else "not early"
            case ["claim", str() as signal_id, bool() as unsent, int() as attempts, dict() as payload]:
                return store.begin_signal_delivery({"id": signal_id, "reserved": int(unsent), "attempts": attempts,
                                                    "payload_json": json.dumps(payload, ensure_ascii=False)})
            case ["delivered", str() as signal_id, str() as receipt, float() as at]:
                before = self.row(signal_id)
                store.mark_signal_delivered(signal_id, receipt, at)
                after = self.row(signal_id)
                return before is not None and after is not None and before["delivered_at"] != after["delivered_at"]
            case ["refused", str() as signal_id, str() as reason, float() as at]:
                return store.fail_signal(signal_id, at, terminal=reason)
            case ["lost", str() as signal_id, bool() as reconnected, before, float() as at]:
                return store.fail_signal(signal_id, at, controller=store.controller_generation - int(reconnected),
                                         reserved_attempt=before if isinstance(before, int) else None)
            case ["hold", str() as signal_id, bool() as expired, list() as outputs, dict() as returns, float() as at]:
                self.wired(returns)
                store.hold_signal(dict(self.row(signal_id) or {"id": signal_id, "reserved": 0}), at, expired=expired,
                                  outputs=set(names(outputs)))
                return self.woken
            case ["put off", str() as signal_id, float() as until]:
                return store.defer_signal(signal_id, until)
            case ["outputs changed", list() as outputs, float() as now]:
                installed = set(names(outputs))
                # The first attempt can use the returning line. Once tried,
                # only a move to the shared cue can end its backoff early.
                pending = store.db.execute(
                    """SELECT id, binding, return_binding, attempts FROM signals
                       WHERE delivered_at IS NULL AND terminal_error IS NULL AND next_attempt_at>?
                       AND kind=? AND reserved=1 AND live_retry_base IS NOT NULL""",
                    (now, SignalKind.PANEL_ASK),
                ).fetchall()
                for row in pending:
                    private = {row["binding"], row["return_binding"]}
                    address = row["return_binding"] if row["return_binding"] is not None else row["binding"]
                    if ((row["attempts"] == 0 and address in installed)
                            or ("cue" in installed and private.isdisjoint(installed))):
                        store.db.execute("UPDATE signals SET next_attempt_at=? WHERE id=?", (now, row["id"]))
                return None
            case ["masc is back", float() as now]:
                store.controller_generation += 1
                return store.recheck_live_calls(now)
            case ["speaks", str() as channel, str() as host, float() as at]:
                return store.retire_host_calls(channel, host, at)
            case ["withdraw", str() as kind, str() as ask]:
                return store._withdraw_panel_notice(SignalKind(kind), ask)
            case _:
                return self.question(request)

    def question(self, request: Request) -> object:
        store = self.store
        match request:
            case ["due", list() as busy, bool() as early, int() as most, float() as now]:
                return [signal(row) for row in store.due_signals(now, most, busy=frozenset(names(busy)),
                                                                 prepare_panel=early)]
            case ["signal", str() as signal_id]:
                return signal(self.row(signal_id))
            case ["how many wait"]:
                return store.pending_signals_count()
            case ["urgent", str() as line, float() as now]:
                return in_order(store.urgent_return_calls(line, now))
            case ["last delivered", str() as binding, str() as coalesce]:
                found = store.last_calendar_delivery(binding, coalesce.removeprefix("calendar_review:"))
                return signal(self.row(found[0])) if found else None
            case ["cued", str() as signal_id, list() as outputs, float() as until]:
                row = self.row(signal_id)
                if row is None:
                    return False
                payload = json.loads(row["payload_json"])
                state = AskState.OPEN if row["kind"] == SignalKind.PANEL_ASK else AskState.ANSWERED
                return store.preparation_cued({**payload, "id": payload["ask_id"], "state": state},
                                              set(names(outputs)), until)
            case ["watched", list() as ids]:
                return {name: "unconfirmed" if pending else "paused"
                        for name, pending in store._receipt_watch(set(names(ids))).items()}
            case _:
                raise AssertionError(f"not a request: {request}")


def comparable(said: dict[str, object]) -> dict[str, object]:
    return {"refused": True} if "refused" in said else said


@unittest.skipUnless(shutil.which(records.PROGRAM), f"{records.PROGRAM} is not built")
class SignalsInOcaml(unittest.TestCase):
    def setUp(self) -> None:
        folder = tempfile.TemporaryDirectory()
        self.addCleanup(folder.cleanup)
        self.folder = Path(folder.name).resolve()

    def test_a_calendar_answer_arrives_after_the_next_edition_queues(self) -> None:
        editor = "ann"
        binding = binding_id("desk", editor)
        reason = "calendar_review"
        place = f"{reason}:{CHANNEL}"
        kind = SignalKind.NEWSROOM_BRIEF

        def edition(name: str, at: float) -> tuple[Request, str, Payload]:
            key = f"{place}:{name}"
            payload: Payload = {"source": "editorial", "channel": CHANNEL, "recipient": editor,
                                "reason": reason, "edition": name, "items": None,
                                "tools": ["radio_status", "radio_newsroom"]}
            return (["post", binding, kind.value, payload, key, place, True, {}, at],
                    RadioStore._signal_id(binding, kind, key), payload)

        first, old, payload = edition("B", DAWN)
        second, new, _ = edition("C", DAWN + 1)
        at = DAWN + 2
        cases: tuple[tuple[Request, str | None, str | None, int], ...] = (
            (["delivered", old, "receipt-B", at], "receipt-B", None, 0),
            (["refused", old, "rejected_or_unconfigured", at], None, "rejected_or_unconfigured", 1),
            (["lost", old, False, None, at], None, "superseded", 0),
        )
        for answer, receipt, stopped, attempts in cases:
            with self.subTest(answer=answer[0]):
                ours = self.folder / f"ocaml-{answer[0]}"
                theirs = self.folder / f"python-{answer[0]}"
                requests: list[Request] = [
                    first, ["claim", old, False, 0, payload], second, ["signal", old],
                    answer, ["signal", old], ["signal", new], ["last delivered", binding, place],
                    ["needed", binding, kind.value, f"{place}:B"],
                ]
                station = Station(theirs)
                try:
                    expected = [station.answer(request) for request in requests]
                    self.assertEqual(expected[1], {"ok": True})
                    self.assertTrue(station.store.signal_pending(new))
                    row = station.row(old)
                    if row is None:
                        self.fail("the previous calendar edition disappeared")
                    self.assertEqual((row["receipt_id"], row["terminal_error"], row["attempts"]),
                                     (receipt, stopped, attempts))
                    self.assertEqual(station.store.last_calendar_delivery(binding, CHANNEL),
                                     (old, "B") if receipt else None)
                    self.assertEqual(expected[-1], {"ok": stopped == "superseded"})
                finally:
                    station.store.close()
                self.assertEqual(records.ask(ours, requests), expected)
                self.assertEqual(records.rows(ours / "radio.sqlite3"), records.rows(theirs / "radio.sqlite3"))

    def test_the_same_work_leaves_the_same_signals(self) -> None:
        rng = random.Random(62_900)
        done: dict[str, int] = {}
        for folder in range(FOLDERS):
            ours, theirs = self.folder / f"ocaml-{folder}", self.folder / f"python-{folder}"
            requests, expected = Work(rng).done_by_python(theirs)
            for request, wanted, said in zip(requests, expected, records.ask(ours, requests), strict=True):
                with self.subTest(folder=folder, request=request, python=wanted.get("refused"),
                                  ocaml=said.get("refused")):
                    self.assertEqual(comparable(said), comparable(wanted))
                count(done, request, wanted)
            self.assertEqual(records.rows(ours / "radio.sqlite3"), records.rows(theirs / "radio.sqlite3"), folder)
        # The comparison means something only while the work is done and finds something.
        self.assertGreater(min(done.values()), 10, done)


def count(done: dict[str, int], request: Request, wanted: dict[str, object]) -> None:
    """How often each request had each of its answers."""
    kind, said = str(request[0]), wanted.get("ok")
    match said:
        case bool() | str():
            kind = f"{kind}: {said}"
        case {"wakes": bool() as wakes}:
            kind = f"{kind}: {wakes}"
        case list() | dict():
            kind = f"{kind}: {'some' if said else 'none'}"
        case _:
            pass
    if "ok" in wanted and kind not in ("signal", "watched: none", "last delivered"):
        done[kind] = done.get(kind, 0) + 1
    if kind.startswith("watched") and isinstance(said, dict):
        for watch in said.values():
            done[f"watch: {watch}"] = done.get(f"watch: {watch}", 0) + 1


class Work:
    """What a sender and a clock ask of the outbox. What Python has says what can be asked next."""

    def __init__(self, rng: random.Random) -> None:
        self.rng = rng
        self.clock = DAWN
        self.instants = 0
        self.known: list[str] = []
        self.returns: Payload = {}

    def done_by_python(self, folder: Path) -> tuple[list[Request], list[dict[str, object]]]:
        station = Station(folder)
        requests: list[Request] = []
        answers: list[dict[str, object]] = []
        try:
            for request in self.questions_on_the_air():
                requests.append(request)
                answers.append(station.answer(request))
            for _ in range(STEPS):
                self.clock += self.rng.choice((0.25, 0.25, 1.0, 3.0, 20.0, 150.0, -2.0))
                for request in self.step(station):
                    requests.append(request)
                    answers.append(station.answer(request))
                self.known = [row[0] for row in station.store.db.execute("SELECT id FROM signals ORDER BY rowid")]
        finally:
            station.store.close()
        return requests, answers

    def now(self) -> float:
        self.instants += 1
        return self.clock + self.instants * APART

    def questions_on_the_air(self) -> list[Request]:
        """Half of the questions wait in the queue, and the others were heard."""
        requests: list[Request] = []
        for number in range(ASKS):
            status = "'queued', NULL" if number % 2 else f"'finished', {DAWN}"
            requests.append(["run", "INSERT INTO segments(id, channel, kind, status, started_at, duration, created_at) "
                                    f"VALUES('piece-{number}', '{CHANNEL}', 'voice', {status}, 30.0, {DAWN})"])
            requests.append(["run", "INSERT INTO panel_asks(id, thread_id, host, guest, prompt, ask_segment_id, "
                                    f"created_at, updated_at) VALUES('a{number}', 't', 'ann', "
                                    f"'{GUESTS[number % 2]}', 'what?', 'piece-{number}', {DAWN}, {DAWN})"])
        return requests

    def outputs(self) -> list[object]:
        """What is installed now: seldom everything."""
        every = ["cue", *(binding_id("mic", host) for host in HOSTS),
                 *(binding_id(prefix, guest) for prefix in ("panel", "return") for guest in GUESTS)]
        few = self.rng.random()
        return [output for output in every if self.rng.random() > few * 0.8]

    def wiring(self) -> Payload:
        """A return line for some, which can go or come between two requests."""
        if self.rng.random() < 0.2:
            lines = [(prefix, name) for prefix, group in (("mic", HOSTS), ("panel", GUESTS)) for name in group]
            self.returns = {binding_id(prefix, name): binding_id("return", name)
                            for prefix, name in lines if self.rng.random() < 0.6}
        return dict(self.returns)

    # -- Requests for signals. --

    def called(self) -> Request:
        rng, host = self.rng, self.rng.choice(HOSTS)
        kind = rng.choice((SignalKind.BREAK_DUE, SignalKind.BREAK_DUE, SignalKind.BREAK_REMINDER))
        payload: Payload = {"channel": CHANNEL, "host": host, "reason": rng.choice(REASONS), "note": "밤 \"인사\""}
        if rng.random() < 0.4:
            payload["voice_segment_id"] = rng.choice(("piece-1", None))
        if rng.random() < 0.3:
            payload["prepare_story"] = rng.random() < 0.8
        binding = "cue" if rng.random() < 0.3 else binding_id("mic", host)
        return ["post", binding, kind.value, payload, f"break:{rng.randrange(KEYS)}",
                rng.choice((None, f"break:{CHANNEL}:{host}", f"break:{CHANNEL}:{host}")), rng.random() < 0.2,
                self.wiring(), self.now()]

    def invited(self) -> list[Request]:
        rng, number = self.rng, self.rng.randrange(ASKS)
        guest = GUESTS[number % 2]
        payload: Payload = {"channel": CHANNEL, "ask_id": f"a{number}", "guest": guest, "host": "ann"}
        if rng.random() < 0.75:
            payload["prepare"] = True
        panel = binding_id("panel", guest)
        post: Request = ["post", "cue" if rng.random() < 0.1 else panel, SignalKind.PANEL_ASK.value, payload,
                         f"ask:a{number}", None, False, self.wiring(), self.now()]
        return [post, *self.opened(number)] if rng.random() < 0.3 else [post]

    def opened(self, number: int) -> list[Request]:
        return [["open", GUESTS[number % 2], f"ask:a{number}", self.outputs(), self.wiring(), self.now()]]

    def replied(self) -> Request:
        rng, number = self.rng, self.rng.randrange(ASKS)
        payload: Payload = {"channel": CHANNEL, "ask_id": f"a{number}", "guest": GUESTS[number % 2], "host": "ann"}
        if rng.random() < 0.6:
            payload["prepared"] = True
        return ["post", binding_id("mic", "ann"), SignalKind.PANEL_REPLY.value, payload, f"reply:a{number}:accept",
                None, False, self.wiring(), self.now()]

    def offered(self) -> list[Request]:
        """An offer to stand in, and its record."""
        rng, now = self.rng, self.now()
        primary, offer = rng.choice(HOSTS), f"offer-{self.instants}"
        payload: Payload = {"offer_id": offer, "channel": CHANNEL, "primary_host": primary, "relief_host": "cho"}
        return [["run", "INSERT INTO standby_offers(id, channel, slot_start, primary_host, relief_host, created_at, "
                        f"expires_at, updated_at) VALUES('{offer}', '{CHANNEL}', 1, '{primary}', 'cho', {now!r}, "
                        f"{now + 60.0!r}, {now!r})"],
                ["post", "mic-cho", SignalKind.STANDBY_OFFER.value, payload, f"standby:{offer}",
                 f"standby:{CHANNEL}:cho", False, self.wiring(), self.now()]]

    def briefed(self) -> Request:
        rng, reason = self.rng, self.rng.choice((*BRIEFS, *["calendar_review"] * 3))
        coalesce = f"{reason}:{CHANNEL}"
        payload: Payload = {"channel": CHANNEL, "source": "editorial", "reason": reason, "edition": "2027-01-15"}
        return ["post", binding_id("mic", rng.choice(HOSTS)), SignalKind.NEWSROOM_BRIEF.value, payload,
                f"brief:{rng.randrange(KEYS)}", coalesce, rng.random() < 0.6, self.wiring(), self.now()]

    def other(self) -> Request:
        rng, kind = self.rng, self.rng.choice(OTHERS)
        return ["post", binding_id("mic", rng.choice(HOSTS)), kind.value, {"channel": CHANNEL, "n": rng.randrange(9)},
                f"other:{rng.randrange(KEYS)}", rng.choice((None, f"other:{kind.value}")), rng.random() < 0.3,
                self.wiring(), self.now()]

    def shift(self) -> Request:
        start, host = int(DAWN) + 3600 * self.rng.randrange(2), self.rng.choice(HOSTS)
        payload: Payload = {"channel": CHANNEL, "slot_start": start, "slot_end": start + 3600, "host": host}
        return ["prepare shift", CHANNEL, start, start + 3600, host, payload, self.wiring(), self.now()]

    def unfilled(self, station: Station) -> Request:
        """Nobody stands in. That goes where the reminder went, if it went."""
        sent = station.store.db.execute(
            "SELECT id, binding FROM signals WHERE kind = ? AND delivered_at IS NOT NULL ORDER BY rowid",
            (SignalKind.BREAK_REMINDER,)).fetchall()
        reminder, binding = self.rng.choice(sent) if sent else (self.any_signal(), "mic-ann")
        payload: Payload = {"channel": CHANNEL, "host": "ann", "reason": "pre_break_reminder", "standby_unfilled": True,
                            "reminder_id": reminder}
        return ["post", binding, SignalKind.BREAK_REMINDER.value, payload, f"unfilled:{self.instants}", None, False,
                self.wiring(), self.now()]

    def in_voice(self) -> Request:
        rng, host = self.rng, self.rng.choice(HOSTS)
        payload: Payload = {"channel": CHANNEL, "host": host, "reason": "prepare_script", "voice_segment_id": "piece-1"}
        return ["call in voice", rng.choice(("cue", binding_id("mic", host))), CHANNEL, host, payload,
                f"voice:{rng.randrange(KEYS)}", self.wiring(), self.now()]

    # -- What becomes of them. --

    def sent(self, station: Station) -> list[Request]:
        """A sender takes some of what is due, and each attempt has an end."""
        rng, now = self.rng, self.now()
        busy = [str(output) for output in self.outputs() if rng.random() < 0.2]
        early = rng.random() < 0.6
        due = station.store.due_signals(now, 20, busy=frozenset(busy), prepare_panel=early)
        requests: list[Request] = [["due", list(busy), early, rng.choice((20, 20, 2)), now]]
        for row in due[:rng.randint(1, 3)]:
            requests += self.attempt(row)
        return requests

    def attempt(self, row: dict) -> list[Request]:
        rng, name = self.rng, str(row["id"])
        if rng.random() < 0.15:
            return [["hold", name, rng.random() < 0.3, self.outputs(), self.wiring(), self.now()]]
        payload = json.loads(row["payload_json"])
        if rng.random() < 0.5:
            payload.pop("prepare_story", None)
        claim: Request = ["claim", name, bool(row["reserved"]), row["attempts"], payload]
        # The same row can be read by a sender that is late.
        requests = [claim, claim] if rng.random() < 0.15 else [claim]
        if rng.random() < 0.25:
            requests.append(self.meanwhile(name))
        never_left = row["attempts"] if row["reserved"] and rng.random() < 0.5 else None
        return [*requests, self.end(name, never_left)]

    def meanwhile(self, name: str) -> Request:
        """What can happen while an attempt is on its way."""
        rng = self.rng
        return rng.choice((["speaks", CHANNEL, rng.choice(HOSTS), self.now()], self.called(), self.shift(),
                           self.briefed(),
                           ["refused", name, rng.choice(("superseded", "primary_returned")), self.now()],
                           ["hold", name, True, self.outputs(), self.wiring(), self.now()],
                           *self.opened(rng.randrange(ASKS))))

    def end(self, name: str, never_left: int | None) -> Request:
        rng = self.rng
        ends: tuple[Request, ...] = (
            ["delivered", name, f"receipt-{self.instants}", self.now()],
            ["lost", name, rng.random() < 0.3, never_left, self.now()],
            ["refused", name, rng.choice(("rejected_or_unconfigured", "superseded")), self.now()])
        return rng.choices(ends, (5, 9, 1))[0]

    def worn_out(self) -> list[Request]:
        """MASC does not answer for a long time."""
        name = self.any_signal()
        return [["lost", name, False, None, self.now()] for _ in range(self.rng.choice((4, 21)))]

    def any_signal(self) -> str:
        return self.rng.choice(self.known[-12:]) if self.known and self.rng.random() < 0.95 else "no such signal"

    # -- What seldom happens by itself. --

    def one(self, binding: str, kind: SignalKind, payload: Payload, coalesce: str | None = None,
            ) -> tuple[Request, str]:
        """A signal that nobody asked for before, and its id."""
        key = f"one:{self.instants}"
        return (["post", binding, kind.value, payload, key, coalesce, True, self.wiring(), self.now()],
                RadioStore._signal_id(binding, kind, key))

    def lost(self, name: str, times: int, never_left: int | None = None) -> list[Request]:
        return [["lost", name, False, never_left, self.now()] for _ in range(times)]

    def invitation(self, *, early: bool) -> tuple[Request, str, Payload]:
        number = self.rng.randrange(ASKS)
        guest = GUESTS[number % 2]
        payload: Payload = {"channel": CHANNEL, "ask_id": f"a{number}", "guest": guest, "host": "ann"}
        if early:
            payload["prepare"] = True
        return *self.one(binding_id("panel", guest), SignalKind.PANEL_ASK, payload), payload

    def without_a_line(self) -> list[Request]:
        """The guest's output goes before the invitation to a question on the air left."""
        post, name, _ = self.invitation(early=False)
        return [post, ["outputs changed", ["cue"], self.now()], ["hold", name, False, ["cue"], {}, self.now()]]

    def worn_before_its_question(self) -> list[Request]:
        """All attempts can be used up while a long song plays."""
        post, name, payload = self.invitation(early=True)
        times = self.rng.choice((2, 21, 21))
        return [post, *self.lost(name, times), ["watched", [name]],
                ["open", payload["guest"], post[4], self.outputs(), self.wiring(), self.now()],
                *self.lost(name, self.rng.choice((1, 21))), ["watched", [name]], ["signal", name]]

    def displaced(self) -> list[Request]:
        """Another takes its place while an attempt is on its way."""
        host = binding_id("mic", self.rng.choice(HOSTS))
        kind, reason = self.rng.choice(((SignalKind.SHIFT_PREPARE, None), *(
            (SignalKind.NEWSROOM_BRIEF, reason) for reason in BRIEFS)))
        payload: Payload = {"channel": CHANNEL, "host": "ann", "reason": reason}
        post, name = self.one(host, kind, payload, "one place")
        other, _ = self.one(host, kind, payload, "one place")
        ends = [self.end(name, None) for _ in range(2)]
        return [post, ["claim", name, False, 0, payload], other, ["watched", [name]], *ends, ["signal", name],
                [*post[:-1], self.now()], ["signal", name]]

    def two_senders(self) -> list[Request]:
        """One reads a signal, and claims it after another tried in vain."""
        if self.rng.random() < 0.5:
            post, name, payload = self.invitation(early=self.rng.random() < 0.5)
        else:
            payload = {"channel": CHANNEL, "host": "ann", "reason": "idle", "prepare_story": True}
            post, name = self.one("mic-ann", SignalKind.BREAK_DUE, payload)
        first, second = (["claim", name, True, attempts, payload] for attempts in (0, 1))
        return [post, first, *self.lost(name, 1, self.rng.choice((0, 0, None))), first, second, second]

    def spoke_and_stopped(self) -> list[Request]:
        """A call ends when its presenter speaks, and is made again."""
        host = self.rng.choice(HOSTS)
        payload: Payload = {"channel": CHANNEL, "host": host, "reason": self.rng.choice(REASONS)}
        if self.rng.random() < 0.6:
            payload["voice_segment_id"] = "piece-1"
        kind = self.rng.choice((SignalKind.BREAK_DUE, SignalKind.BREAK_REMINDER))
        post, name = self.one(binding_id("mic", host), kind, payload)
        return [post, *self.lost(name, 5), ["speaks", CHANNEL, host, self.now()], self.end(name, None),
                ["signal", name], [*post[:-1], self.now()], ["signal", name]]

    def not_playing(self) -> list[Request]:
        """Some signals wait for the station to play."""
        requests = [self.other(), self.other(), self.other(), self.briefed(), self.called()]
        due: Request = ["due", [], True, 50, self.now()]
        return [*requests, ["run", f"UPDATE meta SET value = '{self.rng.choice(('rehearsal', 'off'))}' "
                                   "WHERE key = 'mode'"], due, ["masc is back", self.now()],
                ["run", "UPDATE meta SET value = 'live' WHERE key = 'mode'"], due]

    def after_masc(self) -> list[Request]:
        """Only what failed before goes at once when MASC is back."""
        post, name = self.one("mic-ann", self.rng.choice((*OTHERS, SignalKind.BREAK_DUE, SignalKind.PANEL_REPLY)),
                              {"channel": CHANNEL, "host": "ann", "ask_id": "a0"})
        tried = self.lost(name, self.rng.randrange(3))
        return [post, *tried, ["put off", name, self.clock + 90.0], ["masc is back", self.now()], ["signal", name]]

    def reviewed(self) -> list[Request]:
        """The calendar of the week, and which of them came last."""
        host, coalesce = binding_id("mic", self.rng.choice(HOSTS)), f"calendar_review:{CHANNEL}"
        payload: Payload = {"channel": CHANNEL, "edition": f"week-{self.instants}"}
        posts = [self.one(host, SignalKind.NEWSROOM_BRIEF, payload, coalesce) for _ in range(2)]
        done = [["delivered", name, f"receipt-{name[:8]}", self.now()] for _, name in posts]
        return [posts[0][0], done[0], posts[1][0], *self.rng.choice(([], [done[1]])),
                ["last delivered", host, coalesce]]

    def cued(self) -> Request:
        number = self.rng.randrange(ASKS)
        panel, mic = binding_id("panel", GUESTS[number % 2]), binding_id("mic", "ann")
        name = self.rng.choice((RadioStore._signal_id(panel, SignalKind.PANEL_ASK, f"ask:a{number}"),
                                RadioStore._signal_id(mic, SignalKind.PANEL_REPLY, f"reply:a{number}:accept")))
        return ["cued", name, self.outputs(), self.now() + self.rng.choice((-5.0, 5.0, 300.0))]

    def set(self) -> Request:
        """Somebody answers a question, it is heard, or the station stops playing."""
        rng, number = self.rng, self.rng.randrange(ASKS)
        state, mode = rng.choice(("open", "answered", "declined", "expired")), rng.choice(("rehearsal", "off"))
        return ["run", rng.choice((
            f"UPDATE panel_asks SET state = '{state}' WHERE id = 'a{number}'",
            f"UPDATE segments SET status = 'finished', started_at = {self.clock!r} WHERE id = 'piece-{number}'",
            f"UPDATE meta SET value = '{mode}' WHERE key = 'mode'",
            "UPDATE meta SET value = 'live' WHERE key = 'mode'", "UPDATE meta SET value = 'live' WHERE key = 'mode'"))]

    def step(self, station: Station) -> list[Request]:
        rng = self.rng
        kinds: tuple[tuple[int, Callable[[], list[Request]]], ...] = (
            (14, lambda: [self.called()]),
            (9, self.invited),
            (6, lambda: self.opened(rng.randrange(ASKS))),
            (5, lambda: [self.replied()]),
            (4, self.offered),
            (8, lambda: [self.briefed()]),
            (6, lambda: [self.other()]),
            (5, lambda: [self.shift()]),
            (3, lambda: [self.unfilled(station)]),
            (7, lambda: [self.in_voice()]),
            (30, lambda: self.sent(station)),
            (4, self.worn_out),
            (3, lambda: [self.end(self.any_signal(), None)]),
            (3, lambda: [["put off", self.any_signal(), self.now() + 15.0]]),
            (5, lambda: [["outputs changed", self.outputs(), self.now()]]),
            (3, lambda: [["masc is back", self.now()]]),
            (4, lambda: [["speaks", CHANNEL, rng.choice(HOSTS), self.now()]]),
            (2, lambda: [["withdraw", rng.choice((SignalKind.PANEL_ASK, SignalKind.PANEL_REPLY)).value,
                          f"a{rng.randrange(ASKS)}"]]),
            (8, lambda: [self.set()]),
            (3, lambda: [["signal", self.any_signal()]]),
            (3, lambda: [["how many wait"]]),
            (6, lambda: [["urgent", binding_id("return", rng.choice((*HOSTS, *GUESTS))), self.now()]]),
            (4, lambda: [["last delivered", binding_id("mic", rng.choice(HOSTS)),
                           f"calendar_review:{CHANNEL}"]]),
            (8, lambda: [self.cued()]),
            (6, lambda: [["needed", binding_id("mic", rng.choice(HOSTS)), SignalKind.NEWSROOM_BRIEF.value,
                          f"brief:{rng.randrange(KEYS)}"]]),
            (6, lambda: [["watched", [*self.known[-15:], "no such signal"]]]),
            *((3, scene) for scene in (
                self.without_a_line, self.worn_before_its_question, self.displaced, self.two_senders,
                self.spoke_and_stopped, self.not_playing, self.after_masc, self.reviewed)),
        )
        return rng.choices([requests for _, requests in kinds], [weight for weight, _ in kinds])[0]()


if __name__ == "__main__":
    unittest.main()
