"""Published clock between the private studio and the separately replaceable website."""

import hashlib
import os
import stat

from exchange import assignment, packet, publish, roster, token
from radio_plan import identity, slot

LEASE = 10


def cue(mode, ticket, kind, now, seconds, host, invitation, speaker, words, song, recording=None):
    return {"mode": mode, "start": slot(now), "kind": kind, "ticket": token(ticket),
            "id": identity("air", mode, ticket, kind), "started": now, "until": now + seconds,
            "host": host, "invitation": invitation, "speaker": speaker, "words": words,
            "song": song.video if song else None, "digest": recording.digest if recording else None}


class Link:
    def __init__(self, journal, plan, folder, library):
        self.journal = journal
        self.mode = journal.mode
        self.plan = plan
        self.folder = folder
        self.library = library
        self.path = journal.root / "current.json"
        self.last = None

    def send(self, now, item):
        record = {"updated": now, "format": self.plan.revision, "item": item}
        if (self.last and item == self.last["item"]
                and 0 <= now - self.last["updated"] < LEASE/3):
            return
        publish(self.path, record)
        self.last = record

    def read(self, now):
        try:
            doc = packet(self.path)
            if not doc or doc["format"] != self.plan.revision or not 0 <= now - doc["updated"] < LEASE:
                return None
            item = doc["item"]
            if not item or item["kind"] not in ("voice", "song"):
                return None
            host = assignment(roster(self.folder, self.plan), slot(now))
            if (not host or host["invitation"] != item["invitation"] or host["host"] != item["host"]
                    or item["mode"] != self.mode or item["start"] != slot(now)
                    or not item["started"] <= now < item["until"]
                    or item["id"] != identity("air", self.mode, token(item["ticket"]), item["kind"])):
                return None
            if item["kind"] == "song" and item["song"] not in self.library.songs:
                return None
            return item
        except (OSError, ValueError, KeyError, TypeError, RecursionError):
            return None

    def public(self, now):
        item = self.read(now)
        if not item:
            return {"kind": "waiting"}
        view = {k: item[k] for k in ("id", "started", "until", "words", "kind")}
        view["host"] = item["speaker"]
        if item["kind"] == "song":
            view["song"] = self.library.songs[item["song"]].public()
        return view

    def speech(self, key, now):
        item = self.read(now)
        if not item or item["id"] != key or item["kind"] != "voice":
            return None
        source = self.journal.audio / (token(item["ticket"]) + ".mp3")
        fd = os.open(source, os.O_RDONLY | os.O_NOFOLLOW | os.O_NONBLOCK)
        with os.fdopen(fd, "rb") as f:
            info = os.fstat(fd)
            if (not stat.S_ISREG(info.st_mode) or info.st_mode & 0o077 or info.st_uid != os.geteuid()
                    or info.st_size != round((item["until"]-item["started"]) * 8000)):
                return None
            body = f.read(info.st_size)
        return body if hashlib.sha256(body).hexdigest() == item["digest"] else None

    def report(self, key, outcome, now, receipt=None):
        item = self.read(now)
        if not item or key != item["id"] or item["kind"] != "song":
            return False
        return self.journal.report(now, item["ticket"], outcome, receipt)
