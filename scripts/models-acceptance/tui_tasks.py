"""The same tasks on the terminal screen. None is written yet.

`measure.py` gives each function here a server that is running and signed in,
and judges what it did as it judges the dashboard: by the settings file and by
the calls that went out. All that is left to write is how a person does the
task in `masc_tui`: start it in a pty of 120x40, press the keys, and read the
screen with pyte.

- Start from another screen of the TUI, as the dashboard tasks do.
- `want` is that of the task in `tasks.TASKS`, the same as for the dashboard.
- `Hand.clicks` counts keys that are pressed to go somewhere or to choose.
  Letters typed into a box go in `letters`, and the box in `fields`.
- `Hand.ops` has one entry a step: `M K*3` for two arrows and Enter,
  `M K*24` for a box.
- A task that is read off the screen (`why`, `resting`, `window`) puts the
  text in `Hand.said`, under the names the dashboard task uses.
- `Hand.error` says why a task could not be finished, and `Hand.seen` holds
  the screen at that moment.
"""

from __future__ import annotations

from collections.abc import Callable, Mapping
from pathlib import Path
from typing import Any

from hands import Hand
from server import Server
from world import World

type Do = Callable[[World, Server, Path, Mapping[str, Any]], Hand]

# By the id of the task in `tasks.TASKS`. A task that is not here is skipped.
TASKS: Mapping[str, Do] = {}
