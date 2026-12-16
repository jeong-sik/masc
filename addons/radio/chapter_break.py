"""What airs between two chapters of a reading (RFC #60115 §3).

A chapter's last piece is followed by an ad, the channel signal's first eight
bars, the song's introduction and the song. How far a break has come is read
from the playout history, so a restart answers the same question the same way.
Nothing here touches the database or the clock.
"""
from __future__ import annotations

from collections.abc import Iterable
from dataclasses import dataclass
from enum import StrEnum
from typing import TYPE_CHECKING

from models import PlayPurpose, SegmentKind

if TYPE_CHECKING:
    from programme_music import Cue
    from reading_clock import SongReady
    from station_breaks import StationClip

SIGNAL_BARS = 8
BEATS_PER_BAR = 4


class BreakPart(StrEnum):
    """The earliest part of the break that may still start. A part is never repeated or gone back to."""
    AD = "ad"
    SIGNAL = "signal"
    SONG = "song"


@dataclass(frozen=True, slots=True)
class AiredSegment:
    """A segment that started after the chapter's last piece."""
    kind: SegmentKind
    speaker: str | None
    ends_at: float
    category: str | None
    purpose: str | None


@dataclass(frozen=True, slots=True)
class ChapterBreak:
    # The chapter's last piece, as it aired.
    after: str
    part: BreakPart
    # An introduction recorded later than this does not air: the end of the
    # chapter, or of the ad that covered the recording.
    song_deadline: float


@dataclass(frozen=True, slots=True)
class ChapterAd:
    clip: StationClip


@dataclass(frozen=True, slots=True)
class ChapterSignal:
    cue: Cue
    seconds: float


type BreakStep = ChapterAd | ChapterSignal | SongReady


@dataclass(frozen=True, slots=True)
class PreparedStep:
    """An off-queue hint for receivers. The boundary decides again and keeps the ID only for the same step."""
    after: str
    boundary: float
    programme: str
    step: BreakStep
    segment_id: str


def signal_seconds(cue: Cue, beat: float) -> float:
    """The signal's first eight bars in 4/4, or the whole recording if it is shorter."""
    return min(cue.seconds, SIGNAL_BARS * BEATS_PER_BAR * beat)


def open_break(after: str, ended: float, aired: Iterable[AiredSegment]) -> ChapterBreak | None:
    """The break that follows the chapter's last piece, or None once its song or anyone else took the air.

    `aired` holds what started after that piece, in playout order. An hourly ad
    or campaign counts as the break's ad. A notice fills time and changes nothing.
    """
    part, deadline = BreakPart.AD, ended
    for segment in aired:
        if segment.kind is SegmentKind.TRACK or segment.speaker != "station":
            return None
        if segment.category in ("ad", "campaign"):
            deadline = max(deadline, segment.ends_at)
            if part is BreakPart.AD:
                part = BreakPart.SIGNAL
        elif segment.category == "signal" and segment.purpose == PlayPurpose.READING_BREAK:
            part = BreakPart.SONG
    return ChapterBreak(after, part, deadline)
