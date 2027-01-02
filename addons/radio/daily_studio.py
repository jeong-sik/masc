"""Owner-only station editions. Never use listener HTTP routes or the playout writer for reporting."""

from __future__ import annotations

import asyncio
from contextlib import closing, contextmanager
from dataclasses import asdict, dataclass, replace
from datetime import datetime
from itertools import groupby
import json
import logging
import os
from pathlib import Path
import re
import sqlite3
import stat
import tempfile
from zoneinfo import ZoneInfo

from daily_page import Publication, SongStarts, render, render_preview, source, timing
from models import (SegmentStatus, StationConfig, directory, identity, programme_identity, programme_window,
                    read_private_file)
from news_wire import FEEDS, active_sources
from programme_briefs import brief_key, brief_state, latest_brief, occurrence
from store import latest_by_feed

LOG = logging.getLogger("radio.daily")
OUTPUT = "daily-studio"
CONFIG = OUTPUT + ".json"


@dataclass(frozen=True)
class Desk:
    name: str
    motto: str
    timezone: str
    credits: dict[str, str]
    channels: dict[str, str]

    def tz(self):
        return ZoneInfo(self.timezone)


@dataclass(frozen=True)
class Edition:
    station: Desk
    start: int
    end: int
    at: float
    programmes: list[dict]
    headlines: list[dict]
    materials: list[dict]
    excerpts: bool
    carry: tuple = ()
    reply_waits: tuple = ()

    @property
    def day(self):
        return datetime.fromtimestamp(self.start, self.station.tz()).date().isoformat()


def _reject_nonfinite(token: str):
    raise ValueError(f"Non-finite JSON constant: {token}")


def enabled(home: Path) -> bool:
    try:
        doc = json.loads(
            read_private_file(home / CONFIG, max_bytes=1024, secret=True),
            parse_constant=_reject_nonfinite,
        )
    except FileNotFoundError:
        return False
    return (isinstance(doc, dict) and set(doc) == {"version", "enabled"} and type(doc["version"]) is int
            and doc["version"] == 1 and doc["enabled"] is True)


@contextmanager
def reader(database: Path, *, timeout=5.0):
    with closing(sqlite3.connect(database.absolute().as_uri() + "?mode=ro", uri=True, timeout=timeout)) as db:
        db.row_factory = sqlite3.Row
        db.execute(f"PRAGMA busy_timeout={max(1, int(timeout * 1000))}")
        db.execute("PRAGMA query_only=ON")
        db.execute("BEGIN")
        yield db


def front_page(station: StationConfig, home: Path, database: Path, now: float) -> list[dict]:
    # Selecting a cross-post can require scanning several hundred sources.
    # Never hold the playout loop while reading the newsroom.
    feeds = active_sources(home) or {}
    headlines = []
    with reader(database) as db:
        for ch in station.channels:
            if ch.enabled:
                for lead in latest_by_feed(db, ch.id, now, feeds.get(ch.id, ())):
                    source = lead["source"]
                    headlines.append({"channel": ch.id, "section": FEEDS[source["source_id"]].section,
                                      "title": lead["title"], "status": lead["status"], **source})
    return headlines


async def capture(air, now: float, *, tomorrow=False) -> Edition:
    """Take the same occurrence, assignment and source views available to the newsroom."""
    station = air.config.station
    tz = station.tz()
    start, end = station.broadcast_day(now)
    if tomorrow:
        start, end = station.broadcast_day(end)
    # A midnight jump can put the first instant at 01:00. Schedule hours
    # are relative to local 00:00, as in ChannelConfig.current_show().
    midnight = datetime.fromtimestamp(start, tz).replace(hour=0, minute=0, second=0, microsecond=0)
    programmes, materials = [], []
    headlines = [] if tomorrow else await asyncio.to_thread(
        front_page, station, air.config.data_dir, air.store.db_path, now)
    for ch in station.channels:
        if not ch.enabled:
            continue
        for show in sorted(ch.shows, key=lambda s: s.start_hour):
            left, right = programme_window(midnight, show.start_hour, show.end_hour)
            if left >= right:
                continue
            slot = occurrence(air, station, ch, left)
            programmes.append({
                "channel": ch.id, "title": show.title, "start": left, "end": right,
                "host": slot.host if slot else None, "panel": show.panelists, "format": show.format.value,
                "concept": show.concept, "topic": show.topic, "audience": show.audience, "aim": show.aim,
                "direction": show.direction, "sound": show.sound, "lens": show.lens,
                "key": slot.key if slot else None,
                "air_key": air._programme_key(ch, left) if slot and not show.panelists else None,
                "language": station.language, "scheduled": ch.active_host(left, tz),
                "programme": show.to_keeper(left, right, station.credits),
            })
            await asyncio.sleep(0)
    if not tomorrow and air.breaks and not air.breaks.suspended and not air.breaks_error:
        for clip in air.breaks.by_filename.values():
            rule = clip.rotation
            at = max(start, rule.start if rule.start is not None else start)
            if at + clip.duration > end:
                continue
            channels = [ch.id for ch in station.channels if ch.enabled
                        and rule.eligible(ch.id, at, tz, clip.duration)]
            if channels:
                materials.append({"title": clip.title, "text": clip.notice, "seconds": clip.duration,
                                  "file": clip.filename, "channels": channels, "kind": rule.kind,
                                  "minute": rule.minute, "from": rule.start, "until": rule.end})
    if air.config.last_error or station.revision != air.config.station.revision:
        raise ValueError("Roster changed during the desk read")
    desk = Desk(station.name, station.motto, station.timezone, dict(station.credits),
                {ch.id: ch.name for ch in station.channels if ch.enabled})
    return Edition(desk, start, end, now, programmes, headlines, materials, air.briefs.allow_youtube)


