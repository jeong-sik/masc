"""A private channel's silent motion JPEG, paced by the two browsers.

The next frame is requested after the previous one arrives. A viewer asks
for another only after painting. Slow viewers skip to the newest frame
without keeping the sender, the station clock or any other viewer waiting.
"""
from __future__ import annotations

import asyncio
import logging
import time
from collections.abc import Callable
from dataclasses import dataclass

from aiohttp import WSMsgType, web

LOG = logging.getLogger("radio.studio")
# One 960 x 540 JPEG. No file upload, soundtrack or queue of pictures.
MAX_PICTURE_BYTES = 512 * 1024
FRAMES_PER_SECOND = 12
FRAME_PERIOD = 1 / FRAMES_PER_SECOND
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


@dataclass(frozen=True, slots=True)
class Frame:
    programme: Programme
    jpeg: bytes


class Transmission:
    """One publisher owns the channel for exactly the life of its socket."""

    def __init__(self, read: Callable[[], Programme], clock: Callable[[], float]):
        self.read = read
        self.clock = clock
        self.programme: Programme | None = None
        self.picture: Frame | None = None
        self.advanced = asyncio.Event()
        self.ended = False
        self.confirmed = 0
        self.screens: set[asyncio.Event] = set()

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
        sent = 0
        while not self.ended and not socket.closed:
            started = time.monotonic()
            programme = self.programme
            request: dict[str, object] = {"accepted": sent, "viewers": self.confirmed}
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
                self.picture = Frame(programme, body)
                ready, self.advanced = self.advanced, asyncio.Event()
                ready.set()
                sent += 1
            await asyncio.sleep(max(0, started + FRAME_PERIOD - time.monotonic()))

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

    async def connect(self, request: web.Request, channel: str, *, publish: bool) -> web.WebSocketResponse:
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
                    self.active[channel] = room
                    try:
                        await room.publish(socket)
                    finally:
                        room.end()
                        del self.active[channel]
            elif (room := self.active.get(channel)) is not None:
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
