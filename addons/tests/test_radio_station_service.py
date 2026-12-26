"""Run the radio service and its disposable stdio controllers as separate processes."""

import asyncio
import hashlib
import importlib.util
import json
import os
from pathlib import Path
import signal
import socket
import sys
import tempfile
import unittest
from unittest.mock import AsyncMock, Mock, patch

RADIO = Path(__file__).resolve().parents[1] / "radio"
sys.path[:0] = [str(RADIO), str(RADIO.parent)]

from air import AirEngine
from models import LiveConfig, SignalKind, TrackSource
from search import TrackSearcher
import station_service
import radio_mcp
from station_service import bind_socket, bridge, identity, relay, run_published
from store import RadioStore
from voice import VoiceSynthesizer
import signal_delivery
import worker as radio_worker
from worker import RadioWorker, build_parser, serve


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

    def service_args(self):
        return build_parser().parse_args([*self.args, "--station-socket", str(self.link)])

    async def connect(self):
        hello = identity(self.service_args())
        async with asyncio.timeout(5):
            while True:
                try:
                    rx, tx = await asyncio.open_unix_connection(self.link, limit=524288)
                except (FileNotFoundError, ConnectionRefusedError):
                    await asyncio.sleep(0.02)
                    continue
                tx.write(hello)
                if await rx.readline() == hello:
                    self.addCleanup(tx.close)
                    return rx, tx
                tx.close()
                await asyncio.sleep(0.02)

    async def test_controller_recovery_only_follows_an_accepted_replacement(self):
        db = RadioStore(self.state)
        self.addCleanup(db.close)
        config = LiveConfig(self.root)
        now = 1_800_000_000.0
        air = AirEngine(db, config, VoiceSynthesizer(db.audio_dir), clock=lambda: now)
        self.addAsyncCleanup(air.shutdown)
        worker = RadioWorker(db, config, TrackSearcher(db, allow_youtube=False), air)

        async def effects(link):
            rx, tx = link
            tx.write(b'{"jsonrpc":"2.0","id":8,"method":"tools/call",'
                     b'"params":{"name":"lane_tool_effects","arguments":{}}}\n')
            reply = json.loads(await asyncio.wait_for(rx.readline(), 5))["result"]
            self.assertFalse(reply["isError"])
            self.assertTrue(worker.host_has_tools.is_set())

        async def pump():
            return await signal_delivery.pump_signals_once(
                db, self.root, 8935, "radio", air=air, host_has_tools=worker.host_has_tools,
            )

        sock = self.enterContext(bind_socket(self.link))
        async with station_service.station_link(sock, self.service_args()) as ready:
            ready.set_result((worker, "test"))
            old = await self.connect()
            await effects(old)
            await pump()
            delivery = db.enqueue_signal(
                binding=air._host_binding("host-a"), kind=SignalKind.BREAK_DUE, now=now,
                payload={"host": "host-a", "channel": "main", "reason": "idle"}, dedup_key="idle")
            for _ in range(8):
                db.fail_signal(delivery, now)
            now += 60
            # An overlapping controller does not cause a second delivery.
            rx, tx = await asyncio.open_unix_connection(self.link)
            self.addCleanup(tx.close)
            tx.write(identity(self.service_args()))
            self.assertEqual(await asyncio.wait_for(rx.readline(), 5), b"")
            with patch("signal_delivery.deliver", return_value=("webhook:received", False)) as send:
                self.assertEqual(await pump(), 0)
                old[1].close()
                await old[1].wait_closed()
                current = await self.connect()
                self.assertFalse(worker.host_has_tools.is_set())
                self.assertEqual(await pump(), 0)
                send.assert_not_awaited()
                await effects(current)
                self.assertEqual(await pump(), 1)
                self.assertEqual(await pump(), 0)
                send.assert_awaited_once()
                self.assertEqual(send.call_args.args[4], delivery)
                self.assertTrue(send.call_args.kwargs["retry"])
                self.assertFalse(db.signal_pending(delivery))

    async def test_replacement_observes_during_synthesis_and_does_not_overlap_the_original(self):
        db = RadioStore(self.state)
        self.addCleanup(db.close)
        config = LiveConfig(self.root)
        voice = VoiceSynthesizer(db.audio_dir)
        air = AirEngine(db, config, voice)
        self.addAsyncCleanup(air.shutdown)
        worker = RadioWorker(db, config, TrackSearcher(db, allow_youtube=False), air)
        started, release = asyncio.Event(), asyncio.Event()

        async def synthesize(*args, **kwargs):
            started.set()
            await release.wait()
            path = db.audio_dir / "fixture-line.mp3"
            path.write_bytes(b"ID3fixture")
            path.chmod(0o600)
            return path.name, 10.0

        voice.synthesize = AsyncMock(side_effect=synthesize)

        def request(tool, **arguments):
            params = {"name": "lane_operator", "arguments": {
                "tool": tool, "arguments": {"channel": "main", **arguments}
            }}
            return (json.dumps(dict(jsonrpc="2.0", id=1, method="tools/call", params=params)) + "\n").encode()

        async def invoke(link, frame):
            rx, tx = link
            tx.write(frame)
            reply = json.loads(await asyncio.wait_for(rx.readline(), 5))
            return reply["result"]["structuredContent"]

        sock = self.enterContext(bind_socket(self.link))
        async with station_service.station_link(sock, self.service_args()) as ready:
            ready.set_result((worker, "test"))
            try:
                old = await self.connect()
                before = (await invoke(old, request("radio_status")))["result"]["queue_revision"]
                old[1].write(request("radio_speak", text="First line", consent=True, queue_revision=before)
                             + b'{"jsonrpc":"2.0","method":"notifications/cancelled"}\n'
                             + request("radio_speak", text="Unsent line", consent=True))
                await asyncio.wait_for(started.wait(), 5)
                old[1].write_eof()
                new = await self.connect()
                observed = (await invoke(new, request("radio_status")))["result"]["queue_revision"]
                self.assertNotEqual(before, observed)
                blocked = await invoke(new, request("radio_speak", text="Another line", consent=True))
                self.assertEqual(blocked["status"], "failed_before_effect")
                self.assertEqual(blocked["result"]["code"], "controller_busy")
                event = "webhook:" + "a" * 64
                reader = {"name": "lane_call", "arguments": {
                    "caller": {"kind": "keeper", "name": "host-a"},
                    "tool": "radio_inbox", "webhook_event_id": event,
                    "arguments": {"webhook_event_id": event}
                }}
                frame = (json.dumps(dict(jsonrpc="2.0", id=2, method="tools/call", params=reader)) + "\n").encode()
                arrived = asyncio.Event()
                respond = radio_mcp.response

                async def observe_frame(controller, raw, *args, **kwargs):
                    if raw == frame:
                        arrived.set()
                    return await respond(controller, raw, *args, **kwargs)

                with patch.object(radio_mcp, "response", observe_frame):
                    inquiry = asyncio.create_task(invoke(new, frame))
                    await asyncio.wait_for(arrived.wait(), 5)
                    self.assertFalse(inquiry.done())
                    release.set()
                    self.assertEqual((await inquiry)["code"], "unknown_invitation")
                original = json.loads(await asyncio.wait_for(old[0].readline(), 5))
                self.assertEqual(original["result"]["structuredContent"]["status"], "confirmed")
                self.assertEqual(await asyncio.wait_for(old[0].read(), 5), b"")
                status = (await invoke(new, request("radio_status")))["result"]
                stale = await invoke(new, request("radio_speak", text="Again", consent=True, queue_revision=observed))
                self.assertEqual(stale["result"]["code"], "queue_changed")
                voice.synthesize.assert_awaited_once()
                channel = status["channel"]
                self.assertEqual(channel["queued_count"], 0)
                self.assertEqual(channel["now_playing"]["text"], "First line")
            finally:
                release.set()

    async def test_shutdown_with_a_backed_up_reply_and_an_unfinished_handshake(self):
        service = await self.launch()
        _, tx = await self.connect()
        _, partial = await asyncio.open_unix_connection(self.link)
        self.addCleanup(partial.close)
        partial.write(b"radio")
        tx.write(b'{"jsonrpc":"2.0","id":1,"method":"tools/list"}\n' * 128)
        await tx.drain()
        await asyncio.sleep(0.1)
        await self.stop(service)
        self.assertEqual(service.returncode, 0)
        await self.launch()
        new = await self.start()
        self.assertEqual(await self.call(new, "ping", {}), {})

    async def test_failed_sender_closes_the_relay_while_the_station_is_waiting(self):
        pipe = Mock()
        rx = asyncio.StreamReader()
        tx = Mock()
        tx.drain = AsyncMock(side_effect=BrokenPipeError)
        loop = asyncio.get_running_loop()

        async def connect(factory, _):
            protocol = factory()
            protocol.data_received(b"unfinished request")
            return pipe, protocol

        with patch.object(loop, "connect_read_pipe", side_effect=connect), patch("station_service.output_pipe", return_value=None):
            with self.assertRaises(BrokenPipeError):
                await asyncio.wait_for(relay(rx, tx), 3)
        pipe.close.assert_called_once()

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

    async def _attach_before_station(self, *, stale):
        if stale:
            with socket.socket(socket.AF_UNIX) as old:
                old.bind(str(self.link))
            self.link.chmod(0o600)

        attempted = asyncio.Event()
        info = station_service.socket_info
        connect = asyncio.open_unix_connection

        def inspect(path):
            try:
                return info(path)
            except FileNotFoundError:
                attempted.set()
                raise

        async def open_socket(path, **options):
            try:
                return await connect(path, **options)
            except ConnectionRefusedError:
                attempted.set()
                raise

        async def initialize(rx, tx):
            tx.write(b'{"jsonrpc":"2.0","id":1,"method":"initialize","params":{}}\n')
            await tx.drain()
            reply = json.loads(await asyncio.wait_for(rx.readline(), 5))
            self.assertEqual(reply["id"], 1)
            self.assertEqual(reply["result"]["serverInfo"]["name"], "radio")

        with patch.object(station_service, "socket_info", inspect), \
                patch.object(asyncio, "open_unix_connection", open_socket), \
                patch.object(station_service, "relay", side_effect=initialize) as stdio:
            controller = asyncio.create_task(bridge(self.service_args()))
            await asyncio.wait_for(attempted.wait(), 5)
            self.assertFalse(self.state.exists())
            service = await self.launch()
            await asyncio.wait_for(controller, 10)
            stdio.assert_awaited_once()
            self.assertIsNone(service.returncode)

    async def test_controller_before_socket_keeps_first_initialize(self):
        await self._attach_before_station(stale=False)

    async def test_controller_before_stale_socket_replacement_keeps_first_initialize(self):
        await self._attach_before_station(stale=True)

    async def test_controller_never_retries_a_connected_session(self):
        service = await self.launch()
        with patch.object(station_service, "relay", side_effect=ConnectionRefusedError) as relay_once:
            with self.assertRaises(ConnectionRefusedError):
                await bridge(self.service_args())
            relay_once.assert_awaited_once()
        self.assertIsNone(service.returncode)

    async def test_controller_wait_does_not_replace_an_unrelated_file(self):
        self.link.write_bytes(b"operator file")
        with self.assertRaises(ValueError):
            await bridge(self.service_args())
        self.assertEqual(self.link.read_bytes(), b"operator file")
        self.assertFalse(self.state.exists())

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

    async def test_bind_socket_listens_immediately_and_sigterm_during_startup_cleans_socket(self):
        db = RadioStore(self.state)
        self.addCleanup(db.close)
        config = LiveConfig(self.root)
        voice = VoiceSynthesizer(db.audio_dir)
        air = AirEngine(db, config, voice)
        self.addAsyncCleanup(air.shutdown)
        worker = RadioWorker(db, config, TrackSearcher(db, allow_youtube=False), air)
        hello = identity(self.service_args())

        # Connecting while only bind_socket() has run must queue instead of failing with ECONNREFUSED.
        with bind_socket(self.link) as sock:
            rx, tx = await asyncio.open_unix_connection(self.link)
            self.addCleanup(tx.close)
            tx.write(hello)
            await tx.drain()
            async with station_service.station_link(sock, self.service_args()) as ready:
                ready.set_result((worker, "test"))
                self.assertEqual(await asyncio.wait_for(rx.readline(), 5), hello)

        # SIGTERM arriving during startup I/O must cancel serve() cleanly and unlink the socket.
        entered = asyncio.Event()
        blocked = asyncio.Event()

        async def slow_breaks(*_args, **_kwargs):
            entered.set()
            await blocked.wait()
            return None

        svc_args = build_parser().parse_args([
            *self.args, "--station-socket", str(self.link), "--station-service",
        ])
        with patch.object(radio_worker, "reload_station_breaks", side_effect=slow_breaks):
            task = asyncio.create_task(serve(svc_args))
            try:
                await asyncio.wait_for(entered.wait(), 5)
                self.assertTrue(self.link.exists())
                # The controller can finish its greeting while startup I/O is blocked.
                # This exercises serve() itself, including the time it opens station_link.
                await self.connect()
                self.assertFalse(blocked.is_set())
                os.kill(os.getpid(), signal.SIGTERM)
                with self.assertRaises(asyncio.CancelledError):
                    await asyncio.wait_for(task, 5)
            finally:
                blocked.set()
                if not task.done():
                    task.cancel()
                    await asyncio.gather(task, return_exceptions=True)
        self.assertFalse(self.link.exists())

    def test_failed_listen_removes_the_new_endpoint(self):
        with (patch.object(station_service, 'socket') as network,
              patch.object(station_service, 'socket_info', side_effect=lambda path: path.lstat())):
            listener = network.socket.return_value.__enter__.return_value
            listener.bind.side_effect = lambda path: Path(path).touch()
            listener.listen.side_effect = OSError("listener unavailable")
            with self.assertRaisesRegex(OSError, "listener unavailable"):
                with station_service.bind_socket(self.link):
                    self.fail("unexpected listener")
            self.assertFalse(self.link.exists())

    async def test_starting_link_acknowledges_then_dispatches_only_after_ready(self):
        args = self.service_args()
        hello = identity(args)
        loop = asyncio.get_running_loop()
        server = Mock(wait_closed=AsyncMock())

        def attach():
            reader, accept = start.call_args.args[0]()
            link = Mock(drain=AsyncMock(), wait_closed=AsyncMock())
            link.sent = asyncio.Queue()
            link.finished = asyncio.Event()
            link.write.side_effect = link.sent.put_nowait
            link.close.side_effect = link.finished.set
            accept(reader, link)
            reader.feed_data(hello)
            return reader, link

        async with asyncio.timeout(2):
            with (
                patch.object(loop, "create_unix_server", return_value=server) as start,
                patch.object(asyncio, "StreamReaderProtocol", side_effect=lambda reader, accept: (reader, accept)),
            ):
                async with station_service.station_link(Mock(), args) as ready:
                    first, old = attach()
                    self.assertEqual(await old.sent.get(), hello)
                    first.feed_eof()
                    await old.finished.wait()
                    self.assertFalse(ready.done())

                    previous, stale = attach()
                    self.assertEqual(await stale.sent.get(), hello)
                    previous.feed_data(b'{"jsonrpc":"2.0","id":6,"method":"initialize"}\n')
                    previous.feed_eof()
                    current, controller = attach()
                    self.assertEqual(await controller.sent.get(), hello)
                    await stale.finished.wait()
                    self.assertTrue(stale.sent.empty())
                    current.feed_data(b'{"jsonrpc":"2.0","id":7,"method":"initialize"}\n'
                                      b'{"jsonrpc":"2.0","id":8,"method":"tools/call",'
                                      b'"params":{"name":"lane_call","arguments":{}}}\n')
                    current.feed_eof()
                    await asyncio.sleep(0)
                    self.assertTrue(controller.sent.empty())
                    worker = Mock(call=AsyncMock(return_value={"ok": True}))
                    ready.set_result((worker, "test"))
                    result = json.loads(await controller.sent.get())
                    self.assertEqual(result["id"], 7)
                    self.assertEqual(result["result"]["serverInfo"]["version"], "test")
                    self.assertEqual(json.loads(await controller.sent.get())["id"], 8)
                    worker.call.assert_awaited_once_with("lane_call", {})
                    await controller.finished.wait()
                    worker.air.controller_attached.assert_called_once()
                    self.assertTrue(controller.sent.empty())
        server.wait_closed.assert_awaited_once()

    async def test_handshake_timeouts_and_client_cap(self):
        db = RadioStore(self.state)
        self.addCleanup(db.close)
        config = LiveConfig(self.root)
        voice = VoiceSynthesizer(db.audio_dir)
        air = AirEngine(db, config, voice)
        self.addAsyncCleanup(air.shutdown)
        worker = RadioWorker(db, config, TrackSearcher(db, allow_youtube=False), air)

        # bridge() must time out when the peer accepts but never answers the handshake.
        with bind_socket(self.link):
            with patch.object(station_service, "HANDSHAKE_TIMEOUT", 0.05):
                async with asyncio.timeout(2):
                    with self.assertRaises(TimeoutError):
                        await bridge(self.service_args())

        # station_link() must enforce MAX_CLIENTS and time out silent handshakes.
        with bind_socket(self.link) as sock, \
                patch.object(station_service, "HANDSHAKE_TIMEOUT", 0.15), \
                patch.object(station_service, "MAX_CLIENTS", 2):
            async with station_service.station_link(sock, self.service_args()) as ready:
                ready.set_result((worker, "test"))
                idle1_rx, idle1_tx = await asyncio.open_unix_connection(self.link)
                idle2_rx, idle2_tx = await asyncio.open_unix_connection(self.link)
                self.addCleanup(idle1_tx.close)
                self.addCleanup(idle2_tx.close)
                await asyncio.sleep(0.03)

                # Third simultaneous client exceeds MAX_CLIENTS=2 and is immediately closed.
                extra_rx, extra_tx = await asyncio.open_unix_connection(self.link)
                self.addCleanup(extra_tx.close)
                try:
                    data = await asyncio.wait_for(extra_rx.read(16), 2)
                    self.assertEqual(data, b"")
                except ConnectionResetError:
                    pass

                # Idle handshakes are closed automatically after HANDSHAKE_TIMEOUT.
                self.assertEqual(await asyncio.wait_for(idle1_rx.read(16), 2), b"")
                self.assertEqual(await asyncio.wait_for(idle2_rx.read(16), 2), b"")

                # Afterward, a valid controller connects cleanly.
                rx, tx = await self.connect()
                self.assertIsNotNone(rx)
                self.assertIsNotNone(tx)

    def test_run_published_validates_manifest_and_owner_before_execv(self):
        from models import workspace_root

        base = self.root / "ws"
        base.mkdir(mode=0o700)
        (base / ".masc").mkdir(mode=0o700)
        pkg = self.root / "pkg"
        pkg.mkdir(mode=0o700)

        manifest_id = "radio"
        instance = json.dumps(["configuration", manifest_id], separators=(",", ":"))
        owner = json.dumps([instance, manifest_id], separators=(",", ":")).encode()
        digest = hashlib.sha256(b"native:" + owner).hexdigest()
        native_dir = workspace_root(base) / "lane-addons" / "native-state" / digest
        state_dir = native_dir / "state"
        state_dir.mkdir(parents=True, mode=0o700)
        owner_file = native_dir / "owner"
        owner_file.write_bytes(owner)
        owner_file.chmod(0o600)

        def write_manifest(command):
            lines = [
                f'id = "{manifest_id}"',
                "command = " + json.dumps(command),
                "[resources]",
                "max_reply_bytes = 524288",
            ]
            manifest = pkg / "lane.toml"
            manifest.write_text("\n".join(lines) + "\n", encoding="utf-8")
            manifest.chmod(0o600)

        cmd = [
            sys.executable, "-B", "worker.py",
            "--base-path", str(base),
            "--state-dir", "{state_dir}",
            "--max-reply-bytes", "{max_reply_bytes}",
            "--station-socket", str(self.link),
        ]
        write_manifest(cmd)
        fake_file = str(pkg / "station_service.py")

        with patch.object(station_service, "__file__", fake_file), \
                patch("station_service.os.chdir") as mock_chdir, \
                patch("station_service.os.execv") as mock_execv:
            run_published(["--state-dir", str(state_dir)])
        mock_chdir.assert_called_once_with(pkg.resolve())
        expected_argv = [
            sys.executable, "-B", "worker.py",
            "--base-path", str(base),
            "--state-dir", str(state_dir.resolve()),
            "--max-reply-bytes", "524288",
            "--station-socket", str(self.link),
            "--station-service",
        ]
        mock_execv.assert_called_once_with(sys.executable, expected_argv)

        # Wrong owner is rejected.
        owner_file.write_bytes(b"different-owner")
        with patch.object(station_service, "__file__", fake_file), \
                patch("station_service.os.execv") as mock_execv, \
                self.assertRaises(SystemExit) as cm:
            run_published(["--state-dir", str(state_dir)])
        self.assertEqual(cm.exception.code, 2)
        mock_execv.assert_not_called()
        owner_file.write_bytes(owner)

        # State directory outside workspace native-state is rejected.
        elsewhere = self.root / "elsewhere" / "state"
        elsewhere.mkdir(parents=True, mode=0o700)
        with patch.object(station_service, "__file__", fake_file), \
                patch("station_service.os.execv") as mock_execv, \
                self.assertRaises(SystemExit) as cm:
            run_published(["--state-dir", str(elsewhere)])
        self.assertEqual(cm.exception.code, 2)
        mock_execv.assert_not_called()

        # Manifest without --station-socket is rejected.
        write_manifest([sys.executable, "-B", "worker.py", "--base-path", str(base), "--state-dir", "{state_dir}"])
        with patch.object(station_service, "__file__", fake_file), \
                patch("station_service.os.execv") as mock_execv, \
                self.assertRaises(SystemExit) as cm:
            run_published(["--state-dir", str(state_dir)])
        self.assertEqual(cm.exception.code, 2)
        mock_execv.assert_not_called()
