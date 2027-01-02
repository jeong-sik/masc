"""The OCaml station keeps the scripts and what editors make of them as the Python station does.

As in test_radio_store_in_ocaml.py, radio-store-driver and script_desk.py do the
same random work in a folder each, and must answer alike and leave the same rows.
The programme, the rules for wording, the speech and the queue are not in OCaml
yet, so the Python desk is told that they agree, and SQL plays the queue.
"""

from __future__ import annotations

import asyncio
from dataclasses import replace
from collections.abc import Callable, Iterator
import json
from pathlib import Path
import random
import shutil
import sqlite3
import sys
import tempfile
import time
from types import SimpleNamespace
import unittest
from unittest.mock import patch

sys.path.insert(0, str(Path(__file__).resolve().parent))
sys.path.insert(0, str(Path(__file__).resolve().parents[1]))
sys.path.insert(0, str(Path(__file__).resolve().parents[1] / "radio"))

import test_radio_news_in_ocaml as news  # noqa: E402
import test_radio_panel_in_ocaml as panel  # noqa: E402
import test_radio_report_excerpt as excerpts  # noqa: E402
import test_radio_store_in_ocaml as records  # noqa: E402
from inputs import SpeechUnavailable  # noqa: E402
from models import PlaybackMode, PresenterReview, SegmentStatus, SignalKind, TrackSource, binding_id, identity  # noqa: E402
from patchbay_signal import event_id  # noqa: E402
from radio_mcp import frame_bytes, response  # noqa: E402
from radio_script_desk_case import EDITOR, ScriptDeskCase  # noqa: E402
from script_desk import Approval, DeliveryState, ScriptDesk, State, Verdict  # noqa: E402
from worker import HostQuestions  # noqa: E402

FOLDERS = 24
STEPS = 170
INSTALLATION = "radio-1"
EDITORS = ("ed", "ed", "ed", "eve")
GUESTS = panel.GUESTS
WORDS = ("밤이 깊었습니다.", "A \"quiet\" song.", "Next: 비.", "C:\\radio", "다시 인사드려요.")
SONGS = (("youtube", "abcdefghij0", 180), ("youtube", "abcdefghij1", 200),
         ("spotify", "spotify:track:0123456789abcdefghijAB", 240), ("vault", "vault:" + "ab" * 32, 95))
WAITS = "('in_review', 'changes_requested')"
KEEP = object()

type Request = records.Request
type Copy = dict[str, object]
sql = panel.sql


def cited(copy: Copy) -> bool:
    item = copy.get("newsroom")
    return bool(copy.get("panel_report") or copy.get("script_sources")
                or (isinstance(item, dict) and item.get("edition")))


def plain(copy: Copy) -> Copy:
    """Without what is null in one of the two and missing in the other, which mean the same to both."""
    kept = {key: value for key, value in copy.items() if not (key == "music_offer" and value is None)}
    if isinstance(reply := kept.get("panel_reply"), dict) and reply.get("backchannel") is None:
        kept["panel_reply"] = {key: value for key, value in reply.items() if key != "backchannel"}
    return kept


def version_row(row: sqlite3.Row | dict) -> dict[str, object]:
    review = row["decision"] and [row["reviewer"], row["decision"], row["feedback"], row["suggestion"],
                                  row["reviewed_at"]]
    return {"revision": row["revision"], "copy": json.loads(row["copy_json"]), "submitted": row["submitted_at"],
            "event": row["review_event_id"], "beside": row["review_ask_id"], "review": review}


class Desk(ScriptDesk):
    """The desk as far as the records say what it does."""

    def __init__(self, station: Station) -> None:
        self.now = 0.0
        self.offered: object = KEEP
        settings = SimpleNamespace(
            recover_unread_reviews=False, speech_retry_seconds=1.0, timed_minutes=False,
            is_participant=lambda _: True, channel=lambda _: None)
        air = SimpleNamespace(
            store=station.store, clock=lambda: self.now, wired_outputs=set(),
            config=SimpleNamespace(station=settings, last_error=None),
            briefs=SimpleNamespace(current_excerpt=lambda *_: {"prepared_by": "somebody"}))
        super().__init__(air, INSTALLATION)

    def _stale_reason(self, *_: object, **__: object) -> None:
        return None

    def _current(self, *_: object, **__: object) -> bool:
        return True

    def _queue_reason(self, *_: object, **__: object) -> None:
        return None

    def _next_start(self, _: str, now: float) -> float:
        return now

    def _news_item(self, source: dict, *_: object, **__: object) -> dict:
        return source

    def _needs_panel_feedback(self, *_: object) -> bool:
        return False

    def _music_origin(self, _: object, copy: Copy, __: float) -> object:
        return copy.get("music_offer") if self.offered is KEEP or not copy.get("recording") else self.offered

    @staticmethod
    def _fits_voice(*_: object, **__: object) -> bool:
        return True

    @staticmethod
    def _fits_offer(*_: object) -> bool:
        return True

    def _check_request(self, _: str) -> None:
        return None

    def _wake_next(self, _: str, __: float) -> None:
        return None

    def _retire_calls(self, *_: object) -> None:
        return None

    async def _record(self, *_: object, **__: object) -> None:
        raise SpeechUnavailable("Nobody speaks in this test")


