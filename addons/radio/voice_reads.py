"""Deduplicate disk reads of one identified voice, never the listener's checks."""

from __future__ import annotations

import asyncio
from collections.abc import Awaitable, Callable
from dataclasses import dataclass

from audio_files import AudioStamp


@dataclass
class _Read:
    task: asyncio.Task[tuple[AudioStamp, bytes] | None]
    listeners: int = 0


class VoiceReads:
    def __init__(self) -> None:
        self._pending: dict[tuple[str, AudioStamp], _Read] = {}

    async def read(
        self, name: str, stamp: AudioStamp, load: Callable[[], Awaitable[tuple[AudioStamp, bytes] | None]],
    ) -> tuple[AudioStamp, bytes] | None:
        key = name, stamp
        active = self._pending.get(key)
        if active is None:
            async def check() -> tuple[AudioStamp, bytes] | None:
                result = await load()
                # A replacement between stat and open belongs to a fresh
                # request. Never substitute it into a range of the old file.
                return result if result and result[0] == stamp else None

            active = self._pending[key] = _Read(asyncio.create_task(check()))

            def finished(done: asyncio.Task) -> None:
                # All listeners might have left during the read. Otherwise
                # retain the result until a listener can use it. This callback
                # runs before shield() resumes the first waiting HTTP handler.
                if not done.cancelled():
                    done.exception()
                if self._pending.get(key) is active and not active.listeners:
                    del self._pending[key]

            active.task.add_done_callback(finished)

        active.listeners += 1
        try:
            return await asyncio.shield(active.task)
        finally:
            active.listeners -= 1
            if not active.listeners and active.task.done():
                del self._pending[key]