# Only airtime credits describe what played. Do not recover a missing credit
# from mutable search metadata or export private paths, requests or receipts.
_AIR = """
    SELECT s.id AS air_id, s.start_seq, s.channel, s.kind, s.status, s.speaker_name, s.title, s.started_at, s.ends_at,
           s.station_fill, s.is_panel,
           CASE WHEN s.status='finished' AND s.ends_at<=:cut AND s.kind='voice'
                     AND s.duration>0 AND s.ends_at>=s.started_at+s.duration THEN s.text END words,
           c.artist, c.title song, t.source, t.url, s.track_id, p.category, t.isrc catalogue_isrc,
           CASE WHEN v.ends_at<=:cut THEN v.text END intro,
           CASE WHEN v.ends_at<=:cut THEN v.started_at END intro_at,
           a.turn_index, q.started_at question_at, q.ends_at question_end, q.speaker_name presenter,
           CASE WHEN q.ends_at<=:cut THEN q.text END question,
           -- Take the very next start on this channel before checking who spoke.
           -- A song, interrupted line or clock correction must never be skipped.
           CASE WHEN s.is_panel=1 AND s.start_seq>0 AND q.start_seq>0
                     AND a.host=q.speaker AND a.guest=s.speaker AND a.thread_id=s.thread_id
                     AND q.thread_id=s.thread_id AND q.programme_key=s.programme_key THEN (
               SELECT CASE WHEN n.kind='voice' AND n.is_panel=0 AND n.speaker=a.host
                                 AND n.thread_id=s.thread_id AND n.programme_key=s.programme_key
                            THEN n.start_seq END
                 FROM segments n INDEXED BY idx_segments_start_seq
                -- Seek past this reply before testing the partial index's positive bound.
                WHERE n.start_seq>s.start_seq AND n.start_seq>0 AND n.channel=s.channel
                ORDER BY n.start_seq LIMIT 1
           ) END return_seq,
           max(coalesce(q.ends_at, s.ends_at), coalesce(v.ends_at, s.ends_at), s.ends_at) AS complete_at,
           json_extract(r.copy_json, '$.panel_report') report,
           r.submitted_at<=r.reviewed_at AND r.reviewed_at<=s.created_at
               AND s.created_at<=s.started_at AS presenter_clock_valid,
           CASE WHEN s.is_panel=0 AND d.author=s.speaker
                     AND json_extract(r.copy_json, '$.request_id') IS NULL
                     AND json_type(r.copy_json, '$.panel_reply') IS NULL
                     AND json_type(r.copy_json, '$.newsroom') IS NULL THEN r.revision END AS presenter_revision,
           -- Keep the original recording intent. Removing or skipping a linked
           -- song later cannot turn its introduction into a standalone line.
           CASE WHEN r.revision IS NOT NULL AND d.track_segment_id IS NULL AND s.station_fill=0 AND s.standby_fill=0
                     AND s.thread_id IS NULL AND json_extract(r.copy_json, '$.track_id') IS NULL
                     AND json_extract(r.copy_json, '$.ask_guest') IS NULL
                     AND json_extract(r.copy_json, '$.thread_id') IS NULL
                     AND json_extract(r.copy_json, '$.panel_report') IS NULL
                     AND json_extract(r.copy_json, '$.excerpt_id') IS NULL
                     AND json_extract(r.copy_json, '$.text')=s.text
                     AND NOT EXISTS (SELECT 1 FROM track_intros ti WHERE ti.intro_segment_id=s.id)
                     AND NOT EXISTS (SELECT 1 FROM newsroom_host_reads nr WHERE nr.segment_id=s.id)
                THEN s.programme_key END AS solo_key,
           d.author AS script_author, s.duration AS audio_seconds,
           r.submitted_at, s.created_at AS queued_at,
           notice.created_at AS review_notified_at, notice.delivered_at AS review_delivered_at,
           CASE WHEN s.is_panel=0 AND json_extract(r.copy_json, '$.request_id') IS NULL
                THEN json_extract(r.copy_json, '$.self_review.observation') END observation,
           CASE WHEN s.is_panel=0 AND json_extract(r.copy_json, '$.request_id') IS NULL
                THEN json_extract(r.copy_json, '$.self_review.change') END adjustment
      FROM segments s
      LEFT JOIN track_air_credits c ON c.segment_id=s.id
      LEFT JOIN tracks t ON t.id=s.track_id
      LEFT JOIN track_intros i ON i.track_segment_id=s.id
      -- Earlier speech must be complete at the read. A corrected clock
      -- can put the following start before the end of the preceding line.
      LEFT JOIN segments v ON v.id=i.intro_segment_id AND v.channel=s.channel AND v.kind='voice'
           AND v.status='finished' AND v.duration>0 AND v.ends_at>=v.started_at+v.duration
           AND (CASE WHEN v.start_seq>0 AND s.start_seq>0 THEN v.start_seq<s.start_seq
                     ELSE v.ends_at<=s.started_at END)
      LEFT JOIN station_plays p ON p.segment_id=s.id
      LEFT JOIN panel_asks a ON a.reply_segment_id=s.id AND a.channel=s.channel
      LEFT JOIN segments q ON q.id=a.ask_segment_id AND q.channel=s.channel AND q.kind='voice'
           AND q.status='finished' AND q.duration>0 AND q.ends_at>=q.started_at+q.duration
           AND (CASE WHEN q.start_seq>0 AND s.start_seq>0 THEN q.start_seq<s.start_seq
                     ELSE q.ends_at<=s.started_at END)
      LEFT JOIN radio_scripts d ON d.voice_segment_id=s.id AND d.channel=s.channel
      LEFT JOIN radio_script_versions r ON r.script_id=d.script_id AND r.revision=d.revision AND r.decision='approve'
      -- Redispatch replaces the invitation without changing the revision.
      -- Require one matching receipt so duplicates cannot multiply an aired line.
      LEFT JOIN signals notice ON notice.rowid=(
          SELECT CASE WHEN count(*)=1 THEN max(g.rowid) END FROM signals g
           WHERE g.receipt_id=r.review_event_id AND g.receipt_id!='superseded'
             AND g.binding='script_review' AND g.kind='radio_script_review' AND g.terminal_error IS NULL
             AND g.coalesce_key='script:'||r.script_id AND g.created_at BETWEEN r.submitted_at AND g.delivered_at
             AND g.delivered_at<=r.reviewed_at
             AND CASE WHEN json_valid(g.payload_json) THEN
                 json_extract(g.payload_json,'$.script_id')=r.script_id
                 AND json_extract(g.payload_json,'$.revision')=r.revision
                 AND json_extract(g.payload_json,'$.channel')=s.channel END)
     WHERE s.started_at>=:day AND s.started_at<:end AND s.started_at<=:cut
       AND s.status IN ('finished','playing','skipped')
     ORDER BY s.start_seq DESC, s.started_at DESC, s.rowid DESC
"""

