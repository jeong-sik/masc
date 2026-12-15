"""Where the station resumes a reading (RFC #59600 §2.2).

The bookmark is computed from what actually aired. Nothing here touches the
database or the clock; the air engine passes the recorded plays in.
"""
from __future__ import annotations

from dataclasses import dataclass, field
from enum import StrEnum
import hashlib
import secrets
from typing import TYPE_CHECKING

if TYPE_CHECKING:
    from readings import Book, Piece


class ReadingRole(StrEnum):
    INTRO = "intro"
    RESUME = "resume"
    BODY = "body"


class ReadingEnd(StrEnum):
    FINISHED = "finished"
    # The operator chose to pass this piece. It counts as read.
    SKIPPED = "skipped"
    # The slot ended, the programme changed, or the operator paused or stopped.
    CUT = "cut"
    FAILED = "failed"
    # The worker stopped while the piece was on air.
    INTERRUPTED = "interrupted"
    # The book left the approved list while the piece was on air.
    WITHDRAWN = "withdrawn"


READ_ENDS = frozenset({ReadingEnd.FINISHED, ReadingEnd.SKIPPED})


def edition(book: Book) -> str:
    """The same body recordings in the same order are the same edition."""
    return hashlib.sha256("\n".join(p.sha256 for p in book.pieces).encode()).hexdigest()


@dataclass(frozen=True, slots=True)
class ReadingPlay:
    segment_id: str
    book_id: str
    role: ReadingRole
    sha256: str
    edition: str
    position: int
    list_position: int
    end: ReadingEnd | None


@dataclass(frozen=True, slots=True)
class ReadingCue:
    """The next recording to air and the unit it opens."""
    book: Book
    list_position: int
    role: ReadingRole
    piece: Piece
    edition: str
    # The body position this unit reads. A preface carries the position it introduces.
    position: int
    # A preface airs only if the body piece after it fits as well.
    unit_seconds: float


@dataclass(frozen=True, slots=True)
class PreparedReading:
    """An off-queue hint for receivers. The boundary recomputes the cue and keeps the ID only if it matches."""
    after: str
    boundary: float
    programme: str
    cue: ReadingCue
    segment_id: str = field(default_factory=lambda: secrets.token_hex(32))


def _bookmark(books: tuple[Book, ...], bodies: tuple[ReadingPlay, ...]) -> tuple[int, int]:
    """(list index, body position) of the next body piece."""
    if not bodies:
        return 0, 0
    last = bodies[0]
    index = next((i for i, b in enumerate(books) if b.id == last.book_id), None)
    if index is None:
        # The book left the list. The book now in its place comes next.
        return (last.list_position if last.list_position < len(books) else 0), 0
    book = books[index]
    position = last.position
    if (edition(book) != last.edition or position >= len(book.pieces)
            or book.pieces[position].sha256 != last.sha256):
        return index, 0
    failed_twice = (last.end is ReadingEnd.FAILED and len(bodies) > 1
                    and bodies[1].end is ReadingEnd.FAILED
                    and (bodies[1].book_id, bodies[1].edition, bodies[1].position)
                    == (last.book_id, last.edition, last.position))
    if last.end in READ_ENDS or failed_twice:
        position += 1
    if position >= len(book.pieces):
        return (index + 1) % len(books), 0
    return index, position


def next_cue(books: tuple[Book, ...], bodies: tuple[ReadingPlay, ...],
             previous: ReadingPlay | None) -> ReadingCue | None:
    """Choose the next recording.

    `bodies` holds this channel's latest body plays, newest first (two are enough).
    `previous` is the reading play of the segment that aired just before, if it
    belonged to the current programme; anything else opens a new unit.
    """
    if not books:
        return None
    index, position = _bookmark(books, bodies)
    book = books[index]
    body = book.pieces[position]
    ed = edition(book)
    # Returning to the first piece after the last one opens the book again.
    wrapped = position == 0 and previous is not None and previous.role is ReadingRole.BODY and previous.position != 0
    # A new edition starts the book over, with its introduction.
    continuing = previous is not None and (previous.book_id, previous.edition) == (book.id, ed) and not wrapped
    if continuing:
        return ReadingCue(book, index, ReadingRole.BODY, body, ed, position, body.seconds)
    role, preface = (ReadingRole.INTRO, book.intro) if position == 0 else (ReadingRole.RESUME, book.resume)
    return ReadingCue(book, index, role, preface, ed, position, preface.seconds + body.seconds)
