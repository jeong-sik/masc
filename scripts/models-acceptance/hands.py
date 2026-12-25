"""What a person's hands did for one task, and how long that takes.

The seconds are those of the Keystroke-Level Model (Kieras 2001, p. 2), so
the old screens, whose presses were counted by hand, can be set beside them.
A press on something in sight is `M P BB`, a box that is typed into
`H M K*n H`, a drag `M P B P B`. Somebody who does it for the first time checks
every step, which is one more `M` each.
"""

from __future__ import annotations

import re
from collections.abc import Mapping, Sequence
from dataclasses import dataclass, field

SECONDS = {"K": 0.28, "P": 1.1, "B": 0.1, "BB": 0.2, "H": 0.4, "M": 1.2}
OPERATOR = re.compile(r"(K|P|BB|B|H|M)(?:\*(\d+))?")


def seconds_of(ops: Sequence[str]) -> float:
    """`ops` holds one entry a step, such as `M P BB`."""
    total = 0.0
    for name in " ".join(ops).split():
        found = OPERATOR.fullmatch(name)
        if found is None:
            raise ValueError(f"unknown operator: {name}")
        total += SECONDS[found[1]] * int(found[2] or 1)
    return total


@dataclass(frozen=True, slots=True)
class Save:
    """One answer of the server to a save."""

    status: int
    ms: int
    changes: tuple[str, ...]
    code: str | None = None
    refusals: tuple[Mapping[str, object], ...] = ()
    warnings: tuple[str, ...] = ()
    # The accounts that are gone while their key is still in its file.
    keys_left: tuple[str, ...] = ()


@dataclass(frozen=True, slots=True)
class Hand:
    """`clicks` are key presses on a terminal; letters typed into a box are counted apart from both."""

    clicks: int
    fields: int
    letters: int
    ops: tuple[str, ...]
    drags: int = 0
    scrolls: int = 0
    screens: int = 1
    # What the screen said to somebody who reads it, by the name a judge looks it up with.
    said: Mapping[str, object] = field(default_factory=dict)
    saves: tuple[Save, ...] = ()
    error: str | None = None
    problems: tuple[str, ...] = ()
    # Each key of a terminal, and the line that was chosen after it.
    trace: tuple[str, ...] = ()
    seen: str = ""

    @property
    def practised_s(self) -> float:
        return seconds_of(self.ops)

    @property
    def first_time_s(self) -> float:
        return seconds_of(self.ops) + SECONDS["M"] * len(self.ops)
