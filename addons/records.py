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
from typing import Any, Callable, Generic, TypeVar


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


class Log(Generic[Event]):
    """The append-only log at ``<directory>/log.jsonl``. [to_json] and
    [of_json] are the package's event codec."""

    def __init__(self, directory: Path, to_json: Callable[[Event], dict], of_json: Callable[[Any], Event]):
        self.directory = directory
        self.path = directory / "log.jsonl"
        self._to_json = to_json
        self._of_json = of_json
        # Lines already decoded, their byte length and the last of them.
        self._events: list[Event] = []
        self._complete = 0
        self._last_line = b""

    def _read(self) -> tuple[list[Event], int]:
        """Events and the byte length of the complete lines.

        Lines decoded before are kept and only the bytes after them are read:
        the worker is the log's only writer, so those bytes do not change. A
        shorter file, or a last line that is no longer where it was, means
        they did, and the whole file is decoded again."""
        try:
            with open(self.path, "rb") as handle:
                start = self._complete
                if start:
                    size = os.fstat(handle.fileno()).st_size
                    handle.seek(start - len(self._last_line) - 1)
                    if size < start or handle.read(len(self._last_line) + 1) != self._last_line + b"\n":
                        self._events, self._complete, self._last_line, start = [], 0, b"", 0
                handle.seek(start)
                data = handle.read()
        except FileNotFoundError:
            self._events, self._complete, self._last_line = [], 0, b""
            return [], 0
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
            self._events = self._events + events
            self._complete = start + complete
            self._last_line = lines[-1]
        return list(self._events), self._complete

    def read(self) -> list[Event]:
        return self._read()[0]

    def append(self, events: list[Event]) -> None:
        """Appends after the history decodes; the lines are synced before return."""
        if not events:
            return
        # A line that would not read back would make the whole log unreadable.
        for event in events:
            problem = unreadable(event, self._to_json, self._of_json)
            if problem is not None:
                raise LogError(problem)
        _, complete = self._read()
        payload = b"".join(_line(event, self._to_json) for event in events)
        try:
            self._append(payload, complete)
        except OSError as error:
            raise AppendUnconfirmed(str(error)) from error

    def _append(self, payload: bytes, complete: int) -> None:
        created = not self.path.exists()
        _make_directory(self.directory)
        descriptor = os.open(self.path, os.O_WRONLY | os.O_CREAT, 0o600)
        try:
            os.ftruncate(descriptor, complete)  # cut off an unfinished write
            os.lseek(descriptor, complete, os.SEEK_SET)
            written = 0
            data = memoryview(payload)
            while written < len(payload):
                count = os.write(descriptor, data[written:])
                if count == 0:
                    raise OSError(errno.EIO, "log write made no progress")
                written += count
            os.fsync(descriptor)
        finally:
            os.close(descriptor)
        if created:
            _fsync_directory(self.directory)
