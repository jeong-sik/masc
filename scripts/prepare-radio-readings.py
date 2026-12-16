#!/usr/bin/env python3
"""Record public-domain books once, in pieces the public receiver can prefetch, for review.

The plan is a JSON list of books. Each entry has the book fields of
readings.json, a `text_file` (UTF-8, relative to the plan) and the spoken
`intro` and `resume` lines. Every book's rights, names and text are checked
before any character is billed.

One engine reads every text of a run: the ElevenLabs station voice, or a
local Supertonic preset chosen with --supertonic-voice. A failed take stops
the run instead of switching engines, so a book is never read in two voices.

Once a book's pieces are recorded, their lengths cut it into chapters of about
--chapter-seconds, ending at a paragraph where one is a piece away. Each
chapter then gets its own opening line, "<author>의 「<title>」, 첫째 장입니다.".

The result is written to readings.next.json: every approved book from
readings.json, with a planned book of the same id replacing it in place and
new books added at the end. An operator listens to it and replaces
readings.json to approve it. A book is removed by editing readings.json.
"""

import argparse
from collections.abc import Callable, Iterator
from contextlib import contextmanager
from dataclasses import dataclass, replace
from datetime import datetime
import fcntl
import hashlib
import json
import math
import os
from pathlib import Path
import shutil
import subprocess
import sys
import tempfile
import time
from typing import assert_never
import unicodedata

HERE = Path(__file__).resolve().parents[1] / "addons" / "radio"
sys.path.insert(0, str(HERE))
from models import (
    MAX_CONFIG_BYTES, DialogueModel, StationConfig, VoiceRoute, directory, identity, read_private_file, spoken,
)
from readings import (
    CHAPTER_ORDINALS, INDEX_NAME, MASTERS_DIR, MAX_CHAPTERS, NOTICE_TEXT_MAX_CHARS, PIECE_MAX_SECONDS,
    PIECE_TEXT_MAX_CHARS, READINGS_VERSION, STAGED_INDEX_NAME, BookRefused, RefusalReason, check_names,
    check_rights, load_readings_document, paragraph_ends, split_chapters, split_pieces,
)
from spot_mix import probe_audio_duration
from voice import MAX_MP3_BYTES, STDERR_TAIL_CHARS, VoiceSynthesizer, _atomic_write_mp3

BOOK_FIELDS = ("id", "title", "author", "author_died", "source_url", "translation")
PLAN_KEYS = frozenset({*BOOK_FIELDS, "text_file", "intro", "resume"})
SPEAKER = "station"
# Each take starts Supertonic cold. On 2026-12-15 a 769-character piece took
# 262 s at a load average of about 100, and a 488-character piece took 438 s
# at about 300. A piece holds at most PIECE_TEXT_MAX_CHARS (950), about 850 s
# at the slower rate, so a recording run waits twice that.
SUPERTONIC_TAKE_TIMEOUT_SECONDS = 1800.0
# A 130 s WAV took 11-12 s to encode at a load average of about 520 on
# 2026-12-15. A live line allows 20 s; a take that took minutes to read keeps
# its audio unless the encode is far slower than that.
SUPERTONIC_TAKE_ENCODE_TIMEOUT_SECONDS = 300.0
# Reading the model's character rules loads no model weights.
SUPERTONIC_CHECK_TIMEOUT_SECONDS = 300.0
# Enough of a failed text to find it in the source file.
FAILED_TEXT_PREVIEW_CHARS = 40
# The operator chose chapters of about eight minutes (2026-12-16).
DEFAULT_CHAPTER_SECONDS = 480.0


@dataclass(frozen=True, slots=True)
class StationVoice:
    """ElevenLabs with the station voice from voices.json. Every request is billed."""


@dataclass(frozen=True, slots=True)
class LocalPreset:
    """Local Supertonic with one preset from the model's voice_styles. Nothing is billed."""

    preset: str


type Reader = StationVoice | LocalPreset


def speak(voice: VoiceSynthesizer, reader: Reader, text: str, take: Path, language: str) -> bool:
    match reader:
        case StationVoice():
            return voice._synth_elevenlabs_sync(SPEAKER, text, take, language)
        case LocalPreset():
            return voice._synth_supertonic_sync(SPEAKER, text, take, language,
                                                timeout_seconds=SUPERTONIC_TAKE_TIMEOUT_SECONDS,
                                                encode_timeout_seconds=SUPERTONIC_TAKE_ENCODE_TIMEOUT_SECONDS)
        case _:
            assert_never(reader)


