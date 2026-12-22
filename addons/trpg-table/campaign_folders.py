"""The campaigns of one TRPG Add-on, a numbered folder each.

`<state>/trpg-table/campaigns/<n>/log.jsonl` holds campaign n. Numbers start
at 1 and go up one at a time; the current campaign is the highest. A highest
folder that holds no complete line was never opened (a write cut short), and
the next open writes there again (campaign RFC §2.1)."""
from __future__ import annotations

from dataclasses import dataclass
from pathlib import Path
import re

from campaigns import Empty, Finish, Open, Over, Picture, Play, Playing, Request, State, next_number, number
from designs import FOLDER as DESIGNS, DesignLog
from endings import Ending
from events import CampaignOpened, Ended, Event, PictureDrawn, PictureRefused
from records import LogError
from events import Step
from table import FOLDER, Log, PictureAsk, Table, advance
from tally import Tally, tally_of

CAMPAIGNS = "campaigns"
# A campaign's folder is named by its number in decimal, one way each.
NUMBER = re.compile(r"[1-9][0-9]*")


def request_of(events: tuple[Event, ...]) -> Request:
    """What a write asks of the campaigns, by the events it holds: it opens a
    campaign, ends one, plays one, or brings the pictures of its scenes. A
    write that opens and ends at once is two steps; open is the one asked
    here, and the fold takes the end."""
    if events and isinstance(events[0], CampaignOpened):
        return Open()
    if events and all(isinstance(event, PictureDrawn | PictureRefused) for event in events):
        return Picture()
    ended = next((event for event in events if isinstance(event, Ended)), None)
    return Play() if ended is None else Finish(ended.ending)


@dataclass(frozen=True, slots=True)
class OpenPicture:
    """The oldest picture of the Add-on asked and not yet drawn or refused:
    its campaign, that campaign's table, and the ask."""

    campaign: int
    table: Table
    ask: PictureAsk


@dataclass(frozen=True, slots=True)
class Current:
    """Where the Add-on stands: its state, the table of the last campaign
    opened, and the folder the next open writes to."""

    state: State
    table: Table | None
    log: Log | None

    @property
    def opens(self) -> int:
        """The folder the next open writes to. A folder opened in part is the
        one after the last campaign the state names, so it is this one too."""
        return next_number(self.state)


def state_of(campaign: int, table: Table) -> Playing | Over:
    """The same state for a recovered campaign and a projected one."""
    return Playing(campaign) if table.ended is None else Over(campaign, table.ended)


