"""A listener can follow their own requests using the submission IDs kept in their browser."""

from __future__ import annotations

import json
import sqlite3
from dataclasses import dataclass
from pathlib import Path
from typing import Literal

import replay
from audio_files import stat_voice_safe
from media_vault import HEX64_RE
from models import RequestStatus, SegmentKind, SegmentStatus
from store_panel import request_id_for_submission

# A full page of JSON-encoded 32-digit IDs and a channel fits in the 4 KiB POST body.
PAGE_SIZE = 100


def request_ids(submissions: list[object]) -> tuple[str, ...]:
    if not 1 <= len(submissions) <= PAGE_SIZE:
        raise ValueError("Invalid number of submissions")
    return tuple(request_id_for_submission(item) for item in submissions)


@dataclass(frozen=True, slots=True)
class Progress:
    state: Literal["received", "queued", "playing", "finished", "interrupted", "replied", "dismissed", "unknown"]
    kind: SegmentKind | None = None
    started_at: float | None = None
    ended_at: float | None = None


def unreserved(status: str) -> Progress:
    # A presenter can answer without airing a segment. Withdrawing an unplayed
    # reservation returns an unanswered request to the presenter's inbox.
    match status:
        case RequestStatus.PENDING:
            return Progress("received")
        case RequestStatus.REPLIED:
            return Progress("replied")
        case _:
            return Progress("unknown")


def progress(row: sqlite3.Row) -> Progress:
    status = row["request_status"]
    if status == RequestStatus.DISMISSED:
        return Progress("dismissed")
    if row["reply_segment_id"] is None:
        return unreserved(status)
    if row["kind"] not in (SegmentKind.VOICE, SegmentKind.TRACK):
        return Progress("unknown")
    kind = SegmentKind(row["kind"])
    started, ended = row["started_at"], row["ends_at"]
    if started is None and row["start_seq"] == 0:
        if row["status"] == SegmentStatus.QUEUED and status == RequestStatus.PENDING:
            return Progress("queued", kind)
        if row["status"] in (SegmentStatus.SKIPPED, SegmentStatus.FAILED, SegmentStatus.CANCELLED):
            return unreserved(status)
        return Progress("unknown")
    # The station marks a request played at the start. Only the linked
    # segment tells us whether the whole recording aired.
    expected = RequestStatus.PLAYED if kind == SegmentKind.TRACK else RequestStatus.REPLIED
    if (status != expected or row["start_seq"] <= 0 or started is None or ended is None
            or ended < started or row["duration"] <= 0):
        return Progress("unknown")
    match row["status"]:
        case SegmentStatus.PLAYING:
            return Progress("playing", kind, started)
        case SegmentStatus.FINISHED if ended >= started + row["duration"]:
            return Progress("finished", kind, started, ended)
        case SegmentStatus.FINISHED | SegmentStatus.SKIPPED | SegmentStatus.FAILED | SegmentStatus.CANCELLED:
            return Progress("interrupted", kind, started, ended)
        case _:
            return Progress("unknown")


def entry(row: sqlite3.Row, audio: Path) -> dict[str, object] | None:
    if row["request_id"] is None:
        return None
    seen = progress(row)
    link = None
    if (seen.state == "finished" and row["replayable"] and HEX64_RE.fullmatch(row["programme_key"])
            and HEX64_RE.fullmatch(row["reply_segment_id"]) and stat_voice_safe(audio, row["audio_file"]) is not None):
        link = {"programme_id": row["programme_key"], "segment_id": row["reply_segment_id"]}
    return {
        "query": row["query_text"], "created_at": row["created_at"], "state": seen.state,
        "kind": seen.kind, "started_at": seen.started_at, "ended_at": seen.ended_at, "replay": link,
    }


def read(path: Path, audio: Path, channel: str, ids: tuple[str, ...], since: float) -> list[dict[str, object] | None]:
    """Use one read snapshot. Keep the caller's order without echoing credentials, names or notes."""
    with replay.archive(path) as db:
        rows = db.execute(
            f"""SELECT r.id AS request_id, r.query_text, r.created_at, r.status AS request_status, r.reply_segment_id,
                       s.kind, s.status, s.start_seq, s.started_at, s.ends_at, s.duration, s.programme_key, s.audio_file,
                       ({replay.SPOKEN}) AS replayable
                  FROM json_each(:ids) wanted
                  LEFT JOIN listener_requests r ON r.id=wanted.value AND r.channel=:channel
                  LEFT JOIN segments s ON s.id=r.reply_segment_id AND s.channel=r.channel
                 ORDER BY wanted.key""",
            {"ids": json.dumps(ids), "channel": channel, "since": since},
        ).fetchall()
    return [entry(row, audio) for row in rows]
