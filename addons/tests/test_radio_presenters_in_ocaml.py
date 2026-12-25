"""The OCaml station lets the same presenters in as the Python station does.

radio-store-driver and the clock of air_playout.py each keep a few days of the
same station: presenters stand in for each other and let programmes go, the
timetable changes while somebody is on the air, and a channel closes. After
every step both must name the same presenters, and at the end their shifts must
be the same. Ids are random, so each side numbers them in the order of its rows.
"""

from __future__ import annotations

import asyncio
from collections import Counter
from collections.abc import Callable
import copy
from datetime import datetime, timezone
from functools import partial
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

from air import AirEngine  # noqa: E402
from models import ChannelConfig, ShiftStatus, SlotFormat, StationConfig, programme_identity  # noqa: E402
from store import RadioStore  # noqa: E402
import test_radio_shifts_in_ocaml as shifts  # noqa: E402
import test_radio_station_in_ocaml as stations  # noqa: E402
import test_radio_store_in_ocaml as records  # noqa: E402
from test_radio_briefs_in_ocaml import Driver  # noqa: E402
from voice import VoiceSynthesizer  # noqa: E402

type Request = records.Request
type Fields = dict[str, object]

FOLDERS = 10
STEPS = 70
LEAST = 2
SEEN = ("no programme", "a presenter who left", "nobody by no shift", "nobody by released", "nobody by declined",
        "nobody by invited", "somebody by no shift", "somebody by on_air", "somebody by committed",
        "somebody by invited", "their shift: yes", "their shift: no", "has them: yes", "has them: no")
HOUR = 3600
# In New York clocks go back two days later.
STARTS = (("Asia/Seoul", datetime(2027, 1, 15, tzinfo=timezone.utc)),
          ("America/New_York", datetime(2027, 11, 5, tzinfo=timezone.utc)))
HOSTS = ("ann", "ben", "cho", "dan", "gil")
STANDBY = ("sub-a", "sub-b")
ALL_DAY = "eve"
STRANGER = "zoe"
EVERYBODY = (*HOSTS, *STANDBY, ALL_DAY, STRANGER)
TITLES = ("아침", "Coffee", "밤의 책방")
CHANNELS = ("main", "late", "talk")
BLOCKS = tuple((start, start + 3) for start in range(0, 24, 3))


# -- Stations. --

def programme(rng: random.Random, start: int, end: int, host: str) -> Fields:
    row: Fields = {"start_hour": start, "end_hour": end, "title": rng.choice(TITLES)}
    if rng.random() < 0.1:
        return {**row, "format": "reading"}
    return {**row, "host": host} if rng.random() < 0.9 else row


def station(rng: random.Random, zone: str) -> Fields:
    """Nobody has two channels in one hour, but most have several during the day."""
    shows: dict[str, list[Fields]] = {channel: [] for channel in CHANNELS}
    for start, end in BLOCKS:
        for channel, host in zip(CHANNELS, rng.sample(HOSTS, len(CHANNELS)), strict=True):
            if rng.random() < 0.85:
                shows[channel].append(programme(rng, start, end, host))
    channels: list[Fields] = [{"id": channel, "name": channel.title(), "shows": rows}
                              for channel, rows in shows.items()]
    # It has no programmes, only a presenter or none.
    loop: Fields = {"id": "loop", "name": "Loop"}
    channels.append({**loop, "default_host": ALL_DAY} if rng.random() < 0.8 else loop)
    return {"station": {"timezone": zone, "language": "ko", "allow_open_hosting": rng.random() < 0.15},
            "participants": {"hosts": list(HOSTS), "standby_hosts": list(STANDBY)}, "channels": channels}


def changed(rng: random.Random, before: Fields, hour: int) -> Fields:
    """One change by the operator, mostly to what is on the air or comes next."""
    after = copy.deepcopy(before)
    settings, channels, people = after["station"], after["channels"], after["participants"]
    assert isinstance(settings, dict) and isinstance(channels, list) and isinstance(people, dict)
    zone = str(settings["timezone"])
    own = rng.choice(channels)
    match rng.randrange(8):
        case 0:
            own["enabled"] = not own.get("enabled", True)
        case 1 if len(channels) > 2:
            channels.remove(own)
        case 2:
            people["standby_hosts"] = rng.sample(STANDBY, rng.randint(0, 1))
        case 3:
            people["hosts"] = rng.sample(HOSTS, rng.randint(2, 4))
        case 4:
            return station(rng, zone)
        case _ if own.get("shows"):
            near = [row for row in own["shows"] if row["start_hour"] - 3 <= hour < row["end_hour"]]
            row = rng.choice(near if near and rng.random() < 0.9 else own["shows"])
            match rng.randrange(8):
                case 0:
                    own["shows"].remove(row)
                case 1:
                    row.pop("host", None)
                    row["format"] = "reading"
                case 2 if row["end_hour"] - row["start_hour"] > 1:
                    row["end_hour"] -= 1
                case 3:
                    row["title"] = rng.choice(TITLES)
                case _ if "format" not in row:
                    row["host"] = rng.choice(HOSTS)
        case _:
            own["default_host"] = rng.choice((ALL_DAY, *HOSTS))
    return after


