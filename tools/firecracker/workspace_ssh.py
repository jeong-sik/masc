"""Carry the existing MASC OpenSSH shim protocol to a leased Firecracker guest.

The supervisor passes one verified connection, never an agent path or a
launcher command. The forced command owns that FD only until the shim exits.
SSH multiplexing keeps the master channel open independently of VM leases.
"""

from __future__ import annotations

from collections.abc import Mapping
from contextlib import suppress
from enum import Enum
import logging
import os
from pathlib import Path
import socket
import socketserver
import struct
import sys
from threading import TIMEOUT_MAX, Thread
import time
from typing import BinaryIO, cast

from boot_plan import Refusal, keeper_segment, mapping, positive, text, volume_bytes
from compute_guest import (
    Cancellation, Firecracker, GuestTransportError, GuestUnavailable, Profile, chunk, with_guest,
)
from compute_jobs import Jobs, fields
from compute_workspaces import Backend, PriorGuest, Workspace
from fc_runtime import inspect_guests
from fc_store import directory


class Command(Enum):
    OPEN = "masc-exec-shim --probe && exec cat"
    PROBE = "echo ready && exec masc-exec-shim --probe"
    RUN = "echo ready && exec masc-exec-shim"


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
    def __init__(self, path: Path, jobs: Jobs, backend: Backend, specs: dict[str, Workspace] | Workspace):
        self.jobs = jobs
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

    def serve_channel(self, server: Server, owner: str, spec: Workspace, started: float):
        with server.jobs.workspaces.lease(owner, spec, server.jobs, server.backend) as guest:
            with_guest(guest["vsock"], server.backend.identity, Cancellation(), self.grant, starting=False)
            logging.info("Workspace %s generation %s channel ready in %.3fs",
                         owner, guest["generation"], time.monotonic() - started)
            try:
                # The forced command closes its control socket after the
                # guest channel, including on cancellation or process death.
                self.connection.settimeout(None)
                self.rfile.read(1)
            finally:
                self.detach()

    def handle(self):
        server = cast(Server, self.server)
        try:
            self.connection.settimeout(10)
            line = self.rfile.readline(130)
            if not line.endswith(b"\n"):
                raise Refusal("missing workspace name")
            owner = workspace_name(line[:-1].decode("ascii"))
            spec = server.specs if isinstance(server.specs, Workspace) else server.specs.get(owner)
            if spec is None:
                raise Refusal("workspace is not configured")

            started = time.monotonic()
            try:
                self.serve_channel(server, owner, spec, started)
            except GuestUnavailable:
                # Only the pre-handoff handshake can take this path. The
                # forced command has no descriptor and has sent no input.
                logging.warning("Workspace %s was unreachable before handoff, requesting a fresh guest", owner)
                self.serve_channel(server, owner, spec, started)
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


def relay(guest: socket.socket, command: Command) -> int:
    if command != Command.OPEN:
        sys.stdout.buffer.write(b"ready\n")
        sys.stdout.buffer.flush()
    if command == Command.RUN:
        guest.sendall(b"V")
        # One short-lived process per SSH channel. Read raw fd 0 so a
        # blocked input cannot hold a buffered stdio lock during shutdown.
        Thread(target=copy_input, args=(guest,), daemon=True).start()
    else:
        guest.sendall(b"P")
    with guest.makefile("rb") as incoming:
        while True:
            kind, data = chunk(incoming)
            if kind == 4:
                if len(data) != 5 or data[0] != 0:
                    raise GuestTransportError("workspace shim did not exit normally")
                code = int.from_bytes(data[1:], "big")
                if code > 255:
                    raise GuestTransportError("invalid workspace exit code")
                return code
            if kind not in (2, 3):
                raise GuestTransportError("invalid workspace relay output")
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
        case ["masc-workspace", owner, action] if action in ("open", "probe", "run"):
            return connect(state, "pool.sock", workspace_name(owner), Command[action.upper()])
        case _:
            raise Refusal("expected one MASC workspace pool channel")


def connect(state: Path, channel: str, keeper: str, command: Command) -> int:
    if not state.is_absolute():
        raise Refusal("workspace state needs an absolute path")
    with socket.socket(socket.AF_UNIX, socket.SOCK_STREAM) as supervisor:
        supervisor.connect(str(directory(state) / channel))
        supervisor.sendall(keeper.encode("ascii") + b"\n")
        result, fds, _, _ = socket.recv_fds(supervisor, 1, 1)
        if result != b"+" or len(fds) != 1:
            for fd in fds:
                os.close(fd)
            raise Refusal("workspace unavailable before request, check the worker log and capacity")
        with socket.socket(fileno=fds[0]) as guest:
            try:
                code = relay(guest, command)
            except GuestTransportError as error:
                raise Refusal("workspace response interrupted, check the outcome before retrying") from error
    if command == Command.OPEN and code == 0:
        # Equivalent to the keeper connection's "exec cat". A master that
        # outlives an idle stop must not keep the workspace allocated.
        while data := os.read(0, 65535):
            sys.stdout.buffer.write(data)
            sys.stdout.buffer.flush()
    return code