def failure(reader: Reader, text: str) -> str:
    piece = f"the piece starting {text[:FAILED_TEXT_PREVIEW_CHARS]!r}"
    match reader:
        case StationVoice():
            return (f"ElevenLabs did not record {piece}; readings use no other voice. The failed request "
                    "may already be billed. Run again later: finished takes are kept.")
        case LocalPreset(preset):
            return (f"Supertonic {preset} did not record {piece}; readings use no other voice. "
                    "The warning above gives Supertonic's reason. Run again: finished takes are kept.")
        case _:
            assert_never(reader)


class Budget:
    """Characters this run may still record."""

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
    pending: Path | None = None

    def path(self, text: str) -> Path:
        cached = self.folder / f"{identity('radio-reading-take-v1', self.voice_id, self.model, self.language, text)}.mp3"
        return cached if self.pending is None or cached.is_file() else self.pending / cached.name


@contextmanager
def recording_takes(takes: Takes, reader: Reader, verify: Callable[[], None]) -> Iterator[Takes]:
    """A failed local run can resume only from takes made by the same engine."""
    if isinstance(reader, StationVoice):
        yield takes
        return
    with tempfile.TemporaryDirectory(dir=takes.folder, prefix=".recording-") as folder:
        pending = Path(folder)
        try:
            yield replace(takes, pending=pending)
        finally:
            # Keep finished pieces even after an ordinary recording failure.
            # A failed engine check leaves the existing shared cache untouched.
            verify()
            for take in pending.glob("*.mp3"):
                take.replace(takes.folder / take.name)


@dataclass(frozen=True, slots=True)
class PlannedBook:
    row: dict
    intro: str
    resume: str
    pieces: tuple[str, ...]
    ends_paragraph: tuple[bool, ...]
    # One opening for each ordinal. How many chapters a book has is known only
    # once its pieces are recorded and measured.
    openings: tuple[str, ...]

    def texts(self) -> tuple[str, ...]:
        return (self.intro, self.resume, *self.pieces, *self.openings)

    def likely_openings(self) -> tuple[str, ...]:
        """The openings to count before the pieces are measured. A written piece records as
        one piece, or two when its take is too long to prefetch; a chapter holds at least one."""
        return self.openings[:2 * len(self.pieces)]


def measured_take(take: Path, text: str, ffmpeg: str) -> tuple[float, tuple[str, ...]]:
    """Use the same split for a cached take during planning and recording."""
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
        return seconds, halves
    return seconds, ()


@dataclass(frozen=True, slots=True)
class EngineCheck:
    """What the installed Supertonic said before the first take."""

    refused: tuple[str, ...]
    engine: str


@dataclass(frozen=True, slots=True)
class VoiceSnapshot:
    cache_key: str
    files: tuple[tuple[int, int, int], ...]


def supertonic_fingerprint(model_dir: Path, preset: str, say_live: Path, engine: str) -> VoiceSnapshot:
    """What decides how a preset sounds: the model files, the preset, say_live.py and the installed Supertonic.

    A take is reused only while all four are unchanged, so an upgrade never leaves a
    book with pieces in two voices. Hidden files, such as the .DS_Store and ._ copies
    Finder leaves behind, are not part of the model.
    """
    onnx = model_dir / "onnx"
    files = [(f"model/{f.relative_to(model_dir)}", f) for f in sorted(onnx.rglob("*"))
             if f.is_file() and not any(part.startswith(".") for part in f.relative_to(onnx).parts)]
    files += [(f"preset/{preset}", model_dir / "voice_styles" / f"{preset}.json"), ("say_live", say_live)]
    digest = hashlib.sha256(b"engine\0" + engine.encode())
    generations = []
    for name, path in files:
        with path.open("rb") as stream:
            # A replacement restored before the last take can have identical
            # bytes. Compare file generations within a run, not across reruns.
            info = os.fstat(stream.fileno())
            generations.append((info.st_dev, info.st_ino, info.st_ctime_ns))
            digest.update(name.encode() + b"\0" + hashlib.file_digest(stream, "sha256").digest())
    return VoiceSnapshot(digest.hexdigest(), tuple(generations))


