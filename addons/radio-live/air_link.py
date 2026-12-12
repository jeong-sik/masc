"""Published clock between the private studio and the separately replaceable website."""

from contextlib import contextmanager
import hashlib
import os
import secrets
import sqlite3
import stat
from typing import NamedTuple

from exchange import assignment, current_call, packet, publish, roster, token
from panel_link import panel_grant
from radio_plan import SLOT, identity, slot

LEASE = 10
IDENT_LEAD = 5
# The recording's measured duration still has to fit at publication.
SHORT_IDENT = 5
INTERVAL_TICK = .4
# Allow the beginning of an announced original to be heard, then yield to the DJ.
MUSIC_OPENING = 5
SWITCH_MARGIN = 2 * INTERVAL_TICK


class Gap(NamedTuple):
    start: int
    host: str
    invitation: str
    closing: bool
    deadline: int
    generation: str
    opening_from: str | None = None


@contextmanager
def audio_file(path, size):
    fd = os.open(path, os.O_RDONLY | os.O_NOFOLLOW | os.O_NONBLOCK)
    with os.fdopen(fd, "rb") as stream:
        info = os.fstat(fd)
        if (not stat.S_ISREG(info.st_mode) or info.st_mode & 0o077 or info.st_uid != os.geteuid()
                or info.st_size != size):
            raise ValueError("Invalid private audio")
        yield stream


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

    def source(self, now, closing):
        start = slot(now)
        bookings = roster(self.folder, self.plan)
        host = assignment(bookings, start)
        if not host or host["accepted"] > now:
            return None
        if closing:
            if packet(self.folder / "microphone.json") is not None:
                return None
            # A change to the next booking invalidates an in-flight show announcement.
            following = assignment(bookings, start + SLOT)
            ticket = following["invitation"] if following and following["accepted"] <= now else None
            deadline = start + SLOT
        else:
            call = current_call(self.folder, self.plan, now, bookings)
            if not call or call["mode"] != self.mode or call["start"] != start:
                return None
            ticket, deadline = call["ticket"], call["deadline"]
        return (start, host["host"], host["invitation"], closing, deadline, ticket)

    def opening_origin(self, now):
        """Identify the exact previous close while its studio is still running."""
        last = self.last
        if (not last or not last.get("closing") or last["item"] is not None
                or not 0 <= now - last["updated"] < LEASE
                or slot(last["updated"]) + SLOT != slot(now)):
            return None
        try:
            prior = self.gap(last["updated"])
        except (OSError, ValueError, KeyError, TypeError, RecursionError, sqlite3.Error):
            # A damaged previous clock cannot delay a fresh live microphone.
            return None
        if prior and prior.closing and prior.generation == last["generation"]:
            return prior.generation
        return None

    def send(self, now, item, *, stopped=False, closing=False, transfer_end=None, prepare=False,
             before_replace=None, opening_from=None):
        record = {"updated": now, "format": self.plan.revision, "item": item}
        if transfer_end is not None:
            if not item or item["kind"] != "song" or not now < transfer_end <= now + LEASE:
                raise ValueError("Only running songs can cross a short handover")
            record["transfer_end"] = transfer_end
        elif self.last and "transfer_end" in self.last and self.last["item"] == item:
            record["transfer_limit"] = self.last["transfer_end"]
        primary = self.path == self.journal.root / "current.json"
        # A song awaiting its next microphone or a sign-off can grant preparation.
        # The original cue remains the sole route until it has actually completed.
        standby = (prepare and transfer_end is None and item
                   and ((not closing and item["kind"] == "song")
                        or (closing and item["kind"] == "voice" and item.get("sign_off") is True
                            and not item.get("appearance") and not item["song"]))
                   and 0 < item["until"] - now <= IDENT_LEAD)
        if primary and (item is None or standby) and not stopped:
            source = self.source(now, closing)
            if source and (not closing or standby or self.journal.closed_show(source[0])):
                if not standby or (item["host"] == source[1] and item["invitation"] == source[2]
                                   and item["start"] == source[0] and item["until"] + SHORT_IDENT < source[4]):
                    record.update(scope=identity(self.mode, source), closing=closing)
        same = (self.last and item == self.last["item"] and record.get("scope") == self.last.get("scope")
                and self.last.get("transfer_end") == transfer_end
                and 0 <= now - self.last["updated"] < LEASE)
        if same and now - self.last["updated"] < LEASE / 3:
            return
        if "scope" in record:
            handoff = (item is None and self.last and self.last.get("scope") == record["scope"]
                       and self.last["item"] and self.last.get("closing") == closing
                       and now >= self.last["item"]["until"] and 0 <= now - self.last["updated"] < LEASE
                       and packet(self.path) == self.last)
            record["generation"] = self.last["generation"] if same or handoff else secrets.token_hex(32)
            # This hint can accompany only the first gap of the new programme.
            # The previous permission itself always ends on the hour.
            if item is None and not closing:
                origin = self.last.get("opening_from") if same else opening_from
                if origin:
                    record["opening_from"] = token(origin)
        # A stopped clock must also turn off receivers that predate gap grants.
        inactive = primary and item is None and "scope" not in record
        try:
            publish(self.path, None if inactive else record, before_replace=before_replace)
        except OSError:
            self.last = None
            if inactive:
                self.path.unlink(missing_ok=True)
            raise
        self.last = record

    def gap(self, now, *, worker=False, preparing=False, retaining=False):
        """Only an unbroken studio lease for this exact microphone can cover a gap."""
        path = self.journal.root / "current.json"
        doc = packet(path)
        if (not doc or doc["format"] != self.plan.revision or not doc.get("generation")
                or not 0 <= now - doc["updated"] < LEASE):
            return None
        item = doc["item"]
        if item is not None:
            if "transfer_end" in doc:
                return None
            if doc["closing"]:
                if (item["kind"] != "voice" or item.get("sign_off") is not True
                        or item.get("appearance") or item["song"]):
                    return None
            elif item["kind"] != "song":
                return None
            remaining = item["until"] - now
            # A completed recording may wait one studio tick for the actual
            # yield. This never extends permission to synthesize or broadcast.
            if preparing:
                if not 0 < remaining <= IDENT_LEAD:
                    return None
            elif not (retaining and not worker and -.25 <= remaining <= 0):
                return None
        source = self.source(now, doc["closing"])
        if not source or doc["scope"] != identity(self.mode, source):
            return None
        # Preparation can overlap the sign-off. Playout requires a completed close.
        # Provider threads only check the studio grant, never its SQLite handle.
        if doc["closing"] and item is None and not worker and not self.journal.closed_show(source[0]):
            return None
        latest = packet(path)
        if not isinstance(latest, dict) or latest.get("generation") != doc["generation"]:
            return None
        origin = token(doc["opening_from"]) if "opening_from" in doc else None
        return Gap(*source[:-1], token(doc["generation"]), origin)

    def interlude_until(self, now):
        """Protect only the current announcement and its first bars, never a stale grant."""
        gap = self.gap(now)
        if not gap or gap.closing:
            return now
        doc = packet(self.journal.root / "interval.json")
        if not doc or doc["format"] != self.plan.revision or not 0 <= now - doc["updated"] < LEASE:
            return now
        item = doc["item"]
        if not item or item.get("generation") != gap.generation or item["started"] > now:
            return now
        if item.get("interval") == "notice":
            # The studio can tick first at the instant the notice ends. Give
            # the interval process a chance to replace the notice with music.
            if now < item["until"] + SWITCH_MARGIN:
                return min(gap.deadline, item["until"] + SWITCH_MARGIN + MUSIC_OPENING)
        elif item.get("interval") == "music" and self.read(now):
            return min(gap.deadline, item["until"], item["started"] + MUSIC_OPENING)
        return now

    def read(self, now):
        try:
            doc = packet(self.path)
            if not doc or doc["format"] != self.plan.revision or not 0 <= now - doc["updated"] < LEASE:
                return None
            item = doc["item"]
            interval = item is None
            if interval:
                secondary = packet(self.journal.root / "interval.json")
                if (not secondary or secondary["format"] != self.plan.revision
                        or not 0 <= now - secondary["updated"] < LEASE):
                    return None
                item = secondary["item"]
                if not item or item["kind"] != "voice" or item.get("interval") not in ("notice", "music"):
                    return None
            if not item or item["kind"] not in ("voice", "song"):
                return None
            bookings = roster(self.folder, self.plan)
            host = assignment(bookings, slot(now))
            if "next_invitation" in item:
                following = assignment(bookings, slot(now) + SLOT)
                if not following or following["accepted"] > now or following["invitation"] != item["next_invitation"]:
                    return None
            if (not host or host["invitation"] != item["invitation"] or host["host"] != item["host"]
                    or item["mode"] != self.mode or item["start"] != slot(now)
                    or not item["started"] <= now < item["until"]
                    or item["id"] != identity("air", self.mode, token(item["ticket"]),
                                               "interval" if item.get("interval") == "music" else item["kind"])):
                return None
            valid = min(doc["updated"] + LEASE, item["until"], item["start"] + SLOT)
            if "transfer_end" in doc:
                if interval or item["kind"] != "song" or not now < doc["transfer_end"] <= doc["updated"] + LEASE:
                    return None
                valid = min(valid, doc["transfer_end"])
            if item.get("appearance"):
                grant = panel_grant(self.folder, self.plan, now)
                if not grant:
                    return None
                agreement, expires = grant
                valid = min(valid, expires)
                if (self.mode != "live" or item["kind"] != "voice" or interval
                        or item["ticket"] != agreement["ticket"] or item["speaker"] != agreement["guest"]
                        or item["words"] != agreement["words"] or item["until"] > agreement["deadline"]):
                    return None
            elif not interval and item["speaker"] != item["host"]:
                return None
            if item["kind"] == "song":
                if item["song"] not in self.library.songs:
                    return None
                # A bounded transfer bridges two studios while the old placement
                # is retired. Ordinary clocks require the committed active row.
                if "transfer_end" not in doc:
                    db = self.journal.db
                    if db.in_transaction:
                        return None
                    row = db.execute("""SELECT until FROM active_music JOIN music USING(ticket)
                            WHERE ticket=? AND start=? AND placed=? AND video=?""",
                            (item["ticket"], item["start"], item["started"], item["song"])).fetchone()
                    if not row:
                        return None
                    if row[0] != item["until"]:
                        # While confirmation is in progress only the old grant survives.
                        if row[0] != doc.get("transfer_limit") or not now < row[0] <= doc["updated"] + LEASE:
                            return None
                        valid = min(valid, row[0])
            if interval:
                gap = self.gap(now)
                if not gap or item.get("generation") != gap.generation:
                    return None
                if item["interval"] == "music":
                    db = self.journal.db
                    if db.in_transaction or not db.execute("""SELECT 1 FROM intervals
                            WHERE ticket=? AND start=? AND host=? AND track=? AND played=? AND ended IS NULL""",
                            (item["ticket"], item["start"], item["host"], item["digest"], item["started"])).fetchone():
                        return None
                valid = min(valid, secondary["updated"] + LEASE, gap.deadline)
            elif item.get("interval"):
                return None
            return {**item, "valid_until": valid}
        except (OSError, ValueError, KeyError, TypeError, RecursionError, sqlite3.Error):
            return None

    def public(self, now):
        item = self.read(now)
        if not item:
            return {"kind": "waiting"}
        view = {k: item[k] for k in ("id", "started", "until", "valid_until", "words", "kind")}
        view["host"] = item["speaker"]
        if item.get("appearance"):
            view["panel"] = True
        if item.get("interval"):
            view.update(interval=item["interval"], title=item["title"])
        if item["kind"] == "song":
            view["song"] = self.library.songs[item["song"]].public()
        return view

    def speech(self, key, now):
        item = self.read(now)
        if not item or item["id"] != key or item["kind"] != "voice":
            return None
        source = self.journal.audio / (token(item["ticket"]) + ".mp3")
        bed = item.get("interval") == "music"
        if bed:
            source = self.journal.root.parents[1] / "intervals" / (token(item["digest"]) + ".mp3")
        size = round((item["until"] - item["started"]) * (16000 if bed else 8000))
        try:
            with audio_file(source, size) as stream:
                body = stream.read(size)
        except (OSError, ValueError):
            return None
        if hashlib.sha256(body).hexdigest() != item["digest"]:
            return None
        current = self.read(now)
        return body if current and current["id"] == key else None

    def report(self, key, outcome, now, receipt=None):
        item = self.read(now)
        if not item or key != item["id"] or item["kind"] != "song":
            return False
        return self.journal.report(now, item["ticket"], outcome, receipt)
