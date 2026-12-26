"""Check the station clips and the reading list again while on air, and swap in what changed."""
from __future__ import annotations

import asyncio
from datetime import datetime
import logging
from pathlib import Path
import sqlite3

from air import AirEngine
from editorial import refresh_calendar
from readings import INDEX_NAME as READINGS_INDEX, RefusalReason, load_readings
from station_breaks import load_breaks

LOG = logging.getLogger("radio.station_files")


def _break_revision(data_dir: Path | None):
    if not data_dir:
        return None
    try:
        info = (data_dir / "station-breaks.json").lstat()
        return info.st_ino, info.st_mtime_ns, info.st_ctime_ns, info.st_size
    except FileNotFoundError:
        return None


async def reload_station_breaks(air: AirEngine, data_dir: Path | None, previous):
    # Validate in the background. Mutate the live pointer only on the air loop.
    # A change of timed_minutes checks the same file again: its minutes must still fit.
    try:
        # Reading the station can reload dynamic channels from the store.
        minutes = air.config.station.timed_minutes
    except sqlite3.Error as exc:
        # The reel did not change. The next pass reads the minutes again.
        LOG.warning("Station settings unread (%s). Station library check waits.", type(exc).__name__)
        return previous
    try:
        revision = _break_revision(data_dir)
        seen = (revision, minutes)
        if seen == previous and not air.breaks_error and (revision is not None or not air.uses_station_breaks):
            return previous
        if revision is not None and air.store.get_meta("station_reel_required") != "yes":
            air.store.set_meta("station_reel_required", "yes")
        # Validate against the still-playing reel. Suspend it only on failure.
        try:
            measurements = air.store.station_measurements()
        except sqlite3.Error:
            LOG.warning("Duration cache unavailable. Measuring the library again.")
            measurements = {}
        replacement = await asyncio.to_thread(load_breaks, data_dir, air.store.audio_dir, timed_minutes=minutes,
                                              measurements=measurements)
        if replacement is None and air.uses_station_breaks:
            raise ValueError("Active station library was removed")
        if revision != _break_revision(data_dir):
            raise ValueError("Station library changed during validation")
        if replacement:
            if air.breaks:
                replacement.recent = air.breaks.recent
            else:
                for ch in air.config.station.channels:
                    for music in (False, True):
                        try:
                            replacement.recent[ch.id, music] = air.store.recent_station_starts(ch.id, music=music)
                        except sqlite3.Error:
                            LOG.warning("Starting %s without its rotation history", ch.id)
            notices = {c.filename for c in replacement.short if c.rotation.minute is None}
            prior = air.breaks.notice_order if air.breaks else {}
            store = air.store

            def restore_notices(channel: str) -> tuple[dict[str, None], bool]:
                try:
                    return store.notice_order(channel, list(notices)), True
                except sqlite3.Error:
                    LOG.warning("No stored notice order on %s", channel)
                    return dict.fromkeys(n for n in prior.get(channel, {}) if n in notices), False

            replacement.restore_notices = restore_notices
            lengths = {name: clip.duration for name, clip in replacement.by_filename.items()}
            if lengths != measurements:
                try:
                    air.store.save_station_measurements(lengths)
                except sqlite3.Error as exc:
                    LOG.warning("Playing validated station clips without duration cache (%s)", type(exc).__name__)
        air.breaks = replacement
        air.breaks_error = False
        return seen
    except (OSError, ValueError, OverflowError, TypeError, KeyError, RecursionError) as exc:
        if not air.breaks_error:
            LOG.error("Station calendar unavailable (%s). Using station IDs.", type(exc).__name__)
        air.breaks_error = True
        if air.breaks:
            air.breaks.suspended = True
        return previous


def _reading_revision(air: AirEngine, data_dir: Path | None):
    # The copyright year is part of the revision: a book can become eligible on 1 January.
    if not data_dir:
        return None
    try:
        info = (data_dir / READINGS_INDEX).lstat()
    except FileNotFoundError:
        return None
    year = datetime.fromtimestamp(float(air.clock()), air.config.station.tz()).year
    return info.st_ino, info.st_mtime_ns, info.st_ctime_ns, info.st_size, year


