"""A booked guest speaks once, just before the presenter's live reply."""

import asyncio
import json
import logging
import sqlite3

from air_link import cue
from exchange import publish
from panel_link import current_panel, placed, result_path
from radio_plan import slot


class Panel:
    def __init__(self, stage, journal, voices):
        self.stage = stage
        self.j = journal
        self.voices = voices
        self.offer = None
        self.job = None
        self.provider = None
        self.retiring = set()
        self.storage = journal.db
        self.storage.execute("""CREATE TABLE IF NOT EXISTS appearances(
            ticket TEXT PRIMARY KEY, start INTEGER NOT NULL,source TEXT NOT NULL,host TEXT NOT NULL,
            guest TEXT NOT NULL,question TEXT NOT NULL,words TEXT NOT NULL,accepted INTEGER NOT NULL,
            voiced REAL NOT NULL,until REAL NOT NULL,recording TEXT NOT NULL,size INTEGER NOT NULL,
            retired INTEGER,ended REAL,status TEXT NOT NULL,exported INTEGER)""")

        self.storage.execute("""CREATE TABLE IF NOT EXISTS failed_appearances(
            ticket TEXT PRIMARY KEY, at REAL NOT NULL, reason TEXT NOT NULL, exported INTEGER)""")
        self.storage.execute("""CREATE TABLE IF NOT EXISTS introductions_sent(ticket TEXT PRIMARY KEY)""")
        self.retry = 0

    def flush(self):
        if self.stage.mode != "live":
            return
        for row in self.storage.execute("""SELECT * FROM failed_appearances WHERE exported IS NULL""").fetchall():
            try:
                key = row["ticket"]
                publish(result_path(self.stage.folder, key), {
                    "ticket": key, "started": row["at"], "ended": row["at"], "completed": False})
                with self.storage:
                    self.storage.execute("UPDATE failed_appearances SET exported=1 WHERE ticket=?", (key,))
            except (OSError, ValueError, sqlite3.Error) as error:
                logging.warning("Panel failure receipt pending (%s)", type(error).__name__)
        # The programme journal itself is the introduction outbox. It can be
        # replayed after an interrupted handover without replaying any audio.
        for row in self.storage.execute("""SELECT m.ticket,m.start,b.host,b.words,m.placed,c.scope
                FROM music m JOIN breaks b USING(ticket) JOIN break_calls c USING(ticket)
                LEFT JOIN introductions_sent s USING(ticket)
                WHERE s.ticket IS NULL AND b.status='finished' AND m.start=?""",
                (slot(self.stage.clock()),)).fetchall():
            try:
                item = dict(row, invitation=json.loads(row["scope"])["invitation"])
                placed(self.stage.folder, item, row["placed"])
                with self.storage:
                    self.storage.execute("INSERT OR IGNORE INTO introductions_sent VALUES(?)", (row["ticket"],))
            except (OSError, ValueError, sqlite3.Error) as error:
                logging.warning("Introduction receipt pending (%s)", type(error).__name__)
        for row in self.storage.execute("""SELECT * FROM appearances
                       WHERE exported IS NULL AND ended IS NOT NULL""").fetchall():
            try:
                key = row["ticket"]
                publish(result_path(self.stage.folder, key), {
                    "ticket": key, "started": row["voiced"], "ended": row["ended"],
                    "completed": row["status"] == "finished"})
                with self.storage:
                    self.storage.execute("UPDATE appearances SET exported=1 WHERE ticket=?", (key,))
            except (OSError, ValueError, sqlite3.Error) as error:
                logging.warning("Appearance receipt pending (%s)", type(error).__name__)

    def interrupted(self, now):
        with self.storage:
            self.storage.execute("""UPDATE appearances SET status='cut',ended=MAX(voiced,MIN(until,?))
                                    WHERE status='speaking'""", (now,))
        self.flush()

    def available(self, now, after):
        if self.stage.mode != "live":
            return None
        try:
            data = current_panel(self.stage.folder, self.stage.plan, now)
        except (ValueError, OSError, KeyError, TypeError, RecursionError):
            return None
        if (not data or after + 65 >= data["deadline"]
                or self.storage.execute("SELECT 1 FROM appearances WHERE ticket=?", (data["ticket"],)).fetchone()
                or self.storage.execute("SELECT 1 FROM failed_appearances WHERE ticket=?", (data["ticket"],)).fetchone()):
            return None
        return data

    def active(self, offer):
        now = self.stage.clock()
        return (self.stage.mode == "live" and now >= self.stage.latest
                and current_panel(self.stage.folder, self.stage.plan, now) == offer)

    def cancel(self):
        self.offer = None
        job, self.job = self.job, None
        if job:
            job.cancel()
            self.retiring.add(job)
            job.add_done_callback(self.retiring.discard)
            job.add_done_callback(lambda task: None if task.cancelled() else task.exception())

    def finish(self, item, now, *, completed):
        end = max(item["started"], min(item["until"], now))
        with self.storage:
            self.storage.execute("""UPDATE appearances SET ended=?,status=?
                                    WHERE ticket=? AND status='speaking'""",
                                 (end, "finished" if completed else "cut", item["ticket"]))
        self.flush()

    async def synthesize(self, offer):
        def permitted():
            return self.offer is offer and self.active(offer)
        if not permitted():
            return None
        recording = await self.voices.produce(offer["guest"], offer["words"], panel=True, live=permitted)
        self.provider = self.voices.provider
        return recording

    def take(self, on, lead):
        try:
            return self.render(on, lead)
        except (ValueError, OSError, KeyError, TypeError, RecursionError) as error:
            # Never loop over the same failed guest at the expense of normal DJ turns.
            if self.offer:
                with self.storage:
                    self.storage.execute("INSERT OR IGNORE INTO failed_appearances VALUES(?,?,?,NULL)",
                                         (self.offer["ticket"], self.stage.clock(), type(error).__name__))
                self.flush()
            raise

    def render(self, on, lead):
        offer = self.offer
        if not offer:
            return None
        if not self.active(offer):
            raise ValueError("Panel consent changed")
        if self.job is None:
            if on and on["until"] - self.stage.clock() > lead:
                return None
            self.job = asyncio.create_task(self.synthesize(offer))
        if not self.job.done():
            return None
        audio = self.job.result()
        if audio is None or not self.active(offer):
            raise ValueError("Panel consent changed during synthesis")
        if on:
            return None
        key = offer["ticket"]
        audio.save(self.j.audio, key)
        try:
            now = self.stage.clock()
            if now + audio.seconds >= offer["deadline"] or not self.active(offer):
                raise ValueError("Guest no longer available")
            with self.storage:
                self.storage.execute("""INSERT INTO appearances(ticket,start,source,host,guest,question,words,
                   accepted,voiced,until,recording,size,status) VALUES(?,?,?,?,?,?,?,?,?,?,?,?,'speaking')""",
                    (key, offer["start"], offer["source"], offer["host"], offer["guest"], offer["question"],
                     offer["words"], offer["accepted"], now, now + audio.seconds, audio.digest, len(audio.body)))
        except (OSError, sqlite3.Error, ValueError, KeyError, TypeError):
            (self.j.audio / (key + ".mp3")).unlink(missing_ok=True)
            raise
        self.offer = self.job = None
        item = cue("live", key, "voice", now, audio.seconds, offer["host"], offer["invitation"],
                   offer["guest"], offer["words"], None, audio)
        return dict(item, appearance=True)
