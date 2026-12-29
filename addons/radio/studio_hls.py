"""A removable, loopback-only HLS output of the studio's latest accepted picture."""

from __future__ import annotations

import asyncio
from collections.abc import Callable
from enum import StrEnum
import logging
from pathlib import Path
import re
import socket
import tempfile
import time
from typing import TYPE_CHECKING

from studio_sound import RATE, Output, Permit, Soundtrack, reap

if TYPE_CHECKING:
    from studio_stream import Frame

LOG = logging.getLogger("radio.studio")
# Closed two-second GOPs. Keep six complete segments visible and retain
# removed media for another playlist plus one segment (RFC 8216 §6.2.2).
SEGMENT_SECONDS = 2
WINDOW = 6
PLAYLISTS = ("tv.m3u8", "radio.m3u8")
SEGMENT = re.compile(r"(tv|radio)-[0-9]+\.ts")


class State(StrEnum):
    STARTING = "starting"
    LIVE = "live"
    REVOKED = "revoked"
    FAILED = "failed"
    CLOSED = "closed"


async def _slate(encoder: str) -> bytes:
    # No previous caption may survive a cut while its replacement is being
    # drawn. Colour bars have no dependency on fonts or external media.
    process = await asyncio.create_subprocess_exec(
        encoder, "-nostdin", "-loglevel", "error", "-f", "lavfi", "-i", "smptebars=size=960x540",
        "-frames:v", "1", "-threads", "1", "-c:v", "mjpeg", "-q:v", "3", "-f", "mjpeg", "pipe:1",
        stdout=asyncio.subprocess.PIPE, stderr=asyncio.subprocess.DEVNULL,
    )
    try:
        image, _ = await process.communicate()
        if process.returncode or not image:
            raise OSError("Could not encode colour bars")
        return image
    finally:
        await reap(process)


async def _start(encoder: str, folder: Path, audio: socket.socket, fps: int) -> asyncio.subprocess.Process:
    # Both inputs have a sample-count clock. There is exactly one PCM block
    # per picture, even when a source is muted or a console misses a frame.
    return await asyncio.create_subprocess_exec(
        encoder, "-nostdin", "-loglevel", "error", "-xerror", "-filter_threads", "1",
        "-f", "image2pipe", "-c:v", "mjpeg", "-threads", "1", "-max_pixels", str(960 * 540),
        "-probesize", "32", "-analyzeduration", "0", "-framerate", str(fps), "-i", "pipe:0",
        "-f", "s16le", "-ar", str(RATE), "-ac", "1", "-probesize", "32", "-analyzeduration", "0",
        "-i", f"pipe:{audio.fileno()}", "-map", "0:v:0", "-map", "1:a:0", "-map", "1:a:0",
        "-vf", "scale=960:540,setsar=1,format=yuv420p",
        "-c:v", "libx264", "-threads:v", "1", "-preset", "veryfast", "-tune", "zerolatency",
        "-crf", "20", "-maxrate", "2200k", "-bufsize", "4400k",
        "-flags:v", "+cgop", "-g", str(SEGMENT_SECONDS * fps), "-sc_threshold", "0",
        "-c:a", "aac", "-b:a", "96k", "-f", "hls", "-hls_time", str(SEGMENT_SECONDS),
        "-hls_list_size", str(WINDOW), "-hls_delete_threshold", str(WINDOW + 1),
        "-hls_flags", "independent_segments+temp_file+delete_segments+program_date_time",
        "-var_stream_map", "v:0,a:0,name:tv a:1,name:radio", "-hls_segment_filename", "%v-%09d.ts",
        "%v.m3u8", cwd=folder, pass_fds=(audio.fileno(),), stdin=asyncio.subprocess.PIPE,
        stdout=asyncio.subprocess.DEVNULL, stderr=asyncio.subprocess.DEVNULL,
    )