class Station(news.Station, panel.Station):
    """The Python store and its desk, asked as presenters, editors and the playout ask them."""

    def __init__(self, folder: Path) -> None:
        super().__init__(folder)
        self.desk = Desk(self)
        # Without the queue, which can have a song that no script brought.
        self.bare = Desk(self)
        self.bare.store = SimpleNamespace(db=self.store.db, mode=lambda: PlaybackMode.LIVE,
                                          queued_song=lambda *_, **__: None)

    def script(self, name: str) -> dict[str, object] | None:
        rows = self.store.db.execute(
            """SELECT s.*, v.*, (SELECT f.submitted_at FROM radio_script_versions f
                                 WHERE f.script_id=s.script_id AND f.revision=1) AS first_at
               FROM radio_scripts s JOIN radio_script_versions v USING(script_id, revision)
               WHERE s.script_id=?""", (name,)).fetchall()
        return {
            "id": name, "channel": rows[0]["channel"], "author": rows[0]["author"], "programme": rows[0]["programme"],
            "state": rows[0]["state"], "context": json.loads(rows[0]["context_json"]),
            "reason": rows[0]["cancellation_reason"], "first": rows[0]["first_at"], "version": version_row(rows[0]),
            "voice": rows[0]["voice_segment_id"], "song": rows[0]["track_segment_id"]} if rows else None

    def request(self, request: Request) -> object:
        store, desk = self.store, self.desk
        match request:
            case ["script", str() as name, str() as channel, str() as author, str() as programme, dict() as context,
                  dict() as copy, float() as at]:
                # As submit and submit_reply.
                with store.transaction():
                    store.db.execute(
                        "INSERT INTO radio_scripts(script_id, channel, author, programme, context_json, revision, state)"
                        " VALUES(?, ?, ?, ?, ?, 1, ?)",
                        (name, channel, author, programme, json.dumps(context), State.REVIEW))
                    desk._version(name, 1, copy, at)
                return self.script(name)
            case ["rewrite", str() as name, int() as revision, dict() as copy, float() as at]:
                # As revise.
                with store.transaction():
                    desk._pending(name, revision, State.CHANGES, at)
                    desk._version(name, revision + 1, copy, at)
                    store.db.execute("UPDATE radio_scripts SET state=?, revision=? WHERE script_id=?",
                                     (State.REVIEW, revision + 1, name))
                return self.script(name)
            case ["verdict", str() as name, int() as revision, list() as said, str() as by, str() as event,
                  float() as at]:
                return self.decided(name, revision, said, by, event, at)
            case ["recorded", str() as name, int() as revision, str() as voice, song, offered, float() as at]:
                return self.recorded(name, revision, voice, panel.optional(song), offered, at)
            case ["give up", str() as name, str() as reason, float() as at]:
                desk.now, row = at, desk._get(name)
                queued = desk._queued(row["voice_segment_id"]) if row["state"] == State.QUEUED else None
                if row["state"] == State.CANCELLED or queued is not None and queued["started_at"] is not None:
                    return False
                with store.transaction():
                    desk._withdraw(row, reason)
                return True
            case ["stop scripts", str() as channel, str() as reason, float() as at]:
                # As cancel_channel_queue, which takes the pieces off the queue too.
                desk.now = at
                with store.transaction():
                    for row in store.db.execute(
                            """SELECT s.script_id FROM radio_scripts s LEFT JOIN segments v ON v.id=s.voice_segment_id
                               WHERE s.channel=? AND (s.state IN (?, ?)
                                 OR (s.state=? AND v.status=? AND v.started_at IS NULL))""",
                            (channel, State.REVIEW, State.CHANGES, State.QUEUED, SegmentStatus.QUEUED)).fetchall():
                        desk._withdraw(row, reason)
                return None
            case ["to the editor", str() as name, str(), instead_of, float() as at]:
                with store.transaction():
                    row = desk._get(name)
                    desk._signal(row, SignalKind.SCRIPT_REVIEW, at, replaces=panel.optional(instead_of))
                key = f"{name}:{row['revision']}"
                return store._signal_id("script_review", SignalKind.SCRIPT_REVIEW,
                                        identity(key, instead_of) if instead_of else key)
            case ["again to the editor", str() as name, str(), int() as revision, str() as message, float() as at]:
                desk.now = at
                desk.redispatch(None, name, revision, message)
                return None
            case _:
                return self.look(request)

    def decided(self, name: str, revision: int, said: list, by: str, event: str, at: float) -> None:
        desk = self.desk
        desk.now = at
        match said:
            case ["accepts", feedback, bool() as checked]:
                verdict, suggestion, copy = Verdict.APPROVE, None, json.loads(desk._get(name)["copy_json"])
            case [_, bool() as other_song, feedback, suggestion]:
                verdict, copy = Verdict.RESELECT if other_song else Verdict.REVISE, {}
                checked = False
            case _:
                raise AssertionError(said)
        asyncio.run(desk.review(
            by, name, revision, verdict, panel.optional(feedback), panel.optional(suggestion), event, lambda: None,
            verified_excerpt_id=copy.get("excerpt_id"), verified_source=checked))

    def recorded(self, name: str, revision: int, voice: str, song: str | None, offered: object, at: float) -> None:
        store, desk = self.store, self.desk
        row = desk._get(name)
        if not desk._awaiting_recording(row):
            raise ValueError("The station records what an editor has accepted")
        piece = store.get_segment(song) if song else None
        track = {"id": song, "track": store.get_track(piece["track_id"]), "text": piece["text"]} if piece else None
        desk.offered = KEEP if offered is False else offered
        approval = Approval.saved(desk._recording_approval(row))
        if approval is None or approval.revision != revision:
            raise ValueError("The recorded revision must still be approved")
        try:
            with store.transaction():
                desk.commit(approval, store.get_segment(voice) or {}, track, at)
        finally:
            desk.offered = KEEP

    def look(self, request: Request) -> object:
        store, desk = self.store, self.desk
        match request:
            case ["script now", str() as name]:
                found = self.script(name)
                if found is None:
                    return None
                row = desk._get(name)
                message = desk._delivery(row)
                return {"script": found, "readable": desk._summary(row)["next_for_review"],
                        "message": message and [message["delivery_id"], message["status"].value]}
            case ["may still help", str() as name, float() as until]:
                message = desk._delivery({"script_id": name}, until=until)
                return bool(message and message["status"] in (DeliveryState.PENDING, DeliveryState.RETAINED))
            case ["outstanding", str() as channel, programme, author]:
                there = desk.list(panel.optional(author), script_id=None, channel=channel, file_ready=lambda *_: False)
                rows = [desk._get(item["script_id"]) for item in there["scripts"]]
                presenters = desk._host_copies(channel, programme=panel.optional(programme),
                                               host=panel.optional(author))
                return [[row["script_id"] for row in rows if programme in (None, row["programme"])],
                        [row["script_id"] for row in presenters]]
            case ["line", str() as programme]:
                rows = store.db.execute(
                    """SELECT s.script_id, s.programme, s.state, v.copy_json, v.decision, v.review_event_id
                       FROM radio_scripts s JOIN radio_script_versions v USING(script_id, revision)
                       WHERE s.programme=? AND (s.state='in_review' OR s.state='changes_requested'
                                                AND v.decision IS NOT NULL) ORDER BY s.rowid""", (programme,)).fetchall()
                return [row["script_id"] for row in desk._in_line(rows)]
            case ["script channels"]:
                return sorted(desk.pending_channels())
            case ["to record", str() as channel]:
                return [row["script_id"] for row in desk._unrecorded(channel)]
            case ["latest words", str() as channel, str() as author]:
                key = desk.host_call_key(channel, author, "")
                return key.split(":")[1] if key else None
            case ["versions", str() as name, before, int() as most]:
                rows = store.db.execute(
                    "SELECT * FROM radio_script_versions WHERE script_id=? AND revision<? ORDER BY revision DESC LIMIT ?",
                    (name, 1000 if before is None else before, most))
                return [version_row(row) for row in rows]
            case ["all scripts", channel, author, before, int() as most]:
                there = desk.list(panel.optional(author), script_id=None, channel=panel.optional(channel),
                                  include_closed=True, before=panel.optional(before), file_ready=lambda *_: False)
                return [item["script_id"] for item in there["scripts"][:most]]
            case ["songs kept", str() as channel]:
                return sorted(desk.pending_tracks(channel, 0.0))
            case ["requests kept", str() as channel, only, bool() as open_only, since, bool() as stand_in]:
                return sorted(desk.reserved_requests(
                    channel, 0.0, only=panel.optional(only), include_queued=not open_only,
                    submitted_since=panel.instant(since), for_fill=stand_in))
            case ["next song kept", str() as channel, but, bool() as stand_in, bool() as for_request]:
                return self.bare.next_song_reserved(channel, replacing_script=panel.optional(but), for_fill=stand_in,
                                                    for_request=for_request)
            case ["queued song", str() as channel, bool() as station_songs, bool() as for_request]:
                return store.queued_song(channel, station_songs=station_songs, requested_only=for_request)
            case ["script of story", str() as story]:
                row = desk._news_reservation(story)
                return row and row["script_id"]
            case ["script of piece", str() as piece]:
                row = desk._queued(piece)
                return [row and row["script_id"], desk.needs_previous_song(piece)]
            case ["questions waiting"]:
                return [[guest, line["id"]] for guest, line in desk.queued_questions()]
            case ["news waits", str() as channel, reader]:
                return [store.has_queued_news(channel), store.only_queued_bulletins(channel, panel.optional(reader))]
            case ["brought", str() as event]:
                # As _delivered_copy.
                row = store.db.execute(
                    """SELECT s.script_id FROM radio_script_versions v JOIN radio_scripts s USING(script_id, revision)
                       WHERE v.review_event_id=?""", (event,)).fetchone()
                return row and row["script_id"]
            case ["brought back", str(), str() as event, str() as author]:
                return desk._author_result(author, event)
            case ["first question", str() as channel, str() as thread]:
                row = desk._opening_report(channel, thread)
                return row and [row["started_at"] is not None, desk.thread_report(channel, thread)]
            case ["was accepted", str() as ask, str() as piece]:
                line = store.get_segment(piece)
                if line is None:
                    raise ValueError("no such piece")
                return bool(desk.approved_reply(self.ask(ask), line))
            case ["last answer", str() as ask, str() as reader, float() as now]:
                last = desk.last_reply_review(self.ask(ask), reader, now)
                return last and [last["voice_segment_id"], last["aired_text"], last["feedback"]]
            case ["correction", str() as channel, str() as author, str() as programme, [str() as scope, start],
                  float() as now]:
                within = {"since": start} if scope == "since" else {"guest_thread": start}
                last = desk.last_script_edit(channel, author, programme, now, **within)
                return last and [last["script_id"], last["revision"], last["aired_text"], last["feedback"]]
            case _:
                return super().request(request)


def comparable(request: Request, said: dict[str, object]) -> dict[str, object]:
    """Without the wording of a refusal, and with the copies as both write them."""
    if "refused" in said:
        return {"refused": True}
    match request[0], said["ok"]:
        case "questions waiting", list() as there:
            return {"ok": sorted(there)}
        case ("script" | "rewrite"), dict() as script:
            return {"ok": without_nulls(script)}
        case "script now", {"script": dict() as script, **others}:
            return {"ok": {**others, "script": without_nulls(script)}}
        case "versions", list() as versions:
            return {"ok": [{**version, "copy": plain(version["copy"])} for version in versions]}
        case _:
            return said


def without_nulls(script: dict) -> dict[str, object]:
    return {**script, "version": {**script["version"], "copy": plain(script["version"]["copy"])}}


def rows(path: Path) -> dict[str, list[str]]:
    """Every row. A copy counts for what it says, not for the order of its keys."""
    there = records.rows(path)
    versions = [json.loads(row) for row in there["radio_script_versions"]]
    return {**there, "radio_script_versions": sorted(
        json.dumps({**row, "copy_json": plain(json.loads(row["copy_json"]))}, sort_keys=True) for row in versions)}


@unittest.skipUnless(shutil.which(records.PROGRAM), f"{records.PROGRAM} is not built")
class ScriptsInOcaml(unittest.TestCase):
    def setUp(self) -> None:
        folder = tempfile.TemporaryDirectory()
        self.addCleanup(folder.cleanup)
        self.folder = Path(folder.name).resolve()

    def test_another_invited_editor_can_decide_but_cannot_reuse_the_old_attempt(self) -> None:
        station = Station(self.folder / "editors")
        self.addCleanup(station.store.close)
        name = identity("script", 1)
        event = Work.event(name, 1)
        copy = {"text": "한 번 더", "track_id": None, "listen_for": None, "ask_guest": None,
                "question": None, "thread_id": None, "request_id": None, "recording": None}
        at = float(panel.DAWN)
        requests = [
            ["script", name, "main", "host", "evening", {}, copy, at],
            ["to the editor", name, INSTALLATION, None, at + 1],
            ["verdict", name, 1, ["accepts", "첫 검토", False], "ed", event, at + 2],
            ["verdict", name, 1, ["accepts", None, False], "eve", event, at + 3],
            ["verdict", name, 1, ["accepts", "다시 확인", False], "eve", event, at + 4],
        ]
        desk = station.desk
        first = None
        for index, (request, native) in enumerate(zip(
                requests, records.ask(self.folder / "native-editors", requests), strict=True)):
            result = station.answer(request)
            self.assertIn("ok", result, (request, result))
            self.assertEqual(comparable(request, native), comparable(request, result))
            if index == 2:
                first = Approval.saved(desk._recording_approval(desk._get(name)))
                self.assertIsNotNone(first)
            if index == 3:
                self.assertEqual(desk.check_approval(first, at + 3)["reviewer"], "ed")
        with self.assertRaises(ValueError):
            desk.check_approval(first, at + 5)
        latest = Approval.saved(desk._recording_approval(desk._get(name)))
        self.assertIsNotNone(latest)
        self.assertEqual(desk.check_approval(latest, at + 5)["feedback"], "다시 확인")
        self.assertEqual(rows(self.folder / "native-editors/radio.sqlite3"), rows(self.folder / "editors/radio.sqlite3"))

    def test_the_same_work_leaves_the_same_scripts(self) -> None:
        rng = random.Random(63_200)
        done: dict[str, int] = {}
        for folder in range(FOLDERS):
            ours, theirs = self.folder / f"ocaml-{folder}", self.folder / f"python-{folder}"
            requests, expected = Work(rng).done_by_python(theirs)
            for request, wanted, said in zip(requests, expected, records.ask(ours, requests), strict=True):
                with self.subTest(folder=folder, request=request, python=wanted.get("refused"),
                                  ocaml=said.get("refused")):
                    self.assertEqual(comparable(request, said), comparable(request, wanted))
                for answer in answers_of(request, wanted):
                    done[answer] = done.get(answer, 0) + 1
            self.assertEqual(rows(ours / "radio.sqlite3"), rows(theirs / "radio.sqlite3"), folder)
        # The comparison means something only while the work is done and finds something.
        self.assertGreater(done.get("private source stored", 0), 10)
        self.assertGreater(done.get("private source with invitation", 0), 10)
        self.assertGreater(min(done.values()), 10, done)


