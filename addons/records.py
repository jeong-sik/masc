"""The append-only event log a Python package keeps in its state folder, and
the errors its readers share.

A log is one JSON line per event. Events and their fields are closed sets: an
unknown event or field is an error naming the line, and a log that cannot be
read refuses every write. A write always ends with a newline, so a last
segment without one is a write the process did not finish. Reading skips it
and the next append cuts it off first; every complete line before it must
decode.
"""
from __future__ import annotations

import errno
import json
import os
from pathlib import Path
from typing import Any, Callable, Generic, NamedTuple, TypeVar


class LogError(Exception):
    """The log cannot be read as this package's history."""


class AppendUnconfirmed(OSError):
    """Storage mutation began. Even a complete line may lack its required sync."""


class InvalidResult(ValueError):
    """A delivered result this package cannot consume. It is not accepted, so
    the host keeps it and shows the failed delivery."""


# -- The files. ---------------------------------------------------------------

def _fsync_directory(path: Path) -> None:
    descriptor = os.open(path, os.O_RDONLY)
    try:
        os.fsync(descriptor)
    finally:
        os.close(descriptor)


def _make_directory(path: Path) -> None:
    """Creates the folder and any missing parents, syncing each parent that
    gained an entry, so a new folder survives a crash with its contents."""
    if path.is_dir():
        return
    _make_directory(path.parent)
    path.mkdir()
    _fsync_directory(path.parent)


Event = TypeVar("Event")


def _line(event: Event, to_json: Callable[[Event], dict]) -> bytes:
    """The bytes one event is written as."""
    return (json.dumps(to_json(event), ensure_ascii=False, allow_nan=False, separators=(",", ":"))
            + "\n").encode("utf-8")


def unreadable(event: Event, to_json: Callable[[Event], dict], of_json: Callable[[Any], Event]) -> str | None:
    """Why this event would not read back as written, or None. It is checked
    through the bytes it would be written as: text UTF-8 cannot hold, such as
    a lone surrogate, never reaches the file."""
    try:
        if of_json(json.loads(_line(event, to_json).decode("utf-8"))) == event:
            return None
        return f"{type(event).__name__} reads back differently"
    except UnicodeEncodeError:
        return f"{type(event).__name__} holds text UTF-8 cannot encode"
    except (LogError, ValueError, TypeError) as error:
        return str(error)


class _Version(NamedTuple):
    file: tuple[int, int]
    directory: tuple[int, int]
    size: int
    modified: int
    changed: int


