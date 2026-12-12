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
from air_link import (IDENT_LEAD, INTERVAL_TICK, LEASE, MUSIC_OPENING, SHORT_IDENT,
                      SWITCH_MARGIN, Link, audio_file, cue)
from exchange import directory, packet, token
from journal import Journal
from radio_plan import KST, SLOT, Plan, exact, identity, plain
from speech_service import Voices
from retention import maintain
from stage import exclusive

LOG = logging.getLogger("intervals")
NOTICE_LEAD = 25


def track_stamp(info):
    return (info.st_dev, info.st_ino, info.st_size, info.st_mtime_ns, info.st_ctime_ns)


class Intervals:
    def __init__(self, journal, folder, plan, audio, voices):
        self.j = journal
        self.db = journal.db
        self.plan = plan
        self.audio = audio
        self.voices = voices
        self.link = Link(journal, plan, folder, None)
        self.cover = None
        self.upcoming = None
        self.expected = None
        self.too_short = None
        self.rejected = {}
        self.link.path = self.j.root / "interval.json"
        self.track = None
        self.item = None
        self.db.execute("""CREATE TABLE IF NOT EXISTS intervals(
          ticket TEXT PRIMARY KEY,start INTEGER NOT NULL,host TEXT NOT NULL,words TEXT NOT NULL,
          title TEXT NOT NULL,track TEXT NOT NULL,announced REAL NOT NULL,recording TEXT NOT NULL,
          size INTEGER NOT NULL,retired INTEGER,played REAL,ended REAL)""")
        self.db.execute("CREATE INDEX IF NOT EXISTS by_interlude ON intervals(played) WHERE played IS NOT NULL")

    def gap(self, now):
        return self.link.gap(now)

    def continuous(self, now):
        last = self.link.last
        return (last and last["item"] == self.item and 0 <= now - last["updated"] < LEASE
                and packet(self.link.path) == last)

    def catalogue(self):
        choices = {}
        for row in json.loads((self.audio / "catalog.json").read_bytes()):
            exact(row, ("digest", "key", "title", "seconds", "genre"))
            digest = token(row["digest"])
            if not 0 < row["seconds"] <= SLOT:
                raise ValueError("Invalid interval audio")
            plain(row["title"], 60)
            choices[digest] = row
        self.rejected = {k: v for k, v in self.rejected.items() if k in choices}
        return choices

    def verify_track(self, track):
        digest = track["digest"]
        path = self.audio / (digest + ".mp3")
        with audio_file(path, round(16000 * track["seconds"])) as source:
            stamp = track_stamp(os.fstat(source.fileno()))
            # Only remember a failed digest for these exact file attributes.
            # A repaired master is eligible immediately, even under the same name.
            if self.rejected.get(digest) == stamp:
                raise ValueError("Station track was replaced")
            if hashlib.file_digest(source, "sha256").hexdigest() != digest:
                self.rejected[digest] = stamp
                raise ValueError("Station track was replaced")
            if track_stamp(path.lstat()) != stamp:
                raise ValueError("Station track changed while reading")
        self.rejected.pop(digest, None)
        return stamp

    def pick(self):
        choices = self.catalogue()
        used = [r[0] for r in self.db.execute("SELECT track FROM intervals ORDER BY announced DESC LIMIT ?",
                                              (max(0, len(choices) - 1),))]
        while choices:
            # Relax rotation when a corrupt candidate leaves fewer playable songs.
            recent = set(used[:len(choices) - 1])
            song = secrets.choice([row for key, row in choices.items() if key not in recent])
            try:
                self.verify_track(song)
                return song
            except (OSError, ValueError):
                del choices[song["digest"]]
        raise ValueError("No playable station originals are installed")

    def stop(self, now):
        task, self.upcoming, self.expected = self.upcoming, None, None
        if task:
            task.cancel()
            task.add_done_callback(lambda t: None if t.cancelled() else t.exception())
        try:
            self.finish(now)
        finally:
            self.cover = None

    def finish(self, now):
        previous, self.item, self.track = self.item, None, None
        last = self.link.last
        self.link.send(now, None)
        if previous:
            ended = min(now, previous["until"], previous["start"] + SLOT)
            if self.cover:
                ended = min(ended, self.cover.deadline)
            if last and last["item"] == previous:
                ended = min(ended, last["updated"] + LEASE)
            with self.db:
                self.db.execute("UPDATE intervals SET ended=MAX(announced,coalesce(played,announced),?) WHERE ticket=?",
                                (ended, previous["ticket"]))

    async def prepare(self, gap):
        if self.link.gap(time.time(), preparing=True) != gap:
            return None
        start, closing = gap.start, gap.closing
        song = self.pick()
        show = self.plan.brief(start + SLOT if closing else start)
        title = song["title"]
        lead = ""
        if closing:
            source = self.link.source(time.time(), closing=True)
            if not source:
                return None
            next_up = datetime.fromtimestamp(show["start"], KST).strftime("%H시 ")
            if source[-1]:
                lead = f'{next_up}{show["title"]}에 만나요. '
            intro = (f'다음 방송은 {next_up}{show["title"]}입니다.' if source[-1]
                     else "이번 방송 함께해 주셔서 감사합니다.")
        else:
            intro = f'{show["title"]}, 잠시 뒤에 이야기를 이어갑니다.'
        count, = self.db.execute("SELECT count(*) FROM intervals WHERE start=?", (start,)).fetchone()
        words = (
            f'여기는 주파수 이십사. {intro} 그사이 들으실 곡은 방송국이 직접 만든 연주곡, {title}입니다.',
            f'{intro} 지금은 주파수 이십사가 만든 곡, {title} 들으며 쉬어 가세요.',
            f'여러분은 주파수 이십사를 듣고 계십니다. {intro} 먼저 방송국 자작곡, {title}입니다.',
            f'{intro} 주파수 이십사에서 직접 만든 연주곡 한 곡 들려드릴게요. {title}.',
        )[count % 4]
        if gap.deadline - time.time() <= 15 + IDENT_LEAD:
            words = f'{lead}방송국 자작곡, {title}입니다.'

        task = asyncio.current_task()

        def authorized():
            return (self.upcoming is task and self.expected == gap
                    and self.link.gap(time.time(), worker=True, preparing=True) == gap)

        if not authorized():
            return None
        if self.j.mode == "live":
            recording = await self.voices.produce("station", words, live=authorized)
        else:
            recording = await self.voices.produce("station", words)
        return (song, words, recording) if recording else None

    async def announce(self, gap):
        task = self.upcoming
        if task is None:
            self.expected = gap
            self.upcoming = task = asyncio.create_task(self.prepare(gap))
            # Let an immediately available recording run on this same tick.
            await asyncio.sleep(0)
        if self.upcoming is not task or self.expected != gap or not task.done():
            return
        self.upcoming = self.expected = None
        prepared = None if task.cancelled() else task.result()
        if not prepared or self.gap(time.time()) != gap:
            return
        song, words, recording = prepared
        key = identity("station-id", self.j.mode, gap.start, gap.invitation, secrets.token_hex(16))
        registered = False
        try:
            recording.save(self.j.audio, key)
            try:
                checked = self.verify_track(song)
            except (OSError, ValueError):
                return
            now = time.time()
            if self.gap(now) != gap:
                return
            if now + recording.seconds + MUSIC_OPENING + SWITCH_MARGIN >= gap.deadline:
                self.too_short = gap
                return
            with self.db:
                self.db.execute("""INSERT INTO intervals(ticket,start,host,words,title,track,announced,recording,size)
                                 VALUES (?,?,?,?,?,?,?,?,?)""",
                                (key, gap.start, gap.host, words, song["title"], song["digest"], now,
                                 recording.digest, len(recording.body)))
                # The DB lock may have taken time. Recheck membership and the
                # file we just hashed without holding the lock for a full read.
                path = self.audio / (song["digest"] + ".mp3")
                if self.catalogue().get(song["digest"]) != song or track_stamp(path.lstat()) != checked:
                    self.db.rollback()
                    return
            registered = True
        finally:
            if not registered:
                (self.j.audio / (key + ".mp3")).unlink(missing_ok=True)
        now = time.time()
        self.cover, self.track = gap, song
        self.item = cue(self.j.mode, key, "voice", now, recording.seconds, gap.host, gap.invitation,
                        "주파수 24", words, None, recording)
        self.item.update(interval="notice", title=song["title"], generation=gap.generation)
        try:
            with exclusive(self.j.root):
                now = time.time()
                if (self.gap(now) != gap or self.item["until"] + MUSIC_OPENING + SWITCH_MARGIN >= gap.deadline
                        or track_stamp(path.lstat()) != checked or not self.publish(now)):
                    self.stop(time.time())
                    return
        except BlockingIOError:
            self.stop(time.time())
            return
        LOG.info("station identification before %s", song["title"])

    def publish(self, now):
        self.link.send(now, self.item)
        published = time.time()
        return published < self.item["until"] and self.continuous(published) and self.gap(published) == self.cover

    def play(self):
        record, track = self.item, self.track
        key = record["ticket"]
        notice = self.j.audio / (key + ".mp3")
        with audio_file(notice, round(8000 * (record["until"] - record["started"]))) as source:
            if hashlib.file_digest(source, "sha256").hexdigest() != record["digest"]:
                raise ValueError("Station notice was replaced")
        self.verify_track(track)
        # The marker is provisional until the same transaction commits. Link.read
        # checks the placement before serving it, including after a failed commit.
        committed = False
        try:
            with self.db:
                self.db.execute("BEGIN IMMEDIATE")
                now = time.time()
                if now < record["until"] or not self.continuous(now) or self.gap(now) != self.cover:
                    return
                row = self.db.execute("""UPDATE intervals SET played=?
                    WHERE ticket=? AND start=? AND host=? AND recording=? AND track=?
                    AND played IS NULL AND ended IS NULL""",
                    (now, key, record["start"], record["host"], record["digest"], track["digest"]))
                if row.rowcount != 1:
                    self.item = None  # Never stamp an end time on a different or completed placement.
                    return
                self.item = {**record, "started": now, "until": now + track["seconds"], "interval": "music",
                             "digest": track["digest"], "id": identity("air", self.j.mode, key, "interval")}
                if not self.publish(now):
                    self.db.rollback()
                    return
            committed = True
        except sqlite3.Error:
            # Do not attempt another write to a locked journal during cleanup.
            self.item = None
            raise
        finally:
            if not committed:
                self.stop(time.time())
        LOG.info("station original %s", track["title"])

    async def tick(self, now):
        gap = self.gap(now)
        if (self.cover and gap != self.cover) or (self.item and not self.continuous(now)):
            self.stop(now)
            return
        if not gap:
            standby = self.link.gap(now, preparing=True)
            if (not standby and self.upcoming and self.upcoming.done()
                    and self.link.gap(now, retaining=True) == self.expected):
                return
            if not standby or self.expected != standby:
                self.stop(now)
            if standby and not self.upcoming:
                self.expected = standby
                self.upcoming = asyncio.create_task(self.prepare(standby))
            return
        if self.expected and gap != self.expected:
            self.stop(now)
            return
        if self.item and self.item["until"] <= now:
            if self.item["interval"] == "music":
                self.finish(now)
            else:
                self.play()
                if not self.item:
                    return
        elif self.item:
            self.link.send(now, self.item)
        if not self.item:
            if gap.deadline - now > SHORT_IDENT and self.too_short != gap:
                await self.announce(gap)
            elif self.upcoming:
                self.stop(now)
            return
        if (self.item["interval"] == "music" and self.upcoming is None
                and self.item["until"] - now <= NOTICE_LEAD and gap.deadline - self.item["until"] > 15):
            self.expected = gap
            self.upcoming = asyncio.create_task(self.prepare(gap))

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
                await asyncio.sleep(INTERVAL_TICK)
        finally:
            task = self.upcoming
            try:
                self.stop(time.time())
            finally:
                if task:
                    await asyncio.gather(task, return_exceptions=True)


async def run(args):
    home = directory(args.home)
    folder = directory(home / "exchange")
    asyncio.get_running_loop().add_signal_handler(signal.SIGTERM, asyncio.current_task().cancel)
    audio = directory(home / "intervals")
    with exclusive(audio), contextlib.closing(Journal(directory(home / "records"), "live")) as journal:
        service = Voices(home, args.ffmpeg, key=os.environ.pop("ELEVENLABS_API_KEY", None))
        cleanup = asyncio.create_task(maintain(home / "records"))
        try:
            await Intervals(journal, folder, Plan.load(), audio, service).run()
        finally:
            cleanup.cancel()
            await asyncio.gather(cleanup, return_exceptions=True)


if __name__ == "__main__":
    os.umask(0o077)
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--home", type=Path, required=True)
    parser.add_argument("--ffmpeg", type=Path, required=True)
    parser.add_argument("--mode", choices=("live",), required=True)
    logging.basicConfig(format="%(asctime)s %(message)s", level=logging.INFO)
    with contextlib.suppress(asyncio.CancelledError):
        asyncio.run(run(parser.parse_args()))
