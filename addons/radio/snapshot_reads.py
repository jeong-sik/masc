"""Share public station reads that arrived before a snapshot started."""

from __future__ import annotations

import asyncio
from collections.abc import Awaitable, Callable
import json

from aiohttp import web


class PublicReads:
    """One endpoint in one station. Nothing remains available to later polls."""

    def __init__(self) -> None:
        self._waiting: dict[str | None, asyncio.Future[str | None]] = {}

    async def text(
        self, request: web.Request, read: Callable[[], Awaitable[dict]], *, direct: bool,
    ) -> str:
        # An explicit cue can include inline audio. Local controls and
        # targeted requests must never share a response with a public poll.
        # Keep all header-dependent content out of these two public payloads.
        # Exclude new per-listener headers here before reading them there.
        if (direct or request.method != "GET" or request.can_read_body
                or tuple(request.query) not in ((), ("ch",))
                or any(name in request.headers for name in (
                    "Authorization", "Cookie", "X-Radio-Agent", "X-Radio-Timestamp", "X-Radio-Signature",
                ))):
            return json.dumps(await read())

        channel = request.query.get("ch")
        pending = self._waiting.get(channel)
        if pending is not None:
            # Cancelling one listener cannot cancel another. If the first
            # request goes away, take a fresh reading under our own handler.
            body = await asyncio.shield(pending)
            return body if body is not None else json.dumps(await read())

        group = self._waiting[channel] = asyncio.get_running_loop().create_future()
        body = None
        try:
            # Only gather handlers already runnable. Close admission *before*
            # consulting the station, even if it then waits on a handover.
            try:
                await asyncio.sleep(0)
            finally:
                del self._waiting[channel]
            body = json.dumps(await read())
            return body
        finally:
            group.set_result(body)
