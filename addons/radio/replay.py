"""Past speech a listener can play again.

A replay carries what the station itself said. Songs are named in their place
and not played: each listener hears them through their own music account.
"""

from __future__ import annotations

from collections.abc import Iterator
from contextlib import closing, contextmanager
from pathlib import Path
import sqlite3

from models import public_track

# One rule for the list, a programme's lines and the recording. It keeps lines that
# aired to the end and whose script is public; a retracted line has no text.
# News was true for its hour, so a bulletin is not replayed.
SPOKEN = """s.kind='voice' AND s.status='finished' AND s.start_seq>0 AND s.started_at >= :since
    AND s.duration>0 AND s.ends_at>=s.started_at+s.duration
    AND TRIM(COALESCE(s.audio_file, '')) != '' AND s.programme_key IS NOT NULL AND TRIM(COALESCE(s.text, '')) != ''
    AND NOT EXISTS (SELECT 1 FROM newsroom_items n WHERE n.aired_segment_id=s.id)
    AND NOT EXISTS (SELECT 1 FROM newsroom_host_reads r WHERE r.segment_id=s.id)"""


@contextmanager
def archive(path: Path) -> Iterator[sqlite3.Connection]:
    """A week of scripts takes long enough to read that the caller does it in a
    thread. That thread opens its own connection: the station's stays with its clock."""
    with closing(sqlite3.connect(f"{path.absolute().as_uri()}?mode=ro", uri=True)) as db:
        db.row_factory = sqlite3.Row
        yield db


def airings(path: Path, channel: str, since: float) -> list[dict]:
    """Each airing that still has a line to play, newest first. The title is the one it aired under."""
    with archive(path) as db:
        return [dict(row) for row in db.execute(
            f"""WITH aired AS (
                    SELECT s.programme_key AS id, MIN(s.started_at) AS started_at,
                           SUM(s.ends_at - s.started_at) AS seconds
                      FROM segments s WHERE s.channel=:channel AND {SPOKEN} GROUP BY s.programme_key)
                SELECT aired.*, (SELECT h.show_title FROM shifts h
                                  WHERE h.channel=:channel AND h.slot_start <= aired.started_at
                                    AND h.slot_end > aired.started_at) AS title
                  FROM aired ORDER BY aired.started_at DESC""",
            {"channel": channel, "since": since},
        )]


def lines(path: Path, channel: str, programme: str, since: float) -> list[dict]:
    """One airing in the order it aired: speech to play, and the songs between."""
    with archive(path) as db:
        rows = db.execute(
            f"""SELECT s.id, s.kind, s.speaker_name, s.is_panel, s.title, s.text, s.track_id, s.started_at,
                       s.ends_at - s.started_at AS duration
                  FROM segments s
                 WHERE s.channel=:channel AND s.programme_key=:programme AND s.started_at >= :since
                   AND (s.kind='track' OR ({SPOKEN}))
                 ORDER BY s.started_at, s.start_seq""",
            {"channel": channel, "programme": programme, "since": since},
        ).fetchall()
        if not any(row["kind"] == "voice" for row in rows):
            return []
        songs = {}
        for song in {row["track_id"] for row in rows if row["track_id"]}:
            found = db.execute("SELECT * FROM tracks WHERE id=?", (song,)).fetchone()
            songs[song] = public_track({**found, "video": None} if found else None)
    return [{
        "id": row["id"], "kind": row["kind"], "title": row["title"],
        "started_at": row["started_at"], "duration": row["duration"],
        **({"speaker": row["speaker_name"], "is_panel": bool(row["is_panel"]), "text": row["text"],
            "audio_url": f"/replays/voice/{row['id']}.mp3"} if row["kind"] == "voice"
           else {"track": songs.get(row["track_id"])}),
    } for row in rows]


def recording(db: sqlite3.Connection, segment: str, since: float) -> tuple[str, str] | None:
    """The channel and audio file of one line, while it may still be played."""
    row = db.execute(
        f"SELECT s.channel, s.audio_file FROM segments s WHERE s.id=:segment AND {SPOKEN}",
        {"segment": segment, "since": since},
    ).fetchone()
    return (row["channel"], row["audio_file"]) if row else None
