#!/usr/bin/env python3
"""Render approved station notices and original excerpts before switching the air library."""

import argparse
import asyncio
import fcntl
import hashlib
import json
import math
import os
from pathlib import Path
import re
import shutil
import subprocess
import sys
import tempfile

HERE = Path(__file__).resolve().parents[1] / "addons" / "radio"
sys.path.insert(0, str(HERE))
from listening import interval_seconds, master_path
from models import MAX_CONFIG_BYTES, StationConfig, directory, plain, read_private_file, spoken
from spot_mix import planned_spot, probe_audio_duration
from station_breaks import Rotation, check_timed_minute, load_breaks_document
from voice import MAX_MP3_BYTES, VoiceSynthesizer, _atomic_write_mp3


def duration(ffmpeg, path):
    value = probe_audio_duration(ffmpeg, path)
    if value is None or not math.isfinite(value) or value <= 0:
        raise ValueError(f"Cannot determine audio duration of {path.name}")
    return value


def original_excerpt(ffmpeg, intro, source, seconds):
    """Keep the station announcement and the first note in one decodable stream.

    The mix lies beside the announcement. In the system's temporary folder the
    commands of a Codex Keeper may write.
    """
    with tempfile.TemporaryDirectory(dir=intro.parent) as tmp:
        output = Path(tmp) / "mix.mp3"
        subprocess.run([
            ffmpeg, "-nostdin", "-v", "error", "-i", str(intro), "-i", "pipe:0",
            "-filter_complex",
            "[0:a]aresample=44100,aformat=channel_layouts=stereo[voice];"
            f"[1:a]atrim=0:{seconds},asetpts=PTS-STARTPTS,aresample=44100,"
            f"aformat=channel_layouts=stereo,afade=t=in:d=0.4,afade=t=out:st={seconds-2}:d=2[music];"
            "[voice][music]concat=n=2:v=0:a=1[mix]",
            "-map", "[mix]", "-b:a", "160k", str(output),
        ], input=source, check=True, timeout=45)
        return output.read_bytes()


def announced_master(ffmpeg, intro, source):
    """Render a separate full-length listener recording in the catalog's CBR format.

    It is mixed beside the announcement, as the excerpt is.
    """
    with tempfile.TemporaryDirectory(dir=intro.parent) as tmp:
        music, output = Path(tmp) / "original.mp3", Path(tmp) / "announced.mp3"
        music.write_bytes(source)
        subprocess.run([
            ffmpeg, "-nostdin", "-v", "error", "-i", str(intro), "-i", str(music),
            "-filter_complex",
            "[0:a]aresample=44100,aformat=channel_layouts=stereo,asetpts=PTS-STARTPTS[voice];"
            "[1:a]aresample=44100,aformat=channel_layouts=stereo,asetpts=PTS-STARTPTS[music];"
            "[voice][music]concat=n=2:v=0:a=1[mix]",
            "-map", "[mix]", "-map_metadata", "-1", "-b:a", "128k",
            "-id3v2_version", "0", "-write_xing", "0", str(output),
        ], check=True, timeout=45)
        return output.read_bytes()


def stage_master(path, data):
    """Install new bytes once. A re-render must leave active streams intact."""
    with tempfile.NamedTemporaryFile(dir=path.parent) as tmp:
        tmp.write(data)
        tmp.flush()
        try:
            os.link(tmp.name, path)
        except FileExistsError:
            if read_private_file(path, secret=True, max_bytes=MAX_MP3_BYTES) != data:
                raise ValueError("Stored recording differs from its digest")