ASKED_ELSEWHERE = ("run", "ask", "decide", "post", "claim", "delivered", "refused", "note song", "after song",
                   "withdraw before", "leave floor")


def answers_of(request: Request, wanted: dict[str, object]) -> Iterator[str]:
    """Which answers of a request the work has brought about."""
    kind, said = str(request[0]), wanted.get("ok")
    if kind in ASKED_ELSEWHERE:
        return
    if kind == "script" and "refused" not in wanted and "script_sources" in request[6]:
        yield "private source stored"
        if request[6].get("ask_guest"):
            yield "private source with invitation"
    match said:
        case _ if "refused" in wanted:
            yield f"{kind}: refused"
        case bool():
            yield f"{kind}: {said}"
        case {"script": {"state": state}, "readable": readable, "message": message}:
            yield f"{kind}: {state}"
            yield f"{kind}: readable {readable}"
            yield f"{kind}: message {message and message[1]}"
        case [bool(), *_] if kind != "first question":
            for part in said:
                yield f"{kind}: {part}"
        case [bool() as heard, report]:
            yield f"{kind}: heard {heard}"
            yield f"{kind}: report {report is not None}"
        case [name, bool() as follows]:
            yield f"{kind}: {name is not None}, {follows}"
        case _:
            yield f"{kind}: {'some' if said else 'none'}"


