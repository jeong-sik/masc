"""Owner-only station editions. Never use listener HTTP routes or the playout writer for reporting."""

from __future__ import annotations

import asyncio
from contextlib import closing, contextmanager
from dataclasses import dataclass, replace
from datetime import datetime
import json
import logging
import os
from pathlib import Path
import re
import sqlite3
import stat
import tempfile

from daily_page import Publication, render
from models import StationConfig, directory, programme_window, read_private_file
from news_wire import FEEDS, active_sources
from programme_briefs import occurrence
from store import latest_by_feed

LOG = logging.getLogger("radio.daily")
OUTPUT = "daily-studio"
CONFIG = OUTPUT + ".json"
REFRESH = 120


@dataclass(frozen=True)
class Edition:
    station: StationConfig
    start: int
    end: int
    at: float
    programmes: list[dict]
    headlines: list[dict]
    materials: list[dict]

    @property
    def day(self):
        return datetime.fromtimestamp(self.start, self.station.tz()).date().isoformat()


def enabled(home: Path) -> bool:
    try:
        doc = json.loads(read_private_file(home / CONFIG, max_bytes=1024))
    except FileNotFoundError:
        return False
    return (isinstance(doc, dict) and set(doc) == {"version", "enabled"} and type(doc["version"]) is int
            and doc["version"] == 1 and doc["enabled"] is True)


@contextmanager
def reader(database: Path):
    with closing(sqlite3.connect(database.absolute().as_uri() + "?mode=ro", uri=True, timeout=1)) as db:
        db.row_factory = sqlite3.Row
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


async def capture(air, now: float) -> Edition:
    """Take the same occurrence, assignment and source views available to the newsroom."""
    station = air.config.station
    tz = station.tz()
    start, end = station.broadcast_day(now)
    midnight = datetime.fromtimestamp(start, tz)
    programmes, materials = [], []
    headlines = await asyncio.to_thread(front_page, station, air.config.data_dir, air.store.db_path, now)
    for ch in station.channels:
        if not ch.enabled:
            continue
        for show in sorted(ch.shows, key=lambda s: s.start_hour):
            left, right = programme_window(midnight, show.start_hour, show.end_hour)
            if left >= right:
                continue
            slot = occurrence(air, station, ch, left)
            version, note = air.briefs._latest(slot) if slot else (0, None)
            programmes.append({
                "channel": ch.id, "title": show.title, "start": left, "end": right,
                "host": slot.host if slot else None, "panel": show.panelists, "format": show.format.value,
                "concept": show.concept, "topic": show.topic, "audience": show.audience, "aim": show.aim,
                "direction": show.direction, "sound": show.sound, "lens": show.lens,
                "version": version if note else None, "note": note or {},
            })
            await asyncio.sleep(0)
    if air.breaks and not air.breaks.suspended and not air.breaks_error:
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
    return Edition(station, start, end, now, programmes, headlines, materials)


