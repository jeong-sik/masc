"""Audio for the private simulcast. A station web playback grant is not an export grant."""

from __future__ import annotations

import asyncio
import hashlib
import math
import sys
from array import array
from collections.abc import Callable, Iterable
from dataclasses import dataclass, field
from enum import StrEnum
from pathlib import Path

from audio_files import (
    LOCAL_TRACK_ID_RE,
    MAX_VOICE_BYTES,
    read_local_track_slice_safe,
    read_voice_safe,
    stat_voice_safe,
)
from listening import LocalMaster
from media_vault import MediaVault
from models import TrackSource
from studio_output import Permit

RATE = 48_000


def pcm_samples(block: bytes) -> array:
    samples = array("h", block)
    if sys.byteorder != "little":
        samples.byteswap()
    return samples


def _level(peak: float) -> float | None:
    return round(20 * math.log10(peak / 32768), 1) if peak else None


def _peak(samples: array) -> int:
    return max(max(samples), -min(samples))


def peak_dbfs(samples: array) -> float | None:
    return _level(_peak(samples))


class StereoMeter:
    """Sample peaks in consecutive half-seconds of delivered stereo input."""

    def __init__(self, fps: int):
        self.window = fps // 2
        self.left = self.right = self.summed = self.count = 0
        self.last_low: dict[str, object] | None = None
        self.latest: dict[str, object] | None = None
        self._cue: Cue | None = None
        self._first_frame = 0
        self._reminder: str | None = None

    def add(self, block: bytes | None, end_frame: int, cue: Cue | None) -> float | None:
        # The encoder sees every block, including those between two status
        # reads. Only the same uninterrupted recording can keep a reminder.
        if cue is not self._cue:
            if cue is None or not cue.same_recording(self._cue):
                self._first_frame = end_frame
                self._reminder = None
            self._cue = cue
        # None is one complete block of digital silence. Compute the mono
        # sum in Python integers, retaining the half sample until display.
        peak = 0
        if block is not None:
            samples = pcm_samples(block)
            left, right = samples[::2], samples[1::2]
            a, b = _peak(left), _peak(right)
            peak = max(a, b)
            if not a or not b:
                summed = peak
            elif left == right:
                summed = 2 * a
            else:
                summed = max(abs(x + y) for x, y in zip(left, right, strict=True))
            self.left = max(self.left, a)
            self.right = max(self.right, b)
            self.summed = max(self.summed, summed)
        if end_frame % self.window == 0:
            self._finish(end_frame)
        return _level(peak)

    def _finish(self, end_frame: int) -> None:
        # Compare before rounding. Both sides quiet belongs to the
        # ordinary input meter. A low mono peak alone cannot prove a fault.
        floor = 32768 / 1000  # -60 dBFS
        low = None
        if max(self.left, self.right) >= floor:
            if self.left < floor:
                low = "left"
            elif self.right < floor:
                low = "right"
            elif self.summed < 2 * floor:
                low = "mono"
            # A window straddling a cut can describe more than one source.
            single = self._cue is not None and self._first_frame <= end_frame - self.window + 1
            self._reminder = low if single else None
        if low:
            self.count += 1
            self.last_low = {"input": low, "end_frame": end_frame}
        self.latest = {
            "end_frame": end_frame,
            "peak_dbfs": [_level(self.left), _level(self.right), _level(self.summed / 2)],
            "low": low, "low_windows": self.count, "last_low": self.last_low,
        }
        if low is None and self._reminder:
            self.latest["low_before_pause"] = self._reminder
        self.left = self.right = self.summed = 0


class Sound(StrEnum):
    NONE = "none"
    UNAPPROVED = "unapproved"
    UNREADABLE = "unreadable"
    AIR = "air"
    ENDED = "ended"


@dataclass(frozen=True, slots=True)
class Speech:
    name: str


@dataclass(frozen=True, slots=True)
class PanelReply:
    name: str


@dataclass(frozen=True, slots=True)
class Local:
    root: Path
    path: str
    pin: str | None


@dataclass(frozen=True, slots=True)
class Vault:
    vault: MediaVault
    filename: str
    size: int
    digest: str


# Metadata belongs to the station thread. Whether a path really contains
# the approved bytes is decided on the I/O thread when the cue opens.
Masters = tuple[Local | Vault, ...]


