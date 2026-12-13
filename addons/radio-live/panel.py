"""A booked guest speaks once, just before the presenter's live reply."""

import asyncio
from contextlib import suppress
import sqlite3

from air_link import cue
from exchange import packet, publish
from panel_link import current_panel, result_path


class Panel:
    def __init__(self, stage, journal, voices):
        self.stage = stage
        self.j = journal
        self.voices = voices
        self.offer = None
        self.job = None
        self.retiring = set()
        self.storage = journal.db
        self.storage.execute("""CREATE TABLE IF NOT EXISTS appearances(
            ticket TEXT PRIMARY KEY, start INTEGER NOT NULL,source TEXT NOT NULL,host TEXT NOT NULL,
            guest TEXT NOT NULL,question TEXT NOT NULL,words TEXT NOT NULL,accepted INTEGER NOT NULL,
            voiced REAL NOT NULL,until REAL NOT NULL,recording TEXT NOT NULL,size INTEGER NOT NULL,
            retired INTEGER,ended REAL,status TEXT NOT NULL,exported INTEGER)""")
        self.flush()

    def flush(self):
        for row in self.storage.execute("""SELECT * FROM appearances
                       WHERE exported IS NULL AND ended IS NOT NULL""").fetchall():
            key = row["ticket"]
            publish(result_path(self.stage.folder, key), {
                "ticket": key, "started": row["voiced"], "ended": row["ended"], "completed": row["status"] == "finished"})
            with self.storage:
                self.storage.execute("UPDATE appearances SET exported=1 WHERE ticket=?", (key,))

    def interrupted(self, now):
        with self.storage:
            self.storage.execute("""UPDATE appearances SET status='cut',ended=MAX(voiced,MIN(until,?))
                                    WHERE status='speaking'""", (now,))
        self.flush()

    def available(self, now, after):
        if self.stage.mode != "live":
            return None
        data = current_panel(self.stage.folder, self.stage.plan, now)
        if (not data or after + 65 >= data["deadline"]
                or self.storage.execute("SELECT 1 FROM appearances WHERE ticket=?", (data["ticket"],)).fetchone()):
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
        with suppress(OSError):
            self.flush()

    async def synthesize(self, offer):
        def permitted():
            return self.offer is offer and self.active(offer)
        if not permitted():
            return None
        return await self.voices.produce(offer["guest"], offer["words"], panel=True, live=permitted)

    def take(self, on, lead):
        offer = self.offer
        if not offer:
            return None
        if not self.active(offer):
            raise ValueError("Panel consent changed")
        if self.job is None:
            if on and on["until"] - self.stage.clock() > lead:
                return None
            self.job = asyncio.create_task(self.synthesize(offer))
        if not self.job.done() or on:
            return None
        audio = self.job.result()
        if audio is None or not self.active(offer):
            raise ValueError("Panel consent changed during synthesis")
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