# Only airtime credits describe what played. Do not recover a missing credit
# from mutable search metadata or export private paths, requests or receipts.
_AIR = """
    SELECT s.channel, s.kind, s.status, s.speaker_name, s.title, s.started_at, s.ends_at, s.station_fill,
           CASE WHEN s.status='finished' AND s.ends_at<=:cut AND s.kind='voice'
                     AND s.duration>0 AND s.ends_at>=s.started_at+s.duration THEN s.text END words,
           c.artist, c.title song, t.source, t.url, s.track_id, p.category,
           CASE WHEN v.status='finished' AND v.ends_at<=s.started_at AND v.channel=s.channel
                     AND v.duration>0 AND v.ends_at>=v.started_at+v.duration
                     AND v.kind='voice' THEN v.text END intro,
           CASE WHEN v.status='finished' AND v.ends_at<=s.started_at AND v.channel=s.channel
                     AND v.duration>0 AND v.ends_at>=v.started_at+v.duration
                     AND v.kind='voice' THEN v.started_at END intro_at,
           a.turn_index, q.started_at question_at, q.ends_at question_end, q.speaker_name presenter,
           CASE WHEN q.status='finished' AND q.channel=s.channel AND q.ends_at<=s.started_at
                     AND q.duration>0 AND q.ends_at>=q.started_at+q.duration
                     AND q.kind='voice' THEN q.text END question,
           json_extract(r.copy_json, '$.panel_report') report,
           CASE WHEN s.is_panel=0 AND json_extract(r.copy_json, '$.request_id') IS NULL
                THEN json_extract(r.copy_json, '$.self_review.observation') END observation,
           CASE WHEN s.is_panel=0 AND json_extract(r.copy_json, '$.request_id') IS NULL
                THEN json_extract(r.copy_json, '$.self_review.change') END adjustment
      FROM segments s
      LEFT JOIN track_air_credits c ON c.segment_id=s.id
      LEFT JOIN tracks t ON t.id=s.track_id
      LEFT JOIN track_intros i ON i.track_segment_id=s.id
      LEFT JOIN segments v ON v.id=i.intro_segment_id
      LEFT JOIN station_plays p ON p.segment_id=s.id
      LEFT JOIN panel_asks a ON a.reply_segment_id=s.id AND a.channel=s.channel
      LEFT JOIN segments q ON q.id=a.ask_segment_id
      LEFT JOIN radio_scripts d ON d.voice_segment_id=s.id AND d.channel=s.channel
      LEFT JOIN radio_script_versions r ON r.script_id=d.script_id AND r.revision=d.revision AND r.decision='approve'
     WHERE s.started_at>=:day AND s.started_at<:end AND s.started_at<=:cut
       AND s.status IN ('finished','playing','skipped')
     ORDER BY s.started_at DESC, s.rowid DESC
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


def ledger(database: Path, edition: Edition) -> tuple[list[dict], list[dict]]:
    bounds = {"day": edition.start, "end": edition.end, "cut": min(edition.at, edition.end)}
    with reader(database) as db:
        air = [dict(row) for row in db.execute(_AIR, bounds)]
        reviews = [dict(row) for row in db.execute(_REVIEWS, bounds)]
    for item in reviews:
        if item["reviewed_at"] is not None and item["reviewed_at"] >= edition.end:
            item["awaiting"] = True
        if item["reviewed_at"] is None or item["reviewed_at"] > edition.at or item["reviewed_at"] >= edition.end:
            for key in ("reviewed_at", "reviewer", "decision", "feedback"):
                item[key] = None
    return air, reviews


def _save(root: Path, name: str, raw: bytes) -> None:
    target = root / name
    if target.is_symlink():
        raise ValueError("A desk file cannot be a symlink")
    if target.exists():
        info = target.lstat()
        if not stat.S_ISREG(info.st_mode) or info.st_uid != os.getuid() or info.st_nlink != 1:
            raise ValueError("Not a station-owned desk file")
    with tempfile.NamedTemporaryFile(dir=root, prefix=".edition-", delete=False) as temp:
        staged = Path(temp.name)
        try:
            temp.write(raw)
            temp.flush()
            os.fsync(temp.fileno())
            os.replace(staged, target)
        finally:
            staged.unlink(missing_ok=True)


def publish(home: Path, database: Path, edition: Edition, *, current: bool) -> bool:
    """Write complete dated files before advancing the stable entry point."""
    if not enabled(home):
        return False
    root = directory(home / OUTPUT)
    days = sorted((p.stem for p in root.iterdir() if re.fullmatch(r"\d{4}-\d{2}-\d{2}\.html", p.name)
                   and not p.is_symlink() and p.is_file() and p.stem != edition.day), reverse=True)
    air, reviews = ledger(database, edition)
    page: Publication = render(edition, air, reviews, days)
    if not enabled(home):
        return False
    _save(root, edition.day + ".zip", page.archive)
    _save(root, edition.day + ".html", page.html)
    if current:
        _save(root, "index.html", page.html)
    return True


async def update(air, home: Path, previous: Edition | None) -> Edition | None:
    """On rollover close the last observed schedule, even across a roster edit."""
    if not await asyncio.to_thread(enabled, home):
        return None
    now = float(air.clock())
    if previous and now >= previous.end:
        try:
            await asyncio.to_thread(publish, home, air.store.db_path, replace(previous, at=previous.end), current=False)
        except (OSError, ValueError, sqlite3.Error) as error:
            # A damaged historical file must never suppress today's desk.
            LOG.warning("Could not close previous edition (%s)", type(error).__name__)
    today = await capture(air, now)
    if air.clock() >= today.end:
        return today
    await asyncio.to_thread(publish, home, air.store.db_path, today, current=True)
    return today


async def daily_loop(air, home: Path | None) -> None:
    """This optional projection never starts another worker or wakes a Keeper."""
    if not home:
        return
    latest = None
    while True:
        delay = REFRESH
        try:
            latest = await update(air, home, latest)
            if latest:
                delay = min(delay, max(1, latest.end - air.clock()))
        except Exception as error:
            # A bad config, transient read or full output disk must not stop the broadcast.
            LOG.warning("Daily studio update incomplete (%s)", type(error).__name__)
        await asyncio.sleep(delay)
