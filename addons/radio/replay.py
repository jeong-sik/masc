"""Past speech a listener can play again.

A replay carries what the station itself said. Songs are named in their place
and not played: each listener hears them through their own music account.
"""

from __future__ import annotations

from collections.abc import Iterator
from contextlib import closing, contextmanager
import json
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

# The start survives a catalogue edit. Only matching credits identify a current recording.
PLAYED_TRACK = "s.kind='track' AND s.status IN ('playing','finished') AND s.start_seq>0 AND s.started_at IS NOT NULL"
MATCHING_TRACK = "LEFT JOIN tracks t ON t.id=s.track_id AND t.artist=c.artist AND t.title=c.title"
LINKS = "LEFT JOIN recording_links l ON l.track_id=t.id"
# A listener may see the cover for the same recording on another service.
LINKED_VIDEO = """CASE WHEN t.source='youtube' THEN t.id ELSE
        (SELECT MIN(o.track_id) FROM recording_links o JOIN tracks y ON y.id=o.track_id
         WHERE o.recording_key=l.recording_key AND y.source='youtube')
    END"""
# A station interlude has its own title but no catalogue credit.
AIRING = f"LEFT JOIN track_air_credits c ON c.segment_id=s.id {MATCHING_TRACK}"
CREDIT = "COALESCE(c.title, s.title) AS song_title, c.artist AS performer, t.id AS recording_id"


@contextmanager
def archive(path: Path) -> Iterator[sqlite3.Connection]:
    """A week of scripts takes long enough to read that the caller does it in a
    thread. That thread opens its own connection: the station's stays with its clock."""
    with closing(sqlite3.connect(f"{path.absolute().as_uri()}?mode=ro", uri=True)) as db:
        db.row_factory = sqlite3.Row
        db.execute("BEGIN")
        yield db


def airings(path: Path, channel: str, since: float) -> list[dict]:
    """Each airing that still has a line to play, newest first. The title is the one it aired under."""
    with archive(path) as db:
        return [dict(row) for row in db.execute(
            f"""WITH aired AS (
                    SELECT s.programme_key AS id, s.started_at, s.start_seq,
                           ROW_NUMBER() OVER (PARTITION BY s.programme_key ORDER BY s.start_seq) AS position,
                           SUM(s.ends_at - s.started_at) OVER (PARTITION BY s.programme_key) AS seconds
                      FROM segments s WHERE s.channel=:channel AND {SPOKEN})
                SELECT aired.id, aired.started_at, aired.seconds, (SELECT h.show_title FROM shifts h
                                  WHERE h.channel=:channel AND h.slot_start <= aired.started_at
                                    AND h.slot_end > aired.started_at) AS title
                  FROM aired WHERE position=1 ORDER BY start_seq DESC""",
            {"channel": channel, "since": since},
        )]


def _starts_exchange(rows: list[sqlite3.Row], at: int) -> bool:
    """Only a marker goes to the listener. Keep thread and participant IDs private."""
    if at + 2 >= len(rows):
        return False
    a, b, c = rows[at:at + 3]
    return (a["kind"] == b["kind"] == c["kind"] == "voice"
            and not a["is_panel"] and bool(b["is_panel"]) and not c["is_panel"]
            and a["start_seq"] + 1 == b["start_seq"] and b["start_seq"] + 1 == c["start_seq"]
            and bool((a["thread_id"] or "").strip()) and a["thread_id"] == b["thread_id"] == c["thread_id"]
            and bool((a["speaker"] or "").strip()) and bool((b["speaker"] or "").strip())
            and a["speaker"] == c["speaker"] != b["speaker"])


def lines(path: Path, channel: str, programme: str, since: float, covers: dict[str, str]) -> list[dict]:
    """One airing in the order it aired: speech to play, and the songs between."""
    with archive(path) as db:
        rows = db.execute(
            f"""SELECT s.id, s.kind, s.speaker_name, s.is_panel, s.text, {CREDIT}, s.started_at,
                       s.start_seq, s.speaker, s.thread_id,
                       s.ends_at - s.started_at AS duration, {LINKED_VIDEO} AS video
                  FROM segments s {AIRING} {LINKS}
                 WHERE s.channel=:channel AND s.programme_key=:programme AND s.started_at >= :since
                   AND (({PLAYED_TRACK}) OR ({SPOKEN}))
                 ORDER BY s.start_seq""",
            {"channel": channel, "programme": programme, "since": since},
        ).fetchall()
        if not any(row["kind"] == "voice" for row in rows):
            return []
        tracks = [row["recording_id"] for row in rows if row["recording_id"]]
        songs = {track["id"]: public_track({**track, "video": None}) for track in db.execute(
            "SELECT * FROM tracks WHERE id IN (SELECT value FROM json_each(?))", (json.dumps(tracks),))}
    def item(at: int, row: sqlite3.Row) -> dict:
        entry = {"id": row["id"], "kind": row["kind"], "title": row["song_title"],
                 "started_at": row["started_at"], "duration": row["duration"]}
        if row["kind"] == "voice":
            return {**entry, "speaker": row["speaker_name"], "is_panel": bool(row["is_panel"]),
                    "text": row["text"], "starts_exchange": _starts_exchange(rows, at),
                    "audio_url": f"/replays/voice/{row['id']}.mp3"}
        cover = covers.get(row["video"])
        return {**entry, "performer": row["performer"], "track": songs.get(row["recording_id"]),
                **({"cover": cover} if cover else {})}

    return [item(at, row) for at, row in enumerate(rows)]


def recording(db: sqlite3.Connection, segment: str, since: float) -> tuple[str, str] | None:
    """The channel and audio file of one line, while it may still be played."""
    row = db.execute(
        f"SELECT s.channel, s.audio_file FROM segments s WHERE s.id=:segment AND {SPOKEN}",
        {"segment": segment, "since": since},
    ).fetchone()
    return (row["channel"], row["audio_file"]) if row else None
