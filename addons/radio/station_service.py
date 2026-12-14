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

from models import directory
from radio_mcp import frame_limit, output_pipe, serve_frames, write_frame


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
                try:
                    probe.connect(str(path))
                except ConnectionRefusedError:
                    if os.path.samestat(old, socket_info(path)):
                        path.unlink()
                else:
                    raise RuntimeError("Another station is listening on this endpoint")
        sock.bind(str(path))
        os.chmod(path, 0o600)
        bound = socket_info(path)
        try:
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


async def serve_station(sock, args, worker, version):
    """A disconnect closes only that controller's stream. Never retry a call."""
    expected = identity(args)
    clients = set()
    attached = asyncio.Lock()

    async def session(reader, writer):
        async def send(frame):
            writer.write(frame)
            await writer.drain()

        task = asyncio.current_task()
        clients.add(task)
        try:
            if await reader.readexactly(len(expected)) != expected or attached.locked():
                return
            async with attached:
                worker.air.controller_attached()
                await send(expected)
                await serve_frames(reader, send, worker, args.max_reply_bytes, args.installation, version)
        except (asyncio.IncompleteReadError, ConnectionError):
            pass
        finally:
            writer.close()
            clients.discard(task)

    server = await asyncio.start_unix_server(session, sock=sock, limit=frame_limit(args.max_reply_bytes))
    try:
        await asyncio.Future()
    finally:
        server.close()
        for task in clients:
            task.cancel()
        await asyncio.gather(*clients, return_exceptions=True)
        await server.wait_closed()


async def bridge(args):
    """Relay one stdio lifetime, with independent backpressure in each direction."""
    path = endpoint(args.station_socket)
    socket_info(path)
    rx, tx = await asyncio.open_unix_connection(path)
    try:
        expected = identity(args)
        tx.write(expected)
        await tx.drain()
        if await rx.readexactly(len(expected)) != expected:
            raise RuntimeError("This station does not match the installed radio controller")
        await relay(rx, tx)
    finally:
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
        sender = asyncio.create_task(forward())
        try:
            await receive()
        finally:
            sender.cancel()
            await asyncio.gather(sender, return_exceptions=True)
    finally:
        transport.close()
        if blocking:
            os.set_blocking(fd, True)


def run_published():
    """Run the precise worker command installed for this station without stdio."""
    import argparse
    import tomllib

    from models import read_private_file, workspace_root

    parser = argparse.ArgumentParser(description="Run this installed radio station independently of MASC")
    parser.add_argument("--state-dir", type=Path, required=True, help="Existing persistent state allocated by MASC")
    args = parser.parse_args()
    package = Path(__file__).resolve().parent
    manifest = tomllib.loads(read_private_file(package / "lane.toml", secret=True).decode())
    command = manifest["command"]
    if (command[1:3] != ["-B", "worker.py"] or not Path(command[0]).is_absolute()
            or "--station-socket" not in command or "--station-service" in command):
        parser.error("Publish the radio package with --station-socket first")
    state = args.state_dir.resolve(strict=True)
    base = Path(command[command.index("--base-path") + 1])
    native = workspace_root(base) / "lane-addons" / "native-state"
    if state.name != "state" or state.parent.parent != native:
        parser.error("Use this workspace's persistent Lane state directory")
    owner, addon = json.loads(read_private_file(state.parent / "owner", secret=True))
    if json.loads(owner) != ["configuration", manifest["id"]] or addon != manifest["id"]:
        parser.error("The persistent state belongs to a different installation")
    values = {"{state_dir}": str(state), "{max_reply_bytes}": str(manifest["resources"]["max_reply_bytes"])}
    argv = [values.get(arg, arg) for arg in command] + ["--station-service"]
    os.chdir(package)
    os.execv(argv[0], argv)


if __name__ == "__main__":
    run_published()
