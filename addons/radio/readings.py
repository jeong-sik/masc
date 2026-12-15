"""Pre-recorded readings of public-domain books.

The station reads only books whose copyright has ended in Korea, the
station's country. A book that cannot prove it is refused as a whole; the
other books still load. Nothing here renders speech: every piece was recorded
once by scripts/prepare-radio-readings.py and is replayed from its master.
"""

from __future__ import annotations

from dataclasses import dataclass
from enum import StrEnum
import hashlib
import json
import math
from pathlib import Path
import re
import shutil
from typing import assert_never

from models import https_url, plain, read_private_file, slug, spoken
from spot_mix import Measured, ProbeUnavailable, Unreadable, probe_audio
from voice import MAX_MP3_BYTES, _atomic_write_mp3, voice_stamp

INDEX_NAME = "readings.json"
STAGED_INDEX_NAME = "readings.next.json"
MASTERS_DIR = "readings"
READINGS_VERSION = 1

# The public receiver prefetches a file only up to 2 MiB (voice_buffer.py).
# At the 128 kbps the recorder requests, that is 131 seconds of audio.
PIECE_MAX_SECONDS = 120.0
# RFC 5: every recorded text passes spoken(), when recorded and when loaded. Body
# pieces allow 950 characters; a book's intro and resume lines keep the station
# notice limit, so they never run long enough to need recording twice.
PIECE_TEXT_MAX_CHARS = 950
NOTICE_TEXT_MAX_CHARS = 480
DURATION_TOLERANCE_SECONDS = 0.05

# Korean copyright: authors who died by 1962 lost protection in 2012 under the
# 50-year term. The 70-year term from 2013-07-01 does not revive them
# (Copyright Act addendum, article 2). Later deaths are protected for 70 years
# after the year of death.
LAST_DEATH_YEAR_UNDER_OLD_TERM = 1962
PROTECTION_YEARS = 70

_SHA256_RE = re.compile(r"[a-f0-9]{64}")
_BOOK_KEYS = frozenset({
    "id", "title", "author", "author_died", "source_url", "translation", "intro", "resume", "pieces",
})
_PIECE_KEYS = frozenset({"sha256", "seconds", "text"})


class Translation(StrEnum):
    """Who put the words into the language the station reads them in."""

    STATION = "station"


class RefusalReason(StrEnum):
    INVALID_ENTRY = "invalid_entry"
    DUPLICATE_BOOK = "duplicate_book"
    MISSING_DEATH_YEAR = "missing_death_year"
    STILL_PROTECTED = "still_protected"
    THIRD_PARTY_TRANSLATION = "third_party_translation"
    MISSING_SOURCE = "missing_source"
    PIECE_TOO_LONG = "piece_too_long"
    AUDIO_MISMATCH = "audio_mismatch"
    # The length could not be read this time. The worker measures again; no edit is needed.
    UNMEASURED = "unmeasured"


class BookRefused(ValueError):
    def __init__(self, reason: RefusalReason, detail: str):
        super().__init__(f"{reason.value}: {detail}")
        self.reason = reason


@dataclass(frozen=True, slots=True)
class Piece:
    sha256: str
    seconds: float
    text: str

    @property
    def filename(self) -> str:
        return f"reading-{self.sha256}.mp3"


@dataclass(frozen=True, slots=True)
class Book:
    id: str
    title: str
    author: str
    author_died: int
    source_url: str
    translation: Translation | None
    intro: Piece
    resume: Piece
    pieces: tuple[Piece, ...]

    def recordings(self) -> tuple[Piece, ...]:
        return (self.intro, self.resume, *self.pieces)


@dataclass(frozen=True, slots=True)
class Refusal:
    position: int
    book_id: str | None
    reason: RefusalReason
    detail: str


@dataclass(frozen=True, slots=True)
class Readings:
    books: tuple[Book, ...]
    refused: tuple[Refusal, ...]

    @property
    def library(self) -> frozenset[str]:
        """Playback copies the voice-cache cleanup must keep."""
        return frozenset(p.filename for b in self.books for p in b.recordings())


# The station's Korean voice segments read 7.56 characters per second at the
# slow quarter (909 segments, 2026-12-15), with 1.9 seconds of padding per take.
# 800 characters is then about 108 seconds, so few takes need recording twice.
PIECE_TEXT_LOW_CHARS = 500
PIECE_TEXT_HIGH_CHARS = 800
_SENTENCE_END_RE = re.compile(r"(?:(?<=[.!?。…])|(?<=[.!?。…][\"'”’」』)\]]))\s+|\n\s*\n")
_CLAUSE_END_RE = re.compile(r"(?<=[,，、;:])\s+|\s+")


def _bounded(parts: list[str], high: int) -> list[str]:
    """Join consecutive parts into chunks of at most `high` characters."""
    chunks: list[str] = []
    for part in parts:
        if chunks and len(chunks[-1]) + 1 + len(part) <= high:
            chunks[-1] = f"{chunks[-1]} {part}"
        else:
            chunks.append(part)
    return chunks


