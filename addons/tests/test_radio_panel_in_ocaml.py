"""The OCaml station keeps the talk of presenters and guests as the Python station does.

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

import test_radio_signals_in_ocaml as signals  # noqa: E402
import test_radio_store_in_ocaml as records  # noqa: E402
from models import AskState, SignalKind, binding_id, identity  # noqa: E402
from protocol import webhook_event_id  # noqa: E402

FOLDERS = 24
STEPS = 200
# Instants of 2027. No two instants of the work are the same.
DAWN = 1_800_000_000.0
APART = 2.0 ** -20
WEEK = 7 * 86400.0
PATIENCE = 90.0
CHANNELS = ("main", "main", "pop")
HOSTS = {"main": ("ann", "ann", "ben.b"), "pop": ("ben.b",)}
GUESTS = ("dee", "eva")
PROMPTS = ("what?", "밤에 뭐 해요?", "why?")
WORDS = ("그 노래 \"어때요\"?", "What now?", "Tell me.", "둘 다요.", "Nothing.")
PIECES = "SELECT * FROM segments WHERE "

type Request = records.Request


def sql(value: str | float | None) -> str:
    if value is None:
        return "NULL"
    return "'" + value.replace("'", "''") + "'" if isinstance(value, str) else repr(value)


def asked(row: sqlite3.Row | dict | None) -> dict[str, object] | None:
    if row is None:
        return None
    return {"id": row["id"], "state": row["state"], "turn": row["turn_index"], "reply": row["reply_segment_id"],
            "callout": row["callout_guest"], "reason": row["decline_reason"], "updated": row["updated_at"]}


def turn(row: dict | None) -> dict[str, object] | None:
    if row is None:
        return None
    return {"host": row["host"], "guest": row["guest"], "channel": row["channel"], "question": row["ask_segment_id"],
            "reply": row["reply_segment_id"], "state": row["state"]}


def optional(value: object) -> str | None:
    assert value is None or isinstance(value, str)
    return value


def instant(value: object) -> float | None:
    assert value is None or isinstance(value, float)
    return value


class Station(signals.Station):
    def request(self, request: Request) -> object:
        store = self.store
        match request:
            case ["ask", str() as name, str() as question, str() as guest, str() as prompt, bool() as review,
                  float() as at]:
                return self.asked(name, store.create_panel_ask(
                    ask_segment_id=question, guest=guest, prompt=prompt, review_before_air=review, now=at))
            case ["decide", str() as ask, ["answers", str() as reply, callout, bool() as shared], float() as at]:
                return store.resolve_panel_ask(ask, AskState.ANSWERED, reply_segment_id=reply, now=at,
                                               callout_guest=optional(callout), share_for_review=shared)
            case ["decide", str() as ask, [str() as end, str() as reason], float() as at]:
                state = AskState.DECLINED if end == "declines" else AskState.WITHDRAWN
                return store.resolve_panel_ask(ask, state, decline_reason=reason, now=at)
            case ["expire questions", str() as channel, float() as cutoff, float() as at]:
                return [asked(row) for row in store.expire_stale_panel_asks(channel, cutoff, now=at)]
            case ["close the talk", str() as channel, str() as reason, float() as at]:
                return store.close_channel_asks(channel, reason=reason, now=at)
            case ["withdraw before", str() as channel, float() as start, float() as at]:
                return store.withdraw_previous_questions(channel, start, at)
            case ["withdraw unheard", float() as now]:
                rows = store.db.execute(
                    """SELECT a.id FROM panel_asks a JOIN segments q ON q.id=a.ask_segment_id
                       WHERE a.state='open' AND q.status='cancelled'
                         AND q.started_at IS NULL AND q.created_at < ?""",
                    (store.queue_cutoff(now),),
                ).fetchall()
                with store.transaction():
                    for row in rows:
                        store._withdraw_question(row["id"], "queue_expired", now)
                return None
            case ["attach sources", str() as reply, list() as sources]:
                with store.transaction():
                    return store.attach_prepared_sources(reply, tuple(signals.names(sources)))
            case ["leave floor", str() as channel, programme]:
                return store.retire_stale_panel_pickup(channel, optional(programme))
            case ["note song", str() as ask, str() as programme]:
                with store.transaction():
                    return store.record_panel_return(self.ask(ask), programme)
            case _:
                return super().request(request)

    def asked(self, name: str, ask: dict) -> dict[str, object]:
        """Its id is random, so both sides give it the name in the request."""
        store, review = self.store, ask["reply_review_id"]
        right = review == (identity("panel-reply-review", ask["id"]) if review else None)
        store.db.execute("UPDATE panel_asks SET id = ?, reply_review_id = ? WHERE id = ?",
                         (name, identity("review", name) if review else None, ask["id"]))
        return {"right": right, "turn": turn(store.get_panel_ask(name))}

    def ask(self, name: str) -> dict:
        ask = self.store.get_panel_ask(name)
        if ask is None:
            raise ValueError("no such question")
        return ask

    def question(self, request: Request) -> object:
        store = self.store
        match request:
            case ["undecided", channel, guest, host, cutoff]:
                return [asked(row) for row in store.open_panel_asks(
                    channel=optional(channel), guest=optional(guest), host=optional(host), cutoff_ts=instant(cutoff),
                    limit=100)]
            case ["inbox", channel, guest, float() as cutoff]:
                return [asked(row) for row in store.inbox_panel_asks(
                    channel=optional(channel), guest=optional(guest), cutoff_ts=cutoff)]
            case ["answerable", str() as ask, str() as question, float() as cutoff]:
                return store.panel_reply_allowed(ask, question, cutoff)
            case ["awaits answer", str() as channel, str() as programme, float() as cutoff, list() as wanted]:
                return store.awaiting_panel_answer(channel, programme, cutoff, can_queue=lambda q: q["id"] in wanted)
            case ["invitation", str() as installation, str() as event, str() as guest]:
                found = store.panel_invitation(installation, event, guest)
                return [found[0]["id"], found[1]] if found else None
            case ["asked by", str() as piece]:
                return asked(store.question_for_segment(piece))
            case ["context", str() as piece, float() as now]:
                return store.panel_context_current(piece, now)
            case ["reply may air", str() as piece, bool() as starting, float() as now]:
                return store.reply_origin_current(piece, now, starting=starting)
            case ["check sources", list() as sources, float() as now]:
                return store.check_prepared_sources(tuple(signals.names(sources)), now)
            case ["floor", str() as channel, str() as programme]:
                row = store.panel_pickup(channel, programme)
                return row and {"id": row["ask_id"], "reply": {
                    "status": row["status"], "started": row["started_at"], "ends": row["ends_at"]}}
            case ["hands back", str() as channel, str() as thread, str() as ask, reply, float() as now]:
                return store.completed_panel_return(channel, ask, thread, now, reply_id=optional(reply))
            case ["answer before", str() as ask, str() as programme, float() as now]:
                return store.preceding_reply_end(self.ask(ask), programme, now)
            case ["after song", str() as ask]:
                return store.panel_return_active(ask)
            case _:
                return self.said(request)

    def said(self, request: Request) -> object:
        store = self.store
        match request:
            case ["said before", str() as channel, str() as thread,
                  [str() as host, str() as guest, prompt, str() as words, answer, programme, ask, before,
                   list() as told]]:
                found = store.previous_panel_answer(
                    channel=channel, thread_id=thread, host=host, guest=guest, prompt=optional(prompt), words=words,
                    answer=optional(answer), programme=optional(programme), ask_id=optional(ask),
                    before_turn=before if isinstance(before, int) else None, represented=tuple(signals.names(told)))
                return found and {"id": found["ask_id"], "question": found["question"], "answer": found["answer"],
                                  "asked": found["asked_at"], "answered": found["answered_at"]}
            case ["opening", str() as channel, str() as thread, list() as told]:
                found = store.panel_opening(channel, thread, represented=tuple(signals.names(told)))
                return found and {key: found[key] for key in ("host", "guest", "question", "answer")}
            case ["latest turn", str() as thread]:
                return turn(store.thread_meta(thread))
            case ["participants", str() as thread, str() as invitation]:
                return store.thread_participants(thread, invitation=invitation)
            case ["decided early", str() as channel, str() as host, str() as programme, ask, float() as now]:
                found = store.prepared_panel_decisions(channel, host, programme, now, ask_id=optional(ask))
                return [{"id": row["ask_id"], "decision": row["decision"], "at": row["decided_at"]} for row in found]
            case ["callout", str() as channel, host, since]:
                found = store.latest_panel_callout(channel, host=optional(host), since=instant(since))
                return found and asked(store.get_panel_ask(found["ask_id"]))
            case ["heard in", str() as channel, str() as thread, bool() as words_only, int() as most]:
                return [{"id": row["id"], "kind": row["kind"], "name": row["speaker_name"], "title": row["title"],
                         "file": row["audio_file"], "track": row["track_id"], "duration": row["duration"],
                         "created": row["created_at"]}
                        for row in store.aired_thread_history(channel, thread, most, voices_only=words_only)]
            case _:
                return super().question(request)


@unittest.skipUnless(shutil.which(records.PROGRAM), f"{records.PROGRAM} is not built")
class PanelInOcaml(unittest.TestCase):
    def setUp(self) -> None:
        folder = tempfile.TemporaryDirectory()
        self.addCleanup(folder.cleanup)
        self.folder = Path(folder.name).resolve()

    def test_the_same_work_leaves_the_same_talk(self) -> None:
        rng = random.Random(62_950)
        done: dict[str, int] = {}
        for folder in range(FOLDERS):
            ours, theirs = self.folder / f"ocaml-{folder}", self.folder / f"python-{folder}"
            requests, expected = Work(rng).done_by_python(theirs)
            for request, wanted, said in zip(requests, expected, records.ask(ours, requests), strict=True):
                with self.subTest(folder=folder, request=request, python=wanted.get("refused"),
                                  ocaml=said.get("refused")):
                    self.assertEqual(signals.comparable(said), signals.comparable(wanted))
                count(done, request, wanted)
            self.assertEqual(records.rows(ours / "radio.sqlite3"), records.rows(theirs / "radio.sqlite3"), folder)
        # The comparison means something only while the work is done and finds something.
        self.assertGreater(min(done.values()), 10, done)


def count(done: dict[str, int], request: Request, wanted: dict[str, object]) -> None:
    """How often each request had each of its answers."""
    kind = str(request[0])
    if kind in ("run", "post", "claim", "delivered", "note song"):
        return
    said = wanted.get("ok", "refused")
    if isinstance(said, bool) or said == "refused":
        kind = f"{kind}: {said}"
    elif kind in ("ask", "attach sources", "check sources", "leave floor", "withdraw before", "withdraw unheard"):
        pass
    else:
        kind = f"{kind}: {'some' if said else 'none'}"
    done[kind] = done.get(kind, 0) + 1
    if kind == "decided early: some" and isinstance(said, list):
        for decision in said:
            name = f"decided early: {decision['decision']}"
            done[name] = done.get(name, 0) + 1


class Work:
    """Two channels where presenters ask guests, songs come between, and much goes wrong."""

    def __init__(self, rng: random.Random) -> None:
        self.rng = rng
        self.clock = DAWN
        self.instants = 0
        self.asks = 0
        self.pieces = 0
        self.programmes = {channel: f"{channel}-1" for channel in HOSTS}
        self.station: Station | None = None

    def done_by_python(self, folder: Path) -> tuple[list[Request], list[dict[str, object]]]:
        self.station = Station(folder)
        requests: list[Request] = []
        answers: list[dict[str, object]] = []
        try:
            for step in range(STEPS):
                self.clock += self.rng.choice((0.25, 1.0, 5.0, 20.0, 40.0, -3.0))
                for request in self.song_of_the_catalog() if step == 0 else self.step():
                    requests.append(request)
                    answers.append(self.station.answer(request))
        finally:
            self.station.store.close()
        return requests, answers

    # -- What there is. --

    def now(self) -> float:
        self.instants += 1
        return self.clock + self.instants * APART

    def there(self, query: str, *values: object) -> list[sqlite3.Row]:
        assert self.station is not None
        return self.station.store.db.execute(query, values).fetchall()

    def some(self, query: str, *values: object) -> sqlite3.Row | None:
        found = self.there(query, *values)
        return self.rng.choice(found) if found else None

    def cutoff(self) -> float:
        return self.now() - self.rng.choice((PATIENCE, PATIENCE, PATIENCE / 10.0))

    def ask(self, where: str = "1") -> sqlite3.Row | None:
        """One of the last questions."""
        found = self.there(f"SELECT * FROM panel_asks WHERE {where} ORDER BY rowid DESC LIMIT 6")
        return self.rng.choice(found) if found else None

    def ask_name(self) -> str:
        row = self.ask() if self.rng.random() < 0.95 else None
        return str(row["id"]) if row else "no such question"

    def piece_name(self, where: str = "1") -> str:
        found = self.there(f"SELECT id FROM segments WHERE {where} ORDER BY rowid DESC LIMIT 12")
        return str(self.rng.choice(found)["id"]) if found and self.rng.random() < 0.95 else "no such piece"

    def told(self) -> list[object]:
        """Pieces that the reader has already, often a question with its answer."""
        found = self.there("SELECT ask_segment_id, reply_segment_id FROM panel_asks ORDER BY rowid DESC LIMIT 5")
        return [name for row in found for name in row if name and self.rng.random() < 0.4]

    def channel(self) -> str:
        return self.rng.choice(CHANNELS)

    def thread(self, channel: str) -> str:
        return f"{channel}-{self.rng.randrange(2)}"

    def programme(self, channel: str) -> str:
        return self.programmes[channel] if self.rng.random() < 0.9 else f"{channel}-9"

    # -- The playout. --

    def song_of_the_catalog(self) -> list[Request]:
        return [["run", "INSERT INTO tracks(id, source, artist, title, seconds, added_at) "
                        f"VALUES('local:one', 'local', 'A', 'B', 180, {DAWN})"]]

    def piece(self, kind: str, channel: str, speaker: str, thread: str | None, *, panel: bool = False,
              track: str | None = None) -> tuple[Request, str]:
        rng = self.rng
        self.pieces += 1
        name = f"piece-{self.pieces}"
        fields: dict[str, str | float | None] = {
            "id": name, "channel": channel, "kind": kind, "status": "queued", "speaker": speaker,
            "speaker_name": speaker.title(), "is_panel": int(panel),
            "text": rng.choice(WORDS) if rng.random() < 0.95 else None, "title": rng.choice((None, "밤 인사")),
            "audio_file": rng.choices(("a.mp3", None, "  "), (18, 1, 1))[0], "track_id": track, "thread_id": thread,
            "duration": rng.choice((4.0, 12.5, 30.0)),
            "programme_key": self.programmes[channel] if rng.random() < 0.95 else None, "created_at": self.now()}
        values = ", ".join(sql(value) for value in fields.values())
        return ["run", f"INSERT INTO segments({', '.join(fields)}) VALUES({values})"], name

    def set(self, name: str, **fields: str | float | None) -> Request:
        changes = ", ".join(f"{field} = {sql(value)}" for field, value in fields.items())
        return ["run", f"UPDATE segments SET {changes} WHERE id = {sql(name)}"]

    def remember(self, key: str, value: str) -> Request:
        return ["run", f"INSERT INTO meta(key, value) VALUES({sql(key)}, {sql(value)}) "
                       "ON CONFLICT(key) DO UPDATE SET value = excluded.value"]

    def forget(self, key: str) -> Request:
        return ["run", f"DELETE FROM meta WHERE key = {sql(key)}"]

    def ended(self, channel: str) -> list[Request]:
        """What plays ends, seldom before its time."""
        playing = self.there(PIECES + "channel = ? AND status = 'playing'", channel)
        return [self.set(row["id"], status=self.rng.choices(("finished", "skipped", "failed"), (16, 1, 1))[0],
                         ends_at=self.now()) for row in playing]

    def started(self, row: sqlite3.Row) -> list[Request]:
        """As store_segments.py starts a piece, as far as the talk reads it."""
        channel, now = row["channel"], self.now()
        order = self.there("SELECT coalesce(max(start_seq), 0) + 1 FROM segments")[0][0]
        requests = [self.set(row["id"], status="playing", started_at=now, ends_at=now + row["duration"],
                             start_seq=order), self.forget(f"stopped_at:{channel}")]
        if row["is_panel"]:
            requests.append(self.remember(f"panel_pickup:{channel}", row["id"]))
        elif row["kind"] == "track":
            requests.append(self.remember(f"last_track:{channel}", row["id"]))
        if row["kind"] == "voice" and not row["is_panel"]:
            requests.append(self.forget(f"panel_pickup:{channel}"))
        return requests

    def played(self, channel: str) -> list[Request]:
        waiting = self.there(PIECES + "channel = ? AND status = 'queued' ORDER BY rowid", channel)
        if not waiting:
            return self.ended(channel)
        return [*self.ended(channel), *self.started(waiting[0] if self.rng.random() < 0.9 else waiting[-1])]

    def dropped(self) -> list[Request]:
        row = self.some(PIECES + "status = 'queued'")
        ends = ("cancelled", "cancelled", "failed", "skipped")
        return [self.set(row["id"], status=self.rng.choice(ends))] if row else []

    def loose(self) -> list[Request]:
        """A piece that does not belong to its question any more."""
        name = self.piece_name("kind = 'voice'")
        return [self.set(name, **self.rng.choice(({"speaker": "cho"}, {"thread_id": "else"}, {"thread_id": None})))]

    # -- Questions and answers. --

    def question(self, channel: str, host: str, thread: str) -> tuple[list[Request], str, str]:
        rng, (request, piece) = self.rng, self.piece("voice", channel, host, thread)
        self.asks += 1
        name = f"a{self.asks}"
        return [request, ["ask", name, piece, rng.choice(GUESTS), rng.choice(PROMPTS), rng.random() < 0.3,
                          self.now()]], name, piece

    def asks_somebody(self) -> list[Request]:
        channel = self.channel()
        requests, name, _ = self.question(channel, self.rng.choice(HOSTS[channel]), self.thread(channel))
        return [*requests, ["note song", name, self.programme(channel)], ["after song", name]]

    def asks_wrongly(self) -> list[Request]:
        """Only a presenter's words in a conversation invite somebody."""
        self.asks += 1
        where = self.rng.choice(("kind = 'track'", "is_panel = 1", "thread_id IS NULL"))
        return [["ask", f"a{self.asks}", self.piece_name(where), "dee", "what?", False, self.now()]]

    def answered(self, ask: sqlite3.Row) -> list[Request]:
        rng = self.rng
        request, piece = self.piece("voice", ask["channel"], ask["guest"], ask["thread_id"], panel=True)
        callout = rng.choice(GUESTS) if rng.random() < 0.4 else None
        return [request, ["decide", ask["id"], ["answers", piece, callout, rng.random() < 0.3], self.now()]]

    def decided(self) -> list[Request]:
        rng, ask = self.rng, self.ask("state = 'open'" if self.rng.random() < 0.9 else "1")
        if ask is None:
            return []
        if rng.random() < 0.75:
            return self.answered(ask)
        return [["decide", ask["id"], [rng.choice(("declines", "withdraws")), "passed"], self.now()]]

    def sources(self) -> list[Request]:
        """A prepared answer builds on earlier ones that nobody has heard yet."""
        rows = self.there(PIECES + "is_panel = 1 ORDER BY rowid DESC LIMIT 6")
        if len(rows) < 2:
            return []
        reply, *earlier = (row["id"] for row in rows)
        sources = [name for name in earlier if self.rng.random() < 0.4]
        far = self.rng.choice((0.0, 0.0, WEEK))
        there = {name for row in self.there("SELECT source_id, reply_id FROM prepared_reply_sources") for name in row}
        new = [name for name in sources if name not in there]
        return [["check sources", sources, self.now() + far], ["attach sources", reply, new]]

    # -- What seldom happens by itself. --

    def heard(self, name: str, channel: str) -> list[Request]:
        """Ends what plays, and plays this piece from start to end."""
        requests = self.ended(channel)
        now = self.now()
        self.clock += 10.0
        return [*requests, ["run", f"UPDATE segments SET status = 'finished', started_at = {now!r}, "
                                   f"ends_at = {now + 10.0!r}, start_seq = (SELECT coalesce(max(start_seq), 0) + 1 "
                                   f"FROM segments) WHERE id = {sql(name)}"]]

    def exchange(self, channel: str, host: str, thread: str) -> tuple[list[Request], str, str, str]:
        """A question and its answer, both heard."""
        rng, (requests, name, question) = self.rng, self.question(channel, host, thread)
        guest = str(requests[1][3])
        requests += self.heard(question, channel)
        request, reply = self.piece("voice", channel, guest, thread, panel=True)
        callout = rng.choice(GUESTS) if rng.random() < 0.4 else None
        requests += [request, ["decide", name, ["answers", reply, callout, False], self.now()]]
        requests += self.heard(reply, channel)
        return [*requests, self.remember(f"panel_pickup:{channel}", reply)], name, question, reply

    def talks(self) -> list[Request]:
        """A whole exchange, and what the presenter can do with it."""
        channel = self.channel()
        host, thread = self.rng.choice(HOSTS[channel]), self.thread(channel)
        requests, name, question, reply = self.exchange(channel, host, thread)
        programme = self.programme(channel)
        early = self.now() - self.rng.choice((0.0, 0.0, 0.0, 5.0, 15.0))
        if self.rng.random() < 0.3:
            requests.append(self.set(self.rng.choice((question, reply)), status="skipped"))
        if self.rng.random() < 0.3:
            requests.append(self.piece(*self.rng.choice((("voice", channel, host), ("spot", channel, "station"))),
                                       thread)[0])
        return [*requests, ["floor", channel, programme],
                ["hands back", channel, self.rng.choice((thread, thread, thread, "else")), name,
                 self.rng.choice((None, reply, question)), early],
                ["callout", channel, self.rng.choice((None, host)), None],
                *(["said before", channel, thread,
                   [host, requests[1][3], requests[1][4], "", None, self.programmes[channel], None, None, told]]
                  for told in ([], [question, reply])),
                self.repeated(channel, thread, host)]

    def set_back(self) -> list[Request]:
        """The clock is set back over an answer that was heard."""
        channel = self.channel()
        host = self.rng.choice(HOSTS[channel])
        first, *_ = self.exchange(channel, host, self.thread(channel))
        self.clock -= 100.0
        thread = self.thread(channel)
        requests, name, *_ = self.exchange(channel, host, thread)
        self.clock += self.rng.choice((0.0, 200.0))
        return [*first, *requests, ["hands back", channel, thread, name, None, self.now()]]

    def answered_first(self) -> list[Request]:
        """The playout took the answer before its question."""
        channel = self.channel()
        host, thread = self.rng.choice(HOSTS[channel]), f"{channel}-new-{self.instants}"
        requests, name, question = self.question(channel, host, thread)
        reply_request, reply = self.piece("voice", channel, str(requests[1][3]), thread, panel=True)
        requests += [reply_request, ["decide", name, ["answers", reply, None, False], self.now()]]
        requests += [*self.heard(reply, channel), *self.heard(question, channel)]
        later, following, _ = self.question(channel, host, thread)
        return [*requests, ["opening", channel, thread, []], *later,
                ["answer before", following, self.programmes[channel], self.now()]]

    def asks_over_a_song(self) -> list[Request]:
        """The song was announced with the question, so nobody waits for the answer."""
        channel = self.channel()
        host, thread = self.rng.choice(HOSTS[channel]), self.thread(channel)
        requests, _, question = self.question(channel, host, thread)
        song_request, song = self.piece("track", channel, host, thread, track="local:one")
        return [*requests, song_request, ["run", f"INSERT INTO track_intros VALUES({sql(song)}, {sql(question)})"],
                *self.heard(question, channel),
                ["awaits answer", channel, self.programme(channel), self.cutoff(), []]]

    def sings(self) -> list[Request]:
        """A song that the presenter announces after an answer, and the next question."""
        rng, channel = self.rng, self.channel()
        host, thread = rng.choice(HOSTS[channel]), self.thread(channel)
        about = rng.choice((thread, thread, None, None, None, "else"))
        intro_request, intro = self.piece("voice", channel, rng.choice((host, host, host, "cho")), about)
        song_request, song = self.piece("track", channel, rng.choice((host, host, host, "cho")), about,
                                        track="local:one")
        requests = [intro_request, song_request,
                    ["run", f"INSERT INTO track_intros VALUES({sql(song)}, {sql(intro)})"]]
        # A song can be announced before the answer that it follows.
        order = [lambda: self.exchange(channel, host, thread)[0], lambda: self.heard(intro, channel)]
        for part in order if rng.random() < 0.85 else reversed(order):
            requests += part()
        requests += [*self.heard(song, channel), self.remember(f"last_track:{channel}", song)]
        if rng.random() < 0.1:
            requests.append(self.set(song, status="skipped"))
        asks, name, _ = self.question(channel, host, thread)
        return [*requests, ["context", song, self.now()], *asks,
                ["answer before", name, self.programme(channel), self.now()],
                ["note song", name, self.programmes[channel]], ["after song", name],
                ["note song", name, self.programmes[channel]]]

    def builds(self) -> list[Request]:
        """The station drops one of the pieces that a later one builds on."""
        rng, channel = self.rng, self.channel()
        host, thread = rng.choice(HOSTS[channel]), self.thread(channel)
        requests, name, question = self.question(channel, host, thread)
        reply_request, reply = self.piece("voice", channel, str(requests[1][3]), thread, panel=True)
        answer: list[Request] = [reply_request, ["decide", name, ["answers", reply, None, False], self.now()]]
        later, _, piece = self.question(channel, host, thread)
        # The guest can answer after the presenter prepared the next line.
        requests += [*answer, *later] if rng.random() < 0.6 else [*later, *answer]
        end = rng.choice(("cancelled", "failed", "skipped"))
        harm = rng.choice(([], [self.set(question, status=end)], [self.set(reply, status=end)]))
        far = rng.choice((0.0, 0.0, 0.0, WEEK))
        return [*requests, *harm, *(["context", each, self.now() + far] for each in (question, reply, piece)),
                *(["reply may air", reply, starting, self.now() + far] for starting in (False, True))]

    def early(self) -> list[Request]:
        """A guest decides before the question is heard, and the presenter looks."""
        rng, channel = self.rng, self.channel()
        host, thread = rng.choice(HOSTS[channel]), self.thread(channel)
        requests, name, question = self.question(channel, host, thread)
        reply_request, reply = self.piece("voice", channel, str(requests[1][3]), thread, panel=True)
        end = rng.choice(([reply_request, ["decide", name, ["answers", reply, None, False], self.now()]],
                          [["decide", name, ["declines", "passed"], self.now()]]))
        harm = rng.choice(([], [], [self.set(question, status="cancelled")], [self.set(reply, status="cancelled")],
                           [["close the talk", channel, "channel_closed", self.now()]],
                           [self.remember(f"stopped_at:{channel}", repr(self.now()))]))
        return [*requests, *end, *harm, self.looks_early(channel, host, rng.choice((None, name)))]

    def invited(self) -> list[Request]:
        """The invitation goes over a line of the guest, and MASC names its event."""
        rng, ask = self.rng, self.ask()
        if ask is None:
            return []
        guest = ask["guest"] if rng.random() < 0.85 else rng.choice(GUESTS)
        panel, back = binding_id("panel", guest), binding_id("return", guest)
        payload: dict[str, object] = {"channel": ask["channel"], "ask_id": ask["id"], "guest": guest,
                                      "host": ask["host"], "thread_id": ask["thread_id"]}
        if rng.random() < 0.3:
            payload.update(rng.choice(({"guest": "cho"}, {"host": "cho"}, {"channel": "else"}, {"thread_id": "else"},
                                       {"ask_id": "no such question"})))
        line = rng.choice((None, back, back, "cue"))
        key = f"ask:{ask['id']}"
        name = signals.RadioStore._signal_id(panel, SignalKind.PANEL_ASK, key)
        event = webhook_event_id("radio-1", line or panel, name)
        requests: list[Request] = [
            ["post", panel, SignalKind.PANEL_ASK.value, payload, key, None, False, {panel: line} if line else {},
             self.now()], ["claim", name, True, 0, payload]]
        if rng.random() < 0.5:
            requests.append(["delivered", name, rng.choice((event, event, "webhook:other")), self.now()])
        asks: list[Request] = [["invitation", "radio-1", rng.choice((event, event, event, "webhook:none")),
                                rng.choice((guest, guest, guest, *GUESTS))]]
        return [*requests, *asks]

    # -- What the station looks at. --

    def repeated(self, channel: str, thread: str, host: str) -> Request:
        rng = self.rng
        return ["said before", channel, thread, [
            host, rng.choice(GUESTS), rng.choice((None, *PROMPTS)), rng.choice(WORDS), rng.choice((None, *WORDS)),
            rng.choice((None, self.programme(channel), self.programme(channel))),
            self.ask_name() if rng.random() < 0.2 else None, rng.choice((None, None, 2, 4)), self.told()]]

    def looks_early(self, channel: str, host: str, ask: str | None) -> Request:
        far = self.rng.choice((0.0, 0.0, 0.0, 0.0, WEEK))
        return ["decided early", channel, host, self.programme(channel), ask, self.now() + far]

    def offers(self) -> list[Request]:
        """Somebody is asked to take over an hour. An invitation to a talk ends that, whatever the channel."""
        rng, channel, now = self.rng, self.channel(), self.now()
        fields: dict[str, str | float | None] = {
            "id": f"offer-{self.instants}", "channel": channel, "slot_start": int(now), "primary_host": "ann",
            "relief_host": rng.choice(GUESTS), "state": rng.choice(("open", "open", "accepted")), "created_at": now,
            "expires_at": now + WEEK, "updated_at": now}
        values = ", ".join(sql(value) for value in fields.values())
        return [["run", f"INSERT INTO standby_offers({', '.join(fields)}) VALUES({values})"]]

    def looks_at_the_floor(self, channel: str) -> list[Request]:
        programme = self.rng.choice((self.programme(channel), self.programme(channel), None))
        return [["floor", channel, self.programme(channel)], ["leave floor", channel, programme],
                ["floor", channel, self.programme(channel)]]

    def looks_at_open_questions(self, channel: str) -> list[Request]:
        rng, cutoff = self.rng, self.cutoff()
        ask, waiting = self.ask(), self.there(PIECES + "status = 'queued' AND is_panel = 0")
        wanted = [row["id"] for row in waiting if rng.random() < 0.3]
        return [["undecided", rng.choice((None, channel)), rng.choice((None, None, *GUESTS)),
                 rng.choice((None, None, "ann")), rng.choice((None, cutoff))],
                ["inbox", rng.choice((None, channel)), rng.choice((None, None, *GUESTS)), cutoff],
                ["answerable", ask["id"] if ask else "no such question",
                 (ask["ask_segment_id"] if ask and rng.random() < 0.9 else None) or "no such piece", cutoff],
                ["awaits answer", channel, self.programme(channel), cutoff, wanted]]

    def looks_at_a_piece(self) -> list[Request]:
        rng = self.rng
        now = self.now() + rng.choice((0.0, 0.0, 0.0, WEEK))
        return [["asked by", self.piece_name()], ["context", self.piece_name(), now],
                ["reply may air", self.piece_name("is_panel = 1"), rng.random() < 0.5, now]]

    def looks_at_the_talk(self, channel: str) -> list[Request]:
        rng = self.rng
        thread, ask = self.thread(channel), self.ask()
        requests: list[Request] = [
            ["heard in", channel, thread, rng.random() < 0.5, rng.choice((3, 40))],
            ["opening", channel, thread, self.told()], ["latest turn", thread],
            ["participants", thread, self.ask_name()], self.repeated(channel, thread, rng.choice(HOSTS[channel])),
            ["callout", channel, rng.choice((None, *HOSTS[channel])), rng.choice((None, self.now() - 60.0))]]
        if ask is not None:
            requests.append(["answer before", ask["id"], self.programme(channel), self.now()])
            requests.append(["hands back", channel, ask["thread_id"], ask["id"], None, self.now()])
        return requests

    def changes_programme(self, channel: str) -> list[Request]:
        self.programmes[channel] = f"{channel}-{self.rng.randrange(1, 4)}"
        now = self.now()
        return [["withdraw before", channel, now - self.rng.choice((0.0, 0.0, 30.0)), now],
                ["leave floor", channel, self.programmes[channel]]]

    def closes(self, channel: str) -> list[Request]:
        return [*(["close the talk", channel, "channel_closed", self.now()] for _ in range(2)),
                self.remember(f"stopped_at:{channel}", repr(self.now()))]

    def step(self) -> list[Request]:
        rng, channel = self.rng, self.channel()
        kinds: tuple[tuple[int, Callable[[], list[Request]]], ...] = (
            (14, self.asks_somebody),
            (1, self.asks_wrongly),
            (14, self.decided),
            (24, lambda: self.played(channel)),
            (3, self.dropped),
            (2, self.loose),
            (3, self.offers),
            (4, self.sources),
            (5, self.invited),
            (3, lambda: [["expire questions", channel, self.cutoff(), self.now()]]),
            (2, lambda: [["withdraw unheard", self.now() + rng.choice((0.0, WEEK))]]),
            (2, lambda: self.changes_programme(channel)),
            (1, lambda: self.closes(channel)),
            (6, lambda: self.looks_at_open_questions(channel)),
            (5, lambda: self.looks_at_the_floor(channel)),
            (6, self.looks_at_a_piece),
            (8, lambda: self.looks_at_the_talk(channel)),
            (4, lambda: [self.looks_early(channel, rng.choice(HOSTS[channel]), None)]),
            *((3, scene) for scene in (
                self.talks, self.set_back, self.answered_first, self.asks_over_a_song, self.sings, self.builds,
                self.early)),
        )
        return rng.choices([requests for _, requests in kinds], [weight for weight, _ in kinds])[0]()


if __name__ == "__main__":
    unittest.main()
