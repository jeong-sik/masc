"""An independent station's append-only transcripts and programme clock."""

import json
from pathlib import Path
import sqlite3

from exchange import directory, handle, token
from radio_plan import DAY, SLOT, canonical, exact, identity, number, slot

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
          CREATE TABLE IF NOT EXISTS break_calls(
            ticket TEXT PRIMARY KEY REFERENCES breaks(ticket), scope BLOB NOT NULL, choices BLOB NOT NULL, song BLOB);
          CREATE TABLE IF NOT EXISTS music(
            ticket TEXT PRIMARY KEY REFERENCES breaks(ticket), start INTEGER NOT NULL,
            placed REAL NOT NULL, until REAL NOT NULL, video TEXT NOT NULL, artist TEXT NOT NULL,
            title TEXT NOT NULL, starts INTEGER NOT NULL DEFAULT 0, failures INTEGER NOT NULL DEFAULT 0);
          CREATE INDEX IF NOT EXISTS by_placement ON music(placed DESC);
          CREATE TABLE IF NOT EXISTS active_music(
            id INTEGER PRIMARY KEY CHECK(id=1), ticket TEXT NOT NULL REFERENCES music(ticket));
          CREATE TABLE IF NOT EXISTS choices(
            id TEXT PRIMARY KEY, start INTEGER NOT NULL, at REAL NOT NULL, selection TEXT NOT NULL,
            taken_by TEXT REFERENCES music(ticket));
          CREATE INDEX IF NOT EXISTS by_request ON choices(start,at);
          CREATE TABLE IF NOT EXISTS requests_to_verify(
            id TEXT PRIMARY KEY,start INTEGER NOT NULL,at REAL NOT NULL,
            reference TEXT NOT NULL,artist TEXT NOT NULL,title TEXT NOT NULL,provider TEXT NOT NULL,
            link TEXT NOT NULL,matched TEXT);
          CREATE INDEX IF NOT EXISTS by_open_request ON requests_to_verify(start) WHERE matched IS NULL;
          CREATE TABLE IF NOT EXISTS feedback(
            id TEXT PRIMARY KEY, start INTEGER NOT NULL, at REAL NOT NULL, vote TEXT NOT NULL);
          CREATE INDEX IF NOT EXISTS by_vote ON feedback(start,vote);
          CREATE TABLE IF NOT EXISTS play_receipts(
            id TEXT PRIMARY KEY, ticket TEXT NOT NULL REFERENCES music(ticket), outcome TEXT NOT NULL);
          CREATE TABLE IF NOT EXISTS transitions(
            seq INTEGER PRIMARY KEY, at REAL NOT NULL, start INTEGER NOT NULL,
            ticket TEXT, action TEXT NOT NULL);
        """)

    def close(self):
        self.db.close()

    def interrupted(self, now):
        """A fresh launch can only mark interrupted work. It must never resume a recording."""
        slot(now)
        with self.db:
            self.db.execute("UPDATE breaks SET status='cancelled' WHERE status IN ('awaiting','submitted')")
            self.db.execute("""UPDATE breaks SET status='cut',until=MAX(voiced,MIN(until,?))
                               WHERE status='speaking'""", (now,))
            self.db.execute("""UPDATE music SET until=MAX(placed,?) WHERE until>?
                               AND ticket IN (SELECT ticket FROM active_music)""", (now, now))
            self.db.execute("DELETE FROM active_music")

    def note(self, now, action, ticket=None):
        with self.db:
            self.db.execute("INSERT INTO transitions(at,start,ticket,action) VALUES(?,?,?,?)",
                            (now, slot(now), ticket, action))

    def begin(self, call, programme):
        exact(call, ("ticket", "host", "invitation", "format", "start", "issued", "deadline", "mode", "context"))
        key, start = token(call["ticket"]), call["start"]
        index = number(start)
        handle(call["host"])
        token(call["invitation"])
        token(call["format"])
        signed = identity("live-mic-v1", {k: v for k, v in call.items() if k != "ticket"})
        if (call["mode"] != self.mode or key != signed
                or type(call["issued"]) is not int or type(call["deadline"]) is not int
                or not start <= call["issued"] < call["deadline"] <= start + SLOT
                or not isinstance(programme, dict) or type(programme.get("index")) is not int
                or (programme.get("start"), programme.get("end"), programme["index"]) != (start, start + SLOT, index)
                or not isinstance(call["context"], dict) or not isinstance(call["context"].get("allow"), list)
                or not isinstance(call["context"].get("songs", []), list)):
            raise ValueError("Microphone does not match this journal and shift")
        # Retain the signed identifiers and offered choices, not the conversation prompt.
        scope = {k: v for k, v in call.items() if k != "context"}
        choices = {"allow": call["context"]["allow"],
                   "songs": [identity(song) for song in call["context"].get("songs", [])]}
        with self.db:
            self.db.execute("""INSERT INTO breaks(ticket,start,issued,host,programme,status)
                               VALUES(?,?,?,?,?,'awaiting')""",
                            (key, start, call["issued"], call["host"], canonical(programme)))
            self.db.execute("INSERT INTO break_calls(ticket,scope,choices) VALUES(?,?,?)",
                            (key, canonical(scope), canonical(choices)))

    def submit(self, answer):
        key = token(answer["ticket"])
        proof = self.db.execute("SELECT scope,choices FROM break_calls WHERE ticket=?", (key,)).fetchone()
        if not proof:
            raise ValueError("Unknown microphone")
        scope, choices = json.loads(proof["scope"]), json.loads(proof["choices"])
        song, kind, submitted = answer.get("next"), answer.get("kind"), answer.get("submitted")
        if (scope["mode"] != self.mode or canonical({k: answer.get(k) for k in scope}) != proof["scope"]
                or type(submitted) is not int or not scope["issued"] <= submitted < scope["deadline"]
                or kind not in choices["allow"] or kind not in ("play", "talk", "close")
                or (kind == "play") != (song is not None)
                or (song is not None and (not isinstance(song, dict) or identity(song) not in choices["songs"]
                    or type(song.get("seconds")) is not int or not 0 < song["seconds"] < SLOT))):
            raise ValueError("Answer belongs to another break or choice")
        with self.db:
            row = self.db.execute("""UPDATE breaks SET status='submitted',submitted=?,words=?,kind=?,next_song=?
                                   WHERE ticket=? AND status='awaiting'""",
                                  (submitted, answer["words"], kind, song["id"] if song else None, key))
            if not row.rowcount:
                raise ValueError("This break has already closed")
            if song:
                self.db.execute("UPDATE break_calls SET song=? WHERE ticket=?", (canonical(song), key))

    def selection(self, key):
        row = self.db.execute("SELECT song FROM break_calls WHERE ticket=?", (token(key),)).fetchone()
        if not row:
            raise ValueError("Unknown microphone")
        return json.loads(row["song"]) if row["song"] else None

    def cancel(self, key, now, reason):
        with self.db:
            self.db.execute("""UPDATE breaks SET status='cancelled' WHERE ticket=?
                               AND status IN ('awaiting','submitted')""", (token(key),))
            self.db.execute("INSERT INTO transitions(at,start,ticket,action) VALUES(?,?,?,?)",
                            (now, slot(now), key, reason))

    def announce(self, key, now, seconds, digest, size):
        start = slot(now)
        song = self.selection(key)
        proof = self.db.execute("SELECT scope FROM break_calls WHERE ticket=?", (key,)).fetchone()
        if now >= json.loads(proof["scope"])["deadline"]:
            raise ValueError("This microphone has expired")
        if (type(seconds) not in (int, float) or not 0 < seconds <= SLOT or type(size) is not int or size <= 0
                or now + seconds + (song["seconds"] if song else 0) > start + SLOT):
            raise ValueError("Introduction and song must fit this shift")
        with self.db:
            row = self.db.execute("""UPDATE breaks SET voiced=?,until=?,recording=?,size=?,status='speaking'
                                   WHERE ticket=? AND status='submitted' AND start=? AND issued<=? AND submitted<=?""",
                                  (now, now + seconds, token(digest), size, key, start, now, now))
            if not row.rowcount:
                raise ValueError("No current submitted break")

    def finish(self, key, now, song=None, *, publish_song=None):
        """A record can go on air only after its own introduction has finished."""
        start = slot(now)
        selected = self.selection(key)
        if ((selected is None) != (song is None)
                or (song and (song.video, song.artist, song.title, song.seconds) !=
                    (selected["id"], selected["artist"], selected["title"], selected["seconds"]))):
            raise ValueError("Song differs from the presenter's choice")
        until = now + (song.seconds if song else 0)
        with self.db:
            row = self.db.execute("""UPDATE breaks SET status='finished' WHERE ticket=? AND status='speaking'
                                  AND until<=? AND next_song IS ? AND ?<=start+?""",
                                  (key, now, song.video if song else None, until, SLOT))
            if row.rowcount != 1:
                raise ValueError("Incomplete, late or repeated introduction")
            if song:
                if self.db.execute("""SELECT 1 FROM active_music JOIN music USING(ticket)
                                      WHERE until>?""", (now,)).fetchone():
                    raise ValueError("Another song is still playing")
                self.db.execute("""INSERT INTO music(ticket,start,placed,until,video,artist,title)
                                   VALUES(?,?,?,?,?,?,?)""", (key, start, now, until, song.video, song.artist, song.title))
                self.db.execute("INSERT OR REPLACE INTO active_music VALUES(1,?)", (key,))
                self.db.execute("""UPDATE choices SET taken_by=? WHERE start<=? AND (? - start) % ? = 0
                                   AND selection=? AND taken_by IS NULL AND at<=?""",
                                (key, start, start, DAY, song.video, now))
                # A failed first clock must roll back both the placement and its requests.
                if publish_song is not None:
                    publish_song()

    def end_music(self, key, now):
        """Retire the current placement so a later rollback cannot truncate it."""
        slot(now)
        with self.db:
            row = self.db.execute("""DELETE FROM active_music WHERE ticket=? AND ticket IN
                                     (SELECT ticket FROM music WHERE until<=?)""", (token(key), now))
            if not row.rowcount:
                raise ValueError("No completed active song")

    def cut(self, key, now, reason):
        with self.db:
            self.db.execute("""UPDATE music SET until=MAX(placed,MIN(until,?)) WHERE ticket=?
                               AND ticket IN (SELECT ticket FROM active_music)""", (now, key))
            self.db.execute("DELETE FROM active_music WHERE ticket=?", (key,))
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
            self.db.execute("BEGIN IMMEDIATE")
            if self.db.execute("SELECT 1 FROM requests_to_verify WHERE id=?", (token(key),)).fetchone():
                raise ValueError("Request identifier already used")
            prior = self.db.execute("SELECT start,selection FROM choices WHERE id=?", (token(key),)).fetchone()
            if prior:
                if tuple(prior) != (start, video):
                    raise ValueError("Request identifier already used")
                return
            self.db.execute("INSERT INTO choices VALUES(?,?,?,?,NULL)", (key, start, now, video))

    def propose(self, now, key, start, ref, song):
        number(start)
        token(key)
        token(ref)
        with self.db:
            self.db.execute("BEGIN IMMEDIATE")
            known = self.db.execute("SELECT start,reference FROM requests_to_verify WHERE id=?", (key,)).fetchone()
            if known:
                if tuple(known) != (start, ref):
                    raise ValueError("Request identifier already used")
                return
            if not song or song.get("ref") != ref or not slot(now) <= start < slot(now) + DAY:
                raise ValueError("Repeat the music search or select an upcoming show")
            if self.db.execute("SELECT 1 FROM choices WHERE id=?", (key,)).fetchone():
                raise ValueError("Request identifier already used")
            self.db.execute("INSERT INTO requests_to_verify VALUES(?,?,?,?,?,?,?,?,NULL)",
                            (key, start, now, ref, song["artist"], song["title"], song["channel"], song["store"]))

    def resolve(self, now, library):
        """Only records verified in the independent on-air library can enter a play offer."""
        from selection import video_id
        start = slot(now)
        with self.db:
            for row in self.db.execute("""SELECT * FROM requests_to_verify WHERE matched IS NULL
                              AND start<=? AND (? - start) % ? = 0 AND at<=?""", (start, start, DAY, now)).fetchall():
                song = (library.songs.get(video_id(row["link"])) if row["provider"] == "YouTube"
                        else library.exact_match(row["artist"], row["title"]))
                if not song:
                    continue
                self.db.execute("INSERT INTO choices VALUES(?,?,?,?,NULL)",
                                (row["id"], row["start"], row["at"], song.video))
                self.db.execute("UPDATE requests_to_verify SET matched=? WHERE id=?", (song.video, row["id"]))
        return [dict(row) for row in self.db.execute("""SELECT artist,title,count(*) AS requests
            FROM requests_to_verify WHERE matched IS NULL AND start<=? AND (? - start) % ? = 0 AND at<=?
            GROUP BY artist,title ORDER BY requests DESC,max(at) DESC LIMIT 8""", (start, start, DAY, now))]

    def vote(self, now, key, choice):
        if choice not in VOTES:
            raise ValueError("Unknown vote")
        with self.db:
            start = slot(now)
            row = self.db.execute("INSERT OR IGNORE INTO feedback VALUES(?,?,?,?)", (token(key), start, now, choice))
            if not row.rowcount:
                prior = self.db.execute("SELECT start,vote FROM feedback WHERE id=?", (key,)).fetchone()
                if tuple(prior) != (start, choice):
                    raise ValueError("Vote identifier already used")

    def report(self, now, key, outcome, receipt=None):
        if outcome not in ("started", "unavailable"):
            raise ValueError("Unknown playback result")
        with self.db:
            if receipt:
                seen = self.db.execute("SELECT ticket,outcome FROM play_receipts WHERE id=?", (token(receipt),)).fetchone()
                if seen:
                    if tuple(seen) != (key, outcome):
                        raise ValueError("Playback receipt already used")
                    return True
            row = self.db.execute("""UPDATE music SET starts=starts+?,failures=failures+?
                               WHERE ticket=? AND start=? AND placed<=? AND until>? AND until<=start+?
                               AND ticket IN (SELECT ticket FROM active_music)""",
                            (int(outcome == "started"), int(outcome == "unavailable"),
                             token(key), slot(now), now, now, SLOT))
            if receipt and row.rowcount:
                self.db.execute("INSERT INTO play_receipts VALUES(?,?,?)", (token(receipt), key, outcome))
            return bool(row.rowcount)

    def requests(self, now):
        return dict(self.db.execute("""SELECT selection,count(*) FROM choices WHERE start<=? AND (? - start) % ? = 0
                                      AND at<=? AND taken_by IS NULL GROUP BY selection""",
                                    (slot(now), slot(now), DAY, now)))

    def votes(self, now):
        return dict(self.db.execute("""SELECT vote,count(*) FROM feedback WHERE start=? AND at<=?
                                      GROUP BY vote""", (slot(now), now)))

    def closed_show(self, start):
        return self.db.execute("SELECT 1 FROM breaks WHERE start=? AND status='finished' AND kind='close'",
                               (start,)).fetchone() is not None

    def recent(self, now):
        # No repeat within a show, including late joins and an engine restart.
        return [r[0] for r in self.db.execute("SELECT video FROM music WHERE start=? ORDER BY placed DESC",
                                               (slot(now),))]

    def previous_programme(self, now):
        """Only songs actually placed in the preceding two-hour show."""
        return [r[0] for r in self.db.execute("SELECT video FROM music WHERE start=? ORDER BY placed DESC",
                                               (slot(now) - SLOT,))]

    def earlier_openings(self, now):
        """Give the host reminders of public material beyond the last exchange."""
        return [r[0] for r in self.db.execute("""SELECT substr(words,1,70) FROM breaks
                    WHERE start=? AND status='finished' AND until<=?
                    ORDER BY voiced DESC,rowid DESC LIMIT 24 OFFSET 2""", (slot(now), now))]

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

    def interludes(self, before=None, limit=12):
        """Published original music only. A spoken ident by itself does not count."""
        if not has_table(self.db, "intervals"):
            return {"tracks": [], "before": None}
        rows = self.db.execute("""SELECT start,played AS placed,title FROM intervals
                                WHERE played IS NOT NULL AND played<? ORDER BY played DESC LIMIT ?""",
                               (before if before is not None else float("inf"), limit + 1)).fetchall()
        return {"tracks": [dict(r) for r in rows[:limit]], "before": rows[limit-1]["placed"] if len(rows)>limit else None}

    def archive(self, start):
        return episode(self.db, start)


def has_table(db, name):
    return db.execute("SELECT 1 FROM sqlite_master WHERE type='table' AND name=?", (name,)).fetchone() is not None


def episode(db, start):
    """Read one broadcast from an existing connection, including its unfinished turns."""
    number(start)

    def rows(query):
        return [dict(row) for row in db.execute(query, (start,))]

    breaks = rows("SELECT * FROM breaks WHERE start=? ORDER BY issued")
    for turn in breaks:
        turn["programme"] = json.loads(turn["programme"])
    intervals = rows("SELECT * FROM intervals WHERE start=? ORDER BY announced") if has_table(db, "intervals") else []
    for row in intervals:
        played, ended = row.get("played"), row.get("ended")
        row["music_seconds"] = max(0, ended - played) if played is not None and ended is not None else None
    ending = next((b for b in reversed(breaks) if b["kind"] == "close" and b["status"] == "finished"), None)
    return {
        "start": start,
        "closing_words": ending["words"] if ending else None,
        "panels": rows("SELECT * FROM appearances WHERE start=? ORDER BY voiced") if has_table(db, "appearances") else [],
        "intervals": intervals,
        "votes": dict(db.execute("SELECT vote,count(*) FROM feedback WHERE start=? GROUP BY vote", (start,))),
        # Intake and event time can fall outside the shift that owns the ticket.
        "fulfilled_requests": rows("""SELECT c.start,c.at,c.selection,c.taken_by FROM choices c
                                      JOIN music m ON m.ticket=c.taken_by WHERE m.start=? ORDER BY c.at"""),
        "ticket_decisions": rows("""SELECT t.start,t.at,t.action,t.ticket FROM transitions t
                                    JOIN breaks b ON b.ticket=t.ticket WHERE b.start=? ORDER BY t.seq"""),
        "requests": rows("SELECT at,selection,taken_by FROM choices WHERE start=? ORDER BY at"),
        "breaks": breaks,
        "songs": rows("SELECT * FROM music WHERE start=? ORDER BY placed"),
        "catalogue_requests": rows("SELECT * FROM requests_to_verify WHERE start=? ORDER BY at")
                              if has_table(db, "requests_to_verify") else [],
        "decisions": rows("SELECT at,action,ticket FROM transitions WHERE start=? ORDER BY seq"),
    }
