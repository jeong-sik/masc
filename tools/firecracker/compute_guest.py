"""Run a bounded job against the existing Firecracker launcher and guest shim."""

from __future__ import annotations

import base64
from collections.abc import Callable
from contextlib import contextmanager, suppress
from dataclasses import dataclass
from hashlib import md5
from io import BufferedReader, RawIOBase
import json
import os
from pathlib import Path
import re
import select
import socket
import struct
import subprocess
import sys
from threading import Event, Lock
import time
from typing import BinaryIO, TypeVar

from boot_plan import Refusal, Volume
from fc_process import check_host
from fc_runtime import delete_volume, inspect_guests, stop
from fc_store import open_store, private
from workspace_internet import Internet

MAX_FILE_BYTES = 2 * 1024 * 1024
MAX_FILES = 16
MAX_WIRE_BYTES = 4 * 1024 * 1024
_IDENTITY = re.compile(r"(?:[a-f0-9]{40}|[a-f0-9]{64})/clean")
_SEGMENT = re.compile(r"[A-Za-z0-9_.-]+")
_CALLER_POLL_SECONDS = 0.25
# A connection made before the agent listens can stay silent for good. The
# next one waits twice as long, for an agent that is only slow.
_FIRST_HELLO_SECONDS = 1


class Cancelled(Exception):
    """Whoever waited for this no longer does."""


class GuestTransportError(Exception):
    """A command outcome cannot be inferred from an incomplete exchange."""


class GuestStreamEnded(GuestTransportError):
    """The relay closed before sending a complete frame."""


class GuestUnsaved(GuestTransportError):
    """The guest could not put what the command wrote on its work disk."""


class GuestUnavailable(GuestTransportError):
    """The existing guest disappeared before a request could be handed over."""


class GuestHandshakeTimeout(GuestTransportError):
    """The relay did not complete a handshake within the readiness window."""


class WorkspaceSyncFailed(Refusal):
    """The guest's sync command exited unsuccessfully."""


@dataclass(frozen=True)
class Profile:
    image: str
    cpus: int
    memory_mib: int
    work_size: str
    timeout_sec: int


@dataclass(frozen=True)
class Run:
    stdout: bytes
    stderr: bytes
    trailer: dict
    stdout_truncated: bool
    stderr_truncated: bool

    @property
    def ok(self) -> bool:
        return self.trailer["exit"] == 0 and not self.trailer["timed_out"]


class Cancellation:
    def __init__(self):
        self.event = Event()
        self.lock = Lock()
        self.connection: socket.socket | None = None

    def check(self):
        if self.event.is_set():
            raise Cancelled()

    def cancel(self):
        with self.lock:
            self.event.set()
            if self.connection is not None:
                with suppress(OSError):
                    self.connection.shutdown(socket.SHUT_RDWR)

    @contextmanager
    def connected(self, connection: socket.socket):
        with self.lock:
            self.check()
            self.connection = connection
        try:
            yield
        finally:
            with self.lock:
                self.connection = None


def encode(data: bytes) -> str:
    return base64.b64encode(data).decode("ascii")


def guest_path(path: str) -> str:
    if not isinstance(path, str) or not path or len(path) > 512 or not all(
        _SEGMENT.fullmatch(part) and part not in {".", ".."} for part in path.split("/")
    ):
        raise Refusal("files must have a relative guest path without traversal")
    return path


def read_exact(stream: BinaryIO, size: int) -> bytes:
    data = stream.read(size)
    if len(data) != size:
        raise GuestStreamEnded("guest response ended before a complete frame")
    return data


def chunk(stream: BinaryIO) -> tuple[int, bytes]:
    kind, size = struct.unpack(">BI", read_exact(stream, 5))
    if size > 65536:
        raise GuestTransportError("guest frame exceeds the relay limit")
    data = read_exact(stream, size)
    if kind == 5:
        raise GuestUnsaved("the VM could not save the work disk: " + data.decode(errors="replace"))
    return kind, data


def read_trailer(stderr: bytes) -> tuple[int, dict]:
    split = stderr.rsplit(b"\x1e", 2)
    try:
        before, payload, after = split
        result = json.loads(payload)["masc_exec_result"]
        if (after or result["v"] != 3 or type(result["timed_out"]) is not bool
                or (result["exit"] is not None
                    and (type(result["exit"]) is not int or not 0 <= result["exit"] <= 255))
                or (result["signal"] is not None
                    and (type(result["signal"]) is not int or result["signal"] <= 0))
                or (result["shim_error"] is not None and not isinstance(result["shim_error"], str))
                or sum(result[key] is not None for key in ("exit", "signal", "shim_error")) > 1
                or (all(result[key] is None for key in ("exit", "signal", "shim_error"))
                    and not result["timed_out"])):
            raise ValueError("invalid trailer")
    except (ValueError, UnicodeError, KeyError, TypeError) as error:
        raise GuestTransportError("guest command has no valid completion trailer") from error
    return len(before), result


