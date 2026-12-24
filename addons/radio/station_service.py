"""Own one station independently of the short-lived MASC stdio controller."""

from __future__ import annotations

import asyncio
import contextlib
import fcntl
import hashlib
import json
import os
from pathlib import Path
import socket
import stat
import sys

from models import STATION_HANDSHAKE_TIMEOUT as HANDSHAKE_TIMEOUT, directory
from radio_mcp import frame_limit, output_pipe, serve_frames, write_frame

PROBE_TIMEOUT = 1.0
CONNECT_RETRY_SECONDS = 0.05
MAX_CLIENTS = 8


@contextlib.contextmanager
def exclusive(path: Path):
    """A process lock, released by the kernel even on an unclean exit."""
    fd = os.open(path, os.O_RDWR | os.O_CREAT | os.O_NOFOLLOW | os.O_NONBLOCK, 0o600)
    try:
        info = os.fstat(fd)
        if not stat.S_ISREG(info.st_mode) or info.st_uid != os.geteuid() or info.st_mode & 0o077:
            raise ValueError("Radio lock must be a private regular file")
        try:
            fcntl.flock(fd, fcntl.LOCK_EX | fcntl.LOCK_NB)
        except BlockingIOError as exc:
            raise RuntimeError("A radio clock already owns this station") from exc
        yield
    finally:
        os.close(fd)


def endpoint(path: Path) -> Path:
    if not path.is_absolute():
        raise ValueError("Use an absolute station socket path")
    directory(path.parent)
    return path


def socket_info(path: Path):
    info = path.lstat()
    if not stat.S_ISSOCK(info.st_mode) or info.st_uid != os.geteuid() or info.st_mode & 0o077:
        raise ValueError("Radio socket must be private and owned by this user")
    return info


@contextlib.contextmanager
def bind_socket(path: Path):
    """Claim the endpoint before opening the database or changing any live state."""
    path = endpoint(path)
    with exclusive(path.with_name(path.name + ".lock")), socket.socket(socket.AF_UNIX) as sock:
        try:
            old = socket_info(path)
        except FileNotFoundError:
            pass
        else:
            with socket.socket(socket.AF_UNIX) as probe:
                probe.settimeout(PROBE_TIMEOUT)
                try:
                    probe.connect(str(path))
                except ConnectionRefusedError:
                    if os.path.samestat(old, socket_info(path)):
                        path.unlink()
                except (TimeoutError, BlockingIOError) as exc:
                    raise RuntimeError("Another station is listening on this endpoint") from exc
                else:
                    raise RuntimeError("Another station is listening on this endpoint")
        sock.bind(str(path))
        os.chmod(path, 0o600)
        bound = socket_info(path)
        try:
            sock.listen(16)
            yield sock
        finally:
            with contextlib.suppress(FileNotFoundError):
                if os.path.samestat(bound, path.lstat()):
                    path.unlink()


def identity(args) -> bytes:
    """Bind the link to the installed package, resolved state and full invocation.

    The owner-only directory is the access boundary. This digest prevents a
    controller for a different installation or package from driving the clock.
    """
    options = dict(vars(args))
    options.pop("station_service", None)
    options["state_dir"] = str(args.state_dir.resolve())
    options["package"] = str(Path(__file__).resolve().parent)
    options["interpreter"] = sys.executable
    encoded = json.dumps(options, default=str, sort_keys=True).encode()
    return b"radio/1 " + hashlib.sha256(encoded).hexdigest().encode() + b"\n"


class ControllerReader(asyncio.StreamReader):
    # at_eof() also requires an empty buffer. A final notification can
    # still be buffered when the controller goes away during synthesis.
    peer_eof = False
    waiting = None
    on_disconnect = None

    def feed_eof(self):
        self.peer_eof = True
        if self.on_disconnect is not None:
            self.on_disconnect()
        super().feed_eof()
        # Preserve requests already sent by a half-closed stdio controller.
        if self.at_eof() and self.waiting is not None:
            self.waiting.cancel()

    def set_exception(self, exc):
        if self.on_disconnect is not None:
            self.on_disconnect()
        super().set_exception(exc)
        if self.waiting is not None:
            self.waiting.cancel()