@dataclass(frozen=True, slots=True)
class Cue:
    segment: str
    source: Speech | PanelReply | Masters
    start: float
    end: float

    @property
    def timing_key(self) -> tuple[str, float]:
        return self.segment, self.start

    def same_recording(self, other: Cue | None) -> bool:
        # Rescheduling the end of an item need not interrupt its decoder.
        return other is not None and self.timing_key == other.timing_key and self.source == other.source


def master(
    candidates: Iterable[tuple[dict, str | None]], permit: Permit,
    music: Path | None, vault: MediaVault | None,
) -> Masters | None:
    """The caller supplies the current track and the station's same-recording declarations."""
    choices: list[Local | Vault] = []
    for row, pin in candidates:
        tid = row["id"]
        match row["source"]:
            case TrackSource.LOCAL if music and LOCAL_TRACK_ID_RE.fullmatch(tid):
                path = row.get("local_path")
                if (isinstance(path, str) and Path(path).suffix.lower() == ".mp3"
                        and (pin is None or pin in permit.channel.approved)):
                    choices.append(Local(music, path, pin))
            case TrackSource.VAULT if vault:
                digest = tid.removeprefix("vault:")
                if digest in permit.channel.approved and (meta := vault.lookup_file_meta(digest)):
                    filename, mime, size = meta
                    if mime == "audio/mpeg" and 0 < size <= MAX_VOICE_BYTES:
                        choices.append(Vault(vault, filename, size, digest))
    return tuple(choices) or None


@dataclass(frozen=True, slots=True)
class Recording:
    audio: bytes = field(repr=False)
    current: Callable[[], bool]


def _approved(permit: Permit, cue: Cue) -> Recording | Sound:
    source = cue.source
    if isinstance(source, (Speech, PanelReply)):
        if isinstance(source, PanelReply) and not any(seg == cue.segment for seg, _ in permit.channel.panel_replies):
            return Sound.UNAPPROVED
        loaded = read_voice_safe(permit.audio_dir, source.name)
        if not loaded:
            return Sound.UNREADABLE
        stamp, audio = loaded
        digest = hashlib.sha256(audio).hexdigest()
        if isinstance(source, PanelReply):
            if (cue.segment, digest) not in permit.channel.panel_replies:
                return Sound.UNAPPROVED
        elif digest not in permit.channel.approved:
            return Sound.UNAPPROVED
        return Recording(audio, lambda: stat_voice_safe(permit.audio_dir, source.name) == stamp)
    # A local path without a catalogue pin can be an unapproved copy.
    # Try the other declared masters in station order before going silent.
    refusal = Sound.UNREADABLE
    for candidate in source:
        result = _read_master(permit, candidate)
        if isinstance(result, Recording):
            return result
        if result == Sound.UNAPPROVED:
            refusal = result
    return refusal


