#!/usr/bin/env python3
"""Write the OCaml list of diagram fence names from dashboard/src/lib/diagram-fence-tags.json.

That JSON is the one list of fence names Pele draws as a diagram. The dashboard
imports it, and lib/diagram_fence/dune runs this script so OCaml reads the same
names. A name that is empty, not lowercase, repeated or outside [a-z0-9_-]
stops the build: every reader compares a trimmed, lowercased fence name, so
such a name could never match.
"""
from __future__ import annotations

from pathlib import Path
import json
import re
import sys

NAME = re.compile(r"[a-z0-9][a-z0-9_-]*")


def names_of(data: object) -> tuple[str, ...] | str:
    if not isinstance(data, list) or not data:
        return "the file must hold a non-empty JSON array of names"
    names: list[str] = []
    for item in data:
        if not isinstance(item, str) or NAME.fullmatch(item) is None:
            return f"{item!r} is not a lowercase fence name of [a-z0-9_-]"
        if item in names:
            return f"{item!r} appears twice"
        names.append(item)
    return tuple(names)


def main(argv: list[str]) -> int:
    if len(argv) != 2:
        print("usage: diagram-fence-tags-ml.py <diagram-fence-tags.json>", file=sys.stderr)
        return 2
    source = Path(argv[1])
    parsed = names_of(json.loads(source.read_text(encoding="utf-8")))
    if isinstance(parsed, str):
        print(f"{source}: {parsed}", file=sys.stderr)
        return 1
    # NAME admits no quote or backslash, so each name is a plain OCaml literal.
    print("let names = [")
    for name in parsed:
        print(f'  "{name}";')
    print("]")
    return 0


if __name__ == "__main__":
    sys.exit(main(sys.argv))
