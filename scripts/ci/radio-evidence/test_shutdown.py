"""Additional receiver teardown scenarios with the current studio checkout."""
from __future__ import annotations

import asyncio
import sys
import unittest
from pathlib import Path

sys.path.insert(0, str(Path.cwd() / "addons" / "tests"))
sys.path.insert(0, str(Path.cwd() / "addons" / "radio"))

from aiohttp import ClientWebSocketResponse, WSMsgType
from test_radio_studio import FIRST, SECOND, SEND, STATUS, WATCH, LocalStudio


async def closing_code(socket: ClientWebSocketResponse) -> int:
    while True:
        message = await socket.receive()
        if message.type == WSMsgType.CLOSE:
            return message.data
        if message.type not in (WSMsgType.TEXT, WSMsgType.BINARY):
            raise AssertionError(message.type)


class Teardown(LocalStudio):
    async def pending(self) -> tuple[ClientWebSocketResponse, ClientWebSocketResponse]:
        sender = await self.connect(SEND + 'main')
        await sender.receive_json()
        viewer = await self.connect(WATCH + 'main')
        await sender.send_bytes(FIRST)
        self.assertEqual(await viewer.receive_bytes(), FIRST)
        await viewer.send_str("shown")
        await sender.receive_json()
        await sender.send_bytes(SECOND)
        self.assertEqual(await viewer.receive_bytes(), SECOND)
        return sender, viewer

    async def test_shutdown_during_a_pending_ack(self) -> None:
        async with asyncio.timeout(4):
            sender, viewer = await self.pending()
            result = await asyncio.gather(self.local.server.close(), closing_code(sender), closing_code(viewer))
            print("Station shutdown, publisher and viewer close frames", result[1:], flush=True)
            self.assertIn(result[1], (1000,1001))
            self.assertIn(result[2], (1000,1001))

    async def test_both_tabs_close_and_the_replacement_can_publish(self) -> None:
        async with asyncio.timeout(4):
            sender, viewer = await self.pending()
            await asyncio.gather(viewer.close(), sender.close())
            replacement = await self.connect(SEND + 'main')
            self.assertEqual((await replacement.receive_json())["viewers"], 0)
            screen = await self.connect(WATCH + "main")
            await replacement.send_bytes(FIRST)
            self.assertEqual(await screen.receive_bytes(), FIRST)
            await screen.send_str("shown")
            self.assertEqual((await replacement.receive_json())["viewers"], 1)
            await replacement.close()
            self.assertEqual(await closing_code(screen), 1000)
            info = await (await self.local.get(STATUS)).json()
            self.assertFalse(info["occupied"])
            self.assertEqual(info["viewers"], 0)


if __name__ == "__main__":
    unittest.main(verbosity=2)