# A decision can follow submission across midnight. Do not project that later
# verdict into yesterday. Exclude guest drafts, reader mail, and newsroom copy.
_REVIEWS = """
    SELECT d.channel, d.author, v.submitted_at, v.revision, v.reviewed_at, v.reviewer, v.decision, v.feedback,
           d.state='in_review' AND d.revision=v.revision AS awaiting
      FROM radio_script_versions v JOIN radio_scripts d USING(script_id)
     WHERE ((v.submitted_at>=:day AND v.submitted_at<:end AND v.submitted_at<=:cut)
         OR (v.reviewed_at>=:day AND v.reviewed_at<:end AND v.reviewed_at<=:cut))
       AND json_extract(v.copy_json, '$.request_id') IS NULL
       AND json_extract(v.copy_json, '$.panel_reply') IS NULL
       AND json_extract(v.copy_json, '$.newsroom') IS NULL
     ORDER BY v.submitted_at DESC, v.rowid DESC
"""


def _aired_wires(db, start, end, cut):
    """The original credit follows a full read even if its feed has since expired or changed."""
    # Most headlines never acquire a segment. Seek only those with an airtime link.
    rows = db.execute(
        """SELECT s.id, n.title, w.publisher, w.url, w.published_at,
                  n.channel=s.channel AND w.channel=s.channel AND s.title=w.publisher
                  AND s.text=n.spoken_text AND w.published_at<=w.verified_at
                  AND w.verified_at<=s.started_at AND s.started_at<w.expires_at
                  AND NOT EXISTS (SELECT 1 FROM newsroom_items other WHERE other.aired_segment_id=s.id
                                  AND other.id<>n.id AND other.status='aired') AS matched,
                  CASE WHEN c.corrected_at<=:cut THEN c.corrected_at END AS changed_at
             FROM newsroom_items n INDEXED BY idx_newsroom_seg
             CROSS JOIN segments s ON s.id=n.aired_segment_id
             LEFT JOIN news_sources w ON w.item_id=n.id
             LEFT JOIN news_air_corrections c ON c.item_id=n.id
            WHERE n.aired_segment_id IS NOT NULL AND n.status='aired' AND n.kind='bulletin' AND n.author='station-wire'
              AND s.started_at>=:start AND s.started_at<:end AND s.ends_at<=:cut
              AND s.status='finished' AND s.kind='voice' AND s.is_panel=0 AND s.text IS NOT NULL
              AND s.duration>0 AND s.ends_at>=s.started_at+s.duration""",
        {"start": start, "end": end, "cut": cut},
    )
    wires = {}
    for row in rows:
        # Report the missing link without attributing a different story to this line.
        if not row["matched"] or not source(row["url"]):
            wires[row["id"]] = {"matched": False}
        else:
            wires[row["id"]] = {k: row[k] for k in ("matched", "title", "publisher", "url", "published_at", "changed_at")}
    return wires


