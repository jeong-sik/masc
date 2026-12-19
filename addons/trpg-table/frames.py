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
again from the kept table before it.

A campaign that ended before the last one opened never changes: its frames
are read when a page asks for them, and the campaign read last is kept as
an edition of its own, so a replay reads it once. The worker writes these
folders and nothing else does: a folder changed under a running worker is
not noticed until it starts again. The worker also keeps the tallies of the campaigns as of its last
refresh, for the list a page picks a campaign from."""
from __future__ import annotations

from dataclasses import dataclass
from pathlib import Path
import threading

from campaign_folders import Campaigns
from campaigns import designs_next
from designs import FOLDER as DESIGNS, NONE, DesignLog, Designs
from events import Step
from records import LogError
from screen import Line, dice, lines, picked
from table import Log, Table, advance
from tally import Tally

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
    """The edition of the frames served, how many lines the log holds, and
    how many times the list of campaigns changed: a campaign's label (one
    opened, or one that ended), a proposal or a note written, or whether the
    next campaign opens from a design."""
    edition: str
    total: int
    listed: int


@dataclass(frozen=True, slots=True)
class Unreadable:
    """The log cannot be read, so no frame is served. The worker tells the host
    the same from its own reader."""
    reason: str


@dataclass(frozen=True, slots=True)
class Missing:
    """No campaign ended under that number before the last one opened."""
    campaign: int


Served = Readable | Unreadable


@dataclass(frozen=True, slots=True)
class Archive:
    """The lines of a campaign that ended before the last one opened, and the
    tables kept every MARK_EVERY lines. They never change."""
    lines: tuple[Step, ...]
    marks: tuple[Table, ...]


@dataclass(frozen=True, slots=True)
class Listed:
    """Tallies of the campaigns asked for, the last campaign first, how many
    campaigns there are, and the number of the last, None before the first.
    Then the proposals and notes, or why they cannot be read, the number the
    next campaign opens with, whether it opens from a design, and the last
    campaign's language, None before the first. Last, how many times the list
    had changed when it was read, as the stream counts it."""
    total: int
    current: int | None
    tallies: tuple[Tally, ...]
    designs: Designs | str
    opens: int
    designs_next: bool
    language: str | None
    listed: int


def _marked(read: list[Step] | tuple[Step, ...], start: int, last: Table | None) -> tuple[Table | None, list[Table]]:
    """Folds lines [start + 1] onwards from [last], the table after line
    [start]: the table after the last of them, and the ones to keep."""
    marks: list[Table] = []
    for seq, line in enumerate(read[start:], start=start + 1):
        last = advance(last, line)
        if seq % MARK_EVERY == 0:
            marks.append(last)
    return last, marks


def _folded(read: list[Step] | tuple[Step, ...], marks: list[Table] | tuple[Table, ...], after: int,
            limit: int) -> tuple[Frame, ...]:
    """Frames [after + 1] to [after + limit], folded from the kept table before them."""
    end = min(after + limit, len(read))
    if end <= after:
        return ()
    # One table is kept for each full MARK_EVERY lines, and [after] is under the lines held.
    marked = after // MARK_EVERY
    table = marks[marked - 1] if marked else None
    shown: list[Frame] = []
    for seq, line in enumerate(read[marked * MARK_EVERY:end], start=marked * MARK_EVERY + 1):
        table = advance(table, line)
        if seq > after:
            shown.append(frame(seq, table))
    return tuple(shown)


class Frames:
    """The table after each line of the log. The worker's thread refreshes it;
    the screen's threads read it and wait on it."""

    def __init__(self, state: Path, reader: str):
        """[reader] names this reader of the log. A worker gives it a new name
        each time it starts: a page cannot tell its frames from those of a
        worker that ran before it, which may have read another log."""
        self._campaigns = Campaigns(state)
        # The folder of the campaign whose lines are held, or None before the first, and whether the
        # log was read once: the first read names the edition the reader starts with.
        self._folder: Path | None = None
        self._read = False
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
        # The number of the campaign whose lines are held, the ended campaign read last, and the
        # tallies of every campaign, the last first.
        self._number: int | None = None
        self._archive: tuple[int, Archive] | None = None
        self._tallies: tuple[Tally, ...] = ()
        # The number the next campaign opens with.
        self._opens = 1
        # The proposals and notes, or why the design log cannot be read, and whether the next campaign
        # opens from a design. The design log is read on its own: one that cannot be read stops the
        # designs alone (designer RFC §5.1), so the frames go on.
        self._design_log = DesignLog(self._campaigns.folder / DESIGNS)
        self._designs: Designs | str = NONE
        self._designs_next = False
        # What the page lists, and how many times it changed: each campaign's label, and the designs.
        self._labels: tuple[str, ...] = ()
        self._listed = 0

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
                current = self._campaigns.current()
                log = current.log
                folder = None if log is None else log.path.parent
                read = [] if log is None else log.lines()
                # Lines held are kept when the same log still starts with them. Another campaign's
                # log is another edition, the first campaign's too: a page that showed no campaign
                # learns from the new edition that there is one to list.
                kept = not self._read or (folder == self._folder and read[:len(self._lines)] == self._lines)
                start = len(self._lines) if kept else 0
                last, marks = _marked(read, start, self._last if kept else None)
                tallies = self._campaigns.tallies(None)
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
                self._read = True
                self._number = None if folder is None else int(folder.name)
                self._tallies = tallies
                self._opens = current.opens
            try:
                designs: Designs | str = self._design_log.read()
            except (LogError, OSError) as error:
                designs = str(error)
            # A campaign that ends asking for a design changes the slot with no line of the design log.
            last = self._tallies[0].finished if self._tallies else None
            next_designed = last is not None and designs_next(self._tallies[0].then, last.ending)
            labels = tuple(picked(tally) for tally in self._tallies)
            if (labels, designs, next_designed) != (self._labels, self._designs, self._designs_next):
                self._labels, self._designs, self._designs_next = labels, designs, next_designed
                self._listed += 1
                changed = True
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
            # The lines are replaced on refresh, never changed in place; the marks grow in place.
            edition, read, marks = self._edition(), self._lines, tuple(self._marks)
        return Page(edition, len(read), _folded(read, marks, after, limit))

    def of(self, campaign: int, after: int, limit: int) -> Page | Unreadable | Missing:
        """Frames [after + 1] to [after + limit] of campaign [campaign]: the
        edition served when it is the campaign held, and otherwise one that
        ended before it opened. Which one is chosen under the lock the lines
        are taken under, so a campaign that opens in between changes neither.
        An ended campaign's log is read by the screen's thread with a reader
        of its own. It never changes, so the campaign read last is kept: a
        replay reads one campaign page by page. A campaign this reader saw end
        is read from its own log, so a problem with the last one's leaves it
        be."""
        with self._changed:
            if campaign == self._number:
                if self._problem is not None:
                    return Unreadable(self._problem)
                edition, read, marks = self._edition(), self._lines, tuple(self._marks)
                return Page(edition, len(read), _folded(read, marks, after, limit))
            if self._number is None or not 1 <= campaign < self._number:
                # Which campaigns ended is known from a read of the folders that held. While they
                # cannot be read, one this reader has not seen end is not known to be missing:
                # the page is told why.
                return Missing(campaign) if self._problem is None else Unreadable(self._problem)
            archive = self._archive[1] if self._archive is not None and self._archive[0] == campaign else None
        if archive is None:
            try:
                read = tuple(Log(self._campaigns.root / str(campaign)).lines())
                marks = _marked(read, 0, None)[1]
            except (LogError, OSError) as error:
                return Unreadable(str(error))
            if not read:
                return Unreadable(f"campaign {campaign} under {self._campaigns.root} holds no line")
            archive = Archive(read, tuple(marks))
            with self._changed:
                self._archive = (campaign, archive)
        return Page(f"{self._reader}.c{campaign}", len(archive.lines),
                    _folded(archive.lines, archive.marks, after, limit))

    def listed(self, before: int | None, limit: int) -> Listed | Unreadable:
        """The tallies of [limit] campaigns, the last first, of those numbered
        below [before], or of all when it is None, as of the last refresh. A
        page names where it stops by a campaign's number, so a campaign that
        opens between two pages moves no campaign from one to the other."""
        with self._changed:
            if self._problem is not None:
                return Unreadable(self._problem)
            below = tuple(tally for tally in self._tallies if before is None or tally.number < before)
            return Listed(len(self._tallies), self._number, below[:limit], self._designs,
                          self._opens, self._designs_next, self._tallies[0].language if self._tallies else None,
                          self._listed)

    def watch(self, version: int, timeout: float) -> tuple[int, Served]:
        """Waits up to [timeout] seconds for a change after [version]. Returns
        the version now, and the edition served and how many lines the log
        holds, or why it cannot be read."""
        with self._changed:
            self._changed.wait_for(lambda: self._version != version, timeout)
            if self._problem is not None:
                return self._version, Unreadable(self._problem)
            return self._version, Readable(self._edition(), len(self._lines), self._listed)
