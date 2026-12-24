"""The OCaml station keeps its shifts and standby offers as the Python station does.

As in test_radio_store_in_ocaml.py, radio-store-driver and store.py do the same
random work in a folder each, and must answer alike and leave the same rows. The
ids are random, so both sides number them in the order of their rows.
"""

from __future__ import annotations

from collections.abc import Iterable
import json
from pathlib import Path
import random
import re
import shutil
import sqlite3
import sys
import tempfile
import unittest

sys.path.insert(0, str(Path(__file__).resolve().parent))
sys.path.insert(0, str(Path(__file__).resolve().parents[1]))
sys.path.insert(0, str(Path(__file__).resolve().parents[1] / "radio"))

import test_radio_store_in_ocaml as records  # noqa: E402
from models import ShiftStatus, StandbyState  # noqa: E402
from store import RadioStore  # noqa: E402

FOLDERS = 24
STEPS = 150
# A day of 2027. The laws count instants in parts that are exact from 2004 on.
DAWN = 1_800_000_000
HOUR = 3600
HOURS = 5
CHANNELS = ("jazz", "main", "news")
HOSTS = ("ann", "ben", "cho")
TITLES = ("Morning", "밤의 책방", "")
NOTES = ("", "", "I am on my way", "감기")
KEYS = ("morning", "evening")
RANDOM_ID = re.compile(r"[0-9a-f]{64}")
ENDS: dict[str, StandbyState] = {"covered": StandbyState.ACCEPTED, "passed": StandbyState.DECLINED,
                                 "timed out": StandbyState.EXPIRED, "called off": StandbyState.CANCELLED}
COMES = {False: "comes", True: "nobody comes", None: "unanswered"}

type Request = records.Request


def shift(row: dict | sqlite3.Row) -> dict[str, object]:
    booking = row["programme_booking_id"]
    return {"channel": row["channel"], "start": row["slot_start"], "end": row["slot_end"], "title": row["show_title"],
            "host": row["host"], "status": row["status"], "note": row["note"], "roster": bool(row["roster_managed"]),
            "booking": "none" if booking is None else "own" if booking == row["id"] else "another",
            "delivered": row["breaks_delivered"], "missed": row["missed_breaks"], "checkin": row["last_checkin_at"],
            "created": row["created_at"], "updated": row["updated_at"]}


def in_order(rows: Iterable[dict]) -> list[dict[str, object]]:
    return [shift(row) for row in sorted(rows, key=lambda row: (row["slot_start"], row["channel"]))]


def offer(row: dict) -> dict[str, object]:
    return {"channel": row["channel"], "start": row["slot_start"], "primary": row["primary_host"],
            "relief": row["relief_host"], "programme": row["programme_key"], "segment": row["accepted_segment_id"],
            "reason": row["decline_reason"], "created": row["created_at"], "expires": row["expires_at"],
            "updated": row["updated_at"]}


def at_place(store: RadioStore, channel: str, start: int) -> dict:
    found = store.get_shift(channel, start)
    if found is None:
        raise ValueError("nobody has that place")
    return found


def nth_offer(store: RadioStore, before: int) -> str:
    row = store.db.execute("SELECT id FROM standby_offers ORDER BY rowid LIMIT 1 OFFSET ?", (before,)).fetchone()
    return row[0] if row else "no such offer"


def given(value: object) -> str | None:
    return value if isinstance(value, str) else None


def instant(value: object) -> float | None:
    return value if isinstance(value, float) else None