_T = TypeVar("_T")


class Answers(RawIOBase):
    """What the guest sends, until its caller leaves or [until] comes, also while it still sends."""

    def __init__(self, conn: socket.socket, cancellation: Cancellation, until: float | None):
        self.conn = conn
        self.cancellation = cancellation
        self.until = until
        self.poller = select.poll()
        self.poller.register(conn, select.POLLIN)

    def readable(self) -> bool:
        return True

    def readinto(self, buffer) -> int:
        while True:
            self.cancellation.check()
            if self.until is not None and time.monotonic() >= self.until:
                raise TimeoutError("the guest did not finish its answer in time")
            if self.poller.poll(1000 * _CALLER_POLL_SECONDS):
                return self.conn.recv_into(buffer)


def with_guest(vsock: str, identity: str, cancellation: Cancellation,
               request: Callable[[socket.socket, BinaryIO], _T], *,
               starting: bool = True, within: float | None,
               answer_within: float | None = None) -> _T:
    # Readiness retries end before any request byte is sent. A broken
    # connection after submission never triggers a second command.
    #
    # A host without a free CPU only delays a guest. It has [within] to say
    # hello, or with None until its VM ends or the caller cancels. What
    # [request] reads has [answer_within] in all, or no limit with None.
    deadline = None if within is None else time.monotonic() + within
    hello_wait = _FIRST_HELLO_SECONDS
    while True:
        until = time.monotonic() + hello_wait
        if deadline is not None:
            until = min(until, deadline)
        with socket.socket(socket.AF_UNIX, socket.SOCK_STREAM) as conn, cancellation.connected(conn):
            conn.settimeout(max(until - time.monotonic(), _CALLER_POLL_SECONDS))
            try:
                try:
                    conn.connect(vsock)
                except (FileNotFoundError, ConnectionRefusedError) as error:
                    # The launcher returned after it saw Firecracker run, and
                    # Firecracker listens here before it boots the guest.
                    if starting:
                        raise GuestTransportError("the VM ended before its guest answered") from error
                    raise GuestUnavailable("existing guest socket is unavailable") from error
                conn.sendall(b"CONNECT 1023\n")
                answers = Answers(conn, cancellation, until)
                with BufferedReader(answers) as stream:
                    ack = stream.readline(32)
                    if not ack:
                        raise ConnectionError("guest relay is not listening yet")
                    if not ack.startswith(b"OK "):
                        raise GuestTransportError("vsock did not acknowledge the connection")
                    try:
                        kind, hello = chunk(stream)
                    except GuestStreamEnded as error:
                        raise ConnectionError("guest relay closed before hello") from error
                    if kind != 1:
                        raise GuestTransportError("missing guest hello")
                    try:
                        peer = json.loads(hello)
                    except ValueError as error:
                        raise GuestTransportError("invalid guest hello") from error
                    if peer != {
                        "relay_version": 2, "source_identity": identity, "root_read_only": True,
                        "no_new_privs": True, "uid": os.getuid(), "gid": os.getgid(),
                    }:
                        raise GuestTransportError("guest shim or execution identity differs from the profile")
                    cancellation.check()
                    conn.settimeout(answer_within)
                    answers.until = None if answer_within is None else time.monotonic() + answer_within
                    try:
                        return request(conn, stream)
                    except OSError as error:
                        cancellation.check()
                        raise GuestTransportError("guest connection interrupted during execution") from error
            except GuestTransportError:
                cancellation.check()
                raise
            except OSError as error:
                cancellation.check()
                if deadline is not None and time.monotonic() >= deadline:
                    raise GuestHandshakeTimeout("guest socket did not become available") from error
                if isinstance(error, TimeoutError):
                    hello_wait *= 2
        cancellation.event.wait(_CALLER_POLL_SECONDS)


def run_on_guest(vsock: str, identity: str, cwd: str, argv: list[str], *,
                 cancellation: Cancellation, timeout: int, silence: float, stdin: bytes = b"",
                 starting: bool = True, within: float | None,
                 heard: Callable[[], None] = lambda: None) -> Run:
    """The guest ends the command at [timeout], and has [silence] to say that it ended."""
    data = json.dumps({
        "v": 3, "mode": "guest_local", "argv": [encode(arg.encode()) for arg in argv],
        "env": [], "cwd": encode(cwd.encode()), "remote_root": encode(b"/masc-work"),
        "stdin_len": len(stdin), "timeout_sec": timeout,
    }, separators=(",", ":")).encode()

    def request(conn: socket.socket, stream: BinaryIO) -> Run:
        heard()
        conn.sendall(b"R" + struct.pack(">Q", len(data) + len(stdin)) + data + stdin)
        return receive(stream)

    return with_guest(vsock, identity, cancellation, request, starting=starting, within=within,
                      answer_within=timeout + silence)


