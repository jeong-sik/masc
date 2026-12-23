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

A campaign that ended before the last one opened gains no line but the
answers to its last pictures: its frames are read when a page asks for them,
and the campaign read last is kept as an edition of its own, so a replay
reads it once and then only the lines it gained.

A frame names the round whose picture its scene has, never the picture: a
picture may come after the next scene is told, and a frame is the same
whenever it is read. The page asks for the picture of a round
(/api/pictures), as the lines read by then answer it. The worker writes these
folders and nothing else does: a folder changed under a running worker is
not noticed until it starts again. The worker also keeps the tallies of the campaigns as of its last
refresh, for the list a page picks a campaign from."""
from __future__ import annotations

from collections.abc import Mapping
from dataclasses import dataclass
from pathlib import Path
import threading
from typing import TypeAlias

from campaign_folders import Campaigns
from campaigns import designs_next
from designs import NONE, Designs
from events import PictureDrawn, PictureRefused, PictureRequested, Step
from pictures import Shape
from records import LogError
from screen import Line, dice, lines, picked
from table import Log, Table, advance
from tally import Tally

Frame = dict[str, object]
# The screen before the first line: no campaign is open yet.
UNOPENED: tuple[Line, ...] = tuple(lines(None))
# How many lines of the log lie between two tables the reader keeps.
MARK_EVERY = 100


def scene_round(table: Table) -> dict[str, int | None] | None:
    """The round whose picture the scene [table] shows has, the epilogue
    once it is told; null before the first scene. None in a campaign that
    draws none, which has no place for a picture."""
    if not table.pictures:
        return None
    return {"round": table.told.round_no if table.told is not None
            else None if table.scene is None else table.scene.round_no}


def frame(seq: int, table: Table) -> Frame:
    """The screen after line [seq] of the log, counted from 1, as the page draws it: when the
    line was written, the theme and language to draw it in, its lines, its dice and the round
    of its scene's picture."""
    return {"seq": seq, "at": table.at, "theme": table.theme, "language": table.language,
            "lines": lines(table), "dice": dice(table), "picture": scene_round(table)}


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


# What a round's picture came to by the last line read: asked and still drawn, drawn, or refused.
Pictured: TypeAlias = PictureRequested | PictureDrawn | PictureRefused


@dataclass(frozen=True, slots=True)
class Drawing:
    """The picture is asked and not yet answered."""


@dataclass(frozen=True, slots=True)
class Drawn:
    shapes: tuple[Shape, ...]


@dataclass(frozen=True, slots=True)
class Refused:
    reason: str


@dataclass(frozen=True, slots=True)
class Unasked:
    """No picture of that round was asked in the edition."""
    round_no: int


Picture: TypeAlias = Drawing | Drawn | Refused | Unasked


def _came(pictured: Pictured | None, round_no: int) -> Picture:
    """The picture of round [round_no], by what it came to."""
    match pictured:
        case None:
            return Unasked(round_no)
        case PictureRequested():
            return Drawing()
        case PictureDrawn(shapes=shapes):
            return Drawn(shapes)
        case PictureRefused(reason=reason):
            return Refused(reason)


@dataclass(frozen=True, slots=True)
class Unserved:
    """The screen serves no such edition: the worker started again, or another campaign opened."""
    edition: str


Served = Readable | Unreadable


@dataclass(frozen=True, slots=True)
class Archive:
    """The lines of a campaign that ended before the last one opened, the
    tables kept every MARK_EVERY lines, the table after the last line, and
    what each round's picture came to. Its log gains only the answers to
    its last pictures, and [log] reads only what it gained."""
    log: Log
    lines: tuple[Step, ...]
    marks: tuple[Table, ...]
    last: Table | None
    pictures: Mapping[int, Pictured]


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


