"""Carry the existing MASC OpenSSH shim protocol to a leased Firecracker guest.

The supervisor passes one verified connection, never an agent path or a
launcher command. The forced command owns that FD only until the shim exits.
SSH multiplexing keeps the master channel open independently of VM leases.
"""

from __future__ import annotations

from collections.abc import Mapping
from contextlib import nullcontext, suppress
from dataclasses import dataclass
from enum import Enum
import json
import logging
import os
from pathlib import Path
import re
import select
import socket
import socketserver
import struct
import sys
from threading import TIMEOUT_MAX, Thread
import time
from typing import BinaryIO, cast

from boot_plan import Refusal, keeper_segment, mapping, positive, text, volume_bytes
from compute_guest import (
    Cancelled, Firecracker, GuestHandshakeTimeout, GuestTransportError, GuestUnavailable, GuestUnsaved,
    Profile, chunk, encode, read_trailer, with_guest,
)
from compute_jobs import Jobs, fields
from compute_workspaces import Backend, Caller, PriorGuest, Workspace
from fc_runtime import inspect_guests
from fc_store import decode, directory
from workspace_internet import Internet


class Command(Enum):
    OPEN = "masc-exec-shim --probe && exec cat"
    PROBE = "echo ready && exec masc-exec-shim --probe"
    RUN = "echo ready && exec masc-exec-shim"


_TICKET = re.compile(r"[a-f0-9]{32}")
TICKET_CAPABILITY = "masc-workspace-ticket-v1"
TERMINAL_TIMEOUT = 124
STDOUT = 1
# On a pool master only. The server has a run waiting for this probe.
# The next byte releases the probe. Neither byte reaches the guest.
FIRST_RUN = b"+"


@dataclass(frozen=True)
class Terminal:
    owner: str
    generation: str


def channel_fields(words: list[str]) -> tuple[str, Command | Terminal, str | None]:
    """The optional correlation ID is inert, never an owner, argument or credential."""
    match words:
        case [owner, action] if action in ("open", "probe", "run"):
            return workspace_name(owner), Command[action.upper()], None
        case [owner, "run", ticket] if _TICKET.fullmatch(ticket):
            return workspace_name(owner), Command.RUN, ticket
        case [owner, "terminal", generation] if owner != ".install" and re.fullmatch("[a-f0-9]{32}", generation):
            return workspace_name(owner), Terminal(owner, generation), None
        case _:
            raise Refusal("expected one MASC workspace pool channel")


def workspace_name(name: str) -> str:
    if not isinstance(name, str) or not name.isascii() or len(name) > 128:
        raise Refusal("invalid workspace name")
    return keeper_segment(name)


def specification(value: object, profiles: Mapping[str, Profile]) -> Workspace:
    entry = fields(value, {"profile", "work_size", "idle_sec"})
    profile = text(entry, "profile")
    if profile not in profiles:
        raise Refusal("unknown workspace profile")
    size = text(entry, "work_size")
    volume_bytes(size)
    idle = positive(entry, "idle_sec")
    if idle > TIMEOUT_MAX:
        raise Refusal("workspace idle interval exceeds the host clock range")
    return Workspace(profile, size, idle)


def declarations(raw: object, profiles: Mapping[str, Profile]) -> dict[str, Workspace]:
    if not isinstance(raw, dict):
        raise Refusal("expected a table of workspaces")
    return {workspace_name(name): specification(value, profiles) for name, value in raw.items()}


def policy(cfg: Mapping, profiles: Mapping[str, Profile]) -> dict[str, Workspace] | Workspace:
    if "workspace_pool" not in cfg:
        return declarations(cfg.get("workspaces", {}), profiles)
    if "workspaces" in cfg:
        raise Refusal("choose a dedicated workspace pool or individual workspace keys")
    return specification(cfg["workspace_pool"], profiles)


def prior_guests(backend: Firecracker) -> list[PriorGuest]:
    # Use the actual resource sizes, including for removed declarations
    # and profiles that have changed since the last service started.
    prior = []
    seen = set()
    for guest in inspect_guests(backend.store, backend.workspace, None):
        name = keeper_segment(text(guest, "id"))
        if name in seen:
            raise Refusal("duplicate workspace guest")
        seen.add(name)
        if guest["owner_alive"]:
            raise Refusal("another worker still owns a workspace")
        state = text(mapping(guest["status"], "guest status"), "state")
        if state not in ("running", "stopped"):
            raise Refusal("unknown workspace guest status")
        config = mapping(guest["configuration"], "guest configuration")
        resources = mapping(config["resources"], "guest resources")
        memory, extra = divmod(positive(resources, "memoryInBytes"), 1024 * 1024)
        if extra:
            raise Refusal("invalid workspace memory size")
        prior.append(PriorGuest(backend, name, guest, positive(resources, "cpus"), memory, state == "running"))
    return prior