def receive(stream: BinaryIO) -> Run:
    output = bytearray()
    errors = bytearray()
    tail = b""
    stdout_bytes = stderr_bytes = 0
    while True:
        kind, data = chunk(stream)
        if kind == 4:
            if len(data) != 5 or data[0] not in (0, 1) or data[0] == 1:
                raise GuestTransportError("guest shim did not exit normally")
            before, trailer = read_trailer(tail)
            trailer_bytes = len(tail) - before
            stderr_bytes -= trailer_bytes
            if stderr_bytes < len(errors):
                del errors[stderr_bytes:]
            return Run(bytes(output), bytes(errors), trailer,
                       stdout_bytes > len(output), stderr_bytes > len(errors))
        if kind == 2:
            stdout_bytes += len(data)
            output.extend(data[:MAX_FILE_BYTES - len(output)])
        elif kind == 3:
            stderr_bytes += len(data)
            errors.extend(data[:MAX_FILE_BYTES - len(errors)])
            tail = (tail + data)[-65536:]
        else:
            raise GuestTransportError("unexpected guest relay frame")


# The input tree is fresh and contains only regular files staged by the
# worker. Export resolves the output inside the job tree and refuses links
# outside it and devices or pipes before opening the file.
_IMPORT = 'case "$1" in */*) mkdir -p -- "${1%/*}" || exit 1;; esac; exec cat >"$1"'
_EXPORT = (
    'p=$(readlink -f -- "$1") || exit 1; '
    'case "$p" in "$PWD"/*) ;; *) exit 1;; esac; '
    'test -f "$p" && exec head -c "$2" -- "$p"'
)