def split_pieces(text: str, *, low: int = PIECE_TEXT_LOW_CHARS, high: int = PIECE_TEXT_HIGH_CHARS) -> tuple[str, ...]:
    """Cut a text at sentence ends into pieces of at most `high` characters.

    A sentence longer than `high` is cut at clause marks, then at spaces. A short
    tail joins the piece before it when the two still fit. Nothing joins past
    `high`: a longer piece would need recording twice more often, which costs
    characters, while a short piece costs a few seconds of air.
    """
    if low < 1 or high < low:
        raise ValueError("Piece bounds must satisfy 1 <= low <= high")
    sentences: list[str] = []
    for sentence in (s.strip() for s in _SENTENCE_END_RE.split(text)):
        if not sentence:
            continue
        flat = re.sub(r"\s+", " ", sentence)
        if len(flat) <= high:
            sentences.append(flat)
            continue
        words = [w for w in _CLAUSE_END_RE.split(flat) if w]
        if any(len(w) > high for w in words):
            raise ValueError(f"A single word is longer than {high} characters")
        sentences.extend(_bounded(words, high))
    pieces = _bounded(sentences, high)
    if len(pieces) > 1 and len(pieces[-1]) < low and len(pieces[-2]) + 1 + len(pieces[-1]) <= high:
        pieces[-2:] = [f"{pieces[-2]} {pieces[-1]}"]
    return tuple(pieces)


def copyright_ended(author_died: int, year: int) -> bool:
    """True when every work of an author who died in `author_died` is free in `year`."""
    return author_died <= LAST_DEATH_YEAR_UNDER_OLD_TERM or author_died + PROTECTION_YEARS < year


def check_rights(row: dict, year: int) -> None:
    """Refuse a book whose metadata cannot show its text is free to broadcast.

    The recorder runs this before spending characters, the loader again on every load.
    """
    died = row.get("author_died")
    if type(died) is not int:
        raise BookRefused(RefusalReason.MISSING_DEATH_YEAR, "author_died must be a year")
    if not copyright_ended(died, year):
        raise BookRefused(RefusalReason.STILL_PROTECTED, f"an author who died in {died} is protected in {year}")
    translation = row.get("translation")
    if translation is not None and translation != Translation.STATION.value:
        raise BookRefused(RefusalReason.THIRD_PARTY_TRANSLATION,
                          "only the original text or the station's own translation can be read")
    source = row.get("source_url")
    try:
        if not isinstance(source, str):
            raise ValueError("missing source")
        https_url(source)
    except ValueError:
        raise BookRefused(RefusalReason.MISSING_SOURCE, "source_url must name the original text") from None


def check_names(row: dict) -> tuple[str, str, str]:
    """The id, title and author a book is listed under, or a refusal."""
    book_id, title, author = row.get("id"), row.get("title"), row.get("author")
    try:
        if not (isinstance(book_id, str) and isinstance(title, str) and isinstance(author, str)):
            raise ValueError("missing name")
        return slug(book_id, "book"), plain(title, 120), plain(author, 80)
    except ValueError:
        raise BookRefused(RefusalReason.INVALID_ENTRY, "a book needs an id, a title and an author") from None


