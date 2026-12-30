"""A private channel's silent motion JPEG, paced by the two browsers.

The next frame is requested after the previous one arrives. A viewer asks
for another only after painting. Slow viewers skip to the newest frame
without keeping the sender, the station clock or any other viewer waiting.
"""
from __future__ import annotations

import asyncio
import logging
import secrets
import time
from collections.abc import Callable
from dataclasses import dataclass

from aiohttp import WSMsgType, web
from studio_hls import Simulcast
from studio_output import STUDIO, Output, Permit
from studio_sound import Cue

LOG = logging.getLogger("radio.studio")
# One JPEG, including a native HD frame. Never queue old pictures.
MAX_PICTURE_BYTES = 512 * 1024
PICTURE_TIMEOUT = 6.0
CLOSE_TIMEOUT = 1.0
REFRESH_SECONDS = 1.0
JPEG_START = b"\xff\xd8\xff"
JPEG_END = b"\xff\xd9"
# Private close codes are also handled by the receiver and console.
IN_USE = 4101
NOT_LIVE = 4102
CHANNEL_CLOSED = 4103


@dataclass(frozen=True, slots=True)
class Programme:
    fields: dict[str, object]
    until: float | None
    cue: Cue | None = None  # Server-only. Never part of the picture protocol.

    @property
    def start(self) -> float | None:
        if self.cue is not None:
            return self.cue.start
        # Stage cards and provider tracks can have a title but no local audio.
        start = self.fields.get("start")
        return start if isinstance(start, (int, float)) else None


@dataclass(frozen=True, slots=True)
class Frame:
    programme: Programme
    jpeg: bytes
    number: int
    accepted_at: float


class Transmission:
    """One publisher owns the channel for exactly the life of its socket."""

    def __init__(self, read: Callable[[], Programme], clock: Callable[[], float]):
        self.read = read
        self.clock = clock
        self.programme: Programme | None = None
        self.picture: Frame | None = None
        self.advanced = asyncio.Event()
        self.ended = False
        self.identity = secrets.token_hex(16)
        self.output: Simulcast | None = None
        self.started = time.monotonic()
        self.accepted = 0
        self.octets = 0
        self.peak_jpeg = 0
        self.painted = 0
        self.skipped = 0
        self.last_ack: float | None = None
        self.last_delay: float | None = None
        self.confirmed = 0
        self.screens: set[asyncio.Event] = set()

    def latest(self) -> Frame | None:
        # A periodic metadata refresh may be in flight for the very same
        # item. A playout notification always clears the picture immediately.
        frame = self.picture
        if self.ended or frame is None or self.programme is None:
            return None
        if frame.programme.cue != self.programme.cue:
            return None
        if frame.programme.until is not None and self.clock() >= frame.programme.until:
            return None
        if self.programme is not frame.programme and any(
            self.programme.fields.get(key) != frame.programme.fields.get(key)
            for key in ("segment", "state", "kind", "start", "until", "programme", "title", "byline")
        ):
            return None
        return frame

    async def next_frame(self, previous: int | None) -> None:
        current = self.latest()
        if not self.ended and (current is None or current.number == previous):
            await self.advanced.wait()

    def readings(self, *, seen_silences: int | None = None) -> dict[str, object]:
        now = time.monotonic()
        return {
            "accepted": self.accepted, "viewers": self.confirmed, "bytes": self.octets,
            "elapsed_ms": round((now - self.started) * 1000),
            "largest_jpeg_bytes": self.peak_jpeg, "jpeg_limit_bytes": MAX_PICTURE_BYTES,
            "painted": self.painted, "skipped": self.skipped,
            "last_paint_ms": round((now - self.last_ack) * 1000) if self.last_ack is not None else None,
            "paint_delay_ms": self.last_delay,
            "output": self.output.report(seen_silences=seen_silences) if self.output else None,
        }

    def invalidate(self) -> None:
        self.programme = None
        self.picture = None

    def end(self) -> None:
        self.ended = True
        self.invalidate()
        self.advanced.set()
        for screen in self.screens:
            screen.set()

    def current(self, programme: Programme) -> bool:
        return (not self.ended and programme is self.programme
                and (programme.until is None or self.clock() < programme.until))

    async def publish(self, socket: web.WebSocketResponse) -> None:
        next_read = 0.0
        seen_silences: int | None = None
        due = time.monotonic()
        while not self.ended and not socket.closed:
            started = time.monotonic()
            programme = self.programme
            request = self.readings(seen_silences=seen_silences)
            if not self.accepted:
                request["publisher"] = self.identity
            if self.output and self.accepted:
                seen_silences = self.output.silence_count
            if programme is None or not self.current(programme) or started >= next_read:
                try:
                    self.programme = programme = self.read()
                except ValueError:
                    await socket.close(code=CHANNEL_CLOSED)
                    return
                request["programme"] = programme.fields
                next_read = started + REFRESH_SECONDS
            async with asyncio.timeout(PICTURE_TIMEOUT):
                await socket.send_json(request)
                message = await socket.receive()
            if message.type is not WSMsgType.BINARY:
                if not socket.closed:
                    await socket.close(code=1003)
                return
            body: bytes = message.data
            if not body.startswith(JPEG_START) or not body.endswith(JPEG_END):
                await socket.close(code=1003)
                return
            # The moment may have passed while the console was drawing it.
            if self.current(programme):
                self.accepted += 1
                self.octets += len(body)
                self.peak_jpeg = max(self.peak_jpeg, len(body))
                self.picture = Frame(programme, body, self.accepted, time.monotonic())
                if self.output:
                    self.output.start()
                ready, self.advanced = self.advanced, asyncio.Event()
                ready.set()
            # Keep the fractional part of the frame period, so timer
            # rounding cannot progressively slow the sender. A late
            # console gets a single new request and no backlog.
            now = time.monotonic()
            period = 1 / (self.output.input_fps if self.output else STUDIO.fps)
            due = max(now, due + period)
            await asyncio.sleep(due - now)

    async def watch(self, socket: web.WebSocketResponse) -> None:
        previous: Frame | None = None
        confirmed = False
        stopped = asyncio.Event()
        self.screens.add(stopped)

        # The publisher's request can be cancelled as soon as its tab closes.
        # Each viewer owns its close handshake, even while waiting for "shown".
        async def close_on_end() -> None:
            await stopped.wait()
            if self.ended:
                await socket.close(drain=False)

        closing = asyncio.create_task(close_on_end())
        try:
            while not self.ended and not socket.closed:
                frame = self.picture
                if frame is None or frame is previous or not self.current(frame.programme):
                    await self.advanced.wait()
                    continue
                async with asyncio.timeout(PICTURE_TIMEOUT):
                    await socket.send_bytes(frame.jpeg)
                    result = await socket.receive()
                if result.type is not WSMsgType.TEXT or result.data != "shown":
                    if not socket.closed:
                        await socket.close(code=1008)
                    return
                self.last_ack = time.monotonic()
                self.last_delay = round((self.last_ack - frame.accepted_at) * 1000, 1)
                self.painted += 1
                if previous:
                    self.skipped += frame.number - previous.number - 1
                previous = frame
                if not confirmed:
                    self.confirmed += 1
                    confirmed = True
        finally:
            self.screens.discard(stopped)
            if confirmed:
                self.confirmed -= 1
            stopped.set()
            await closing


