"""The Patchbay patch the trpg-table installer writes, and how to tell it from someone's edit.

One cable per player, from the package's `scene` output to that Keeper's
inbox. A patch whose every cable has that shape is this module's, and a new
plan may replace it. Anything else in the file is an edit, and it is left
alone: whether the operator turned the patch off is one such thing.
"""
from __future__ import annotations

import tomllib

INSTALLATION = "trpg-table"
OUTPUT = "scene"
PATCH_NAME = "TRPG table"
CABLE_KEYS = {"id", "from", "to", "wake", "when", "exclude_actor"}


def scene_jack(run_id: str) -> str:
    return f"addon:{run_id}/{INSTALLATION}.out.{OUTPUT}"


def keeper_of(jack: str) -> str | None:
    """The Keeper a Keeper inbox jack names, or None when it names none."""
    if jack.startswith("keeper:") and jack.endswith(".in.inbox"):
        return jack[len("keeper:"):-len(".in.inbox")]
    return None


def patch_text(run_id: str, players: list[str], enabled: bool = True) -> str:
    """The patch that wakes every player when a scene is narrated."""
    flag = "true" if enabled else "false"
    cables = "".join(f'\n[[cables]]\nid = "{OUTPUT}-to-{player}"\nfrom = "{scene_jack(run_id)}"\n'
                     f'to = "keeper:{player}.in.inbox"\nwake = "now"\nwhen = "any"\nexclude_actor = false\n'
                     for player in players)
    return f'[patch]\nname = "{PATCH_NAME}"\nenabled = {flag}\n{cables}'


def is_own_patch(text: str, run_id: str) -> bool:
    """True when every cable is one this module writes for this installation."""
    try:
        parsed = tomllib.loads(text)
    except tomllib.TOMLDecodeError:
        return False
    head, cables = parsed.get("patch"), parsed.get("cables")
    # Anything else in the file, a utilities table for one, is someone's addition.
    if set(parsed) != {"patch", "cables"} or not isinstance(head, dict) or head.get("name") != PATCH_NAME \
            or set(head) - {"name", "enabled"} or not isinstance(cables, list):
        return False
    return all(isinstance(cable, dict) and set(cable) == CABLE_KEYS and cable["from"] == scene_jack(run_id)
               and isinstance(cable["to"], str) and (name := keeper_of(cable["to"])) is not None
               and cable["id"] == f"{OUTPUT}-to-{name}" and cable["wake"] == "now"
               and cable["when"] == "any" and cable["exclude_actor"] is False for cable in cables)


def patch_enabled(text: str) -> bool:
    """Whether the operator left the patch on. An off patch stays off."""
    return tomllib.loads(text)["patch"].get("enabled", True) is True