@contextlib.asynccontextmanager
async def station_link(sock, args):
    """Answer the controller greeting while starting up. Dispatch only once ready."""
    expected = identity(args)
    ready = asyncio.get_running_loop().create_future()
    clients = {}
    active = None
    stopping = False
    pending = None
    idle = asyncio.Event()
    idle.set()

    class Controller:
        def __init__(self, reader, worker):
            self.reader = reader
            self.worker = worker
            self.tools = worker.tools

        def host_ready(self):
            if (stopping or active is not self.reader or self.reader.peer_eof
                    or self.reader.exception() is not None):
                return
            self.worker.host_has_tools.set()

        async def call(self, name, params):
            nonlocal pending
            if stopping or active is not self.reader:
                raise ConnectionAbortedError
            if name == "lane_tool_effects":
                return await self.worker.call(name, params, host_ready=self.host_ready)
            # A session dispatches frames sequentially. Another pending
            # call can only belong to a disconnected predecessor.
            if pending is not None:
                # Only the new Keeper's read of a single invitation can
                # wait for a coherent snapshot. The worker still checks
                # the recipient and question when the read takes place.
                # Writes and operator status keep their existing handling.
                event = params.get("webhook_event_id") if isinstance(params, dict) else None
                caller = params.get("caller") if isinstance(params, dict) else None
                if not (name == "lane_call" and isinstance(caller, dict)
                        and caller.get("kind") == "keeper"
                        and params.get("tool") == "radio_inbox"
                        and isinstance(event, str) and event
                        and params.get("arguments") == {"webhook_event_id": event}):
                    return await self.worker.call(name, params, previous_pending=True)
                # The predecessor's session may be blocked on reply output.
                # Its operation alone owns this event, never its socket.
                await idle.wait()
                if stopping or active is not self.reader or self.reader.exception() is not None:
                    raise ConnectionAbortedError
            idle.clear()
            pending = asyncio.current_task()
            try:
                return await self.worker.call(name, params)
            finally:
                pending = None
                idle.set()

    async def session(reader, writer):
        nonlocal active

        async def send(frame):
            if stopping:
                raise ConnectionAbortedError
            writer.write(frame)
            await writer.drain()

        try:
            if await asyncio.wait_for(reader.readexactly(len(expected)), timeout=HANDSHAKE_TIMEOUT) != expected:
                return
            if active is not None and not active.peer_eof and active.exception() is None:
                return
            if active is not None and active.waiting is not None:
                active.waiting.cancel()
            active = reader
            await asyncio.wait_for(send(expected), timeout=HANDSHAKE_TIMEOUT)
            if reader.at_eof() or reader.exception() is not None or active is not reader:
                return
            # Cancelling a disconnected reader must not cancel startup for its replacement.
            reader.waiting = asyncio.shield(ready)
            try:
                worker, version = await reader.waiting
            finally:
                reader.waiting = None
            if stopping or active is not reader or reader.at_eof() or reader.exception() is not None:
                return
            worker.host_has_tools.clear()
            worker.air.controller_attached()

            def disconnect():
                if active is reader:
                    worker.host_has_tools.clear()

            reader.on_disconnect = disconnect
            await serve_frames(reader, send, Controller(reader, worker), args.max_reply_bytes, args.installation, version)
        except (asyncio.IncompleteReadError, ConnectionError, TimeoutError):
            pass
        finally:
            if active is reader:
                if reader.on_disconnect is not None:
                    reader.on_disconnect()
                active = None
            writer.close()
            with contextlib.suppress(ConnectionError):
                await writer.wait_closed()

    def accept(reader, writer):
        if stopping or len(clients) >= MAX_CLIENTS:
            writer.transport.abort()
            return
        task = asyncio.create_task(session(reader, writer))
        clients[task] = writer
        task.add_done_callback(clients.pop)

    def protocol():
        return asyncio.StreamReaderProtocol(ControllerReader(limit=frame_limit(args.max_reply_bytes)), accept)

    server = await asyncio.get_running_loop().create_unix_server(protocol, sock=sock)
    try:
        yield ready
    finally:
        stopping = True
        server.close()
        for task, writer in clients.items():
            writer.transport.abort()
            if task is not pending:
                task.cancel()
        await asyncio.gather(*clients, return_exceptions=True)
        await server.wait_closed()


