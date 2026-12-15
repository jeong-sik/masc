"""Station-approved recordings for the public receiver. No provider audio is copied."""

from __future__ import annotations

import asyncio
from contextlib import contextmanager
from dataclasses import dataclass, field, replace
from datetime import tzinfo
from functools import lru_cache
import hashlib
import json
import math
import os
from pathlib import Path
import stat

from models import AIR_TICK_SECONDS, MAX_CONFIG_BYTES, identity, plain, read_private_file, token
from song_rotation import used_in_rotation
from station_breaks import Rotation

# The station interval format is a 128 kbit/s CBR MP3, without tags or a Xing header.
_BYTES_PER_SECOND = 16_000
_MAX_BYTES = 128 * 1024 * 1024


def interval_seconds(size: int) -> float:
    """Use the same headerless CBR clock for staging, validation and playback."""
    return size / _BYTES_PER_SECOND


def _stamp(stream) -> tuple:
    info = os.fstat(stream.fileno())
    if (not stat.S_ISREG(info.st_mode) or info.st_mode & 0o077 or info.st_uid != os.geteuid()
            or info.st_nlink != 1 or not 0 < info.st_size <= _MAX_BYTES):
        raise ValueError("Expected an owner-only interval master")
    return info.st_size, info.st_dev, info.st_ino, info.st_ctime_ns, info.st_mtime_ns


def master_path(folder: Path, digest: str, announced: bool) -> Path:
    # Content-addressed listener assets must stay out of the station's
    # background-music pool and recursive local song scans.
    name = token(digest)
    return folder / "announced" / name if announced else folder / (name + ".mp3")


@contextmanager
def _master(path: Path):
    parent = os.open(path.parent, os.O_RDONLY | os.O_DIRECTORY | os.O_NOFOLLOW)
    try:
        info = os.fstat(parent)
        if info.st_uid != os.geteuid() or info.st_mode & 0o077:
            raise ValueError("Expected an owner-only interval directory")
        fd = os.open(path.name, os.O_RDONLY | os.O_NOFOLLOW | os.O_NONBLOCK, dir_fd=parent)
    finally:
        os.close(parent)
    with os.fdopen(fd, "rb") as stream:
        yield stream


