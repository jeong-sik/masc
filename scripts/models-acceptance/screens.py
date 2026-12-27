"""The two screens, and how a task is done on each."""

from __future__ import annotations

from collections.abc import Callable, Mapping
from typing import Any

import browser
import tui_tasks
from hands import Hand
from rig import Running, Tools

# A task by its id, and what it asks for.
type Do = Callable[[Running, str, Mapping[str, Any]], Hand]


def built(tools: Tools) -> dict[str, Do]:
    """What the screen read at the end is kept beside the picture of it."""
    def kept(running: Running, hand: Hand) -> Hand:
        (running.world.root / "screen.txt").write_text(hand.seen + "\n")
        return hand

    def dashboard(running: Running, task: str, want: Mapping[str, Any]) -> Hand:
        return kept(running, browser.perform(running.server, task, want, running.world.root / "screen.png"))

    program = tools.tui
    if program is None:
        return {"dashboard": dashboard}

    def tui(running: Running, task: str, want: Mapping[str, Any]) -> Hand:
        return kept(running, tui_tasks.perform(running.world, running.server, program, task, want))

    return {"dashboard": dashboard, "tui": tui}
