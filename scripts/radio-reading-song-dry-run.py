#!/usr/bin/env python3
"""Ask the local model for every chapter's song without airing anything (RFC #60115 §6).

The station's state is copied first, so the running station's database is
only read. The reading list is loaded the way the station loads it, so the
chapters are the ones it would read. Each chapter is asked once, one after
another, against the same candidates: the songs a presenter played to the end
on the channel in the last seven days, minus songs the repeat rule or a
scheduled play holds back and embeds marked unavailable. On air the list also
loses songs reserved by scripts under review, and a song played after one
chapter leaves the list for the next.

Prints one JSON line per chapter, then a summary judged against the switch-on
bar: every chapter answered within the model's timeout and at most one chapter
picked outside the list. An operator still reads the picks and approves them.
Exits 1 when the bar is not met.
"""

import argparse
import asyncio
from contextlib import closing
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
from reading_song_model import Answer, Candidate, ModelOutcome, ask, candidates, chapter_text, prompt  # noqa: E402
from readings import Book, load_readings_document  # noqa: E402
from song_rotation import used_in_rotation  # noqa: E402
from store import RadioStore  # noqa: E402

DB_NAME = "radio.sqlite3"
# RFC #60115 §6: 16 of the 17 chapters must pick inside the list.
OUTSIDE_PICKS_ALLOWED = 1
UNANSWERED = frozenset({ModelOutcome.TIMEOUT, ModelOutcome.UNAVAILABLE})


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
    with closing(sqlite3.connect(f"file:{source}?mode=ro", uri=True)) as live, \
            closing(sqlite3.connect(into / DB_NAME)) as copy:
        live.backup(copy)
    return RadioStore(into)


def song_list(store: RadioStore, station: StationConfig, channel: str, now: float) -> tuple[Candidate, ...]:
    excluded = set(station.unavailable_youtube_embeds)
    if station.limits_song_repeats:
        excluded.update(used_in_rotation(store, station, None, channel, now, reserved=set()).catalog)
    return candidates(store.hosted_tracks(channel, now - READING_SONG_LOOKBACK_SECONDS, now), excluded)


def chapter_line(book: Book, index: int, songs_offered: int, answer: Answer) -> dict:
    pick = answer.pick
    return {
        "book": book.id, "title": book.title, "chapter": index + 1,
        "pieces": len(book.chapter_pieces(index)), "chapter_chars": len(chapter_text(book, index)),
        "candidates": songs_offered, "outcome": answer.outcome.value,
        "pick": None if pick is None else {"label": pick.label, "track_id": pick.track_id,
                                           "artist": pick.artist, "title": pick.title},
        "why": answer.why, "prompt_tokens": answer.prompt_tokens, "latency_ms": answer.latency_ms,
    }


def summary(lines: list[dict], timeout_seconds: int) -> dict:
    answered = sum(1 for line in lines if ModelOutcome(line["outcome"]) not in UNANSWERED)
    picked = sum(1 for line in lines if line["outcome"] == ModelOutcome.PICKED)
    passed = bool(lines) and answered == len(lines) and picked >= len(lines) - OUTSIDE_PICKS_ALLOWED
    return {
        "summary": True, "chapters": len(lines), "answered": answered, "picked": picked,
        "slowest_ms": max((line["latency_ms"] for line in lines), default=None),
        "timeout_seconds": timeout_seconds, "pass": passed,
    }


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
            songs = song_list(store, station, args.channel, now)
        finally:
            store.close()
    for refusal in readings.refused:
        print(json.dumps({"refused": refusal.book_id or refusal.position, "reason": refusal.reason.value,
                          "detail": refusal.detail}, ensure_ascii=False), file=sys.stderr)
    books = [b for b in readings.books if not args.book or b.id in args.book]
    if args.book and len(books) != len(set(args.book)):
        missing = sorted(set(args.book) - {b.id for b in books})
        raise ValueError(f"No approved book named {', '.join(missing)}")
    if not songs:
        raise ValueError(f"No candidate songs on {args.channel} in the last seven days")
    lines: list[dict] = []
    for book in books:
        for index in range(len(book.chapters)):
            text = prompt(book.title, book.author, chapter_text(book, index), songs)
            answer = await ask(model, text, songs, timeout=model.timeout_seconds)
            lines.append(chapter_line(book, index, len(songs), answer))
            print(json.dumps(lines[-1], ensure_ascii=False), flush=True)
    result = summary(lines, model.timeout_seconds)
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
    except (OSError, ValueError) as exc:
        print(f"radio-reading-song-dry-run: {exc}", file=sys.stderr)
        return 2


if __name__ == "__main__":
    sys.exit(main())
