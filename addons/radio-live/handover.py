"""Short-lived operator transfer of a running *external song* to a new studio.

No microphone, queued answer, MP3, consent document or future selection moves.
The one-use request expires with the original studio heartbeat.
"""

import argparse
from contextlib import closing
import os
from pathlib import Path
import time

from air_link import LEASE, Link, cue
from exchange import assignment, directory, packet, publish, roster, token
from journal import Journal
from radio_plan import Plan, slot
from selection import Library


def request(link, now):
    if link.mode != "live" or packet(link.folder / "microphone.json") is not None:
        raise ValueError("Choose a running live song with no open microphone")
    item = link.read(now)
    if not item or item["kind"] != "song" or item["until"] <= now + LEASE:
        raise ValueError("No running song available to transfer")
    key = item["ticket"]
    if not link.journal.db.execute("SELECT 1 FROM active_music WHERE ticket=?", (key,)).fetchone():
        raise ValueError("No such placement")
    publish(link.journal.root / "transfer.json", {
        "requested": now, "expires": item.pop("valid_until"), "item": item})


def transferring(link, item, now):
    """A planned stop may keep the existing lease, but never renew it."""
    try:
        request = packet(link.journal.root / "transfer.json")
        if (not request or not item or link.mode != "live" or item["kind"] != "song"
                or not request["requested"] <= now < request["expires"] <= request["requested"] + LEASE
                or request["item"] != item):
            return False
        published = link.read(now)
        if not published or published.pop("valid_until") < request["expires"] or published != item:
            return False
        link.send(now, item, transfer_end=request["expires"])
        return True
    except (ValueError, OSError, KeyError, TypeError, RecursionError):
        return False


def resume(link, now, *, clock=None):
    journal = link.journal
    path = journal.root / "transfer.json"
    handoff = packet(path)
    if not handoff:
        return None
    path.unlink()
    item = handoff["item"]
    if (link.mode != "live" or not handoff["requested"] <= now < handoff["expires"] <= handoff["requested"] + LEASE
            or item["kind"] != "song" or item["start"] != slot(now) or not item["started"] <= now < item["until"]):
        return None
    key = token(item["ticket"])
    host = assignment(roster(link.folder, link.plan), slot(now))
    if not host or host["host"] != item["host"] or host["invitation"] != item["invitation"]:
        return None
    song = link.library.songs.get(item["song"])
    if not song:
        return None
    with journal.db:
        journal.db.execute("BEGIN IMMEDIATE")
        retired = journal.db.execute("""SELECT * FROM transitions WHERE ticket=? ORDER BY seq DESC LIMIT 1""",
                                     (key,)).fetchone()
        row = journal.db.execute("""SELECT m.*, b.host,b.words FROM music m JOIN breaks b USING(ticket)
                                 WHERE m.ticket=? AND m.start=? AND b.status='finished'""",
                                 (key, item["start"])).fetchone()
        if (not row or not retired or retired["action"] != "studio_closed"
                or not handoff["requested"] <= retired["at"] == row["until"] <= now
                or journal.db.execute("SELECT 1 FROM active_music").fetchone() or row["video"] != song.video
                or row["host"] != host["host"] or journal.selection(key)["seconds"] != song.seconds):
            return None
        restored = cue("live", key, "song", row["placed"], song.seconds, row["host"], host["invitation"],
                       row["host"], row["words"], song)
        if (restored != item or clock is not None and not now <= clock() < handoff["expires"]
                or assignment(roster(link.folder, link.plan), slot(now)) != host):
            return None
        # Keep the old limit visible to independent readers throughout the first
        # ordinary clock replacement. A file rename alone cannot extend this grant.
        journal.db.execute("UPDATE music SET until=? WHERE ticket=?", (handoff["expires"], key))
        journal.db.execute("INSERT INTO active_music VALUES(1,?)", (key,))
        journal.db.execute("INSERT INTO transitions(at,start,ticket,action) VALUES(?,?,?,'studio_transferred')",
                           (now, item["start"], key))
    # Do not revive a lapsed transfer even if the journal commit was slow.
    if clock:
        at = clock()
        if (not now <= at < handoff["expires"] or assignment(roster(link.folder, link.plan), slot(at)) != host):
            journal.cut(key, at, "transfer_expired")
            return None
        link.send(at, item, transfer_end=handoff["expires"])
        after = clock()
        if not at <= after < handoff["expires"] or not link.read(after):
            journal.cut(key, after, "transfer_expired")
            link.send(after, None, stopped=True)
            return None
    return item


def confirm(link, item, now, deadline, clock):
    """Release the first ordinary clock only after its replacement succeeded in time."""
    db = link.journal.db
    with db:
        db.execute("BEGIN IMMEDIATE")
        changed = db.execute("""UPDATE music SET until=? WHERE ticket=? AND until=?
                             AND ticket IN (SELECT ticket FROM active_music)""",
                             (item["until"], item["ticket"], deadline))
        if (changed.rowcount != 1 or not link.last or link.last.get("transfer_limit") != deadline
                or packet(link.path) != link.last or not now <= clock() < deadline):
            raise TimeoutError("Song transfer expired")


if __name__ == "__main__":
    os.umask(0o077)
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--home", type=Path, required=True)
    home = directory(parser.parse_args().home)
    with closing(Journal(directory(home / "records"), "live")) as journal:
        link = Link(journal, Plan.load(), directory(home / "exchange"), Library())
        request(link, time.time())
