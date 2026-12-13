"""An independent station's append-only transcripts and programme clock."""

import json
from pathlib import Path
import sqlite3

from exchange import directory, token
from radio_plan import DAY, canonical, number, slot

VOTES = ("enjoy", "music", "talk")


class Journal:
    def __init__(self, root, mode):
        if mode not in ("rehearsal", "live"):
            raise ValueError("Keep rehearsal and public records separate")
        self.mode = mode
        self.root = directory(Path(root) / mode)
        self.audio = directory(self.root / "speech")
        path = self.root / "programmes.db"
        if path.is_symlink():
            raise ValueError("Invalid archive")
        self.db = sqlite3.connect(path, timeout=.4)
        self.db.row_factory = sqlite3.Row
        self.db.executescript("""
          PRAGMA journal_mode=WAL;
          PRAGMA foreign_keys=ON;
          CREATE TABLE IF NOT EXISTS breaks(
            ticket TEXT PRIMARY KEY, start INTEGER NOT NULL, issued INTEGER NOT NULL, host TEXT NOT NULL,
            programme TEXT NOT NULL, status TEXT NOT NULL, submitted INTEGER, words TEXT, kind TEXT,
            next_song TEXT, voiced REAL, until REAL, recording TEXT, size INTEGER, retired INTEGER);
          CREATE INDEX IF NOT EXISTS by_shift ON breaks(start,issued);
          CREATE TABLE IF NOT EXISTS music(
            ticket TEXT PRIMARY KEY REFERENCES breaks(ticket), start INTEGER NOT NULL,
            placed REAL NOT NULL, until REAL NOT NULL, video TEXT NOT NULL, artist TEXT NOT NULL,
            title TEXT NOT NULL, starts INTEGER NOT NULL DEFAULT 0, failures INTEGER NOT NULL DEFAULT 0);
          CREATE INDEX IF NOT EXISTS by_placement ON music(placed DESC);
          CREATE TABLE IF NOT EXISTS choices(
            id TEXT PRIMARY KEY, start INTEGER NOT NULL, at REAL NOT NULL, selection TEXT NOT NULL,
            taken_by TEXT REFERENCES music(ticket));
          CREATE INDEX IF NOT EXISTS by_request ON choices(start,at);
          CREATE TABLE IF NOT EXISTS feedback(
            id TEXT PRIMARY KEY, start INTEGER NOT NULL, at REAL NOT NULL, vote TEXT NOT NULL);
          CREATE INDEX IF NOT EXISTS by_vote ON feedback(start,vote);
          CREATE TABLE IF NOT EXISTS transitions(
            seq INTEGER PRIMARY KEY, at REAL NOT NULL, start INTEGER NOT NULL,
            ticket TEXT, action TEXT NOT NULL);
        """)

    def close(self):
        self.db.close()

    def interrupted(self, now):
        """A fresh launch can only mark interrupted work. It must never resume a recording."""
        with self.db:
            self.db.execute("UPDATE breaks SET status='cancelled' WHERE status IN ('awaiting','submitted')")
            self.db.execute("""UPDATE breaks SET status='cut',until=MAX(voiced,MIN(until,?))
                               WHERE status='speaking'""", (now,))
            self.db.execute("UPDATE music SET until=MAX(placed,?) WHERE until>?", (now, now))

    def note(self, now, action, ticket=None):
        with self.db:
            self.db.execute("INSERT INTO transitions(at,start,ticket,action) VALUES(?,?,?,?)",
                            (now, slot(now), ticket, action))

    def begin(self, call, programme):
        with self.db:
            self.db.execute("""INSERT INTO breaks(ticket,start,issued,host,programme,status)
                               VALUES(?,?,?,?,?,'awaiting')""",
                            (call["ticket"], call["start"], call["issued"], call["host"], canonical(programme)))

    def submit(self, answer):
        with self.db:
            row = self.db.execute("""UPDATE breaks SET status='submitted',submitted=?,words=?,kind=?,next_song=?
                                   WHERE ticket=? AND status='awaiting'""",
                                  (answer["submitted"], answer["words"], answer["kind"],
                                   answer["next"]["id"] if answer["next"] else None, answer["ticket"]))
            if not row.rowcount:
                raise ValueError("This break has already closed")

    def cancel(self, key, now, reason):
        with self.db:
            self.db.execute("""UPDATE breaks SET status='cancelled' WHERE ticket=?
                               AND status IN ('awaiting','submitted')""", (token(key),))
            self.db.execute("INSERT INTO transitions(at,start,ticket,action) VALUES(?,?,?,?)",
                            (now, slot(now), key, reason))

    def announce(self, key, now, seconds, digest, size):
        with self.db:
            row = self.db.execute("""UPDATE breaks SET voiced=?,until=?,recording=?,size=?,status='speaking'
                                   WHERE ticket=? AND status='submitted' AND start=?""",
                                  (now, now + seconds, token(digest), size, token(key), slot(now)))
            if not row.rowcount:
                raise ValueError("No current submitted break")

    def finish(self, key, now, song=None):
        """A record can go on air only after its own introduction has finished."""
        with self.db:
            row = self.db.execute("""UPDATE breaks SET status='finished' WHERE ticket=? AND status='speaking'
                                  AND until<=? AND next_song IS ?""", (token(key), now, song.video if song else None))
            if row.rowcount != 1:
                raise ValueError("Incomplete, unmatched or repeated introduction")
            if song:
                start = slot(now)
                row = self.db.execute("""INSERT INTO music(ticket,start,placed,until,video,artist,title)
                                      SELECT ticket,start,?,?,?,?,? FROM breaks WHERE ticket=? AND start=?""",
                                      (now, now+song.seconds, song.video, song.artist, song.title, key, start))
                if not row.rowcount:
                    raise ValueError("Programme already changed")
                self.db.execute("""UPDATE choices SET taken_by=? WHERE start<=? AND (? - start) % ? = 0
                                   AND selection=? AND taken_by IS NULL AND at<=?""",
                                (key, start, start, DAY, song.video, now))

    def cut(self, key, now, reason):
        with self.db:
            self.db.execute("UPDATE music SET until=MAX(placed,MIN(until,?)) WHERE ticket=?", (now, key))
            self.db.execute("UPDATE breaks SET status='cut',until=MAX(voiced,MIN(until,?)) "
                            "WHERE ticket=? AND status='speaking'", (now, key))
            self.db.execute("INSERT INTO transitions(at,start,ticket,action) VALUES(?,?,?,?)",
                            (now, slot(now), key, reason))

    def request(self, now, key, video, *, programme=None):
        # A request made during a hold waits for this programme's next live outing.
        start = slot(now) if programme is None else programme
        number(start)
        if not slot(now) <= start < slot(now) + DAY:
            raise ValueError("Choose a programme from the current grid")
        with self.db:
            prior = self.db.execute("SELECT start,selection FROM choices WHERE id=?", (token(key),)).fetchone()
            if prior:
                if tuple(prior) != (start, video):
                    raise ValueError("Request identifier already used")
                return
            self.db.execute("INSERT INTO choices VALUES(?,?,?,?,NULL)", (key, start, now, video))

    def vote(self, now, key, choice):
        if choice not in VOTES:
            raise ValueError("Unknown vote")
        with self.db:
            self.db.execute("INSERT OR IGNORE INTO feedback VALUES(?,?,?,?)", (token(key), slot(now), now, choice))

    def report(self, now, key, outcome):
        if outcome not in ("started", "unavailable"):
            raise ValueError("Unknown playback result")
        with self.db:
            self.db.execute("""UPDATE music SET starts=starts+?,failures=failures+?
                               WHERE ticket=? AND placed<=? AND until>?""",
                            (int(outcome == "started"), int(outcome == "unavailable"), token(key), now, now))

    def requests(self, now):
        return dict(self.db.execute("""SELECT selection,count(*) FROM choices WHERE start<=? AND (? - start) % ? = 0
                                      AND at<=? AND taken_by IS NULL GROUP BY selection""",
                                    (slot(now), slot(now), DAY, now)))

    def votes(self, now):
        return dict(self.db.execute("""SELECT vote,count(*) FROM feedback WHERE start=? AND at<=?
                                      GROUP BY vote""", (slot(now), now)))

    def recent(self, now):
        # No repeat within a show, including late joins and an engine restart.
        return [r[0] for r in self.db.execute("SELECT video FROM music WHERE start=? ORDER BY placed DESC",
                                               (slot(now),))]

    def playlist(self, before=None, limit=12):
        rows = self.db.execute("""SELECT m.start,placed,artist,title,video,
                                   CASE WHEN starts>0 THEN 'observed' WHEN failures>0 THEN 'reported_error'
                                        ELSE 'cued' END AS playback
                                   FROM music m WHERE placed<? ORDER BY placed DESC LIMIT ?""",
                               (before if before is not None else float("inf"), limit + 1)).fetchall()
        return {"tracks": [dict(r) for r in rows[:limit]], "before": rows[limit-1]["placed"] if len(rows)>limit else None}

    def conversation(self, now):
        return [dict(r) for r in self.db.execute("""SELECT b.words, m.artist, m.title
                       FROM breaks b LEFT JOIN music m ON b.ticket=m.ticket
                       WHERE b.start=? AND b.status='finished' ORDER BY b.voiced DESC LIMIT 2""", (slot(now),))]

    def archive(self, start):
        return {"votes": dict(self.db.execute("SELECT vote,count(*) FROM feedback WHERE start=? GROUP BY vote", (start,))),
                "requests": [dict(r) for r in self.db.execute(
                    "SELECT at,selection,taken_by FROM choices WHERE start=? ORDER BY at", (start,))],
                "breaks": [{**dict(r), "programme": json.loads(r["programme"])} for r in self.db.execute(
                    "SELECT * FROM breaks WHERE start=? ORDER BY issued", (start,))],
                "songs": [dict(r) for r in self.db.execute("SELECT * FROM music WHERE start=? ORDER BY placed", (start,))],
                "decisions": [dict(r) for r in self.db.execute(
                    "SELECT at,action,ticket FROM transitions WHERE start=? ORDER BY seq", (start,))]}
