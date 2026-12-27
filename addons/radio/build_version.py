"""Whether this station runs the radio this MASC was built with.

The publisher records which source a package came from. MASC names the radio
source of its own checkout when it starts the worker. Both names come from
scripts/lib/radio-source-id.sh. Nothing here acts on the answer: it is a
reading, not a gate.
"""
from __future__ import annotations

from collections.abc import Mapping
from dataclasses import dataclass
import json
import logging
from pathlib import Path
import re
import time
from typing import Literal

LOG = logging.getLogger("radio.build_version")
RECORD = "source.json"
MASC_SOURCE = "MASC_RADIO_SOURCE"
OBJECT_ID = re.compile(r"[0-9a-f]{40}|[0-9a-f]{64}")
NAMED = re.compile(rf"({OBJECT_ID.pattern})@([0-9]{{1,12}})")
SHORT_COMMIT = 11

Version = Literal["same", "older", "newer", "different", "unknown"]


@dataclass(frozen=True, slots=True)
class Package:
    source: str
    # The last commit that changed the radio. A shallow checkout cannot name it.
    commit: str | None
    changed_at: int | None
    published_at: float

    @classmethod
    def read(cls, root: Path) -> Package | None:
        record = root / RECORD
        try:
            body: object = json.loads(record.read_text(encoding="utf-8"))
            published = record.stat().st_mtime
        except FileNotFoundError:
            return None  # A worker run from a checkout, or published before the record existed.
        except (OSError, ValueError) as exc:
            # A reading must never keep the station from starting.
            LOG.warning("Cannot read which source this radio was published from: %s", exc)
            return None
        # A shallow boundary omits both the commit and its timestamp.
        match body:
            case {"source": str() as source, "commit": None, "changed_at": None} if OBJECT_ID.fullmatch(source):
                return cls(source, None, None, published)
            case {"source": str() as source, "commit": str() as commit, "changed_at": int() as at} if (
                OBJECT_ID.fullmatch(source) and OBJECT_ID.fullmatch(commit) and len(source) == len(commit)
                and not isinstance(at, bool) and at >= 0
            ):
                return cls(source, commit, at, published)
        LOG.warning("Invalid radio publication record in %s", record)
        return None


def compare(package: Package | None, masc: str | None) -> Version:
    named = NAMED.fullmatch(masc or "")
    if package is None or named is None:
        return "unknown"
    if package.source == named[1]:
        return "same"
    if package.changed_at is None:
        return "different"
    # Main only moves forward: a MASC built after this package's last change
    # holds that change, so what differs came later.
    return "older" if package.changed_at <= int(named[2]) else "newer"


def readings(root: Path, environ: Mapping[str, str]) -> dict[str, str]:
    package = Package.read(root)
    found: dict[str, str] = {"radio_version": compare(package, environ.get(MASC_SOURCE))}
    if package is not None:
        found["radio_published"] = time.strftime("%Y-%m-%d %H:%M", time.localtime(package.published_at))
        if package.commit is not None:
            found["radio_commit"] = package.commit[:SHORT_COMMIT]
    return found
