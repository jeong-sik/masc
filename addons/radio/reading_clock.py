"""Where the station resumes a reading, and when a chapter makes way for a song.

RFC #59600 §2.2-2.3 and RFC #60115 §2.2, §2.4.

The bookmark is computed from what actually aired. Nothing here touches the
database or the clock; the air engine passes the recorded plays in.
"""
from __future__ import annotations

from dataclasses import dataclass, field
from enum import StrEnum
import hashlib
import secrets
from typing import TYPE_CHECKING, assert_never

from models import speech_label, spoken

if TYPE_CHECKING:
    from readings import Book, Piece

# The song's one-line introduction: about 60 characters for a long title.
READING_SONG_WORDS_MAX = 160
# A chapter's song is one a presenter played to the end on the channel within this window.
READING_SONG_LOOKBACK_SECONDS = 7 * 24 * 3600


class ReadingRole(StrEnum):
    INTRO = "intro"
    RESUME = "resume"
    # A chapter's opening line: "<author>의 「<title>」, 둘째 장입니다."
    CHAPTER = "chapter"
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


def opening_at(book: Book, position: int) -> Piece | None:
    """The opening line of the chapter that starts at body `position`, if one does."""
    return next((c.opening for c in book.chapters if c.start == position), None)


def ends_chapter(book: Book, position: int) -> bool:
    """Body `position` is the last of its chapter. A book's last piece ends its last chapter."""
    return position == len(book.pieces) - 1 or opening_at(book, position + 1) is not None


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
    edition: str
    # The body position this unit reads. A preface carries the position it introduces.
    position: int
    # What the unit airs from this cue on, in order: its prefaces, then the body.
    # A body that no longer fits after its preface waits; the preface is said again next time.
    unit: tuple[Piece, ...]

    @property
    def piece(self) -> Piece:
        """The recording this cue airs."""
        return self.unit[0]

    @property
    def unit_seconds(self) -> float:
        """Airtime the cue needs from the moment it starts."""
        return sum(p.seconds for p in self.unit)


@dataclass(frozen=True, slots=True)
class PreparedReading:
    """An off-queue hint for receivers. The boundary recomputes the cue and keeps the ID only if it matches."""
    after: str
    boundary: float
    programme: str
    cue: ReadingCue
    segment_id: str = field(default_factory=lambda: secrets.token_hex(32))


def body_read(newer: ReadingPlay, older: ReadingPlay | None) -> bool:
    """A finished body, an explicit skip or a repeated failure advances the bookmark."""
    if newer.end in READ_ENDS:
        return True
    return (older is not None and newer.end is ReadingEnd.FAILED and older.end is ReadingEnd.FAILED
            and (older.book_id, older.edition, older.position) == (newer.book_id, newer.edition, newer.position))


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
    if body_read(last, bodies[1] if len(bodies) > 1 else None):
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

    A body is introduced by what it needs after `previous` (RFC #60115 §2.2):
    a book's first piece by the book's introduction and then its first chapter's
    opening line, any other chapter's first piece by that chapter's opening line,
    and a piece inside a chapter by the book's resume line. A body that follows
    its own preface, the piece before it in its chapter, or itself cut off needs
    no preface.
    """
    if not books:
        return None
    index, position, opens = _bookmark(books, bodies)
    book = books[index]
    body = book.pieces[position]
    ed = edition(book)
    opening = opening_at(book, position)

    def cue(role: ReadingRole, *prefaces: Piece) -> ReadingCue:
        return ReadingCue(book, index, role, ed, position, (*prefaces, body))

    if previous is not None and (previous.book_id, previous.edition) == (book.id, ed):
        heard = previous.end is None or previous.end in PREFACE_HEARD
        match previous.role:
            case ReadingRole.BODY:
                if not opens:
                    # The same piece again after a cut, or the next one.
                    if opening is None or previous.position == position:
                        return cue(ReadingRole.BODY)
                    return cue(ReadingRole.CHAPTER, opening)
            # A preface introduces the bookmark's position: a body that aired after it would be `previous`.
            case ReadingRole.INTRO:
                if heard:
                    return cue(ReadingRole.BODY) if opening is None else cue(ReadingRole.CHAPTER, opening)
            case ReadingRole.CHAPTER:
                # Only this chapter's own opening introduces it. A list read again can
                # start another chapter here after an earlier one's opening aired.
                if heard and (opening is None or previous.sha256 == opening.sha256):
                    return cue(ReadingRole.BODY)
                if opening is not None:
                    # The introduction, if any, was heard before this opening. Say the opening alone.
                    return cue(ReadingRole.CHAPTER, opening)
            case ReadingRole.RESUME:
                if heard and opening is None:
                    return cue(ReadingRole.BODY)
            case _:
                assert_never(previous.role)
    if position == 0:
        return cue(ReadingRole.INTRO, book.intro, *(() if opening is None else (opening,)))
    if opening is not None:
        return cue(ReadingRole.CHAPTER, opening)
    return cue(ReadingRole.RESUME, book.resume)


def chapter_end(books: tuple[Book, ...], bodies: tuple[ReadingPlay, ...],
                latest: ReadingPlay | None) -> ReadingPlay | None:
    """The piece that ended a chapter, until the next chapter's reading starts (RFC #60115 §2.4).

    `bodies` holds the latest body plays, newest first, and `latest` the latest
    play of any role. A preface after the piece already opened the next unit.
    """
    if not bodies or latest is None:
        return None
    last, older = bodies[0], (bodies[1] if len(bodies) > 1 else None)
    if latest.segment_id != last.segment_id or not body_read(last, older):
        return None
    book = next((b for b in books if b.id == last.book_id), None)
    if book is None or edition(book) != last.edition or not ends_chapter(book, last.position):
        return None
    return last


def song_words(artist: str, title: str) -> str:
    """The station's one line before the song. It needs no particle chosen by the title's last sound."""
    return f"책을 잠시 덮고 노래 한 곡 듣겠습니다. {artist}의 {title}."


def song_credits(track: dict) -> tuple[str, str] | None:
    """The song's display label and its spoken introduction, or None if the catalogue's names cannot be spoken.

    Two artist/title pairs can share a display label when one contains ' - '.
    """
    try:
        words = spoken(song_words(speech_label(track["artist"]), speech_label(track["title"])),
                       READING_SONG_WORDS_MAX)
    except ValueError:
        return None
    return f"{track['artist']} - {track['title']}", words


@dataclass(frozen=True, slots=True)
class SongPick:
    """The song that closes this chapter. Its introduction is being recorded off air."""
    programme: str
    # The chapter's last piece. A piece cut off and read again chooses afresh.
    after: str
    # The start it was measured for: the end of that piece, or an hourly spot it can only follow.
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
    # When the recording was finished. The break takes none finished after its deadline.
    ready_at: float
    segment_id: str = field(default_factory=lambda: secrets.token_hex(32))


@dataclass(frozen=True, slots=True)
class SongMissing:
    """No song closes this chapter: none fits, or its introduction could not be recorded."""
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
