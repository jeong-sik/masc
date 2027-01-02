"""Run the private radio_shifts host beside the Python playout clock.

The host shares the Python station's on-disk records, as it does on air.
A direct rota desk with a native clock and a separate Python handler see
the same schedule changes, requests and ticks. Compare the replies, the
shifts that actually aired and the invitations committed to the outbox.
"""

from __future__ import annotations

from collections.abc import Callable
from contextlib import ExitStack, closing
import copy
from datetime import datetime, timedelta
from functools import partial
import json
from pathlib import Path
import random
import shutil
import sqlite3
import subprocess
import sys
import tempfile
import threading
from types import SimpleNamespace
import unittest

sys.path.insert(0, str(Path(__file__).resolve().parent))
sys.path.insert(0, str(Path(__file__).resolve().parents[1]))
sys.path.insert(0, str(Path(__file__).resolve().parents[1] / "radio"))

from inputs import Refusal  # noqa: E402
from models import binding_id  # noqa: E402
from patchbay_signal import compatible  # noqa: E402
from shift_booking import handle_shifts  # noqa: E402
from test_radio_briefs_in_ocaml import Driver  # noqa: E402
import test_radio_presenters_in_ocaml as presenters  # noqa: E402
import test_radio_shifts_in_ocaml as shifts  # noqa: E402
import test_radio_store_in_ocaml as records  # noqa: E402

type Fields = dict[str, object]

FOLDERS = 10
STEPS = 60
NOTES = ("늦지 않게 갈게요", "please cover", None, None, None)
# What Python tells of a request that nobody could mean has no code of its own.
MALFORMED = {"refused", "invalid_input"}
TOMORROW = "2027-01-16"
NINE = int(presenters.MORNING_AT) - 600 + 24 * 3600
OUTPUTS = {who: binding_id("mic", who) for who in presenters.EVERYBODY}


class StationHost(Driver):
    """A single private connection for the life of this station."""

    def __init__(self, state: Path) -> None:
        self.process = subprocess.Popen([records.PROGRAM, "--station-host", str(state)],
                                        stdin=subprocess.PIPE, stdout=subprocess.PIPE, encoding="utf-8")
        self.watch = threading.Timer(records.ANSWER_SECONDS, self.process.kill)
        self.watch.start()

    def greeting(self) -> str:
        assert self.process.stdout
        return self.process.stdout.readline()


def booking(channel: str, **more: object) -> Fields:
    """The programme from nine o'clock tomorrow."""
    return {"action": "book", "channel": channel, "slot_index": 0, "date": TOMORROW, **more}


def joins_the_newsroom(document: Fields) -> None:
    """Still a participant, but no longer eligible to cover a shift."""
    document["participants"] = {"hosts": list(presenters.HOSTS), "newsroom": ["sub-a"]}


# What happens one after another, and what comes of the last request.
type Turn = tuple[str | None, str | Fields, str] | Callable[[Fields], None]
SCENES: tuple[tuple[tuple[Turn, ...], str], ...] = (
    ((("sub-a", booking("main", host="ann"), "main"),), "unauthorized_host"),
    ((("ann", booking("main", host="sub-a"), "main"), ("sub-a", "accept", "main")), "committed"),
    ((("ann", booking("main"), "main"), ("ann", "release", "main"), ("ann", booking("main"), "main")),
     "shift_occupied"),
    ((("ann", booking("main"), "main"), ("ann", "release", "main"), (None, booking("main", host="ann"), "main")),
     "committed"),
    ((("ann", booking("main", host="ben"), "main"), presenters.main_ends_at_eleven, ("ben", "accept", "main")),
     "invalid_slot"),
    ((("ann", booking("main", host="sub-a"), "main"), presenters.nobody_stands_by, ("sub-a", "accept", "main")),
     "unauthorized_participant"),
    ((("ann", booking("main", host="sub-a"), "main"), joins_the_newsroom, ("sub-a", "accept", "main")),
     "invalid_slot"),
    ((("ann", booking("main", host="sub-a"), "main"), ("ben", booking("late", host="sub-a"), "late"),
      ("sub-a", "accept", "main"), ("sub-a", "accept", "late")), "shift_conflict"),
    ((("ann", booking("main", host="sub-a"), "main"), ("ann", "accept", "main")), "forbidden"),
    ((("ann", booking("main", host="sub-a"), "main"), ("sub-a", "decline", "main"), (None, "accept", "main")),
     "committed"))

