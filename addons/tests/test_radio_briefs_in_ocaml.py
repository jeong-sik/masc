"""The OCaml station keeps a team's notes and asks its editors as the Python station does.

radio-store-driver and programme_briefs.py each keep the records of the same
weeks in a folder of its own: the timetable changes and changes back, presenters
stand in, editors save, call off or take back their work. Every answer must be
the same, and at the end the two files must hold the same rows. The station draws
the edition of a request to an editor, so the OCaml one goes first and Python
draws the same.
"""

from __future__ import annotations

import asyncio
from collections import Counter
from collections.abc import Callable, Iterator
import copy
from dataclasses import dataclass, field
from datetime import date, datetime, timezone
import json
from pathlib import Path
import random
import shutil
import subprocess
import sys
import tempfile
import threading
import unittest
from unittest.mock import patch

sys.path.insert(0, str(Path(__file__).resolve().parent))
sys.path.insert(0, str(Path(__file__).resolve().parents[1]))
sys.path.insert(0, str(Path(__file__).resolve().parents[1] / "radio"))

from editorial import desk_binding  # noqa: E402
from inputs import Refusal  # noqa: E402
from models import ChannelConfig, SlotFormat, StationConfig, binding_id, programme_window  # noqa: E402
from music_research import music_window, references  # noqa: E402
import programme_briefs  # noqa: E402
from programme_briefs import Occurrence, ProgrammeBriefs, occurrence  # noqa: E402
from radio_station_reference import read as read_station  # noqa: E402
import report_excerpt  # noqa: E402
import test_radio_signals_in_ocaml as signals  # noqa: E402
import test_radio_station_in_ocaml as stations  # noqa: E402
import test_radio_store_in_ocaml as records  # noqa: E402
from reserve_music import MusicReserve  # noqa: E402
from show_songs import ShowSongs  # noqa: E402
from store import RadioStore  # noqa: E402

type Request = records.Request
type Fields = dict[str, object]
type Answer = dict[str, object]

FOLDERS = 12
STEPS = 170
LEAST = 5
SOURCES = 250
PASSAGES = 400
DESKS = ("desk.a", "desk-b", "desk-c")
HOSTS = {"main": ("ann", "ben.b"), "late": ("cho", "dan")}
GUESTS = ("eva", "finn")
HOURS = (0, 3, 6, 9, 12, 15, 18, 21, 24)
SHOWS = ("늦은 밤의 노래", "Morning coffee", "뉴스 & 날씨", 'say "hi"')
# A place, and an instant near a day on which its clocks change. Seoul's never do.
PLACES = (("Asia/Seoul", datetime(2026, 12, 24, 20, tzinfo=timezone.utc)),
          ("America/New_York", datetime(2026, 10, 30, 12, tzinfo=timezone.utc)),
          ("America/New_York", datetime(2027, 3, 12, 12, tzinfo=timezone.utc)),
          ("Australia/Lord_Howe", datetime(2027, 4, 1, 12, tzinfo=timezone.utc)))
WORDS = ("첫 곡의 드럼 소리부터 이야기해요.", "Ask what they heard first.", "Cafe\u0301 이야기", " 한 줄 ", "x" * 1200)
CHANNEL = "https://www.youtube.com/@report"
PUBLISHER = {"channel_url": CHANNEL, "credit": "리포트"}
RIGHTS: tuple[Fields | None, ...] = (
    None, {"publishers": {"report.example.org": PUBLISHER}},
    {"publishers": {"report.example.org": PUBLISHER}, "listener_playback": True},
    {"publishers": {"report.example.org": {**PUBLISHER, "credit": "다른 이름"}}})
PASSAGE: Fields = {
    "video_id": "ABCDEFGHIJK", "transcript_url": "https://report.example.org/story/4",
    "corroboration_url": "https://museum.example.org/exhibitions/5?a=1", "published_on": "2026-10-10",
    "before": "개관일 안내", "passage": "관장이 관람객 동선을 설명한다.", "after": "다음 전시 소개",
    "start_ms": 31_500, "end_ms": 48_200, "duration_ms": 126_000}
CHARTS = ("chart", "archive_chart", "album_chart", "archive_album_chart")
KINDS = (*CHARTS, "discovery", "comparison", "review")
# Python and OCaml look at the parts of an edit in another order, so only these
# reasons are compared, and only when nothing else is wrong with it.
REASONS = ("stale_brief", "no_brief", "no_music_assignment", "missing_music_check", "wrong_chart_month")


class Driver:
    """The OCaml station. It answers one request before it hears the next."""

    def __init__(self, folder: Path, *, stderr: int | None = None) -> None:
        self.process = subprocess.Popen([records.PROGRAM, str(folder)], stdin=subprocess.PIPE,
                                        stdout=subprocess.PIPE, stderr=stderr, text=True)
        self.watch = threading.Timer(records.ANSWER_SECONDS, self.process.kill)
        self.watch.start()

    def ask(self, request: Request) -> Answer:
        assert self.process.stdin and self.process.stdout
        self.process.stdin.write(json.dumps(request, ensure_ascii=False) + "\n")
        self.process.stdin.flush()
        said = self.process.stdout.readline()
        if not said:
            raise AssertionError(f"it ended with {self.process.wait()} at {request}")
        return json.loads(said)

    def close(self) -> None:
        self.watch.cancel()
        assert self.process.stdin and self.process.stdout
        self.process.stdin.close()
        self.process.stdout.close()
        self.process.wait()


