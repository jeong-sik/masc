"""A removable, loopback-only HLS output of the studio's latest accepted picture."""

from __future__ import annotations

import asyncio
import logging
import re
import socket
import tempfile
from collections.abc import Awaitable, Callable
from enum import StrEnum
from pathlib import Path
from typing import TYPE_CHECKING, TypedDict

from studio_output import STUDIO, Output, Permit, Picture
from studio_sound import (
    RATE,
    PanelReply,
    Soundtrack,
    StereoMeter,
    pcm_samples,
    peak_dbfs,
    reap,
)

if TYPE_CHECKING:
    from studio_sound import Cue
    from studio_stream import Frame

LOG = logging.getLogger("radio.studio")
# Closed two-second GOPs. Keep six complete segments visible and retain
# removed media for another playlist plus one segment (RFC 8216 §6.2.2).
SEGMENT_SECONDS = 2
# Only the HLS writer can absorb a late cut. Never hold the station clock,
# private screens or user input waiting for the publisher's first new JPEG.
CUT_WAIT = SEGMENT_SECONDS
WINDOW = 6
SILENCE_HISTORY_LIMIT = 12
PLAYLISTS = ("tv.m3u8", "radio.m3u8")
SEGMENT = re.compile(r"(tv|radio)-[0-9]+\.m4s")
INIT = re.compile(r"init_(tv|radio)\.mp4")


class State(StrEnum):
    STARTING = "starting"
    LIVE = "live"
    REVOKED = "revoked"
    FAILED = "failed"
    CLOSED = "closed"