class Server(socketserver.ThreadingMixIn, socketserver.UnixStreamServer):
    def __init__(self, path: Path, jobs: Jobs, backend: Backend, specs: dict[str, Workspace] | Workspace,
                 internet: Internet | None = None):
        self.jobs = jobs
        self.internet = internet
        self.backend = backend
        self.specs = specs
        super().__init__(str(path), Request)

    def server_close(self):
        self.jobs.workspaces.close()
        super().server_close()


class Request(socketserver.StreamRequestHandler):
    def detach(self):
        # End the caller's wait before the lease starts its idle interval.
        with suppress(OSError):
            self.connection.shutdown(socket.SHUT_WR)

    def grant(self, conn: socket.socket, _stream: BinaryIO):
        try:
            socket.send_fds(self.connection, [b"+"], [conn.fileno()])
        except OSError as error:
            # A disconnected SSH client says nothing about VM health.
            self.detach()
            raise Refusal("workspace client disconnected before handoff") from error

    def serve_channel(self, server: Server, owner: str, spec: Workspace, started: float,
                      command: Command | Terminal, ticket: str | None):
        workspaces = server.jobs.workspaces
        generation = command.generation if isinstance(command, Terminal) else None
        caller = Caller(self.connection)
        with workspaces.lease(owner, spec, server.jobs, server.backend, caller,
                              terminal_generation=generation) as guest:
            workspaces.ask(owner, server.backend.silence_sec, lambda left: with_guest(
                guest["vsock"], server.backend.identity, caller, self.grant, starting=False, within=left))
            delay = time.monotonic() - started
            logging.info("Workspace %s generation %s channel ready in %.3fs", owner, guest["generation"], delay)
            # Operator time holds capacity but it is neither a Keeper
            # handoff nor a health probe. Preserve the last Keeper ticket.
            with (nullcontext() if isinstance(command, Terminal) else
                  workspaces.granted(owner, delay=delay, probe=command != Command.RUN, ticket=ticket)):
                try:
                    # The forced command closes its control socket after the
                    # guest channel, including on cancellation or process death.
                    try:
                        after_probe = self.rfile.read(1)
                    finally:
                        # The guest answered. The handoff to the next
                        # channel below is independent of guest health.
                        workspaces.heard(owner)
                    if (after_probe == FIRST_RUN and command == Command.OPEN
                            and isinstance(server.specs, Workspace)):
                        # The master may last much longer than a VM. Even
                        # a client that never completes the handoff can
                        # only hold it for one configured idle interval.
                        self.connection.settimeout(spec.idle_sec)
                        with suppress(TimeoutError):
                            self.rfile.read(1)
                finally:
                    self.detach()

    def handle(self):
        server = cast(Server, self.server)
        try:
            # owner (128), verb, optional hex ticket and delimiters
            line = self.rfile.readline(172)
            if not line.endswith(b"\n"):
                raise Refusal("missing workspace name")
            words = line[:-1].decode("ascii").split(" ")
            match words:
                case ["internet", ("on" | "off") as wanted] if server.internet is not None:
                    server.internet.switch(wanted == "on")
                    self.connection.sendall(b"+")
                    return
                case _:
                    pass
            owner, command, ticket = channel_fields(words)
            if (ticket is not None or isinstance(command, Terminal)) and not isinstance(server.specs, Workspace):
                raise Refusal("pool request on a fixed-key channel")
            spec = server.specs if isinstance(server.specs, Workspace) else server.specs.get(owner)
            if spec is None:
                raise Refusal("workspace is not configured")

            started = time.monotonic()
            try:
                self.serve_channel(server, owner, spec, started, command, ticket)
            except (GuestUnavailable, GuestHandshakeTimeout):
                if isinstance(command, Terminal):
                    raise
                # Only the pre-handoff handshake can take this path. The
                # forced command has no descriptor and has sent no input.
                logging.warning("Workspace %s did not answer before handoff, requesting a fresh guest", owner)
                self.serve_channel(server, owner, spec, started, command, ticket)
        except Cancelled:
            logging.warning("Workspace request ended before its guest answered")
        except (OSError, ValueError, GuestTransportError) as error:
            logging.warning("Workspace request failed: %s", error)