def _marked(read: list[Step] | tuple[Step, ...], start: int,
            last: Table | None) -> tuple[Table | None, list[Table], dict[int, Pictured]]:
    """Folds lines [start + 1] onwards from [last], the table after line
    [start]: the table after the last of them, the ones to keep, and what
    each round's picture came to in them. A round's answer follows its ask."""
    marks: list[Table] = []
    pictures: dict[int, Pictured] = {}
    for seq, line in enumerate(read[start:], start=start + 1):
        last = advance(last, line)
        if seq % MARK_EVERY == 0:
            marks.append(last)
        pictures.update((event.round_no, event) for event in line
                        if isinstance(event, (PictureRequested, PictureDrawn, PictureRefused)))
    return last, marks, pictures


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

    def __init__(self, campaigns: Campaigns, reader: str):
        """[reader] names this reader of the log. A worker gives it a new name
        each time it starts: a page cannot tell its frames from those of a
        worker that ran before it, which may have read another log."""
        # Only the worker thread calls refresh. It shares the writer's
        # observed append prefix. Screen threads read immutable snapshots
        # or a separate archive log protected by _archiving.
        self._campaigns = campaigns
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
        # What each round's picture came to.
        self._pictures: dict[int, Pictured] = {}
        self._replaced = 0
        self._problem: str | None = None
        # Counts the changes to what is served, so a stream can wait for the next one.
        self._version = 0
        # The number of the campaign whose lines are held, the ended campaign read last, and the
        # tallies of every campaign, the last first.
        self._number: int | None = None
        self._archive: tuple[int, Archive] | None = None
        # One screen thread at a time reads the archive's log, which holds what it read.
        self._archiving = threading.Lock()
        self._tallies: tuple[Tally, ...] = ()
        # The number the next campaign opens with.
        self._opens = 1
        # The proposals and notes, or why the design log cannot be read, and whether the next campaign
        # opens from a design. The design log is read on its own: one that cannot be read stops the
        # designs alone (designer RFC §5.1), so the frames go on.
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
                last, marks, pictures = _marked(read, start, self._last if kept else None)
                tallies = self._campaigns.tallies(None, current=current)
            except (LogError, OSError) as error:
                problem = str(error)
            else:
                problem = None
                if not kept:
                    self._marks, self._pictures, self._replaced = [], {}, self._replaced + 1
                self._marks.extend(marks)
                self._pictures.update(pictures)
                self._last = last
                changed = len(read) > start or not kept
                self._lines = read
                self._folder = folder
                self._read = True
                self._number = None if folder is None else int(folder.name)
                self._tallies = tallies
                self._opens = current.opens
            try:
                designs: Designs | str = self._campaigns.designs.read()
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
        ended before it opened (_archived)."""
        with self._changed:
            if campaign == self._number:
                if self._problem is not None:
                    return Unreadable(self._problem)
                edition, read, marks = self._edition(), self._lines, tuple(self._marks)
                return Page(edition, len(read), _folded(read, marks, after, limit))
        archived = self._archived(campaign)
        if not isinstance(archived, Archive):
            return archived
        return Page(self._archive_edition(campaign), len(archived.lines),
                    _folded(archived.lines, archived.marks, after, limit))

    def picture(self, edition: str, round_no: int) -> Picture | Unserved | Unreadable | Missing:
        """What the picture of round [round_no] came to in [edition], the
        edition of the last campaign opened or of one that ended before it,
        as the lines read by now answer it."""
        with self._changed:
            if edition == self._edition():
                if self._problem is not None:
                    return Unreadable(self._problem)
                return _came(self._pictures.get(round_no), round_no)
            ended = next((number for number in range(1, self._number or 1)
                          if self._archive_edition(number) == edition), None)
        if ended is None:
            return Unserved(edition)
        archived = self._archived(ended)
        if not isinstance(archived, Archive):
            return archived
        return _came(archived.pictures.get(round_no), round_no)

    def _archive_edition(self, campaign: int) -> str:
        return f"{self._reader}.c{campaign}"

    def _archived(self, campaign: int) -> Archive | Unreadable | Missing:
        """Campaign [campaign], one that ended before the last one opened.
        Which campaigns ended is taken under the lock the lines are taken
        under, so a campaign that opens in between changes nothing. Its log
        is read by the screen's thread with a reader of its own, and the
        campaign read last is kept: a replay reads one campaign page by page,
        and only the lines it gained since, the answers to its last pictures.
        A campaign this reader saw end is read from its own log, so a problem
        with the last one's leaves it be."""
        with self._changed:
            if self._number is None or not 1 <= campaign < self._number:
                # Which campaigns ended is known from a read of the folders that held. While they
                # cannot be read, one this reader has not seen end is not known to be missing:
                # the page is told why.
                return Missing(campaign) if self._problem is None else Unreadable(self._problem)
        with self._archiving:
            kept = self._archive[1] if self._archive is not None and self._archive[0] == campaign else None
            log = Log(self._campaigns.root / str(campaign)) if kept is None else kept.log
            try:
                read = tuple(log.lines())
            except (LogError, OSError) as error:
                return Unreadable(str(error))
            if not read:
                return Unreadable(f"campaign {campaign} under {self._campaigns.root} holds no line")
            # The log decodes a line once: the lines kept are the first lines read now while it is the same file.
            grown = kept is not None and len(read) >= len(kept.lines) and read[len(kept.lines) - 1] is kept.lines[-1]
            if kept is not None and grown:
                if len(read) == len(kept.lines):
                    return kept
                last, marks, pictures = _marked(read, len(kept.lines), kept.last)
                archive = Archive(log, read, (*kept.marks, *marks), last, {**kept.pictures, **pictures})
            else:
                last, marks, pictures = _marked(read, 0, None)
                archive = Archive(log, read, tuple(marks), last, pictures)
            self._archive = (campaign, archive)
            return archive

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