async def reload_readings(air: AirEngine, data_dir: Path | None, previous, *, retry: bool = True):
    """Swap in a validated reading list. Without one the reading programme airs station clips.

    An unchanged file is checked again after a failed load or a recording that
    could not be measured, and when the air engine finds a listed recording
    without its playback copy.
    """
    revision = None
    try:
        revision = _reading_revision(air, data_dir)
        if revision == previous and not air.readings_stale and not (retry and air.readings_error):
            return previous
        air.readings_stale = False
        if revision is None or data_dir is None:
            air.readings, air.readings_error = None, False
            return None
        try:
            measurements = air.store.reading_measurements()
        except sqlite3.Error as exc:
            # The file is not at fault. Without the cached lengths every recording
            # is measured again, as the station clips are.
            LOG.warning("Reading lengths unavailable (%s). Measuring every recording.", type(exc).__name__)
            measurements = {}
        replacement = await asyncio.to_thread(load_readings, data_dir, air.store.audio_dir,
                                              year=revision[-1], measurements=measurements, ffmpeg=air.voice.ffmpeg)
        changed = revision != _reading_revision(air, data_dir)
    except (OSError, ValueError, OverflowError, TypeError, KeyError, RecursionError) as exc:
        LOG.error("Reading list unavailable (%s). The reading programme airs station clips.", type(exc).__name__)
        air.readings, air.readings_error = None, True
        return revision
    if changed:
        return previous
    refused = replacement.refused if replacement else ()
    # A recording ffprobe could not measure is measured again on the next retry.
    air.readings_error = any(r.reason is RefusalReason.UNMEASURED for r in refused)
    for refusal in refused:
        LOG.warning("Reading list entry %s refused: %s", refusal.book_id or refusal.position, refusal.reason.value)
    if replacement:
        lengths = {r.filename: r.seconds for b in replacement.books for r in b.recordings()}
        if lengths != measurements:
            try:
                air.store.save_reading_measurements(lengths)
            except sqlite3.Error as exc:
                LOG.warning("Reading lengths not cached (%s)", type(exc).__name__)
    air.readings = replacement
    return revision


async def reading_loop(air: AirEngine, data_dir: Path | None, revision):
    # A probe failure delays another measurement, never an edit or withdrawal.
    retry_in = 30
    while True:
        await asyncio.sleep(3)
        retry_in -= 3
        # Restoring a missing playback copy also remeasures any unfinished book.
        retry = retry_in <= 0 or air.readings_stale
        try:
            updated = await reload_readings(air, data_dir, revision, retry=retry)
        except sqlite3.Error as exc:
            # The list in use did not change. The next pass checks the file again.
            LOG.warning("Station settings unread (%s). Reading list check waits.", type(exc).__name__)
            continue
        if updated != revision or retry or not air.readings_error:
            retry_in = 30
        revision = updated


async def station_break_loop(air, data_dir, revision):
    while True:
        try:
            air.briefs.request_day_plans()
        except Exception as exc:
            LOG.warning("Next day's production assignment unavailable (%s)", type(exc).__name__)
        try:
            air.briefs.request_music()
        except Exception as exc:
            LOG.warning("Music research assignment unavailable (%s)", type(exc).__name__)
        try:
            await refresh_calendar(air)
        except Exception as exc:
            LOG.warning("Station preview unavailable (%s)", type(exc).__name__)
        await asyncio.sleep(30 if air.breaks_error else 3)
        await air.music.refresh()
        try:
            revision = await reload_station_breaks(air, data_dir, revision)
        except sqlite3.Error as exc:
            # The reel in use did not change. The next pass checks the library again.
            LOG.warning("Station store unread (%s). Station library check waits.", type(exc).__name__)
