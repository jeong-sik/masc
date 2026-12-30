"""Deduplicate disk reads of one identified voice, never the listener's checks."""

from __future__ import annotations

import asyncio
from collections.abc import Awaitable, Callable

from audio_files import AudioStamp


class VoiceReads:
    def __init__(self) -> None:
        self._pending: dict[tuple[str, AudioStamp], asyncio.Task[tuple[AudioStamp, bytes] | None]] = {}

    async def read(
        self, name: str, stamp: AudioStamp, load: Callable[[], Awaitable[tuple[AudioStamp, bytes] | None]],
    ) -> tuple[AudioStamp, bytes] | None:
        key = name, stamp
        task = self._pending.get(key)
        if task is None:
            async def check() -> tuple[AudioStamp, bytes] | None:
                result = await load()
                return result if result and result[0] == stamp else None

            def finished(done: asyncio.Task) -> None:
                self._pending.pop(key, None)
                # A disk read can finish after the last listener disconnects.
                if not done.cancelled():
                    done.exception()

            task = self._pending[key] = asyncio.create_task(check())
            task.add_done_callback(finished)
        return await asyncio.shield(task)