def channels_of(document: Fields) -> dict[str, Fields]:
    channels = document["channels"]
    assert isinstance(channels, list)
    return {channel["id"]: channel for channel in channels}


def morning(document: Fields, channel: str) -> Fields:
    """The programme from nine o'clock on."""
    [row] = [row for row in channels_of(document)[channel]["shows"] if row["start_hour"] == 9]
    return row


def one_show(channel: str, end: int, title: str, host: str) -> Fields:
    return {"id": channel, "name": channel.title(),
            "shows": [{"start_hour": 9, "end_hour": end, "title": title, "host": host}]}


MORNING_AT = datetime(2027, 1, 15, 0, 10, tzinfo=timezone.utc).timestamp()
MORNING: Fields = {
    "station": {"timezone": "Asia/Seoul", "language": "ko"},
    "participants": {"hosts": list(HOSTS), "standby_hosts": list(STANDBY)},
    "channels": [one_show("main", 12, "아침", "ann"), one_show("late", 12, "Coffee", "ben"),
                 one_show("talk", 11, "밤의 책방", "cho"), {"id": "loop", "name": "Loop", "default_host": ALL_DAY}]}


def late_reads_a_book(document: Fields) -> None:
    row = morning(document, "late")
    del row["host"]
    row["format"] = "reading"


def main_ends_at_eleven(document: Fields) -> None:
    morning(document, "main")["end_hour"] = 11


def main_gets_dan_and_talk_a_title(document: Fields) -> None:
    morning(document, "main")["host"] = "dan"
    morning(document, "talk")["title"] = "Coffee"


def main_gets_dan_and_talk_goes(document: Fields) -> None:
    morning(document, "main")["host"] = "dan"
    document["channels"] = [channel for name, channel in channels_of(document).items() if name != "talk"]


def nobody_stands_by(document: Fields) -> None:
    document["participants"] = {"hosts": list(HOSTS)}


# Who stands in and where, the change, how many minutes later the clock ticks
# again, and who presents before and after that tick.
AS_PLANNED = {"main": "ann", "late": "ben", "talk": "cho", "loop": ALL_DAY}
CHANGES: tuple[tuple[str, str, Callable[[Fields], None], int, Fields, Fields], ...] = (
    ("late", "gil", late_reads_a_book, 20, {**AS_PLANNED, "late": None}, {**AS_PLANNED, "late": None}),
    ("main", "sub-a", main_ends_at_eleven, 20, AS_PLANNED, AS_PLANNED),
    ("talk", "dan", main_gets_dan_and_talk_a_title, 20, {**AS_PLANNED, "main": "dan"}, {**AS_PLANNED, "main": "dan"}),
    # The programme on talk is over, and nobody ended its shift.
    ("talk", "dan", main_gets_dan_and_talk_goes, 120, {"main": "dan", "late": "ben", "loop": ALL_DAY},
     {"main": None, "late": "ben", "loop": ALL_DAY}),
    ("main", "sub-a", nobody_stands_by, 20, AS_PLANNED, AS_PLANNED))


# -- The Python station. --

