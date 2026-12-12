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

from exchange import sync_folder, token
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


def private_folder(path):
    info = path.lstat()
    if not stat.S_ISDIR(info.st_mode) or info.st_uid != os.geteuid() or info.st_mode & 0o077:
        raise ValueError("Unexpected recording directory")


def unchanged(path, info, *, renamed=False):
    present = path.lstat()
    # Moving within this directory changes ctime, but not the recorded bytes or identity.
    if (not os.path.samestat(info, present) or present.st_mtime_ns != info.st_mtime_ns
            or (not renamed and present.st_ctime_ns != info.st_ctime_ns)
            or present.st_mode != info.st_mode or present.st_uid != info.st_uid
            or present.st_size != info.st_size or present.st_nlink != info.st_nlink):
        raise ValueError("Recording changed while being verified")
    return present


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
        unchanged(path, info)


def previous(db):
    db.execute("""CREATE TABLE IF NOT EXISTS earlier_audio(
       ticket TEXT PRIMARY KEY, suffix TEXT NOT NULL, recording TEXT NOT NULL, size INTEGER NOT NULL,
       ended REAL NOT NULL, retired INTEGER)""")


def stage_recording(path, staged, candidate, original):
    unchanged(candidate, original)
    if candidate == path:
        if os.path.lexists(staged):
            raise ValueError("Conflicting pending recording")
        path.rename(staged)
    try:
        moved = unchanged(staged, original, renamed=candidate == path)
        sync_folder(path.parent)
        if os.path.lexists(path):
            raise ValueError("A replacement recording is present")
        return unchanged(staged, moved)
    except (ValueError, OSError):
        # A hard link restores the original name only if nobody has reused it.
        if candidate == path and os.path.lexists(staged) and not os.path.lexists(path):
            os.link(staged, path, follow_symlinks=False)
            staged.unlink()
            sync_folder(path.parent)
        raise


def retire(db, table, query, row, audio, now):
    key, digest, size, suffix = row
    if suffix not in LEGACY_TYPES:
        raise ValueError("Unknown recording type")
    path = audio / (token(key) + suffix)
    staged = path.with_name("." + path.name + ".retiring")

    def eligible():
        current = db.execute(query + " AND ticket=?", (now - KEEP, key)).fetchone()
        return current == row

    def pending():
        saved = db.execute("""SELECT ticket,recording,size,suffix FROM retiring_audio
                              WHERE source=? AND ticket=?""", (table, key)).fetchone()
        if saved is not None and saved != row:
            raise ValueError("The pending recording no longer matches the archive")
        return saved is not None

    candidate = staged if os.path.lexists(staged) else path
    moved = None
    if os.path.lexists(candidate):
        # Hash before acquiring the writer lock, also on a resumed removal.
        info = candidate.lstat()
        if not stat.S_ISREG(info.st_mode):
            raise ValueError("Expected a recording file")
        verified(candidate, digest, size)
        with db:
            db.execute("BEGIN IMMEDIATE")
            if not eligible():
                return False
            private_folder(audio)
            prepared = pending()
            if prepared and candidate == path:
                raise ValueError("A replacement recording is present")
            moved = stage_recording(path, staged, candidate, info)
            if not prepared:
                db.execute("INSERT INTO retiring_audio VALUES(?,?,?,?,?)", (table, *row))

    # Commit the identity of the verified, staged recording before unlink.
    # A retry may find neither name only when this intent survived the crash.
    with db:
        db.execute("BEGIN IMMEDIATE")
        if not eligible():
            return False
        private_folder(audio)
        if not pending():
            raise FileNotFoundError(path)
        if os.path.lexists(path):
            raise ValueError("A replacement recording is present")
        if moved is not None:
            unchanged(staged, moved)
            staged.unlink()
        elif os.path.lexists(staged):
            raise ValueError("Recheck the staged recording before deleting it")
        sync_folder(audio)
        db.execute(f"UPDATE {table} SET retired=? WHERE ticket=? AND retired IS NULL", (int(now), key))
        db.execute("DELETE FROM retiring_audio WHERE source=? AND ticket=?", (table, key))
    return True


def collect(root, mode, now):
    """Only a verified removal retires a row. Missing files remain retryable."""
    slot(now)
    if mode not in ("rehearsal", "live"):
        raise ValueError("Unknown broadcast archive")
    folder = Path(root).absolute() / mode
    result = {"retired": 0, "missing": 0, "blocked": 0}
    database = folder / "programmes.db"
    if not database.exists():
        return result
    private_folder(folder.parent)
    private_folder(folder)
    if database.is_symlink() or not database.is_file():
        raise ValueError("Unexpected archive")
    with closing(sqlite3.connect(database.as_uri() + "?mode=rw", uri=True, timeout=1)) as db:
        tables = {row[0] for row in db.execute("SELECT name FROM sqlite_master WHERE type='table'")}
        db.execute("""CREATE TABLE IF NOT EXISTS retiring_audio(
            source TEXT NOT NULL, ticket TEXT NOT NULL, recording TEXT NOT NULL,
            size INTEGER NOT NULL, suffix TEXT NOT NULL, PRIMARY KEY(source,ticket))""")
        for table, (end, eligible) in SOURCES.items():
            if table not in tables:
                continue
            legacy = table == "earlier_audio"
            suffix = "suffix" if legacy else "'.mp3'"
            query = f"""SELECT ticket,recording,size,{suffix} FROM {table}
                 WHERE retired IS NULL AND recording IS NOT NULL AND {eligible}
                 AND {end} > 0 AND {end} <= ?"""
            rows = db.execute(query + f" ORDER BY {end}", (now - KEEP,)).fetchall()
            if not rows:
                continue
            audio = folder / ("earlier-audio" if legacy else "speech")
            try:
                private_folder(audio)
            except FileNotFoundError:
                result["missing"] += len(rows)
                continue
            for row in rows:
                try:
                    if retire(db, table, query, row, audio, now):
                        result["retired"] += 1
                except FileNotFoundError:
                    result["missing"] += 1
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