def ledger(db, edition: Edition, *, observed=None, wires=None) -> tuple[list[dict], list[dict]]:
    bounds = {"day": edition.start, "end": edition.end, "cut": observed or edition.at}
    if wires is None:
        wires = _aired_wires(db, edition.start, edition.end, bounds["cut"])
    air = [dict(row) for row in db.execute(_AIR, bounds)]
    for row in air:
        row["wire"] = wires.get(row.pop("air_id"))
    # A line belongs to its start date even if its voice ends after midnight.
    # A review received the following day is shown on that following day.
    reviews = [dict(row) for row in db.execute(_REVIEWS, bounds)]
    for item in reviews:
        if item["reviewed_at"] is not None and item["reviewed_at"] >= edition.end:
            item["awaiting"] = True
        if item["reviewed_at"] is None or item["reviewed_at"] > edition.at or item["reviewed_at"] >= edition.end:
            for key in ("reviewed_at", "reviewer", "decision", "feedback"):
                item[key] = None
    return air, reviews


def _carry_in(db, edition):
    # Only the interval crosses the date boundary. Its words, song credit
    # and start count stay on the day it began. A clock correction can
    # leave an earlier start extending beyond a later, shorter one.
    for row in db.execute(
        """SELECT s.channel, s.kind, s.station_fill, s.is_panel, s.started_at, s.ends_at, p.category
             FROM segments s LEFT JOIN station_plays p ON p.segment_id=s.id
            WHERE s.started_at<? AND s.ends_at>? AND s.status IN ('finished','playing','skipped')""",
        (edition.start, edition.start),
    ):
        if row["channel"] in edition.station.channels:
            yield dict(row)


def _target(root: Path, name: str) -> Path:
    target = root / name
    if target.is_symlink():
        raise ValueError("A desk file cannot be a symlink")
    if target.exists():
        info = target.lstat()
        if not stat.S_ISREG(info.st_mode) or info.st_uid != os.getuid() or info.st_nlink != 1:
            raise ValueError("Not a station-owned desk file")
    return target


@contextmanager
def _staging(root):
    with tempfile.NamedTemporaryFile(dir=root, prefix=".edition-", delete=False) as temp:
        try:
            yield temp
        finally:
            Path(temp.name).unlink(missing_ok=True)


def _flush(temp, raw):
    temp.write(raw)
    temp.flush()
    os.fsync(temp.fileno())


def _save(root: Path, name: str, raw: bytes) -> None:
    with _staging(root) as temp:
        _flush(temp, raw)
        os.replace(temp.name, _target(root, name))


def _recalls(db, start, end):
    # A clock adjustment can put a new withdrawal before the last pass.
    # Compare the actual cleared starts, independent of the withdrawal date.
    return [r[0] for r in db.execute(
        """SELECT start_seq FROM segments WHERE is_panel=1 AND text IS NULL
             AND started_at>=? AND started_at<? ORDER BY start_seq""", (start, end))]