class Python:
    def __init__(self, folder: Path, station: StationConfig, now: float) -> None:
        self.now = now
        self.store = RadioStore(folder)
        # The clock also counts the breaks that a presenter missed, which only Python does so far.
        self.store.record_shift_miss = lambda *_, **__: None
        self.config = SimpleNamespace(station=station, data_dir=None, last_error=None, spots=[], file_error=None)
        self.air = AirEngine(self.store, self.config, VoiceSynthesizer(self.store.audio_dir), clock=lambda: self.now)
        self.loop = asyncio.Runner()

    def close(self) -> None:
        self.loop.run(self.air.shutdown())
        self.loop.close()
        self.store.close()

    def left(self) -> list[object] | None:
        """The channels that may have left the air, when the station was changed since the last tick."""
        if self.config.station == self.air._roster:
            return None
        return sorted(self.store.on_air_channels() if self.air._roster is None else self.air._observed_shifts)

    def who(self, ch: ChannelConfig, at: float) -> Fields:
        host, row, start, end = self.air.effective_host(ch, at, self.config.station.tz())
        return {"host": host, "shift": row and shifts.shift(row), "booking": row and row["programme_booking_id"],
                "start": start, "end": end, "key": self.air._programme_key(ch, at)}

    def entered(self, ch: ChannelConfig, now: float) -> list[object]:
        """The clock leaves a shift as it is when its presenter cannot come."""
        who = self.who(ch, now)
        shift = who["shift"]
        there = isinstance(shift, dict) and shift["status"] in (ShiftStatus.ON_AIR, ShiftStatus.COMPLETED)
        return [ch.id, who, who if there else None]

    def answer(self, request: Request) -> object:
        st = self.config.station
        match request:
            case ["who presents", _, str() as channel, float() as at]:
                return self.who(st.channel(channel), at)
            case ["their channel", _, str() as host, float() as at]:
                return self.air.default_channel(host, at).id
            case ["their shift", _, str() as host, float() as at]:
                row = self.air.active_shift(host, at)
                return row and shifts.shift(row)
            case ["elsewhere", _, str() as channel, float() as at]:
                return sorted(self.air.busy_hosts(st, at, channel))
            case ["has them", _, str() as host, str() as channel, int() as start, int() as until]:
                return self.air.shift_conflict(host, channel, start, until)
            case ["tick", _, _, float() as now]:
                self.now = now
                self.loop.run(self.air.tick(now))
                return [self.entered(ch, now) for ch in st.channels if ch.enabled]
            case _:
                raise AssertionError(f"not a request: {request}")