def check_texts(voice: VoiceSynthesizer, texts: list[str]) -> EngineCheck:
    """Ask the installed Supertonic which characters it refuses and which version it is."""
    try:
        proc = subprocess.run(
            [str(voice.voice_python), str(voice.say_live_script), "--model", str(voice.voice_model_dir), "--check"],
            input="\n".join(texts).encode("utf-8"), capture_output=True,
            timeout=SUPERTONIC_CHECK_TIMEOUT_SECONDS, check=False)
    except (OSError, subprocess.SubprocessError) as exc:
        raise SystemExit(f"Supertonic could not check the texts: {exc}") from None
    if proc.returncode != 0:
        reason = proc.stderr.decode("utf-8", "replace").strip()[-STDERR_TAIL_CHARS:]
        raise SystemExit(f"Supertonic could not check the texts: {reason}")
    try:
        answer = json.loads(proc.stdout)
    except ValueError:
        answer = None
    match answer:
        case {"refused": list() as refused, "supertonic": str() as version} if all(
                isinstance(c, str) for c in refused):
            return EngineCheck(tuple(refused), f"supertonic {version}")
        case _:
            shown = proc.stdout.decode("utf-8", "replace")[:STDERR_TAIL_CHARS]
            raise SystemExit(f"Supertonic gave no check result: {shown!r}")


def where_refused(books: list[PlannedBook], refused: tuple[str, ...]) -> list[str]:
    """Name the line or file that holds a refused character, so the operator edits the right one."""
    def holds(*texts: str) -> bool:
        return any(c in t for t in texts for c in refused)
    return [f"{b.row['id']} ({part})" for b in books
            for part, found in (("intro", holds(b.intro)), ("resume", holds(b.resume)),
                                (b.row["text_file"], holds(*b.pieces)), ("chapter openings", holds(*b.openings)))
            if found]


def record(voice: VoiceSynthesizer, reader: Reader, text: str, *, takes: Takes, masters: Path, ffmpeg: str,
           budget: Budget) -> list[dict]:
    """Record one text. A take too long to prefetch is cut in two and both halves are recorded."""
    take = takes.path(text)
    if not take.is_file():
        budget.spend(text)
        started = time.monotonic()
        if not speak(voice, reader, text, take, takes.language):
            raise SystemExit(failure(reader, text))
        print(f"  recorded {len(text)} characters in {time.monotonic() - started:.1f}s", flush=True)
    seconds, halves = measured_take(take, text, ffmpeg)
    if halves:
        print(f"  {seconds:.0f}s is too long to prefetch; recording it in {len(halves)} parts", flush=True)
        return [p for half in halves
                for p in record(voice, reader, half, takes=takes, masters=masters, ffmpeg=ffmpeg, budget=budget)]
    data = read_private_file(take, max_bytes=MAX_MP3_BYTES)
    digest = hashlib.sha256(data).hexdigest()
    _atomic_write_mp3(masters / f"{digest}.mp3", data)
    return [{"sha256": digest, "seconds": seconds, "text": text}]


def review_copy(path: Path) -> bytes | None:
    try:
        return read_private_file(path)
    except FileNotFoundError:
        return None


def publish(path: Path, value: dict, *, before_replace: Callable[[], None]):
    fd, temp = tempfile.mkstemp(dir=path.parent, prefix=".readings-")
    try:
        with os.fdopen(fd, "w", encoding="utf-8") as out:
            json.dump(value, out, ensure_ascii=False, indent=2)
            out.flush()
            if os.fstat(out.fileno()).st_size > MAX_CONFIG_BYTES:
                raise SystemExit("Prepared readings exceed the worker's configuration size limit")
            os.fsync(out.fileno())
        # Lock a stable inode: the index itself is replaced by each publisher.
        lock = os.open(path.parent, os.O_RDONLY | os.O_DIRECTORY)
        try:
            try:
                fcntl.flock(lock, fcntl.LOCK_EX | fcntl.LOCK_NB)
            except BlockingIOError as exc:
                raise SystemExit("Another station editor is publishing. Review the current files and retry.") from exc
            before_replace()
            os.replace(temp, path)
        finally:
            os.close(lock)
    finally:
        Path(temp).unlink(missing_ok=True)