class Work(panel.Work):
    """Presenters, guests and readers of news write, two editors decide, and much goes wrong."""

    def __init__(self, rng: random.Random) -> None:
        super().__init__(rng)
        self.written = 0

    def done_by_python(self, folder: Path) -> tuple[list[Request], list[dict[str, object]]]:
        self.station = Station(folder)
        requests: list[Request] = []
        answers: list[dict[str, object]] = []
        try:
            for step in range(STEPS):
                self.clock += self.rng.choice((0.25, 1.0, 5.0, 20.0, 40.0, -3.0))
                for request in self.catalog() if step == 0 else self.step():
                    requests.append(request)
                    answer = self.station.answer(request)
                    answers.append(json.loads(json.dumps(answer)))
                    # Replay a late invitation at the same instant, before recording.
                    # Keep the random draws and the station clock unchanged.
                    match request, answer:
                        case ["verdict", name, _, ["accepts", *_], _, _, at], {"ok": _}:
                            retry = ["to the editor", name, INSTALLATION, None, at]
                            refused = self.station.answer(retry)
                            if "refused" not in refused:
                                raise AssertionError(f"An approved script was invited again: {name}")
                            requests.append(retry)
                            answers.append(refused)
        finally:
            self.station.store.close()
        return requests, answers

    # -- What there is. --

    def catalog(self) -> list[Request]:
        return [*self.song_of_the_catalog(),
                *(["run", "INSERT INTO tracks(id, source, artist, title, seconds, added_at) "
                          f"VALUES({sql(name)}, {sql(source)}, 'A', 'B', {seconds}, {panel.DAWN})"]
                  for source, name, seconds in SONGS)]

    def new_name(self) -> str:
        self.written += 1
        return identity("script", self.written)

    def script(self, where: str = "1") -> sqlite3.Row | None:
        """One of the last scripts."""
        found = self.there(
            "SELECT s.*, v.copy_json, v.review_event_id, v.decision, v.reviewer FROM radio_scripts s "
            f"JOIN radio_script_versions v USING(script_id, revision) WHERE {where} ORDER BY s.rowid DESC LIMIT 8")
        return self.rng.choice(found) if found else None

    def in_turn(self, where: str) -> sqlite3.Row | None:
        """Mostly the first of its programme that is not through."""
        first = ("s.rowid = (SELECT min(o.rowid) FROM radio_scripts o WHERE o.programme = s.programme "
                 f"AND o.state IN {WAITS})")
        return self.script(f"{where} AND {first}" if self.rng.random() < 0.9 else where)

    def script_name(self) -> str:
        row = self.script() if self.rng.random() < 0.97 else None
        return str(row["script_id"]) if row else identity("no such script")

    @staticmethod
    def message(name: str, revision: int, binding: str = "script_review",
                kind: SignalKind = SignalKind.SCRIPT_REVIEW) -> str:
        return panel.signals.RadioStore._signal_id(binding, kind, f"{name}:{revision}")

    @classmethod
    def event(cls, name: str, revision: int) -> str:
        """What the editor receives with the invitation for this revision."""
        return event_id(INSTALLATION, "script_review", cls.message(name, revision))

    # -- What the scripts say. --

    def with_song(self) -> Copy:
        rng, (source, name, seconds) = self.rng, self.rng.choice(SONGS)
        song: Copy = {
            "track_id": name, "listen_for": rng.choice((None, "the drums", "가사")),
            "recording": {"id": name, "source": source, "artist": "A", "title": "B", "seconds": seconds}}
        if rng.random() < 0.3:
            song["allow_station_music"] = rng.random() < 0.5
        if rng.random() < 0.2:
            song["break_note"] = "쉬어 갈 자리"
        if rng.random() < 0.3:
            song["music_offer"] = self.offer()
        return song

    def offer(self) -> dict[str, object]:
        curators = self.rng.sample(("cue", "kim"), self.rng.choice((1, 2)))
        return {"proposals": [{"edition": f"edition-{name}", "curator": name} for name in curators],
                "deadline": int(panel.DAWN) + self.rng.randrange(9)}

    def presents(self, **more: object) -> Copy:
        rng = self.rng
        copy: Copy = {"text": rng.choice(WORDS), "track_id": None, "listen_for": None, "ask_guest": None,
                      "question": None, "thread_id": None, "request_id": None, "recording": None}
        if rng.random() < 0.6:
            copy.update(self.with_song())
        if rng.random() < 0.35:
            copy["request_id"] = f"request-{rng.randrange(4)}"
        for key, chance, value in (
                ("previous_segment_id", 0.3, "piece-1"), ("excerpt_id", 0.1, "excerpt-1"),
                ("panel_reply_id", 0.1, "a1"), ("repeat_of_ask_id", 0.1, "a2"), ("self_review", 0.1, {
                    "voice_segment_id": "piece-1", "observation": "말이 빨랐다", "change": "천천히"})):
            if rng.random() < chance:
                copy[key] = value
        return {**copy, **more}

    def sources(self) -> list[Copy]:
        """What a presenter read, in one place or in two."""
        facts = (("https://example.org/bus", "평일 막차는 여덟 시"), ("https://example.org/holidays", "휴일에는 쉰다"))
        return [{"publisher": "교통공사", "checked_on": "2027-01-15", "url": url, "fact": fact}
                for url, fact in facts[:self.rng.choice((1, 2))]]

    def invites(self, channel: str) -> Copy:
        rng = self.rng
        copy = self.presents(ask_guest=rng.choice(GUESTS), question=rng.choice((None, *panel.PROMPTS)),
                             thread_id=self.thread(channel))
        reference = rng.random()
        if reference < 0.4:
            copy["panel_report"] = {"publisher": "연합뉴스", "published_on": "2027-01-15",
                                    "url": "https://example.com/a", "fact": "눈이 온다"}
        if 0.2 < reference < 0.6:
            copy["script_sources"] = self.sources()
        return copy

    def replies(self, ask: sqlite3.Row | dict) -> Copy:
        rng = self.rng
        copy: Copy = {
            "text": rng.choice(WORDS), "track_id": None, "recording": None, "listen_for": None, "ask_guest": None,
            "request_id": None, "thread_id": ask["thread_id"], "panel_reply": {
                "ask_id": ask["id"], "callout_guest": rng.choice((None, *GUESTS)),
                "backchannel": rng.choice((None, {"text": "음", "at_ms": 800})),
                "share_for_review": rng.random() < 0.5, "sources": rng.choice(([], ["piece-1", "piece-2"]))}}
        if rng.random() < 0.1:
            copy["self_review"] = {"voice_segment_id": "piece-1", "observation": "길었다", "change": "짧게"}
        return copy

    def reads(self, channel: str) -> tuple[list[Request], Copy]:
        """A story of the desk that no other script reads now, or one that only the script has."""
        rng = self.rng
        about: dict[str, object] = {"channel": channel, "title": "소식", "kind": rng.choice(("bulletin", "pitch")),
                                    "author": rng.choice(("cho", "cho", "eve")), "priority": rng.randint(1, 5)}
        requests: list[Request] = []
        if rng.random() < 0.3:
            about["created_at"] = self.now()
        else:
            free = self.there(
                "SELECT id FROM newsroom_items n WHERE NOT EXISTS (SELECT 1 FROM radio_scripts s JOIN "
                "radio_script_versions v USING(script_id, revision) LEFT JOIN segments p ON p.id = s.voice_segment_id "
                f"WHERE json_extract(v.copy_json, '$.newsroom.id') = n.id AND (s.state IN {WAITS} OR p.status = 'queued'))")
            if free and rng.random() < 0.5:
                about["id"] = rng.choice(free)["id"]
            else:
                about["id"] = f"story-{self.new_name()[:8]}"
                requests.append([
                    "run", "INSERT INTO newsroom_items(id, channel, kind, author, title, body, status, created_at, "
                           f"updated_at) VALUES({sql(str(about['id']))}, {sql(channel)}, {sql(str(about['kind']))}, "
                           f"{sql(str(about['author']))}, '소식', '본문', 'approved', {self.now()!r}, {self.now()!r})"])
            if rng.random() < 0.5:
                about["edition"] = "edition-1"
        return requests, {"text": rng.choice(WORDS), "track_id": None, "listen_for": None, "request_id": None,
                          "ask_guest": None, "question": None, "newsroom": about, "recording": None}

    # -- One thing after another. --

    def handed_in(self, name: str, channel: str, author: str, programme: str, copy: Copy) -> list[Request]:
        context = {"title": "밤 \"인사\"", "at": 1.5, "hosts": [author]}
        return [["script", name, channel, author, programme, self.rng.choice(({}, context)), copy, self.now()],
                *self.invited_to(name)]

    def invited_to(self, name: str) -> list[Request]:
        """An editor is asked at once, when nothing is wrong."""
        return [["to the editor", name, INSTALLATION, None, self.now()]] if self.rng.random() < 0.8 else []

    def writes(self) -> list[Request]:
        rng, channel = self.rng, self.channel()
        programme = self.programmes[channel]
        match rng.choice(("song", "song", "guest", "answer", "answer", "news")):
            case "song":
                return self.handed_in(self.new_name(), channel, rng.choice(panel.HOSTS[channel]), programme,
                                      self.presents())
            case "guest":
                return self.handed_in(self.new_name(), channel, rng.choice(panel.HOSTS[channel]), programme,
                                      self.invites(channel))
            case "answer":
                asks = self.there("SELECT * FROM panel_asks a WHERE a.state = 'open' AND a.reply_review_id IS NOT NULL "
                                  "AND NOT EXISTS (SELECT 1 FROM radio_scripts s WHERE s.script_id = a.reply_review_id)")
                if not asks:
                    return []
                ask = rng.choice(asks)
                return self.handed_in(ask["reply_review_id"], ask["channel"], ask["guest"],
                                      self.programmes[ask["channel"]], self.replies(ask))
            case _:
                requests, copy = self.reads(channel)
                return [*requests, *self.handed_in(self.new_name(), channel, "ben.b", programme, copy)]

    def judges(self) -> list[Request]:
        """An editor decides, sometimes on what is not theirs to decide."""
        rng, row = self.rng, self.in_turn("s.state = 'in_review'" if self.rng.random() < 0.9 else "1")
        if row is None or "text" not in (copy := json.loads(row["copy_json"])):
            return []
        name, revision = row["script_id"], row["revision"]
        by, event = rng.choice(EDITORS), row["review_event_id"] or "webhook:none"
        if rng.random() < 0.15:
            by = copy["newsroom"]["author"] if "newsroom" in copy else row["author"]
        if rng.random() < 0.05:
            event = "webhook:none"
        checked = cited(copy)
        said: list[object] = ["accepts", "근거 확인" if checked else rng.choice((None, "좋아요")), checked]
        if rng.random() < 0.45:
            said = ["wants", rng.random() < 0.4, "더 짧게", rng.choice((None, "짧은 말"))]
        return [["verdict", name, revision - int(rng.random() < 0.05), said, by, event, self.now()]]

    def rewrites(self) -> list[Request]:
        rng, row = self.rng, self.in_turn("s.state = 'changes_requested'" if self.rng.random() < 0.9 else "1")
        if row is None:
            return []
        copy = json.loads(row["copy_json"])
        if "newsroom" in copy or "panel_reply" in copy:
            if "text" not in copy:
                return []
            copy["text"] = rng.choice(WORDS)
        else:
            copy = self.invites(row["channel"]) if copy["ask_guest"] else self.presents()
        return [["rewrite", row["script_id"], row["revision"] - int(rng.random() < 0.05), copy, self.now()],
                *self.invited_to(row["script_id"])]

    def said(self, name: str, revision: int, channel: str, author: str, copy: Copy) -> tuple[list[Request], str]:
        """The accepted words are spoken and wait in the queue with what belongs to them."""
        rng, reply, thread, text = self.rng, copy.get("panel_reply"), copy.get("thread_id"), copy["text"]
        assert (thread is None or isinstance(thread, str)) and isinstance(text, str)
        request, voice = self.piece("voice", channel, author, thread, panel=isinstance(reply, dict))
        requests, song = [request, self.set(voice, text=text)], None
        if copy["recording"]:
            track, listen_for = copy["track_id"], copy["listen_for"]
            assert isinstance(track, str) and (listen_for is None or isinstance(listen_for, str))
            request, song = self.piece("track", channel, author, None, track=track)
            requests += [request, self.set(song, text=listen_for),
                         ["run", f"INSERT INTO track_intros VALUES({sql(song)}, {sql(voice)})"]]
        offered = rng.choice((False, False, None, self.offer())) if song else False
        requests.append(["recorded", name, revision, voice, song, offered, self.now()])
        if song:
            if request_id := copy.get("request_id"):
                requests.append(["run", "INSERT INTO listener_requests(id, channel, listener_name, query_text, "
                                        "reply_segment_id, created_at, updated_at) "
                                        f"VALUES({sql(str(request_id))}, {sql(channel)}, '청취자', '신청', {sql(song)}, 0, 0) "
                                        "ON CONFLICT(id) DO UPDATE SET channel = excluded.channel, "
                                        "reply_segment_id = excluded.reply_segment_id"])
            requests += self.songs_in_the_queue(channel)
        if isinstance(reply, dict):
            requests.append(["decide", reply["ask_id"], [
                "answers", voice, reply["callout_guest"], reply["share_for_review"]], self.now()])
        if guest := copy["ask_guest"]:
            self.asks += 1
            requests.append(["ask", f"a{self.asks}", voice, guest, copy["question"] or text, rng.random() < 0.8,
                             self.now()])
        news = copy.get("newsroom")
        if isinstance(news, dict) and "id" in news:
            requests.append(["run", f"UPDATE newsroom_items SET status = 'queued', aired_segment_id = {sql(voice)} "
                                    f"WHERE id = {sql(news['id'])}"])
        return requests, voice

    def records(self) -> list[Request]:
        accepted = "s.state = 'in_review' AND v.decision = 'approve'"
        row = self.in_turn(accepted if self.rng.random() < 0.75 else "s.state = 'changes_requested'")
        if row is None or "text" not in (copy := json.loads(row["copy_json"])):
            return []
        if row["state"] != "in_review":
            request, voice = self.piece("voice", row["channel"], row["author"], None)
            return [request, ["recorded", row["script_id"], row["revision"], voice, None, False, self.now()]]
        return self.said(row["script_id"], row["revision"], row["channel"], row["author"], copy)[0]

    def off_the_queue(self, name: str) -> Request:
        return ["run", "UPDATE segments SET status = 'cancelled' WHERE status = 'queued' AND id IN (SELECT "
                       "voice_segment_id FROM radio_scripts WHERE script_id = "
                       f"{sql(name)} UNION SELECT track_segment_id FROM radio_scripts WHERE script_id = {sql(name)})"]

    def gives_up(self) -> list[Request]:
        name = self.script_name() if self.rng.random() < 0.9 else identity("no such script")
        return [["give up", name, self.rng.choice(("withdrawn", "programme_changed")), self.now()],
                *([self.off_the_queue(name)] if self.rng.random() < 0.8 else [])]

    def stops(self, channel: str) -> list[Request]:
        return [["stop scripts", channel, "channel_stopped", self.now()],
                ["run", f"UPDATE segments SET status = 'cancelled' WHERE status = 'queued' AND channel = {sql(channel)}"]]

    # -- The messages about them. --

    def carried(self) -> list[Request]:
        """A message about a script arrives, or cannot."""
        rng = self.rng
        row = self.some("SELECT * FROM signals WHERE coalesce_key LIKE 'script:%' AND delivered_at IS NULL "
                        "AND terminal_error IS NULL")
        if row is None:
            return []
        event = event_id(INSTALLATION, row["binding"], row["id"])
        end: Request = (["delivered", row["id"], event, self.now()] if rng.random() < 0.7
                        else ["refused", row["id"], "nobody is there", self.now()])
        return [["claim", row["id"], bool(row["reserved"]), row["attempts"], json.loads(row["payload_json"])], end]

    def asks_again(self) -> list[Request]:
        rng = self.rng
        arrived = ("EXISTS (SELECT 1 FROM signals g WHERE g.coalesce_key = 'script:' || s.script_id "
                   "AND g.kind = 'radio_script_review' AND (g.delivered_at IS NOT NULL OR g.terminal_error IS NOT NULL))")
        row = self.in_turn("s.state = 'in_review' AND v.decision IS NULL AND " + arrived if rng.random() < 0.7 else "1")
        row = row or self.in_turn("s.state = 'in_review'")
        if row is None:
            return []
        last = self.there("SELECT id FROM signals WHERE coalesce_key = ? ORDER BY rowid DESC LIMIT 1",
                          f"script:{row['script_id']}")
        message = last[0]["id"] if last and rng.random() < 0.9 else identity("no such message")
        return [["again to the editor", row["script_id"], INSTALLATION, row["revision"] - int(rng.random() < 0.05),
                 message, self.now()]]

    # -- What seldom happens by itself. --

    def question(self, channel: str, host: str, thread: str) -> tuple[list[Request], str, str]:
        """Most of the answers go to an editor first."""
        requests, name, piece = super().question(channel, host, thread)
        requests[1][5] = self.rng.random() < 0.8
        return requests, name, piece

    def through(self, name: str, channel: str, author: str, copy: Copy, rewritten: bool) -> tuple[list[Request], str]:
        """From the first words to the queue, alone in its programme."""
        rng, programme = self.rng, f"{channel}-{name[:8]}"
        editor, news = rng.choice(EDITORS), copy.get("newsroom")
        if isinstance(news, dict):
            editor = "ed"
        requests: list[Request] = [["script", name, channel, author, programme, {}, copy, self.now()],
                                   ["to the editor", name, INSTALLATION, None, self.now()]]
        revision = 1
        if rewritten:
            copy = {**copy, "text": rng.choice(WORDS)}
            revision = 2
            other = bool(copy["recording"]) and not copy["request_id"] and rng.random() < 0.4
            requests += [["verdict", name, 1, ["wants", other, "더 짧게", rng.choice((None, "짧은 말"))], editor,
                          self.event(name, 1), self.now()],
                         ["rewrite", name, 1, copy, self.now()], ["to the editor", name, INSTALLATION, None, self.now()]]
        checked = cited(copy)
        note = "근거 확인" if checked else rng.choice((None, "좋아요"))
        event = self.event(name, revision)
        if checked:
            # Neither attempt may consume the grant or queue the recording.
            requests += [["verdict", name, revision, ["accepts", note, False], editor, event, self.now()],
                         ["verdict", name, revision, ["accepts", None, True], editor, event, self.now()]]
        requests.append(["verdict", name, revision, ["accepts", note, checked], editor, event, self.now()])
        if rng.random() < 0.3:
            requests.append(["verdict", name, revision, ["accepts", rng.choice((note, "더 좋아요")), checked],
                             rng.choice(EDITORS) if not news else "ed", event, self.now()])
        if rng.random() < 0.3:
            for stand_in in (False, True):
                requests += [["requests kept", channel, copy["request_id"], False, None, stand_in],
                             ["next song kept", channel, None, stand_in, rng.random() < 0.5]]
        spoken, voice = self.said(name, revision, channel, author, copy)
        return [*requests, *spoken], voice

    def corrected(self) -> list[Request]:
        """The words of a presenter are heard after somebody wanted them to be better."""
        rng, channel = self.rng, self.channel()
        author, name, before, copy = rng.choice(panel.HOSTS[channel]), self.new_name(), [], self.presents()
        if rng.random() < 0.2:
            before, copy = self.reads(channel)
        elif rng.random() < 0.5:
            copy["script_sources"] = self.sources()
        requests, voice = self.through(name, channel, author, copy, rng.random() < 0.7)
        requests = [*before, *requests, *self.heard(voice, channel)]
        start, ended = self.last_heard()
        if rng.random() < 0.15:
            requests.append(["run", f"UPDATE radio_scripts SET state = 'cancelled' WHERE script_id = {sql(name)}"])
        since = start + rng.choice((0.0, 0.0, -60.0, panel.APART))
        return [*requests, *self.looks_back(channel, author, ["since", since], ended)]

    def last_heard(self) -> tuple[float, float]:
        """When the piece of the last [heard] started and ended."""
        end = self.clock + self.instants * panel.APART
        return end - 10.0, end

    def looks_back(self, channel: str, author: str, scope: list[object], ended: float) -> list[Request]:
        """Also at the very instant at which the words end, and just before it."""
        at = self.rng.choice((self.now(), self.now(), ended, ended - panel.APART))
        return [["correction", channel, author, self.programme(channel), scope, at]]

    def conversation(self) -> list[Request]:
        """A guest answers with accepted words, and the presenter asks again."""
        rng, channel = self.rng, self.channel()
        host, thread = rng.choice(panel.HOSTS[channel]), self.thread(channel)
        requests, name, question = self.question(channel, host, thread)
        ask, guest = requests[1], str(requests[1][3])
        ask[5] = True
        requests += self.heard(question, channel)
        copy = self.replies({"id": name, "thread_id": thread})
        answered, reply = self.through(identity("review", name), channel, guest, copy, rng.random() < 0.6)
        requests += [*answered, ["was accepted", name, reply], ["was accepted", name, question]]
        if rng.random() < 0.15:
            requests += [["give up", identity("review", name), "withdrawn", self.now()], ["was accepted", name, reply]]
        requests += self.heard(reply, channel)
        start, ended = self.last_heard()
        if rng.random() < 0.6:
            requests.append(self.harm(name, reply, question))
        requests += [["was accepted", name, reply], *self.looks_back(channel, guest, ["in", thread], ended),
                     *self.looks_back(channel, guest, ["since", start], ended),
                     *self.looks_back(channel, host, ["in", thread], ended)]
        next_guest = guest if rng.random() < 0.7 else rng.choice(GUESTS)
        follow = self.presents(ask_guest=next_guest, question="그래서요?", thread_id=thread)
        author = host if rng.random() < 0.8 else rng.choice(panel.HOSTS[channel])
        invited, _ = self.through(self.new_name(), channel, author, follow, False)
        later = f"a{self.asks}"
        now = rng.choice((self.now(), self.now(), ended, ended - panel.APART))
        return [*requests, *invited, *(["last answer", later, reader, now] for reader in (guest, "ed", "eve"))]

    def harm(self, ask: str, reply: str, question: str) -> Request:
        """Something does not belong to the answer that an editor accepted."""
        rng, script = self.rng, sql(identity("review", ask))
        if rng.random() < 0.5:
            return self.set(reply, **rng.choice(({"text": "다른 말"}, {"text": None}, {"speaker": "cho"},
                                                 {"status": "skipped"})))
        if rng.random() < 0.3:
            return ["run", "UPDATE radio_script_versions SET copy_json = json_set(copy_json, '$.panel_reply.ask_id', 'a1') "
                           f"WHERE script_id = {script}"]
        change = rng.choice(("author = 'cho'", "channel = 'else'", f"voice_segment_id = {sql(question)}"))
        return ["run", f"UPDATE radio_scripts SET {change} WHERE script_id = {script}"]

    def sent_back_twice(self) -> list[Request]:
        """The author comes with an old message, after the words were sent back once more."""
        rng, channel, name = self.rng, self.channel(), self.new_name()
        author = rng.choice(panel.HOSTS[channel])
        binding = binding_id("script", author)
        requests: list[Request] = [["script", name, channel, author, f"{channel}-{name[:8]}", {}, self.presents(),
                                    self.now()]]
        old = event_id(INSTALLATION, binding, self.message(name, 1, binding, SignalKind.SCRIPT_CHANGES))
        for revision in (1, 2):
            told = self.message(name, revision, binding, SignalKind.SCRIPT_CHANGES)
            requests += [["to the editor", name, INSTALLATION, None, self.now()],
                         ["verdict", name, revision, ["wants", False, "다시", None], "ed", self.event(name, revision),
                          self.now()],
                         ["delivered", told, event_id(INSTALLATION, binding, told), self.now()],
                         ["brought back", INSTALLATION, old, author]]
            if revision == 1:
                requests.append(["rewrite", name, 1, self.presents(), self.now()])
        return requests

    def asked_twice(self) -> list[Request]:
        """The editor lost the first message, and decides with the second."""
        rng, channel, name = self.rng, self.channel(), self.new_name()
        first = self.message(name, 1)
        second = panel.signals.RadioStore._signal_id(
            "script_review", SignalKind.SCRIPT_REVIEW, identity(f"{name}:1", first))
        events = [event_id(INSTALLATION, "script_review", message) for message in (first, second)]
        end: Request = rng.choice((["delivered", first, events[0], self.now()],
                                   ["refused", first, "nobody is there", self.now()]))
        return [["script", name, channel, "ann", f"{channel}-{name[:8]}", {}, self.presents(), self.now()],
                ["to the editor", name, INSTALLATION, None, self.now()], end, ["script now", name],
                ["again to the editor", name, INSTALLATION, 1, first, self.now()], ["script now", name],
                *(["verdict", name, 1, ["accepts", None, False], "ed", event, self.now()] for event in events)]

    def only_news(self) -> list[Request]:
        """Everything is taken off the queue, and then only news waits."""
        rng, channel = self.rng, self.channel()
        requests = self.stops(channel)
        for reader in rng.sample(("ann", "ben.b"), rng.choice((1, 2))):
            before, copy = self.reads(channel)
            requests += [*before, *self.through(self.new_name(), channel, reader, copy, False)[0]]
        if rng.random() < 0.5:
            before, copy = self.reads(channel)
            request, piece = self.piece("voice", channel, "ben.b", None)
            news = copy["newsroom"]
            assert isinstance(news, dict)
            requests += [*before, request, ["run", f"UPDATE newsroom_items SET status = 'queued', aired_segment_id = "
                                                   f"{sql(piece)} WHERE id = {sql(news.get('id'))}"]]
        return [*requests, *(["news waits", channel, reader] for reader in (None, "ann", "ben.b"))]

    def reports(self) -> list[Request]:
        """A conversation opens with a report that the editor has checked."""
        rng, channel = self.rng, self.channel()
        thread = f"{channel}-new-{self.instants}"
        copy = {**self.invites(channel), "thread_id": thread}
        requests, voice = self.through(self.new_name(), channel, rng.choice(panel.HOSTS[channel]), copy, False)
        asks: list[Request] = [["first question", channel, thread]]
        return [*requests, *asks, *self.heard(voice, channel), *asks]

    # -- What the station looks at. --

    def looks_at_a_script(self) -> list[Request]:
        rng, name = self.rng, self.script_name()
        row = self.script()
        event = row["review_event_id"] if row and row["review_event_id"] and rng.random() < 0.9 else "webhook:none"
        last = self.there("SELECT next_attempt_at FROM signals WHERE coalesce_key = ? ORDER BY rowid DESC LIMIT 1",
                          f"script:{name}")
        due = last[0]["next_attempt_at"] if last else self.now()
        waits = self.script("s.state = 'changes_requested'")
        return [["script now", name], ["script now", waits["script_id"] if waits else name],
                *(["may still help", name, until] for until in (self.now() - 60.0, due, due + panel.APART)),
                ["versions", name, rng.choice((None, None, 1, 2)), rng.choice((1, 12))], ["brought", event]]

    def looks_at_the_messages(self) -> list[Request]:
        """The author comes with what a message about the script has brought."""
        rng = self.rng
        row = self.some("SELECT * FROM signals WHERE kind IN (?, ?) ORDER BY rowid DESC LIMIT 6",
                        SignalKind.SCRIPT_CHANGES, SignalKind.SCRIPT_QUEUED)
        if row is None:
            return []
        event = event_id(INSTALLATION, row["binding"], row["id"])
        author = next(name for name in ("ann", "ben.b", *GUESTS)
                      if row["binding"] in (binding_id("script", name), binding_id("panel", name)))
        return [["brought back", INSTALLATION, rng.choice((event, event, event, event, "webhook:none")),
                 rng.choice((author, author, author, author, "ann"))]]

    def looks_at_the_desk(self, channel: str) -> list[Request]:
        rng = self.rng
        programmes, authors = (None, None, self.programmes[channel]), (None, None, "ann", "ben.b", "dee")
        return [["outstanding", channel, rng.choice(programmes), rng.choice(authors)], ["script channels"],
                ["line", self.programmes[channel]],
                ["to record", channel], ["latest words", channel, rng.choice(("ann", "ben.b", "dee"))],
                ["all scripts", rng.choice((None, channel)), rng.choice(authors),
                 rng.choice((None, self.script_name())), rng.choice((3, 50))]]

    def songs_in_the_queue(self, channel: str) -> list[Request]:
        return [["queued song", channel, station_songs, for_request]
                for station_songs in (False, True) for for_request in (False, True)]

    def looks_at_the_reserves(self, channel: str) -> list[Request]:
        rng = self.rng
        there = self.script("json_type(v.copy_json, '$.newsroom.id') = 'text'")
        story = json.loads(there["copy_json"])["newsroom"]["id"] if there else "no such story"
        asked = self.some("SELECT v.submitted_at FROM radio_script_versions v JOIN radio_scripts s USING(script_id) "
                          "WHERE s.channel = ? AND json_type(v.copy_json, '$.request_id') = 'text' "
                          "ORDER BY v.rowid DESC LIMIT 4", channel)
        since = rng.choice((None, None, asked["submitted_at"] if asked else self.now() - 300.0))
        return [["songs kept", channel],
                ["requests kept", channel, rng.choice((None, None, "request-1")), rng.random() < 0.3,
                 since, rng.random() < 0.3],
                ["next song kept", channel, rng.choice((None, self.script_name())), rng.random() < 0.5,
                 rng.random() < 0.5],
                *self.songs_in_the_queue(channel), ["script of story", story], ["questions waiting"],
                ["script of piece", self.piece_name("kind IN ('voice', 'track')")],
                ["news waits", channel, rng.choice((None, "ben.b", "ann"))]]

    def step(self) -> list[Request]:
        rng, channel = self.rng, self.channel()
        kinds: tuple[tuple[int, Callable[[], list[Request]]], ...] = (
            (16, self.writes), (20, self.judges), (10, self.rewrites), (14, self.records), (4, self.gives_up),
            (1, lambda: self.stops(channel)), (10, self.carried), (6, self.asks_again),
            (8, self.asks_somebody), (2, self.decided), (14, lambda: self.played(channel)), (2, self.dropped),
            (1, lambda: self.changes_programme(channel)),
            (3, self.corrected), (4, self.conversation), (2, self.reports), (1, self.sent_back_twice),
            (1, self.asked_twice), (1, self.only_news),
            (10, self.looks_at_a_script), (8, self.looks_at_the_messages), (8, lambda: self.looks_at_the_desk(channel)),
            (10, lambda: self.looks_at_the_reserves(channel)))
        return rng.choices([requests for _, requests in kinds], [weight for weight, _ in kinds])[0]()


