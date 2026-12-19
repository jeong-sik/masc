"""The campaigns of one TRPG Add-on, a numbered folder each.

`<state>/trpg-table/campaigns/<n>/log.jsonl` holds campaign n. Numbers start
at 1 and go up one at a time; the current campaign is the highest. A highest
folder that holds no complete line was never opened (a write cut short), and
the next open writes there again (campaign RFC §2.1)."""
from __future__ import annotations

from dataclasses import dataclass
from pathlib import Path
import re

from campaigns import Empty, Finish, Open, Over, Play, Playing, Request, State
from endings import Ending
from events import CampaignOpened, Ended, Event
from records import LogError
from table import FOLDER, Log, Table, fold

CAMPAIGNS = "campaigns"
# A campaign's folder is named by its number in decimal, one way each.
NUMBER = re.compile(r"[1-9][0-9]*")


def request_of(events: tuple[Event, ...]) -> Request:
    """What a write asks of the campaigns, by the events it holds: it opens a
    campaign, ends one, or plays one. A write that opens and ends at once is
    two steps; open is the one asked here, and the fold takes the end."""
    if events and isinstance(events[0], CampaignOpened):
        return Open()
    ended = next((event for event in events if isinstance(event, Ended)), None)
    return Play() if ended is None else Finish(ended.ending)


@dataclass(frozen=True, slots=True)
class Current:
    """Where the Add-on stands: its state, the table of the last campaign
    opened, and the folder the next open writes to."""

    state: State
    table: Table | None
    log: Log | None
    opens: int


class Campaigns:
    """Reads the campaign folders under `<state>/trpg-table/campaigns`. The
    worker is their only writer. An ended campaign never changes, so its
    ending is read once and kept."""

    def __init__(self, state: Path):
        self.root = state / FOLDER / CAMPAIGNS
        self._logs: dict[int, Log] = {}
        self._endings: dict[int, Ending] = {}

    def log(self, campaign: int) -> Log:
        if campaign not in self._logs:
            self._logs[campaign] = Log(self.root / str(campaign))
        return self._logs[campaign]

    def numbers(self) -> list[int]:
        """The campaign folders, 1 to the highest. Anything else under the
        folder, or a number missing between, is an error the worker shows."""
        try:
            entries = sorted(self.root.iterdir()) if self.root.is_dir() else []
        except OSError as error:
            raise LogError(f"{self.root} cannot be listed: {error}") from error
        found: list[int] = []
        for entry in entries:
            if not entry.is_dir() or NUMBER.fullmatch(entry.name) is None:
                raise LogError(f"{entry} is not a campaign folder: each is named by its number from 1")
            found.append(int(entry.name))
        found.sort()
        if found != list(range(1, len(found) + 1)):
            missing = sorted(set(range(1, max(found) + 1)) - set(found))
            raise LogError(f"campaign folders skip {', '.join(map(str, missing))} under {self.root}")
        return found

    def _ending(self, campaign: int) -> Ending:
        """The ending of a campaign below the highest. Every one of them was
        opened and ended before the next opened."""
        if campaign not in self._endings:
            table = fold(self.log(campaign).read())
            if table is None:
                raise LogError(f"campaign {campaign} under {self.root} holds no complete line")
            if table.ended is None:
                raise LogError(f"campaign {campaign} under {self.root} did not end, and campaign {campaign + 1} "
                               "follows it")
            self._endings[campaign] = table.ended
        return self._endings[campaign]

    def current(self) -> Current:
        """The state of the Add-on, read from its folders."""
        numbers = self.numbers()
        for campaign in numbers[:-1]:
            self._ending(campaign)
        if not numbers:
            return Current(Empty(), None, None, 1)
        highest = numbers[-1]
        table = fold(self.log(highest).read())
        if table is None:
            # Opened in part: a write cut short. The next open writes here again.
            if highest == 1:
                return Current(Empty(), None, None, 1)
            below = self.log(highest - 1)
            return Current(Over(highest - 1, self._ending(highest - 1)), fold(below.read()), below, highest)
        if table.ended is None:
            return Current(Playing(highest), table, self.log(highest), highest + 1)
        return Current(Over(highest, table.ended), table, self.log(highest), highest + 1)