def change(store: RadioStore, request: Request) -> object:
    match request:
        case ["run", str() as sql]:
            with store.transaction():
                return store.db.execute(sql).rowcount
        case ["book", str() as channel, int() as start, int() as end, str() as title, str() as host, str() as status,
              bool() as roster, bool() as continues, str() as note, float() as at]:
            return shift(store.upsert_shift(
                channel=channel, slot_start=start, slot_end=end, show_title=title, host=host,
                status=ShiftStatus(status), roster_managed=roster, continue_roster=continues, note=note, now=at))
        case ["move", str() as channel, int() as start, str() as status, by, note, float() as at]:
            return shift(store.transition_shift(at_place(store, channel, start)["id"], ShiftStatus(status),
                                                expected_host=given(by), note=given(note), now=at))
        case ["move no shift", float() as at]:
            return shift(store.transition_shift("no such shift", ShiftStatus.RELEASED, now=at))
        case ["complete", str() as channel, float() as now]:
            return store.complete_expired_shifts(channel, now)
        case ["observe", str() as channel, int() as start, str() as programme, float() as now]:
            return store.record_shift_programme(at_place(store, channel, start)["id"], programme, now)
        case ["leave the air", str() as channel, float() as now]:
            return store.record_channel_closure(channel, now)
        case ["offer", str() as channel, int() as start, str() as primary, str() as relief, programme,
              float() as expires, float() as at]:
            return offer(store.create_standby_offer(channel=channel, slot_start=start, primary_host=primary,
                                                    relief_host=relief, expires_at=expires,
                                                    programme_key=given(programme), now=at))
        case ["settle", int() as before, [str() as end, *rest], float() as at]:
            segment = str(rest[0]) if end == "covered" else None
            reason = "timeout" if end == "timed out" else str(rest[0]) if segment is None else None
            return store.resolve_standby_offer(nth_offer(store, before), ENDS[end], accepted_segment_id=segment,
                                               decline_reason=reason, now=at)
        case ["expire", channel, float() as now]:
            if isinstance(channel, str):
                return len(store.expire_stale_standby_offers(channel, now))
            return store.expire_all_stale_standby_offers(now)
        case ["call off", str() as channel, str() as reason, float() as at]:
            return store.cancel_open_standby_offers(channel, reason=reason, now=at)
        case _:
            return question(store, request)


def question(store: RadioStore, request: Request) -> object:
    match request:
        case ["shift", str() as channel, int() as start]:
            found = store.get_shift_by_id(at_place(store, channel, start)["id"])
            return found and shift(found)
        case ["coming", str() as channel, float() as now]:
            return in_order(store.list_shifts(channel=channel, since=now, limit=100))
        case ["outstanding", float() as now]:
            return in_order(store.outstanding_shifts(now))
        case ["on duty", str() as host, float() as now]:
            found = store.active_shift_for_host(host, now)
            return found and shift(found)
        case ["on air"]:
            return sorted(store.on_air_channels())
        case ["in the way", str() as host, str() as channel, int() as start, int() as end, list() as counted]:
            return store.find_shift_conflict(host, channel, start, end,
                                             current=lambda other: other["channel"] in counted) is not None
        case ["held by", str() as channel, int() as start, str() as host, float() as at, bool() as planned]:
            return bool(store.held_shift_at(at_place(store, channel, start), host, at, planned=planned))
        case ["released by", str() as channel, int() as start, str() as host]:
            return store.shift_released(at_place(store, channel, start), host)
        case ["programme", str() as channel, int() as start]:
            return store.shift_programme(at_place(store, channel, start)["id"])
        case ["offer number", int() as before]:
            found = store.get_standby_offer(nth_offer(store, before))
            return found and offer(found)
        case ["awaited", channel, relief, now]:
            return [offer(row) for row in store.open_standby_offers(channel=given(channel), relief_host=given(relief),
                                                                    active_at=instant(now), limit=50)]
        case ["asked since", str() as channel, float() as since]:
            return sorted(store.recent_standby_relief_hosts(channel, since))
        case ["relief", str() as channel, str() as primary, str() as programme, float() as since, str() as reminder,
              float() as boundary, list() as roster]:
            return COMES[store.standby_result_ready(channel, primary, programme, since=since, boundary=boundary,
                                                    reminder_id=reminder, roster={str(host) for host in roster})]
        case _:
            raise AssertionError(f"not a request: {request}")


def answer(store: RadioStore, request: Request) -> dict[str, object]:
    try:
        return {"ok": change(store, request)}
    except (ValueError, sqlite3.IntegrityError) as error:
        return {"refused": str(error)}


def comparable(said: dict[str, object]) -> dict[str, object]:
    return {"refused": True} if "refused" in said else said