# An approved catalog can hold more than 128 entries. Its byte limit bounds
# the number of distinct SHA-256 strings that can participate in one pass.
@lru_cache(maxsize=MAX_CONFIG_BYTES // len(hashlib.sha256().hexdigest()))
def _verified(path: Path, digest: str, stamp: tuple) -> bool:
    with _master(path) as stream:
        return (_stamp(stream) == stamp and hashlib.file_digest(stream, "sha256").hexdigest() == digest
                and _stamp(stream) == stamp)


@dataclass(frozen=True)
class ListenerFallback:
    """A single verified choice for a scheduled song. Never choose by title."""
    excluded: frozenset[str] = frozenset()
    issued: tuple[str, str] | None = None
    after_excerpt: frozenset[str] = frozenset()
    promos_only: bool = False

    @classmethod
    def for_song(cls, store, station, reel, channel: str, now: float, reserved: set[str]) -> ListenerFallback:
        def held(excerpt_since=None):
            return used_in_rotation(store, station, reel, channel, now, reserved=reserved,
                                    include_today=True, excerpt_since=excerpt_since).originals

        normal = held()
        hours = station.fallback_excerpt_cooldown_hours
        if hours is None or hours >= station.song_cooldown_hours:
            return cls(normal)
        # Only an older station excerpt can move to the second choice.
        # Signals, bookings, full recordings and today's plays still count.
        shorter = replace(station, song_cooldown_hours=hours)
        cutoff, _ = shorter.song_history_window(now, include_today=True)
        if cutoff <= station.song_history_window(now, include_today=True)[0]:
            return cls(normal)
        required = held(cutoff)
        return cls(required, after_excerpt=normal - required)

    def accepts(self, original: str, digest: str) -> bool:
        if self.promos_only:
            return False
        if self.issued is not None:
            return self.issued == (original, digest)
        return original not in self.excluded


@dataclass(frozen=True)
class MusicSlot:
    channel: str
    id: str
    start: float
    end: float
    tz: tzinfo
    rotation: int | None = None
    fallback: ListenerFallback | None = None
    # A clock tick alone must not invalidate a pending catalog scan.
    as_of: float | None = field(default=None, compare=False)

    def fits_credit(self, after: float | None) -> bool:
        if not self.fallback or self.fallback.issued or self.as_of is None:
            return True
        return after is not None and self.as_of + after < self.end


@dataclass(frozen=True)
class Interval:
    folder: Path
    digest: str
    title: str
    stamp: tuple
    approval: bytes
    music_after: float | None = None
    manual_only: bool = False
    original: str | None = None
    resource: str | None = None

    @property
    def size(self) -> int:
        return self.stamp[0]

    def public(self) -> dict:
        item = {"title": self.title, "seconds": interval_seconds(self.size),
                "audio_url": f"/interval/{self.resource or self.digest}.mp3"}
        if self.music_after is not None:
            item.update(music_after=self.music_after, manual_only=self.manual_only)
        return item

    def read_slice(self, start: int, end: int) -> bytes | None:
        try:
            with _master(master_path(self.folder, self.digest, self.music_after is not None)) as stream:
                if _stamp(stream) != self.stamp:
                    return None
                stream.seek(start)
                data = stream.read(end - start + 1)
                current = read_private_file(self.folder / "catalog.json", secret=True)
                if hashlib.sha256(current).digest() != self.approval:
                    return None
                return data if _stamp(stream) == self.stamp else None
        except (ValueError, OSError):
            return None


_MASTER_FIELDS = {"key", "title", "genre", "seconds", "digest"}
_CALENDAR = {"months", "channels", "starts_at", "ends_at"}


def station_interval(data_dir: Path | None, slot: MusicSlot) -> Interval | None:
    """Resolve a stable selection off the event loop, rechecking approval and file identity."""
    if not data_dir:
        return None
    folder = data_dir / "intervals"
    try:
        catalog = read_private_file(folder / "catalog.json", secret=True)
        rows = json.loads(catalog)
    except (OSError, ValueError, RecursionError):
        return None
    if not isinstance(rows, list) or not rows:
        return None
    # The owner chooses the entire pool. A title or a filename alone confers no approval.
    eligible = []
    for row in rows:
        try:
            if not isinstance(row, dict) or not _MASTER_FIELDS.issubset(row):
                continue
            digest = token(row["digest"])
            title = plain(row["title"], 180)
            seconds = row["seconds"]
            if type(seconds) not in (int, float) or not 0 < seconds <= interval_seconds(_MAX_BYTES):
                continue
            after, manual = None, False
            if set(row) != _MASTER_FIELDS:
                if set(row) - _MASTER_FIELDS - _CALENDAR - {"music_after", "manual_only"}:
                    continue
                after, manual = row.get("music_after"), row.get("manual_only")
                if (type(after) not in (int, float) or type(manual) is not bool
                        or not 0 < after < min(seconds, slot.end - slot.start)):
                    continue
                rule = Rotation.parse({"kind": "original", **{k: row[k] for k in row.keys() & _CALENDAR}})
                if not rule.eligible(slot.channel, slot.start, slot.tz, slot.end - slot.start):
                    continue
            original = None
            if slot.fallback:
                if after is None or manual or not slot.fits_credit(after):
                    continue
                original = token(row["key"])
                if not slot.fallback.accepts(original, digest):
                    continue
            eligible.append((digest, title, seconds, after, manual, original))
        except (ValueError, OverflowError):
            continue
    if not eligible:
        return None
    # Preserve the per-cue draw for standalone stage music and a track already
    # on air at upgrade. In this case we can stop at the first playable entry.
    if slot.rotation is None:
        first = int(identity("radio-interval", slot.id), 16) % len(eligible)
        eligible = eligible[first:] + eligible[:first]
        if slot.fallback:
            eligible.sort(key=lambda row: row[-1] in slot.fallback.after_excerpt)
    # A failed master must not give its neighbour an extra turn.
    playable = {}
    approval = hashlib.sha256(catalog).digest()
    for digest, title, seconds, after, manual, original in eligible:
        if digest in playable:
            continue
        try:
            path = master_path(folder, digest, after is not None)
            with _master(path) as stream:
                stamp = _stamp(stream)
            if not math.isclose(interval_seconds(stamp[0]), seconds, abs_tol=1 / _BYTES_PER_SECOND):
                continue
            if _verified(path, digest, stamp):
                # Scope a fallback URL to one channel and segment. Otherwise an
                # identical file on two channels could debit the wrong rotation.
                resource = (identity("listener-interval", slot.channel, slot.id, original, digest)
                            if original else None)
                item = Interval(folder, digest, title, stamp, approval, after, manual, original, resource)
                if slot.rotation is None:
                    return item if item.read_slice(0, 0) is not None else None
                playable[digest] = item
        except (ValueError, OSError):
            continue
    if not playable or slot.rotation is None:
        return None
    offset = int(identity("radio-interval", slot.channel), 16)
    choices = list(playable.values())
    if slot.fallback and slot.fallback.after_excerpt:
        # A stale file or withdrawn approval cannot displace a playable second choice.
        choices = [entry for entry in choices if entry.original not in slot.fallback.after_excerpt] or choices
    selected = choices[(offset + slot.rotation - 1) % len(choices)]
    # The rest of the pool can take time to verify. Recheck the chosen
    # file and catalog with the streaming reader before publishing its URL.
    return selected if selected.read_slice(0, 0) is not None else None


class IntervalChecks:
    """Share active scans and pin a verified choice for each live song."""

    def __init__(self):
        self._lock = asyncio.Lock()
        self._pending = {}
        self._refresh = {}
        self._is_current = {}
        self._choices: dict[str, tuple[Path, MusicSlot, Interval | None]] = {}

    def _choice(self, folder: Path | None, slot: MusicSlot) -> Interval | None:
        current = self._choices.get(slot.channel)
        if current and current[:2] == (folder, slot) and (choice := current[2]):
            if slot.fits_credit(choice.music_after):
                return choice
        return None

    @staticmethod
    def _is_older_slot(current: MusicSlot, candidate: MusicSlot) -> bool:
        if current.rotation is not None and candidate.rotation is not None:
            return candidate.rotation < current.rotation
        return candidate.start < current.start

    def matches(self, folder: Path | None, slot: MusicSlot, digest: str) -> bool:
        """Scheduling hint only. A stream still needs a fresh check."""
        choice = self._choice(folder, slot)
        return choice is not None and (choice.resource or choice.digest) == digest

    def checking(self, folder: Path, slot: MusicSlot) -> bool:
        """Only the first, undecided scan can defer a provider."""
        key = folder, slot
        existing = self._choices.get(slot.channel)
        return (folder, slot, self._choice(folder, slot)) in self._pending and (
            existing is None or existing[:2] != key or (slot.fallback is not None and existing[2] is not None)
        )

    async def _scan(self, folder: Path, slot: MusicSlot, choice: Interval | None):
        # Repeating an expensive full scan on the ready cue could miss
        # every subsequent snapshot too. Validate just this choice first.
        if choice is not None:
            if await asyncio.to_thread(choice.read_slice, 0, 0) is not None:
                return choice
            if self._choice(folder, slot) is choice:
                # The current file lost approval. Stop using it even if the
                # replacement scan needs longer than a receiver tick.
                self._choices[slot.channel] = folder, slot, None
            if slot.fallback is not None:
                # A cold replacement belongs to the next poll, with its own
                # time budget. Withdraw the previous grant immediately.
                return None
        # Both channels may need the same cold master. Leave the voice and
        # Range read budget free even when verifying a large catalog.
        async with self._lock:
            return await asyncio.to_thread(station_interval, folder, slot)

    def _finished(self, key, task):
        if self._pending.get(key) is task:
            del self._pending[key]
        notify = self._refresh.pop(task, None)
        is_current = self._is_current.pop(task, None)
        if task.cancelled() or task.exception() is not None:
            return
        folder, slot, checked = key
        item = task.result()
        # A one-file fallback check can only withdraw its own pin in _scan.
        # Its late success or failure must not replace a newer catalog result.
        if checked is not None and (slot.fallback is not None or item is checked):
            return
        existing = self._choices.get(slot.channel)
        if existing is not None and existing == (folder, slot, item):
            return
        if is_current is not None and not is_current():
            return
        # A stage cue may resume after a later-started song ends. Compare
        # slot order only when the caller cannot check the live schedule.
        if (is_current is None and existing is not None and existing[0] == folder
                and self._is_older_slot(existing[1], slot)):
            return
        # A completed miss releases waiting receivers. _scan still checks the
        # catalog on the next request, so a new approval can take effect.
        self._choices[slot.channel] = folder, slot, item
        if notify is not None:
            notify()

    async def select(self, folder: Path, slot: MusicSlot, *, refresh=None, is_current=None) -> Interval | None:
        choice = self._choice(folder, slot)
        if refresh is None and choice and slot.fallback and choice.original in slot.fallback.after_excerpt:
            # The range reader checks the file and approval. Priority must
            # be confirmed after those bytes arrive, independently of polls.
            return choice
        # Share a file check only with readers of that exact approved file.
        # None identifies a catalog scan.
        key = folder, slot, choice
        task = self._pending.get(key)
        if task is None or task.done():
            task = self._pending[key] = asyncio.create_task(self._scan(*key))
            if is_current is not None:
                self._is_current[task] = is_current
            task.add_done_callback(lambda done: self._finished(key, done))
        elif is_current is not None and task not in self._is_current:
            self._is_current[task] = is_current
        # Defer a cold scan to a ready cue. Once a fallback has been verified,
        # let its single-file recheck finish: restarting the same short timeout
        # on every poll would starve a new listener on a slower disk.
        pinned = slot.fallback is not None and choice is not None
        if refresh is not None and not pinned:
            await asyncio.wait({task}, timeout=AIR_TICK_SECONDS)
            if not task.done():
                self._refresh.setdefault(task, refresh)
                return None
        result = await asyncio.shield(task)
        if pinned and refresh is not None:
            # A media request can have replaced this provisional URL while
            # the snapshot was still reading the first byte of the old file.
            return self._choice(folder, slot)
        return result

    async def confirm_fallback(self, folder: Path, expected: Interval, current) -> MusicSlot | None:
        """Resolve a provisional choice after the first range read, before issuing any bytes."""
        async with self._lock:
            # A studio booking may change while we scan. Give the replacement
            # one scan of its own without holding the lock through repeated edits.
            for _ in range(2):
                slot = current()
                if not slot or not slot.fallback or expected.original not in slot.fallback.after_excerpt:
                    return slot
                choice = await asyncio.to_thread(station_interval, folder, slot)
                if current() == slot:
                    self._choices[slot.channel] = folder, slot, choice
                    return slot if choice == expected else None
        return None

    async def close(self):
        self._refresh.clear()
        self._is_current.clear()
        pending = list(self._pending.values())
        for task in pending:
            task.cancel()
        await asyncio.gather(*pending, return_exceptions=True)
        self._choices.clear()


@dataclass
class LocalMaster:
    """A local catalog ID identifies a path. Pin its bytes for the lifetime of a stream."""

    digest: str
    stamp: tuple | None = None

    def matches(self, stream) -> bool:
        info = os.fstat(stream.fileno())
        stamp = (info.st_dev, info.st_ino, info.st_size, info.st_ctime_ns, info.st_mtime_ns)
        if self.stamp is None:
            if hashlib.file_digest(stream, "sha256").hexdigest() != self.digest:
                return False
            self.stamp = stamp
            return self.matches(stream)
        return stamp == self.stamp