@dataclass
class Settings:
    station: StationConfig
    data_dir: Path
    last_error: str | None = None


@dataclass
class Air:
    """What programme_briefs.py asks the rest of the Python station."""

    config: Settings
    store: RadioStore
    now: float
    wired_outputs: set[str]
    heartbeat: float | None = None
    covers: dict[tuple[str, int], tuple[str, str]] = field(default_factory=dict)
    show_songs: ShowSongs = field(init=False)
    reserve: MusicReserve = field(default_factory=MusicReserve)

    def __post_init__(self) -> None:
        self.show_songs = ShowSongs(self)

    def clock(self) -> float:
        return self.now

    def effective_host(self, ch: ChannelConfig, at: float, tz) -> tuple[str | None, Fields | None, int, int]:
        _, start, end = ch.current_show(at, tz)
        host, booking = self.covers.get((ch.id, start), (ch.active_host(at, tz), None))
        return host, {"programme_booking_id": booking} if booking else None, start, end

    def heartbeat_summary(self, now: float) -> dict[str, float | None]:
        return {"heartbeat_at": self.heartbeat}

    def _newsroom_binding(self, member: str) -> str:
        binding = binding_id("desk", member)
        return binding if binding in self.wired_outputs else "cue"


def whole(value: object) -> int:
    assert isinstance(value, int)
    return value


def words(value: object) -> str:
    assert isinstance(value, str)
    return value


def said_of(note: dict | None) -> Fields | None:
    if note is None:
        return None
    excerpt = note.get("excerpt")
    return {"author": note["author"], "prepared_at": note["prepared_at"], "body": note["body"],
            "story_after_songs": note.get("story_after_songs", 0), "music_research": note.get("music_research"),
            "excerpt": {key: value for key, value in excerpt.items() if key != "prepared_by"} if excerpt else None}


def reason(error: Exception) -> str:
    return error.code if isinstance(error, Refusal) else "invalid_input"


class Python:
    """programme_briefs.py, with what a request to OCaml says already set in its [Air]."""

    def __init__(self, folder: Path, station: StationConfig, now: float) -> None:
        self.kept = signals.Station(folder)
        self.air = Air(Settings(station, folder), self.kept.store, now, {binding_id("desk", desk) for desk in DESKS})
        self.briefs = ProgrammeBriefs(self.air)
        self.briefs.allow_youtube = True
        self.read: dict[tuple[str, int], str] = {}

    @property
    def station(self) -> StationConfig:
        return self.air.config.station

    def handle(self, actor: str | None, args: Fields) -> Fields:
        view = asyncio.run(self.briefs.handle(actor, args, lambda: None))
        return {"revision": view["brief_revision"], "editor": view.get("music_editor"), "end": view["slot_end"],
                "window": view["music_window"], "note": said_of(view["preparation"])}

    def answer(self, request: Request, ours: Answer) -> Answer:
        try:
            return {"ok": self.done(request, ours)}
        except ValueError as error:
            return {"refused": reason(error)}

    def done(self, request: Request, ours: Answer) -> object:
        match request:
            case ["brief", _, _, [str() as channel, int() as start, *_], _, years]:
                args: Fields = {"action": "brief", "channel": channel, "slot_start": start}
                view = self.handle(None, args if years is None else {**args, "years_ago": years})
                self.read[channel, start] = words(view["revision"])
                return view
            case ["edit", _, _, [str() as channel, int() as start, *_], _, author, said, _]:
                revision = self.read.get((channel, start), "nothing was read")
                args = {"action": "withdraw_brief" if said is None else "prepare", "channel": channel,
                        "slot_start": start, "brief_revision": revision}
                fields = dict(said) if isinstance(said, dict) else {}
                uploaded = {"author_url": fields.pop("channel", None)}
                with patch.object(report_excerpt, "youtube_metadata", return_value=uploaded):
                    return self.handle(author if isinstance(author, str) else None, {**args, **fields})
            case ["ask editors", *_]:
                with patch.object(programme_briefs.secrets, "token_hex", side_effect=self.drawn(ours)):
                    self.briefs.request_music()
                return self.briefs._assignments()
            case ["still asks", _, _, int() as nth, dict() as changes, other]:
                channel, binding, payload = self.call("music_research", nth, changes)
                return self.briefs.music_current(self.station, channel, other or binding, payload, self.air.now)
            case ["plan", _, [str() as channel, *_], *_]:
                ch = self.station.channel(channel)
                day = self.briefs._next_day(self.station, ch, self.air.now)
                return day and {"id": day[2], "shows": [
                    {key: row[key] for key in ("status", "edition") if key in row}
                    for row in self.briefs._day_shows(self.station, ch, day)]}
            case ["plan still asked", _, _, _, _, int() as nth, dict() as changes]:
                channel, binding, payload = self.call("day_plan", nth, changes)
                return self.briefs.day_plan_current(self.station, channel, binding, payload, self.air.now)
            case _:
                return self.kept.request(request)

    def drawn(self, ours: Answer) -> Iterator[str]:
        """The editions that OCaml drew for the requests that are new."""
        asked, before = ours.get("ok"), {edition for _, edition in self.briefs._assignments().values()}
        assert isinstance(asked, dict)
        editions = [asked[ch.id][1] for ch in self.station.channels if ch.id in asked]
        return iter([edition for edition in editions if edition not in before])

    def call(self, why: str, nth: int, changes: Fields) -> tuple[ChannelConfig, str, Fields]:
        row = self.kept.store.db.execute(
            "SELECT binding, payload_json FROM signals WHERE json_extract(payload_json, '$.reason') = ? "
            "ORDER BY rowid DESC LIMIT 1 OFFSET ?", (why, nth)).fetchone()
        payload = json.loads(row["payload_json"])
        return self.station.channel(payload["channel"]), row["binding"], {**payload, **changes}


