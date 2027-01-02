"""The OCaml station keeps what its listeners ask for as the Python station does.

As in test_radio_store_in_ocaml.py, radio-store-driver and store.py do the same
random work in a folder each, and must answer alike and leave the same rows. The
queue and the playout are not in OCaml yet, so SQL plays them on both sides.
"""

from __future__ import annotations

from collections.abc import Callable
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

import test_radio_panel_in_ocaml as panel  # noqa: E402
import test_radio_signals_in_ocaml as signals  # noqa: E402
import test_radio_store_in_ocaml as records  # noqa: E402
from models import ReactionKind, RequestStatus, SegmentKind, SegmentStatus  # noqa: E402
from radio_fixture import seed_request  # noqa: E402

FOLDERS = 16
STEPS = 200
DAWN = 1_800_000_000.0
APART = 2.0 ** -20
CHANNELS = ("main", "main", "pop")
SONGS = ("local:one", "local:two")
MOST = 200

type Request = records.Request
sql = panel.sql


def request_row(row: dict) -> dict[str, object]:
    return {"id": row["id"], "channel": row["channel"], "song": row["track_id"], "state": row["status"],
            "reply": row["reply_segment_id"], "listener": row["listener_name"], "query": row["query_text"],
            "note": row["note"], "by": row["handled_by"], "created": row["created_at"], "updated": row["updated_at"]}


class Station(signals.Station):
    """The Python store, asked as the worker and the playout ask it."""

    def piece(self, name: str) -> dict:
        piece = self.store.get_segment(name)
        if piece is None:
            raise ValueError("no such piece")
        return piece

    def request(self, request: Request) -> object:
        store = self.store
        match request:
            case ["request", str() as name, str() as channel, str() as listener, str() as query, str() as note, song,
                  float() as at]:
                with store.transaction():
                    # Requests with a queued reply still occupy a place until they air.
                    pending, = store.db.execute(
                        "SELECT COUNT(*) FROM listener_requests WHERE channel=? AND status='pending'", (channel,)
                    ).fetchone()
                    if pending >= MOST:
                        raise ValueError("Listener request queue is full for this channel")
                    row = seed_request(store, channel=channel, listener_name=listener, query_text=query,
                                       note=note, track_id=panel.optional(song), now=at)
                    store.db.execute("UPDATE listener_requests SET id=? WHERE id=?", (name, row["id"]))
                return request_row({**row, "id": name})
            case ["find request", str() as name]:
                row = store.get_listener_request(name)
                return row and request_row(row)
            case ["unanswered", channel, since]:
                return store.count_pending_requests(panel.optional(channel), since=panel.instant(since))
            case ["hold airtime", str() as channel, since]:
                return store.has_pending_listener_request(channel, since=panel.instant(since))
            case ["songs asked for", str() as channel]:
                return sorted(store.pending_request_tracks(channel))
            case ["carried", str() as channel, str() as piece, bool() as songs_only]:
                return store.has_pending_request(channel, piece, songs_only=songs_only)
            case ["requests", channel, state, since, list() as prepared, int() as most]:
                rows = store.list_listener_requests(
                    channel=panel.optional(channel), status=RequestStatus(state) if state else None, limit=most,
                    priority_since=panel.instant(since), reserved=set(signals.names(prepared)))
                return [[row["id"], row["queued_segment_id"]] for row in rows]
            case ["check request", str() as name, str() as channel, song]:
                return store.check_listener_request(name, channel, panel.optional(song))["id"]
            case ["attach", str() as name, str() as reply]:
                return store.attach_listener_request(name, self.piece(reply))
            case ["settle", str() as name, str() as how, str() as by, float() as at]:
                return self.settled(name, RequestStatus(how), by, at)
            case ["aired", str() as name, float() as at]:
                return self.aired(self.piece(name), at)
            case ["react", str() as channel, int() as start, str() as kind]:
                with store.transaction():
                    store.db.execute(
                        "INSERT INTO reactions(channel, slot_start, kind, count) VALUES(?, ?, ?, 1) "
                        "ON CONFLICT(channel, slot_start, kind) DO UPDATE SET count = count + 1",
                        (channel, start, ReactionKind(kind).value),
                    )
                return None
            case ["reactions", str() as channel, int() as start]:
                return store.reaction_counts(channel, start)
            case _:
                return super().request(request)

    def settled(self, name: str, how: RequestStatus, by: str, at: float) -> bool:
        """Independent transition for the listener request comparison."""
        row = self.store.get_listener_request(name)
        if row is None:
            raise ValueError("Listener request not found")
        if row["status"] == how:
            return False
        linked = row["reply_segment_id"]
        if row["status"] != RequestStatus.PENDING or (
                linked and (self.store.get_segment(linked) or {}).get("status") == "queued"):
            raise ValueError("This request is already queued or handled")
        return self.store.update_listener_request(name, status=how, handled_by=by, now=at)

    def aired(self, piece: dict, at: float) -> None:
        """As start_segment in store_segments.py."""
        with self.store.transaction():
            self.store.db.execute(
                "UPDATE listener_requests SET status=?, handled_by=?, updated_at=? "
                "WHERE reply_segment_id=? AND status='pending'",
                ("played" if piece["kind"] == "track" else "replied", piece["speaker"], at, piece["id"]))