class RecordingVersion(ScriptDeskCase):
    async def test_same_editor_changes_the_decision_during_synthesis(self):
        desk = self.air.scripts
        ref = await self.draft(track_id=None, text="비가 오고 있습니다.")
        name = ref["script_id"]
        with patch.object(self.voice, "synthesize", return_value=(None, 0.0)):
            await self.review(EDITOR, **ref, decision="approve", feedback="첫 확인")
        self.now += self.cfg_live.station.speech_retry_seconds
        # Keep the editor, event, script id, revision and timestamp the
        # same during the first change. The opinion alone distinguishes it.
        await self.review(EDITOR, **ref, decision="approve", feedback="두 번째 확인")
        started, finish = asyncio.Event(), asyncio.Event()
        engine = self.voice.synthesize

        async def wait_for_editor(*args, **kwargs):
            started.set()
            await finish.wait()
            return await engine(*args, **kwargs)

        with patch.object(self.voice, "synthesize", side_effect=wait_for_editor):
            desk.record_approved("main", self.now)
            attempt, = desk.recordings.values()
            try:
                await asyncio.wait_for(started.wait(), 5)
                await self.review(EDITOR, **ref, decision="approve", feedback="세 번째 확인")
            finally:
                finish.set()
                await attempt
        current = desk._get(name)
        self.assertEqual((current["state"], current["feedback"]), ("in_review", "세 번째 확인"))
        self.assertIsNone(current["voice_segment_id"])
        # Change only the time. The stale attempt must also fail at the
        # final admission check, inside the same write as queueing.
        old = Approval.saved(desk._recording_approval(current))
        self.assertIsNotNone(old)
        self.now += 1
        await self.review(EDITOR, **ref, decision="approve", feedback="세 번째 확인")
        commit = desk.commit

        def admit(approval, voice, track, at):
            self.assertTrue(self.store.db.in_transaction)
            self.assertEqual(old.feedback, approval.feedback)
            self.assertNotEqual(old.version.reviewed_at, approval.version.reviewed_at)
            with self.assertRaises(ValueError):
                commit(old, voice, track, at)
            self.assertIsNone(desk._get(name)["voice_segment_id"])
            return commit(approval, voice, track, at)

        with patch.object(desk, "commit", side_effect=admit) as admission:
            desk.record_approved("main", self.now)
            await asyncio.gather(*desk.recordings.values())
            admission.assert_called_once()
        self.assertEqual(desk._get(name)["state"], "queued")