def numbered(path: Path) -> dict[str, list[str]]:
    """The rows of every table, with a number for each random id.

    The order in which shifts of several places were completed means nothing, so
    the history of a place has its own count.
    """
    db = sqlite3.connect(path)
    try:
        history = db.execute("SELECT id, seq, channel, slot_start, slot_end, show_title, host, status, roster_managed, "
                             "breaks_delivered, missed_breaks, last_checkin_at, created_at, updated_at "
                             "FROM shift_history ORDER BY channel, slot_start, seq").fetchall()
        ids = [row[0] for row in history]
        ids += [row[0] for row in db.execute("SELECT id FROM shifts ORDER BY channel, slot_start")]
        ids += [row[0] for row in db.execute("SELECT id FROM standby_offers ORDER BY rowid")]
    finally:
        db.close()
    number = {name: f"id {at}" for at, name in enumerate(dict.fromkeys(ids))}

    def name(row: str) -> str:
        return RANDOM_ID.sub(lambda found: number.get(found[0], found[0]), row)

    tables = {table: sorted(map(name, rows)) for table, rows in records.rows(path).items()}
    tables["shift_history"] = [name(json.dumps([row[0], *row[2:]])) for row in history]
    return tables


@unittest.skipUnless(shutil.which(records.PROGRAM), f"{records.PROGRAM} is not built")
class ShiftsInOcaml(unittest.TestCase):
    def setUp(self) -> None:
        folder = tempfile.TemporaryDirectory()
        self.addCleanup(folder.cleanup)
        self.folder = Path(folder.name).resolve()

    def test_the_same_work_leaves_the_same_shifts(self) -> None:
        rng = random.Random(62_800)
        done: dict[str, int] = {}
        said_yes: dict[str, int] = {}
        for folder in range(FOLDERS):
            requests = Day(rng).requests()
            ours, theirs = self.folder / f"ocaml-{folder}", self.folder / f"python-{folder}"
            store = RadioStore(theirs)
            expected = [answer(store, request) for request in requests]
            store.close()
            for request, wanted, said in zip(requests, expected, records.ask(ours, requests), strict=True):
                with self.subTest(folder=folder, request=request, python=wanted.get("refused"),
                                  ocaml=said.get("refused")):
                    self.assertEqual(comparable(said), comparable(wanted))
                count(done, said_yes, request, wanted)
            self.assertEqual(numbered(ours / "radio.sqlite3"), numbered(theirs / "radio.sqlite3"), folder)
        # The comparison means something only while the work is done and finds something.
        self.assertGreater(min(done.values()), 10, done)
        self.assertGreater(min(said_yes.values()), 10, said_yes)


def count(done: dict[str, int], said_yes: dict[str, int], request: Request, wanted: dict[str, object]) -> None:
    kind = str(request[0])
    if kind != "move no shift":
        done[kind] = done.get(kind, 0) + ("ok" in wanted)
    if kind in ("held by", "released by", "in the way", "on duty", "programme", "awaited", "settle", "expire",
                "complete"):
        said_yes[kind] = said_yes.get(kind, 0) + bool(wanted.get("ok"))
    if kind == "relief" and isinstance(result := wanted.get("ok"), str):
        said_yes[result] = said_yes.get(result, 0) + 1


