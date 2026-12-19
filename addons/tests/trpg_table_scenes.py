"""Scenes a narrator may write at a table played by the basic ruleset, as
the tests of addons/trpg-table answer them and as the log keeps them."""
from __future__ import annotations

from collections.abc import Mapping
from pathlib import Path
import sys

sys.path.insert(0, str(Path(__file__).resolve().parents[1] / "trpg-table"))

import events as e  # noqa: E402

type Choice = Mapping[str, str | int]

# Two choices that roll different abilities inside basic's ranges: a gain and
# a danger of 1 to 2, a hit point change of -10 to 0, a difficulty of 5 to 30.
DOOR: Choice = {"text": "문을 부순다", "ability": "str", "dc": 12, "gain": 1, "hp_delta": -2, "danger": 1}
LOCK: Choice = {"text": "자물쇠를 딴다", "ability": "dex", "dc": 14, "gain": 2, "hp_delta": -1, "danger": 2,
                "item": "열쇠"}
CHOICES: tuple[Choice, ...] = (DOOR, LOCK)
NARRATION, SITUATION = "지하 감옥", "잠긴 문"
# The story of an ended campaign, as the narrator answers it once the end is decided.
EPILOGUE = {"narration": "문이 열렸다", "epilogue": "둘은 감옥을 빠져나갔다"}


def written(narration: str = NARRATION, situation: str = SITUATION,
            options: tuple[Choice, ...] = CHOICES) -> dict[str, object]:
    """A scene as the narrator answers it."""
    return {"narration": narration, "situation": situation, "options": [dict(option) for option in options]}


def option(fields: Choice) -> e.Option:
    """A choice as the log keeps it."""
    item = fields.get("item")
    return e.Option(str(fields["text"]), str(fields["ability"]), int(fields["dc"]), int(fields["gain"]),
                    int(fields["hp_delta"]), int(fields["danger"]), None if item is None else str(item))


def scene(round_no: int, at: float, narration: str = NARRATION, situation: str = SITUATION,
          options: tuple[Choice, ...] = CHOICES) -> e.SceneNarrated:
    """A scene as the log keeps it."""
    return e.SceneNarrated(round_no, narration, situation, tuple(option(fields) for fields in options), at)