def _assignment(db, row, at):
    # A late cover may have completed the shift between updates, even
    # across midnight. Apply the booking to that day's exact show.
    if row["format"] != "hosted" or row["end"] > at or not row.get("programme"):
        return row
    shift = db.execute(
        """SELECT host, programme_booking_id FROM shifts
             WHERE channel=:channel AND slot_start=:start AND slot_end=:end AND show_title=:title
               AND (roster_managed=0 OR host=:scheduled) AND status IN ('on_air','completed')""", row,
    ).fetchone()
    if not shift:
        return row
    host = shift["host"]
    booking = shift["programme_booking_id"] if host != row["scheduled"] else None
    key = brief_key(row["channel"], row["programme"], row["language"], host, booking)
    # A scheduled host can also have a confirmed booking. Playout keeps
    # that identity even when the working copy follows the roster.
    air_key = programme_identity(row["channel"], row["title"], row["start"], row["end"],
                                 host, shift["programme_booking_id"])
    return {**row, "host": host, "key": key, "air_key": air_key}


def _choices(db, start, end):
    """Read the editor's current order, including the time it replaced the previous one."""
    return [dict(r) for r in db.execute(
        """SELECT c.channel, c.slot_start, c.programme, c.track_id, c.chosen_at, c.chosen_by, c.reason,
                  t.artist, t.title, c.slot_end, t.source, t.isrc catalogue_isrc
             FROM show_songs c JOIN tracks t ON t.id=c.track_id
            WHERE c.slot_end>? AND c.slot_end<=? AND c.slot_start>=?
            ORDER BY c.channel, c.slot_start, c.position""", (start, end, start))]


def _programme_notes(db, edition, home, *, preview=False):
    orders = {}
    for song in _choices(db, edition.start, edition.end):
        key = song["channel"], song["slot_start"], song["programme"]
        orders.setdefault(key, []).append(song)
    programmes, versions = [], []
    for planned in edition.programmes:
        row = _assignment(db, planned, edition.at)
        version, note = (latest_brief(db, row["channel"], row["start"], row["key"],
                                      excerpts_at=home if edition.excerpts else None)
                         if row["key"] else (0, None))
        choices = orders.get((row["channel"], row["start"], row["key"]), [])
        if preview and row["key"] and version and not note:
            state, _ = brief_state(db, row["channel"], row["start"], row["key"])
            row = {**row, "brief_state": "replaced" if state == "missing" else state}
        versions.append((row["key"], version, choices))
        programmes.append({**row, "note": note or {}, "version": version if note else None, "choices": choices})
    return replace(edition, programmes=programmes), versions


def _load(path):
    return json.loads(read_private_file(path, max_bytes=path.lstat().st_size, secret=True))


def _context(path):
    data = _load(path)
    data["station"] = Desk(**data["station"])
    edition = Edition(**data)
    if edition.day != path.stem:
        raise ValueError("Wrong date for studio context")
    return edition


def _reference_rows(db, start, end, choices):
    """Only reopen a saved report for a possible change to a cross-service row."""
    if not any(song.get("catalogue_isrc") for song in choices):
        return []
    # Scan this day once. Read both sides afresh even if no start or edit
    # has occurred since the last report, as a provider can correct a code.
    starts = SongStarts(dict(r) for r in db.execute(
        """SELECT s.channel, s.kind, s.track_id, s.started_at, s.ends_at, t.source, t.isrc catalogue_isrc
             FROM segments s INDEXED BY idx_segments_day JOIN tracks t ON t.id=s.track_id
            WHERE s.started_at>=? AND s.started_at<? AND s.kind='track'
              AND s.status IN ('finished','playing','skipped')
            ORDER BY s.started_at, s.rowid""", (start, end)))
    rows = []
    for (channel, slot), group in groupby(choices, key=lambda c: (c["channel"], c["slot_start"])):
        songs = list(group)
        row = dict(channel=channel, start=slot, end=songs[0]["slot_end"], choices=songs)
        for song, code, _, matches in starts.comparisons(row, end):
            rows.extend((channel, slot, song["track_id"], song["source"], code,
                         item["track_id"], item["source"], item["started_at"]) for item in matches)
    return rows


def _panel_channels(db):
    # A channel removed from the live timetable can still have a dated edition.
    return [r[0] for r in db.execute("SELECT DISTINCT channel FROM panel_asks ORDER BY channel")]


