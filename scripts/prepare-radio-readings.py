#!/usr/bin/env python3
"""Record public-domain books once, in pieces the public receiver can prefetch, for review.

The plan is a JSON list of books. Each entry has the book fields of
readings.json, a `text_file` (UTF-8, relative to the plan) and the spoken
`intro` and `resume` lines. Every book's rights are checked before any
character is spent. The result is written to readings.next.json; an operator
listens to it and replaces readings.json to approve it.
"""

import argparse
from dataclasses import dataclass
from datetime import datetime
import fcntl
import hashlib
import json
import math
import os
from pathlib import Path
import shutil
import sys
import tempfile
import tomllib
from zoneinfo import ZoneInfo

HERE = Path(__file__).resolve().parents[1] / "addons" / "radio"
sys.path.insert(0, str(HERE))
from models import MAX_CONFIG_BYTES, directory, identity, read_private_file, spoken
from readings import (
    INDEX_NAME, MASTERS_DIR, PIECE_MAX_SECONDS, PIECE_TEXT_MAX_CHARS, READINGS_VERSION, STAGED_INDEX_NAME,
    BookRefused, check_rights, load_readings_document, split_pieces,
)
from spot_mix import probe_audio_duration
from voice import MAX_MP3_BYTES, VoiceSynthesizer, _atomic_write_mp3

BOOK_FIELDS = ("id", "title", "author", "author_died", "source_url", "translation")
PLAN_KEYS = frozenset({*BOOK_FIELDS, "text_file", "intro", "resume"})
SPEAKER = "station"


class Budget:
    """Characters the voice service may still bill in this run."""

    def __init__(self, limit: int):
        self.left = limit

    def spend(self, text: str):
        if len(text) > self.left:
            raise SystemExit(f"Stopping: {len(text)} more characters would pass --max-characters")
        self.left -= len(text)


@dataclass(frozen=True, slots=True)
class Takes:
    """Every billed recording, kept by what was read and how, so a rerun bills nothing twice."""

    folder: Path
    voice_id: str
    model: str
    language: str

    def path(self, text: str) -> Path:
        return self.folder / f"{identity('radio-reading-take-v1', self.voice_id, self.model, self.language, text)}.mp3"


def record(voice: VoiceSynthesizer, text: str, *, takes: Takes, masters: Path, ffmpeg: str,
           budget: Budget) -> list[dict]:
    """Record one text. A take too long to prefetch is cut in two and both halves are recorded."""
    take = takes.path(text)
    if not take.is_file():
        budget.spend(text)
        # ElevenLabs only. Another engine would read the book in a different voice.
        if not voice._synth_elevenlabs_sync(SPEAKER, text, take, takes.language):
            raise SystemExit("ElevenLabs did not record a piece; readings use no other voice. "
                             "Run again later: finished takes are kept.")
    seconds = probe_audio_duration(ffmpeg, take)
    if seconds is None or not math.isfinite(seconds) or seconds <= 0:
        raise SystemExit(f"Cannot measure take {take.name}")
    if seconds > PIECE_MAX_SECONDS:
        try:
            halves = split_pieces(text, low=1, high=math.ceil(len(text) / 2))
        except ValueError:
            halves = ()
        if len(halves) < 2:
            raise SystemExit(f"A {seconds:.0f}s take cannot be cut at a sentence or a space")
        print(f"  {seconds:.0f}s is too long to prefetch; recording it in {len(halves)} parts", flush=True)
        return [p for half in halves
                for p in record(voice, half, takes=takes, masters=masters, ffmpeg=ffmpeg, budget=budget)]
    data = read_private_file(take, max_bytes=MAX_MP3_BYTES)
    digest = hashlib.sha256(data).hexdigest()
    _atomic_write_mp3(masters / f"{digest}.mp3", data)
    return [{"sha256": digest, "seconds": seconds, "text": text}]


