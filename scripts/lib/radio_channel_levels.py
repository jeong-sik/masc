"""Optional checks on the 48 kHz PCM already decoded for the aircheck."""

from __future__ import annotations

import hashlib
import math
import struct
import subprocess
from tempfile import TemporaryFile
from typing import BinaryIO

RATE = 48_000
BLOCK = RATE // 2
# Signed 16-bit samples below -60 dBFS in absolute value.
QUIET = 32


def scan(stream: BinaryIO, channels: int) -> dict:
    """Keep just one block and the worst interval for each measurement."""
    if channels not in (1, 2):
        raise ValueError("Expected mono or stereo PCM")
    sound = struct.Struct("<h" if channels == 1 else "<hh")
    size = sound.size * BLOCK
    digest = hashlib.sha256()
    quiet = [0] * channels
    longest = [(0, 0)] * channels
    frames = windows = active = cancelled = 0
    worst: tuple[int, int, int] | None = None
    previous = b""
    while raw := stream.read(size):
        if len(raw) < size:
            collected = bytearray(raw)
            while len(collected) < size and (more := stream.read(size - len(collected))):
                collected.extend(more)
            raw = bytes(collected)
        if len(raw) % sound.size:
            raise ValueError("Partial PCM sample frame")
        digest.update(raw)
        for pair in sound.iter_unpack(raw):
            frames += 1
            for i, sample in enumerate(pair):
                quiet[i] = quiet[i] + 1 if abs(sample) <= QUIET else 0
                if quiet[i] > longest[i][1] - longest[i][0]:
                    longest[i] = frames - quiet[i], frames

        if channels != 2 or frames < BLOCK:
            continue
        # Anchor a final partial window at EOF. Its overlap must not
        # double-count PCM samples, the digest or channel silence.
        if len(raw) < size:
            raw = previous[len(raw):] + raw
        previous = raw
        windows += 1
        power = summed = 0
        for left, right in sound.iter_unpack(raw):
            power += left * left + right * right
            summed += (left + right) ** 2
        # Compare mean stereo power to the power of (L+R)/2. Ignore
        # windows whose stereo RMS is below -60 dBFS.
        if power * 1_000_000 < 2 * BLOCK * 32768 ** 2:
            continue
        active += 1
        if not summed:
            cancelled += 1
        if worst is None or power * worst[2] > worst[1] * summed:
            worst = (frames - BLOCK, power, summed)

    if not frames:
        raise ValueError("Empty PCM output")
    mono: dict = {"windows": windows, "active": active, "cancelled": cancelled,
                  "status": "mono" if channels == 1 else "short" if not windows else "quiet",
                  "loss_db": None, "interval": None}
    if worst is not None:
        position, power, summed = worst
        mono.update(status="measured" if summed else "cancelled",
                    loss_db=10 * math.log10((2 * power) / summed) if summed else None,
                    interval=[position, position + BLOCK])
    return {
        "pcm_s16le_sha256": digest.hexdigest(), "rate": RATE, "frames": frames,
        "quiet_frames": longest, "mono": mono,
    }


def meter(command: list[str], outputs: list[str], channels: int) -> tuple[dict, str, str]:
    # stdout carries PCM only. Keep progress and detector logs separate
    # to avoid blocking on a full stderr pipe during long recordings.
    with TemporaryFile() as progress, TemporaryFile() as diagnostics:
        fd = progress.fileno()
        args = [*command, "-progress", f"pipe:{fd}", *outputs, "-f", "s16le", "pipe:1"]
        with subprocess.Popen(args, stdout=subprocess.PIPE, stderr=diagnostics, pass_fds=(fd,)) as child:
            assert child.stdout is not None
            try:
                levels = scan(child.stdout, channels)
                if child.wait():
                    raise subprocess.CalledProcessError(child.returncode, args)
            finally:
                if child.poll() is None:
                    child.kill()
        progress.seek(0)
        diagnostics.seek(0)
        return levels, progress.read().decode(), diagnostics.read().decode(errors="replace")
