"""Local station output and observed playout coverage. Listener playback is separate."""

from dataclasses import dataclass
from enum import StrEnum
import json
import sqlite3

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
        self.start = self.edition = self.reel = self.source = self.reason = self.latest = None
        self.room.db.executescript("""
          CREATE TABLE IF NOT EXISTS transmissions(
            start INTEGER NOT NULL REFERENCES editions, first INTEGER PRIMARY KEY,
            until INTEGER NOT NULL, source TEXT NOT NULL, reason TEXT);
          CREATE INDEX IF NOT EXISTS by_edition ON transmissions(start,first);
          CREATE TABLE IF NOT EXISTS outages(first INTEGER PRIMARY KEY, until INTEGER NOT NULL);
        """)
        self.cursor = self.room.db.execute("SELECT until FROM transmissions ORDER BY first DESC LIMIT 1").fetchone()
        self.cursor = self.cursor[0] if self.cursor else None
        self.pending_pauses = {}
        # The pause can name a packet newer than the last saved receipt.
        # Keep the receipt cursor intact so the missing coverage stays visible.
        pause = self.room.db.execute(
            "SELECT body FROM history WHERE actor='clock' AND action='clock_rollback' "
            "ORDER BY seq DESC LIMIT 1").fetchone()
        self.resume_at = json.loads(pause["body"])["resume_at"] if pause else None
        if self.cursor is not None and self.resume_at is not None and self.cursor > self.resume_at:
            self.resume_at = None

    @property
    def last_second(self):
        # A packet can have reached listeners even when its receipt failed.
        if self.resume_at is not None:
            return self.resume_at - 1
        if self.latest is not None:
            return self.latest.second
        return None if self.cursor is None else self.cursor - 1

    def record_pauses(self):
        # A backwards jump is not a missing range of broadcast timestamps.
        # Retry a blocked journal separately, never via emergency publication.
        for resume_at, observed in list(self.pending_pauses.items()):
            try:
                with self.room.db:
                    ticket = f"clock_rollback:{resume_at}"
                    if not self.room.db.execute("SELECT 1 FROM history WHERE ticket=?", (ticket,)).fetchone():
                        start = self.room.lineup.start(resume_at - 1)
                        if self.room.lookup(start) is None:
                            # A storage failure may have left only an emergency
                            # packet in memory. Use the next real edition.
                            if self.start is None or self.start < start:
                                continue
                            start = self.start
                        self.room.record(start, observed, "clock", "clock_rollback",
                                         {"resume_at": resume_at}, ticket)
            except sqlite3.Error:
                return
            del self.pending_pauses[resume_at]

    def handover(self, second):
        row = self.room.take(second)
        start = row["start"]
        edition = self.room.summary(row)
        last = self.room.db.execute("SELECT * FROM transmissions WHERE start=? ORDER BY first DESC LIMIT 1",
                                    (start,)).fetchone()
        if last:
            source, reason = Source(last["source"]), last["reason"]
        elif Feed(row["feed"]) == Feed.SHOW:
            source, reason = Source.SHOW, None
        else:
            source, reason = Source.RESERVE, row["error"] or row["phase"]
        reel = None
        if source == Source.SHOW:
            try:
                reel = Reel.load(self.studio.state, row["reel"])
            except AudioError as error:
                source, reel, reason = self.fallback(start, second, source, error)
        elif source == Source.RESERVE:
            reel = self.studio.reserve
        # Commit the whole selection after the final fallible read or journal write.
        # On failure the next packet must retry this slot's handover.
        self.start, self.edition, self.source, self.reel, self.reason = start, edition, source, reel, reason

    def fallback(self, start, second, source, error):
        reason = str(error)
        if source == Source.SHOW:
            source, reel = Source.RESERVE, self.studio.reserve
        else:
            source, reel = Source.MEMORY, None
        with self.room.db:
            self.room.record(start, second, "clock", "fallback", {"source": source, "reason": reason})
            self.room.alert(self.room.get(start), second, Page.SUBSTITUTE, 0)
        return source, reel, reason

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
                self.source, self.reel, self.reason = self.fallback(self.start, second, self.source, error)
        return self.backup_packet(second)

    def backup_packet(self, second):
        title, data = memory_packet(self.backup, second - self.room.lineup.start(second))
        return Packet(second, Source.MEMORY, title, data)

    def recover_output(self, second, publish):
        # A failed receipt or metadata read must not replace audio already sent.
        # A pre-publication failure still advances the in-process watermark.
        if self.latest is None or second > self.latest.second:
            packet = self.backup_packet(second)
            publish(packet)
            self.latest = packet
        return self.latest

    def emit(self, second, publish):
        """Publish once for the present second. Never replay missed audio as live."""
        # Publishing and storing its receipt are separate effects. Even if SQLite
        # refuses the receipt, do not publish this packet twice in this process.
        # Leave cursor at the last committed end so the gap remains observable.
        last = self.last_second
        if last is not None and second <= last:
            # Multiple wakes in one second are normal. Once the clock moves
            # backwards, remain paused until the first *new* second.
            if second < last and self.resume_at is None:
                self.resume_at = last + 1
                self.pending_pauses[self.resume_at] = second
            return
        self.resume_at = None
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
        return packet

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
        editions = self.room.grid(stamp, now=now)
        for edition in editions:
            coverage = self.coverage(edition["start"], now)
            edition["emitted_seconds"] = coverage["emitted_seconds"]
            edition["unobserved_seconds"] = coverage["unobserved_seconds"]
        return editions
