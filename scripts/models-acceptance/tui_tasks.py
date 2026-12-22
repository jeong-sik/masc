"""The same tasks on the terminal screen. Nothing is here yet.

`measure.py` calls `perform` once a task, on a server that is running and
signed in, and judges the result as it judges the dashboard: by the settings
file and by the calls that went out. What is left to write is only how a
person does it in `masc_tui`: start it in a pty of 120x40, press the keys, and
read the screen with pyte.

- `task` and `want` are those of `tasks.TASKS`, the same as for the dashboard.
- Start from another screen of the TUI, as the dashboard tasks do.
- `Hand.clicks` counts keys that are pressed to go somewhere or to choose.
  Letters typed into a box go in `letters`, and the box in `fields`.
- `Hand.ops` has one entry a step: `M K*3` for two arrows and Enter, and
  `M K*24` for a box.
- A task that is read off the screen (`why`, `resting`, `window`) puts the
  text in `said`, under the names the dashboard task uses.
"""

from __future__ import annotations

from collections.abc import Mapping
from pathlib import Path

from hands import Hand
from server import Server
from world import World


def perform(world: World, server: Server, binary: Path, task: str, want: Mapping[str, object]) -> Hand | None:
    """`None` for a task nobody has written yet."""
    del world, server, binary, task, want
    return None