class Log(Generic[Event]):
    """The append-only log at ``<directory>/log.jsonl``. [to_json] and
    [of_json] are the package's event codec."""

    def __init__(self, directory: Path, to_json: Callable[[Event], dict], of_json: Callable[[Any], Event],
                 *, state_dir: Path | None = None):
        self.directory = directory
        self.path = directory / "log.jsonl"
        self._to_json = to_json
        self._of_json = of_json
        # A restart may find the entire path visible after an interrupted
        # directory sync. The host owns the state directory above this tree.
        root = directory if state_dir is None else state_dir
        relative = directory.relative_to(root)
        if ".." in relative.parts:
            raise ValueError("log directory must be under the state directory")
        self._directories = (directory, *directory.parents[:len(relative.parts)])
        self._events: list[Event] = []
        self._complete = 0
        self._seen: _Version | None = None
        self._durable: _Version | None = None

    def _version(self, file: os.stat_result) -> _Version:
        folder = self.directory.stat()
        return _Version((file.st_dev, file.st_ino), (folder.st_dev, folder.st_ino),
                        file.st_size, file.st_mtime_ns, file.st_ctime_ns)

    def _refresh(self) -> int:
        """Only this worker appends. Reuse its decoded prefix when the
        opened file still has the version we read or wrote. A replacement
        can end in exactly the same line as the old log."""
        try:
            handle = open(self.path, "rb")
        except FileNotFoundError:
            self._events, self._complete = [], 0
            self._seen = self._durable = None
            return 0
        with handle:
            version = self._version(os.fstat(handle.fileno()))
            if version != self._seen:
                self._events, self._complete = [], 0
                self._durable = None
                self._seen = version
            start = self._complete
            if start == version.size:
                return start
            handle.seek(start)
            data = handle.read()
            if self._version(os.fstat(handle.fileno())) != version:
                raise LogError(f"{self.path} changed while reading")
        complete = data.rfind(b"\n") + 1
        lines = data[:complete].split(b"\n")[:-1]
        events: list[Event] = []
        for number, line in enumerate(lines, start=len(self._events) + 1):
            try:
                decoded = json.loads(line.decode("utf-8"))
            # json.loads raises a JSONDecodeError for text that is not JSON, a plain ValueError for an
            # integer longer than Python converts (4300 digits), and a RecursionError for nesting
            # deeper than its decoder goes: each is a line that is not JSON.
            except (UnicodeDecodeError, ValueError, RecursionError) as error:
                raise LogError(f"line {number} of {self.path} is not JSON: {error}") from error
            try:
                events.append(self._of_json(decoded))
            except LogError as error:
                raise LogError(f"line {number} of {self.path}: {error}") from error
        if lines:
            self._events.extend(events)
            self._complete = start + complete
        return self._complete

    def read(self) -> list[Event]:
        self._refresh()
        return list(self._events)

    def release_history(self) -> None:
        """Keep the file version for require_synced without retaining decoded events."""
        self._events.clear()
        self._complete = 0

    def _sync(self, descriptor: int, version: _Version) -> None:
        os.fsync(descriptor)
        if (self._durable is None or self._durable.file != version.file
                or self._durable.directory != version.directory):
            for path in self._directories:
                _fsync_directory(path)
        if self._version(self.path.stat()) != version:
            raise OSError(errno.ESTALE, "log changed while syncing", self.path)

    def require_synced(self) -> None:
        """A visible line may be the result of an unconfirmed append.
        Confirm the version just read before acting on its contents."""
        if self._seen is None:
            raise LogError(f"{self.path} has not been read")
        if self._seen == self._durable:
            return
        with open(self.path, "rb") as handle:
            if self._version(os.fstat(handle.fileno())) != self._seen:
                raise LogError(f"{self.path} changed before sync")
            self._sync(handle.fileno(), self._seen)
        self._durable = self._seen

    def append(self, events: list[Event]) -> None:
        """Appends after the history decodes; the lines are synced before return."""
        if not events:
            return
        # A line that would not read back would make the whole log unreadable.
        for event in events:
            problem = unreadable(event, self._to_json, self._of_json)
            if problem is not None:
                raise LogError(problem)
        complete = self._refresh()
        payload = b"".join(_line(event, self._to_json) for event in events)
        if complete:
            self.require_synced()
        try:
            self._seen = self._durable = self._append(payload, complete)
        except OSError as error:
            self._durable = None
            raise AppendUnconfirmed(str(error)) from error

    def _append(self, payload: bytes, complete: int) -> _Version:
        flags = os.O_WRONLY
        if self._seen is None:
            _make_directory(self._directories[-1])
            self.directory.mkdir(parents=True, exist_ok=True)
            flags |= os.O_CREAT | os.O_EXCL
        descriptor = os.open(self.path, flags, 0o600)
        try:
            if self._seen is not None and self._version(os.fstat(descriptor)) != self._seen:
                raise LogError(f"{self.path} changed before append")
            os.ftruncate(descriptor, complete)  # cut off an unfinished write
            os.lseek(descriptor, complete, os.SEEK_SET)
            written = 0
            data = memoryview(payload)
            while written < len(payload):
                count = os.write(descriptor, data[written:])
                if count == 0:
                    raise OSError(errno.EIO, "log write made no progress")
                written += count
            version = self._version(os.fstat(descriptor))
            self._sync(descriptor, version)
            return version
        finally:
            os.close(descriptor)