def too_many_chapters(book: PlannedBook, count: int) -> str:
    return (f"{book.row['id']}: {count} chapters; a book has at most {MAX_CHAPTERS}. "
            "Run again with a longer --chapter-seconds: finished takes are kept.")


def plan_book(row: object, base: Path, year: int) -> PlannedBook:
    """Everything the loader would refuse, found before a character is billed."""
    if not isinstance(row, dict) or set(row) != PLAN_KEYS:
        raise SystemExit(f"Each plan entry needs exactly: {', '.join(sorted(PLAN_KEYS))}")
    try:
        check_rights(row, year)
        _, title, author = check_names(row)
    except BookRefused as exc:
        raise SystemExit(f"{row.get('id')}: {exc}") from None
    # A BOM or a decomposed (NFD) file would otherwise change what spoken() and the packing see.
    text = unicodedata.normalize("NFC", (base / row["text_file"]).read_text(encoding="utf-8-sig"))
    try:
        intro = spoken(row["intro"], NOTICE_TEXT_MAX_CHARS)
        resume = spoken(row["resume"], NOTICE_TEXT_MAX_CHARS)
        written = split_pieces(text)
        pieces = tuple(spoken(p, PIECE_TEXT_MAX_CHARS) for p in written)
        openings = tuple(spoken(f"{author}의 「{title}」, {ordinal} 장입니다.", NOTICE_TEXT_MAX_CHARS)
                         for ordinal in CHAPTER_ORDINALS)
    except ValueError as exc:
        raise SystemExit(f"{row['id']}: {exc}") from None
    if not pieces:
        raise SystemExit(f"{row['id']}: the text file is empty")
    return PlannedBook(row, intro, resume, pieces, paragraph_ends(text, written), openings)