async def bridge(args):
    """Relay one stdio lifetime, with independent backpressure in each direction."""
    path = endpoint(args.station_socket)
    tx = None
    try:
        async with asyncio.timeout(HANDSHAKE_TIMEOUT):
            # The supervisor can launch us just before the station binds or
            # replaces a stale socket. No bytes have crossed the link yet.
            while True:
                try:
                    socket_info(path)
                    rx, tx = await asyncio.open_unix_connection(path)
                    break
                except (FileNotFoundError, ConnectionRefusedError):
                    await asyncio.sleep(CONNECT_RETRY_SECONDS)
            expected = identity(args)
            tx.write(expected)
            await tx.drain()
            if await rx.readexactly(len(expected)) != expected:
                raise RuntimeError("This station does not match the installed radio controller")
        await relay(rx, tx)
    except BaseException:
        if tx is not None:
            tx.transport.abort()
        raise
    finally:
        if tx is not None:
            tx.close()
            with contextlib.suppress(ConnectionError):
                await tx.wait_closed()


async def relay(rx, tx):
    loop = asyncio.get_running_loop()
    incoming = asyncio.StreamReader()
    transport, _ = await loop.connect_read_pipe(lambda: asyncio.StreamReaderProtocol(incoming), sys.stdin.buffer)
    fd = output_pipe()
    blocking = fd is not None and os.get_blocking(fd)

    async def forward():
        while chunk := await incoming.read(65536):
            tx.write(chunk)
            await tx.drain()
        tx.write_eof()

    async def receive():
        # Forward bytes unchanged even when a multibyte character spans reads.
        while data := await rx.read(65536):
            if fd is None:
                sys.stdout.buffer.write(data)
                sys.stdout.buffer.flush()
            else:
                await write_frame(fd, data, transport)

    try:
        if blocking:
            os.set_blocking(fd, False)
        sender, receiver = asyncio.create_task(forward()), asyncio.create_task(receive())
        try:
            done, _ = await asyncio.wait((sender, receiver), return_when=asyncio.FIRST_COMPLETED)
            if sender in done:
                # A normal stdin EOF half-closes the request side. Keep
                # collecting pending replies. A failed send must fail the link.
                await sender
            await receiver
        finally:
            sender.cancel()
            receiver.cancel()
            await asyncio.gather(sender, receiver, return_exceptions=True)
    finally:
        transport.close()
        if blocking:
            os.set_blocking(fd, True)


def run_published(argv=None):
    """Run the precise worker command installed for this station without stdio."""
    import argparse
    import tomllib

    from models import read_private_file, workspace_root

    parser = argparse.ArgumentParser(description="Run this installed radio station independently of MASC")
    parser.add_argument("--state-dir", type=Path, required=True, help="Existing persistent state allocated by MASC")
    args = parser.parse_args(argv)
    package = Path(__file__).resolve().parent
    manifest = tomllib.loads(read_private_file(package / "lane.toml", secret=True).decode())
    command = manifest["command"]
    if (command[1:3] != ["-B", "worker.py"] or not Path(command[0]).is_absolute()
            or "--station-socket" not in command or "--base-path" not in command
            or "--station-service" in command):
        parser.error("Publish the radio package with --station-socket first")
    state = args.state_dir.resolve(strict=True)
    base = Path(command[command.index("--base-path") + 1])
    native = workspace_root(base) / "lane-addons" / "native-state"
    if state.name != "state" or state.parent.parent != native:
        parser.error("Use this workspace's persistent Lane state directory")
    # Match Lane_addon_worker_state.native_identity and ensure_native_directory.
    instance = json.dumps(["configuration", manifest["id"]], separators=(",", ":"))
    owner = json.dumps([instance, manifest["id"]], separators=(",", ":")).encode()
    if (state.parent.name != hashlib.sha256(b"native:" + owner).hexdigest()
            or read_private_file(state.parent / "owner", secret=True) != owner):
        parser.error("The persistent state belongs to a different installation")
    values = {"{state_dir}": str(state), "{max_reply_bytes}": str(manifest["resources"]["max_reply_bytes"])}
    argv = [values.get(arg, arg) for arg in command] + ["--station-service"]
    os.chdir(package)
    os.execv(argv[0], argv)


if __name__ == "__main__":
    run_published()