# -- Stations. --

def show(rng: random.Random, channel: str, start: int, end: int) -> Fields:
    row: Fields = {"start_hour": start, "end_hour": end, "title": rng.choice(SHOWS)}
    if rng.random() < 0.08:
        return {**row, "format": "reading"}
    row["host"] = rng.choice(HOSTS[channel])
    if rng.random() < 0.75:
        row["music_editor"] = rng.choice(DESKS)
    if rng.random() < 0.3:
        row["panelists"] = rng.sample(GUESTS, rng.randint(1, 2))
    return row


def timetable(rng: random.Random, channel: str) -> list[object]:
    marks = sorted(rng.sample(HOURS, rng.randint(4, 7)))
    return [show(rng, channel, start, end) for start, end in zip(marks, marks[1:]) if rng.random() < 0.9]


def station(rng: random.Random, zone: str) -> Fields:
    def channel(name: str) -> Fields:
        entry: Fields = {"id": name, "name": name.title(), "default_host": HOSTS[name][0],
                         "shows": timetable(rng, name)}
        return {**entry, "brief_editor": rng.choice(DESKS)} if rng.random() < 0.8 else entry
    return {"station": {"timezone": zone, "language": "ko"},
            "participants": {"hosts": [host for own in HOSTS.values() for host in own], "panelists": list(GUESTS),
                             "newsroom": list(DESKS), "credits": {"ann": "앤", "eva": "에바"}},
            "channels": [channel(name) for name in HOSTS]}


def changed(rng: random.Random, before: Fields) -> Fields:
    """The same station after one of the changes that a week brings."""
    after = copy.deepcopy(before)
    channels = after["channels"]
    assert isinstance(channels, list)
    own = rng.choice(channels)
    rows = own["shows"]
    if rows and rng.random() < 0.8:
        row = rng.choice(rows)
        if row.get("format") == "reading" or rng.random() < 0.15:
            rows.remove(row)
        else:
            key, value = rng.choice((
                ("topic", rng.choice(stations.WORDS)), ("lens", "질문"), ("credit", "객원"),
                ("title", rng.choice(SHOWS)),
                ("music_editor", rng.choice(DESKS)), ("music_editor", rng.choice(DESKS)),
                ("panelists", rng.sample(GUESTS, rng.randint(0, 2))), ("review_panel_sources", True),
                ("review_music_breaks", True), ("host", rng.choice(HOSTS[own["id"]]))))
            row[key] = value
    else:
        rng.choice((lambda: own.update(brief_editor=rng.choice(DESKS)), lambda: own.pop("brief_editor", None),
                    lambda: own.update(enabled=False), lambda: own.update(enabled=True),
                    lambda: own.update(shows=timetable(rng, own["id"]))))()
    return after


# -- What an editor sends. --

def page(rng: random.Random) -> Fields:
    return {"artist": rng.choice(("산울림", "Bj\u006f\u0308rk", " Nina ")), "title": rng.choice(SHOWS),
            "publisher": "음악 차트", "fact": "그 주에 처음 올랐다.",
            "url": rng.choice(("https://chart.example.org/w/1?a=b#c", "https://chart.example.org:8443/x",
                               "https://chart.example.org/" + "가" * 700))}


def source(rng: random.Random, kind: str, month: str) -> Fields:
    if kind in CHARTS:
        period = rng.choice(("daily", "weekly", "monthly"))
        return {**page(rng), "date": month if period == "monthly" else f"{month}-{rng.randint(1, 28):02d}",
                "market": "한국", "period": period, "rank": rng.randint(1, 100)}
    if kind == "review":
        return {**page(rng), "date": "1988-02-29"}
    return {**page(rng), "reason": "같은 곡을 느리게 부른다."}


def sources(rng: random.Random, archive: str, now: str) -> Fields:
    kinds = rng.sample(KINDS, rng.randint(1, 3))
    return {kind: source(rng, kind, archive if kind.startswith("archive") else now) for kind in KINDS if kind in kinds}


WRONG: tuple[object, ...] = (
    "", " ", "Two\nlines", "a\u200bb", "x" * 81, "x" * 180, "x" * 181, "x" * 300, "x" * 301, None, 3, 0, -1, True, 1.0,
    [], {}, "3", "yearly", "monthly", "weekly", "2026-12", "2026-13", "2026-12-25", "2026-02-29", "2026-2-3",
    "20261225", "0000-01-01", " 2026-12-25", "http://example.org", "https://", "https://:80/", "https://example.org",
    "https://example.org:/", "https://example.org:0/", "https://example.org:65535/", "https://example.org:65536/",
    "https://example.org:x/", "https://a@example.org/", "https://example.org/a b", "https://example.org:080/a",
    "HTTPS://Example.org/A", " https://example.org/ ", "https://example.org/" + "x" * 2028,
    "https://example.org/" + "x" * 2029, "https://example.org/" + "가" * 2028, "https://example.org/" + "가" * 2029)


