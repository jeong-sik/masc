"""Run the radio service and its disposable stdio controllers as separate processes."""

import asyncio
import importlib.util
import json
import os
from pathlib import Path
import socket
import sys
import tempfile
import unittest

RADIO = Path(__file__).resolve().parents[1] / "radio"
sys.path[:0] = [str(RADIO), str(RADIO.parent)]

from models import TrackSource
from station_service import bind_socket
from store import RadioStore


@unittest.skipUnless(os.name == "posix", "Radio station service needs Unix sockets")
class StationServiceTests(unittest.IsolatedAsyncioTestCase):
    def setUp(self):
        tmp = tempfile.TemporaryDirectory()
        self.addCleanup(tmp.cleanup)
        self.root = Path(tmp.name)
        self.state = self.root / "state"
        self.link = self.root / "air.sock"
        config = self.root / "station.toml"
        config.write_text('''[station]
name = "Test radio"
timezone = "Asia/Seoul"
auto_dj_enabled = false
max_consecutive_spots = 0
[participants]
hosts = ["host-a"]
[[channels]]
id = "main"
name = "Test channel"
default_host = "host-a"
''')
        config.chmod(0o600)
        self.args = ["--state-dir", str(self.state), "--data-dir", str(self.root), "--no-youtube"]
        self.serial = 0

    async def start(self, *extra, embedded=False):
        args = self.args[:]
        if not embedded:
            args += ["--station-socket", str(self.link)]
        process = await asyncio.create_subprocess_exec(
            sys.executable, "-B", str(RADIO / "worker.py"), *args, *extra, cwd=self.root,
            stdin=asyncio.subprocess.PIPE, stdout=asyncio.subprocess.PIPE, stderr=asyncio.subprocess.PIPE,
        )
        self.addAsyncCleanup(self.stop, process)
        return process

    async def stop(self, process):
        if process.returncode is None:
            try:
                process.terminate()
                await asyncio.wait_for(process.wait(), 10)
            except ProcessLookupError:
                await process.wait()
            except asyncio.TimeoutError:
                process.kill()
                await process.wait()
                raise
        process.stdin.close()

    async def call(self, process, method, params):
        self.serial += 1
        frame = json.dumps(dict(jsonrpc="2.0", id=self.serial, method=method, params=params)).encode()
        process.stdin.write(frame + b"\n")
        await process.stdin.drain()
        line = await asyncio.wait_for(process.stdout.readline(), 15)
        if not line:
            self.fail((await process.stderr.read()).decode()[-800:])
        result = json.loads(line)
        self.assertEqual(result["id"], self.serial)
        return result["result"]

    async def radio(self, process, tool, **args):
        call = {"name": "lane_call", "arguments": {
            "caller": {"kind": "keeper", "name": "host-a"},
            "tool": tool, "arguments": {"channel": "main", **args},
        }}
        return await self.call(process, "tools/call", call)

    async def launch(self):
        service = await self.start("--station-service")
        service.stdin.close()
        async with asyncio.timeout(20):
            while True:
                if service.returncode is not None:
                    self.fail((await service.stderr.read()).decode()[-800:])
                try:
                    _, tx = await asyncio.open_unix_connection(self.link)
                except (FileNotFoundError, ConnectionRefusedError):
                    await asyncio.sleep(0.05)
                else:
                    tx.close()
                    await tx.wait_closed()
                    return service

    @unittest.skipUnless(importlib.util.find_spec("aiohttp"), "Web listener needs aiohttp")
    async def test_clock_and_receiver_advance_without_a_controller_and_rejoin_once(self):
        db = RadioStore(self.state)
        try:
            for i, seconds in enumerate((4, 180, 200)):
                db.upsert_track(track_id=f"song{i:07d}", source=TrackSource.YOUTUBE,
                                artist="Fixture", title=f"Song {i}", seconds=seconds)
        finally:
            db.close()
        with socket.socket() as listener:
            listener.bind(("127.0.0.1", 0))
            port = listener.getsockname()[1]
        self.args.extend(["--web-port", str(port)])
        service = await self.launch()
        first = await self.start()
        init = await self.call(first, "initialize", {})
        self.assertEqual(init["serverInfo"]["name"], "radio")
        for tid in ("song0000000", "song0000001"):
            result = await self.radio(first, "radio_play", track_id=tid)
            self.assertFalse(result["isError"], result)
        from aiohttp import ClientSession
        url = f"http://127.0.0.1:{port}/on-air?ch=main"
        async with ClientSession() as web:
            before = await (await web.get(url)).json()
            self.assertEqual(before["playing"]["title"], "Fixture - Song 0")
            queued = before["up_next"][0]["id"]
            first.kill()
            await first.wait()
            async with asyncio.timeout(15):
                while True:
                    on_air = await (await web.get(url)).json()
                    if (on_air.get("playing") or {}).get("id") == queued:
                        break
                    await asyncio.sleep(0.1)
            self.assertEqual(on_air["playing"]["title"], "Fixture - Song 1")
            self.assertIsNone(service.returncode)
            second = await self.start()
            fresh = (await self.radio(second, "radio_status"))["structuredContent"]
            self.assertEqual(fresh["channel"]["now_playing"]["id"], queued)
            self.assertEqual(fresh["channel"]["queued_count"], 0)
            second.stdin.close()
            self.assertEqual(await asyncio.wait_for(second.wait(), 10), 0)
            third = await self.start()
            old = fresh["queue_revision"]
            stale = await self.radio(third, "radio_play", track_id="song0000002", queue_revision=old)
            self.assertEqual(stale["structuredContent"]["code"], "queue_changed")
            new = (await self.radio(third, "radio_status"))["structuredContent"]["queue_revision"]
            self.assertNotEqual(new, old)
            ok = await self.radio(third, "radio_play", track_id="song0000002", queue_revision=new)
            self.assertFalse(ok["isError"], ok)
            duplicate = await self.radio(third, "radio_play", track_id="song0000002", queue_revision=new)
            self.assertEqual(duplicate["structuredContent"]["code"], "queue_changed")
            after = await (await web.get(url)).json()
            self.assertEqual(after["playing"]["id"], queued)
            self.assertEqual(len(after["up_next"]), 1)
        await self.stop(service)
        self.assertFalse(self.link.exists())
        self.assertEqual(await asyncio.wait_for(third.wait(), 10), 0)

    async def test_unavailable_station_never_falls_back_to_a_second_clock(self):
        proxy = await self.start()
        self.assertNotEqual(await asyncio.wait_for(proxy.wait(), 15), 0)
        self.assertFalse(self.state.exists())
        service = await self.launch()
        wrong = await self.start("--installation", "unrelated")
        self.assertNotEqual(await asyncio.wait_for(wrong.wait(), 15), 0)
        competing = await self.start("--mode", "off", embedded=True)
        self.assertNotEqual(await asyncio.wait_for(competing.wait(), 15), 0)
        active = await self.start()
        self.assertEqual((await self.radio(active, "radio_status"))["structuredContent"]["station"]["mode"], "live")
        second = await self.start()
        self.assertNotEqual(await asyncio.wait_for(second.wait(), 15), 0)
        self.assertEqual(await self.call(active, "ping", {}), {})
        self.assertIsNone(service.returncode)

    def test_stale_endpoint_recovery_preserves_other_files_and_live_owners(self):
        with socket.socket(socket.AF_UNIX) as stale:
            stale.bind(str(self.link))
        self.link.chmod(0o600)
        with bind_socket(self.link):
            with self.assertRaises(RuntimeError):
                with bind_socket(self.link):
                    self.fail("second owner acquired the endpoint")
            self.link.unlink()
            self.link.write_bytes(b"operator file")
        self.assertEqual(self.link.read_bytes(), b"operator file")
        with self.assertRaises(ValueError):
            with bind_socket(self.link):
                self.fail("unexpected replacement")
        self.assertEqual(self.link.read_bytes(), b"operator file")
        self.link.unlink()
        self.link.symlink_to(self.root / "station.toml")
        with self.assertRaises(ValueError):
            with bind_socket(self.link):
                self.fail("followed a symbolic link")