async def _slate(encoder: str, picture: Picture) -> bytes:
    # No previous caption may survive a cut while its replacement is being
    # drawn. Colour bars have no dependency on fonts or external media.
    process = await asyncio.create_subprocess_exec(
        encoder, "-nostdin", "-loglevel", "error", "-f", "lavfi", "-i", f"smptebars=size={picture.dimensions}",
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


async def _start(
    encoder: str, folder: Path, audio: socket.socket, picture: Picture, *, channels: int,
) -> asyncio.subprocess.Process:
    # Both inputs have a sample-count clock. There is exactly one PCM block
    # per picture, even when a source is muted or a console misses a frame.
    return await asyncio.create_subprocess_exec(
        encoder, "-nostdin", "-loglevel", "error", "-xerror", "-filter_threads", "1",
        "-f", "image2pipe", "-c:v", "mjpeg", "-threads", "1", "-max_pixels", str(picture.width * picture.height),
        "-probesize", "32", "-analyzeduration", "0", "-framerate", str(picture.fps), "-i", "pipe:0",
        "-f", "s16le", "-ar", str(RATE), "-ac", str(channels), "-probesize", "32", "-analyzeduration", "0",
        "-i", f"pipe:{audio.fileno()}", "-map", "0:v:0", "-map", "1:a:0", "-map", "1:a:0",
        "-vf", f"scale={picture.width}:{picture.height},setsar=1,format=yuv420p",
        "-c:v", "libx264", "-threads:v", "2" if picture.height >= 1080 else "1",
        "-preset", "superfast" if picture.height >= 1080 else "veryfast", "-tune", "zerolatency",
        "-crf", "20", "-maxrate", f"{picture.peak_kbps}k", "-bufsize", f"{picture.peak_kbps * 2}k",
        "-flags:v", "+cgop", "-g", str(SEGMENT_SECONDS * picture.fps), "-sc_threshold", "0",
        "-c:a", "aac", "-b:a", f"{96 * channels}k", "-f", "hls", "-hls_time", str(SEGMENT_SECONDS),
        "-hls_list_size", str(WINDOW), "-hls_delete_threshold", str(WINDOW + 1),
        "-hls_flags", "independent_segments+temp_file+delete_segments+program_date_time",
        "-hls_segment_type", "fmp4", "-hls_fmp4_init_filename", "init_%v.mp4",
        "-var_stream_map", "v:0,a:0,name:tv a:1,name:radio", "-hls_segment_filename", "%v-%09d.m4s",
        "%v.m3u8", cwd=folder, pass_fds=(audio.fileno(),), stdin=asyncio.subprocess.PIPE,
        stdout=asyncio.subprocess.DEVNULL, stderr=asyncio.subprocess.DEVNULL,
    )


class Silence(TypedDict):
    """A half-open range of zero PCM blocks, split at changes of input state."""

    start_frame: int
    end_frame: int
    state: str


class Simulcast:
    """One publisher, one directory, no paths supplied by the browser."""

    def __init__(
        self, output: Output, permit: Permit, channel: str, identity: str,
        latest: Callable[[], Frame | None], next_frame: Callable[[int | None], Awaitable[None]],
        clock: Callable[[], float], timeout: float,
    ):
        self.output = output
        self.permit = permit
        self.channel = channel
        self.base = f"/studio/output/{channel}/{identity}/"
        self.latest = latest
        self.clock = clock
        self.next_frame = next_frame
        self.picture = permit.channel.picture
        self.timeout = timeout
        self.sound = Soundtrack(permit, RATE // self.picture.fps)
        self.stereo = StereoMeter(self.picture.fps) if permit.channel.audio_channels == 2 else None
        self.state = State.STARTING
        self.folder: Path | None = None
        self.frames = 0
        self.slate_frames = 0
        self.held_frames = 0
        self.max_cut_wait = 0.0
        self._audio_timing: tuple[str, float] | None = None
        # At most one ID per approved answer. An older fragment can
        # outlive its playlist entry and still contain the guest's voice.
        self._included: set[str] = set()
        self._advance = 0.0
        self.encoder_late = 0.0
        self.max_encoder_late = 0.0
        self._lower_input = False
        self.reductions = 0
        self.silent_blocks = 0
        self.silent_run = 0
        self.max_silent_run = 0
        self.silence_count = 0
        self._recent: tuple[Silence, ...] = ()
        self._quiet: tuple[int, str] | None = None
        self.last_interval: dict[str, int] | None = None
        self._at_interval = (0, 0, 0)
        self.peak_dbfs: float | None = None
        self.task: asyncio.Task[None] | None = None

    def start(self) -> None:
        if self.task is None:
            self.task = asyncio.create_task(self._run())

    @property
    def input_fps(self) -> int:
        if self._lower_input and self.state in (State.STARTING, State.LIVE):
            return STUDIO.fps
        return self.picture.fps

    def report(self, *, seen_silences: int | None = None) -> dict[str, object]:
        result: dict[str, object] = {
            "state": self.state, "sound": self.sound.state, "frames": self.frames,
            **self.permit.channel.format(),
            "held_frames": self.held_frames, "pcm_peak_dbfs": self.peak_dbfs,
            "silent_ms": round(1000 * self.silent_run / self.picture.fps),
            "max_silent_ms": round(1000 * self.max_silent_run / self.picture.fps),
            "max_cut_wait_ms": round(self.max_cut_wait * 1000, 1),
            "cue_advance_ms": round(self._advance * 1000, 1),
            "encoder_late_ms": round(self.encoder_late * 1000, 1),
            "input_fps_limit": self.input_fps, "input_reductions": self.reductions,
            "max_encoder_late_ms": round(self.max_encoder_late * 1000, 1),
            "slate_frames": self.slate_frames, "silent_blocks": self.silent_blocks,
            "last_interval": self.last_interval,
            "playlists": {name.split(".")[0]: self.base + name for name in PLAYLISTS}
            if self.state == State.LIVE else None,
        }
        if self.state == State.LIVE and self.stereo and self.stereo.latest:
            result["stereo_input"] = self.stereo.latest
        # The status endpoint always gets a complete snapshot. A publisher
        # need not receive the same history with every JPEG request.
        # A recorder can finish while the input is still silent. Take
        # that half-open range only for a full status read.
        if seen_silences is None and self._quiet is not None:
            start, reason = self._quiet
            result["silent_input"] = Silence(start_frame=start, end_frame=self.frames, state=reason)
        if seen_silences != self.silence_count:
            result["silence_history"] = {"completed": self.silence_count, "recent": self._recent}
        return result

    def _silence(self, state: str | None) -> None:
        if self._quiet is not None:
            start, previous = self._quiet
            if previous == state:
                return
            done = Silence(start_frame=start, end_frame=self.frames, state=previous)
            self._recent = (done, *self._recent[:SILENCE_HISTORY_LIMIT - 1])
            self.silence_count += 1
        self._quiet = (self.frames, state) if state is not None else None

    def _meter(self, block: bytes, cue: Cue | None) -> None:
        # The block at the encoder input. True peak and programme loudness
        # require a separate measurement of the decoded output.
        silent = block == self.sound.silence
        if self.stereo:
            self.peak_dbfs = self.stereo.add(None if silent else block, self.frames + 1, cue)
        else:
            self.peak_dbfs = None if silent else peak_dbfs(pcm_samples(block))
        if silent:
            self.silent_blocks += 1
            self.silent_run += 1
            self.max_silent_run = max(self.max_silent_run, self.silent_run)
        else:
            self.silent_run = 0

    def _delivered(self, number: int | None, previous: int | None, block: bytes, late: float,
                   *, same_cue: bool = True) -> None:
        # Count only complete pairs passed to the encoder. A new input
        # means the console submitted another JPEG, even for a still.
        if number is None:
            self.slate_frames += 1
        elif number == previous:
            self.held_frames += 1
        # A cut during I/O can replace a decoded block with silence. Do not
        # attribute that block to the old recording, even if it was denied.
        reason = "slate" if number is None else self.sound.state if same_cue else "cut"
        self._meter(block, self.sound.cue if reason == "air" else None)
        self._silence(reason if self.silent_run else None)
        self.frames += 1
        self.encoder_late = max(0.0, late)
        self.max_encoder_late = max(self.max_encoder_late, self.encoder_late)
        # Leave the output clock and PCM untouched. When the write queue
        # costs half a segment, ask the browser for fewer fresh JPEGs until
        # the encoder has recovered to within a quarter of a segment.
        if self._lower_input:
            if self.encoder_late <= SEGMENT_SECONDS / 4:
                self._lower_input = False
        elif self.picture.fps > STUDIO.fps and self.encoder_late >= SEGMENT_SECONDS / 2:
            self._lower_input = True
            self.reductions += 1
        length = SEGMENT_SECONDS * self.picture.fps
        if self.frames % length == 0:
            old_held, old_slate, old_silent = self._at_interval
            held = self.held_frames - old_held
            slate = self.slate_frames - old_slate
            self.last_interval = {
                "seconds": SEGMENT_SECONDS, "end_frame": self.frames,
                "fresh": length - held - slate, "held": held, "slate": slate,
                "silent": self.silent_blocks - old_silent,
            }
            self._at_interval = self.held_frames, self.slate_frames, self.silent_blocks

    async def close(self) -> None:
        self.state = State.CLOSED
        if self.task is not None:
            self.task.cancel()
            await asyncio.gather(self.task, return_exceptions=True)

    def check_replies(self, current: Callable[[str], bool]) -> bool:
        if self.state in (State.STARTING, State.LIVE) and not all(current(seg) for seg in self._included):
            self.state = State.REVOKED
        return self.state != State.REVOKED

    async def read(self, name: str) -> tuple[bytes, str] | None:
        folder = self.folder
        if self.state != State.LIVE or not folder:
            return None
        if name in PLAYLISTS:
            mime = "application/vnd.apple.mpegurl"
        elif match := SEGMENT.fullmatch(name) or INIT.fullmatch(name):
            mime = "video/mp4" if match[1] == "tv" else "audio/mp4"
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
                        bars = await _slate(self.permit.encoder, self.picture)
                        process = await _start(
                            self.permit.encoder, folder, reader, self.picture, channels=self.permit.channel.audio_channels,
                        )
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
            self._silence(None)
            await self.sound.close()

    async def _next(self, until: float, previous: int | None = None) -> Frame | None:
        try:
            async with asyncio.timeout_at(until):
                await self.next_frame(previous)
        except TimeoutError:
            pass
        return self.latest()

    async def _audio(self, cue: Cue | None, at: float) -> bytes:
        # A cut during a JPEG wait or an I/O check can put the first new
        # title in a slot just before its cue. Only align a cue that has
        # actually started. A late join still seeks to the station offset.
        if cue and at < cue.start and self.clock() < cue.start:
            cue = None
        timing = cue.timing_key if cue is not None else None
        if timing != self._audio_timing:
            self._audio_timing = timing
            self._advance = 0.0
            if cue and 0 < cue.start - at <= 2 / self.picture.fps:
                self._advance = cue.start - at
        # Keep the same phase for this cue. Recomputing on the next slot
        # would either insert another lead-in or seek backwards into it.
        return await self.sound.block(cue, at + self._advance)

    async def _sample(self, due: float, previous: int | None, slate: bool) -> tuple[Frame | None, bytes]:
        loop = asyncio.get_running_loop()
        now = loop.time()
        at = self.clock() - (now - due)
        # Let a late publisher catch the cut, but reserve at least half
        # of the remaining write budget for the sound, permission check
        # and both pipes. Otherwise the outer timeout can kill the encoder
        # before it gets to send even one emergency frame.
        remaining = max(0.0, due + self.timeout - now)
        cut_deadline = now + min(CUT_WAIT, remaining / 2)
        frame = self.latest()
        if frame and frame.number == previous and loop.time() < due + 1 / self.picture.fps:
            # A slightly late JPEG still fits in the current interval.
            # Sampling immediately would repeat the old one and skip the
            # following picture when the two clocks move back into phase.
            frame = await self._next(due + 1 / self.picture.fps, previous)
        cue = block = None
        while True:
            if not frame and not slate and loop.time() < cut_deadline:
                # A new scene and fonts may take longer. Pay this delay
                # once per cut, inside the HLS segment. Keep the original
                # sample time as the encoder regains the station clock.
                waiting = loop.time()
                frame = await self._next(cut_deadline)
                self.max_cut_wait = max(self.max_cut_wait, loop.time() - waiting)
            source = frame.programme.cue if frame else None
            if block is None or cue != source:
                cue = source
                block = await self._audio(cue, at)
            permission = await asyncio.to_thread(self.output.permission, self.channel)
            if permission != self.permit or self.state == State.REVOKED:
                self.state = State.REVOKED
                return None, self.sound.silence
            # A cut can also happen during decoder or file I/O. Never
            # combine the new picture with the previous speaker's sound.
            current = self.latest()
            if current and current.programme.cue == cue:
                # A stalled encoder can be several seconds behind the live
                # publisher. Do not backdate a new title into silent blocks
                # before its cue. Use the same sample rounding and phase as
                # the soundtrack, including a cut within the current block.
                start = current.programme.start
                if start is not None and start > at:
                    lead = round((start - (at + self._advance)) * RATE)
                    if lead >= RATE // self.picture.fps or start > self.clock():
                        return None, self.sound.silence
                if cue and isinstance(cue.source, PanelReply) and block != self.sound.silence:
                    # Arm the stop before either pipe can yield to a
                    # retraction, including the first audible block.
                    self._included.add(cue.segment)
                return current, block
            if (not frame and not current) or loop.time() >= cut_deadline:
                # The new picture has not been checked against this slot.
                return None, self.sound.silence
            frame = current

    async def _encode(self, process: asyncio.subprocess.Process, sender: socket.socket, bars: bytes, folder: Path) -> None:
        assert process.stdin is not None
        loop = asyncio.get_running_loop()
        started = loop.time()
        previous = None
        slate = False
        while self.state in (State.STARTING, State.LIVE):
            due = started + self.frames / self.picture.fps
            await asyncio.sleep(max(0, due - loop.time()))
            async with asyncio.timeout_at(due + self.timeout):
                current, block = await self._sample(due, previous, slate)
                if self.state not in (State.STARTING, State.LIVE):
                    return
                slate = current is None
                process.stdin.write(current.jpeg if current else bars)
                await process.stdin.drain()
                if self.state == State.REVOKED:
                    return
                await loop.sock_sendall(sender, block)
                number = current.number if current else None
                self._delivered(number, previous, block, loop.time() - (due + 1 / self.picture.fps),
                                same_cue=current is not None and current.programme.cue == self.sound.cue)
                previous = number
                if self.state == State.STARTING and all((folder / name).is_file() for name in PLAYLISTS):
                    self.state = State.LIVE
