"""Produce a national bulletin and optional, time-aligned Korean endings."""

from __future__ import annotations

import asyncio
from dataclasses import dataclass, replace
import hashlib
from itertools import zip_longest
import json
import logging
from pathlib import Path
import time
import subprocess
import tempfile

from fed_program import run_fed
from models import read_private_file
from spot_mix import probe_audio_duration
from station_breaks import StationClip, Rotation
from voice import MAX_MP3_BYTES, _atomic_write_mp3
from weather_kma import AREAS, Report, clock_word

LOG = logging.getLogger("radio.weather")


@dataclass(frozen=True)
class ObservationAudio:
    clip: StationClip
    intro: str
    prefix: bytes
    # The regular closing lives in the primary MP3. Alternate endings are
    # in memory only. A channel can still play the national file on restart.
    endings: dict[str, tuple[str, bytes]]


def _encode(ffmpeg: str, source: bytes) -> bytes:
    result = run_fed([
        ffmpeg, "-nostdin", "-v", "error", "-i", "-", "-vn", "-ar", "44100", "-ac", "1",
        "-b:a", "96k", "-reservoir", "0", "-write_xing", "0", "-id3v2_version", "0",
        "-map_metadata", "-1", "-f", "mp3", "-",
    ], source, check=True, timeout=30)
    if not result.stdout:
        raise ValueError("No national voice")
    return result.stdout


def _jobs(report: Report):
    # Visit one station per area before returning for another. Rotate the
    # remaining observations each hour without knowing listeners' locations.
    regions = [[n for n in area if n in report.readings] for area in AREAS]
    lead = [n for group in zip_longest(*regions) for n in group if n is not None]
    others = sorted(set(report.readings) - set(lead))
    start = report.observed // 3600 % len(others) if others else 0
    order = lead + others[start:] + others[:start]
    return {0: report.closing(), **{n: report.readings[n].local() for n in order}}


async def _endings(voice, report: Report, eligible, progress):
    if not voice.voice_python or not voice.voice_model_dir:
        return b"", {}
    jobs = _jobs(report)
    # Do not hold up the next hourly source check for a local recording.
    budget = report.observed + 3600 - time.time()
    if budget <= 0:
        return b"", {}
    due = time.monotonic() + budget
    first = min(due, time.monotonic() + 60)
    # A station that a person's service manager starts has the system's temporary
    # folder, where the commands of a Codex Keeper may write. What is read back
    # here goes on the air.
    with tempfile.TemporaryDirectory(prefix="radio-weather-", dir=voice.audio_dir) as temp:
        # Run the model once for the whole edition. No user activity can
        # start additional speech synthesis. Don't lose completed cities
        # when a busy machine reaches the end of the preparation window.
        child = await asyncio.create_subprocess_exec(
            voice.voice_python, "-B", str(Path(__file__).with_name("weather_voice.py")),
            "--model", str(voice.voice_model_dir), "--ffmpeg", voice.ffmpeg, "--output", temp,
            stdin=asyncio.subprocess.PIPE, stdout=asyncio.subprocess.PIPE,
            stderr=asyncio.subprocess.DEVNULL,
        )
        try:
            child.stdin.write(json.dumps(jobs).encode())
            child.stdin.close()
            # Start national playout once the first group is ready, or
            # after a minute even when the local engine is still loading.
            updates = 0
            while eligible() and time.monotonic() < due:
                try:
                    # Recheck withdrawal even if the model stops making progress.
                    left = (first or due) - time.monotonic()
                    line = await asyncio.wait_for(child.stdout.readline(), min(15, left))
                except TimeoutError:
                    if first is None or time.monotonic() < first:
                        continue
                else:
                    if not line:
                        break
                    if line.strip() != b"0":
                        updates += 1
                    if updates < len(AREAS) and (not first or time.monotonic() < first):
                        continue
                await progress(Path(temp), jobs)
                first = None
                updates = 0
            if not eligible():
                return b"", {}
            await asyncio.wait_for(child.wait(), min(15, due - time.monotonic()))
            if child.returncode:
                LOG.warning("Local weather synthesis exited early (%s)", child.returncode)
        except TimeoutError:
            LOG.warning("Local weather preparation window ended")
        finally:
            if child.returncode is None:
                try:
                    child.kill()
                except ProcessLookupError:
                    pass
                await child.wait()
        return await asyncio.to_thread(_read_closings, Path(temp), jobs)


def _read_closings(root, jobs):
    closing = (root / "0.mp3").read_bytes()
    if not 7 * 12000 <= len(closing) < 8 * 12000:
        raise ValueError("Invalid weather closing")
    endings = {}
    for code, text in jobs.items():
        path = root / f"{code}.mp3"
        if code and path.is_file() and path.stat().st_size == len(closing):
            endings[str(code)] = (text, path.read_bytes())
    return closing, endings


def _voices(voice, report: Report, national: str, closing: bytes, endings: dict) -> ObservationAudio:
    raw = read_private_file(voice.audio_dir / national, max_bytes=MAX_MP3_BYTES)
    prefix = _encode(voice.ffmpeg, raw)
    full = prefix + closing
    name = f"weather-{hashlib.sha256(full).hexdigest()}.mp3"
    target = voice.audio_dir / name
    _atomic_write_mp3(target, full)
    duration = probe_audio_duration(voice.ffmpeg, target)
    if not duration or abs(duration - len(full) / 12000) > 0.1:
        raise ValueError("Invalid national weather audio")
    lead = report.national()
    clip = StationClip(
        f"전국 날씨 · 기상청 {clock_word(report.observed)} 관측",
        lead + (" " + report.closing() if closing else ""), name, duration, None,
        Rotation(kind="weather", start=report.observed, end=report.expires),
    )
    return ObservationAudio(clip, lead, prefix, endings)


async def prepare(voice, report: Report, eligible, *, reader=None, publish=None):
    """`reader` speaks the national report. `voice` makes the regional endings and holds the files."""
    filename, _ = await (reader or voice).synthesize(
        "station", report.national(), language="ko", key=f"kma-{report.observed}", eligible=eligible,
    )
    if not filename or not eligible():
        return None
    primary = None
    has_closing = False

    async def edition(closing, endings):
        nonlocal primary, has_closing
        # Reuse the exact mastered audio and duration as new cities arrive.
        if primary is None or (closing and not has_closing):
            primary = await asyncio.to_thread(_voices, voice, report, filename, closing, endings)
            has_closing = bool(closing)
        return replace(primary, endings=endings)

    async def progress(root, jobs):
        if publish is None or not eligible():
            return
        try:
            closing, endings = await asyncio.to_thread(_read_closings, root, jobs)
        except (OSError, ValueError):
            if primary is not None:
                return
            closing, endings = b"", {}
        audio = await edition(closing, endings)
        if eligible():
            publish(audio)

    try:
        closing, endings = await _endings(voice, report, eligible, progress)
    except (ValueError, OSError, subprocess.SubprocessError):
        LOG.warning("Regional weather voices unavailable. Keeping the national report.")
        closing, endings = b"", {}
    if not eligible():
        return None
    return await edition(closing, endings)
