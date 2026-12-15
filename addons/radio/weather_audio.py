"""Produce a national bulletin and optional, time-aligned Korean endings."""

from __future__ import annotations

import asyncio
from dataclasses import dataclass
import hashlib
import json
import logging
from pathlib import Path
import time
import subprocess
import tempfile

from models import read_private_file
from spot_mix import probe_audio_duration
from station_breaks import StationClip, Rotation
from voice import MAX_MP3_BYTES, _atomic_write_mp3
from weather_kma import Report, clock_word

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
    result = subprocess.run([
        ffmpeg, "-nostdin", "-v", "error", "-i", "-", "-vn", "-ar", "44100", "-ac", "1",
        "-b:a", "96k", "-reservoir", "0", "-write_xing", "0", "-id3v2_version", "0",
        "-map_metadata", "-1", "-f", "mp3", "-",
    ], input=source, capture_output=True, check=True, timeout=30)
    if not result.stdout:
        raise ValueError("No national voice")
    return result.stdout


async def _endings(voice, report: Report):
    if not voice.voice_python or not voice.voice_model_dir:
        return b"", {}
    jobs = {0: report.closing(), **{k: r.local() for k, r in report.readings.items()}}
    with tempfile.TemporaryDirectory() as temp:
        # Run the model once for the whole edition. No user activity can
        # start additional speech synthesis. Don't lose completed cities
        # when a busy machine reaches the end of the preparation window.
        child = await asyncio.create_subprocess_exec(
            voice.voice_python, "-B", str(Path(__file__).with_name("weather_voice.py")),
            "--model", str(voice.voice_model_dir), "--ffmpeg", voice.ffmpeg, "--output", temp,
            stdin=asyncio.subprocess.PIPE, stdout=asyncio.subprocess.DEVNULL,
            stderr=asyncio.subprocess.DEVNULL,
        )
        try:
            budget = min(15 * 60, max(0, report.expires - time.time() - 60))
            await asyncio.wait_for(child.communicate(json.dumps(jobs).encode()), budget)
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


async def prepare(voice, report: Report, eligible):
    filename, _ = await voice.synthesize(
        "station", report.national(), language="ko", key=f"kma-{report.observed}", eligible=eligible,
    )
    if not filename or not eligible():
        return None
    try:
        closing, endings = await _endings(voice, report)
    except (ValueError, OSError, subprocess.SubprocessError):
        LOG.warning("Regional weather voices unavailable. Keeping the national report.")
        closing, endings = b"", {}
    if not eligible():
        return None
    return await asyncio.to_thread(_voices, voice, report, filename, closing, endings)