def _reply_waits(db, start, end, channels):
    """Channel and clock only. No invite text, identities or draft contents."""
    # Look up this day's recordings by channel, status and creation time,
    # including cancelled takes. Then visit their invitations by segment.
    rows = db.execute(
        """SELECT a.channel, a.created_at, v.submitted_at, q.started_at, q.ends_at,
                  CASE WHEN a.state!='open' THEN a.updated_at END, reply.created_at,
                  v.submitted_at IS NULL AND (
                    a.reply_segment_id IS NOT NULL
                    OR EXISTS (SELECT 1 FROM radio_scripts s WHERE s.script_id=a.reply_review_id)
                    OR EXISTS (SELECT 1 FROM radio_script_versions x WHERE x.script_id=a.reply_review_id)
                  ) AS missing_first
             FROM segments q
             CROSS JOIN panel_asks a ON q.id=a.ask_segment_id AND q.channel=a.channel
                  AND q.speaker=a.host AND q.thread_id=a.thread_id AND q.kind='voice'
                  AND q.is_panel=0 AND q.created_at<=a.created_at
             LEFT JOIN radio_script_versions v ON v.script_id=a.reply_review_id AND v.revision=1
             LEFT JOIN segments reply ON reply.id=a.reply_segment_id
            WHERE q.channel IN (SELECT value FROM json_each(?1)) AND q.status IN (SELECT value FROM json_each(?2))
              AND q.created_at>=?3 AND q.created_at<?4
              AND a.reply_review_id IS NOT NULL AND a.created_at>=?3 AND a.created_at<?4
            ORDER BY a.created_at, a.rowid""",
        (json.dumps(channels), json.dumps(list(SegmentStatus)), start, end),
    )
    for channel, opened, draft, aired, stopped, closed, recorded, missing_first in rows:
        # A withdrawn answer can change the decision time after recording.
        # A cancellation can also end a question without any airtime.
        finish = min(t for t in (aired, stopped, closed, recorded, end) if t is not None)
        if finish <= opened or (draft is not None and (draft < opened or finish < draft < end)):
            continue
        # A script or take survived, but the first submission cannot be dated.
        # Keep the known preparation window, even if a later revision exists.
        if missing_first:
            first = None
        else:
            first = finish if draft is None else min(finish, draft)
        yield channel, opened, first, finish


def _signature(db, day, start, end, *, reply_waits=None, wires=None):
    # A clock correction can open and close a broadcast day entirely
    # between two refreshes. Start sequence and brief versions advance
    # independently of the wall clock.
    last = db.execute(
        "SELECT max(start_seq) FROM segments WHERE started_at>=? AND started_at<?", (start, end)
    ).fetchone()[0]
    briefs = db.execute(
        "SELECT count(*) FROM programme_briefs WHERE slot_start>=? AND slot_start<?", (start, end)
    ).fetchone()[0]
    shifts = [list(r) for r in db.execute(
        """SELECT channel, slot_start, host, status, programme_booking_id FROM shifts
             WHERE slot_start>=? AND slot_start<? ORDER BY slot_start, channel""", (start, end))]
    # A revision or a verdict need not start any voice or change a brief.
    submitted, reviewed = db.execute(
        """SELECT (SELECT count(*) FROM radio_script_versions WHERE submitted_at>=?1 AND submitted_at<?2),
                  (SELECT count(*) FROM radio_script_versions WHERE reviewed_at>=?1 AND reviewed_at<?2)""",
        (start, end),
    ).fetchone()
    recalls = _recalls(db, start, end)
    stamp = identity("radio-studio-closure-v1", day, start, end, recalls, last, briefs, shifts, submitted, reviewed)
    # Reordering or replacing the entire list need not change a brief.
    # Keep the previous receipt for dates without selections.
    if choices := _choices(db, start, end):
        # Keep the original selection receipt for days without references,
        # even when a candidate has a code but only its own ID was played.
        stamp = identity(stamp, [{k: v for k, v in song.items() if k not in ("slot_end", "source", "catalogue_isrc")}
                                 for song in choices])
        if links := _reference_rows(db, start, end, choices):
            stamp = identity(stamp, links)
    if reply_waits is None:
        reply_waits = tuple(_reply_waits(db, start, end, _panel_channels(db)))
    if reply_waits:
        stamp = identity(stamp, "reply-waits", reply_waits)
    if wires is None:
        wires = _aired_wires(db, start, end, end)
    if wires:
        stamp = identity(stamp, "aired-wires", wires)
    return [start, end, recalls, stamp]


