"""The OCaml station answers the tool radio_shifts as the Python station does.

Both live through a few days of the same station, as in
test_radio_presenters_in_ocaml. Here presenters and the operator use the tool:
they read a day, book, invite, accept, decline and let go. Python asks
_handle_shifts of worker.py. Each refusal must have the same code, and at the
end the shifts and the invitations sent must be the same.
"""

from __future__ import annotations

from collections.abc import Callable
from contextlib import closing
import copy
from datetime import datetime, timedelta
from functools import partial
import json
from pathlib import Path
import random
import shutil
import sqlite3
import sys
import tempfile
from types import SimpleNamespace
import unittest

sys.path.insert(0, str(Path(__file__).resolve().parent))
sys.path.insert(0, str(Path(__file__).resolve().parents[1]))
sys.path.insert(0, str(Path(__file__).resolve().parents[1] / "radio"))

from inputs import Refusal  # noqa: E402
from models import binding_id  # noqa: E402
import test_radio_presenters_in_ocaml as presenters  # noqa: E402
import test_radio_store_in_ocaml as records  # noqa: E402
from worker import RadioWorker  # noqa: E402

type Fields = dict[str, object]

FOLDERS = 10
STEPS = 60
NOTES = ("늦지 않게 갈게요", "please cover", None, None, None)
# What Python tells of a request that nobody could mean has no code of its own.
MALFORMED = {"refused", "invalid_input"}
TOMORROW = "2027-01-16"
NINE = int(presenters.MORNING_AT) - 600 + 24 * 3600


def booking(channel: str, **more: object) -> Fields:
    """The programme from nine o'clock tomorrow."""
    return {"action": "book", "channel": channel, "slot_index": 0, "date": TOMORROW, **more}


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
# Python takes these two for what they are not.
OWN_MISTAKES: tuple[Fields, ...] = (
    {"action": "list", "date": "2027-1-5"}, {"action": "list", "chanel": "main"},
    {"action": "list", "limit": 10}, {**booking("main"), "offset": 1})


class Days(presenters.Days):
    """The operator and the presenters also use the tool."""

    def tool(self, by: str | None, asked: Fields, shift: tuple[str, int] | None = None, *,
             before_lock: float | None = None) -> object:
        """[shift] is the place of the shift that is meant. Its id is another one on each side."""
        mine, theirs = ({**asked, **({"shift_id": self.id_at(side, shift)} if shift else {})}
                        for side in ("ocaml", "python"))
        outputs = {who: binding_id("mic", who) for who in presenters.EVERYBODY}
        clock = self.now if before_lock is None else [
            "at lock", str(self.file.parent / "ocaml" / "radio.sqlite3"), before_lock, self.now]
        said = self.ocaml.ask(["shift desk", str(self.file), by, outputs, clock, mine])["ok"]
        self.test.assertEqual(self.plain(said), self.plain(self.python_says(by, theirs)), (by, asked, shift))
        return self.plain(said)

    def id_at(self, side: str, place: tuple[str, int]) -> str:
        db = sqlite3.connect(self.file.parent / side / "radio.sqlite3")
        try:
            [(found,)] = db.execute("SELECT id FROM shifts WHERE channel=? AND slot_start=?", place).fetchall()
            return found
        finally:
            db.close()

    def python_says(self, by: str | None, asked: Fields) -> list[object]:
        python = self.python
        python.now = self.now
        worker = SimpleNamespace(air=python.air, config=python.config, store=python.store)
        try:
            return ["ok", RadioWorker._handle_shifts(worker, by, asked, lambda: None)]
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
                self.assertEqual(days.rows("ocaml"), days.rows("python"))
                wanted = days.invitations("python")
                self.assertEqual(days.invitations("ocaml"), wanted)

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
                self.assertEqual(days.rows("ocaml"), days.rows("python"))
                self.assertEqual(days.invitations("ocaml"), days.invitations("python"))

    def test_the_invitation_expires_while_waiting_for_the_write_lock(self) -> None:
        with tempfile.TemporaryDirectory() as folder:
            days = self.a_morning(folder)
            try:
                invitation = days.tool("ann", booking("main", host="sub-a"))
                self.assertEqual(invitation["status"], "invited")
                days.now = float(invitation["slot_end"])
                self.assertEqual(days.tool("sub-a", {"action": "accept"}, ("main", NINE),
                                           before_lock=days.now - 1), "past_slot")
                self.assertEqual(days.rows("ocaml"), days.rows("python"))
                self.assertEqual(days.invitations("ocaml"), days.invitations("python"))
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
                self.assertEqual(days.rows("ocaml"), days.rows("python"))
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
                self.assertEqual(days.rows("ocaml"), days.rows("python"))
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
                self.assertEqual(days.rows("ocaml"), days.rows("python"))
                self.assertEqual(len(days.invitations("ocaml")), 1)
                self.assertEqual(days.invitations("ocaml"), days.invitations("python"))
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
                    said = days.ocaml.ask(["shift desk", str(days.file), "ann", {}, days.now, asked])
                    self.assertEqual(days.plain(said["ok"]), "malformed", asked)
            finally:
                days.close()


if __name__ == "__main__":
    unittest.main()