class Days:
    """What happens at the station. What Python knows says what can happen next."""

    def __init__(self, test: unittest.TestCase, rng: random.Random, folder: Path, done: Counter[str], now: float,
                 document: Callable[[], Fields]) -> None:
        self.test, self.rng, self.done, self.now = test, rng, done, now
        self.file, self.pieces = folder / "station.toml", 0
        self.document = document()
        while (first := self.load(self.document)) is None:
            self.document = document()
        self.python = Python(folder / "python", first, self.now)
        self.ocaml = Driver(folder / "ocaml")

    def close(self) -> None:
        self.python.close()
        self.ocaml.close()

    def load(self, document: Fields) -> StationConfig | None:
        self.file.write_text(stations.document(document), encoding="utf-8")
        self.file.chmod(0o600)
        try:
            return StationConfig.load(self.file)
        except ValueError:
            return None

    def change(self) -> None:
        local = datetime.fromtimestamp(self.now, self.python.config.station.tz())
        self.put(changed(self.rng, self.document, local.hour))

    def put(self, after: Fields) -> None:
        if loaded := self.load(after):
            self.document, self.python.config.station = after, loaded
        else:
            # A presenter would have two channels. The station keeps its settings.
            self.load(self.document)

    # -- Both sides. --

    def ask(self, request: Request) -> object:
        said, wanted = self.ocaml.ask(request).get("ok"), self.python.answer(request)
        self.test.assertEqual(self.comparable(request, said), self.comparable(request, wanted), request)
        self.count(request, wanted)
        return wanted

    def comparable(self, request: Request, said: object) -> object:
        match request, said:
            case [["who presents", _, str() as channel, _], dict()]:
                return self.with_key(channel, said)
            case [["tick", *_], list()]:
                return [[channel, self.with_key(channel, who), entered and self.with_key(channel, entered)]
                        for channel, who, entered in said]
            case [["their channel", *_], None]:
                return self.python.config.station.channels[0].id
            case [["has them", _, str() as host, str() as channel, int() as start, int() as until], str()]:
                # Several shifts can be in the way, and each side names one of them.
                booked = self.python.store.find_shift_conflict(host, channel, start, until)
                return "a shift" if booked else said
            case _:
                return said

    def with_key(self, channel: str, who: Fields) -> Fields:
        """The key names the booking, whose id each side drew for itself."""
        show, start, end = self.python.config.station.channel(channel).current_show(
            float(str(who["start"])), self.python.config.station.tz())
        shift = who["shift"]
        holds = isinstance(shift, dict) and shift["status"] in ("committed", "on_air")
        wanted = programme_identity(channel, show.title if show else None, start, end, who["host"],
                                    who["booking"] if holds else None)
        return {**who, "booking": who["booking"] is not None, "key": who["key"] and who["key"] == wanted}

    def shift_request(self, request: Request) -> None:
        said, wanted = self.ocaml.ask(request), shifts.answer(self.python.store, request)
        self.test.assertEqual(shifts.comparable(said), shifts.comparable(wanted), request)

    def count(self, request: Request, wanted: object) -> None:
        match request[0], wanted:
            case "who presents", {"host": host, "shift": shift, "key": key}:
                state = shift["status"] if isinstance(shift, dict) else "no shift"
                self.done[f"{'somebody' if host else 'nobody'} by {state}" if key else "no programme"] += 1
                if isinstance(shift, dict) and shift["note"] == "presenter_removed":
                    self.done["a presenter who left"] += 1
            case ("their shift" | "has them"), None:
                self.done[f"{request[0]}: no"] += 1
            case ("their shift" | "has them"), _:
                self.done[f"{request[0]}: yes"] += 1
            case "tick", list():
                self.done["tick"] += 1
            case _:
                self.done[str(request[0])] += 1

    # -- What happens. --

    def someday(self) -> float:
        return self.now + self.rng.choice((0.0, 0.0, 0.0, 0.25, 2.0 * HOUR, 5.0 * HOUR, 24.0 * HOUR, -2.0 * HOUR))

    def place(self, at: float) -> tuple[ChannelConfig, str, int, int, str | None] | None:
        """A programme that somebody may present."""
        ch = self.rng.choice(self.python.config.station.channels)
        tz = self.python.config.station.tz()
        show, start, end = ch.current_show(at, tz)
        if not ch.enabled or (ch.shows and show is None) or (show and show.format is SlotFormat.READING):
            return None
        return ch, show.title if show else ch.name, start, end, ch.active_host(at, tz)

    def book(self) -> None:
        at = max(self.now, self.someday())
        if (place := self.place(at)) is None:
            return
        ch, title, start, end, scheduled = place
        begun = start <= self.now
        status = self.rng.choice(("on_air", "on_air", "invited") if begun else ("committed", "committed", "invited"))
        host = self.rng.choice((*EVERYBODY, *([scheduled] * (9 if status == "invited" else 3) if scheduled else [])))
        continues = begun and status == "on_air" and host == scheduled and self.rng.random() < 0.5
        self.shift_request(["book", ch.id, start, end, title, host, status, False, continues,
                            self.rng.choice(shifts.NOTES), self.now])

    def move(self) -> None:
        rows = self.python.store.outstanding_shifts(self.now)
        if not rows:
            return
        row = self.rng.choice(sorted(rows, key=lambda row: (row["slot_start"], row["channel"])))
        begun = row["slot_start"] <= self.now
        invited = row["status"] == ShiftStatus.INVITED
        ends = ("declined", "on_air" if begun else "committed") if invited else ("released",)
        self.shift_request(["move", row["channel"], row["slot_start"], self.rng.choice(ends), None, None, self.now])

    def play(self) -> None:
        """A piece that has ended. A channel that closes notes the last one."""
        self.pieces += 1
        channel = self.rng.choice((*CHANNELS, "loop"))
        began, ended = self.now - 40, self.now - 10
        self.shift_request(
            ["run", "INSERT INTO segments(id, channel, kind, status, duration, created_at, started_at, ends_at, "
                    f"start_seq) VALUES('piece-{self.pieces}', '{channel}', 'voice', 'finished', 30.0, {began}, "
                    f"{began}, {ended}, {self.pieces})"])

    def presenters(self, at: float) -> dict[str, object]:
        asked = {ch.id: self.ask(["who presents", str(self.file), ch.id, at])
                 for ch in self.python.config.station.channels}
        return {channel: who["host"] for channel, who in asked.items() if isinstance(who, dict)}

    def tick(self) -> dict[str, object]:
        entered = self.ask(["tick", str(self.file), self.python.left(), self.now])
        assert isinstance(entered, list)
        return {channel: who and who["host"] for channel, _, who in entered}

    def look(self) -> None:
        file, at = str(self.file), self.someday()
        self.presenters(at)
        host = self.rng.choice(EVERYBODY)
        self.ask(["their channel", file, host, at])
        self.ask(["their shift", file, host, at])
        self.ask(["elsewhere", file, self.rng.choice(self.python.config.station.channels).id, at])
        if place := self.place(max(self.now, at)):
            ch, _, start, end, scheduled = place
            self.ask(["has them", file, self.rng.choice((*EVERYBODY, scheduled or ALL_DAY)), ch.id, start, end])

    def step(self) -> None:
        # A clock can be set back.
        self.now += self.rng.choice((0.25, 60.0, 600.0, 1800.0, 1800.0, HOUR, HOUR, 2.0 * HOUR, 5.0 * HOUR, -30.0))
        for _ in range(self.rng.randint(0, 3)):
            self.rng.choice((self.book, self.book, self.move, self.play, self.change))()
        self.look()
        if self.rng.random() < 0.8:
            self.tick()
            self.look()

    def rows(self, side: str) -> dict[str, list[object]]:
        """The shifts, with a number for each random id."""
        db = sqlite3.connect(self.file.parent / side / "radio.sqlite3")
        numbers: dict[str, int] = {}

        def number(name: str | None) -> int | None:
            return None if name is None else numbers.setdefault(name, len(numbers))
        try:
            columns = "slot_end, show_title, host, status, roster_managed, created_at, updated_at"
            return {
                "before": [(number(row[0]), *row[1:]) for row in db.execute(
                    f"SELECT id, channel, slot_start, {columns} FROM shift_history ORDER BY channel, slot_start, seq")],
                "now": [(number(row[0]), number(row[1]), *row[2:]) for row in db.execute(
                    f"SELECT id, programme_booking_id, note, channel, slot_start, {columns} FROM shifts "
                    "ORDER BY channel, slot_start")],
                "on the air": [(number(row[0]), number(row[1]), *row[2:]) for row in db.execute(
                    "SELECT shift_id, programme_key, channel, observed_at, after_start_seq, through_start_seq "
                    "FROM shift_airtime ORDER BY channel, seq")],
                "closed": db.execute(
                    "SELECT channel, closed_at, segment_id FROM channel_closures ORDER BY 1, 2").fetchall(),
            }
        finally:
            db.close()


