#!/usr/bin/env python3
"""Ask the local model for every chapter's song without airing anything (RFC #60115 §6).

The station's state is copied first, so the running station's database is
only read. The reading list is loaded the way the station loads it, so the
chapters are the ones it would read. Chapters are asked one after another,
each twice: once with the candidates in the station's order and once with the
back half of the list moved to the front, so every song gets a new number.
The candidates are the songs a presenter played to the end on the
channel in the last seven days, minus embeds marked unavailable and, when the
station limits repeats, minus songs the repeat rule or a scheduled play holds
back. Under that rule the song picked in the station's order for one chapter,
and every upload of the same song, also leaves the list for the chapters after
it, as it would once aired. A run whose list runs out before its last chapter stops: on air that
chapter would ask no one.

The station's own list can differ: it also drops songs held by scripts under
review and songs that do not fit before the next hourly spot, and it resolves
station clips recorded before an upgrade to the original song.

A chapter agrees when both orders pick the same song; another upload of it,
by the station's own same-song rule, counts as the same song. A model that
reads the songs agrees; one that picks a place in the list does not, even
though every number it gives is in the list. A chapter offered one song has
no second order, so it never agrees.

Prints one JSON line per chapter, then a summary judged against the switch-on
bar: no refused book, every question answered within the model's timeout, and
at most one chapter that does not agree. A number outside the list and a
broken reply leave a chapter without agreement, and a run of one chapter never
passes. The bar is written for the whole list; a run limited with --book is
judged the same way. An operator still
reads the picks and approves them. Exits 1 when the bar is not met and 2 when
the run could not start.
"""

import argparse
import asyncio
from contextlib import closing
from dataclasses import dataclass
from datetime import datetime
import json
from pathlib import Path
import sqlite3
import sys
import tempfile
import time

ADDONS_DIR = Path(__file__).resolve().parents[1] / "addons"
# The radio modules first, then the add-on protocol they import.
for p in (str(ADDONS_DIR), str(ADDONS_DIR / "radio")):
    if p not in sys.path:
        sys.path.insert(0, p)
from models import READING_SONG_KEYS, ReadingSongModel, StationConfig, read_private_file  # noqa: E402
from reading_clock import READING_SONG_LOOKBACK_SECONDS  # noqa: E402
from reading_song_model import (  # noqa: E402
    Answer, Candidate, Miss, Missed, Picked, ask, candidates, chapter_text, outcome, prompt,
)
from readings import Book, load_readings_document  # noqa: E402
from song_rotation import expand, used_in_rotation  # noqa: E402
from store import RadioStore  # noqa: E402

DB_NAME = "radio.sqlite3"
# RFC #60115 §6: 16 of the 17 chapters must pick the same song in both orders.
DISAGREEMENTS_ALLOWED = 1
# Misses where the model gave no answer at all, as against an answer outside the list.
UNANSWERED = frozenset({Miss.REFUSED, Miss.TIMEOUT, Miss.UNAVAILABLE})


def model_from(station: StationConfig, args: argparse.Namespace) -> ReadingSongModel:
    """The station's model, with any key given on the command line in its place."""
    keys: dict[str, object] = {}
    if station.reading_song is not None:
        song = station.reading_song
        keys = dict(zip(READING_SONG_KEYS, (song.model, song.url, song.timeout_seconds, song.context_tokens)))
    flags = (args.model, args.url, args.timeout_seconds, args.context_tokens)
    keys.update({key: value for key, value in zip(READING_SONG_KEYS, flags) if value is not None})
    model = ReadingSongModel.parse(keys)
    if model is None:
        raise ValueError("Name the model with --model, --url, --timeout-seconds and --context-tokens, "
                         "or in station.toml")
    return model


def copy_state(state_dir: Path, into: Path) -> RadioStore:
    """A private copy of the station's database. Opening a store migrates it, so never open the original."""
    source = state_dir / DB_NAME
    if not source.is_file():
        raise ValueError(f"{source} does not exist")
    with closing(sqlite3.connect(f"{source.resolve().as_uri()}?mode=ro", uri=True)) as live, \
            closing(sqlite3.connect(into / DB_NAME)) as copy:
        live.backup(copy)
    return RadioStore(into)


@dataclass(frozen=True, slots=True)
class Agreed:
    """Both orders named the same song."""

    listed: Picked
    turned: Picked


@dataclass(frozen=True, slots=True)
class NotAgreed:
    """The orders named different songs, one of them gave no pick, or only one song was offered."""

    listed: Answer
    turned: Answer


type Chapter = Agreed | NotAgreed


def turned(tracks: list[dict], songs: tuple[Candidate, ...], excluded: set[str]) -> tuple[Candidate, ...]:
    """The same songs with the back half of the list first, numbered again: every song of two or more moves."""
    by_id = {track["id"]: track for track in tracks}
    order = [by_id[song.track_id] for song in songs]
    half = (len(order) + 1) // 2
    return candidates(order[half:] + order[:half], excluded)


def compare(store: RadioStore, station: StationConfig, songs_offered: int,
            listed: Answer, other: Answer) -> Chapter:
    if (songs_offered > 1 and isinstance(listed, Picked) and isinstance(other, Picked)
            and other.song.track_id in expand(store, station, {listed.song.track_id}, set()).catalog):
        return Agreed(listed, other)
    return NotAgreed(listed, other)


def held_back(store: RadioStore, station: StationConfig, channel: str, now: float) -> set[str]:
    excluded = set(station.unavailable_youtube_embeds)
    if station.limits_song_repeats:
        excluded.update(used_in_rotation(store, station, None, channel, now, reserved=set()).catalog)
    return excluded