@unittest.skipUnless(shutil.which(records.PROGRAM), f"{records.PROGRAM} is not built")
class ListenersInOcaml(unittest.TestCase):
    def setUp(self) -> None:
        folder = tempfile.TemporaryDirectory()
        self.addCleanup(folder.cleanup)
        self.folder = Path(folder.name).resolve()

    def test_only_the_linked_reply_queued_on_this_channel_extends_airtime(self) -> None:
        station = Station(self.folder)
        store = station.store

        def request(channel: str) -> str:
            return seed_request(store, channel=channel, listener_name="Lee", query_text="Hello", now=DAWN)["id"]

        def voice(channel: str) -> dict:
            return store.enqueue_segment(channel=channel, kind=SegmentKind.VOICE, duration=3.0, now=DAWN)

        later = DAWN + APART
        cases = [("main", DAWN, True), ("main", later, False), ("pop", later, False),
                 ("news", later, True), ("talk", later, False)]
        try:
            main = request("main")
            foreign = voice("pop")
            voice("main")
            # A foreign key alone cannot enforce that the two channels match.
            with store.transaction():
                store.db.execute("UPDATE listener_requests SET reply_segment_id=? WHERE id=?", (foreign["id"], main))
            store.attach_listener_request(request("news"), voice("news"))
            cancelled = voice("talk")
            store.attach_listener_request(request("talk"), cancelled)
            store.finish_segment(cancelled["id"], SegmentStatus.CANCELLED, now=later)
            voice("talk")

            for channel, since, expected in cases:
                self.assertIs(store.has_pending_listener_request(channel, since=since), expected, (channel, since))
            # The broken link must not grant a presenter a second reservation.
            claim: Request = ["check request", main, "main", None]
            refusal = station.answer(claim)
            self.assertIn("refused", refusal)
        finally:
            store.close()

        questions: list[Request] = [["hold airtime", channel, since] for channel, since, _ in cases]
        *replies, reservation = records.ask(self.folder, [*questions, claim])
        for (channel, since, expected), reply in zip(cases, replies, strict=True):
            self.assertEqual(reply, {"ok": expected}, (channel, since))
        self.assertEqual(reservation, refusal)

    def test_the_same_work_leaves_the_same_requests(self) -> None:
        rng = random.Random(62_990)
        done: dict[str, int] = {}
        for folder in range(FOLDERS):
            ours, theirs = self.folder / f"ocaml-{folder}", self.folder / f"python-{folder}"
            requests, expected = Work(rng).done_by_python(theirs)
            for request, wanted, said in zip(requests, expected, records.ask(ours, requests), strict=True):
                with self.subTest(folder=folder, request=request):
                    self.assertEqual(said, wanted)
                count(done, request, wanted)
            self.assertEqual(records.rows(ours / "radio.sqlite3"), records.rows(theirs / "radio.sqlite3"), folder)
        # The comparison means something only while the work is done and finds something.
        self.assertGreater(min(done.values()), 10, done)