def publish_json(path, value, *, before_replace=None):
    fd, temp = tempfile.mkstemp(dir=path.parent, prefix=".breaks-")
    try:
        with os.fdopen(fd, "w", encoding="utf-8") as out:
            json.dump(value, out, ensure_ascii=False, indent=2)
            out.flush()
            if os.fstat(out.fileno()).st_size > MAX_CONFIG_BYTES:
                raise ValueError("Prepared library exceeds the worker's configuration size limit")
            os.fsync(out.fileno())
        # Lock a stable inode: the index itself is replaced by each publisher.
        lock = os.open(path.parent, os.O_RDONLY | os.O_DIRECTORY)
        try:
            try:
                fcntl.flock(lock, fcntl.LOCK_EX | fcntl.LOCK_NB)
            except BlockingIOError as exc:
                raise ValueError("Another station editor is publishing. Review the current files and retry.") from exc
            if before_replace is not None:
                before_replace()
            os.replace(temp, path)
        finally:
            os.close(lock)
    finally:
        Path(temp).unlink(missing_ok=True)


def review_copy(path):
    try:
        return read_private_file(path)
    except FileNotFoundError:
        return None


async def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--data-dir", type=Path, required=True)
    parser.add_argument("--plan", type=Path, required=True)
    parser.add_argument("--elevenlabs-key-file", type=Path)
    mode = parser.add_mutually_exclusive_group()
    mode.add_argument("--stage-only", action="store_true", help="Write station-breaks.next.json for review")
    mode.add_argument("--stage-additions", action="store_true",
                      help="Review new items alongside all approved version 2 recordings without re-rendering them")
    mode.add_argument("--stage-listener-music", choices=("manual", "automatic"),
                      help="Stage full announced originals in intervals/catalog.next.json for review only")
    parser.add_argument("--voice-python")
    parser.add_argument("--voice-model-dir", type=Path)
    args = parser.parse_args()
    root = args.data_dir
    dest = directory(root / "station-breaks")
    cache = directory(dest / "announcements")
    ffmpeg = shutil.which("ffmpeg")
    if not ffmpeg or not shutil.which("ffprobe"):
        raise RuntimeError("ffmpeg and ffprobe required")
    voice = VoiceSynthesizer(
        cache, voices_path=root / "voices.json", elevenlabs_key_file=args.elevenlabs_key_file,
        voice_python=args.voice_python, voice_model_dir=args.voice_model_dir,
        bgm_dirs=(), ffmpeg=ffmpeg,
    )
    plan = json.loads(read_private_file(args.plan))
    if not isinstance(plan, list) or not plan or not all(isinstance(r, dict) for r in plan):
        raise ValueError("Provide a list of station announcements")
    policies = [Rotation.parse(row) for row in plan]
    # The worker refuses a library whose campaign or ad misses the station's windows.
    station = StationConfig.load(root / "station.toml")
    timed_minutes, language = station.timed_minutes, station.language
    listener = args.stage_listener_music
    prepared = []
    for number, (row, policy) in enumerate(zip(plan, policies, strict=True), 1):
        check_timed_minute(policy, timed_minutes)
        if listener and policy.kind != "original":
            continue
        title = plain(row["title"], 120)
        notice = spoken(row["notice"], 480)
        mix = None if policy.kind == "original" else planned_spot(
            row, origin=f"{args.plan.name!r} row {number} title={title!r}",
        )
        prepared.append((row, policy, title, notice, mix))
    clips = []
    active = root / "station-breaks.json"
    stage = args.stage_only or args.stage_additions
    target_index = root / "station-breaks.next.json" if stage else active
    reviewing = review_copy(target_index) if stage else None
    if args.stage_additions:
        previous = read_private_file(active)
        approved = json.loads(previous)
        if not isinstance(approved, dict) or approved.get("version") != 2:
            raise ValueError("Additions need an approved version 2 library")
        with tempfile.TemporaryDirectory() as scratch:
            load_breaks_document(approved, root, Path(scratch), timed_minutes=timed_minutes)
        clips.extend(approved["clips"])
        print("Base station-breaks.json SHA-256", hashlib.sha256(previous).hexdigest(), flush=True)
    elif not any(p.evergreen_notice for p in policies) or not any(p.kind == "original" for p in policies):
        raise ValueError("Supply an evergreen station ID and an announced station original")
    if listener:
        dest = directory(root / "intervals")
        directory(dest / "announced")
    for row, policy, title, notice, mix in prepared:
        kind = policy.kind
        offset = None
        key = "break:" + hashlib.sha256(notice.encode()).hexdigest()
        if kind == "original":
            digest = row["original_sha256"]
            if not re.fullmatch(r"[a-f0-9]{64}", digest) or row.get("station_owned") is not True:
                raise ValueError("An original needs an explicit station-owned asset")
            source = read_private_file(root / "intervals" / (digest + ".mp3"), max_bytes=MAX_MP3_BYTES)
            if hashlib.sha256(source).hexdigest() != digest:
                raise ValueError("Original recording differs from its approval")
            seconds = float(row["excerpt_seconds"])
            if not math.isfinite(seconds) or seconds <= 2:
                raise ValueError("Missing excerpt or insufficient duration for the fade")
            name, _ = await voice.synthesize("station", notice, key=key, language=language)
            if not name:
                raise ValueError(f"No announcement for {title}")
            offset = duration(ffmpeg, cache / name)
            raw = (announced_master(ffmpeg, cache / name, source) if listener
                   else original_excerpt(ffmpeg, cache / name, source, seconds))
        else:
            mix_kind, mood = mix
            name, _ = await voice.synthesize_spot(
                "station", notice, key="no-bed:" + key, language=language,
                kind=mix_kind, mood=mood,
            )
            if not name:
                raise ValueError(f"No station audio for {title}")
            raw = read_private_file(cache / name, max_bytes=MAX_MP3_BYTES)
        if not raw or len(raw) > MAX_MP3_BYTES:
            raise ValueError("Station break is not a playable size")
        sha = hashlib.sha256(raw).hexdigest()
        target = master_path(dest, sha, bool(listener))
        if listener or args.stage_additions:
            stage_master(target, raw)
        else:
            _atomic_write_mp3(target, raw)
        length = interval_seconds(len(raw)) if listener else duration(ffmpeg, target)
        if offset is not None and length < offset + seconds - 0.2:
            raise ValueError("Original excerpt ended early")
        schedule = {k: row[k] for k in ("months", "channels", "starts_at", "ends_at", "minute") if k in row}
        if listener:
            clips.append(dict(key=digest, title=title, genre=row.get("mood", "instrumental"),
                              digest=sha, seconds=length, music_after=offset,
                              manual_only=listener == "manual", **schedule))
        else:
            clips.append(dict(sha256=sha, title=title, notice=notice, seconds=length, music_after=offset,
                              kind=kind, **schedule))
            if kind == "original":
                clips[-1]["original_sha256"] = digest
        print(kind, title, round(length, 2), flush=True)
    if listener:
        if not clips or len({c["digest"] for c in clips}) != len(clips):
            raise ValueError("Supply unique announced originals")
        publish_json(dest / "catalog.next.json", clips)
        return
    if {c.get("music_after") is None for c in clips} != {True, False}:
        raise ValueError("Both plain announcements and introduced music are required")
    if len({c["sha256"] for c in clips}) != len(clips):
        raise ValueError("Duplicate recording")
    candidate = dict(version=2, clips=clips)

    def recheck():
        # Files can change between the first checks and a long synthesis.
        if args.stage_additions:
            with tempfile.TemporaryDirectory() as scratch:
                load_breaks_document(candidate, root, Path(scratch), timed_minutes=timed_minutes)
            if read_private_file(active) != previous:
                raise ValueError("Station library changed during preparation. Review the current files and retry.")
        if review_copy(target_index) != reviewing:
            raise ValueError("A different candidate is ready. Review the current files and retry.")

    publish_json(target_index, candidate, before_replace=recheck if stage else None)


if __name__ == "__main__":
    asyncio.run(main())