def _closed(root):
    # This file is only an optimization. An unreadable receipt must not
    # block redactions or keep an unfinished day marked complete.
    try:
        entries = _load(root / "closed.json")
    except FileNotFoundError:
        return {}
    except (ValueError, OSError):
        LOG.warning("Rebuilding studio closure index")
        return {}
    if not isinstance(entries, dict):
        return {}
    return {day: value for day, value in entries.items()
            if isinstance(value, list) and len(value) == 4
            and type(value[0]) is int and type(value[1]) is int and -(2**63) <= value[0] < value[1] < 2**63
            and isinstance(value[2], list) and isinstance(value[3], str)}


def _save_context(root, edition):
    # The wall clock can move back into a day that was already finalized.
    # Invalidate its receipt before changing any part of that edition.
    closed = _closed(root)
    if edition.day in closed:
        del closed[edition.day]
        _save(root, "closed.json", json.dumps(closed).encode())
    # Preserve an observed programme after its hours end, even when the
    # recurring timetable is subsequently edited for the following day.
    path = root / (edition.day + ".json")
    if path.exists():
        try:
            prior = _context(path)
        except (ValueError, TypeError, KeyError):
            prior = None
        if prior and prior.start == edition.start and prior.end == edition.end:
            # Keep the observed hours if a recurring show is moved or
            # dropped. Active and future shows still use the new timetable.
            finished = [p for p in prior.programmes if p["start"] <= prior.at and p["end"] <= edition.at]
            programmes = []
            for row in edition.programmes:
                overlap = [old for old in finished if old["channel"] == row["channel"]
                           and row["start"] < old["end"] and old.get("from", old["start"]) < row["end"]]
                if not overlap:
                    programmes.append(row)
                elif row["end"] > edition.at:
                    # Keep the booking and brief key at their planned hour,
                    # but never charge time already credited to another show.
                    programmes.append({**row, "from": max(old["end"] for old in overlap)})
            edition = replace(edition, programmes=finished + programmes)
    # These are the station's schedule and reference data only. Every
    # publication resolves mutable briefs and on-air words from SQLite.
    _save(root, path.name, json.dumps(asdict(edition), ensure_ascii=False).encode())
    return edition


def publish(home: Path, database: Path, edition: Edition, *, program: str, current: bool, observed=None):
    """Write complete dated files before advancing the stable entry point."""
    if not enabled(home):
        return None
    root = directory(home / OUTPUT)
    if current:
        edition = _save_context(directory(root / ".editions"), edition)
    days = sorted((p.stem for p in root.iterdir() if re.fullmatch(r"\d{4}-\d{2}-\d{2}\.html", p.name)
                   and not p.is_symlink() and p.is_file() and p.stem < edition.day), reverse=True)
    # Recheck consent, edition changes and briefs after compression.
    cut = observed or edition.at
    for _ in range(2):
        with reader(database) as db:
            book, versions = _programme_notes(db, edition, home)
            book = replace(book, carry=tuple(_carry_in(db, edition)),
                           reply_waits=tuple(_reply_waits(db, edition.start, edition.end, _panel_channels(db))))
            wires = _aired_wires(db, edition.start, edition.end, cut)
            signature = _signature(db, edition.day, edition.start, edition.end, reply_waits=book.reply_waits, wires=wires)
            air, reviews = ledger(db, edition, observed=observed, wires=wires)
        page: Publication = render(book, air, reviews, days, program=program)
        with reader(database) as db:
            if (signature[2] == _recalls(db, edition.start, edition.end)
                    and wires == _aired_wires(db, edition.start, edition.end, cut)
                    and versions == _programme_notes(db, edition, home)[1]):
                break
    else:
        raise ValueError("Copy changed during publication")
    if not enabled(home):
        return None
    _save(root, edition.day + ".zip", page.archive)
    _save(root, edition.day + ".html", page.html)
    if current:
        _save(root, "index.html", page.html)
    if any(row["status"] == "playing" or row["complete_at"] > (observed or edition.at) for row in air):
        return None
    return signature


def _close_days(home: Path, database: Path, today: Edition, *, program: str):
    """Repair interrupted closures and late guest withdrawals, including after a restart."""
    context = directory(directory(home / OUTPUT) / ".editions")
    index = context / "closed.json"
    closed = _closed(context)
    with reader(database) as db:
        due = []
        channels = _panel_channels(db)
        for path in context.iterdir():
            if not re.fullmatch(r"\d{4}-\d{2}-\d{2}\.json", path.name) or path.stem >= today.day:
                continue
            prior = closed.get(path.stem)
            waits = tuple(_reply_waits(db, prior[0], prior[1], channels)) if prior else ()
            wires = _aired_wires(db, prior[0], prior[1], today.at) if prior else {}
            if not prior or prior != _signature(db, path.stem, prior[0], prior[1], reply_waits=waits, wires=wires):
                due.append(path)
    for path in sorted(due):
        try:
            previous = _context(path)
            completed = publish(home, database, replace(previous, at=previous.end),
                                program=program, current=False, observed=today.at)
            if completed is not None:
                closed[path.stem] = completed
                _save(context, index.name, json.dumps(closed).encode())
        except (OSError, ValueError, sqlite3.Error, TypeError, KeyError) as error:
            LOG.warning("Could not close %s (%s)", path.stem, type(error).__name__)


