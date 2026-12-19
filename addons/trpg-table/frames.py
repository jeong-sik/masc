"""The table as frames: the screen after each line of its log.

A line of the log is one write, kept whole or not at all (table.Log), so no
frame shows half of a write. A frame holds the dice the log holds: a replay
shows what was rolled and rolls nothing again.

The worker reads the log of the last campaign opened here, with a reader of
its own, and refreshes after it answers each call. The screen's server reads the frames from its own
threads, and a stream waits here for the next frame.

Frames belong to an edition. A worker names its reader anew each time it
starts, and a reader that finds the log replaced under it folds it again from
its first line as the next edition. It finds a replacement as records.Log
does: the file is shorter, or the last line it read is no longer where it
was. A new campaign is a new log, and so a new edition too. A page keeps the
frames of one edition only, so a screen never shows frames of two logs as
one.

A table holds the whole campaign up to its line: tables kept for every line
would take memory that grows with the square of the campaign's length. The
reader keeps the table after every MARK_EVERY lines, and a page folds the log
again from the kept table before it."""
from __future__ import annotations

from dataclasses import dataclass
from pathlib import Path
import threading

from campaign_folders import Campaigns
from events import Step
from records import LogError
from screen import Line, dice, lines
from table import Table, advance

Frame = dict[str, object]
# The screen before the first line: no campaign is open yet.
UNOPENED: tuple[Line, ...] = tuple(lines(None))
# How many lines of the log lie between two tables the reader keeps.
MARK_EVERY = 100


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
        self._campaigns = Campaigns(state)
        # The folder of the campaign whose lines are held, or None before the first.
        self._folder: Path | None = None
        self._reader = reader
        self._changed = threading.Condition()
        self._lines: list[Step] = []
        # The table after line MARK_EVERY * (i + 1), at index i: where a page starts folding.
        self._marks: list[Table] = []
        self._last: Table | None = None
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
        first line, as the next edition. A log that cannot be read, because
        its lines do not make a campaign or because the file cannot be
        opened, is a problem the page shows; the worker answers on, as it
        does when its own reader fails."""
        with self._changed:
            changed = False
            try:
                log = self._campaigns.current().log
                folder = None if log is None else log.path.parent
                read = [] if log is None else log.lines()
                # Lines held are kept when the same log still starts with them. A reader that
                # holds none keeps its edition whichever log it starts on.
                kept = not self._lines or (folder == self._folder and read[:len(self._lines)] == self._lines)
                start = len(self._lines) if kept else 0
                last = self._last if kept else None
                marks: list[Table] = []
                for seq, line in enumerate(read[start:], start=start + 1):
                    last = advance(last, line)
                    if seq % MARK_EVERY == 0:
                        marks.append(last)
            except (LogError, OSError) as error:
                problem = str(error)
            else:
                problem = None
                if not kept:
                    self._marks, self._replaced = [], self._replaced + 1
                self._marks.extend(marks)
                self._last = last
                changed = len(read) > start or not kept
                self._lines = read
                self._folder = folder
            if changed or problem != self._problem:
                self._problem = problem
                self._version += 1
                self._changed.notify_all()

    def page(self, after: int, limit: int) -> Page | Unreadable:
        """Frames [after + 1] to [after + limit] of the edition served. The
        lines and the mark they start from are taken under the lock; tables
        do not change, so they are folded outside it."""
        with self._changed:
            if self._problem is not None:
                return Unreadable(self._problem)
            edition, total = self._edition(), len(self._lines)
            end = min(after + limit, total)
            if end <= after:
                return Page(edition, total, ())
            # One table is kept for each full MARK_EVERY lines, and [after] is under the lines held.
            marked = after // MARK_EVERY
            table = self._marks[marked - 1] if marked else None
            folded = self._lines[marked * MARK_EVERY:end]
        shown: list[Frame] = []
        for seq, line in enumerate(folded, start=marked * MARK_EVERY + 1):
            table = advance(table, line)
            if seq > after:
                shown.append(frame(seq, table))
        return Page(edition, total, tuple(shown))

    def watch(self, version: int, timeout: float) -> tuple[int, Served]:
        """Waits up to [timeout] seconds for a change after [version]. Returns
        the version now, and the edition served and how many lines the log
        holds, or why it cannot be read."""
        with self._changed:
            self._changed.wait_for(lambda: self._version != version, timeout)
            if self._problem is not None:
                return self._version, Unreadable(self._problem)
            return self._version, Readable(self._edition(), len(self._lines))