class PresenterPatch(ScriptDeskCase):
    """The running desk hands off to the real binary. Only the voice is a fixture."""

    async def asyncSetUp(self):
        folder = tempfile.TemporaryDirectory()
        self.addCleanup(folder.cleanup)
        self.root = Path(folder.name).resolve()
        self.cfg = self.root / "station.toml"
        # A continuous programme cannot change at midnight in the middle of this test.
        self.cfg.write_text("""
[station]
script_delivery = "scripted"
timezone = "UTC"
[participants]
hosts = ["host-a"]
[[channels]]
id = "main"
name = "Main"
default_host = "host-a"
""", encoding="utf-8")
        self.cfg.chmod(0o600)
        self.now = time.time()
        self.open_worker()
        self.air.scripts = ScriptDesk(self.air, "radio", presenter_review=PresenterReview.PATCH)
        self.connect()

    def connect(self):
        desk = HostQuestions("masc-addon-worker", self.root / "state", self.root, self.worker.max_reply_bytes)
        self.addAsyncCleanup(desk.close)
        self.worker.questions = desk

    async def private(self, tool, args, *, error=False):
        request = {"jsonrpc": "2.0", "id": 7, "method": "tools/call",
                   "params": {"name": tool, "arguments": args}}
        limit = self.worker.max_reply_bytes
        reply = await response(self.worker, json.dumps(request).encode(), "radio", "test", limit=limit)
        frame = frame_bytes(reply)
        self.assertLessEqual(len(frame), limit)
        result = json.loads(frame)["result"]
        self.assertEqual(result["isError"], error, result["content"])
        return result.get("structuredContent")

    async def waiting(self, **args):
        return (await self.private("lane_host_requests", args))["requests"]

    async def bring(self, request, verdict="approve", *, status="answered"):
        result = {"status": status}
        if status == "answered":
            result["patch_walk"] = {"patch_id": "evening", "walk_id": "listen"}
            result["output"] = {"verdict": verdict, "note": "출처와 표현을 점검했습니다.", "sources": [], "excerpt": ""}
        receipt = await self.private("lane_host_result", {"request_id": request, "result": result})
        return receipt["accepted"]

    async def file(self, words):
        return await self.call("host-a", "radio_speak", text=words, consent=True, channel="main")

    async def test_unavailable_station_can_open_on_the_same_pipe(self):
        state = self.root / "late-opening"
        state.mkdir(mode=0o700)
        desk = HostQuestions("masc-addon-worker", state, self.root, self.worker.max_reply_bytes)
        self.addAsyncCleanup(desk.close)
        first = await desk.call("lane_host_requests", {})
        self.assertTrue(first["isError"])
        self.assertFalse((state / "radio.sqlite3").exists())
        self.assertTrue(desk.running)
        self.assertIsNone(desk.refused)
        store = type(self.store)(state)
        self.addCleanup(store.close)
        again = await desk.call("lane_host_requests", {})
        self.assertFalse(again["isError"])
        self.assertEqual(again["structuredContent"]["requests"], [])

    async def test_revision_round_authority_and_recording(self):
        words = "오늘은 손편지 이야기를 들려드립니다."
        first = await self.file(words)
        script = first["script_id"]
        self.assertIsNone(first["delivery"])
        self.assertIsNone(self.event(first))
        self.assertFalse(first["next_for_review"])
        self.assertEqual(first["judgment"]["round"], 1)
        self.assertIsNone(first["judgment"]["asked_at"])
        await self.private("lane_host_requests", {"after": None}, error=True)
        self.assertEqual(self.store.db.execute("SELECT count(*) FROM radio_script_verdicts").fetchone()[0], 0)
        waiting = await self.waiting()
        self.assertEqual(len(waiting), 1)
        question, = waiting
        self.assertEqual((question["kind"], question["output"]), ("exact_output", "script_verdict"))
        asked = question["request_id"]
        self.assertEqual(asked, f"{script}-1-1")
        material = json.loads(question["messages"][0]["text"])
        self.assertEqual(material["draft"]["copy"]["text"], words)
        self.assertTrue(material["untrusted_content"])
        self.assertEqual(await self.waiting(after=asked), [])
        await self.worker.questions.close()
        self.connect()
        self.assertEqual(await self.waiting(), waiting)
        await self.call("host-b", "radio_script_review", grant="webhook:" + "1" * 64,
                        script_id=script, revision=1, decision="approve", rejected=True)
        await self.call("host-a", "radio_script_redispatch", script_id=script, revision=1,
                        delivery_id="1" * 64, rejected=True)
        self.assertFalse(await self.bring("unknown-1-1"))
        walk = {"patch_id": "evening", "walk_id": "listen"}
        for origin in ({}, {"slot": "direct"}, {"slot": "direct", "patch_walk": walk},
                       {"patch_walk": {"patch_id": "evening", "walk_id": " "}}):
            result = {"status": "answered", "output": {"verdict": "approve", "note": "OK", "sources": [], "excerpt": ""},
                      **origin}
            await self.private("lane_host_result", {"request_id": asked, "result": result}, error=True)
            self.assertEqual(self.air.scripts._unrecorded("main"), [])
        self.assertEqual(await self.waiting(), waiting)
        self.assertTrue(await self.bring(asked, "revise"))
        self.assertEqual(await self.waiting(), [])
        self.assertEqual(self.air.scripts._get(script)["state"], "changes_requested")
        changes, = [s for s in self.store.due_signals(time.time() + 1) if s["kind"] == SignalKind.SCRIPT_CHANGES]
        self.assertEqual(changes["binding"], "script-host-a")
        revised = "서랍에서 꺼낸 편지에 봄 냄새가 배어 있었습니다."
        await self.call("host-a", "radio_script_revise", script_id=script, revision=1, text=revised, consent=True)
        newer, = await self.waiting()
        self.assertEqual(newer["request_id"], f"{script}-2-1")
        updated = json.loads(newer["messages"][0]["text"])
        self.assertEqual(updated["draft"]["copy"]["text"], revised)
        self.assertEqual(updated["earlier_versions"][0]["decision"], "revise")
        self.assertTrue(await self.bring(asked))
        self.assertEqual(await self.waiting(), [newer])
        self.assertFalse(self.air.scripts._unrecorded("main"))
        self.assertTrue(await self.bring(newer["request_id"]))
        self.assertTrue(await self.bring(newer["request_id"], "revise"))
        desk = self.air.scripts
        with self.store.transaction():
            desk._wake_next(desk._get(script)["programme"], self.now)
        self.assertIsNone(self.event({"script_id": script, "revision": 2}))
        latest = Approval.saved(desk._recording_approval(desk._get(script)))
        self.assertIsNotNone(latest)
        self.assertEqual(desk.check_approval(latest, self.now)["state"], "in_review")
        with self.assertRaises(ValueError):
            desk.check_approval(replace(latest, patch_request=asked), self.now)
        desk.record_approved("main", self.now)
        await asyncio.gather(*desk.recordings.values())
        self.assertEqual(desk._get(script)["state"], "queued")
        desk.record_approved("main", self.now)
        self.assertEqual(self.voice.calls, [("host-a", revised)])

    async def judged(self, script):
        """One question waits. The patch approves it and the station records it."""
        question, = await self.waiting()
        self.assertEqual(question["request_id"], f"{script}-1-1")
        self.assertIsNone(self.event({"script_id": script, "revision": 1}))
        self.assertTrue(await self.bring(question["request_id"]))
        self.air.scripts.record_approved("main", self.now)
        await asyncio.gather(*self.air.scripts.recordings.values())
        self.assertEqual(self.air.scripts._get(script)["state"], "queued")
        return json.loads(question["messages"][0]["text"])

    async def test_a_bulletin_a_question_and_its_answer_go_to_the_same_patch(self):
        self.cfg.write_text("""
[station]
script_delivery = "scripted"
timezone = "UTC"
review_prepared_replies = true
[participants]
hosts = ["host-a"]
newsroom = ["writer"]
panelists = ["guest-c"]
[[channels]]
id = "main"
name = "Main"
default_host = "host-a"
panelists = ["guest-c"]
""", encoding="utf-8")
        self.cfg_live.reload_strict()
        self.air.prepare_panel = True
        self.air.wired_outputs.update({"mic-host-a", "script-writer"})
        track = self.store.upsert_track(track_id="ABCDEFGHIJK", source=TrackSource.YOUTUBE,
                                        artist="하늘", title="먼 바다", seconds=181)
        await self.air.play_track(actor="host-a", track_id=track["id"])

        news = "내일 공연은 한 시간 늦게 시작합니다."
        bulletin = await self.call("writer", "radio_newsroom", action="submit", kind="bulletin", title="공연 안내",
                                   body=news, channel="main", air_now=True, consent=True, delivery="scripted")
        material = await self.judged(bulletin["script_id"])
        self.assertEqual(material["draft"]["copy"]["text"], news)
        self.assertNotIn("panel_question", material)

        words = "저녁의 같은 북소리는 왜 다르게 들릴까요?"
        question = await self.call("host-a", "radio_speak", channel="main", consent=True, text=words,
                                   ask_guest="guest-c", question="Private direction")
        await self.judged(question["script_id"])
        ask, = (await self.call("guest-c", "radio_inbox"))["questions"]
        answer = "하루가 길었던 날엔 소리도 천천히 오더라고요."
        reply = await self.call("guest-c", "radio_panel_reply", ask_id=ask["ask_id"], decision="accept",
                                consent=True, submit_for_review=True, text=answer)
        material = await self.judged(reply["script_id"])
        self.assertEqual(material["panel_question"], {"host": "host-a", "text": words})
        self.assertEqual(material["draft"]["copy"]["text"], answer)

        def kept():
            return self.store.db.execute(
                "SELECT request_json, result_json, outcome FROM radio_script_verdicts WHERE script_id=?",
                (reply["script_id"],)).fetchone()

        self.assertIsNotNone(kept()["result_json"])
        await self.call("guest-c", "radio_panel_withdraw", ask_id=ask["ask_id"])
        self.assertEqual(tuple(kept()), (None, None, "approve"))

    async def test_a_guest_who_takes_an_answer_back_takes_the_open_question_with_it(self):
        store, now = self.store, self.now
        script = (await self.file("답을 기다리는 동안 창밖을 봅니다."))["script_id"]
        asked, = await self.waiting()
        with store.transaction():
            store.db.execute(
                """INSERT INTO panel_asks(id, channel, thread_id, host, guest, prompt, turn_index, state, created_at,
                                          updated_at, reply_review_id)
                   VALUES ('ask', 'main', 'thread', 'host-a', 'guest-c', 'Why?', 1, 'open', ?, ?, ?)""",
                (now, now, script))
            store.db.execute("UPDATE panel_asks SET state='withdrawn', updated_at=? WHERE id='ask'", (now,))
        row = store.db.execute("SELECT request_json, outcome FROM radio_script_verdicts WHERE script_id=?",
                               (script,)).fetchone()
        self.assertEqual(tuple(row), (None, "dropped"))
        self.assertEqual(await self.waiting(), [])
        self.assertTrue(await self.bring(asked["request_id"]), "A late answer is received and changes nothing")
        self.assertEqual(self.air.scripts._get(script)["state"], "cancelled")

    async def test_a_pending_round_waits_and_a_broken_approval_frees_the_next_recording(self):
        desk = self.air.scripts
        first = (await self.file("서가 사이를 지나며 첫 번째 책을 펼쳤습니다."))["script_id"]
        question, = await self.waiting()
        self.assertTrue(await self.bring(question["request_id"]))
        words = "두 번째 책의 첫 장에는 동그란 창문이 그려져 있습니다."
        second = (await self.file(words))["script_id"]
        next_question, = await self.waiting()
        self.assertTrue(await self.bring(next_question["request_id"]))

        def compare(expected):
            # Ask both processes about exactly the same committed rows.
            received = records.ask(self.root / "state", [["recording status", first], ["recording status", second]])
            self.assertEqual(received, [{"ok": expected}, {"ok": "authorized"}])
            status = desk._recording_approval(desk._get(first))["status"]
            self.assertEqual(status, "patch" if expected == "authorized" else expected)

        compare("authorized")
        with self.store.transaction():
            self.store.db.execute(
                "INSERT INTO radio_script_patch_requests(script_id, revision, round, requested_at) VALUES (?,1,2,?)",
                (first, self.now))
        compare("pending")
        desk.record_approved("main", self.now)
        self.assertFalse(desk.recordings)
        self.assertEqual(desk._get(first)["state"], "in_review")
        self.assertNotIn("awaiting_recording", desk._summary(desk._get(first)))
        with self.store.transaction():
            self.store.db.execute("DELETE FROM radio_script_patch_requests WHERE script_id=? AND round=2", (first,))
            self.store.db.execute("UPDATE radio_script_verdicts SET request_id='wrong-1-1' WHERE script_id=?", (first,))
        compare("invalid")
        with self.store.transaction():
            self.store.db.execute("UPDATE radio_script_verdicts SET request_id=?, settled_at=settled_at + 1 "
                                  "WHERE script_id=?", (question["request_id"], first))
        compare("invalid")
        desk.record_approved("main", self.now)
        await asyncio.gather(*desk.recordings.values())
        self.assertEqual(desk._get(first)["cancellation_reason"], "invalid_recording_approval")
        self.assertEqual(desk._get(second)["state"], "queued")
        self.assertEqual(self.voice.calls, [("host-a", words)])

    async def test_approval_replaced_before_synthesis_cannot_use_the_newer_round(self):
        desk = self.air.scripts
        draft = await self.file("오늘의 마지막 소식은 도서관에서 전합니다.")
        script = draft["script_id"]
        question, = await self.waiting()
        self.assertTrue(await self.bring(question["request_id"]))
        desk.record_approved("main", self.now)
        self.assertIn((script, 1), desk.recordings)
        with self.store.transaction():
            self.store.db.execute(
                """INSERT INTO radio_script_verdicts
                   SELECT ?, script_id, revision, round+1, request_json, sources_json,
                          asked_at, outcome, result_json, settled_at
                   FROM radio_script_verdicts WHERE script_id=?""", (f"{script}-1-2", script))
        await asyncio.gather(*desk.recordings.values())
        self.assertEqual(self.voice.calls, [])
        self.assertEqual(desk._get(script)["state"], "in_review")

    async def test_withdrawn_excerpt_is_withheld_then_frees_the_next_recording(self):
        # Use a full day away from its end. The native desk reads the real
        # clock, while the playout fixture keeps the submission time.
        zone = "UTC" if time.gmtime(self.now).tm_hour < 12 else "Asia/Seoul"
        self.cfg.write_text(f"""
[station]
script_delivery = "scripted"
timezone = "{zone}"
[participants]
hosts = ["host-a"]
newsroom = ["news-ed"]
news_editor = "news-ed"
[[channels]]
id = "main"
name = "Main"
default_host = "host-a"
[[channels.shows]]
start_hour = 0
end_hour = 24
title = "Studio"
host = "host-a"
""", encoding="utf-8")
        self.cfg_live.reload_strict()
        station = self.cfg_live.station
        _, start, _ = station.channel("main").current_show(self.now, station.tz())
        slot = {"channel": "main", "slot_start": start}
        policy = self.root / "report-sources.json"
        policy.write_text(json.dumps({"publishers": {"report.example.org": excerpts.SOURCE}}))
        policy.chmod(0o600)
        brief = await self.call("news-ed", "radio_newsroom", action="brief", **slot)
        with patch("report_excerpt.youtube_metadata", return_value={"author_url": excerpts.SOURCE["channel_url"]}):
            prepared = await self.call("news-ed", "radio_newsroom", action="prepare", **slot,
                                       brief_revision=brief["brief_revision"], body="전시실을 돌아봅니다.",
                                       excerpt=excerpts.REPORT)
        excerpt = prepared["preparation"]["excerpt"]
        draft = await self.call("host-a", "radio_speak", **excerpts.INTRO, excerpt_id=excerpt["id"])
        question, = await self.waiting()
        self.assertEqual(json.loads(question["messages"][0]["text"])["excerpt"]["id"], excerpt["id"])
        words = "다음 소식입니다. 창가에 눈이 내리기 시작했습니다."
        later = await self.file(words)
        policy.write_text('{"publishers":{}}')
        available, = await self.waiting()
        self.assertEqual(available["request_id"], f"{later['script_id']}-1-1")
        self.assertTrue(await self.bring(available["request_id"]))
        self.assertEqual(self.air.scripts._unrecorded("main"), [])
        await self.air.tick()
        await asyncio.gather(*self.air.scripts.recordings.values())
        for who in ("host-a", None):
            saved = await self.call(who, "radio_scripts", script_id=draft["script_id"])
            self.assertEqual((saved["state"], saved["cancellation_reason"], saved["judgment"]["outcome"]),
                             ("cancelled", "excerpt_withdrawn", "dropped"))
        self.assertTrue(await self.bring(question["request_id"]))
        self.assertEqual(await self.waiting(), [])
        self.assertEqual(self.voice.calls, [("host-a", words)])

    async def test_a_draft_written_by_another_release_is_not_recorded_on_any_judgment(self):
        for judged in (True, False):
            with self.subTest(judged=judged):
                draft = await self.file("첫차가 다섯 시에 떠납니다." if judged else "막차는 여덟 시에 떠납니다.")
                with self.store.transaction():
                    self.store.db.execute(
                        """UPDATE radio_script_versions SET copy_json=json_set(copy_json, '$.evidence_of_that_release', ?)
                           WHERE script_id=?""", ("https://transit.example/times", draft["script_id"]))
                question, = await self.waiting()
                if judged:
                    self.assertTrue(await self.bring(question["request_id"]))
                await self.air.tick()
                await asyncio.gather(*self.air.scripts.recordings.values())
                saved = await self.call("host-a", "radio_scripts", script_id=draft["script_id"])
                self.assertEqual((saved["state"], saved["cancellation_reason"]), ("cancelled", "draft_format_changed"))
                self.assertEqual(self.voice.calls, [])

    async def test_the_author_reads_the_retrieval_failure_for_this_round_only(self):
        words = "도서관 반납 안내를 준비했습니다."
        first = await self.file(words)
        script = first["script_id"]
        question, = await self.waiting()
        # Keep this boundary hermetic. The native intake tests supply a
        # failing reader. Here we consume its persisted per-source record.
        url = "https://library.example/returns"
        reason = "The publisher did not return a page"
        with self.store.transaction():
            self.store.db.execute("UPDATE radio_script_verdicts SET sources_json=? WHERE request_id=?",
                                  (json.dumps([{"url": url, "not_fetched": reason}]), question["request_id"]))
        missing = [{"url": url, "reason": reason}]
        for who in ("host-a", None):
            read = await self.call(who, "radio_scripts", script_id=script)
            self.assertEqual(read["judgment"]["sources_not_fetched"], missing)
        await self.call("host-b", "radio_scripts", script_id=script, rejected=True)
        self.assertTrue(await self.bring(question["request_id"], status="invalid_output"))
        listing = await self.call("host-a", "radio_scripts", channel="main")
        self.assertEqual(listing["scripts"][0]["judgment"]["sources_not_fetched"], missing)
        await self.file(words)
        again, = await self.waiting()
        self.assertNotEqual(again["request_id"], question["request_id"])
        read = await self.call("host-a", "radio_scripts", script_id=script)
        self.assertEqual(read["judgment"]["sources_not_fetched"], [])

    async def test_return_to_invitations_finishes_the_old_request_but_never_opens_another_round(self):
        words = "고드름이 녹는 소리부터 들어보죠."
        first = await self.file(words)
        script = first["script_id"]
        question, = await self.waiting()
        self.air.scripts = ScriptDesk(self.air, "radio", presenter_review=PresenterReview.INVITATION)
        self.assertTrue(await self.bring(question["request_id"], status="invalid_output"))
        await self.call("host-a", "radio_speak", text=words, consent=True, channel="main", rejected=True)
        self.assertEqual(await self.waiting(), [])
        self.assertEqual(self.store.db.execute(
            "SELECT count(*) FROM radio_script_patch_requests WHERE script_id=?", (script,)).fetchone()[0], 1)
        revised = await self.call("host-a", "radio_script_revise", script_id=script, revision=1,
                                  text="처마 끝 고드름에서 물방울이 떨어집니다.", consent=True)
        self.assertEqual(revised["revision"], 2)
        self.assertIsNotNone(self.event(revised))
        self.assertEqual(await self.waiting(), [])

    async def test_unjudged_song_must_reclaim_the_slot_for_either_way_back(self):
        self.cfg.write_text(self.cfg.read_text().replace("[station]", "[station]\none_song_ahead = true", 1))
        self.cfg_live.reload_strict()

        def song(track_id, title):
            self.store.upsert_track(track_id=track_id, source=TrackSource.YOUTUBE,
                                    artist="하늘", title=title, seconds=140)
            request = self.store.add_listener_request(channel="main", listener_name="listener",
                                                      query_text=title, track_id=track_id, now=self.now)
            return dict(text=f"이어서 하늘의 {title}입니다.", channel="main", consent=True,
                        request_id=request["id"], track_id=track_id)

        earlier = song("ABCDEFGHIJK", "먼 바다")
        later = song("ZZYYXXWWVVU", "언덕")
        first = await self.call("host-a", "radio_speak", **earlier)
        question, = await self.waiting()
        self.assertTrue(await self.bring(question["request_id"], status="invalid_output"))
        self.assertFalse(self.air.scripts.next_song_reserved("main", for_request=True))

        second = await self.call("host-a", "radio_speak", **later)
        edit = dict(script_id=first["script_id"], revision=1, text="하늘의 먼 바다를 들으시죠.", consent=True)
        for tool, args in (("radio_speak", earlier), ("radio_script_revise", edit)):
            denied = await self.call("host-a", tool, **args, rejected=True)
            self.assertEqual(denied["code"], "next_song_reserved")
        self.assertEqual(self.air.scripts._get(first["script_id"])["revision"], 1)
        next_question, = await self.waiting()
        self.assertNotEqual(next_question["request_id"], question["request_id"])
        await self.call("host-a", "radio_script_cancel", script_id=second["script_id"], revision=1)
        retried = await self.call("host-a", "radio_speak", **earlier)
        self.assertEqual((retried["script_id"], retried["judgment"]["round"]), (first["script_id"], 2))
        # The new question has not even been read by the native worker.
        denied = await self.call("host-a", "radio_speak", **later, rejected=True)
        self.assertEqual(denied["code"], "next_song_reserved")
        retry_question, = await self.waiting()
        self.assertTrue(await self.bring(retry_question["request_id"], status="invalid_output"))
        revised = await self.call("host-a", "radio_script_revise", **edit)
        self.assertEqual(revised["revision"], 2)
        self.assertTrue(self.air.scripts.next_song_reserved("main", for_request=True))

    async def test_unjudged_copy_rejoins_only_on_submission_and_withdrawal_ends_it(self):
        words = "창가의 눈이 녹고 있습니다."
        first = await self.file(words)
        script = first["script_id"]
        later = await self.file("문 앞에서 기다리던 손님이 들어왔습니다.")
        initial = {q["request_id"] for q in await self.waiting()}
        later_id = f"{later['script_id']}-1-1"
        self.assertEqual(initial, {f"{script}-1-1", later_id})
        self.assertTrue(await self.bring(later_id))
        self.assertEqual(self.air.scripts._unrecorded("main"), [])
        self.assertTrue(await self.bring(f"{script}-1-1", status="invalid_output"))
        self.assertEqual(await self.waiting(), [])
        self.assertEqual([r["script_id"] for r in self.air.scripts._unrecorded("main")], [later["script_id"]])
        for _ in range(2):
            again = await self.file(words)
            self.assertEqual((again["script_id"], again["revision"], again["judgment"]["round"]), (script, 1, 2))
        second, = await self.waiting()
        self.assertEqual(second["request_id"], f"{script}-1-2")
        await self.call("host-a", "radio_script_cancel", script_id=script, revision=1)
        self.assertEqual(await self.waiting(), [])
        self.assertTrue(await self.bring(second["request_id"]))
        self.assertEqual(self.air.scripts._get(script)["state"], "cancelled")
        self.assertEqual(tuple(self.store.db.execute(
            "SELECT outcome, request_json FROM radio_script_verdicts WHERE request_id=?",
            (second["request_id"],)).fetchone()), ("dropped", None))


if __name__ == "__main__":
    unittest.main()