def copy_input(guest: socket.socket):
    # A host half-close would also lose the Firecracker reply. Use the
    # agent's V envelopes around the original unmodified shim input stream.
    try:
        while True:
            data = os.read(0, 65535)
            guest.sendall(struct.pack(">H", len(data)) + data)
            if not data:
                return
    except OSError:
        try:
            guest.shutdown(socket.SHUT_RDWR)
        except OSError:
            pass  # The output reader already closed the connection.


def terminal_request(terminal: Terminal) -> bytes:
    # The forced command supplies the entire exec request before any
    # browser input. Only the guest interprets the subsequent PTY data.
    import inspect
    import workspace_pty

    argv = ["/usr/bin/python3", "-I", "-S", "-B", "-c", inspect.getsource(workspace_pty)]
    root = encode(("/masc-work/" + terminal.owner).encode())
    # The box of a Keeper's own command, with the devices a PTY needs.
    body = json.dumps(dict(v=3, mode="terminal", argv=[encode(s.encode()) for s in argv],
                           env=[], cwd=root, remote_root=root, stdin_stream=True,
                           timeout_sec=3600), separators=(",", ":")).encode()
    frame = struct.pack(">Q", len(body)) + body
    return struct.pack(">H", len(frame)) + frame


def relay(guest: socket.socket, command: Command | Terminal, *, pool: bool = False) -> int:
    terminal = isinstance(command, Terminal)
    if not terminal and command != Command.OPEN:
        sys.stdout.buffer.write(b"ready\n")
        sys.stdout.buffer.flush()
    if command == Command.RUN or terminal:
        guest.sendall(b"V" + (terminal_request(command) if isinstance(command, Terminal) else b""))
        # One short-lived process per SSH channel. Read raw fd 0 so a
        # blocked input cannot hold a buffered stdio lock during shutdown.
        Thread(target=copy_input, args=(guest,), daemon=True).start()
    else:
        guest.sendall(b"P")
    # Advertise the pool transport only on the two bounded shim probes.
    # A RUN remains a byte stream and its stdin never contains a ticket.
    probe = bytearray() if pool and command in (Command.OPEN, Command.PROBE) else None
    terminal_tail = b""
    with guest.makefile("rb") as incoming:
        while True:
            kind, data = chunk(incoming)
            if kind == 4:
                if len(data) != 5 or data[0] != 0:
                    raise GuestTransportError("workspace shim did not exit normally")
                code = int.from_bytes(data[1:], "big")
                if code > 255:
                    raise GuestTransportError("invalid workspace exit code")
                if terminal:
                    # SSH reports the shim's status. Its v3 trailer, not
                    # the interactive shell, reports the one-hour limit.
                    if code != 0:
                        raise GuestTransportError("terminal shim exited abnormally")
                    _, result = read_trailer(terminal_tail)
                    if result["timed_out"]:
                        return TERMINAL_TIMEOUT
                    if result["exit"] != 0:
                        raise GuestTransportError("terminal pump exited abnormally")
                    return 0
                if probe is not None:
                    if code == 0:
                        answer = decode(probe.decode("utf-8"))
                        caps = answer.get("capabilities")
                        if not isinstance(caps, list) or not all(isinstance(c, str) for c in caps):
                            raise GuestTransportError("invalid workspace probe")
                        advertised = {**answer, "capabilities": [*caps, TICKET_CAPABILITY]}
                        sys.stdout.buffer.write(json.dumps(advertised, separators=(",", ":")).encode() + b"\n")
                    else:
                        sys.stdout.buffer.write(probe)
                    sys.stdout.buffer.flush()
                return code
            if kind not in (2, 3):
                raise GuestTransportError("invalid workspace relay output")
            if terminal and kind == 3:
                terminal_tail = (terminal_tail + data)[-65536:]
                continue
            if kind == 2 and probe is not None:
                if len(probe) + len(data) > 65536:
                    raise GuestTransportError("oversized workspace probe")
                probe.extend(data)
                continue
            target = sys.stdout.buffer if kind == 2 else sys.stderr.buffer
            target.write(data)
            target.flush()