def spoiled(rng: random.Random, value: Fields) -> Fields:
    """One field is wrong, missing or too much. Some of the values are right for some fields."""
    after = copy.deepcopy(value)
    inner = [item for item in after.values() if isinstance(item, dict)]
    fields = rng.choice([after, *inner, *inner, *inner])
    match rng.randrange(8):
        case 0:
            fields["no such field"] = "x"
        case 1:
            fields.pop(rng.choice(list(fields)))
        case _:
            fields[rng.choice(list(fields))] = rng.choice(WRONG)
    return after


# -- One folder. --

class Weeks:
    """What happens at the station. What Python knows says what can happen next."""

    def __init__(self, test: unittest.TestCase, rng: random.Random, folder: Path, done: Counter[str]) -> None:
        self.test, self.rng, self.done = test, rng, done
        zone, first = rng.choice(PLACES)
        self.file, self.instants = folder / "station.toml", 0
        self.clock = first.timestamp() + rng.randrange(36 * 3600)
        self.documents = [station(rng, zone)]
        for _ in range(4):
            self.documents.append(changed(rng, rng.choice(self.documents)))
        self.document = self.documents[0]
        self.python = Python(folder / "python", self.load(self.document), self.clock)
        self.air = self.python.air
        self.rights = self.air.config.data_dir / "report-sources.json"
        self.ocaml = Driver(folder / "ocaml")

    def load(self, document: Fields) -> StationConfig:
        self.file.write_text(stations.document(document), encoding="utf-8")
        self.file.chmod(0o600)
        return read_station(self.file)

    def ask(self, request: Request, *, any_reason: bool = False) -> Answer:
        said = self.ocaml.ask(request)
        wanted = self.python.answer(request, said)
        self.count(request, wanted)
        self.test.assertEqual(self.comparable(said, any_reason), self.comparable(wanted, any_reason),
                              (request, said, wanted))
        return wanted

    def comparable(self, said: Answer, any_reason: bool) -> Answer:
        if "refused" not in said:
            return said
        code = words(said["refused"]).partition(":")[0]
        return {"refused": code if code in REASONS and not any_reason else True}

    def count(self, request: Request, wanted: Answer) -> None:
        kind, said = str(request[0]), wanted.get("ok")
        match said:
            case bool():
                self.done[f"{kind}: {said}"] += 1
            case {"shows": list() as shows}:
                self.done.update(f"{kind}: {row['status']}" for row in shows)
            case {"note": note}:
                self.done[f"{kind}: {'notes' if note else 'no notes'}"] += 1
                if isinstance(note, dict) and kind == "brief":
                    self.done.update(f"notes with {key}" for key in ("story_after_songs", "music_research", "excerpt")
                                     if note[key])
            case dict() if kind == "ask editors":
                self.done.update("asked before" if ":" in name else "asked now" for name in said)
            case None:
                self.done[f"{kind}: {wanted.get('refused', 'nothing')}"] += 1
            case _:
                pass

    # -- What the rest of the station finds out for a request. --

    def now(self) -> float:
        """The clock. No two requests have the same instant."""
        self.instants += 1
        self.air.now = self.clock + self.instants * signals.APART
        return self.air.now

    def channels(self) -> tuple[ChannelConfig, ...]:
        return self.python.station.channels

    def place(self, slot: Occurrence) -> list[object]:
        ch, tz = self.python.station.channel(slot.channel), self.python.station.tz()
        cover = self.air.covers.get((slot.channel, slot.start))
        booking = cover[1] if cover and cover[0] != ch.active_host(slot.start, tz) else None
        return [slot.channel, slot.start, slot.host, booking]

    def desk(self, ch: ChannelConfig, start: int) -> list[object] | None:
        st = self.python.station
        slot = occurrence(self.air, st, ch, start)
        if not slot or not slot.music_editor or not (binding := desk_binding(self.air, slot.music_editor)):
            return None
        return [self.place(slot), slot.music_editor, binding]

    def coming(self, ch: ChannelConfig) -> list[object]:
        if not ch.enabled or not any(show.music_editor for show in ch.shows):
            return []
        st, now = self.python.station, self.air.now
        seen = self.python.kept.store.db.execute(
            "SELECT MAX(observed_at) FROM shift_airtime WHERE channel=? AND observed_at>?", (ch.id, now)).fetchone()[0]
        rows = ch.day_schedule(now if seen is None else seen, st.tz(), st.credits, future_only=True)
        return [self.desk(ch, row["start"]) for row in rows]

    def slots(self) -> list[Occurrence]:
        """The programmes that have notes or may get some, the next ones of each channel first."""
        st = self.python.station
        found = [occurrence(self.air, st, ch, row["start"])
                 for ch in self.channels() for row in ch.day_schedule(self.air.now, st.tz(), st.credits)[:4]]
        return [slot for slot in found if slot]

    def next_desk(self, slot: Occurrence) -> object:
        """The editor's place, when the channel's next programme is this one."""
        desks = self.coming(self.python.station.channel(slot.channel))
        match desks[:1]:
            case [[[_, start, *_], *_] as desk] if start == slot.start:
                return desk
            case _:
                return None

    # -- What happens. --

    def any_slot(self) -> Occurrence | None:
        slots = self.slots()
        return self.rng.choice(slots) if slots else None

    def brief(self, slot: Occurrence | None = None) -> None:
        self.now()
        if slot := slot or self.any_slot():
            years = self.rng.choice((None, None, None, 1, 7, 2025, 0, 2027))
            self.ask(["brief", str(self.file), str(self.rights), self.place(slot), self.next_desk(slot), years])

    def edit(self, slot: Occurrence, author: str | None, said: Fields | None, *, any_reason: bool = False) -> Answer:
        at = self.now()
        return self.ask(["edit", str(self.file), str(self.rights), self.place(slot), self.next_desk(slot), author,
                         said, at], any_reason=any_reason)

    def months(self, slot: Occurrence, years: int) -> tuple[str, str]:
        window = music_window(slot.start, self.python.station.tz(), years)
        return window["archive_month"], window["broadcast_month"]

    def words(self, slot: Occurrence) -> tuple[Fields, bool]:
        """Something to save, and whether Python and OCaml may give another reason for refusing it."""
        rng = self.rng
        said: Fields = {"body": rng.choice(WORDS)}
        if rng.random() < 0.4:
            said["story_after_songs"] = rng.randint(0, 3)
        if rng.random() < 0.6:
            years = rng.choice((None, 7, 20))
            archive, month = self.months(slot, years or 20)
            said["music_sources"] = {} if rng.random() < 0.15 else sources(
                rng, archive if rng.random() < 0.8 else month, month)
            if said["music_sources"]:
                if years:
                    said["years_ago"] = years
                if rng.random() < 0.6:
                    said["music_check"] = {"state": rng.choice(("working", "ready")), "note": "남은 곡 확인"}
        flawed = rng.random() < 0.08
        if flawed:
            said.update(rng.choice(({"body": " "}, {"body": "x" * 1201}, {"body": "Two\nlines"},
                                    {"story_after_songs": 4}, {"story_after_songs": -1})))
        if rng.random() < 0.3:
            channel = CHANNEL if rng.random() < 0.7 else "https://www.youtube.com/@other"
            said.update(excerpt=PASSAGE, channel=channel)
            flawed = True
        return said, flawed

    def edited(self) -> None:
        self.now()
        slot = self.any_slot()
        if not slot:
            return
        if self.rng.random() < 0.8:
            self.brief(slot)
        author = self.rng.choice((None, slot.host, slot.music_editor, slot.music_editor, *DESKS))
        if self.rng.random() < 0.15:
            self.edit(slot, author, None)
        else:
            said, flawed = self.words(slot)
            self.edit(slot, author, said, any_reason=flawed)

    def asked(self) -> None:
        at = self.now()
        lineup: list[object] = [[ch.id, self.coming(ch)] for ch in self.channels()]
        self.ask(["ask editors", str(self.file), lineup, self.wired(), at])

    def wired(self) -> dict[str, object]:
        returns: dict[str, object] = {binding_id("desk", "desk-b"): "return-desk-b"}
        self.python.kept.wired(returns)
        return returns

    def commissioned(self) -> None:
        """An editor is asked, saves while still working, and then is done."""
        self.asked()
        slots = [slot for slot in self.slots() if self.next_desk(slot)]
        if not slots:
            return
        slot = self.rng.choice(slots)
        archive, month = self.months(slot, 20)
        if self.rng.random() < 0.2:
            self.brief(slot)
            self.edit(slot, self.rng.choice((None, slot.host, slot.music_editor)), None)
            self.asked()
        for state in self.rng.choice((("working", "ready"), ("working", None), ("working", None, "working"),
                                      ("ready",))):
            self.brief(slot)
            said: Fields = {"body": "듣는 순서", "music_sources": sources(self.rng, archive, month)}
            if self.rng.random() < 0.15:
                said["music_sources"] = {"archive_chart": source(self.rng, "archive_chart", month)}
            if state:
                said["music_check"] = {"state": state, "note": "확인 중"}
            self.edit(slot, slot.music_editor, said)
            self.asked()
            self.still_asked()
            if self.rng.random() < 0.3:
                self.brief(slot)
                self.edit(slot, slot.host, {"body": "문장만 고친다"})
                self.asked()

    def calls(self, why: str) -> int:
        return self.python.kept.store.db.execute(
            "SELECT COUNT(*) FROM signals WHERE json_extract(payload_json, '$.reason') = ?", (why,)).fetchone()[0]

    def altered(self) -> Fields:
        return self.rng.choice(({}, {}, {}, {"recipient": "desk-z"}, {"slot_start": 1}, {"slot_end": 1},
                                {"edition": "another"}))

    def still_asked(self) -> None:
        self.now()
        if not (calls := self.calls("music_research")):
            return
        nth = min(self.rng.choice((0, 0, 0, 1, 2)), calls - 1)
        ch, _, _ = self.python.call("music_research", nth, {})
        desks = self.coming(ch)
        self.ask(["still asks", str(self.file), desks[0] if desks else None, nth, self.altered(),
                  self.rng.choice((None, None, None, "desk-z"))])

    def day(self, ch: ChannelConfig) -> tuple[list[object], list[object]] | None:
        """The channel's next day and its programmes, when it has an editor."""
        st = self.python.station
        if not ch.enabled or not ch.brief_editor:
            return None
        first, past = st.broadcast_day(st.broadcast_day(self.air.now)[1])
        midnight = datetime.fromtimestamp(first, st.tz()).replace(hour=0, minute=0, second=0, microsecond=0)
        hours = [programme_window(midnight, show.start_hour, show.end_hour)
                 for show in sorted(ch.shows, key=lambda show: show.start_hour) if show.format is SlotFormat.HOSTED]
        slots = [occurrence(self.air, st, ch, start) for start, end in hours if start < end]
        return [ch.id, ch.brief_editor, first, past], [self.place(slot) for slot in slots if slot]

    def planned(self, channel: str | None = None) -> None:
        self.now()
        ch = self.python.station.channel(channel or self.rng.choice(self.channels()).id)
        if day := self.day(ch):
            self.ask(["plan", str(self.file), day[0], self.air.heartbeat, day[1]])

    def ask_for_plans(self) -> None:
        at, st = self.now(), self.python.station
        wired = self.wired()
        if not any(ch.brief_editor for ch in self.channels()):
            return
        requests: list[Request] = [["begin day", st.broadcast_day(max(at, self.air.heartbeat or at))[0]]]
        for ch in self.channels():
            binding = desk_binding(self.air, ch.brief_editor)
            if binding and (day := self.day(ch)):
                requests.append(["ask for plan", str(self.file), day[0], self.air.heartbeat, binding, day[1], wired,
                                 at])
        for request in requests:
            self.test.assertEqual(self.ocaml.ask(request), {"ok": None}, request)
        self.python.briefs.request_day_plans()
        if self.rng.random() < 0.6:
            self.plan_still_asked()

    def plan_still_asked(self) -> None:
        self.now()
        if not (calls := self.calls("day_plan")):
            return
        nth = min(self.rng.choice((0, 0, 0, 1, 2)), calls - 1)
        ch, _, _ = self.python.call("day_plan", nth, {})
        if (day := self.day(ch)) and desk_binding(self.air, ch.brief_editor):
            self.ask(["plan still asked", str(self.file), day[0], self.air.heartbeat, day[1], nth, self.altered()])

    def whole_day_prepared(self) -> None:
        """An editor fills the next day, or most of it, perhaps before anybody asks."""
        if self.rng.random() < 0.5:
            self.ask_for_plans()
        self.filled(self.rng.choice(self.channels()), self.rng.choice((0.9, 1.0)), 0.25)

    def filled(self, ch: ChannelConfig, most: float, withdrawn: float) -> None:
        if not (day := self.day(ch)):
            return
        st = self.python.station
        for _, start, *_ in day[1]:
            slot = occurrence(self.air, st, ch, whole(start))
            if slot and self.rng.random() < most:
                self.brief(slot)
                self.edit(slot, None, {"body": "내일 이야기"})
                if self.rng.random() < withdrawn:
                    self.brief(slot)
                    self.edit(slot, None, None)
        self.planned(ch.id)
        self.ask_for_plans()
        self.plan_still_asked()

    def lost_and_got_back(self) -> None:
        """Another programme has an hour of the next day for a while, with notes of its own."""
        ch, before = self.rng.choice(self.channels()), self.document
        if not (day := self.day(ch)) or not day[1]:
            return
        _, start, *_ = self.rng.choice(day[1])
        another = copy.deepcopy(before)
        channels = another["channels"]
        assert isinstance(channels, list)
        for show in (show for own in channels if own["id"] == ch.id for show in own["shows"]):
            show["title"] = "다른 프로그램"
        for document in (before, another):
            self.use(document)
            st = self.python.station
            if slot := occurrence(self.air, st, st.channel(ch.id), whole(start)):
                self.brief(slot)
                self.edit(slot, None, {"body": "내일 이야기"})
                if self.rng.random() < 0.3:
                    self.brief(slot)
                    self.edit(slot, None, None)
        self.use(before)
        self.planned(ch.id)
        self.ask_for_plans()

    def sent(self) -> None:
        """A call arrives, or another took its place on the way."""
        at = self.now()
        rows = self.python.kept.store.db.execute(
            "SELECT id FROM signals WHERE delivered_at IS NULL ORDER BY rowid DESC LIMIT 2").fetchall()
        for row in rows:
            if self.rng.random() < 0.7:
                self.ask(["delivered", row["id"], f"receipt-{row['id'][:8]}", at])
            else:
                self.ask(["refused", row["id"], "superseded", at])

    def heard(self) -> None:
        """A presenter was on the air, perhaps by a clock that ran ahead."""
        at = self.now() + self.rng.choice((-60.0, 0.0, 7200.0, 86_400.0))
        self.ask(["run", "INSERT INTO shift_airtime(shift_id, channel, observed_at, programme_key) "
                         f"VALUES('s', '{self.rng.choice(self.channels()).id}', {at!r}, 'p')"])

    def passes(self) -> None:
        self.clock += self.rng.choice((60.0, 900.0, 3600.0, 3600.0, 7200.0, 6 * 3600.0, -1800.0, -5 * 3600.0))
        self.air.heartbeat = self.rng.choice((None, self.clock, self.clock - 60.0, self.clock + 86_400.0))

    def reloaded(self) -> None:
        """The timetable changes, or an earlier one comes back."""
        self.use(self.rng.choice(self.documents))

    def use(self, document: Fields) -> None:
        self.document = document
        self.air.config.station = self.load(document)

    def covered(self) -> None:
        self.now()
        slot = self.any_slot()
        if slot and self.rng.random() < 0.6:
            host = self.rng.choice(HOSTS[slot.channel])
            self.air.covers[slot.channel, slot.start] = host, f"booking-{self.rng.randrange(2)}"
        elif self.air.covers:
            self.air.covers.pop(self.rng.choice(list(self.air.covers)))

    def rewired(self) -> None:
        self.air.wired_outputs = {binding_id("desk", desk) for desk in DESKS if self.rng.random() < 0.8}

    def quoted(self) -> None:
        """The notes have a passage, and then its publisher may lose the station's trust."""
        self.permitted(self.rng.choice(RIGHTS[1:3]))
        self.now()
        if slot := self.any_slot():
            self.brief(slot)
            self.edit(slot, None, {"body": "인터뷰 한 대목", "excerpt": PASSAGE, "channel": CHANNEL,
                                   "story_after_songs": self.rng.randint(0, 3)}, any_reason=True)
            self.permitted()
            self.brief(slot)

    def permitted(self, rights: Fields | None = None) -> None:
        rights = rights or self.rng.choices(RIGHTS, (1, 3, 4, 2))[0]
        self.rights.unlink(missing_ok=True)
        if rights:
            self.rights.write_text(json.dumps(rights), encoding="utf-8")
            self.rights.chmod(0o600)

    def pass_by(self) -> None:
        kinds: tuple[tuple[int, Callable[[], None]], ...] = (
            (10, self.brief), (22, self.edited), (14, self.asked), (14, self.commissioned), (12, self.still_asked),
            (8, self.planned), (7, self.ask_for_plans), (9, self.plan_still_asked), (4, self.whole_day_prepared),
            (4, self.lost_and_got_back), (8, self.sent), (2, self.heard), (14, self.passes), (9, self.reloaded),
            (4, self.covered), (3, self.rewired), (5, self.permitted), (4, self.quoted))
        # Nobody was asked for the first day, and one channel needs nothing.
        self.filled(self.rng.choice(self.channels()), 1.0, 0.0)
        for _ in range(STEPS):
            self.rng.choices([happens for _, happens in kinds], [weight for weight, _ in kinds])[0]()


