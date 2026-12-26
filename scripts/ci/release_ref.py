"""Read the version checked by a candidate dispatch and its publication."""
from __future__ import annotations

import re
import sys

VERSION = r"v[0-9]+\.[0-9]+\.[0-9]+"
BRANCH = re.compile(rf"refs/heads/release/({VERSION})(?:-rc[1-9][0-9]*)?")
TAG = re.compile(rf"refs/tags/({VERSION})")


def version_tag(ref: str) -> str:
    match = BRANCH.fullmatch(ref) or TAG.fullmatch(ref)
    if match is None:
        raise ValueError(f"Expected release/vX.Y.Z, release/vX.Y.Z-rcN or a version tag, got {ref!r}")
    return match[1]


if __name__ == "__main__":
    try:
        print(version_tag(sys.argv[1]))
    except (IndexError, ValueError) as error:
        raise SystemExit(f"Invalid candidate ref: {error}") from error
