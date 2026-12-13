"""Live station IDs and disclosed original instrumentals during a signed hosting gap."""

import argparse
import asyncio
import contextlib
from datetime import datetime
import hashlib
import json
import logging
import os
from pathlib import Path
import secrets
import signal
import sqlite3
import sys
import time

sys.dont_write_bytecode = True
sys.path.insert(0, str(Path(__file__).resolve().parent))
from air_link import LEASE, Link, cue
from exchange import assignment, current_call, directory, packet, roster, token
from journal import Journal
from radio_plan import KST, SLOT, Plan, exact, identity, plain, slot
from speech_service import Voices
from stage import exclusive

LOG = logging.getLogger("intervals")


class Intervals:
    def __init__(self, journal, folder, plan, audio, voices):
        self.j = journal
        self.db = journal.db
        self.folder = folder
        self.plan = plan
        self.audio = audio
        self.voices = voices
        self.link = Link(journal, plan, folder, None)
        self.primary = self.link.path
        self.link.path = self.j.root / "interval.json"
        self.track = None
        self.item = None
        self.db.execute("""CREATE TABLE IF NOT EXISTS intervals(
          ticket TEXT PRIMARY KEY,start INTEGER NOT NULL,host TEXT NOT NULL,words TEXT NOT NULL,
          title TEXT NOT NULL,track TEXT NOT NULL,announced REAL NOT NULL,recording TEXT NOT NULL,
          size INTEGER NOT NULL,retired INTEGER,played REAL,ended REAL)""")

    def gap(self, now):
        doc = packet(self.primary)
        if (not doc or doc["format"] != self.plan.revision or doc["item"] is not None
                or not 0 <= now-doc["updated"] < LEASE):
            return None
        start = slot(now)
        bookings = roster(self.folder, self.plan)
        guest = assignment(bookings, start)
        if not guest or guest["accepted"] > now:
            return None
        closing = self.j.closed_show(start)
        call = current_call(self.folder, self.plan, now, bookings)
        if not closing and (not call or call["mode"] != self.j.mode or call["start"] != start):
            return None
        return (start, guest["host"], guest["invitation"], bool(closing))

    def pick(self):
        data = json.loads((self.audio / "catalog.json").read_bytes())
        choices = {}
        for row in data:
            exact(row, ("digest", "key", "title", "seconds", "genre"))
            digest = token(row["digest"])
            path = self.audio / (digest + ".mp3")
            if (path.is_symlink() or not path.is_file() or not 0 < row["seconds"] <= SLOT
                    or path.stat().st_size != round(16000 * row["seconds"])):
                raise ValueError("Invalid interval audio")
            plain(row["title"], 60)
            choices[digest] = row
        if not choices:
            raise ValueError("No station IDs are installed")
        used = [r[0] for r in self.db.execute("SELECT track FROM intervals ORDER BY announced DESC LIMIT ?",
                                              (len(choices)-1,))]
        pool = [row for key, row in choices.items() if key not in used]
        return secrets.choice(pool)

    def stop(self, now):
        previous, self.item, self.track = self.item, None, None
        self.link.send(now, None)
        if previous:
            with self.db:
                self.db.execute("UPDATE intervals SET ended=MAX(announced,?) WHERE ticket=?",
                                (now, previous["ticket"]))

    async def announce(self, gap):
        start, host, invitation, closing = gap
        song = self.pick()
        show = self.plan.brief(start + SLOT if closing else start)
        next_up = datetime.fromtimestamp(show["start"], KST).strftime("%H시 ") if closing else ""
        words = (f'여기는 주파수 이십사. 잠시 뒤 {next_up}{show["title"]}에서 만나요. '
                 f'그사이 들으실 곡은 방송국이 직접 만든 연주곡, {song["title"]}입니다.')
        def authorized():
            now = time.time()
            doc = packet(self.primary)
            if not doc or doc["item"] is not None or not 0 <= now - doc["updated"] < LEASE:
                return False
            booked = assignment(roster(self.folder, self.plan), slot(now))
            return bool(booked and start == slot(now) and booked["invitation"] == invitation)
        recording = await self.voices.produce("station", words, live=authorized)
        now = time.time()
        if recording is None or self.gap(now) != gap or now + recording.seconds >= start + SLOT:
            return
        key = identity("station-id", self.j.mode, start, invitation, secrets.token_hex(16))
        recording.save(self.j.audio, key)
        with self.db:
            self.db.execute("""INSERT INTO intervals(ticket,start,host,words,title,track,announced,recording,size)
                             VALUES (?,?,?,?,?,?,?,?,?)""",
                            (key, start, host, words, song["title"], song["digest"], now,
                             recording.digest, len(recording.body)))
        self.track = song
        self.item = cue(self.j.mode, key, "voice", now, recording.seconds, host, invitation,
                        "주파수 24", words, None, recording)
        self.item["interval"] = "notice"
        self.item["title"] = song["title"]
        self.link.send(now, self.item)
        LOG.info("station identification before %s", song["title"])

    async def tick(self, now):
        gap = self.gap(now)
        if (not gap or (self.item and (self.item["start"], self.item["host"],
                                       self.item["invitation"]) != gap[:3])):
            self.stop(now)
            return
        if self.item and self.item["until"] <= now:
            if self.item["interval"] == "music":
                self.stop(now)
            else:
                record = self.item
                key = record["ticket"]
                track = self.track
                path = self.audio / (track["digest"] + ".mp3")
                with path.open("rb") as source:
                    if hashlib.file_digest(source, "sha256").hexdigest() != track["digest"]:
                        raise ValueError("Station track was replaced")
                with self.db:
                    self.db.execute("UPDATE intervals SET played=? WHERE ticket=?", (now, key))
                self.item = {**record, "started": now, "until": now + track["seconds"], "interval": "music",
                             "digest": track["digest"], "id": identity("air", self.j.mode, key, "interval")}
                LOG.info("station original %s", track["title"])
        if not self.item:
            if gap[0]+SLOT-now > 15:
                await self.announce(gap)
        else:
            self.link.send(now, self.item)

    async def run(self):
        self.link.send(time.time(), None)
        try:
            while True:
                try:
                    await self.tick(time.time())
                except (OSError, ValueError, TypeError, KeyError, sqlite3.Error, RecursionError) as exc:
                    LOG.warning("Station identification unavailable (%s)", type(exc).__name__)
                    self.stop(time.time())
                    await asyncio.sleep(3)
                await asyncio.sleep(.4)
        finally:
            self.stop(time.time())


async def run(args):
    home = directory(args.home)
    folder = directory(home / "exchange")
    asyncio.get_running_loop().add_signal_handler(signal.SIGTERM, asyncio.current_task().cancel)
    audio = directory(home / "intervals")
    with exclusive(audio), contextlib.closing(Journal(directory(home / "records"), "live")) as journal:
        service = Voices(home, args.ffmpeg, key=os.environ.pop("ELEVENLABS_API_KEY", None))
        await Intervals(journal, folder, Plan.load(), audio, service).run()


if __name__ == "__main__":
    os.umask(0o077)
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--home", type=Path, required=True)
    parser.add_argument("--ffmpeg", type=Path, required=True)
    parser.add_argument("--mode", choices=("live",), required=True)
    logging.basicConfig(format="%(asctime)s %(message)s", level=logging.INFO)
    with contextlib.suppress(asyncio.CancelledError):
        asyncio.run(run(parser.parse_args()))
