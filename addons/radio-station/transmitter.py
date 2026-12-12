"""Local station output and observed playout coverage. Listener playback is separate."""

from dataclasses import dataclass
from enum import StrEnum

from lineup import SLOT_SECONDS
from newsroom import Feed, Page
from reel import AudioError, FRAME_BYTES, RATE, Reel


class Source(StrEnum):
    SHOW = "show"
    RESERVE = "reserve"
    MEMORY = "memory"


@dataclass(frozen=True)
class Packet:
    second: int
    source: Source
    label: str
    pcm: bytes


def memory_packet(backup, offset):
    clip, data = backup
    pos = (offset * RATE % clip.frames) * FRAME_BYTES
    needed = RATE * FRAME_BYTES
    fragment = data[pos:pos + needed]
    repeats, tail = divmod(needed - len(fragment), len(data))
    return clip.title, fragment + data * repeats + data[:tail]


class Transmitter:
    def __init__(self, room, studio, backup):
        self.room, self.studio, self.backup = room, studio, backup
        self.start = self.reel = self.source = self.reason = self.latest = None
        self.room.db.executescript("""
          CREATE TABLE IF NOT EXISTS transmissions(
            start INTEGER NOT NULL REFERENCES editions, first INTEGER PRIMARY KEY,
            until INTEGER NOT NULL, source TEXT NOT NULL, reason TEXT);
          CREATE INDEX IF NOT EXISTS by_edition ON transmissions(start,first);
          CREATE TABLE IF NOT EXISTS outages(first INTEGER PRIMARY KEY, until INTEGER NOT NULL);
        """)
        self.cursor = self.room.db.execute("SELECT until FROM transmissions ORDER BY first DESC LIMIT 1").fetchone()
        self.cursor = self.cursor[0] if self.cursor else None

    def handover(self, second):
        row = self.room.take(second)
        self.start = row["start"]
        last = self.room.db.execute("SELECT * FROM transmissions WHERE start=? ORDER BY first DESC LIMIT 1",
                                    (self.start,)).fetchone()
        if last:
            self.source = Source(last["source"])
            self.reason = last["reason"]
        elif Feed(row["feed"]) == Feed.SHOW:
            self.source, self.reason = Source.SHOW, None
        else:
            self.source, self.reason = Source.RESERVE, row["error"] or row["phase"]
        if self.source == Source.SHOW:
            try:
                self.reel = Reel.load(self.studio.state, row["reel"])
            except AudioError as error:
                self.fallback(second, error)
        if self.source == Source.RESERVE:
            self.reel = self.studio.reserve

    def fallback(self, second, error):
        self.reason = str(error)
        if self.source == Source.SHOW:
            self.source, self.reel = Source.RESERVE, self.studio.reserve
        else:
            self.source, self.reel = Source.MEMORY, None
        with self.room.db:
            self.room.record(self.start, second, "clock", "fallback",
                             {"source": self.source, "reason": self.reason})
            self.room.alert(self.room.get(self.start), second, Page.SUBSTITUTE, 0)

    def packet(self, second):
        if self.start != self.room.lineup.start(second):
            self.handover(second)
        offset = second - self.start
        while self.source != Source.MEMORY:
            try:
                clip, _, _ = self.reel.locate(offset * RATE)
                data = self.reel.read(self.studio.bank, offset * RATE, RATE)
                return Packet(second, self.source, clip.title, data)
            except AudioError as error:
                self.fallback(second, error)
        title, data = memory_packet(self.backup, offset)
        return Packet(second, Source.MEMORY, title, data)

    def emit(self, second, publish):
        """Publish once for the present second. Never replay missed audio as live."""
        # Publishing and storing its receipt are separate effects. Even if SQLite
        # refuses the receipt, do not publish this packet twice in this process.
        # Leave cursor at the last committed end so the gap remains observable.
        if ((self.latest is not None and second <= self.latest.second)
                or (self.cursor is not None and second < self.cursor)):
            return
        packet = self.packet(second)
        publish(packet)
        self.latest = packet
        with self.room.db:
            if self.cursor is not None and self.cursor < second:
                self.room.db.execute("INSERT INTO outages VALUES(?,?)", (self.cursor, second))
            changed = self.room.db.execute(
                "UPDATE transmissions SET until=? WHERE start=? AND until=? AND source=? AND reason IS ?",
                (second + 1, self.start, second, packet.source, self.reason)).rowcount
            if not changed:
                self.room.db.execute("INSERT INTO transmissions VALUES(?,?,?,?,?)",
                                     (self.start, second, second + 1, packet.source, self.reason))
        self.cursor = second + 1

    def coverage(self, start, now):
        if self.room.lookup(start) is None:
            # Predictions and slots missed entirely have no stored edition.
            self.room.lineup.brief(start)
        end = start + SLOT_SECONDS
        spans = [dict(row) for row in self.room.db.execute(
            "SELECT first,until,source,reason FROM transmissions WHERE start=? ORDER BY first", (start,))]
        seconds = sum(span["until"] - span["first"] for span in spans)
        primary = sum(span["until"] - span["first"] for span in spans if span["source"] == Source.SHOW)
        lost = [dict(row) for row in self.room.db.execute(
            "SELECT max(first,?) AS first,min(until,?) AS until FROM outages WHERE first<? AND until>?",
            (start, end, end, start))]
        elapsed = max(0, min(int(now) + 1, end) - start)
        return {"emitted_seconds": seconds, "primary_seconds": primary,
                "unobserved_seconds": max(0, elapsed - seconds), "outages": lost,
                "full_show_emitted": primary == SLOT_SECONDS, "spans": spans}

    def grid(self, stamp, now):
        editions = self.room.grid(stamp)
        for edition in editions:
            coverage = self.coverage(edition["start"], now)
            edition["emitted_seconds"] = coverage["emitted_seconds"]
            edition["unobserved_seconds"] = coverage["unobserved_seconds"]
        return editions