MISTAKES: tuple[Fields, ...] = (
    {"action": "book", "channel": "main"}, {"action": "accept"}, {"action": "list", "channel": "nowhere"},
    {"action": "list", "date": "2027-02-30"}, {"action": "book", "slot_index": 0, "host": "a..b"},
    {"action": "list", "host": 7}, {"action": "release", "shift_id": 7}, booking("main", note=" "), {"action": "sing"})
# The private host and the direct desk require strict inputs.
OWN_MISTAKES: tuple[Fields, ...] = (
    {"action": "list", "date": "2027-1-5"}, {"action": "list", "chanel": "main"},
    {"action": "list", "limit": 10}, {**booking("main"), "offset": 1})


class Days(presenters.Days):
    """The private host writes the same database the Python clock reads."""

    def __init__(self, test: unittest.TestCase, rng: random.Random, folder: Path, now: float,
                 document: Callable[[], Fields]) -> None:
        with ExitStack() as stack:
            super().__init__(test, rng, folder, now, document)
            stack.callback(super().close)
            self.host = stack.enter_context(closing(StationHost(folder / "python")))
            test.assertTrue(compatible(self.host.greeting()), "incompatible private station host")
            self.reference = stack.enter_context(closing(
                presenters.Python(folder / "reference", self.python.config.station, now)))
            self.resources = stack.pop_all()

    def close(self) -> None:
        self.resources.close()

    def put(self, after: Fields) -> None:
        super().put(after)
        self.reference.config.station = self.python.config.station

    def ask(self, request: records.Request) -> object:
        answer = super().ask(request)
        expected = self.reference.answer(request)
        self.test.assertEqual(self.comparable(request, answer), self.comparable(request, expected), request)
        return answer

    def shift_request(self, request: records.Request) -> None:
        """Apply the same out-of-band bookings and completed pieces everywhere."""
        direct = shifts.comparable(self.ocaml.ask(request))
        for station in (self.python, self.reference):
            self.test.assertEqual(shifts.comparable(shifts.answer(station.store, request)), direct, request)

    def invitation_ids(self) -> set[str]:
        return {row[0] for row in self.python.store.db.execute(
            "SELECT id FROM signals WHERE kind='radio_shift_invite'")}

    def on_wire(self, by: str | None, arguments: Fields, clock: float | records.Request) -> list[object]:
        payload: Fields = {"tool": "radio_shifts", "arguments": arguments}
        if by is not None:
            payload["caller"] = {"kind": "keeper", "name": by}
        frame = ["lane_operator" if by is None else "lane_call", False, payload,
                 {"station_outputs": list(OUTPUTS.values())}]
        before = self.invitation_ids()
        envelope = self.host.ask(["at", clock, str(self.file), 524288, frame])
        self.test.assertIs(envelope["settings_changed"], False)
        # Invitations do not restore a stopped signal. A new invitation must
        # already be visible to the playout connection when the host wakes it.
        self.test.assertIs(envelope["signals_ready"], bool(self.invitation_ids() - before), frame)
        match by, envelope["reply"]:
            case None, {"isError": False, "structuredContent": {"status": status, "result": dict() as result}}:
                self.test.assertIn(status, ("confirmed", "failed_before_effect"), frame)
                refused = status == "failed_before_effect"
            case str(), {"isError": bool() as refused, "structuredContent": dict() as result}:
                pass
            case _:
                raise AssertionError((frame, envelope))
        if refused:
            return ["refused", result["code"], result["message"]]
        if "shift" in result:
            shift = result["shift"]
            kept = self.python.store.get_shift(shift["channel"], shift["slot_start"])
            self.test.assertEqual(shift, kept, frame)
        return ["ok", result]

    def tool(self, by: str | None, asked: Fields, shift: tuple[str, int] | None = None, *,
             before_lock: float | None = None, compare_handler: bool = True) -> object:
        """Each station generated its own id for the shift in this place."""
        def arguments(side: str) -> Fields:
            return {**asked, "shift_id": self.id_at(side, shift)} if shift else asked

        def clock(side: str) -> float | records.Request:
            if before_lock is None:
                return self.now
            return ["at lock", str(self.file.parent / side / "radio.sqlite3"), before_lock, self.now]

        self.python.now = self.now
        reply = self.on_wire(by, arguments("python"), clock("python"))
        # Rota.answer and handle_shifts both expect an already admitted caller.
        # Neither may see a command that the host must reject at its door.
        if by is not None and not self.python.config.station.is_participant(by):
            self.test.assertEqual(reply[:2], ["refused", "unauthorized_participant"], (by, asked, shift))
            return "unauthorized_participant"
        direct = self.ocaml.ask(["shift desk", str(self.file), by, OUTPUTS, clock("ocaml"), arguments("ocaml")])["ok"]
        if reply[0] == "refused":
            self.test.assertEqual(reply[:2], direct[:2], (by, asked, shift))
        answer = self.plain(reply)
        self.test.assertEqual(answer, self.plain(direct), (by, asked, shift))
        if compare_handler:
            self.test.assertEqual(answer, self.plain(self.python_says(by, arguments("reference"))), (by, asked, shift))
        return answer

    def id_at(self, side: str, place: tuple[str, int]) -> str:
        db = sqlite3.connect(self.file.parent / side / "radio.sqlite3")
        try:
            [(found,)] = db.execute("SELECT id FROM shifts WHERE channel=? AND slot_start=?", place).fetchall()
            return found
        finally:
            db.close()

    def python_says(self, by: str | None, asked: Fields) -> list[object]:
        python = self.reference
        python.now = self.now
        try:
            return ["ok", handle_shifts(python.air, by, asked, lambda: None)]
        except Refusal as refusal:
            return ["refused", refusal.code, str(refusal)]
        except ValueError as refusal:
            return ["refused", "refused", str(refusal)]

    def plain(self, said: object) -> object:
        match said:
            case ["refused", str() as code, _]:
                return "malformed" if code in MALFORMED else code
            case ["ok", {"shift": dict() as shift}]:
                return self.without_ids(shift)
            case ["ok", {"my_active_shift": mine, "shifts": list() as shifts, **rest}]:
                return [rest, mine and self.without_ids(mine),
                        [{**shift, "shift_id": shift["shift_id"] is not None} for shift in shifts]]
            case _:
                raise AssertionError(f"not an answer: {said}")

    def without_ids(self, shift: Fields) -> Fields:
        own = None if shift["programme_booking_id"] is None else shift["programme_booking_id"] == shift["id"]
        return {**shift, "id": None, "programme_booking_id": own}

    # -- What they ask for. --

    def somebody(self, likely: str | None) -> str | None:
        """The operator, or a presenter."""
        roll = self.rng.random()
        return None if roll < 0.2 else likely if roll < 0.7 else self.rng.choice(presenters.EVERYBODY)

    def said_with(self, asked: Fields) -> Fields:
        note = self.rng.choice(NOTES)
        return asked if note is None else {**asked, "note": note}

    def date(self) -> str:
        today = datetime.fromtimestamp(self.now, self.python.config.station.tz())
        return (today + timedelta(days=self.rng.choice((-1, 0, 0, 0, 1, 1)))).strftime("%Y-%m-%d")

    def book(self) -> None:
        if self.rng.random() < 0.2:
            super().book()
            return
        st, rng = self.python.config.station, self.rng
        ch = rng.choice(st.channels)
        near = [show for show in ch.shows if show.start_hour - 4 <= self.hour() < show.end_hour]
        show = rng.choice(near or ch.shows or (SimpleNamespace(index=0, host=None),))
        asked: Fields = {"action": "book", "slot_index": show.index if rng.random() < 0.95 else 77}
        if rng.random() < 0.95:
            asked["channel"] = ch.id
        if rng.random() < 0.6:
            asked["host"] = rng.choice((*presenters.EVERYBODY, *((show.host,) * 3 if show.host else ())))
        if rng.random() < 0.3:
            asked["date"] = self.date()
        self.tool(self.somebody(show.host or rng.choice(presenters.HOSTS)), self.said_with(asked))

    def move(self) -> None:
        # Mostly one that still has something to say.
        order = "status IN ('invited', 'committed') DESC, updated_at DESC, channel"
        rows = self.python.store.db.execute(f"SELECT * FROM shifts ORDER BY {order} LIMIT 6").fetchall()
        if not rows:
            return
        shift = self.rng.choice(rows)
        likely = {"invited": ("accept", "accept", "decline"), "committed": ("release",)}.get(shift["status"], ())
        action = self.rng.choice((*likely, *likely, "accept", "decline", "release"))
        self.tool(self.somebody(shift["host"]), self.said_with({"action": action}),
                  (shift["channel"], shift["slot_start"]))

    def read(self) -> None:
        asked: Fields = {"action": "list"}
        if self.rng.random() < 0.4:
            asked["channel"] = self.rng.choice(self.python.config.station.channels).id
        if self.rng.random() < 0.4:
            asked["host"] = self.rng.choice(presenters.EVERYBODY)
        if self.rng.random() < 0.5:
            asked["date"] = self.date()
        self.tool(self.somebody(self.rng.choice(presenters.HOSTS)), asked)

    def hour(self) -> int:
        return datetime.fromtimestamp(self.now, self.python.config.station.tz()).hour

    def step(self) -> None:
        super().step()
        self.read()

    def invitations(self, side: str) -> list[object]:
        db = sqlite3.connect(self.file.parent / side / "radio.sqlite3")
        try:
            places = {row[0]: row[1:] for row in db.execute(
                "SELECT id, channel, slot_start, created_at FROM shift_history UNION "
                "SELECT id, channel, slot_start, created_at FROM shifts")}
            sent = db.execute("SELECT binding, payload_json, created_at, priority FROM signals "
                              "WHERE kind='radio_shift_invite' ORDER BY created_at, binding, rowid").fetchall()
            read = [(binding, json.loads(payload), *rest) for binding, payload, *rest in sent]
            return [(binding, {**says, "shift_id": places[says["shift_id"]]}, *rest) for binding, says, *rest in read]
        finally:
            db.close()

    def compare_records(self) -> None:
        shifts_kept = self.rows("ocaml")
        invited = self.invitations("ocaml")
        for side in ("python", "reference"):
            self.test.assertEqual(self.rows(side), shifts_kept, side)
            self.test.assertEqual(self.invitations(side), invited, side)