class Simulcast:
    """One publisher, one directory, no paths supplied by the browser."""

    def __init__(
        self, output: Output, permit: Permit, channel: str, identity: str,
        latest: Callable[[], Frame | None], clock: Callable[[], float], fps: int, timeout: float,
    ):
        self.output = output
        self.permit = permit
        self.channel = channel
        self.base = f"/studio/output/{channel}/{identity}/"
        self.latest = latest
        self.clock = clock
        self.fps = fps
        self.timeout = timeout
        self.sound = Soundtrack(permit, RATE // fps)
        self.state = State.STARTING
        self.folder: Path | None = None
        self.frames = 0
        self.slate_frames = 0
        self.silent_blocks = 0
        self.task: asyncio.Task[None] | None = None

    def start(self) -> None:
        if self.task is None:
            self.task = asyncio.create_task(self._run())

    def report(self) -> dict[str, object]:
        return {
            "state": self.state, "sound": self.sound.state, "frames": self.frames,
            "slate_frames": self.slate_frames, "silent_blocks": self.silent_blocks,
            "playlists": {name.split(".")[0]: self.base + name for name in PLAYLISTS}
            if self.state == State.LIVE else None,
        }

    async def close(self) -> None:
        self.state = State.CLOSED
        if self.task is not None:
            self.task.cancel()
            await asyncio.gather(self.task, return_exceptions=True)

    async def read(self, name: str) -> tuple[bytes, str] | None:
        folder = self.folder
        if self.state != State.LIVE or not folder:
            return None
        if name in PLAYLISTS:
            mime = "application/vnd.apple.mpegurl"
        elif SEGMENT.fullmatch(name):
            mime = "video/mp2t"
        else:
            return None
        try:
            body = await asyncio.to_thread((folder / name).read_bytes)
        except FileNotFoundError:
            return None
        # A stop or a permission edit can race a disk read.
        if await asyncio.to_thread(self.output.permission, self.channel) != self.permit:
            self.state = State.REVOKED
        return (body, mime) if self.state == State.LIVE else None

    async def _run(self) -> None:
        try:
            with tempfile.TemporaryDirectory(prefix="radio-output-") as temp:
                folder = Path(temp)
                sender, reader = socket.socketpair()
                with sender, reader:
                    sender.setblocking(False)
                    async with asyncio.timeout(self.timeout):
                        bars = await _slate(self.permit.encoder)
                        process = await _start(self.permit.encoder, folder, reader, self.fps)
                    reader.close()
                    try:
                        self.folder = folder
                        await self._encode(process, sender, bars, folder)
                    finally:
                        self.folder = None
                        await reap(process)
        except Exception:
            self.state = State.FAILED
            LOG.exception("Local HLS stopped on %s. The studio feed is independent.", self.channel)
        finally:
            await self.sound.close()

    async def _encode(self, process: asyncio.subprocess.Process, sender: socket.socket, bars: bytes, folder: Path) -> None:
        assert process.stdin is not None
        loop = asyncio.get_running_loop()
        started = time.monotonic()
        while self.state in (State.STARTING, State.LIVE):
            due = started + self.frames / self.fps
            await asyncio.sleep(max(0, due - time.monotonic()))
            async with asyncio.timeout_at(loop.time() + self.timeout - (time.monotonic() - due)):
                frame = self.latest()
                cue = frame.programme.cue if frame else None
                block = await self.sound.block(cue, self.clock())
                if await asyncio.to_thread(self.output.permission, self.channel) != self.permit:
                    self.state = State.REVOKED
                    return
                # The encoder never queues pictures. A cut during MP3
                # decoding drops both halves, including the outgoing audio.
                current = self.latest()
                if not current or not frame or current.programme.cue != cue:
                    block = self.sound.silence
                if current is None:
                    self.slate_frames += 1
                if block == self.sound.silence:
                    self.silent_blocks += 1
                process.stdin.write(current.jpeg if current else bars)
                await process.stdin.drain()
                await loop.sock_sendall(sender, block)
                self.frames += 1
                if self.state == State.STARTING and all((folder / name).is_file() for name in PLAYLISTS):
                    self.state = State.LIVE