class Campaigns:
    """Reads the campaign folders under `<state>/trpg-table/campaigns`. The
    worker is their only writer. Each campaign's log is folded once, and
    only the lines it gains are stepped after that. A campaign below the
    highest ended before the next opened: its tally is counted once and its
    lines are let go. Only the pictures it still waits for change it, and
    its lines are read again while it waits for one."""

    def __init__(self, state: Path):
        # The Add-on's folder, which holds the campaign folders and the design log.
        self.state_dir = state
        self.folder = state / FOLDER
        self.designs = DesignLog(self.folder / DESIGNS, state_dir=state)
        self.root = self.folder / CAMPAIGNS
        self._logs: dict[int, Log] = {}
        # Closed campaigns discard their events. An answer to the last
        # picture can still need its sync before the host stops seeing it.
        self._picture_checks: dict[int, Log] = {}
        # The tally, ending and open pictures of each campaign below the highest.
        self._closed: dict[int, tuple[Tally, Ending, tuple[PictureAsk, ...]]] = {}
        # Each campaign's lines folded so far and the table they fold to.
        self._tables: dict[int, tuple[list[Step], Table | None]] = {}
        # Each campaign's tally and the table it was counted from.
        self._tallies: dict[int, tuple[Table, Tally]] = {}

    def log(self, campaign: int) -> Log:
        if campaign not in self._logs:
            self._logs[campaign] = Log(self.root / str(campaign), state_dir=self.state_dir)
        return self._logs[campaign]

    def table(self, campaign: int) -> Table | None:
        """The table campaign [campaign]'s log folds to, None before its first
        complete line. Only the lines after those folded before are stepped.
        The worker is the log's only writer, so the lines it decoded stay as
        they are. A file changed outside this writer is decoded again;
        the new line identities cause a fresh fold."""
        lines = self.log(campaign).lines()
        held, table = self._tables.get(campaign, ([], None))
        if len(lines) < len(held) or (held and lines[len(held) - 1] is not held[-1]):
            held, table = [], None
        for line in lines[len(held):]:
            table = advance(table, line)
        self._tables[campaign] = (lines, table)
        return table

    def campaign_count(self) -> int:
        """The campaign folders, 1 to the highest. A folder named otherwise,
        or a number missing between, is an error the worker shows. A plain
        file is no campaign and is passed over: a file browser leaves one
        where an operator looked."""
        if self.root.exists() and not self.root.is_dir():
            raise LogError(f"{self.root} is a file where the campaign folders go")
        try:
            entries = sorted(self.root.iterdir()) if self.root.is_dir() else []
        except OSError as error:
            raise LogError(f"{self.root} cannot be listed: {error}") from error
        found: set[str] = set()
        for entry in entries:
            if not entry.is_dir():
                # A file named by a number stands where that campaign's folder would go.
                if NUMBER.fullmatch(entry.name) is not None:
                    raise LogError(f"{entry} is a file where campaign {entry.name}'s folder goes")
                continue
            if NUMBER.fullmatch(entry.name) is None:
                raise LogError(f"{entry} is not a campaign folder: each is named by its number from 1")
            found.add(entry.name)
        # Each decimal name has one spelling. With n distinct names the
        # only contiguous set is 1..n. Locate the first hole without ever
        # allocating or iterating up to a number supplied by a folder.
        for expected in range(1, len(found) + 1):
            if str(expected) not in found:
                raise LogError(f"campaign folders skip {expected} under {self.root}")
        return len(found)

    def _latest(self) -> Current:
        """Read each candidate once. An incomplete highest folder still
        belongs to the next open. It may follow only an ended campaign."""
        highest = last = self.campaign_count()
        if not highest:
            return Current(Empty(), None, None)
        table = self.table(last)
        if table is None:
            if last == 1:
                return Current(Empty(), None, None)
            last -= 1
            table = self.table(last)
            if table is None:
                raise LogError(f"campaign {last} under {self.root} holds no complete line, and campaign {highest} "
                               "follows it")
            if table.ended is None:
                raise LogError(f"campaign {last} under {self.root} did not end, and campaign {highest} follows it")
        return Current(state_of(last, table), table, self.log(last))

    def _closed_tally(self, campaign: int) -> tuple[Tally, Ending, tuple[PictureAsk, ...]]:
        """The tally, ending and open pictures of a campaign below the last.
        Every one of them was opened and ended before the next opened."""
        kept = self._closed.get(campaign)
        if kept is None:
            table = self.table(campaign)
            if table is None:
                raise LogError(f"campaign {campaign} under {self.root} holds no complete line")
            tally = self._tally(campaign, table)
            if tally.finished is None:
                raise LogError(f"campaign {campaign} under {self.root} did not end, and campaign {campaign + 1} "
                               "follows it")
            kept = (tally, tally.finished.ending, table.drawing)
            self._closed[campaign] = kept
            self._tables.pop(campaign, None)
            self._tallies.pop(campaign, None)
            log = self._logs.pop(campaign)
            if table.pictures and not table.drawing:
                log.release_history()
                self._picture_checks[campaign] = log
        return kept

    def open_picture(self) -> OpenPicture | None:
        """The oldest open picture of the Add-on: the first one of the lowest
        campaign that waits for one. A campaign keeps its open pictures after
        it ended and after the next opened, so none is let go unanswered."""
        latest = self._latest()
        last = number(latest.state)
        for campaign in range(1, last + 1):
            open_asks = self._closed_tally(campaign)[2] if campaign < last else None
            if open_asks == ():
                pending = self._picture_checks.get(campaign)
                if pending is not None:
                    pending.require_synced()
                    del self._picture_checks[campaign]
                continue
            table = self.table(campaign) if campaign < last else latest.table
            if campaign < last and table is not None:
                # A failed sync may already have removed the oldest ask.
                # Validate this log even when the new list is empty.
                self.log(campaign).require_synced()
                if open_asks != table.drawing:
                    self.answered_picture(campaign)
            if table is not None and table.drawing:
                return OpenPicture(campaign, table, table.drawing[0])
        return None

    def answered_picture(self, campaign: int) -> None:
        """Campaign [campaign]'s log gained a picture's answer: what it still
        waits for is read again."""
        self._closed.pop(campaign, None)

    def _tally(self, campaign: int, table: Table) -> Tally:
        """Reuse a tally only for the same immutable table."""
        kept = self._tallies.get(campaign)
        if kept is None or kept[0] is not table:
            kept = (table, tally_of(campaign, table))
            self._tallies[campaign] = kept
        return kept[1]

    def tallies(self, most: int | None, *, current: Current | None = None) -> tuple[Tally, ...]:
        """Newest first, from the same read as the table. current() already
        checked that every campaign below it ended and retained its tally."""
        latest = self.current() if current is None else current
        if latest.table is None or most == 0:
            return ()
        last = number(latest.state)
        stop = 0 if most is None else max(0, last - most)
        recent = (self._closed_tally(i)[0] for i in range(last - 1, stop, -1))
        return (self._tally(last, latest.table), *recent)

    def current(self) -> Current:
        """The state of the Add-on, read from its folders."""
        latest = self._latest()
        for campaign in range(1, number(latest.state)):
            self._closed_tally(campaign)
        return latest
