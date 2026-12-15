"""Where the station resumes a reading, and when a block makes way for a song (RFC #59600 §2.1-2.3).

The bookmark is computed from what actually aired. Nothing here touches the
database or the clock; the air engine passes the recorded plays in.
"""
from __future__ import annotations

from dataclasses import dataclass, field
from enum import StrEnum
import hashlib
import secrets
from typing import TYPE_CHECKING, assert_never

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
# A preface cut off by a pause, stop or restart is said again. A failed one is not retried.
PREFACE_HEARD = frozenset({ReadingEnd.FINISHED, ReadingEnd.SKIPPED, ReadingEnd.FAILED})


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
    # Airtime the cue needs from the moment it starts: a preface and its body, or a body alone.
    # A body that no longer fits after its preface waits; the preface is said again next time.
    unit_seconds: float


@dataclass(frozen=True, slots=True)
class PreparedReading:
    """An off-queue hint for receivers. The boundary recomputes the cue and keeps the ID only if it matches."""
    after: str
    boundary: float
    programme: str
    cue: ReadingCue
    segment_id: str = field(default_factory=lambda: secrets.token_hex(32))


def _bookmark(books: tuple[Book, ...], bodies: tuple[ReadingPlay, ...]) -> tuple[int, int, bool]:
    """(list index, body position, whether the book opens afresh) of the next body piece."""
    if not bodies:
        return 0, 0, True
    last = bodies[0]
    index = next((i for i, b in enumerate(books) if b.id == last.book_id), None)
    if index is None:
        # The book left the list. The book now in its place comes next.
        return (last.list_position if last.list_position < len(books) else 0), 0, True
    book = books[index]
    position = last.position
    if (edition(book) != last.edition or position >= len(book.pieces)
            or book.pieces[position].sha256 != last.sha256):
        return index, 0, True
    failed_twice = (last.end is ReadingEnd.FAILED and len(bodies) > 1
                    and bodies[1].end is ReadingEnd.FAILED
                    and (bodies[1].book_id, bodies[1].edition, bodies[1].position)
                    == (last.book_id, last.edition, last.position))
    if last.end in READ_ENDS or failed_twice:
        position += 1
    if position >= len(book.pieces):
        # The next book, or this one again when it is the only one.
        return (index + 1) % len(books), 0, True
    return index, position, False


def next_cue(books: tuple[Book, ...], bodies: tuple[ReadingPlay, ...],
             previous: ReadingPlay | None) -> ReadingCue | None:
    """Choose the next recording.

    `bodies` holds this channel's latest body plays, newest first (two are enough).
    `previous` is the reading play of the segment that aired just before, if it
    belonged to the current programme; anything else opens a new unit.
    """
    if not books:
        return None
    index, position, opens = _bookmark(books, bodies)
    book = books[index]
    body = book.pieces[position]
    ed = edition(book)
    if previous is not None and (previous.book_id, previous.edition) == (book.id, ed):
        if previous.role is ReadingRole.BODY:
            if not opens:
                return ReadingCue(book, index, ReadingRole.BODY, body, ed, position, body.seconds)
        elif previous.end is None or previous.end in PREFACE_HEARD:
            # The preface that just aired opened this unit.
            return ReadingCue(book, index, ReadingRole.BODY, body, ed, position, body.seconds)
    role, preface = (ReadingRole.INTRO, book.intro) if position == 0 else (ReadingRole.RESUME, book.resume)
    return ReadingCue(book, index, role, preface, ed, position, preface.seconds + body.seconds)


@dataclass(frozen=True, slots=True)
class BlockBody:
    """A body piece aired since the block opened, with the airtime it was given."""
    play: ReadingPlay
    seconds: float


def block_closed(books: tuple[Book, ...], block: tuple[BlockBody, ...], limit: float) -> bool:
    """A block ends once its finished bodies reach `limit` seconds, or with a book's last piece.

    `block` is oldest first. Only bodies count; a piece cut off and read again
    counts once, when it finishes.
    """
    read = [b for b in block if b.play.end in READ_ENDS]
    if not read:
        return False
    if sum(b.seconds for b in read if b.play.end is ReadingEnd.FINISHED) >= limit:
        return True
    last = read[-1].play
    book = next((b for b in books if b.id == last.book_id), None)
    return book is not None and edition(book) == last.edition and last.position == len(book.pieces) - 1


def song_words(artist: str, title: str) -> str:
    """The station's one line before the song. It needs no particle chosen by the title's last sound."""
    return f"책을 잠시 덮고 노래 한 곡 듣겠습니다. {artist}의 {title}."


@dataclass(frozen=True, slots=True)
class SongPick:
    """The song that closes this block. Its introduction is being recorded off air."""
    programme: str
    # The block's closing piece and its end. A piece cut off and read again chooses afresh.
    after: str
    boundary: float
    track_id: str
    title: str
    seconds: float
    words: str
    # Songs whose measured introduction left them no room before the next cut.
    passed: frozenset[str] = frozenset()


@dataclass(frozen=True, slots=True)
class SongReady:
    pick: SongPick
    audio_file: str
    # The recorded introduction, measured.
    seconds: float
    segment_id: str = field(default_factory=lambda: secrets.token_hex(32))


@dataclass(frozen=True, slots=True)
class SongMissing:
    """No song closes this block: none fits, or its introduction could not be recorded."""
    programme: str
    after: str


@dataclass(frozen=True, slots=True)
class SongAnnounced:
    """The introduction is on air. Its song follows only if the introduction finishes."""
    pick: SongPick
    segment_id: str


type SongPlan = SongPick | SongReady | SongMissing | SongAnnounced


def plan_origin(plan: SongPlan) -> tuple[str, str]:
    """The programme and the closing piece the plan was made for."""
    match plan:
        case SongPick() | SongMissing():
            return plan.programme, plan.after
        case SongReady() | SongAnnounced():
            return plan.pick.programme, plan.pick.after
        case _:
            assert_never(plan)