def _stage_preview(temp, home: Path, database: Path, plan: Edition, *, program: str):
    with reader(database) as db:
        book, versions = _programme_notes(db, plan, home, preview=True)
    _flush(temp, render_preview(book, program=program))
    return book, versions


def _preview_current(air, home, plan, revision, prepared):
    station = air.config.station
    if air.config.last_error or station.revision != revision:
        return False
    for row in plan.programmes:
        slot = occurrence(air, station, station.channel(row["channel"]), row["start"])
        if (slot.key if slot else None) != row["key"]:
            return False
    # Only the last check runs on the station loop. Use a separate,
    # non-waiting reader. A publisher can withdraw a link without an edit.
    with reader(air.store.db_path, timeout=0) as db:
        return prepared == _programme_notes(db, plan, home, preview=True)


def _unavailable_preview(home: Path) -> None:
    # An earlier copy may now be withdrawn. Keep the bookmark usable
    # without presenting an old recording date or the previous notes.
    try:
        if not enabled(home):
            return
        _save(directory(home / OUTPUT), "tomorrow.html", (
            '<!doctype html><html lang="ko"><meta charset="utf-8">'
            '<title>내일의 방송 준비실</title><p>편성을 다시 확인하고 있습니다.</p>'
            '<a href="index.html">오늘의 방송 준비실</a> · '
            '<a href="tomorrow.html">내일 편성 새로고침</a></html>'
        ).encode())
    except (OSError, ValueError, TypeError) as error:
        LOG.warning("Could not clear the previous preview (%s)", type(error).__name__)


async def _preview(air, home, today, *, program: str):
    """The next local day has no archives, close receipts or air logs."""
    for _ in range(2):
        now = float(air.clock())
        if not today.start <= now < today.end:
            break
        revision = air.config.station.revision
        plan = await capture(air, now, tomorrow=True)
        if plan.start != today.end:
            break
        root = directory(home / OUTPUT)
        with _staging(root) as temp:
            prepared = await asyncio.to_thread(_stage_preview, temp, home, air.store.db_path, plan, program=program)
            # A rebooking can keep the same host and retire their copy.
            # Never yield between checking the current occurrence and rename.
            if not _preview_current(air, home, plan, revision, prepared):
                continue
            if not today.start <= air.clock() < plan.start:
                break
            if enabled(home):
                os.replace(temp.name, _target(directory(root), "tomorrow.html"))
            return
    raise ValueError("Next day's plan changed during publication")


async def update(air, home: Path, *, program: str) -> Edition | None:
    if not await asyncio.to_thread(enabled, home):
        return None
    try:
        today = await capture(air, float(air.clock()))
    except (OSError, ValueError, sqlite3.Error, TypeError, KeyError):
        await asyncio.to_thread(_unavailable_preview, home)
        raise
    if not today.start <= air.clock() < today.end:
        await asyncio.to_thread(_unavailable_preview, home)
        return today
    try:
        await asyncio.to_thread(publish, home, air.store.db_path, today, current=True, program=program)
    finally:
        # A failed archive must not keep a withdrawn note on the preview.
        try:
            await _preview(air, home, today, program=program)
        except (OSError, ValueError, sqlite3.Error, TypeError, KeyError) as error:
            LOG.warning("Could not refresh tomorrow's studio (%s)", type(error).__name__)
            await asyncio.to_thread(_unavailable_preview, home)
        finally:
            await asyncio.to_thread(_close_days, home, air.store.db_path, today, program=program)
    return today


async def daily_loop(air, home: Path | None, *, program: str) -> None:
    """Only the published renderer runs for a snapshot. No Keeper is woken."""
    if not home:
        return
    try:
        refresh = (await asyncio.to_thread(timing)).refresh_seconds
    except (OSError, ValueError, OverflowError) as error:
        LOG.warning("Invalid daily edition package (%s)", type(error).__name__)
        return
    while True:
        delay = refresh
        try:
            latest = await update(air, home, program=program)
            if latest:
                delay = min(delay, max(1, latest.end - air.clock()))
        except Exception as error:
            # A bad config, transient read or full output disk must not stop the broadcast.
            LOG.warning("Daily studio update incomplete (%s)", type(error).__name__)
        await asyncio.sleep(delay)