def answer_line(answer: Answer) -> dict:
    song = answer.song if isinstance(answer, Picked) else None
    return {
        "outcome": outcome(answer),
        "pick": None if song is None else {"label": song.label, "track_id": song.track_id,
                                           "artist": song.artist, "title": song.title},
        "why": answer.why, "prompt_tokens": answer.prompt_tokens, "latency_ms": answer.latency_ms,
        "status": answer.status if isinstance(answer, Missed) else None,
    }


def chapter_line(book: Book, index: int, songs_offered: int, chapter: Chapter) -> dict:
    return {
        "book": book.id, "title": book.title, "chapter": index + 1,
        "pieces": len(book.chapter_pieces(index)), "chapter_chars": len(chapter_text(book, index)),
        "candidates": songs_offered, "agreed": isinstance(chapter, Agreed),
        "listed": answer_line(chapter.listed), "turned": answer_line(chapter.turned),
    }


def summary(chapters: list[Chapter], refused_books: int, timeout_seconds: int) -> dict:
    answers = [a for c in chapters for a in (c.listed, c.turned)]
    answered = sum(1 for a in answers if not (isinstance(a, Missed) and a.miss in UNANSWERED))
    agreed = sum(1 for c in chapters if isinstance(c, Agreed))
    passed = (len(chapters) > DISAGREEMENTS_ALLOWED and refused_books == 0 and answered == len(answers)
              and agreed >= len(chapters) - DISAGREEMENTS_ALLOWED)
    return {
        "summary": True, "refused_books": refused_books, "chapters": len(chapters),
        "questions": len(answers), "answered": answered, "agreed": agreed,
        "slowest_ms": max((a.latency_ms for a in answers), default=None),
        "timeout_seconds": timeout_seconds, "pass": passed,
    }


async def ask_both(model: ReadingSongModel, book: Book, index: int,
                   listed: tuple[Candidate, ...], other: tuple[Candidate, ...]) -> tuple[Answer, Answer]:
    text = chapter_text(book, index)
    first = await ask(model, prompt(book.title, book.author, text, listed), listed, timeout=model.timeout_seconds)
    second = await ask(model, prompt(book.title, book.author, text, other), other, timeout=model.timeout_seconds)
    return first, second


async def run(args: argparse.Namespace) -> int:
    station = StationConfig.load(args.station_config)
    model = model_from(station, args)
    readings_path: Path = args.readings
    doc = json.loads(read_private_file(readings_path))
    now = time.time()
    with tempfile.TemporaryDirectory(prefix="radio-song-dry-run-") as scratch:
        store = copy_state(args.state_dir, Path(scratch))
        try:
            readings = load_readings_document(
                doc, readings_path.parent, store.audio_dir, year=datetime.fromtimestamp(now, station.tz()).year,
                measurements=store.reading_measurements(), ffmpeg=args.ffmpeg,
            )
            for refusal in readings.refused:
                print(json.dumps({"refused": refusal.book_id or refusal.position, "reason": refusal.reason.value,
                                  "detail": refusal.detail}, ensure_ascii=False), file=sys.stderr)
            books = [b for b in readings.books if not args.book or b.id in args.book]
            if args.book and len(books) != len(set(args.book)):
                missing = sorted(set(args.book) - {b.id for b in books})
                raise ValueError(f"No approved book named {', '.join(missing)}")
            tracks = store.hosted_tracks(args.channel, now - READING_SONG_LOOKBACK_SECONDS, now)
            excluded = held_back(store, station, args.channel, now)
            chapters: list[Chapter] = []
            for book in books:
                for index in range(len(book.chapters)):
                    songs = candidates(tracks, excluded)
                    if not songs:
                        raise ValueError(f"No candidate songs left on {args.channel} for {book.id} "
                                         f"chapter {index + 1}")
                    listed, other = await ask_both(model, book, index, songs, turned(tracks, songs, excluded))
                    chapter = compare(store, station, len(songs), listed, other)
                    if isinstance(listed, Picked) and station.limits_song_repeats:
                        excluded.update(expand(store, station, {listed.song.track_id}, set()).catalog)
                    chapters.append(chapter)
                    print(json.dumps(chapter_line(book, index, len(songs), chapter), ensure_ascii=False),
                          flush=True)
        finally:
            store.close()
    # A book left out of a --book run does not count against it.
    refused = 0 if args.book else len(readings.refused)
    result = summary(chapters, refused, model.timeout_seconds)
    print(json.dumps(result, ensure_ascii=False))
    return 0 if result["pass"] else 1


def main() -> int:
    parser = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    parser.add_argument("--readings", type=Path, required=True,
                        help="readings.json or readings.next.json; its masters are read from the same folder")
    parser.add_argument("--state-dir", type=Path, required=True, help="the station's state folder, holding radio.sqlite3")
    parser.add_argument("--station-config", type=Path, required=True, help="station.toml")
    parser.add_argument("--channel", default="main")
    parser.add_argument("--book", action="append", help="ask only this book's chapters; may repeat")
    parser.add_argument("--model")
    parser.add_argument("--url")
    parser.add_argument("--timeout-seconds", type=int)
    parser.add_argument("--context-tokens", type=int)
    parser.add_argument("--ffmpeg")
    args = parser.parse_args()
    try:
        return asyncio.run(run(args))
    except (OSError, ValueError, sqlite3.Error) as exc:
        print(f"radio-reading-song-dry-run: {exc}", file=sys.stderr)
        return 2


if __name__ == "__main__":
    sys.exit(main())