def count(done: dict[str, int], request: Request, wanted: dict[str, object]) -> None:
    """How often each request had each of its answers."""
    kind = str(request[0])
    if kind == "run":
        return
    said = wanted.get("ok")
    if "refused" in wanted:
        kind = f"{kind}: {wanted['refused']}"
    elif isinstance(said, bool):
        kind = f"{kind}: {said}"
    elif kind not in ("request", "check request", "attach", "aired", "react", "reactions"):
        kind = f"{kind}: {'some' if said else 'none'}"
    done[kind] = done.get(kind, 0) + 1


class Work:
    """Listeners of two channels ask, presenters answer some of them, and the station drops answers."""

    def __init__(self, rng: random.Random) -> None:
        self.rng = rng
        self.clock = DAWN
        self.instants = 0
        self.requests = 0
        self.pieces = 0
        self.station: Station | None = None

    def done_by_python(self, folder: Path) -> tuple[list[Request], list[dict[str, object]]]:
        self.station = Station(folder)
        requests: list[Request] = []
        answers: list[dict[str, object]] = []
        # Most folders never reach the limit of a channel.
        crowded = self.rng.randrange(STEPS) if self.rng.random() < 0.8 else None
        try:
            for step in range(STEPS):
                self.clock += self.rng.choice((0.25, 1.0, 5.0, 20.0, -3.0))
                for request in self.songs() if step == 0 else self.crowd() if step == crowded else self.step():
                    requests.append(request)
                    answers.append(self.station.answer(request))
        finally:
            self.station.store.close()
        return requests, answers

    def now(self) -> float:
        self.instants += 1
        return self.clock + self.instants * APART

    def there(self, query: str, *values: object) -> list[sqlite3.Row]:
        assert self.station is not None
        return self.station.store.db.execute(query, values).fetchall()

    def songs(self) -> list[Request]:
        values = ", ".join(f"({sql(song)}, 'local', 'A', {sql(song)}, 180, {DAWN})" for song in SONGS)
        return [["run", f"INSERT INTO tracks(id, source, artist, title, seconds, added_at) VALUES{values}"]]

    def request_name(self, where: str = "1") -> str:
        found = self.there(f"SELECT id FROM listener_requests WHERE {where} ORDER BY rowid DESC LIMIT 10")
        return str(self.rng.choice(found)["id"]) if found and self.rng.random() < 0.95 else "no such request"

    def piece_name(self, where: str = "1") -> str:
        found = self.there(f"SELECT id FROM segments WHERE {where} ORDER BY rowid DESC LIMIT 8")
        return str(self.rng.choice(found)["id"]) if found and self.rng.random() < 0.95 else "no such piece"

    def asks(self) -> list[Request]:
        rng = self.rng
        self.requests += 1
        # Two can come at the same instant.
        last = self.there("SELECT created_at FROM listener_requests ORDER BY rowid DESC LIMIT 1")
        at = last[0]["created_at"] if last and rng.random() < 0.15 else self.now()
        return [["request", f"r{self.requests}", rng.choice(CHANNELS), rng.choice(("밤새", "Lee \"K\"")),
                 rng.choice(("그 노래 틀어 주세요", "https://example.com/a?b=1")), rng.choice(("", "고마워요")),
                 rng.choice((None, *SONGS)), at]]

    def crowd(self) -> list[Request]:
        """Many ask at once, so the channel has no room, until a presenter goes through them."""
        first = self.now()
        self.instants += MOST
        waiting = self.there("SELECT count(*) FROM listener_requests WHERE channel='pop' AND status='pending'")[0][0]
        most = MOST - 1 - waiting
        # Python counts the rows of a statement only when it starts with INSERT.
        rows = ("INSERT INTO listener_requests(id, channel, listener_name, query_text, created_at, updated_at) "
                f"WITH RECURSIVE n(i) AS (SELECT 1 UNION ALL SELECT i + 1 FROM n WHERE i < {most}) "
                f"SELECT 'crowd-' || i, 'pop', 'many', 'a song', {first!r} + i * {APART!r}, {first!r} FROM n")
        more = [self.asks()[0] for _ in range(3)]
        for request in more:
            request[2] = "pop"
        return [["run", rows], *more, ["unanswered", "pop", None], ["requests", "pop", "pending", first, [], 100],
                ["run", "UPDATE listener_requests SET status='dismissed' WHERE id LIKE 'crowd-%'"]]

    def answers_one(self) -> list[Request]:
        """A presenter queues a piece for a request, seldom one that does not fit."""
        rng, name = self.rng, self.request_name("status = 'pending'" if self.rng.random() < 0.9 else "1")
        found = self.there("SELECT * FROM listener_requests WHERE id = ?", name)
        channel = found[0]["channel"] if found and rng.random() < 0.9 else rng.choice(CHANNELS)
        song = rng.choice((None, found[0]["track_id"] if found else None, *SONGS[:1]))
        self.pieces += 1
        piece = f"piece-{self.pieces}"
        values = ", ".join(sql(value) for value in (
            piece, channel, "track" if song else "voice", "queued", rng.choice(("ann", None)), song, 30.0, self.now()))
        return [["run", "INSERT INTO segments(id, channel, kind, status, speaker, track_id, duration, created_at) "
                        f"VALUES({values})"],
                ["check request", name, channel, song], ["attach", name, piece]]

    def settles(self) -> list[Request]:
        name = self.request_name("status = 'pending'" if self.rng.random() < 0.6 else "1")
        settle: Request = ["settle", name, self.rng.choice(("replied", "dismissed")), "ann", self.now()]
        return [settle, settle] if self.rng.random() < 0.2 else [settle]

    def plays(self) -> list[Request]:
        name = self.piece_name("status = 'queued'" if self.rng.random() < 0.95 else "1")
        now = self.now()
        return [["run", "UPDATE segments SET status = 'finished' WHERE status = 'playing' AND channel = "
                        f"(SELECT channel FROM segments WHERE id = {sql(name)})"],
                ["run", f"UPDATE segments SET status = 'playing', started_at = {now!r} WHERE id = {sql(name)}"],
                ["aired", name, now]]

    def drops(self) -> list[Request]:
        name = self.piece_name("status = 'queued'")
        return [["run", f"UPDATE segments SET status = 'cancelled' WHERE id = {sql(name)}"]]

    def since(self) -> float | None:
        """Sometimes just when a request came."""
        found = self.there("SELECT created_at FROM listener_requests ORDER BY rowid DESC LIMIT 6")
        some = self.rng.choice(found)["created_at"] if found else self.now()
        return self.rng.choice((None, some, some, self.now() - 60.0))

    def looks(self) -> list[Request]:
        rng, channel = self.rng, self.rng.choice(CHANNELS)
        prepared = [row["id"] for row in self.there("SELECT id FROM listener_requests ORDER BY rowid DESC LIMIT 6")
                    if rng.random() < 0.3]
        return [["unanswered", rng.choice((None, channel)), self.since()], ["hold airtime", channel, self.since()],
                ["songs asked for", channel], ["find request", self.request_name()],
                ["carried", channel, self.piece_name(), rng.random() < 0.5],
                ["requests", rng.choice((None, channel, channel)),
                 rng.choice(("pending", "pending", "pending", "replied", None)), self.since(), prepared,
                 rng.choice((2, 20, 100))]]

    def reacts(self) -> list[Request]:
        channel, start = self.rng.choice(CHANNELS), int(DAWN) + 3600 * self.rng.randrange(3)
        return [["react", channel, start, self.rng.choice(("enjoy", "music", "talk"))], ["reactions", channel, start]]

    def step(self) -> list[Request]:
        kinds: tuple[tuple[int, Callable[[], list[Request]]], ...] = (
            (10, self.asks), (9, self.answers_one), (4, self.settles), (5, self.plays), (2, self.drops),
            (9, self.looks), (2, self.reacts))
        return self.rng.choices([requests for _, requests in kinds], [weight for weight, _ in kinds])[0]()


if __name__ == "__main__":
    unittest.main()
