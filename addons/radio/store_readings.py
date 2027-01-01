"""Scheduled reading playout, station-break, queue-history, and song-rotation persistence methods for RadioStore."""

from __future__ import annotations

import json
import sqlite3
import stat
import time
from collections.abc import Iterable, Sequence
from pathlib import Path

from chapter_break import AiredSegment
from models import (
    AskState,
    PlayPurpose,
    RequestStatus,
    SegmentKind,
    SegmentStatus,
    slug,
)
from reading_clock import ReadingCue, ReadingEnd, ReadingPlay, ReadingRole
from replay import AIRING, CREDIT

from store_session import StoreSession

# Both the repeat interval and a station window count these recorded starts.
_NOTICE_START = "p.slot IS NULL AND p.category IN ('bumper','promo')"
_LAST_BOOKING = "SELECT max(slot) FROM station_plays WHERE channel=:channel"


class ReadingsStoreMixin(StoreSession):
    # ---- Readings ----

    def _settle_reading_plays(self):
        """Give every reading whose segment has ended the reason its status implies.

        Only an explicit reason passed to finish_segment can mark a skip as read.
        A pause, stop or programme cut also leaves `skipped`, so it reads again.
        """
        self.db.execute(
            """UPDATE reading_plays SET end_reason = (
                   SELECT CASE s.status WHEN ? THEN ? WHEN ? THEN ? ELSE ? END
                     FROM segments s WHERE s.id = reading_plays.segment_id)
               WHERE end_reason IS NULL
                 AND (SELECT status FROM segments WHERE id = reading_plays.segment_id) NOT IN (?, ?)""",
            (SegmentStatus.FINISHED.value, ReadingEnd.FINISHED.value,
             SegmentStatus.FAILED.value, ReadingEnd.FAILED.value, ReadingEnd.CUT.value,
             SegmentStatus.QUEUED.value, SegmentStatus.PLAYING.value),
        )

    def interrupt_open_readings(self, now: float) -> int:
        """At boot, before ordinary recovery: a reading cut off by the restart reads again."""
        with self.transaction():
            open_rows = [r["segment_id"] for r in self.db.execute(
                "SELECT segment_id FROM reading_plays WHERE end_reason IS NULL")]
            for seg_id in open_rows:
                self.db.execute("UPDATE reading_plays SET end_reason=? WHERE segment_id=?",
                                (ReadingEnd.INTERRUPTED.value, seg_id))
                self.db.execute("UPDATE segments SET status=?, ends_at=? WHERE id=? AND status=?",
                                (SegmentStatus.SKIPPED.value, now, seg_id, SegmentStatus.PLAYING.value))
            return len(open_rows)

    def record_reading_play(self, seg: dict, cue: ReadingCue):
        self.db.execute(
            """INSERT INTO reading_plays(segment_id, channel, book_id, role, sha256, edition, position,
                                          list_position, started_at)
               VALUES (?,?,?,?,?,?,?,?,?)""",
            (seg["id"], seg["channel"], cue.book.id, cue.role.value, cue.piece.sha256, cue.edition,
             cue.position, cue.list_position, seg["started_at"]),
        )

    @staticmethod
    def _reading_row(row: sqlite3.Row) -> ReadingPlay:
        return ReadingPlay(row["segment_id"], row["book_id"], ReadingRole(row["role"]), row["sha256"],
                           row["edition"], row["position"], row["list_position"],
                           ReadingEnd(row["end_reason"]) if row["end_reason"] is not None else None)

    def reading_play(self, seg_id: str) -> ReadingPlay | None:
        row = self.db.execute("SELECT * FROM reading_plays WHERE segment_id=?", (seg_id,)).fetchone()
        return self._reading_row(row) if row else None

    def recent_reading_bodies(self, channel: str) -> tuple[ReadingPlay, ...]:
        """The two latest body plays, newest first: enough to tell a repeated failure.

        A row is written in the transaction that starts its segment, so insertion
        order is airing order even if the wall clock steps back.
        """
        rows = self.db.execute(
            """SELECT * FROM reading_plays WHERE channel=? AND role=?
               ORDER BY rowid DESC LIMIT 2""",
            (slug(channel, "channel"), ReadingRole.BODY.value),
        ).fetchall()
        return tuple(self._reading_row(r) for r in rows)

    def last_presenter_output(self, channel: str, since: float) -> float | None:
        """When the last segment anyone but the station aired since `since` ended. None if there was none."""
        row = self.db.execute(
            """SELECT MAX(ends_at) FROM segments
                WHERE channel = ? AND started_at IS NOT NULL AND started_at >= ? AND speaker != 'station'""",
            (slug(channel, "channel"), since),
        ).fetchone()
        return row[0]

    def latest_reading_play(self, channel: str) -> ReadingPlay | None:
        """The last recording of any role a reading aired here. Insertion order is airing order."""
        row = self.db.execute("SELECT * FROM reading_plays WHERE +channel=? ORDER BY rowid DESC LIMIT 1",
                              (slug(channel, "channel"),)).fetchone()
        return self._reading_row(row) if row else None

    def aired_after(self, channel: str, segment_id: str) -> tuple[AiredSegment, ...]:
        """What started here after this segment, in playout order.

        A segment admitted earlier can start later, and the wall clock can step
        back. Only `start_seq` orders starts.
        """
        # Asked every tick while a break is open: read the starts since then, not the station's history.
        # SQLite seeks to the first lower bound it meets, so the one from the segment comes first;
        # `start_seq>0` only admits the partial index.
        rows = self.db.execute(
            """SELECT s.kind, s.speaker, s.ends_at, p.category, p.purpose
                 FROM segments s INDEXED BY idx_segments_start_seq LEFT JOIN station_plays p ON p.segment_id=s.id
                WHERE s.start_seq>(SELECT start_seq FROM segments WHERE id=?) AND s.start_seq>0 AND s.channel=?
                ORDER BY s.start_seq""", (segment_id, slug(channel, "channel")),
        ).fetchall()
        return tuple(AiredSegment(SegmentKind(r["kind"]), r["speaker"], r["ends_at"], r["category"], r["purpose"])
                     for r in rows)

    def hosted_tracks(self, channel: str, since: float, now: float) -> list[dict]:
        """Songs a presenter played to the end on this channel since `since`, least recently aired first.

        Every station fill and Auto DJ song speaks as the station, including old
        rows that carry no fill mark, so the speaker alone tells a presenter's song.
        """
        rows = self.db.execute(
            """SELECT t.*, MAX(s.started_at) AS last_aired,
                      MAX(s.status = ? AND COALESCE(s.speaker, 'station') != 'station'
                          AND s.ends_at >= s.started_at + s.duration) AS hosted
                 FROM segments s JOIN tracks t ON t.id = s.track_id
                WHERE s.channel = ? AND s.kind = ? AND s.started_at >= ? AND s.started_at <= ?
                GROUP BY t.id HAVING hosted = 1 AND t.seconds > 0
                ORDER BY last_aired, t.id""",
            (SegmentStatus.FINISHED.value, slug(channel, "channel"), SegmentKind.TRACK.value, since, now),
        ).fetchall()
        return [dict(r) for r in rows]

    def last_aired(self, channel: str, now: float) -> dict | None:
        """The segment that started last. One stamped after `now` is from before the clock stepped back."""
        row = self._last_start(slug(channel, "channel"))
        if row is None or row["started_at"] is None or row["started_at"] > now:
            return None
        return {key: row[key] for key in ("id", "programme_key", "status")}

    def reading_measurements(self) -> dict[str, float]:
        try:
            data = json.loads(self.get_meta("reading_durations_v1") or "{}")
        except (ValueError, RecursionError):
            return {}
        return data if isinstance(data, dict) else {}

    def save_reading_measurements(self, lengths: dict[str, float]):
        self.set_meta("reading_durations_v1", json.dumps(lengths, allow_nan=False, sort_keys=True))

    def pending_work_channels(self) -> set[str]:
        rows = self.db.execute(
            """SELECT channel FROM segments WHERE status = ?
               UNION SELECT channel FROM panel_asks WHERE state = ?
               UNION SELECT r.channel FROM meta m JOIN segments r ON r.id=m.value
                     WHERE m.key='panel_pickup:' || r.channel""",
            (SegmentStatus.QUEUED.value, AskState.OPEN.value),
        )
        return {row["channel"] for row in rows}

    def cancel_queued(self, channel: str | None = None) -> int:
        with self.transaction():
            if channel is not None:
                cid = slug(channel, "channel")
                cur = self.db.execute(
                    "UPDATE segments SET status = ? WHERE channel = ? AND status = ?",
                    (SegmentStatus.CANCELLED.value, cid, SegmentStatus.QUEUED.value),
                )
            else:
                cur = self.db.execute(
                    "UPDATE segments SET status = ? WHERE status = ?",
                    (SegmentStatus.CANCELLED.value, SegmentStatus.QUEUED.value),
                )
            return cur.rowcount

    def attach_intro(self, track_segment_id: str, intro_segment_id: str):
        self.db.execute("INSERT INTO track_intros VALUES (?,?)", (track_segment_id, intro_segment_id))

    def song_for_intro(self, channel: str, intro: str) -> tuple[str, str] | None:
        row = self.db.execute(
            """SELECT s.id, s.track_id FROM track_intros t JOIN segments s ON s.id=t.track_segment_id
               WHERE t.intro_segment_id=? AND s.channel=? AND s.status='queued'""", (intro, channel),
        ).fetchone()
        return (row["id"], row["track_id"]) if row else None

    def requested_song_after(self, channel: str, intro_id: str) -> tuple[str, float] | None:
        """Look only at queued songs paired with this introduction on this channel."""
        row = self.db.execute(
            """SELECT s.id, s.duration FROM segments s
               JOIN track_intros t ON t.track_segment_id=s.id
               JOIN listener_requests r ON r.reply_segment_id=s.id AND r.channel=s.channel
               WHERE s.channel=? AND s.status=? AND t.intro_segment_id=? AND r.status=?
               LIMIT 1""",
            (channel, SegmentStatus.QUEUED.value, intro_id, RequestStatus.PENDING.value),
        ).fetchone()
        return (row["id"], row["duration"]) if row else None

    def missing_intro(self, track_segment_id: str) -> bool:
        # Existing independent songs and the operator's direct cue have no pair.
        row = self.db.execute(
            """SELECT s.status, s.started_at FROM track_intros t
               JOIN segments s ON t.intro_segment_id=s.id WHERE t.track_segment_id=?""",
            (track_segment_id,),
        ).fetchone()
        return row is not None and (row["status"] != SegmentStatus.FINISHED or row["started_at"] is None)

    def introduced(self, track_segment_id: str) -> bool:
        """The song was queued with its own introduction."""
        return self.db.execute("SELECT 1 FROM track_intros WHERE track_segment_id=?",
                               (track_segment_id,)).fetchone() is not None

    def answers_request(self, segment_id: str) -> bool:
        """A listener asked for this song or line."""
        return self.db.execute("SELECT 1 FROM listener_requests WHERE reply_segment_id=?",
                               (segment_id,)).fetchone() is not None

    def station_measurements(self) -> dict[str, float]:
        try:
            data = json.loads(self.get_meta("station_durations_v1") or "{}")
        except (ValueError, RecursionError):
            return {}
        return data if isinstance(data, dict) else {}

    def save_station_measurements(self, lengths: dict[str, float]):
        self.set_meta("station_durations_v1", json.dumps(lengths, allow_nan=False, sort_keys=True))

    def opening_available(self, channel, start, end, now, previous_tick, duration):
        """The first clock turn of this slot, possibly behind its timed break."""
        stopped = self.stopped_at(channel)
        if stopped is not None and stopped >= start:
            return False
        row = self.db.execute(
            """SELECT max(CASE WHEN p.slot=?1 AND s.started_at<?5 THEN s.ends_at END) AS booked_end,
                      max(p.slot IS NULL OR s.status<>?2) AS occupied
               FROM segments s LEFT JOIN station_plays p ON p.segment_id=s.id
               WHERE s.channel=?3 AND s.started_at>=?1 AND s.started_at<?4""",
            (start, SegmentStatus.FINISHED, channel, end, start + duration),
        ).fetchone()
        # A delayed first tick can still catch the opening. Once the whole
        # recording would have ended, neither a clock gap nor a restart can
        # revive it. Only a spot begun at the transition moves that window.
        at = row["booked_end"]
        if at is None and (now == start or (previous_tick is not None and previous_tick < start)):
            at = start
        return not row["occupied"] and at is not None and at <= now < at + duration

    def end_music_at(self, segment_id: str, cut: float) -> bool:
        """Commit only an earlier end of the current instrumental, never a speech."""
        return self.db.execute(
            """UPDATE segments SET ends_at=?
                 WHERE id=? AND status='playing' AND started_at<=? AND ends_at>?
                   AND id IN (SELECT segment_id FROM station_plays WHERE segment_id=?
                               AND category IN ('opening','signal','gap'))""",
            (cut, segment_id, cut, cut, segment_id),
        ).rowcount == 1

    def notice_order(self, channel: str, files: list[str]) -> dict[str, None]:
        """Recover the last real start per ordinary notice in the loaded reel."""
        return self._start_order(channel, files, ("bumper", "promo"))

    def ad_order(self, channel: str, files: list[str]) -> dict[str, None]:
        """These ads that have aired here, on the hour or between chapters, longest ago first."""
        return self._start_order(channel, files, ("ad",))

    def _start_order(self, channel: str, files: list[str], categories: tuple[str, ...]) -> dict[str, None]:
        # Seek once per file on first use, even after years of promos.
        rows = self.db.execute(
            """SELECT last.audio_file FROM json_each(?) f
                 JOIN segments last ON last.rowid=(
                    SELECT s.rowid FROM segments s INDEXED BY idx_segments_notice
                    CROSS JOIN station_plays p ON p.segment_id=s.id
                     WHERE s.channel=? AND s.audio_file=f.value AND s.kind='spot' AND s.started_at IS NOT NULL
                       AND p.category IN (SELECT value FROM json_each(?))
                     ORDER BY s.start_seq DESC, s.started_at DESC, s.rowid DESC LIMIT 1)
                ORDER BY last.start_seq, last.started_at, last.rowid""",
            (json.dumps(files), channel, json.dumps(categories)),
        )
        return dict.fromkeys(row["audio_file"] for row in rows)

    def recent_station_starts(self, channel: str, *, music: bool) -> list[str]:
        rows = self.db.execute(
            """SELECT s.audio_file FROM station_plays p JOIN segments s ON s.id=p.segment_id
                LEFT JOIN interludes i ON i.segment_id=s.id
                WHERE p.channel=? AND (p.category IN ('original','gap'))=? AND s.started_at IS NOT NULL
                  AND p.category NOT IN ('handover','opening','signal')
                  -- An ad between chapters takes no turn from the hourly ads.
                  AND NOT (p.category='ad' AND p.slot IS NULL)
                  AND (i.music_at IS NULL OR i.music_at<s.ends_at)
                ORDER BY s.started_at DESC, s.rowid DESC LIMIT 8""", (channel, music),
        ).fetchall()
        return [row["audio_file"] for row in reversed(rows)]

    def interlude_cut_before_music(self, segment_id: str) -> bool:
        return self.db.execute(
            """SELECT 1 FROM interludes i JOIN segments s ON s.id=i.segment_id
                 WHERE i.segment_id=? AND i.music_at>=s.ends_at""", (segment_id,),
        ).fetchone() is not None

    def _last_start(self, channel: str) -> sqlite3.Row | None:
        # Playout order can differ from admission and wall-clock order.
        return self.db.execute(
            """WITH latest(id) AS (
                 SELECT json_extract(value,'$[0]') FROM meta WHERE key='playout_tail:' || ?1
               )
               SELECT s.id,s.programme_key,s.kind,s.started_at,s.ends_at,s.status,p.category,i.music_at,
                      json_extract(m.value,'$[1]') AS before_start,
                      CASE WHEN s.id=(SELECT id FROM latest)
                           THEN coalesce(json_extract(m.value,'$[2]'),0) END AS prior_seconds
               FROM segments s
               LEFT JOIN station_plays p ON p.segment_id=s.id
               LEFT JOIN interludes i ON i.segment_id=s.id
               LEFT JOIN meta m ON m.key='break_music:' || s.channel AND json_extract(m.value,'$[0]')=s.id
               WHERE s.channel=?1 AND s.id=coalesce(
                 (SELECT id FROM latest),
                 (SELECT id FROM segments WHERE channel=?1 AND started_at IS NOT NULL
                  ORDER BY started_at DESC,rowid DESC LIMIT 1))""", (channel,),
        ).fetchone()

    @staticmethod
    def _announcement_seconds(last: sqlite3.Row | None, programme_key: str | None, now: float) -> float:
        # The legacy wall-clock fallback cannot establish what aired last.
        # With a known start but no saved total, count only that one segment.
        if not last or last["programme_key"] != programme_key or last["prior_seconds"] is None:
            return 0.0
        start, end = last["started_at"], last["ends_at"]
        if (last["status"] not in (SegmentStatus.PLAYING, SegmentStatus.FINISHED)
                or start is None or end is None or end <= start):
            return 0.0
        if last["status"] == SegmentStatus.PLAYING:
            if now < start:
                return 0.0
            end = min(end, now)
        if last["category"] in ("ad", "campaign"):
            return last["prior_seconds"]
        if last["category"] in ("bumper", "promo", "traffic", "weather", "signal"):
            return last["prior_seconds"] + (end - start)
        return 0.0

    def announcement_seconds(self, channel: str, programme_key: str, now: float) -> float:
        """Consecutive station speech during this gap, excluding booked spots and silence."""
        return self._announcement_seconds(self._last_start(channel), programme_key, now)

    def break_music_due(self, channel: str, programme_key: str, *, repeat: bool,
                        playing_id: str | None = None, missed_answer: bool = False) -> bool:
        row = self._last_start(channel)
        if missed_answer:
            # A missing reply can skip the opening notice, but a theme
            # already heard in this gap still counts against rotation.
            return repeat or not self._theme_played(channel, programme_key, row)
        if not row or row["started_at"] is None or row["ends_at"] is None:
            return False
        if row["programme_key"] != programme_key or row["category"] not in ("bumper", "promo", "ad", "campaign", "signal"):
            return False
        # A preview may project the natural end of exactly the current notice.
        if playing_id is not None:
            if row["status"] != SegmentStatus.PLAYING or row["id"] != playing_id:
                return False
        elif row["status"] != SegmentStatus.FINISHED:
            return False
        return repeat or not self._theme_played(channel, programme_key, row)

    def _theme_played(self, channel: str, programme_key: str | None, row: sqlite3.Row | None) -> bool:
        if not row or row["programme_key"] != programme_key:
            return False
        # A failed item with no start time cannot establish playback or
        # erase the last audible theme that preceded it.
        if row["started_at"] is not None and row["ends_at"] is not None:
            if row["kind"] != SegmentKind.SPOT and row["ends_at"] > row["started_at"]:
                return False
            if row["music_at"] is not None and row["music_at"] < row["ends_at"]:
                return True
        if row["before_start"] is not None:
            return bool(row["before_start"])
        # A legacy clock kept three starts in actual order. Prefer a decisive
        # entry there before consulting older admissions.
        decisive = """ LEFT JOIN interludes i ON i.segment_id=s.id
                        WHERE s.channel=? AND s.started_at IS NOT NULL
                        AND (s.programme_key IS NOT ? OR (s.kind!='spot' AND s.ends_at>s.started_at)
                             OR i.music_at<s.ends_at) """
        marker = self.db.execute(
            """SELECT s.programme_key, i.music_at < s.ends_at AS heard
               FROM json_each((SELECT value FROM meta WHERE key=?)) tail
               CROSS JOIN segments s ON s.id=tail.value""" + decisive + "ORDER BY tail.key LIMIT 1",
            (f"playout_tail:{channel}", channel, programme_key),
        ).fetchone()
        if marker is None:
            # A theme is inserted at its actual start with an empty queue.
            # Reordering queued voices cannot move one across that boundary.
            marker = self.db.execute(
                "SELECT s.programme_key, i.music_at < s.ends_at AS heard FROM segments s"
                + decisive + "ORDER BY s.rowid DESC LIMIT 1",
                (channel, programme_key),
            ).fetchone()
        return bool(marker and marker["programme_key"] == programme_key and marker["heard"])

    def weather_aired(self, channel: str, expires: float) -> bool:
        # The source timestamp, not the rendered voice or process instance,
        # identifies the edition. Timed advertising slots stay independent.
        return self.db.execute(
            """SELECT 1 FROM station_plays
               WHERE channel=? AND category='weather' AND valid_until>=? LIMIT 1""",
            (channel, expires),
        ).fetchone() is not None

    def traffic_since(self, channel: str, since: float) -> bool:
        # Only a real start, even one followed by a restart, consumes the interval.
        return self.db.execute(
            """SELECT 1 FROM segments s JOIN station_plays p ON p.segment_id=s.id
               WHERE s.channel=? AND s.started_at>? AND p.category='traffic' LIMIT 1""",
            (channel, since),
        ).fetchone() is not None

    def station_play(self, segment_id: str) -> tuple[str, float | None, PlayPurpose] | None:
        """The category, hourly slot and purpose recorded when the station started this segment."""
        row = self.db.execute(
            "SELECT category, slot, purpose FROM station_plays WHERE segment_id=?", (segment_id,),
        ).fetchone()
        return (row["category"], row["slot"], PlayPurpose(row["purpose"])) if row else None

    def intro_of(self, track_segment_id: str) -> str | None:
        """The spoken introduction recorded for a song, if it had one."""
        row = self.db.execute(
            "SELECT intro_segment_id FROM track_intros WHERE track_segment_id=?", (track_segment_id,),
        ).fetchone()
        return row[0] if row else None

    def last_station_slot(self, channel: str, *, window: tuple[int, int] | None = None) -> float | None:
        """Include service in the current station window, even by an unslotted notice.

        A late campaign can also serve the current window although its recorded
        slot is earlier. The first instant counts. Inspect both facts in one
        SQLite snapshot without changing a spot's actual booking or its rest.
        """
        if window is None:
            return self.db.execute(_LAST_BOOKING, {"channel": channel}).fetchone()[0]
        start, end = window
        last, started = self.db.execute(
            f"""SELECT ({_LAST_BOOKING}), EXISTS (
                SELECT 1 FROM segments s JOIN station_plays p ON p.segment_id=s.id
                WHERE s.channel=:channel AND s.started_at>=:start AND s.started_at<:end
                  AND (p.slot IS NOT NULL OR ({_NOTICE_START})))""",
            {"channel": channel, "start": start, "end": end},
        ).fetchone()
        if started and (last is None or start > last):
            return start
        return last

    def reserved_seconds(self, channel: str, *, excluding: Sequence[str] = ()) -> float:
        where, args = self._queued(channel, excluding)
        return self.db.execute("SELECT coalesce(sum(duration), 0) FROM segments " + where, args).fetchone()[0]

    def recent_notices(self, channel: str, since: float) -> set[str]:
        """Count starts on the station clock, even if a notice was skipped."""
        return {r[0] for r in self.db.execute(
            f"""SELECT s.audio_file FROM segments s JOIN station_plays p ON s.id=p.segment_id
                  WHERE s.channel=? AND s.started_at>? AND {_NOTICE_START}""", (channel, since),
        )}

    def recent_timed_starts(self, channel: str, since: float) -> dict[str, float]:
        # Drive the join from the bounded rest window on idx_segments_started.
        return dict(self.db.execute(
            """SELECT s.audio_file, max(s.started_at) FROM segments s JOIN station_plays p ON p.segment_id=s.id
                 WHERE s.channel=? AND s.started_at>? AND p.channel=s.channel AND p.slot IS NOT NULL
                 GROUP BY s.audio_file""",
            (channel, since),
        ))

    def song_start_times(self, channel: str, since: float, until: float) -> list[float]:
        """Boundaries at which the rolling set may change during a spoken lead-in."""
        # The window is a few seconds long. Enter each table by its time, not by every segment of the channel.
        return [row[0] for row in self.db.execute(
            """SELECT started_at FROM segments
               WHERE channel=? AND kind='track' AND started_at>=? AND started_at<? AND started_at<ends_at
               UNION
               SELECT i.music_at FROM interludes i CROSS JOIN segments s ON s.id=i.segment_id
               WHERE s.channel=? AND i.music_at>=? AND i.music_at<? AND i.music_at<s.ends_at
               UNION
               SELECT l.music_at FROM listener_intervals l CROSS JOIN segments s ON s.id=l.segment_id
               WHERE s.channel=? AND l.music_at>=? AND l.music_at<?
               UNION
               SELECT s.started_at FROM segments s CROSS JOIN station_plays p ON p.segment_id=s.id
               WHERE s.channel=? AND s.started_at>=? AND s.started_at<? AND s.started_at<s.ends_at
                 AND p.channel=s.channel AND p.category='signal' AND p.purpose='transition'
               ORDER BY 1""", (channel, since, until) * 4,
        )]

    def station_music_since(self, channel: str, since: float, until: float, now: float, *,
                            excerpt_since: float | None = None) -> list[tuple[str, str | None]]:
        # Start from what is recent: excerpts by the time of their music, and
        # signals by their start. The station keeps every signal it ever aired.
        rows = self.db.execute(
            """SELECT s.audio_file, p.original_sha256, p.broadcast_sha256 FROM interludes i
               CROSS JOIN segments s ON s.id=i.segment_id JOIN station_plays p ON p.segment_id=i.segment_id
               WHERE i.music_at>=? AND i.music_at<? AND i.music_at<s.ends_at AND s.channel=?
                 AND (s.status!='playing' OR i.music_at<=? OR s.id=(
                     SELECT json_extract(value,'$[0]') FROM meta WHERE key=?))
                 AND (p.category='gap' OR (p.category='original' AND i.music_at>=?))
                 AND s.started_at IS NOT NULL
               UNION
               SELECT s.audio_file, p.original_sha256, NULL FROM segments s CROSS JOIN station_plays p ON p.segment_id=s.id
               WHERE s.channel=? AND s.started_at>=? AND s.started_at<? AND s.started_at<s.ends_at
                 AND p.channel=s.channel AND p.category='signal' AND p.purpose='transition'""",
            (since, until, channel, now, f"heard_song:{channel}",
             since if excerpt_since is None else excerpt_since, channel, since, until),
        )
        return self._rotation_masters(rows)

    @staticmethod
    def _rotation_masters(rows) -> list[tuple[str, str | None]]:
        # One airplay, two ways the same performance could return. Legacy
        # excerpts without a known master still resolve by their verified file.
        return [(name, master) for name, original, broadcast in rows
                for master in ((original, broadcast) if broadcast else (original,))]

    def announced_originals(self, channel: str, now: float) -> list[tuple[str, str | None]]:
        """An introduction holds its song until the music starts or the clip is cut."""
        rows = self.db.execute(
            """SELECT s.audio_file, p.original_sha256, p.broadcast_sha256 FROM segments s
               JOIN interludes i ON i.segment_id=s.id JOIN station_plays p ON p.segment_id=s.id
               WHERE s.channel=? AND s.status='playing' AND p.category IN ('original','gap')
                 AND i.music_at>? AND i.music_at<s.ends_at""", (channel, now),
        )
        return self._rotation_masters(rows)

    def credit_signal_masters(self, verified: dict[str, str]) -> None:
        """Recognise legacy plays by a verified cue filename, which includes its master hash."""
        if not verified:
            return
        rows = self.db.execute(
            """SELECT s.id, s.audio_file FROM station_plays p JOIN segments s ON s.id=p.segment_id
               WHERE p.category='signal' AND p.original_sha256 IS NULL AND s.channel=p.channel"""
        )
        credits = [(verified[name], segment) for segment, name in rows if name in verified]
        if credits:
            with self.transaction():
                self.db.executemany(
                    """UPDATE station_plays SET original_sha256=? WHERE segment_id=?
                       AND category='signal' AND original_sha256 IS NULL""", credits,
                )

    def record_station_play(self, seg: dict, category: str, slot: float | None, expires: float | None,
                            *, original_sha256: str | None = None, broadcast_sha256: str | None = None,
                            purpose: PlayPurpose = PlayPurpose.TRANSITION):
        self.db.execute(
            """INSERT INTO station_plays(segment_id, channel, category, slot, valid_until,
                                         original_sha256, broadcast_sha256, purpose)
               VALUES (?,?,?,?,?,?,?,?)""",
            (seg["id"], seg["channel"], category, slot, expires, original_sha256, broadcast_sha256, purpose.value),
        )

    def issued_music(self, segment_id: str) -> tuple[float, str | None] | None:
        """Issued onset and master. Signals have no spoken introduction."""
        row = self.db.execute(
            """SELECT CASE p.category WHEN 'signal' THEN s.started_at ELSE i.music_at END, p.original_sha256
               FROM station_plays p JOIN segments s ON s.id=p.segment_id
               LEFT JOIN interludes i ON i.segment_id=p.segment_id
               WHERE p.segment_id=? AND ((p.category IN ('original','gap') AND i.music_at IS NOT NULL)
                                     OR (p.category='signal' AND s.started_at IS NOT NULL))""", (segment_id,),
        ).fetchone()
        return (row[0], row[1]) if row else None

    def cut_before_music(self, segment_id: str, now: float) -> None:
        """Keep the first policy cut across polls and restarts. The clock still owns settlement."""
        self.db.execute(
            """UPDATE segments SET ends_at=? WHERE id=? AND status='playing' AND started_at<=? AND ends_at>?
               AND EXISTS (SELECT 1 FROM interludes i WHERE i.segment_id=segments.id AND i.music_at>?)""",
            (now, segment_id, now, now, now),
        )

    def music_offset(self, segment: dict) -> float | None:
        row = self.db.execute("SELECT music_at FROM interludes WHERE segment_id=?", (segment["id"],)).fetchone()
        return row["music_at"] - segment["started_at"] if row else None

    def record_interlude(self, seg_id: str, music_at: float):
        self.db.execute("INSERT INTO interludes(segment_id, music_at) VALUES (?,?)", (seg_id, music_at))

    def playlist(self, channel: str = "main", *, limit: int = 40, before: float | None = None,
                 now: float | None = None) -> list[dict]:
        cid = slug(channel, "channel")
        lim = max(1, min(int(limit), 100))
        ts = time.time() if now is None else now
        # Bound both indexed streams before combining them. Programme history
        # can outlive the audio by years and is read on every host handoff.
        query = f"""
            WITH catalogue AS (
                SELECT *, NULL AS music_at, started_at AS song_start, rowid AS insertion
                FROM segments WHERE channel = ?1 AND kind = ?2 AND started_at < ?3
                ORDER BY started_at DESC, track_id, rowid LIMIT ?4
            ), originals AS (
                SELECT s.*, i.music_at, i.music_at AS song_start, s.rowid AS insertion
                FROM interludes AS i CROSS JOIN segments AS s ON s.id = i.segment_id
                WHERE i.music_at <= ?5 AND i.music_at < ?3 AND i.music_at < s.ends_at
                  AND s.channel = ?1 AND s.started_at IS NOT NULL
                ORDER BY i.music_at DESC, s.track_id, s.rowid LIMIT ?4
            ), played AS (
                SELECT * FROM catalogue UNION ALL SELECT * FROM originals
                ORDER BY song_start DESC, track_id, insertion LIMIT ?4
            )
            SELECT s.*, {CREDIT} FROM played s {AIRING}
            ORDER BY s.song_start DESC, s.track_id, s.insertion
            """
        # Match and load the recordings in the same snapshot. The catalogue
        # can change between this page and the next listener's request.
        with self.transaction(snapshot=True):
            rows = self.db.execute(query, (
                cid, SegmentKind.TRACK.value, before if before is not None else float("inf"), lim, ts,
            )).fetchall()
            recordings = self._track_rows([row["recording_id"] for row in rows if row["recording_id"]])
        songs = []
        for row in rows:
            item = self._segment_fields(row)
            item["track"] = self._row_to_track(recordings.get(item.pop("recording_id")))
            for field in ("song_start", "insertion"):
                item.pop(field)
            if row["music_at"] is not None:
                item["started_at"] = row["music_at"]
                item["duration"] = row["ends_at"] - row["music_at"]
            songs.append(item)
        return songs

    def script_history(
        self,
        channel: str = "main",
        *,
        limit: int = 30,
        before: float | None = None,
        before_id: str | None = None,
        kind: str | None = None,
    ) -> list[dict]:
        """Read newest scripts first. Use the segment ID to continue within ties."""
        cid = slug(channel, "channel")
        lim = max(1, min(int(limit), 100))
        kinds: tuple[str, ...] = (SegmentKind.VOICE.value, SegmentKind.SPOT.value)
        if kind not in (None, "all"):
            if kind not in kinds:
                raise ValueError("kind must be 'all', 'voice', or 'spot'")
            kinds = (kind,)
        query = (
            "SELECT * FROM segments WHERE channel = ? AND kind = ? "
            "AND started_at IS NOT NULL AND TRIM(COALESCE(text, '')) != ''"
        )
        cursor: list[object] = []
        if before_id is not None:
            if before is None or not before_id:
                raise ValueError("before_id requires a timestamp and a non-empty segment ID")
            query += " AND (started_at, id) < (?, ?)"
            cursor.extend((float(before), before_id))
        elif before is not None:
            query += " AND started_at < ?"
            cursor.append(float(before))
        # Merge ordered index ranges. IN across both kinds needs a temporary sort.
        sql = " UNION ALL ".join(query for _ in kinds)
        params = [value for k in kinds for value in (cid, k, *cursor)]
        rows = self.db.execute(
            f"{sql} ORDER BY started_at DESC, id DESC LIMIT ?",
            [*params, lim],
        ).fetchall()
        return [self._row_to_segment(r) for r in rows]

    def finished_voice_ids(self, channel: str) -> list[str]:
        """Certify only the current tail and one adjacent reply, newest first."""
        cid = slug(channel, "channel")
        rows = self.db.execute(
            """SELECT s.id, s.status, s.kind, s.audio_file
               FROM json_each((SELECT value FROM meta WHERE key=?)) AS tail
               CROSS JOIN segments s ON s.id=tail.value
               WHERE s.channel=? AND s.started_at IS NOT NULL AND s.status!=?
               ORDER BY tail.key LIMIT 2""",
            (f"playout_tail:{cid}", cid, SegmentStatus.PLAYING),
        )
        barrier = self.get_meta(f"stopped_voice:{cid}")
        allowed = []
        for row in rows:
            # Never bridge a song, skip, withdrawn reply or explicit stop.
            if (row["status"] != SegmentStatus.FINISHED or not row["audio_file"]
                    or row["kind"] not in (SegmentKind.VOICE, SegmentKind.SPOT)
                    or row["id"] == barrier):
                break
            name = row["audio_file"]
            try:
                if Path(name).name != name or not stat.S_ISREG((self.audio_dir / name).lstat().st_mode):
                    break
            except OSError:
                break
            allowed.append(row["id"])
        return allowed

    def stop_handoff(self, channel: str):
        if previous := self.finished_voice_ids(channel):
            self.set_meta(f"stopped_voice:{channel}", previous[0])

    def recent_segments(self, channel: str = "main", limit: int = 10) -> list[dict]:
        cid = slug(channel, "channel")
        # History and handover used to visit equal airtimes in channel/status
        # index order. Keep that order even when SQLite uses a time index.
        rows = self.db.execute(
            """
            SELECT * FROM segments
            WHERE channel = ? AND status IN (?, ?, ?)
            ORDER BY COALESCE(started_at, created_at) DESC, status, created_at, id LIMIT ?
            """,
            (
                cid,
                SegmentStatus.PLAYING.value,
                SegmentStatus.FINISHED.value,
                SegmentStatus.SKIPPED.value,
                max(1, min(int(limit), 50)),
            ),
        ).fetchall()
        return [self._row_to_segment(r) for r in rows]

    # One index search per credit. An artist's other songs are never read.
    _TRACKS_WITH_CREDITS = """
        SELECT r.track_id FROM credits c CROSS JOIN rotation_credits r ON r.artist=c.artist AND r.title=c.title
    """

    def same_song_ids(self, ids: set[str]) -> set[str]:
        """Group artist/title credits for rotation only, never for playback rights."""
        if not ids:
            return set()
        rows = self.db.execute(
            """WITH credits(artist,title) AS (
                 SELECT DISTINCT r.artist, r.title
                   FROM json_each(?) wanted CROSS JOIN rotation_credits r ON r.track_id=wanted.value
                   WHERE r.artist<>'' AND r.title<>''
               )""" + self._TRACKS_WITH_CREDITS, (json.dumps(sorted(ids)),),
        )
        return ids.union(r[0] for r in rows)

    def used_uploads(self, channel: str, since: float, until: float, used: set[str],
                     uploads: dict[str, dict]) -> set[str]:
        """Check previews independently against today's credits without publishing any of them."""
        credits = {tid: [t["artist"], t["title"]] for tid, t in uploads.items()}
        matches = self.db.execute(
            """WITH taken(artist,title) AS (
                   SELECT t.artist, t.title FROM json_each(?) ids JOIN tracks t ON t.id=ids.value
                   UNION ALL
                   SELECT c.artist, c.title FROM segments s JOIN track_air_credits c ON c.segment_id=s.id
                   WHERE s.channel=? AND s.kind='track' AND s.started_at>=? AND s.started_at<?
                     AND s.started_at<s.ends_at
               )
               SELECT u.key FROM json_each(?) u
               WHERE (json_extract(u.value,'$[0]') COLLATE NOCASE,
                      radio_rotation_title(json_extract(u.value,'$[1]')) COLLATE NOCASE)
                 IN (SELECT artist, radio_rotation_title(title) FROM taken WHERE artist<>'' AND title<>'')""",
            (json.dumps(sorted(used)), channel, since, until, json.dumps(credits)),
        )
        return {r[0] for r in matches}

    def last_track_starts(self, channel: str, ids: Iterable[str] | None = None) -> dict[str, float]:
        """When each recording (or each one of `ids`) last started on this channel, whoever chose it."""
        only = "" if ids is None else "AND track_id IN (SELECT value FROM json_each(?))"
        args = (slug(channel, "channel"),) if ids is None else (slug(channel, "channel"), json.dumps(sorted(ids)))
        return dict(self.db.execute(
            f"""SELECT track_id, max(started_at) FROM segments
                WHERE channel=? AND kind='track' AND track_id IS NOT NULL {only} AND started_at IS NOT NULL
                GROUP BY track_id""", args,
        ).fetchall())

    def aired_tracks(self, channel: str, since: float, until: float, *, replacing: str | None = None) -> set[str]:
        """All aired IDs plus releases matching the credits at the actual start."""
        rows = self.db.execute(
            """WITH credits(track_id,artist,title) AS (
                   SELECT s.track_id, c.artist, radio_rotation_title(c.title)
                     FROM segments s LEFT JOIN track_air_credits c ON c.segment_id=s.id
                    WHERE s.channel=? AND s.kind='track' AND s.started_at>=? AND s.started_at<?
                      AND s.started_at<s.ends_at
               )
               SELECT track_id FROM credits UNION ALL """ + self._TRACKS_WITH_CREDITS + " WHERE r.track_id IS NOT ?",
            (channel, since, until, replacing),
        )
        return {row[0] for row in rows if row[0]}

    def scheduled_tracks(self, channel: str) -> set[str]:
        rows = self.db.execute(
            "SELECT track_id FROM segments WHERE channel=? AND kind='track' AND status IN ('queued','playing')",
            (channel,),
        )
        return {r[0] for r in rows if r[0]}

    def recently_played_track_ids(self, channel: str = "main", *, hours: float = 12.0, now: float | None = None) -> set[str]:
        cid = slug(channel, "channel")
        cutoff = (time.time() if now is None else now) - hours * 3600.0
        # The queue has no time limit. Read it independently of the recent
        # airtime range and let the result set deduplicate overlapping tracks.
        rows = self.db.execute(
            """
            SELECT track_id FROM segments
            WHERE channel = ?1 AND kind = ?2 AND status IN (?3, ?4)
            UNION ALL
            SELECT track_id FROM segments
            WHERE channel = ?1 AND kind = ?2 AND started_at >= ?5
            """,
            (cid, SegmentKind.TRACK.value, SegmentStatus.QUEUED.value, SegmentStatus.PLAYING.value, cutoff),
        )
        return {r["track_id"] for r in rows if r["track_id"]}

    def count_segments(self, status: SegmentStatus, channel: str | None = None) -> int:
        if channel is not None:
            cid = slug(channel, "channel")
            row = self.db.execute(
                "SELECT COUNT(*) AS c FROM segments WHERE channel = ? AND status = ?",
                (cid, status.value),
            ).fetchone()
        else:
            row = self.db.execute(
                "SELECT COUNT(*) AS c FROM segments WHERE status = ?",
                (status.value,),
            ).fetchone()
        return int(row["c"]) if row else 0

    def active_channels_count(self) -> int:
        row = self.db.execute(
            "SELECT COUNT(DISTINCT channel) AS c FROM segments WHERE status = ?",
            (SegmentStatus.PLAYING.value,),
        ).fetchone()
        return int(row["c"]) if row else 0