def publish(path: Path, value: dict):
    fd, temp = tempfile.mkstemp(dir=path.parent, prefix=".readings-")
    try:
        with os.fdopen(fd, "w", encoding="utf-8") as out:
            json.dump(value, out, ensure_ascii=False, indent=2)
            out.flush()
            if os.fstat(out.fileno()).st_size > MAX_CONFIG_BYTES:
                raise SystemExit("Prepared readings exceed the worker's configuration size limit")
            os.fsync(out.fileno())
        lock = os.open(path.parent, os.O_RDONLY | os.O_DIRECTORY)
        try:
            try:
                fcntl.flock(lock, fcntl.LOCK_EX | fcntl.LOCK_NB)
            except BlockingIOError as exc:
                raise SystemExit("Another station editor is publishing. Review the current files and retry.") from exc
            os.replace(temp, path)
        finally:
            os.close(lock)
    finally:
        Path(temp).unlink(missing_ok=True)


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--data-dir", type=Path, required=True)
    parser.add_argument("--plan", type=Path, required=True)
    parser.add_argument("--max-characters", type=int, required=True,
                        help="Stop before the voice service bills more than this many characters")
    parser.add_argument("--elevenlabs-key-file", type=Path)
    parser.add_argument("--dry-run", action="store_true", help="Check rights and count characters only")
    args = parser.parse_args()
    root = args.data_dir
    ffmpeg = shutil.which("ffmpeg")
    if not ffmpeg or not shutil.which("ffprobe"):
        raise SystemExit("ffmpeg and ffprobe required")
    station = tomllib.loads(read_private_file(root / "station.toml").decode()).get("station", {})
    language = station.get("language", "ko")
    year = datetime.now(ZoneInfo(station.get("timezone", "Asia/Seoul"))).year
    plan = json.loads(read_private_file(args.plan))
    if not isinstance(plan, list) or not plan:
        raise SystemExit("The plan must be a non-empty list of books")

    masters = directory(root / MASTERS_DIR)
    takes_dir = directory(masters / "takes")
    voice = VoiceSynthesizer(takes_dir, voices_path=root / "voices.json",
                             elevenlabs_key_file=args.elevenlabs_key_file, ffmpeg=ffmpeg)
    voice_id = voice._voice_id_for(SPEAKER)
    if not voice_id:
        raise SystemExit(f"voices.json names no voice for {SPEAKER}")
    takes = Takes(takes_dir, voice_id, voice.elevenlabs_model, language)
    books, needed = [], 0
    for row in plan:
        if not isinstance(row, dict) or set(row) != PLAN_KEYS:
            raise SystemExit(f"Each plan entry needs exactly: {', '.join(sorted(PLAN_KEYS))}")
        try:
            check_rights(row, year)
        except BookRefused as exc:
            raise SystemExit(f"{row.get('id')}: {exc}") from None
        text = (args.plan.parent / row["text_file"]).read_text(encoding="utf-8")
        try:
            # The loader refuses what spoken() refuses; find it before any character is billed.
            intro, resume = spoken(row["intro"], PIECE_TEXT_MAX_CHARS), spoken(row["resume"], PIECE_TEXT_MAX_CHARS)
            pieces = tuple(spoken(p, PIECE_TEXT_MAX_CHARS) for p in split_pieces(text))
        except ValueError as exc:
            raise SystemExit(f"{row['id']}: {exc}") from None
        new = [t for t in (intro, resume, *pieces) if not takes.path(t).is_file()]
        needed += sum(len(t) for t in new)
        print(f"{row['id']}: {len(pieces)} pieces, {sum(len(t) for t in new)} new characters", flush=True)
        books.append((row, intro, resume, pieces))
    print(f"Total new characters: {needed} (limit {args.max_characters})", flush=True)
    if needed > args.max_characters:
        raise SystemExit("Raise --max-characters or record fewer books")
    if args.dry_run:
        return

    if not voice._elevenlabs_key():
        raise SystemExit("No ElevenLabs key; readings use no other voice")
    budget = Budget(args.max_characters)
    entries = []
    for row, intro_text, resume_text, pieces in books:
        def one(text):
            return record(voice, text, takes=takes, masters=masters, ffmpeg=ffmpeg, budget=budget)
        intro, resume = one(intro_text), one(resume_text)
        if len(intro) != 1 or len(resume) != 1:
            raise SystemExit(f"{row['id']}: shorten the intro and resume lines")
        entry = {k: row[k] for k in BOOK_FIELDS}
        entry.update(intro=intro[0], resume=resume[0], pieces=[p for t in pieces for p in one(t)])
        entries.append(entry)
        print(f"{row['id']}: recorded {len(entry['pieces'])} pieces", flush=True)

    candidate = {"version": READINGS_VERSION, "books": entries}
    with tempfile.TemporaryDirectory() as scratch:
        result = load_readings_document(candidate, root, Path(scratch), year=year, ffmpeg=ffmpeg)
    if result.refused:
        raise SystemExit("Refused after recording: " + "; ".join(r.detail for r in result.refused))
    publish(root / STAGED_INDEX_NAME, candidate)
    print(f"Wrote {STAGED_INDEX_NAME}. Listen, then replace {INDEX_NAME} to approve.", flush=True)


if __name__ == "__main__":
    main()
