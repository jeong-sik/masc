"""Per-channel broadcast timeline segment persistence methods for RadioStore."""

from __future__ import annotations

import json
import os
import sqlite3
import time
from collections.abc import Iterator, Sequence
from contextlib import closing, contextmanager
from typing import overload

from models import (
    AskState,
    FillSource,
    RequestStatus,
    SegmentKind,
    SegmentStatus,
    identity,
    slug,
)
from reading_clock import ReadingEnd
from store_session import StoreSession

# What the stored copy of a script (alias v) says about its song. The desk orders drafts
# by these two rules and the playout queue follows the same ones.
LISTENERS_SONG = """(json_extract(v.copy_json, '$.track_id') IS NOT NULL
    AND json_extract(v.copy_json, '$.request_id') IS NOT NULL)"""
# The presenter's own pick. One that belongs to a conversation or talks about the song
# before it keeps its place.
YIELDING_PICK = """(json_extract(v.copy_json, '$.track_id') IS NOT NULL
    AND json_extract(v.copy_json, '$.request_id') IS NULL
    AND json_extract(v.copy_json, '$.thread_id') IS NULL
    AND json_extract(v.copy_json, '$.previous_segment_id') IS NULL)"""


class SegmentsStoreMixin(StoreSession):
    # ---- Segments (Per-Channel Timeline) ----

    @staticmethod
    def _segment_fields(row: sqlite3.Row) -> dict:
        seg = dict(row)
        seg.pop("start_seq", None)
        # Only untimed station IDs and reel clips are transparent to queue
        # revisions. Standby music also covers silence but remains a decision.
        station_fill = bool(seg.pop("station_fill", 0))
        standby_fill = bool(seg.pop("standby_fill", 0))
        seg["is_fill"] = station_fill or standby_fill
        seg["standby_fill"] = standby_fill
        if seg["started_at"] is not None and seg["ends_at"] is not None:
            seg["duration"] = max(0.0, seg["ends_at"] - seg["started_at"])
        seg["is_panel"] = bool(seg["is_panel"])
        return seg

    @overload
    def _row_to_segment(self, row: sqlite3.Row) -> dict: ...

    @overload
    def _row_to_segment(self, row: None) -> None: ...

    def _row_to_segment(self, row: sqlite3.Row | None) -> dict | None:
        if row is None:
            return None
        seg = self._segment_fields(row)
        if seg.get("track_id"):
            seg["track"] = self.get_track(seg["track_id"])
        else:
            seg["track"] = None
        return seg

    def enqueue_segment(
        self,
        *,
        channel: str = "main",
        kind: SegmentKind,
        duration: float,
        speaker: str | None = None,
        speaker_name: str | None = None,
        is_panel: bool = False,
        text: str | None = None,
        title: str | None = None,
        audio_file: str | None = None,
        track_id: str | None = None,
        thread_id: str | None = None,
        seg_id: str | None = None,
        programme_key: str | None = None,
        now: float | None = None,
    ) -> dict:
        cid = slug(channel, "channel")
        ts = time.time() if now is None else now
        sid = seg_id or identity("radio-seg-v2", cid, kind.value, speaker, track_id, text, ts, os.urandom(8).hex())
        with self.transaction():
            self.db.execute(
                """
                INSERT INTO segments(
                    id, channel, kind, status, speaker, speaker_name, is_panel,
                    text, title, audio_file, track_id, thread_id, duration, created_at, programme_key
                ) VALUES(?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?)
                """,
                (
                    sid, cid, kind.value, SegmentStatus.QUEUED.value, speaker, speaker_name,
                    1 if is_panel else 0, text, title, audio_file, track_id,
                    thread_id, max(1.0, float(duration)), ts, programme_key,
                ),
            )
        return self.get_segment(sid)

    def get_segment(self, seg_id: str) -> dict | None:
        row = self.db.execute("SELECT * FROM segments WHERE id = ?", (seg_id,)).fetchone()
        return self._row_to_segment(row)

    def current_segment(self, channel: str = "main") -> dict | None:
        cid = slug(channel, "channel")
        row = self.db.execute(
            "SELECT * FROM segments WHERE channel = ? AND status = ? ORDER BY started_at DESC LIMIT 1",
            (cid, SegmentStatus.PLAYING.value),
        ).fetchone()
        return self._row_to_segment(row)

    def playing_segments(self) -> list[dict]:
        rows = self.db.execute(
            "SELECT * FROM segments WHERE status = ? ORDER BY started_at DESC",
            (SegmentStatus.PLAYING.value,),
        ).fetchall()
        return [self._row_to_segment(r) for r in rows]

    # A reserve introduction or the song it announces. Skipping one is a decision
    # about the queue. The station cancelling its own song is not.
    _STATION_SONG = """(s.status != 'skipped' AND EXISTS (
        SELECT 1 FROM station_plays p WHERE p.category='reserve' AND p.segment_id=coalesce(
            (SELECT i.intro_segment_id FROM track_intros i WHERE i.track_segment_id=s.id), s.id)))"""

    def station_songs(self, ids: list[str]) -> set[str]:
        return {r[0] for r in self.db.execute(
            f"SELECT s.id FROM segments s WHERE s.id IN (SELECT value FROM json_each(?)) AND {self._STATION_SONG}",
            (json.dumps(ids),),
        )}

    # The link continues to identify the song after the request closes.
    _REQUESTED_SONG = """EXISTS (
        SELECT 1 FROM listener_requests r WHERE r.reply_segment_id=s.id AND r.channel=s.channel)"""

    def queued_song(self, channel: str, *, station_songs: bool = True, requested_only: bool = False,
                    excluding: Sequence[str] = ()) -> bool:
        where, args = self._queued(channel, excluding)
        return self.db.execute(
            f"""SELECT 1 FROM segments s {where} AND s.kind=?
                   AND (? OR NOT {self._STATION_SONG})
                   AND (NOT ? OR {self._REQUESTED_SONG}) LIMIT 1""",
            (*args, SegmentKind.TRACK, station_songs, requested_only),
        ).fetchone() is not None

    def playout_identity(self, channel: str, *, station_songs: bool = True) -> list[tuple]:
        """Preserve the last deliberate insertion even after the queue drains."""
        # Only an actual, untimed station play can fill a gap without
        # invalidating a DJ decision. Keep queued spots, timed notices, failed
        # or interrupted plays, newsroom speech and unregistered station items.
        # Keep the two lookups indexed and deduplicate an active last insertion.
        rows = self.db.execute(
            f"""SELECT id, status, started_at, ends_at FROM segments
               WHERE rowid IN (
                   SELECT s.rowid FROM segments s WHERE s.channel = ?1 AND s.status IN ('playing', 'queued')
                     AND (s.station_fill = 0 OR s.status = 'queued') AND (?2 OR NOT {self._STATION_SONG})
                   UNION ALL
                   SELECT MAX(s.rowid) FROM segments s INDEXED BY idx_segments_decision
                     WHERE s.channel = ?1 AND (s.station_fill = 0 OR s.status NOT IN ('playing', 'finished'))
                       AND (?2 OR NOT {self._STATION_SONG})
               )
               ORDER BY created_at, id""",
            (channel, station_songs),
        )
        return [tuple(row) for row in rows]

    def panel_reserve_used(self, channel: str, question: str) -> bool:
        return self.get_meta(f"panel_reserve_question:{channel}") == question

    def is_panel_reserve(self, channel: str, song: str) -> bool:
        return self.get_meta(f"panel_reserve_song:{channel}") == song

    def reserve_before_panel(self, channel: str, question: str, track_segment: str) -> None:
        # Write with the introduction. Only the exact promised queue entry
        # precedes the unheard discussion, including after a restart.
        self.set_meta(f"panel_reserve_question:{channel}", question)
        self.set_meta(f"panel_reserve_song:{channel}", track_segment)

    def queued_segments(self, channel: str = "main", limit: int = 20, *, offset: int = 0,
                        only_ids: tuple[str, ...] | None = None) -> list[dict]:
        rows = self._ordered_queue(channel, limit=max(1, min(int(limit), 100)), offset=offset, only_ids=only_ids)
        return self.with_tracks([self._segment_fields(row) for row in rows])

    @contextmanager
    def playout_queue(self, channel: str) -> Iterator[Iterator[dict]]:
        """Stream scheduling fields in air order. Close the cursor even when the caller stops early."""
        with closing(self._ordered_queue(channel)) as rows:
            yield map(self._segment_fields, rows)

    def with_tracks(self, segments: list[dict]) -> list[dict]:
        """Attach catalog data only to the requested page."""
        tracks = self._track_rows([seg["track_id"] for seg in segments if seg["track_id"]])
        # Each occurrence owns its decoded track, even if a request repeats the same song.
        return [{**seg, "track": self._row_to_track(tracks.get(seg["track_id"]))} for seg in segments]

    @staticmethod
    def _queued(channel: str, excluding: Sequence[str] = ()) -> tuple[str, tuple[str, ...]]:
        """The same surviving queue for ownership and reserved airtime."""
        where = "WHERE channel=? AND status=?"
        args: tuple[str, ...] = (channel, SegmentStatus.QUEUED.value)
        if excluding:
            where += " AND id NOT IN (SELECT value FROM json_each(?))"
            args += (json.dumps(excluding),)
        return where, args

    @contextmanager
    def observe_queue(self, channel: str) -> Iterator[tuple[frozenset[str], Iterator[dict]]]:
        """Read membership and the inspected prefix in one SQLite snapshot, without catalog hydration."""
        cid = slug(channel, "channel")
        with self.transaction(snapshot=True):
            where, args = self._queued(cid)
            ids = frozenset(row[0] for row in self.db.execute("SELECT id FROM segments " + where, args))
            if not ids:
                yield ids, iter(())
                return
            with self.playout_queue(cid) as segments:
                yield ids, segments

    # Only a reviewed introduction tells us whether it relies on the previous
    # recording. A live introduction and a queued conversation keep their
    # original places. The next conversation limits who can pass.
    _YIELDING_PICKS = f"""
        SELECT i.rowid AS place, i.id,
               (SELECT MIN(c.rowid) FROM segments c
                 WHERE c.channel = i.channel AND c.status = '{SegmentStatus.QUEUED.value}'
                   AND c.thread_id IS NOT NULL AND c.rowid > i.rowid) AS next_thread
          FROM segments i
          JOIN radio_scripts d ON d.voice_segment_id = i.id
          JOIN radio_script_versions v USING(script_id, revision)
          JOIN segments t ON t.id = d.track_segment_id AND t.channel = i.channel
         WHERE i.channel = ? AND i.status = '{SegmentStatus.QUEUED.value}' AND t.status = '{SegmentStatus.QUEUED.value}'
           AND i.thread_id IS NULL AND t.thread_id IS NULL AND {YIELDING_PICK}
    """

    def first_yielding_intro(self, channel: str) -> str | None:
        """The insertion point for a new request outside a conversation."""
        row = self.db.execute(
            f"SELECT id FROM ({self._YIELDING_PICKS}) WHERE next_thread IS NULL ORDER BY place LIMIT 1",
            (channel,),
        ).fetchone()
        return row["id"] if row else None

    # An introduction that has begun commits us to the requested song, even
    # if the presenter cancels the pick that originally yielded its place.
    _REQUESTS_FIRST = f"""
        WITH picks AS ({_YIELDING_PICKS}),
        requests(song, head, announced) AS (
            SELECT s.rowid, COALESCE(i.rowid, s.rowid), i.started_at IS NOT NULL
              FROM segments s
              LEFT JOIN track_intros p ON p.track_segment_id = s.id
              LEFT JOIN segments i ON i.id = p.intro_segment_id
             WHERE s.channel = ? AND s.status = '{SegmentStatus.QUEUED.value}' AND s.kind = '{SegmentKind.TRACK.value}'
               AND s.thread_id IS NULL AND i.thread_id IS NULL AND {_REQUESTED_SONG}
        ), moved(song, head, announced, place) AS (
            SELECT r.song, r.head, r.announced, MIN(p.place)
              FROM requests r LEFT JOIN picks p ON p.place < r.head
               AND (p.next_thread IS NULL OR r.head < p.next_thread)
             GROUP BY r.song, r.head, r.announced
        )"""

    def _ordered_queue(self, channel: str, *, limit: int | None = None, offset: int = 0,
                       only_ids: tuple[str, ...] | None = None) -> sqlite3.Cursor:
        cid = slug(channel, "channel")
        subset = "AND s.id IN (SELECT value FROM json_each(?))" if only_ids is not None else ""
        params = (json.dumps(only_ids),) if only_ids is not None else ()
        # An accepted reply ready by the end of its question shares that
        # question's place, before the song. A later reply keeps its own
        # place, so it cannot split another DJ's introduction and track.
        # Use the exact ask, since a thread can have several pending turns.
        # After an upgrade an older player may already have moved past it.
        # Only insertion order distinguishes consecutive admissions with
        # identical timestamps. The question is always inserted before its reply.
        page = "" if limit is None else "LIMIT ? OFFSET ?"
        bounds = () if limit is None else (limit, offset)
        return self.db.execute(
            f"""
            {self._REQUESTS_FIRST}
            SELECT s.* FROM segments s
            LEFT JOIN moved m ON s.rowid IN (m.head, m.song)
            LEFT JOIN panel_asks a ON s.is_panel = 1 AND a.reply_segment_id = s.id
                AND a.channel = s.channel AND a.state = ?
            LEFT JOIN segments q ON q.id = a.ask_segment_id AND q.channel = s.channel
                AND (q.status IN (?, ?) OR (q.status = ? AND q.id = COALESCE(
                    (SELECT json_extract(value, '$[0]') FROM meta WHERE key='playout_tail:' || s.channel),
                    (SELECT id FROM segments WHERE channel = ? AND started_at IS NOT NULL
                     ORDER BY started_at DESC, rowid DESC LIMIT 1)
                )))
                AND (q.ends_at IS NULL OR s.created_at <= q.ends_at)
            WHERE s.channel = ? AND s.status = ? {subset}
            ORDER BY (s.id = (SELECT value FROM meta WHERE key=?)) DESC,
                     COALESCE(m.announced, 0) DESC,
                     COALESCE(m.place, q.rowid, s.rowid), m.place IS NULL, s.rowid
            {page}
            """,
            (cid, cid, AskState.ANSWERED.value, SegmentStatus.QUEUED.value, SegmentStatus.PLAYING.value,
             SegmentStatus.FINISHED.value, cid, cid, SegmentStatus.QUEUED.value, *params,
             f"panel_reserve_song:{cid}", *bounds),
        )

    def queued_ownership(self, channel: str, *, excluding: Sequence[str] = ()) -> list[dict]:
        """Read the queue in admission order without audio, text or track metadata."""
        where, args = self._queued(slug(channel, "channel"), excluding)
        rows = self.db.execute(
            f"""SELECT id, kind, programme_key, created_at, speaker, is_panel, thread_id, status
                FROM segments {where} ORDER BY rowid""", args,
        )
        return [dict(row) for row in rows]

    def next_queued(self, channel: str = "main") -> dict | None:
        return next(iter(self.queued_segments(channel, limit=1)), None)

    def start_segment(self, seg_id: str, now: float, *, until: float | None = None,
                      fill: FillSource | None = None) -> dict | None:
        with self.transaction():
            row = self.db.execute(
                "SELECT channel, duration, status, kind, speaker, is_panel, programme_key FROM segments WHERE id = ?",
                (seg_id,),
            ).fetchone()
            if row is None or row["status"] != SegmentStatus.QUEUED.value:
                return None
            if fill is not None and (row["speaker"] != "station" or not (
                    row["kind"] == SegmentKind.SPOT
                    or (fill == FillSource.STANDBY and row["kind"] == SegmentKind.TRACK))):
                raise ValueError("Only station spots or automatic songs can fill a gap")
            ends_at = now + max(1.0, float(row["duration"]))
            if until is not None:
                if until <= now:
                    return None
                ends_at = min(ends_at, until)
            # Read before advancing the clock, including the legacy lookup
            # for stations without a saved playout tail.
            previous = self._last_start(row["channel"])
            heard = self._theme_played(row["channel"], row["programme_key"], previous)
            try:
                cur = self.db.execute(
                    "UPDATE segments SET status = ?, started_at = ?, ends_at = ?, station_fill = ?, standby_fill = ?, "
                    "start_seq = (SELECT COALESCE(MAX(start_seq), 0) + 1 FROM segments WHERE start_seq>0) "
                    "WHERE id = ? AND status = ?",
                    (SegmentStatus.PLAYING.value, now, ends_at,
                     int(fill == FillSource.STATION), int(fill == FillSource.STANDBY), seg_id, SegmentStatus.QUEUED.value),
                )
            except sqlite3.IntegrityError:
                return None
            if cur.rowcount != 1:
                return None
            # The next presenter line returns the floor to the programme. Station IDs
            # may play meanwhile, including across a restart or a wall-clock change.
            if row["kind"] != SegmentKind.SPOT:
                pickup = f"panel_pickup:{row['channel']}"
                if row["is_panel"]:
                    self.set_meta(pickup, seg_id)
                elif row["kind"] == SegmentKind.TRACK:
                    # A song the station chose covers the wait. The presenter's
                    # next line still answers the same guest after it.
                    if row["speaker"] != "station":
                        self.db.execute("DELETE FROM meta WHERE key=?", (pickup,))
                else:
                    self.db.execute(
                        """DELETE FROM meta WHERE key=? AND EXISTS (
                               SELECT 1 FROM panel_asks WHERE reply_segment_id=meta.value AND host=?
                           )""", (pickup, row["speaker"]),
                    )
            # Advance once per aired track, even with no listeners. A rolled-back
            # start, a station break and a receiver poll must not consume a turn.
            if row["kind"] == SegmentKind.TRACK:
                self.set_meta(f"last_track:{row['channel']}", seg_id)
                self.db.execute(
                    """INSERT INTO track_air_credits(segment_id, artist, title)
                       SELECT s.id, t.artist, t.title FROM segments s JOIN tracks t ON t.id=s.track_id
                       WHERE s.id=?""", (seg_id,),
                )
                self.db.execute(
                    """INSERT INTO meta(key, value) VALUES(?, '1')
                       ON CONFLICT(key) DO UPDATE SET value = value + 1""",
                    (f"interval_rotation:{row['channel']}",),
                )
            # Any actual start consumes the previous clip's handoff.
            self.db.execute(
                "DELETE FROM meta WHERE key IN (?, ?)",
                (f"stopped_at:{row['channel']}", f"missed_answer:{row['channel']}"),
            )
            # Only the previous segment has a final cut. Append the announcement
            # time to the existing [start id, theme heard] pair in playout order.
            elapsed = self._announcement_seconds(previous, row["programme_key"], now)
            self.db.execute(
                """INSERT INTO meta(key,value) VALUES(?,json_array(?,?,?))
                   ON CONFLICT(key) DO UPDATE SET value=excluded.value""",
                (f"break_music:{row['channel']}", seg_id, int(heard), elapsed),
            )
            # A prepared answer can jump ahead of an earlier admission. A
            # wall-clock correction can also reverse started_at. Record the
            # actual start and its two possible handoffs in this transaction.
            self.db.execute(
                """INSERT INTO meta(key, value) VALUES (?1, json_array(?2))
                   ON CONFLICT(key) DO UPDATE SET value=json_array(
                       ?2, json_extract(value, '$[0]'), json_extract(value, '$[1]'))""",
                (f"playout_tail:{row['channel']}", seg_id),
            )
            self.db.execute(
                """UPDATE newsroom_items SET status='aired', updated_at=?
                     WHERE aired_segment_id=? AND status='queued'""", (now, seg_id),
            )
            self.db.execute(
                """UPDATE listener_requests SET status=?, handled_by=?, updated_at=?
                   WHERE reply_segment_id=? AND status=?""",
                (RequestStatus.PLAYED.value if row["kind"] == SegmentKind.TRACK else RequestStatus.REPLIED.value,
                 row["speaker"], now, seg_id, RequestStatus.PENDING.value),
            )
        return self.get_segment(seg_id)

    def heard_song(self, segment_id: str) -> float | None:
        """The first tick past this song's onset. Retain only one witness per channel."""
        row = self.db.execute(
            """SELECT json_extract(value,'$[1]') FROM segments s JOIN meta ON key='heard_song:' || s.channel
               WHERE s.id=? AND json_extract(value,'$[0]')=s.id""", (segment_id,),
        ).fetchone()
        return row[0] if row else None

    def observe_song(self, segment: dict, now: float) -> bool:
        if segment["kind"] == SegmentKind.TRACK:
            onset = segment["started_at"]
        else:
            if not (issued := self.issued_music(segment["id"])):
                return False
            onset, _ = issued
        if now <= onset:
            return False
        channel, sid = segment["channel"], segment["id"]
        if self.heard_song(sid) is None:
            self.set_meta(f"heard_song:{channel}", json.dumps([sid, now]))
        return True

    def finish_segment(self, seg_id: str, status: SegmentStatus = SegmentStatus.FINISHED, now: float | None = None,
                       *, reading_end: ReadingEnd | None = None):
        ts = time.time() if now is None else now
        with self.transaction():
            if reading_end is not None:
                self.db.execute("UPDATE reading_plays SET end_reason=? WHERE segment_id=? AND end_reason IS NULL",
                                (reading_end.value, seg_id))
            if status in (SegmentStatus.SKIPPED, SegmentStatus.CANCELLED, SegmentStatus.FAILED):
                if (heard := self.heard_song(seg_id)) is not None:
                    ts = max(ts, heard)
                self.db.execute(
                    # A delayed skip or stop cannot make a withdrawn song audible.
                    """UPDATE segments SET status = ?, ends_at = CASE
                           WHEN ends_at < ? AND EXISTS (
                               SELECT 1 FROM interludes i WHERE i.segment_id=segments.id AND i.music_at>=segments.ends_at
                           ) THEN ends_at ELSE ? END WHERE id = ?""",
                    (status.value, ts, ts, seg_id),
                )
                # A cancelled follow-up never gave its guest a chance to
                # answer. Close the invitation before the timeout sweep.
                if status == SegmentStatus.CANCELLED and (ask := self.question_for_segment(seg_id)):
                    self._withdraw_question(ask["id"], "question_cancelled", ts)
            else:
                self.db.execute(
                    "UPDATE segments SET status = ?, ends_at = COALESCE(ends_at, ?) WHERE id = ?",
                    (status.value, ts, seg_id),
                )
            self._settle_reading_plays()

    def reconcile_orphaned_playing(self, now: float) -> int:
        """Close out expired or corrupt PLAYING segments left behind by a previous crash."""
        with self.transaction():
            cur1 = self.db.execute(
                """UPDATE segments SET status = CASE WHEN EXISTS (
                       SELECT 1 FROM interludes i WHERE i.segment_id=segments.id AND i.music_at>=segments.ends_at
                   ) THEN ? ELSE ? END WHERE status=? AND started_at IS NOT NULL AND ends_at<=?""",
                (SegmentStatus.SKIPPED.value, SegmentStatus.FINISHED.value, SegmentStatus.PLAYING.value, now),
            )
            cur2 = self.db.execute(
                "UPDATE segments SET status = ?, ends_at = ? WHERE status = ? AND (started_at IS NULL OR ends_at IS NULL)",
                (SegmentStatus.FAILED.value, now, SegmentStatus.PLAYING.value),
            )
            self._settle_reading_plays()
            return cur1.rowcount + cur2.rowcount