@unittest.skipUnless(shutil.which(records.PROGRAM), f"{records.PROGRAM} is not built")
class BriefsInOcaml(unittest.TestCase):
    def setUp(self) -> None:
        folder = tempfile.TemporaryDirectory()
        self.addCleanup(folder.cleanup)
        self.folder = Path(folder.name).resolve()

    def test_the_same_weeks_leave_the_same_notes_and_calls(self) -> None:
        done: Counter[str] = Counter()
        for number in range(FOLDERS):
            folder = self.folder / str(number)
            folder.mkdir()
            weeks = Weeks(self, random.Random(62_950 + number), folder, done)
            try:
                weeks.pass_by()
            finally:
                weeks.ocaml.close()
                weeks.python.kept.store.close()
            self.assertEqual(records.rows(folder / "ocaml" / "radio.sqlite3"),
                             records.rows(folder / "python" / "radio.sqlite3"), number)
        # The comparison means something only while all of this happens.
        self.assertGreater(min(done.values()), LEAST, done)
        for kind in (*(f"edit: {why}" for why in REASONS), "asked before", "still asks: True", "plan still asked: True",
                     "plan: withdrawn", "plan: nothing", "notes with excerpt", "notes with music_research"):
            self.assertIn(kind, done)

    def test_the_song_list_is_part_of_the_revision_on_both_desks(self) -> None:
        weeks = Weeks(self, random.Random(62_950), self.folder, Counter())
        self.addCleanup(weeks.ocaml.close)
        self.addCleanup(weeks.python.kept.store.close)
        slot = weeks.slots()[0]
        request = ["brief", str(weeks.file), str(weeks.rights), weeks.place(slot), weeks.next_desk(slot), None]
        self.assertIn("ok", weeks.ask(request))
        weeks.ask(["run", "INSERT INTO tracks(id,source,artist,title,seconds,added_at) "
                          "VALUES('ABCDEFGHIJK','youtube','하늘','먼 바다',221,0)"])
        weeks.ask(["run", "INSERT INTO show_songs(channel,slot_start,position,slot_end,programme,"
                          "track_id,reason,chosen_by,chosen_at) "
                          f"VALUES('{slot.channel}',{slot.start},0,{slot.end},'{slot.key}',"
                          "'ABCDEFGHIJK','교대 전 마지막 곡','ann',0)"])
        edit = {"body": "밤 근무를 마친 분이 보내 준 이야기"}
        self.assertEqual(weeks.edit(slot, None, edit), {"refused": "stale_brief"})
        self.assertIn("ok", weeks.ask(request))
        weeks.ask(["run", "UPDATE show_songs SET reason='다음 진행자가 이어받는 곡'"])
        self.assertEqual(weeks.edit(slot, None, edit), {"refused": "stale_brief"})
        self.assertIn("ok", weeks.ask(request))
        self.assertIn("ok", weeks.edit(slot, None, edit))

    def test_both_take_the_same_sources(self) -> None:
        rng = random.Random(62_951)
        window = {"archive_month": "2006-12"}
        weekly = {**source(rng, "chart", "2026-12"), "period": "weekly", "date": "2026-12-05"}
        shapes: dict[str, Fields] = {
            "chart": weekly, "archive_chart": {**weekly, "period": "monthly", "date": "2006-12"},
            "discovery": source(rng, "discovery", ""), "review": source(rng, "review", "")}
        cases: list[Fields] = [{kind: {**shape, key: value}}
                               for kind, shape in shapes.items() for key in shape for value in WRONG]
        cases += [spoiled(rng, sources(rng, "2006-12", "2026-12")) for _ in range(SOURCES)]
        taken = 0
        for said, ours in zip(cases, records.ask(self.folder, [["sources", said] for said in cases]), strict=True):
            try:
                found = references(said, window, author="x", at=0.0)
                wanted: Answer = {"ok": found and {**found, "window": {**window, "broadcast_month": "2026-12",
                                                                       "years_ago": 20}}}
            except Refusal as error:
                # The month is another rule, which an edit sees.
                if error.code == "wrong_chart_month":
                    continue
                wanted = {"refused": True}
            except (TypeError, ValueError):
                wanted = {"refused": True}
            taken += "ok" in wanted
            with self.subTest(said=said, ocaml=ours, python=wanted):
                self.assertEqual({"refused": True} if "refused" in ours else ours, wanted)
        self.assertGreater(min(taken, len(cases) - taken), len(cases) // 10)

    def test_both_take_the_same_passages(self) -> None:
        rng = random.Random(62_952)
        file = self.folder / "report-sources.json"
        file.write_text(json.dumps(RIGHTS[2]), encoding="utf-8")
        file.chmod(0o600)
        exact: list[Fields] = [
            PASSAGE, {**PASSAGE, "start_ms": 0}, {**PASSAGE, "end_ms": 126_000}, {**PASSAGE, "end_ms": 126_001},
            {**PASSAGE, "start_ms": 0, "end_ms": 126_000}, {**PASSAGE, "start_ms": 48_200},
            {**PASSAGE, "duration_ms": 2**53 - 1}, {**PASSAGE, "duration_ms": 2**53}, {**PASSAGE, "start_ms": -1},
            {**PASSAGE, "published_on": "2026-12-24"}, {**PASSAGE, "published_on": "2026-12-25"},
            {**PASSAGE, "before": "x" * 600}, {**PASSAGE, "before": "x" * 601}, {**PASSAGE, "before": " 띄운 말 "},
            *({**PASSAGE, key: url} for key in ("transcript_url", "corroboration_url") for url in (
                "https://report.example.org/5", "https://report.example.org", "https://report.example.org//",
                "https://report.example.org:443/5", "https://Report.example.org/5", "https://user@report.example.org/5",
                "https://report.example.org/a\\b", " https://report.example.org/5", "https://other.example.org/?a=/5"))]
        cases = [*exact, *(spoiled(rng, PASSAGE) for _ in range(PASSAGES))]
        channels = [CHANNEL if number < len(exact) else
                    rng.choice((CHANNEL, CHANNEL, CHANNEL, "https://www.youtube.com/@other", None))
                    for number, _ in enumerate(cases)]
        requests: list[Request] = [["passage", str(file), "2026-12-24", said, channel]
                                   for said, channel in zip(cases, channels)]
        seen: Counter[str] = Counter()
        for request, said, channel, ours in zip(requests, cases, channels, records.ask(self.folder, requests),
                                                strict=True):
            uploaded = {"author_url": channel} if channel else None
            with patch.object(report_excerpt, "youtube_metadata", return_value=uploaded):
                try:
                    wanted: Answer = {"ok": asyncio.run(report_excerpt.verify(self.folder, said, date(2026, 12, 24)))}
                except (TypeError, ValueError) as error:
                    wanted = {"refused": reason(error)}
            seen[str(wanted.get("refused", "taken"))] += 1
            with self.subTest(request=request, ocaml=ours, python=wanted):
                self.assertEqual("ok" in ours, "ok" in wanted)
                if "ok" in ours:
                    self.assertEqual(ours, wanted)
                elif wanted["refused"] in ("unknown_publisher", "unconfirmed_channel"):
                    self.assertEqual(ours, wanted)
        self.assertGreater(min(seen[why] for why in ("taken", "invalid_excerpt", "invalid_reference",
                                                     "unconfirmed_channel")), 2, seen)

    def test_both_read_the_same_rights(self) -> None:
        def of(channel: object, **more: object) -> Fields:
            return {"publishers": {"a.example.org": {"channel_url": channel, "credit": "A"}}, **more}

        cases: tuple[object, ...] = (
            {"publishers": {}}, *(rights for rights in RIGHTS if rights), {}, [], {"publishers": []},
            of(CHANNEL, other=1), of(CHANNEL, listener_playback=1), of(CHANNEL, listener_playback=False),
            of("http://www.youtube.com/@a"), of("https://youtube.com/@a"), of("https://www.youtube.com"),
            of("https://www.youtube.com/@a?b=c"), of("https://www.youtube.com/@a#b"), of("https://www.youtube.com:443/@a"),
            of(3), {"publishers": {"a.example.org": {"channel_url": CHANNEL}}},
            {"publishers": {"a.example.org": {**PUBLISHER, "credit": "x" * 120}}},
            {"publishers": {"a.example.org": {**PUBLISHER, "credit": "x" * 121}}},
            *({"publishers": {host: PUBLISHER}} for host in (
                "A.example.org", "a.example.org:443", "a.example.org/b", "")))
        requests: list[Request] = [["rights", str(self.folder / "report-sources.json")]]
        expected: list[object] = [[{}, False]]
        for number, rights in enumerate(cases):
            home = self.folder / str(number)
            home.mkdir()
            file = home / "report-sources.json"
            file.write_text(json.dumps(rights), encoding="utf-8")
            file.chmod(0o600 if number != 1 else 0o666)
            requests.append(["rights", str(file)])
            expected.append(list(report_excerpt.policy(home)))
        for request, wanted, ours in zip(requests, expected, records.ask(self.folder, requests), strict=True):
            # Python uses a file that it cannot read as one that permits nothing.
            with self.subTest(request=request, ocaml=ours):
                self.assertEqual(ours.get("ok", [{}, False]), wanted)


if __name__ == "__main__":
    unittest.main()