@unittest.skipUnless(shutil.which(records.PROGRAM), f"{records.PROGRAM} is not built")
class PresentersInOcaml(unittest.TestCase):
    def test_the_same_days_have_the_same_presenters(self) -> None:
        done: Counter[str] = Counter()
        rows: Counter[str] = Counter()
        for number in range(FOLDERS):
            rng = random.Random(64_000 + number)
            zone, start = rng.choice(STARTS)
            with tempfile.TemporaryDirectory() as folder, self.subTest(folder=number):
                days = Days(self, rng, Path(folder).resolve(), done,
                            start.timestamp() + rng.randrange(24 * HOUR), partial(station, rng, zone))
                try:
                    for _ in range(STEPS):
                        days.step()
                finally:
                    days.close()
                wanted = days.rows("python")
                self.assertEqual(days.rows("ocaml"), wanted)
                rows.update({name: len(kept) for name, kept in wanted.items()})
        # The comparison means something only while the work is done and finds something.
        self.assertGreater(min(done[name] for name in SEEN), LEAST, done)
        self.assertGreater(min(rows.values()), LEAST, rows)

    def test_a_change_counts_at_once_and_the_next_tick_follows(self) -> None:
        for channel, cover, change, minutes, between, after in CHANGES:
            with tempfile.TemporaryDirectory() as folder, self.subTest(change=change.__name__):
                days = Days(self, random.Random(65_000), Path(folder).resolve(), Counter(), MORNING_AT,
                            partial(copy.deepcopy, MORNING))
                try:
                    st = days.python.config.station
                    show, start, end = st.channel(channel).current_show(days.now, st.tz())
                    assert show
                    days.shift_request(["book", channel, start, end, show.title, cover, "on_air", False, False, "",
                                        days.now])
                    self.assertEqual(days.tick(), {**AS_PLANNED, channel: cover})
                    days.now += 60 * minutes
                    document = copy.deepcopy(days.document)
                    change(document)
                    days.put(document)
                    self.assertEqual(days.presenters(days.now), between)
                    self.assertEqual(days.tick(), after)
                    days.look()
                finally:
                    days.close()
                self.assertEqual(days.rows("ocaml"), days.rows("python"))


if __name__ == "__main__":
    unittest.main()