def forward(state: Path, keeper: str) -> int:
    try:
        command = Command(os.environ.get("SSH_ORIGINAL_COMMAND"))
    except ValueError as error:
        raise Refusal("this key only accepts the MASC workspace shim protocol") from error
    return connect(state, "workspace.sock", workspace_name(keeper), command)


def forward_pool(state: Path) -> int:
    # Only the MASC server holds this key. The original command is data,
    # never shell input. A fixed-owner key cannot select this socket.
    match os.environ.get("SSH_ORIGINAL_COMMAND", "").split(" "):
        case ["masc-workspace", *words]:
            owner, command, ticket = channel_fields(words)
            return connect(state, "pool.sock", owner, command, ticket=ticket)
        case ["masc-internet", ("on" | "off") as wanted]:
            return turn_internet(state, wanted)
        case _:
            raise Refusal("expected one MASC workspace pool channel")


def turn_internet(state: Path, wanted: str) -> int:
    """0 comes after the change, so a switch turned off has already ended open connections.
    1 says that nothing confirmed it. A worker without the switch refuses the command with 2."""
    try:
        with socket.socket(socket.AF_UNIX, socket.SOCK_STREAM) as supervisor:
            supervisor.connect(str(directory(state) / "pool.sock"))
            supervisor.sendall(f"internet {wanted}\n".encode("ascii"))
            if supervisor.recv(1) == b"+":
                return 0
        detail = "no confirmation"
    except (OSError, Refusal) as error:
        detail = type(error).__name__
    print(f"masc-firecracker: the service did not confirm the internet switch: {detail}", file=sys.stderr)
    return 1


def await_handoff(supervisor: socket.socket, answers: int):
    # sshd does not stop this process when its client leaves. It closes the
    # other end of [answers], and then nobody waits for this guest any more.
    poller = select.poll()
    poller.register(supervisor, select.POLLIN)
    poller.register(answers, 0)
    if supervisor.fileno() not in dict(poller.poll()):
        raise Refusal("the SSH client left before its workspace answered")


def handoff_probe(supervisor: socket.socket, source: int, answers: int) -> None:
    """Hold a completed pool probe only if the opening client already asked.

    No new round trip. A late request follows ordinary admission. Preserve
    the master's echo and stop at the next byte, EOF, peer loss or the
    supervisor's idle cutoff.
    """
    events = select.poll()
    events.register(source, select.POLLIN)
    if not events.poll(0):
        return
    marker = os.read(source, 1)
    if marker:
        os.write(answers, marker)
    if marker == FIRST_RUN:
        supervisor.sendall(FIRST_RUN)
        events.register(supervisor, select.POLLIN)
        events.register(answers, 0)
        events.poll()


def connect(state: Path, channel: str, keeper: str, command: Command | Terminal, *, ticket: str | None = None) -> int:
    if not state.is_absolute():
        raise Refusal("workspace state needs an absolute path")
    with socket.socket(socket.AF_UNIX, socket.SOCK_STREAM) as supervisor:
        supervisor.connect(str(directory(state) / channel))
        if isinstance(command, Terminal):
            fields = [keeper, "terminal", command.generation]
        else:
            fields = [keeper, command.name.lower()]
        if ticket is not None:
            fields.append(ticket)
        supervisor.sendall((" ".join(fields) + "\n").encode("ascii"))
        await_handoff(supervisor, STDOUT)
        result, fds, _, _ = socket.recv_fds(supervisor, 1, 1)
        if result != b"+" or len(fds) != 1:
            for fd in fds:
                os.close(fd)
            raise Refusal("workspace unavailable before request, check the worker log and capacity")
        with socket.socket(fileno=fds[0]) as guest:
            try:
                code = relay(guest, command, pool=channel == "pool.sock")
            except GuestUnsaved as error:
                raise Refusal(str(error)) from error
            except GuestTransportError as error:
                raise Refusal("workspace response interrupted, check the outcome before retrying") from error
        if channel == "pool.sock" and command == Command.OPEN and code == 0:
            handoff_probe(supervisor, 0, STDOUT)
    if command == Command.OPEN and code == 0:
        # Equivalent to the keeper connection's "exec cat". A master that
        # outlives an idle stop must not keep the workspace allocated.
        while data := os.read(0, 65535):
            sys.stdout.buffer.write(data)
            sys.stdout.buffer.flush()
    return code
