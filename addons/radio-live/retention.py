"""Retire verified broadcast recordings only. Speech text, songs and votes remain."""

import asyncio
from contextlib import closing
import hashlib
import logging
import os
from pathlib import Path
import sqlite3
import stat
import time

from exchange import directory, sync_folder, token
from radio_plan import DAY, slot

KEEP = 7 * DAY
LOG = logging.getLogger("retention")
# Only files explicitly identified by the station's private journal qualify.
# An interval row owns its spoken announcement, never the instrumental master.
SOURCES = {
    "breaks": ("until", "status IN ('finished','cut')"),
    "appearances": ("ended", "status IN ('finished','cut')"),
    "intervals": ("max(announced + size/8000., coalesce(ended,0))", "1"),
    "earlier_audio": ("ended", "1"),
}
LEGACY_TYPES = (".pcm", ".mp3", ".wav")


def verified(path, digest, size):
    if type(size) is not int or size <= 0:
        raise ValueError("Missing recording size")
    fd = os.open(path, os.O_RDONLY | os.O_NOFOLLOW | os.O_NONBLOCK)
    with os.fdopen(fd, "rb") as raw:
        info = os.fstat(fd)
        if (not stat.S_ISREG(info.st_mode) or info.st_nlink != 1 or info.st_uid != os.geteuid()
                or info.st_size != size or info.st_mode & 0o077
                or hashlib.file_digest(raw, "sha256").hexdigest() != token(digest)):
            raise ValueError("Not an intact, privately owned station recording")
        present = path.lstat()
        if (not os.path.samestat(info, present) or present.st_ctime_ns != info.st_ctime_ns
                or present.st_mtime_ns != info.st_mtime_ns):
            raise ValueError("Recording changed while being verified")


def previous(db):
    db.execute("""CREATE TABLE IF NOT EXISTS earlier_audio(
       ticket TEXT PRIMARY KEY, suffix TEXT NOT NULL, recording TEXT NOT NULL, size INTEGER NOT NULL,
       ended REAL NOT NULL, retired INTEGER)""")


def collect(root, mode, now):
    """Retry safely after a crash between unlink and the journal update."""
    slot(now)
    if mode not in ("rehearsal", "live"):
        raise ValueError("Unknown broadcast archive")
    folder = Path(root).absolute() / mode
    result = {"retired": 0, "missing": 0, "blocked": 0}
    database = folder / "programmes.db"
    if not database.exists():
        return result
    directory(root)
    directory(folder)
    if database.is_symlink() or not database.is_file():
        raise ValueError("Unexpected archive")
    with closing(sqlite3.connect(database.as_uri() + "?mode=rw", uri=True, timeout=1)) as db:
        tables = {row[0] for row in db.execute("SELECT name FROM sqlite_master WHERE type='table'")}
        for table, (end, eligible) in SOURCES.items():
            if table not in tables:
                continue
            legacy = table == "earlier_audio"
            suffix = "suffix" if legacy else "'.mp3'"
            query = f"""SELECT ticket,recording,size,{suffix} FROM {table}
                 WHERE retired IS NULL AND recording IS NOT NULL AND {eligible}
                 AND {end} > 0 AND {end} <= ? ORDER BY {end}"""
            rows = db.execute(query, (now - KEEP,)).fetchall()
            if not rows:
                continue
            audio = directory(folder / ("earlier-audio" if legacy else "speech"))
            for key, digest, size, ending in rows:
                try:
                    if ending not in LEGACY_TYPES:
                        raise ValueError("Unknown recording type")
                    path = audio / (token(key) + ending)
                    try:
                        verified(path, digest, size)
                    except FileNotFoundError:
                        action = "missing"
                    else:
                        path.unlink()
                        sync_folder(audio)
                        action = "retired"
                    with db:
                        db.execute(f"UPDATE {table} SET retired=? WHERE ticket=? AND retired IS NULL",
                                   (int(now), key))
                    result[action] += 1
                except (OSError, ValueError):
                    result["blocked"] += 1
    return result


def sweep(root):
    for mode in ("live", "rehearsal"):
        try:
            result = collect(root, mode, time.time())
            if any(result.values()):
                LOG.info("%s speech retention %s", mode, result)
        except (ValueError, OSError, sqlite3.Error) as error:
            LOG.warning("%s audio cleanup deferred (%s)", mode, type(error).__name__)


async def maintain(root):
    """Existing station process owns maintenance even with no connected listeners."""
    while True:
        await asyncio.to_thread(sweep, root)
        await asyncio.sleep(600)
