"""Audio for the private simulcast. A station web playback grant is not an export grant."""

from __future__ import annotations

import asyncio
from dataclasses import dataclass
from enum import StrEnum
import hashlib
from pathlib import Path
import tomllib

from audio_files import AudioStamp, read_voice_safe, stat_voice_safe
from media_vault import HEX64_RE
from models import read_private_file, slug

RATE = 48_000
SAMPLE_BYTES = 2  # mono signed 16-bit little endian
PROFILE = "studio-output.toml"


class Disabled(StrEnum):
    OFF = "off"
    INVALID = "invalid"
    NO_ENCODER = "no_encoder"


class Sound(StrEnum):
    NONE = "none"
    UNAPPROVED = "unapproved"
    UNREADABLE = "unreadable"
    AIR = "air"
    ENDED = "ended"


@dataclass(frozen=True, slots=True)
class Permit:
    encoder: str
    audio_dir: Path
    approved: frozenset[str]


@dataclass(frozen=True, slots=True)
class Output:
    directory: Path | None
    audio_dir: Path
    encoder: str | None

    def permission(self, channel: str) -> Permit | Disabled:
        if self.directory is None:
            return Disabled.OFF
        try:
            raw = read_private_file(self.directory / PROFILE, secret=True)
            spec = tomllib.loads(raw.decode("utf-8"))
            if spec.keys() != {"channels"} or not isinstance(spec["channels"], dict):
                return Disabled.INVALID
            approved = None
            for name, row in spec["channels"].items():
                slug(name, "channel")
                if not isinstance(row, dict) or row.keys() != {"approved_sha256"}:
                    return Disabled.INVALID
                pins = row["approved_sha256"]
                if not isinstance(pins, list) or not pins or not all(
                    isinstance(pin, str) and HEX64_RE.fullmatch(pin) for pin in pins
                ) or len(set(pins)) != len(pins):
                    return Disabled.INVALID
                if name == channel:
                    approved = frozenset(pins)
        except FileNotFoundError:
            return Disabled.OFF
        except (OSError, ValueError, RecursionError):
            return Disabled.INVALID
        if approved is None:
            return Disabled.OFF
        if not self.encoder:
            return Disabled.NO_ENCODER
        return Permit(self.encoder, self.audio_dir, approved)


@dataclass(frozen=True, slots=True)
class Cue:
    segment: str
    name: str
    start: float
    end: float


def _approved(permit: Permit, cue: Cue) -> tuple[AudioStamp, bytes] | Sound:
    loaded = read_voice_safe(permit.audio_dir, cue.name)
    if loaded is None:
        return Sound.UNREADABLE
    if hashlib.sha256(loaded[1]).hexdigest() not in permit.approved:
        return Sound.UNAPPROVED
    return loaded


async def reap(process: asyncio.subprocess.Process) -> None:
    if process.returncode is None:
        try:
            process.kill()
        except ProcessLookupError:
            pass
    # A decoder can be paused on a full stdout transport when its cue is cut.
    if process.stdout is not None:
        await process.stdout.read()
    await process.wait()


class Soundtrack:
    """One bounded pipe follows the current approved station MP3, including late joins."""

    def __init__(self, permit: Permit, samples: int):
        self.permit = permit
        self.silence = bytes(samples * SAMPLE_BYTES)
        self.cue: Cue | None = None
        self.decoder: asyncio.subprocess.Process | None = None
        self.stamp: AudioStamp | None = None
        self.position = 0
        self.state = Sound.NONE

    async def close(self) -> None:
        if self.decoder is not None:
            await reap(self.decoder)
            self.decoder = None

    async def _open(self, cue: Cue | None, at: float) -> None:
        await self.close()
        self.cue = cue
        self.state = Sound.NONE
        if cue is None:
            return
        source = await asyncio.to_thread(_approved, self.permit, cue)
        if isinstance(source, Sound):
            self.state = source
            return
        self.stamp, audio = source
        self.position = max(0, round((at - cue.start) * RATE))
        # Seek after the pipe input. Only the exact bytes checked above reach
        # the decoder. No filenames, URLs, device inputs or playlists.
        self.decoder = await asyncio.create_subprocess_exec(
            self.permit.encoder, "-nostdin", "-loglevel", "error", "-xerror",
            "-protocol_whitelist", "pipe", "-f", "mp3", "-threads", "1", "-i", "pipe:0",
            "-ss", str(self.position / RATE), "-vn", "-ac", "1", "-ar", str(RATE),
            "-f", "s16le", "pipe:1", stdin=asyncio.subprocess.PIPE, stdout=asyncio.subprocess.PIPE,
            stderr=asyncio.subprocess.DEVNULL,
        )
        assert self.decoder.stdin is not None
        self.decoder.stdin.write(audio)
        self.decoder.stdin.close()

    async def block(self, cue: Cue | None, at: float) -> bytes:
        if cue and not cue.start <= at < cue.end:
            cue = None
        if cue != self.cue:
            await self._open(cue, at)
        if not cue or not self.decoder:
            return self.silence
        # The output clock counts samples, not timer wakeups. Seek afresh on
        # an actual station clock jump, never repeat or cut PCM for jitter.
        if abs(round((at - cue.start) * RATE) - self.position) * SAMPLE_BYTES > len(self.silence):
            await self._open(cue, at)
        decoder = self.decoder
        if decoder is None:
            return self.silence
        assert decoder.stdout is not None
        size = min(len(self.silence), max(0, round((cue.end - cue.start) * RATE) - self.position) * SAMPLE_BYTES)
        try:
            raw = await decoder.stdout.readexactly(size)
            self.state = Sound.AIR
        except asyncio.IncompleteReadError as exc:
            raw = exc.partial
            if await decoder.wait() != 0:
                self.state = Sound.UNREADABLE
                raw = b""
            else:
                self.state = Sound.ENDED
            await self.close()
        if await asyncio.to_thread(stat_voice_safe, self.permit.audio_dir, cue.name) != self.stamp:
            self.state = Sound.UNREADABLE
            await self.close()
            return self.silence
        self.position += size // SAMPLE_BYTES
        return raw.ljust(len(self.silence), b"\0")
