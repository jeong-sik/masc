"""The table as frames: the screen after each line of its log.

A line of the log is one write, kept whole or not at all (table.Log), so no
frame shows half of a write. A frame holds the dice the log holds: a replay
shows what was rolled and rolls nothing again.

The worker reads the log here with a reader of its own and refreshes after
it answers each call. The screen's server reads the frames from its own
threads, and a stream waits here for the next frame.

Frames belong to an edition. A worker names its reader anew each time it
starts, and a reader that finds the log replaced under it folds it again from
its first line as the next edition. It finds a replacement as records.Log
does: the file is shorter, or the last line it read is no longer where it
was. A page keeps the frames of one edition only, so a screen never shows
frames of two logs as one."""
from __future__ import annotations

from dataclasses import dataclass
from pathlib import Path
import threading
from typing import cast

from events import Step, step_of_json, step_to_json
from records import Log as AppendOnlyLog
from records import LogError
from screen import Line, dice, lines
from table import FOLDER, EventSource, Table, advance

Frame = dict[str, object]
# The screen before the first line: no campaign is open yet.
UNOPENED: tuple[Line, ...] = tuple(lines(None))


def frame(seq: int, table: Table) -> Frame:
    """The screen after line [seq] of the log, counted from 1, as the page draws it: when the
    line was written, the theme and language to draw it in, its lines and its dice."""
    return {"seq": seq, "at": table.at, "theme": table.theme, "language": table.language,
            "lines": lines(table), "dice": dice(table)}


@dataclass(frozen=True, slots=True)
class Page:
    """Frames [after + 1] onwards of one edition, and how many lines the log holds."""
    edition: str
    total: int
    frames: tuple[Frame, ...]


@dataclass(frozen=True, slots=True)
class Readable:
    """The edition of the frames served, and how many lines the log holds."""
    edition: str
    total: int


@dataclass(frozen=True, slots=True)
class Unreadable:
    """The log cannot be read, so no frame is served. The worker tells the host
    the same from its own reader."""
    reason: str


Served = Readable | Unreadable


class Frames:
    """The table after each line of the log. The worker's thread refreshes it;
    the screen's threads read it and wait on it."""

    def __init__(self, state: Path, reader: str):
        """[reader] names this reader of the log. A worker gives it a new name
        each time it starts: a page cannot tell its frames from those of a
        worker that ran before it, which may have read another log."""
        self._log = cast(EventSource, AppendOnlyLog(state / FOLDER, step_to_json, step_of_json))
        self._reader = reader
        self._changed = threading.Condition()
        self._lines: list[Step] = []
        self._tables: list[Table] = []
        self._replaced = 0
        self._problem: str | None = None
        # Counts the changes to what is served, so a stream can wait for the next one.
        self._version = 0

    def _edition(self) -> str:
        return f"{self._reader}.{self._replaced}"

    def refresh(self) -> None:
        """Reads the lines the log gained and wakes whoever waits. Only the
        worker's thread calls this. A log whose lines read so far are no
        longer its first lines was replaced: it is folded again from its
        first line, as the next edition."""
        with self._changed:
            changed = False
            try:
                read = self._log.read()
                kept = read[:len(self._lines)] == self._lines
                start = len(self._lines) if kept else 0
                last = self._tables[-1] if kept and self._tables else None
                gained: list[Table] = []
                for line in read[start:]:
                    last = advance(last, line)
                    gained.append(last)
            except LogError as error:
                problem = str(error)
            else:
                problem = None
                if not kept:
                    self._tables, self._replaced = [], self._replaced + 1
                self._tables.extend(gained)
                self._lines = read
                changed = bool(gained) or not kept
            if changed or problem != self._problem:
                self._problem = problem
                self._version += 1
                self._changed.notify_all()

    def page(self, after: int, limit: int) -> Page | Unreadable:
        with self._changed:
            if self._problem is not None:
                return Unreadable(self._problem)
            edition, total, tables = self._edition(), len(self._tables), self._tables[after:after + limit]
        return Page(edition, total, tuple(frame(after + number, table) for number, table in enumerate(tables, start=1)))

    def watch(self, version: int, timeout: float) -> tuple[int, Served]:
        """Waits up to [timeout] seconds for a change after [version]. Returns
        the version now, and the edition served and how many lines the log
        holds, or why it cannot be read."""
        with self._changed:
            self._changed.wait_for(lambda: self._version != version, timeout)
            if self._problem is not None:
                return self._version, Unreadable(self._problem)
            return self._version, Readable(self._edition(), len(self._tables))
