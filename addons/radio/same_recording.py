"""A host's word that another catalog row is the same recording on another service.

The station never decides sameness from titles, channels or lengths
(#59428). A host who picks a song can name the same recording on Apple Music
or YouTube from radio_search. The station keeps that word for this one pick
and checks only what it can know for certain: the row exists, it is another
service's row, one per service, and its length is within the station's bound.
"""

from __future__ import annotations

from collections.abc import Mapping, Sequence
from dataclasses import dataclass
from enum import StrEnum
from typing import cast

from inputs import Refusal, require_str
from models import TrackSource

# The receiver can switch a song only to these: MusicKit and the YouTube
# embed. Files open only through an operator's [[recordings]] pin.
SERVICES = frozenset({TrackSource.APPLE_MUSIC, TrackSource.YOUTUBE})
MAX_IDS = len(SERVICES)
ID_MAX_LEN = 128


class Refused(StrEnum):
    NOT_IN_CATALOG = "not_in_catalog"
    SAME_AS_PICK = "same_as_pick"
    SOURCE = "source"
    SECOND_OF_SOURCE = "second_of_source"
    LENGTH = "length"


@dataclass(frozen=True, slots=True)
class Take:
    """What the rules read from a catalog row."""
    id: str
    source: str
    seconds: int


@dataclass(frozen=True, slots=True)
class Declaration:
    accepted: tuple[str, ...]
    refused: tuple[tuple[str, Refused], ...]

    def public(self) -> dict[str, list[str] | list[dict[str, str]]]:
        return {"accepted": list(self.accepted),
                "refused": [{"id": tid, "reason": reason.value} for tid, reason in self.refused]}


def take(row: Mapping[str, object]) -> Take:
    """The three fields of a catalog or public track row (tracks.seconds is INTEGER)."""
    tid, source, seconds = row["id"], row["source"], row["seconds"]
    if not (isinstance(tid, str) and isinstance(source, str) and isinstance(seconds, int | float)):
        raise TypeError("Expected a catalog track row with id, source and seconds")
    return Take(tid, source, int(seconds))


def parse_ids(value: object) -> tuple[str, ...]:
    """The host's list as the tool received it: 1 to MAX_IDS distinct strings."""
    if not isinstance(value, list):
        raise Refusal("invalid_input", f"same_recording must list 1 to {MAX_IDS} catalog IDs")
    items = cast(list[object], value)
    if not 1 <= len(items) <= MAX_IDS:
        raise Refusal("invalid_input", f"same_recording must list 1 to {MAX_IDS} catalog IDs")
    ids = tuple(require_str(v, "same_recording", max_len=ID_MAX_LEN) for v in items)
    if len(set(ids)) != len(ids):
        raise Refusal("invalid_input", "same_recording must not repeat an ID")
    return ids


def check(pick: Take, ids: Sequence[str], catalog: Mapping[str, Take], max_seconds: int) -> Declaration:
    """Accept each ID in order unless a rule refuses it. The pick holds its own service."""
    accepted: list[str] = []
    refused: list[tuple[str, Refused]] = []
    taken = {pick.source}
    for tid in ids:
        row = catalog.get(tid)
        if row is None:
            reason = Refused.NOT_IN_CATALOG
        elif tid == pick.id:
            reason = Refused.SAME_AS_PICK
        elif row.source not in SERVICES:
            reason = Refused.SOURCE
        elif row.source in taken:
            reason = Refused.SECOND_OF_SOURCE
        elif abs(row.seconds - pick.seconds) > max_seconds:
            reason = Refused.LENGTH
        else:
            taken.add(row.source)
            accepted.append(tid)
            continue
        refused.append((tid, reason))
    return Declaration(tuple(accepted), tuple(refused))