def _read_master(permit: Permit, source: Local | Vault) -> Recording | Sound:
    if isinstance(source, Vault):
        if source.digest not in permit.channel.approved:
            return Sound.UNAPPROVED

        def read(end: int) -> bytes | None:
            return source.vault.verify_and_read_slice(source.filename, source.size, source.digest, 0, end)

        data = read(source.size - 1)
        if data is None or len(data) != source.size:
            return Sound.UNREADABLE
        return Recording(data, lambda: read(0) is not None)

    # A local ID names a path, not its bytes. Verify the station pin (if any)
    # and the additional output grant, then watch the file identity on every
    # block. A changed file may never inherit its predecessor's permission.
    observed = read_local_track_slice_safe(source.root, source.path)
    if not observed or observed[1] != "audio/mpeg" or observed[0] > MAX_VOICE_BYTES:
        return Sound.UNREADABLE
    size = observed[0]
    part = read_local_track_slice_safe(source.root, source.path, 0, size - 1, expected_total=size)
    if not part or part[2] is None:
        return Sound.UNREADABLE
    digest = hashlib.sha256(part[2]).hexdigest()
    if digest not in permit.channel.approved or (source.pin is not None and digest != source.pin):
        return Sound.UNAPPROVED
    pinned = LocalMaster(digest)

    def current() -> bool:
        return read_local_track_slice_safe(source.root, source.path, expected_total=size, master=pinned) is not None

    return Recording(part[2], current) if current() else Sound.UNREADABLE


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
        self.sample_bytes = 2 * permit.channel.audio_channels  # interleaved signed 16-bit PCM
        self.silence = bytes(samples * self.sample_bytes)
        self.cue: Cue | None = None
        self.decoder: asyncio.subprocess.Process | None = None
        self.current: Callable[[], bool] | None = None
        self.position = 0
        self.state = Sound.NONE

    async def close(self) -> None:
        if self.decoder is not None:
            await reap(self.decoder)
            self.decoder = None
        self.current = None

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
        self.current = source.current
        self.position = max(0, round((at - cue.start) * RATE))
        # Seek after the pipe input. Only the exact bytes checked above reach
        # the decoder. No filenames, URLs, device inputs or playlists.
        # FFmpeg's duration parser requires decimal seconds for tiny seeks.
        self.decoder = await asyncio.create_subprocess_exec(
            self.permit.encoder, "-nostdin", "-loglevel", "error", "-xerror",
            "-protocol_whitelist", "pipe", "-f", "mp3", "-threads", "1", "-i", "pipe:0",
            "-ss", f"{self.position / RATE:.6f}", "-vn", "-ac", str(self.permit.channel.audio_channels), "-ar", str(RATE),
            "-f", "s16le", "pipe:1", stdin=asyncio.subprocess.PIPE, stdout=asyncio.subprocess.PIPE,
            stderr=asyncio.subprocess.DEVNULL,
        )
        assert self.decoder.stdin is not None
        self.decoder.stdin.write(source.audio)
        self.decoder.stdin.close()

    async def block(self, cue: Cue | None, at: float) -> bytes:
        # The first picture can arrive during this block. Pad just the
        # samples before the cue, preserving the very start of the MP3.
        lead = max(0, round((cue.start - at) * RATE)) * self.sample_bytes if cue else 0
        if cue and (lead >= len(self.silence) or at >= cue.end):
            cue = None
        offset = round((at - cue.start) * RATE) if cue else 0
        if cue != self.cue:
            if (cue and self.decoder and cue.same_recording(self.cue)
                    and abs(offset - self.position) * self.sample_bytes < len(self.silence) / 2):
                # Keep the decoder for a new end at the next slot. If this
                # slot was already read and discarded, seek back to it.
                self.cue = cue
            else:
                await self._open(cue, at)
        if not cue or not self.decoder:
            return self.silence
        # The output clock counts samples, not timer wakeups. Seek afresh on
        # an actual station clock jump, never repeat or cut PCM for jitter.
        if abs(offset - self.position) * self.sample_bytes > len(self.silence):
            await self._open(cue, at)
        decoder = self.decoder
        if decoder is None:
            return self.silence
        assert decoder.stdout is not None
        remaining = max(0, round((cue.end - cue.start) * RATE) - self.position)
        size = min(len(self.silence) - lead, remaining * self.sample_bytes)
        assert self.current is not None
        current = self.current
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
        if not await asyncio.to_thread(current):
            self.state = Sound.UNREADABLE
            await self.close()
            return self.silence
        self.position += size // self.sample_bytes
        return (self.silence[:lead] + raw).ljust(len(self.silence), b"\0")


async def check_input(permit: Permit, cue: Cue | None, at: float) -> dict[str, object]:
    """Measure up to one second of the same PCM a new HLS sender would receive."""
    if cue is None or not cue.start <= at < cue.end:
        return {"sound": Sound.NONE}
    offset = round((at - cue.start) * RATE)
    frames = min(RATE, round((cue.end - cue.start) * RATE) - offset)
    if frames < 1:
        return {"sound": Sound.ENDED}
    track = Soundtrack(permit, frames)
    try:
        block = await track.block(cue, at)
    finally:
        await track.close()
    if track.state not in (Sound.AIR, Sound.ENDED):
        return {"sound": track.state}
    channels = permit.channel.audio_channels
    samples = pcm_samples(block)
    return {
        "sound": track.state, "sample_rate": RATE, "frames": frames, "offset": offset,
        "peak_dbfs": [peak_dbfs(samples[i::channels]) for i in range(channels)],
    }
