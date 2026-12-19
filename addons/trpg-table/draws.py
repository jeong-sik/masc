"""Asking the host for the picture of a scene (pictures.py holds what one is).

A request names the package's `draw` output and carries no schema of its
own: every picture is read by schemas/draw.json. The prompt is filled once,
as the worker starts, from the grid and the limits of pictures.py."""
from __future__ import annotations

import json
import re

from pictures import GRID_HEIGHT, GRID_WIDTH, MOST_POINTS, MOST_SHAPES, OUTPUT
from records import LogError
from table import PictureAsk, Table

# What prompts/draw.md leaves to the package, each by the token that stands for it.
TOKENS = {"{{width}}": GRID_WIDTH, "{{height}}": GRID_HEIGHT, "{{last_x}}": GRID_WIDTH - 1,
          "{{last_y}}": GRID_HEIGHT - 1, "{{shapes}}": MOST_SHAPES, "{{points}}": MOST_POINTS}
TOKEN = re.compile("|".join(re.escape(token) for token in TOKENS))


def prompt_of(source: str) -> str:
    """The draw prompt with every token filled, once the source names each of
    them and no other. Any other source is an error as the worker starts."""
    for token in TOKENS:
        if token not in source:
            raise LogError(f"the draw prompt names no {token}")
    if "{{" in TOKEN.sub("", source) or "}}" in TOKEN.sub("", source):
        raise LogError("the draw prompt has a token that stands for nothing")
    return TOKEN.sub(lambda match: str(TOKENS[match.group(0)]), source)


def scene_of(table: Table, ask: PictureAsk) -> dict[str, object]:
    """What the model reads to draw [ask]: the campaign's premise and theme,
    and the scene or the epilogue of that round as it was told."""
    told = table.told
    if told is not None and told.round_no == ask.round_no:
        return {"premise": table.premise, "theme": table.theme,
                "scene": {"round": ask.round_no, "narration": told.narration, "epilogue": told.epilogue}}
    scene = table.scene_of(ask.round_no)
    if scene is None:
        raise LogError(f"a picture of round {ask.round_no} was asked and no scene of it was told")
    return {"premise": table.premise, "theme": table.theme,
            "scene": {"round": ask.round_no, "narration": scene.narration, "situation": scene.situation}}


def request(table: Table, ask: PictureAsk, prompt: str) -> dict[str, object]:
    """The host request for the picture [ask]."""
    return {"kind": "exact_output", "request_id": ask.request_id, "output": OUTPUT, "system": prompt,
            "messages": [{"role": "user", "text": json.dumps(scene_of(table, ask), ensure_ascii=False,
                                                             sort_keys=True, separators=(",", ":"))}]}