def approved_books(root: Path, previous: bytes | None, year: int, ffmpeg: str) -> list[dict]:
    """The approved library the candidate keeps. A refused approved book stops the run before billing."""
    if previous is None:
        return []
    approved = json.loads(previous)
    with tempfile.TemporaryDirectory() as scratch:
        result = load_readings_document(approved, root, Path(scratch), year=year, ffmpeg=ffmpeg)
    if result.refused:
        details = "; ".join(r.detail for r in result.refused)
        if all(r.reason is RefusalReason.UNMEASURED for r in result.refused):
            raise SystemExit(f"Could not measure the approved recordings. Run again: {details}")
        raise SystemExit(f"Fix {INDEX_NAME} first: {details}")
    return approved["books"]


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--data-dir", type=Path, required=True)
    parser.add_argument("--plan", type=Path, required=True)
    parser.add_argument("--max-characters", type=int, required=True,
                        help="Stop before recording more than this many new characters")
    parser.add_argument("--elevenlabs-key-file", type=Path)
    parser.add_argument("--supertonic-voice", metavar="PRESET",
                        help="Read with this local Supertonic preset instead of the ElevenLabs station voice")
    parser.add_argument("--voice-python", help="Python with Supertonic installed (with --supertonic-voice)")
    parser.add_argument("--voice-model-dir", type=Path, help="Supertonic model directory (with --supertonic-voice)")
    parser.add_argument("--chapter-seconds", type=float, default=DEFAULT_CHAPTER_SECONDS,
                        help="About how long one chapter reads (default %(default)s)")
    parser.add_argument("--dry-run", action="store_true", help="Check the plan and count characters only")
    args = parser.parse_args()
    if not 0 < args.chapter_seconds < math.inf:
        parser.error("--chapter-seconds must be a positive number of seconds")
    local = (args.voice_python, args.voice_model_dir)
    if args.supertonic_voice is None:
        if any(local):
            parser.error("--voice-python and --voice-model-dir only apply with --supertonic-voice")
        reader: Reader = StationVoice()
    elif not all(local):
        parser.error("--supertonic-voice needs --voice-python and --voice-model-dir")
    elif args.elevenlabs_key_file is not None:
        parser.error("--elevenlabs-key-file does not apply with --supertonic-voice")
    else:
        reader = LocalPreset(args.supertonic_voice)
    root = args.data_dir
    ffmpeg = shutil.which("ffmpeg")
    if not ffmpeg or not shutil.which("ffprobe"):
        raise SystemExit("ffmpeg and ffprobe required")
    # The station clock decides the year, as it does on air.
    station = StationConfig.load(root / "station.toml")
    started = datetime.now(station.tz())
    year = started.year
    active, staged = root / INDEX_NAME, root / STAGED_INDEX_NAME
    previous, reviewing = review_copy(active), review_copy(staged)
    approved = approved_books(root, previous, year, ffmpeg)

    plan = json.loads(read_private_file(args.plan))
    if not isinstance(plan, list) or not plan:
        raise SystemExit("The plan must be a non-empty list of books")
    books = [plan_book(row, args.plan.parent, year) for row in plan]
    planned_ids = [b.row["id"] for b in books]
    if len(set(planned_ids)) != len(planned_ids):
        raise SystemExit("A book id appears twice in the plan")
    approved_ids = [row["id"] for row in approved]
    print(f"Keeping {len(set(approved_ids) - set(planned_ids))} approved books; replacing "
          f"{sorted(set(approved_ids) & set(planned_ids))}; adding {[i for i in planned_ids if i not in approved_ids]}",
          flush=True)
    if reviewing is not None:
        unapproved = [b.get("id") for b in json.loads(reviewing).get("books", [])
                      if b.get("id") not in {*approved_ids, *planned_ids}]
        if unapproved:
            print(f"The new {STAGED_INDEX_NAME} drops these unapproved books: {unapproved}", flush=True)

    masters = directory(root / MASTERS_DIR)
    takes_dir = directory(masters / "takes")
    match reader:
        case StationVoice():
            voice = VoiceSynthesizer(takes_dir, voices_path=root / "voices.json",
                                     elevenlabs_key_file=args.elevenlabs_key_file, ffmpeg=ffmpeg)
            voice_id = voice._voice_id_for(SPEAKER)
            if not voice_id:
                raise SystemExit(f"voices.json names no voice for {SPEAKER}")
            takes = Takes(takes_dir, voice_id, voice.elevenlabs_model, station.language)

            def same_voice() -> None:
                return None
        case LocalPreset(preset):
            try:
                route = VoiceRoute.parse({"model": DialogueModel.SUPERTONIC.value, "voice": preset}, {})
            except ValueError as exc:
                raise SystemExit(f"--supertonic-voice: {exc}") from None
            if not (args.voice_model_dir / "voice_styles" / f"{preset}.json").is_file():
                raise SystemExit(f"{args.voice_model_dir} has no Supertonic preset {preset}")
            voice = VoiceSynthesizer(takes_dir, dialogue_model=route, voice_python=args.voice_python,
                                     voice_model_dir=args.voice_model_dir, ffmpeg=ffmpeg)
            texts = [t for b in books for t in b.texts()]
            check = check_texts(voice, texts)
            if check.refused:
                raise SystemExit(f"Supertonic cannot read {' '.join(check.refused)} in "
                                 f"{', '.join(where_refused(books, check.refused))}. Edit the texts first.")
            fingerprint = supertonic_fingerprint(args.voice_model_dir, preset, voice.say_live_script, check.engine)
            takes = Takes(takes_dir, preset, f"{DialogueModel.SUPERTONIC.value}-{fingerprint.cache_key}", station.language)

            def same_voice() -> None:
                # Each take starts say_live.py afresh, so a change during a long
                # run would store new-voice takes under the old key.
                now = check_texts(voice, texts).engine
                if supertonic_fingerprint(args.voice_model_dir, preset, voice.say_live_script, now) != fingerprint:
                    raise SystemExit(
                        f"The Supertonic model, preset {preset}, say_live.py or the installed Supertonic changed "
                        "during this run. Nothing was published. New takes were discarded. Run again.")
        case _:
            assert_never(reader)
    counted: set[Path] = set()

    def new_characters(text: str) -> int:
        take = takes.path(text)
        if take in counted:
            return 0
        counted.add(take)
        if not take.is_file():
            return len(text)
        _, parts = measured_take(take, text, ffmpeg)
        return sum(new_characters(part) for part in parts)

    def recorded_lengths(text: str, end: bool) -> list[tuple[float, bool]] | None:
        """What record() would stage for a text from takes already made, or None if one is missing."""
        take = takes.path(text)
        if not take.is_file():
            return None
        seconds, halves = measured_take(take, text, ffmpeg)
        if not halves:
            return [(seconds, end)]
        parts: list[tuple[float, bool]] = []
        for i, half in enumerate(halves):
            got = recorded_lengths(half, end and i == len(halves) - 1)
            if got is None:
                return None
            parts += got
        return parts

    def known_openings(book: PlannedBook) -> tuple[str, ...] | None:
        """The openings this run records when every piece is already recorded; None until then."""
        lengths: list[tuple[float, bool]] = []
        for text, end in zip(book.pieces, book.ends_paragraph, strict=True):
            got = recorded_lengths(text, end)
            if got is None:
                return None
            lengths += got
        starts = split_chapters([s for s, _ in lengths], [e for _, e in lengths], args.chapter_seconds)
        if len(starts) > MAX_CHAPTERS:
            raise SystemExit(too_many_chapters(book, len(starts)))
        return book.openings[:len(starts)]

    needed = 0
    for book in books:
        known = known_openings(book)
        openings = book.likely_openings() if known is None else known
        new = sum(new_characters(t) for t in (book.intro, book.resume, *book.pieces, *openings))
        needed += new
        chapters = f"up to {len(openings)}" if known is None else str(len(openings))
        print(f"{book.row['id']}: {len(book.pieces)} pieces in {chapters} chapters, {new} new characters", flush=True)
    print(f"Total new characters: {needed} (limit {args.max_characters})", flush=True)
    if needed > args.max_characters:
        raise SystemExit("Raise --max-characters or record fewer books")
    if args.dry_run:
        return

    if isinstance(reader, StationVoice) and not voice._elevenlabs_key():
        raise SystemExit("No ElevenLabs key; readings use no other voice")
    budget = Budget(args.max_characters)
    with recording_takes(takes, reader, same_voice) as recording:
        entries: dict[str, dict] = {}
        for book in books:
            def one(text):
                return record(voice, reader, text, takes=recording, masters=masters, ffmpeg=ffmpeg, budget=budget)
            intro, resume = one(book.intro), one(book.resume)
            if len(intro) != 1 or len(resume) != 1:
                raise SystemExit(f"{book.row['id']}: shorten the intro and resume lines")
            pieces: list[dict] = []
            ends: list[bool] = []
            for text, end in zip(book.pieces, book.ends_paragraph, strict=True):
                recorded = one(text)
                pieces += recorded
                # Only the second half of a cut take ends where its text did.
                ends += [False] * (len(recorded) - 1) + [end]
            starts = split_chapters([p["seconds"] for p in pieces], ends, args.chapter_seconds)
            if len(starts) > MAX_CHAPTERS:
                raise SystemExit(too_many_chapters(book, len(starts)))
            chapters = []
            for start, text in zip(starts, book.openings):
                opening = one(text)
                if len(opening) != 1:
                    raise SystemExit(f"{book.row['id']}: shorten the chapter opening")
                chapters.append({"start": start, "opening": opening[0]})
            entry = {k: book.row[k] for k in BOOK_FIELDS}
            entry.update(intro=intro[0], resume=resume[0], pieces=pieces, chapters=chapters)
            entries[entry["id"]] = entry
            print(f"{entry['id']}: recorded {len(pieces)} pieces in {len(chapters)} chapters", flush=True)

        merged = [entries.pop(row["id"], row) for row in approved] + list(entries.values())
        candidate = {"version": READINGS_VERSION, "books": merged}
        with tempfile.TemporaryDirectory() as scratch:
            result = load_readings_document(candidate, root, Path(scratch), year=year, ffmpeg=ffmpeg)
        if result.refused:
            raise SystemExit("Refused after recording: " + "; ".join(r.detail for r in result.refused))

    def recheck():
        # A recording run is long. Neither the approved library nor a candidate
        # under review may change underneath it.
        if review_copy(active) != previous:
            raise SystemExit(f"{INDEX_NAME} changed during preparation. Review the current files and retry.")
        if review_copy(staged) != reviewing:
            raise SystemExit("A different candidate is ready. Review the current files and retry.")

    publish(staged, candidate, before_replace=recheck)
    print(f"Wrote {STAGED_INDEX_NAME}. Listen, then replace {INDEX_NAME} to approve.", flush=True)


if __name__ == "__main__":
    main()