class Studios:
    def __init__(self, read: Callable[[str], Programme], clock: Callable[[], float]):
        self.read = read
        self.clock = clock
        self.active: dict[str, Transmission] = {}
        self.sockets: set[web.WebSocketResponse] = set()
        self.closing = False

    def changed(self, channel: str | None) -> None:
        for identity, room in self.active.items():
            if channel is None or identity == channel:
                room.invalidate()

    async def shutdown(self, _app: web.Application) -> None:
        self.closing = True
        for room in self.active.values():
            room.end()
        await asyncio.gather(*(socket.close(code=1001) for socket in tuple(self.sockets)))

    async def connect(
        self, request: web.Request, channel: str, *, publish: bool,
        output: tuple[Output, Permit] | None = None, follow: str | None = None,
    ) -> web.WebSocketResponse:
        socket = web.WebSocketResponse(
            timeout=CLOSE_TIMEOUT, compress=False, max_msg_size=MAX_PICTURE_BYTES if publish else len("shown") + 1,
        )
        await socket.prepare(request)
        self.sockets.add(socket)
        try:
            if self.closing:
                await socket.close(code=1001)
            elif publish:
                if channel in self.active:
                    await socket.close(code=IN_USE)
                else:
                    room = Transmission(lambda: self.read(channel), self.clock)
                    if output:
                        room.output = Simulcast(*output, channel, room.identity, room.latest, room.next_frame,
                                                self.clock, PICTURE_TIMEOUT)
                    self.active[channel] = room
                    try:
                        await room.publish(socket)
                    finally:
                        room.end()
                        del self.active[channel]
                        if room.output:
                            await room.output.close()
            elif ((room := self.active.get(channel)) is not None
                  and follow in (None, "current", room.identity)):
                if follow is not None:
                    await socket.send_json({"transmission": room.identity})
                await room.watch(socket)
            else:
                await socket.close(code=NOT_LIVE)
        except (TimeoutError, OSError) as exc:
            LOG.info("Studio connection on %s ended: %s", channel, type(exc).__name__)
            await socket.close(code=1011)
        finally:
            self.sockets.discard(socket)
            await socket.close()
        return socket