def _measured(master_dir: Path, audio_dir: Path, raw: object, *, max_chars: int, ffmpeg: str | None,
              measurements: dict[str, float] | None) -> Piece:
    if not isinstance(raw, dict) or set(raw) - _PIECE_KEYS or not _PIECE_KEYS <= set(raw):
        raise BookRefused(RefusalReason.INVALID_ENTRY, "a recording needs sha256, seconds and text")
    digest, seconds = raw["sha256"], raw["seconds"]
    if not isinstance(digest, str) or not _SHA256_RE.fullmatch(digest):
        raise BookRefused(RefusalReason.INVALID_ENTRY, "invalid recording digest")
    if type(seconds) not in (int, float) or not 0 < seconds < math.inf:
        raise BookRefused(RefusalReason.INVALID_ENTRY, "invalid recording length")
    if seconds > PIECE_MAX_SECONDS:
        raise BookRefused(RefusalReason.PIECE_TOO_LONG, f"recording {digest} exceeds {PIECE_MAX_SECONDS:.0f}s")
    try:
        text = spoken(raw["text"], max_chars)
    except ValueError as exc:
        raise BookRefused(RefusalReason.INVALID_ENTRY, f"recording {digest}: {exc}") from None
    piece = Piece(digest, float(seconds), text)
    try:
        audio = read_private_file(master_dir / f"{digest}.mp3", max_bytes=MAX_MP3_BYTES)
    except (OSError, ValueError):
        raise BookRefused(RefusalReason.AUDIO_MISMATCH, f"missing master {digest}") from None
    if hashlib.sha256(audio).hexdigest() != digest:
        raise BookRefused(RefusalReason.AUDIO_MISMATCH, f"master {digest} differs from its approval")
    target = audio_dir / piece.filename
    try:
        current = voice_stamp(audio_dir, piece.filename) is not None and read_private_file(
            target, max_bytes=MAX_MP3_BYTES) == audio
    except (OSError, ValueError):
        current = False
    if not current:
        try:
            _atomic_write_mp3(target, audio)
        except OSError:
            raise BookRefused(RefusalReason.AUDIO_MISMATCH, f"cannot install recording {digest}") from None
    # Only a previously measured, content-addressed copy skips the probe.
    length = (measurements or {}).get(piece.filename)
    if not isinstance(length, float) or abs(length - piece.seconds) > DURATION_TOLERANCE_SECONDS:
        match probe_audio(ffmpeg or shutil.which("ffmpeg") or "ffmpeg", target):
            case Measured(seconds):
                length = seconds
            case ProbeUnavailable():
                raise BookRefused(RefusalReason.UNMEASURED, f"recording {digest} could not be measured")
            case Unreadable():
                raise BookRefused(RefusalReason.AUDIO_MISMATCH, f"recording {digest} has no readable length")
            case _ as unreachable:
                assert_never(unreachable)
    if length > PIECE_MAX_SECONDS:
        raise BookRefused(RefusalReason.PIECE_TOO_LONG, f"recording {digest} exceeds {PIECE_MAX_SECONDS:.0f}s")
    if (not math.isfinite(length) or length <= 0
            or abs(length - piece.seconds) > DURATION_TOLERANCE_SECONDS):
        raise BookRefused(RefusalReason.AUDIO_MISMATCH, f"recording {digest} is not {piece.seconds:.2f}s long")
    return Piece(digest, float(length), text)


def _book(row: object, master_dir: Path, audio_dir: Path, *, year: int, ffmpeg: str | None,
          measurements: dict[str, float] | None) -> Book:
    # Every field is required: a missing translation is not a claim that the text is original.
    if not isinstance(row, dict) or set(row) != _BOOK_KEYS:
        raise BookRefused(RefusalReason.INVALID_ENTRY, "unknown or missing book fields")
    check_rights(row, year)
    pieces = row["pieces"]
    if not isinstance(pieces, list) or not pieces:
        raise BookRefused(RefusalReason.INVALID_ENTRY, "a book needs at least one piece")
    book_id, title, author = check_names(row)
    measure = {"ffmpeg": ffmpeg, "measurements": measurements}
    translation = None if row["translation"] is None else Translation(row["translation"])
    return Book(
        book_id, title, author, row["author_died"], row["source_url"], translation,
        _measured(master_dir, audio_dir, row["intro"], max_chars=NOTICE_TEXT_MAX_CHARS, **measure),
        _measured(master_dir, audio_dir, row["resume"], max_chars=NOTICE_TEXT_MAX_CHARS, **measure),
        tuple(_measured(master_dir, audio_dir, p, max_chars=PIECE_TEXT_MAX_CHARS, **measure) for p in pieces),
    )


def load_readings_document(doc: object, data_dir: Path, audio_dir: Path, *, year: int,
                           measurements: dict[str, float] | None = None,
                           ffmpeg: str | None = None) -> Readings:
    """Validate one snapshot. A malformed index raises; a refused book is reported and skipped."""
    if (not isinstance(doc, dict) or set(doc) != {"version", "books"}
            or doc["version"] != READINGS_VERSION or type(doc["version"]) is not int
            or not isinstance(doc["books"], list)):
        raise ValueError(f"Invalid {INDEX_NAME}")
    master_dir = data_dir / MASTERS_DIR
    books: list[Book] = []
    refused: list[Refusal] = []
    for position, row in enumerate(doc["books"]):
        named = row.get("id") if isinstance(row, dict) and isinstance(row.get("id"), str) else None
        try:
            book = _book(row, master_dir, audio_dir, year=year, ffmpeg=ffmpeg, measurements=measurements)
            if any(b.id == book.id for b in books):
                raise BookRefused(RefusalReason.DUPLICATE_BOOK, f"{book.id} appears twice")
        except BookRefused as exc:
            refused.append(Refusal(position, named, exc.reason, str(exc)))
            continue
        books.append(book)
    return Readings(tuple(books), tuple(refused))


def load_readings(data_dir: Path | None, audio_dir: Path, *, year: int,
                  measurements: dict[str, float] | None = None,
                  ffmpeg: str | None = None) -> Readings | None:
    if data_dir is None:
        return None
    try:
        raw = read_private_file(data_dir / INDEX_NAME)
    except FileNotFoundError:
        return None
    return load_readings_document(json.loads(raw), data_dir, audio_dir, year=year,
                                  measurements=measurements, ffmpeg=ffmpeg)