class Firecracker:
    def __init__(self, state: Path, shim: Path, identity: str, silence_sec: int, internet: Internet | None = None):
        if not _IDENTITY.fullmatch(identity):
            raise Refusal("compute requires a pinned clean shim source identity")
        self.state = state
        self.shim = shim
        self.identity = identity
        # How long a guest may take to come up or to answer. What a command in
        # it may take is the profile's to say.
        self.silence_sec = silence_sec
        # Jobs whose guest has not said hello yet, or did not when last asked.
        self.unheard: set[str] = set()
        self.internet = internet
        self.store = open_store()
        check_host()
        self.launcher = [sys.executable, "-I", str(Path(sys.argv[0]).resolve())]
        self.workspace = md5(os.fsencode(state), usedforsecurity=False).hexdigest()
        self.empty_identity = private(state / "empty-identity")
        self.shim_config = state / "shim.conf"
        # The service directory is private and locked before construction.
        self.shim_config.write_text("remote_root=/masc-work\n", encoding="utf-8")

    def boot(self, job: str, profile: Profile, caller: Cancellation) -> dict:
        # Nobody waits on a connection for a job, so nothing else ends the boot.
        guest = self.start_guest("compute-" + job, profile, caller, within=self.silence_sec)
        self.unheard.add(job)
        return guest

    def _ensure(self, plan: dict, caller: Cancellation, within: float | None) -> str:
        # The launcher manages signal masks while spawning Firecracker.
        # A fresh process has its own main thread and signal disposition.
        deadline = None if within is None else time.monotonic() + within
        request: str | None = json.dumps(plan)
        with subprocess.Popen([*self.launcher, "ensure"], text=True,
                              stdin=subprocess.PIPE, stdout=subprocess.PIPE) as boot:
            while True:
                try:
                    answer, _ = boot.communicate(request, timeout=_CALLER_POLL_SECONDS)
                    break
                except subprocess.TimeoutExpired:
                    request = None  # communicate goes on with the first one
                    try:
                        caller.check()
                        if deadline is not None and time.monotonic() >= deadline:
                            raise Refusal(f"Firecracker did not come up within {within} seconds")
                    except (Cancelled, Refusal):
                        boot.terminate()
                        raise
        if boot.returncode != 0:
            raise Refusal(f"Firecracker launcher exited with status {boot.returncode}")
        return answer

    def start_guest(self, name: str, profile: Profile, caller: Cancellation, *,
                    within: float | None = None) -> dict:
        labels = {
            "component": "keeper-sandbox", "kind": "keeper-vm", "microvm_backend": "firecracker",
            "base_path_hash": self.workspace, "keeper": name,
            "network": "none" if self.internet is None else "policy",
            "owner_pid": str(os.getpid()), "started_at": str(time.time()),
        }
        plan = {
            "name": name, "image": profile.image,
            "labels": {"masc.mcp." + key: val for key, val in labels.items()},
            "uid": os.getuid(), "gid": os.getgid(), "vcpu_count": profile.cpus,
            "memory_mib": profile.memory_mib, "work_size": profile.work_size,
            "shim_path": str(self.shim), "config_path": str(self.shim_config),
            "identity_dir": str(self.empty_identity), "identity_revision": "compute",
            "work_root": "/masc-work/" + name, "dns": None,
        }
        if self.internet is not None:
            plan["policy"] = self.internet.route(name)
        rows = json.loads(self._ensure(plan, caller, within))
        if not isinstance(rows, list) or len(rows) != 1 or not isinstance(rows[0], dict):
            raise Refusal("Firecracker launcher did not identify one compute guest")
        guest = rows[0]
        generation = guest.get("generation")
        vsock = guest.get("vsock")
        if (guest.get("id") != name or not isinstance(generation, str)
                or not isinstance(vsock, str) or not Path(vsock).is_absolute()):
            raise Refusal("Firecracker launcher answered with a different compute guest")
        return {"id": name, "generation": generation, "vsock": vsock}

    def execute(self, job: str, guest: dict, profile: Profile, request: dict,
                cancellation: Cancellation) -> tuple[dict, dict[str, bytes]]:
        def call(argv: list[str], stdin: bytes = b"") -> Run:
            try:
                return run_on_guest(
                    guest["vsock"], self.identity, "/masc-work/compute-" + job, argv,
                    cancellation=cancellation, timeout=profile.timeout_sec, silence=self.silence_sec,
                    stdin=stdin, within=self.silence_sec, heard=lambda: self.unheard.discard(job),
                )
            except GuestHandshakeTimeout:
                self.unheard.add(job)
                raise

        for file in request["inputs"]:
            path = guest_path(file["path"])
            outcome = call(["/bin/sh", "-c", _IMPORT, "stage", path], base64.b64decode(file["data"], validate=True))
            if not outcome.ok:
                raise Refusal("could not stage " + path)

        run = call(request["argv"])
        saved = {"stdout": run.stdout, "stderr": run.stderr}
        failures = []
        cancelled = False
        for path in request["outputs"]:
            path = guest_path(path)
            if job in self.unheard:
                # Do not wait as long again for every other file.
                failures.append(path)
                continue
            try:
                output = call(["/bin/sh", "-c", _EXPORT, "collect", path, str(MAX_FILE_BYTES + 1)])
            except (Cancelled, GuestTransportError):
                cancelled = cancellation.event.is_set()
                failures.append(path)
                continue
            if not output.ok or output.stdout_truncated:
                failures.append(path)
            else:
                saved["files/" + path] = output.stdout
        return {
            "command": run.trailer, "stdout_truncated": run.stdout_truncated,
            "stderr_truncated": run.stderr_truncated, "output_failures": failures,
            "ok": run.ok and not failures, "collection_cancelled": cancelled,
        }, saved

    def release(self, job: str, guest: dict | None, *, preserve_work: bool):
        name = "compute-" + job
        # A guest that ran nothing has nothing to save, and neither has a disk
        # that goes away with it. One just found silent would only take as long
        # again. The disk itself stays with [preserve_work] either way.
        self.release_guest(name, guest,
                           save=preserve_work and guest is not None and job not in self.unheard)
        if not preserve_work:
            delete_volume(self.store, Volume(self.workspace, name))
        self.unheard.discard(job)

    def sync_guest(self, guest: dict, *, caller: Cancellation, within: float | None):
        # The agent saves at the end of a command. A program that the command
        # left running can have written since.
        # Use a program on the read-only root, never one from the work disk.
        result = run_on_guest(guest["vsock"], self.identity, "/masc-work",
                              ["/usr/bin/sync", "-f", "/masc-work"], cancellation=caller,
                              timeout=self.silence_sec, silence=self.silence_sec,
                              starting=within is None, within=within)
        if result.trailer["timed_out"]:
            raise WorkspaceSyncFailed("guest syncfs timed out on /masc-work")
        if not result.ok:
            raise WorkspaceSyncFailed("guest syncfs exited unsuccessfully on /masc-work")

    def release_guest(self, name: str, guest: dict | None, *, save: bool):
        rows = inspect_guests(self.store, self.workspace, name, keeper=name)
        if rows:
            current = rows[0]
            generation = current["generation"]
            if not isinstance(generation, str):
                raise Refusal("Firecracker inventory has no compute guest generation")
            if guest is not None and guest["generation"] != generation:
                raise Refusal("compute guest generation changed")
            stop(self.store, self.workspace, name, generation,
                 keeper=name, owner_pid=os.getpid(), delete=True,
                 save_within=self.silence_sec if save else 0)
            if inspect_guests(self.store, self.workspace, name, keeper=name):
                raise Refusal("compute guest is still present after release")