class Day:
    """What a few channels do in some hours, with the mistakes that callers can make."""

    def __init__(self, rng: random.Random) -> None:
        self.rng = rng
        self.now = float(DAWN)
        self.pieces = 0
        self.offers = 0
        self.reminders = 0

    def requests(self) -> list[Request]:
        requests = [self.planned(channel, DAWN + HOUR * hour) for channel in CHANNELS for hour in range(HOURS)
                    if self.rng.random() < 0.8]
        for _ in range(STEPS):
            # A clock can be set back.
            self.now += self.rng.choice((0.0, 0.25, 7.5, 30.0, 60.0, 200.0, 400.0, -30.0))
            requests.extend(self.step())
        return requests

    def planned(self, channel: str, start: int) -> Request:
        return ["book", channel, start, start + HOUR, self.rng.choice(TITLES), self.rng.choice(HOSTS),
                self.rng.choice(("committed", "committed", "invited")), self.rng.random() < 0.5, False, "", self.now]

    def place(self) -> tuple[str, int]:
        # Most requests are about the programme that is on, or the one after it.
        near = int(self.now - DAWN) // HOUR + self.rng.choice((0, 0, 0, 0, 1, -1))
        return self.rng.choice(CHANNELS), DAWN + HOUR * max(0, min(near, HOURS))

    def earlier(self) -> float:
        return self.now - self.rng.choice((0.0, 0.0, 0.25, 60.0, 500.0, 2000.0))

    def book(self) -> Request:
        channel, start = self.place()
        length = self.rng.choice((HOUR, HOUR, HOUR, 2 * HOUR, HOUR // 2))
        roster = self.rng.random() < 0.3
        status = self.rng.choice(("committed", "committed", "on_air", "on_air", "invited", "released"))
        request: Request = ["book", channel, start, start + length, self.rng.choice(TITLES), self.rng.choice(HOSTS),
                            status, roster, self.rng.random() < 0.2, self.rng.choice(NOTES), self.now]
        if self.rng.random() < 0.05:
            at, wrong = self.rng.choice(((1, "No Slug"), (3, start), (4, "a\nb"), (5, "a..b"), (9, "x" * 201)))
            request[at] = wrong
        return request

    def move(self) -> Request:
        channel, start = self.place()
        status = self.rng.choice(("on_air", "on_air", "on_air", "committed", "released", "superseded", "declined",
                                  "completed"))
        note = self.rng.choice((None, None, "programme_removed", "", "a\nb"))
        return ["move", channel, start, status, self.rng.choice((None, None, None, *HOSTS)), note, self.now]

    def on_the_air(self) -> list[Request]:
        """A presenter speaks, and may leave the programme to somebody else."""
        rng, (channel, start) = self.rng, self.place()
        title, host, key = rng.choice(TITLES), rng.choice(HOSTS), rng.choice(KEYS)
        requests: list[Request] = [
            ["book", channel, start, start + HOUR, title, host, "committed", False, False, "", self.now],
            ["move", channel, start, "on_air", None, None, self.now],
            ["observe", channel, start, key, self.now], *self.air(channel),
            ["programme", channel, start]]
        for _ in range(rng.randint(1, 3)):
            self.now += rng.choice((0.25, 60.0, 200.0))
            ended = rng.choice(("released", "released", "released", "superseded", "completed", "on_air"))
            requests.append(["move", channel, start, ended, None, rng.choice((None, "presenter_removed")), self.now])
            if rng.random() < 0.6:
                asked = rng.choice(("invited", "invited", "committed"))
                requests.append(["book", channel, start, start + HOUR, title, rng.choice(HOSTS), asked, False,
                                 rng.random() < 0.3, "", self.now])
                requests.append(["move", channel, start, rng.choice(("declined", "committed")), None, None, self.now])
            for one in HOSTS:
                requests.append(["released by", channel, start, one])
                requests.append(["held by", channel, start, one, self.earlier(), rng.random() < 0.5])
        return requests

    def air(self, channel: str) -> list[Request]:
        """A piece starts, as the playout ledger keeps it."""
        self.pieces += 1
        piece = f"piece-{self.pieces}"
        key = self.rng.choice(("NULL", *(f"'{key}'" for key in KEYS)))
        return [["run", f"UPDATE segments SET status = 'finished' WHERE channel = '{channel}' AND status = 'playing'"],
                ["run", "INSERT INTO segments(id, channel, kind, status, duration, created_at, started_at, "
                        f"programme_key, start_seq) VALUES('{piece}', '{channel}', 'voice', 'playing', 30.0, "
                        f"{self.now}, {self.now}, {key}, {self.pieces})"],
                ["run", f"INSERT INTO meta(key, value) VALUES('playout_tail:{channel}', json_array('{piece}')) "
                        "ON CONFLICT(key) DO UPDATE SET value = excluded.value"]]

    def offer(self) -> Request:
        self.offers += 1
        channel, start = self.place()
        primary, relief = self.rng.sample(HOSTS, 2)
        if self.rng.random() < 0.05:
            relief = "a..b"
            self.offers -= 1
        return ["offer", channel, start, primary, relief, self.rng.choice((None, *KEYS, *KEYS)),
                self.now + self.rng.choice((60.0, 300.0, 1000.0)), self.now]

    def settle(self) -> Request:
        piece = f"piece-{self.rng.randint(1, self.pieces + 1)}"
        ended = self.rng.choice((["covered", piece], ["passed", "busy"], ["passed", "busy"], ["timed out"],
                                 ["called off", "assignment_changed"]))
        return ["settle", max(0, self.offers - self.rng.randint(0, 4)), ended, self.now]

    def asked_for_help(self) -> list[Request]:
        """A presenter is reminded, the others are asked, and most of them pass."""
        self.reminders += 1
        channel, start = self.place()
        primary, *roster = self.rng.sample(HOSTS, 3)
        key, reminder, since = self.rng.choice(KEYS), f"reminder-{self.reminders}", self.now
        delivered = self.rng.choice(("NULL", *[f"{since + 1.0}"] * 6))
        requests: list[Request] = [
            ["run", "INSERT INTO signals(id, binding, kind, payload_json, created_at, next_attempt_at, delivered_at) "
                    f"VALUES('{reminder}', 'b', 'break_reminder', '{{}}', {since}, {since}, {delivered})"]]
        for relief in roster:
            requests.append(["offer", channel, start, primary, relief, key, since + 90.0, since])
            self.offers += 1
        for before in (self.offers - 2, self.offers - 1):
            self.now += self.rng.choice((0.5, 30.0, 100.0))
            ended = self.rng.choice((*[["passed", "busy"]] * 6, ["timed out"], ["covered", "piece-1"], None))
            if ended is not None:
                requests.append(["settle", before, ended, self.now])
        for _ in range(3):
            boundary = self.now + self.rng.choice((-20.0, 0.0, 0.0, 200.0))
            requests.append(["relief", channel, primary, key, since, reminder, boundary,
                             self.rng.choice((roster, roster, roster[:1], []))])
        return requests

    def step(self) -> list[Request]:
        rng = self.rng
        channel, start = self.place()
        host, earlier = rng.choice(HOSTS), self.earlier()
        soon = DAWN + HOUR * rng.randint(0, HOURS)
        kinds: tuple[tuple[int, list[Request]], ...] = (
            (14, [self.book()]),
            (9, [self.move()]),
            (1, [["move no shift", self.now]]),
            (4, [["complete", channel, self.now]]),
            (12, [["observe", channel, start, rng.choice(KEYS), self.now]]),
            (2, [["leave the air", channel, self.now]]),
            (10, [["held by", channel, start, host, earlier, rng.random() < 0.5]]),
            (8, [["released by", channel, start, host]]),
            (2, [["shift", channel, start]]),
            (2, [["coming", channel, earlier]]),
            (3, [["outstanding", earlier]]),
            (4, [["on duty", host, earlier]]),
            (2, [["on air"]]),
            (4, [["in the way", host, channel, soon, soon + HOUR,
                  rng.sample(CHANNELS, rng.randint(1, 3))]]),
            (3, [["programme", channel, start]]),
            (3, [["expire", rng.choice((None, channel)), self.now]]),
            (2, [["call off", channel, "stage_active", self.now]]),
            (2, [["offer number", rng.randint(0, self.offers + 1)]]),
            (4, [["awaited", rng.choice((None, channel)), rng.choice((None, host)),
                  rng.choice((None, self.now))]]),
            (3, [["asked since", channel, earlier]]),
        )
        drawn = rng.random()
        if drawn < 0.1:
            return self.air(channel)
        if drawn < 0.17:
            return self.on_the_air()
        if drawn < 0.2:
            return self.asked_for_help()
        if drawn < 0.25:
            return [self.offer()]
        if drawn < 0.3:
            return [self.settle()]
        return rng.choices([requests for _, requests in kinds], [weight for weight, _ in kinds])[0]


if __name__ == "__main__":
    unittest.main()
