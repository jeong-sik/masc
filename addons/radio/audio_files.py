"""File checks shared by the broadcast clock and the active-only web routes."""

from __future__ import annotations

import os
from pathlib import Path
import re
import stat
from typing import TYPE_CHECKING

if TYPE_CHECKING:
    from listening import LocalMaster

VOICE_FILE_RE = re.compile(r"[A-Za-z0-9_-]{8,80}\.mp3")
LOCAL_TRACK_ID_RE = re.compile(r"local:[A-Za-z0-9_-]{8,80}")
MAX_VOICE_BYTES = 16 * 1024 * 1024
MAX_LOCAL_TRACK_BYTES = 128 * 1024 * 1024
LOCAL_TRACK_MIME = {
    ".mp3": "audio/mpeg",
    ".m4a": "audio/mp4",
    ".flac": "audio/flac",
    ".wav": "audio/wav",
    ".ogg": "audio/ogg",
    ".opus": "audio/opus",
    ".aac": "audio/aac",
}


AudioStamp = tuple[int, int, int, int]


def _stamp(info: os.stat_result) -> AudioStamp:
    return info.st_ino, info.st_mtime_ns, info.st_ctime_ns, info.st_size


def stat_voice_safe(audio_dir: Path, name: str) -> AudioStamp | None:
    if not VOICE_FILE_RE.fullmatch(name):
        return None
    try:
        dir_fd = os.open(audio_dir, os.O_RDONLY | os.O_DIRECTORY | os.O_NOFOLLOW)
    except OSError:
        return None
    try:
        info = os.lstat(name, dir_fd=dir_fd)
    except OSError:
        return None
    finally:
        os.close(dir_fd)
    if (not stat.S_ISREG(info.st_mode)
            or info.st_uid != os.geteuid()
            or info.st_nlink != 1
            or not (0 < info.st_size <= MAX_VOICE_BYTES)):
        return None
    return _stamp(info)


def read_voice_safe(
    audio_dir: Path, name: str, *, max_bytes: int = MAX_VOICE_BYTES,
) -> tuple[AudioStamp, bytes] | None:
    if not VOICE_FILE_RE.fullmatch(name):
        return None
    try:
        dir_fd = os.open(audio_dir, os.O_RDONLY | os.O_DIRECTORY | os.O_NOFOLLOW)
    except OSError:
        return None
    try:
        fd = os.open(name, os.O_RDONLY | os.O_NOFOLLOW | os.O_NONBLOCK, dir_fd=dir_fd)
    except OSError:
        return None
    finally:
        os.close(dir_fd)
    with os.fdopen(fd, "rb") as stream:
        info = os.fstat(fd)
        if (not stat.S_ISREG(info.st_mode)
                or info.st_uid != os.geteuid()
                or info.st_nlink != 1
                or not (0 < info.st_size <= max_bytes)):
            return None
        data = stream.read(max_bytes + 1)
    if len(data) != info.st_size or len(data) > max_bytes:
        return None
    return _stamp(info), data


def read_local_track_slice_safe(
    music_dir: Path,
    local_path: str,
    start: int | None = None,
    end: int | None = None,
    *,
    expected_total: int | None = None,
    master: LocalMaster | None = None,
) -> tuple[int, str, bytes | None] | None:
    """Safely stat and optionally read a bounded slice from an audio file confined inside music_dir."""
    target = Path(local_path)
    ext = target.suffix.lower()
    mime = LOCAL_TRACK_MIME.get(ext)
    if not mime or not target.is_absolute() or target.is_symlink():
        return None
    try:
        root = music_dir.resolve(strict=True)
        resolved = target.resolve(strict=True)
        if not resolved.is_relative_to(root):
            return None
        rel = resolved.relative_to(root)
        if not rel.parts:
            return None
        cur_fd = os.open(root, os.O_RDONLY | os.O_DIRECTORY | os.O_NOFOLLOW)
    except (OSError, RuntimeError, ValueError):
        return None
    try:
        for part in rel.parts[:-1]:
            nxt_fd = os.open(part, os.O_RDONLY | os.O_DIRECTORY | os.O_NOFOLLOW, dir_fd=cur_fd)
            os.close(cur_fd)
            cur_fd = nxt_fd
        fd = os.open(rel.parts[-1], os.O_RDONLY | os.O_NOFOLLOW | os.O_NONBLOCK, dir_fd=cur_fd)
    except OSError:
        return None
    finally:
        os.close(cur_fd)
    try:
        info = os.fstat(fd)
        if not stat.S_ISREG(info.st_mode) or not (0 < info.st_size <= MAX_LOCAL_TRACK_BYTES):
            return None
        total = int(info.st_size)
        if expected_total is not None and total != expected_total:
            return None
        with os.fdopen(fd, "rb", closefd=False) as stream:
            if master and not master.matches(stream):
                return None
            if start is None or end is None:
                return total, mime, None
            if start < 0 or end < start or end >= total:
                return None
            expected_len = end - start + 1
            data = os.pread(fd, expected_len, start)
            if len(data) != expected_len or (master and not master.matches(stream)):
                return None
        return total, mime, data
    except OSError:
        return None
    finally:
        os.close(fd)