@unittest.skipUnless(shutil.which(records.PROGRAM), f"{records.PROGRAM} is not built")
class RotaInOcaml(unittest.TestCase):
    def test_the_tool_answers_the_same(self) -> None:
        for number in range(FOLDERS):
            rng = random.Random(66_000 + number)
            zone, start = rng.choice(presenters.STARTS)
            with tempfile.TemporaryDirectory() as folder, self.subTest(folder=number):
                days = Days(self, rng, Path(folder).resolve(), start.timestamp() + rng.randrange(24 * 3600),
                            partial(presenters.station, rng, zone))
                try:
                    for _ in range(STEPS):
                        days.step()
                finally:
                    days.close()
                days.compare_records()

    def a_morning(self, folder: str) -> Days:
        return Days(self, random.Random(67_000), Path(folder).resolve(), presenters.MORNING_AT,
                    partial(copy.deepcopy, presenters.MORNING))

    def test_an_answer_counts_for_the_station_as_it_is_then(self) -> None:
        for number, (turns, wanted) in enumerate(SCENES):
            with tempfile.TemporaryDirectory() as folder, self.subTest(scene=number):
                days, said = self.a_morning(folder), None
                try:
                    for turn in turns:
                        if callable(turn):
                            document = copy.deepcopy(days.document)
                            turn(document)
                            days.put(document)
                            continue
                        by, asked, channel = turn
                        said = (days.tool(by, {"action": asked}, (channel, NINE)) if isinstance(asked, str)
                                else days.tool(by, asked))
                finally:
                    days.close()
                self.assertEqual(said["status"] if isinstance(said, dict) else said, wanted)
                days.compare_records()

    def test_the_invitation_expires_while_waiting_for_the_write_lock(self) -> None:
        with tempfile.TemporaryDirectory() as folder:
            days = self.a_morning(folder)
            try:
                invitation = days.tool("ann", booking("main", host="sub-a"))
                self.assertEqual(invitation["status"], "invited")
                days.now = float(invitation["slot_end"])
                self.assertEqual(days.tool("sub-a", {"action": "accept"}, ("main", NINE),
                                           before_lock=days.now - 1), "past_slot")
                days.compare_records()
            finally:
                days.close()

    def test_repeating_an_invitation_does_not_wake_the_sender_again(self) -> None:
        with tempfile.TemporaryDirectory() as folder:
            days = self.a_morning(folder)
            try:
                asked = booking("main", host="sub-a")
                first = days.tool("ann", asked)
                self.assertEqual(first["status"], "invited")
                sent = days.invitation_ids()
                self.assertEqual(len(sent), 1)
                days.now += 1.
                self.assertEqual(days.tool("ann", asked), first)
                self.assertEqual(days.invitation_ids(), sent)
                days.compare_records()
            finally:
                days.close()

    def test_only_the_operator_releases_a_presenter_after_the_start(self) -> None:
        with tempfile.TemporaryDirectory() as folder:
            days = self.a_morning(folder)
            try:
                booked = days.tool("ann", booking("main"))
                days.now = float(booked["slot_start"])
                self.assertEqual(days.tool("ann", {"action": "release"}, ("main", NINE),
                                           before_lock=days.now - 1), "commitment_active")
                self.assertEqual(days.tool(None, {"action": "release"}, ("main", NINE))["status"], "released")
                days.compare_records()
            finally:
                days.close()

    def test_acceptance_at_the_start_puts_the_cover_on_air(self) -> None:
        with tempfile.TemporaryDirectory() as folder:
            days = self.a_morning(folder)
            try:
                invitation = days.tool("ann", booking("main", host="sub-a"))
                days.now = float(invitation["slot_start"])
                answer = days.tool("sub-a", {"action": "accept"}, ("main", NINE), before_lock=days.now - 1)
                self.assertEqual((answer["status"], answer["updated_at"]), ("on_air", days.now))
                self.assertEqual(days.tool("sub-a", {"action": "release"}, ("main", NINE)), "commitment_active")
                days.compare_records()
            finally:
                days.close()

    def test_an_invitation_cannot_be_saved_without_its_signal(self) -> None:
        with tempfile.TemporaryDirectory() as folder:
            days = self.a_morning(folder)
            try:
                asked = booking("main", host="sub-a")
                days.tool("ann", {"action": "list", "channel": "main", "date": TOMORROW})
                with closing(sqlite3.connect(Path(folder) / "ocaml" / "radio.sqlite3")) as db:
                    db.execute("CREATE TRIGGER refuse_invitation BEFORE INSERT ON signals "
                               "WHEN NEW.kind = 'radio_shift_invite' BEGIN SELECT RAISE(ABORT, 'offline'); END")
                    reply = days.ocaml.ask(["shift desk", str(days.file), "ann", {}, days.now, asked])
                    self.assertIn("refused", reply)
                    self.assertEqual(db.execute("SELECT COUNT(*) FROM shifts").fetchone()[0], 0)
                    self.assertEqual(days.invitations("ocaml"), [])
                    db.execute("DROP TRIGGER refuse_invitation")
                self.assertEqual(days.tool("ann", asked)["status"], "invited")
                self.assertEqual(len(days.invitations("ocaml")), 1)
                days.compare_records()
            finally:
                days.close()

    def test_what_nobody_could_mean_is_refused(self) -> None:
        with tempfile.TemporaryDirectory() as folder:
            days = self.a_morning(folder)
            try:
                for asked in MISTAKES:
                    self.assertEqual(days.tool("ann", asked), "malformed", asked)
                self.assertEqual(days.tool("ann", {"action": "release", "shift_id": "f" * 64}), "not_found")
                for asked in OWN_MISTAKES:
                    self.assertEqual(days.tool("ann", asked, compare_handler=False), "malformed", asked)
                days.compare_records()
            finally:
                days.close()


if __name__ == "__main__":
    unittest.main()
