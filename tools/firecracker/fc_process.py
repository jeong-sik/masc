# pyright: strict
"""Bind one Firecracker API generation to one Linux process before signaling it."""
from __future__ import annotations

from collections.abc import Callable, Iterator
from contextlib import contextmanager, suppress
from dataclasses import dataclass
from enum import Enum
import fcntl
import http.client
import os
from pathlib import Path
import platform
import select
import shutil
import signal
import socket
import stat
import struct
import sys
from time import monotonic
from typing import BinaryIO, NoReturn

from boot_plan import Refusal, text
from fc_store import decode
from provision import check_dependencies


_API_POLL_SECONDS = 0.05
_MAX_INFO_BYTES = 64 * 1024
_CREDENTIAL = struct.Struct("iII")  # Linux struct ucred
_LINUX_SOCKET_BYTES = 108
_DISK_FD = 3  # first descriptor after sanitized stdin/stdout/stderr


def check_socket_path(path: Path) -> None:
    # Reserve the Firecracker "_<u32 port>" suffix and the terminating NUL.
    if len(os.fsencode(path)) + len("_4294967295") >= _LINUX_SOCKET_BYTES:
        raise Refusal("login home path is too long for a Firecracker vsock socket")


@dataclass(frozen=True, slots=True)
class Process:
    pid: int
    ticks: int
    boot: str


def stat_fields(pid: int) -> list[bytes]:
    # /proc/pid/stat field 2 (comm) may contain spaces and ')' characters.
    return (Path("/proc") / str(pid) / "stat").read_bytes().rpartition(b") ")[2].split()


def identity(pid: int) -> Process:
    fields = stat_fields(pid)
    start_time_index = 22 - 3  # starttime from field 3 onward, in clock ticks
    if len(fields) <= start_time_index:
        raise Refusal("cannot read Linux process start time")
    boot = Path("/proc/sys/kernel/random/boot_id").read_text().strip()
    return Process(pid, int(fields[start_time_index]), boot)


def exited(fd: int, timeout: float | None = 0) -> bool:
    """None waits for the end."""
    poller = select.poll()
    poller.register(fd, select.POLLIN)
    events = poller.poll(None if timeout is None else max(0, round(timeout * 1000)))
    if any(event & select.POLLNVAL for _, event in events):
        raise Refusal("invalid process descriptor")
    return bool(events)


@contextmanager
def pinned(expected: Process | None) -> Iterator[int | None]:
    if expected is None:
        yield None
        return
    if sys.platform != "linux" or not hasattr(os, "pidfd_open"):
        raise Refusal("Firecracker process control requires Linux pidfds")
    try:
        fd = os.pidfd_open(expected.pid)
    except ProcessLookupError:
        yield None
        return
    try:
        try:
            same = identity(expected.pid) == expected
        except FileNotFoundError:
            same = False
        yield fd if same and not exited(fd) else None
    finally:
        os.close(fd)


def check_pidfds() -> None:
    if sys.platform != "linux" or not hasattr(os, "pidfd_open") or not hasattr(signal, "pidfd_send_signal"):
        raise Refusal("Linux with pidfd_open and pidfd_send_signal is required")
    with pinned(identity(os.getpid())) as fd:
        if fd is None:
            raise Refusal("cannot identify the local process")
        signal.pidfd_send_signal(fd, 0)


# Linux uapi/linux/kvm.h _IO(KVMIO, 0x00), on x86_64 and aarch64.
_KVM_GET_API_VERSION = 0xAE00
_KVM_API_VERSION = 12


def check_host() -> tuple[str, ...]:
    if sys.platform != "linux" or platform.machine() not in ("x86_64", "aarch64"):
        raise Refusal("Firecracker requires Linux x86_64 or aarch64 with KVM")
    if os.geteuid() == 0 or os.getegid() == 0:
        raise Refusal("run MASC as an unprivileged user with read/write access to /dev/kvm")
    check_pidfds()
    check_dependencies()
    binary = shutil.which("firecracker")
    if binary is None or not Path(binary).is_absolute():
        raise Refusal("put firecracker on an absolute PATH entry")
    info = Path(binary).stat()
    if (not stat.S_ISREG(info.st_mode) or info.st_uid not in (0, os.geteuid())
            or info.st_mode & (0o022 | stat.S_ISUID | stat.S_ISGID)):
        raise Refusal("untrusted Firecracker executable ownership or permissions")
    try:
        with Path("/dev/kvm").open("r+b", buffering=0) as kvm:
            if (not stat.S_ISCHR(os.fstat(kvm.fileno()).st_mode)
                    or fcntl.ioctl(kvm, _KVM_GET_API_VERSION) != _KVM_API_VERSION):
                raise Refusal("the host does not expose the stable KVM API")
    except OSError as error:
        raise Refusal(
            f"cannot use /dev/kvm ({error.strerror}, errno {error.errno}), "
            "check the device and read/write access for this account"
        ) from error
    return (binary,)


class State(Enum):
    RUNNING = "Running"
    BOOTING = "Not started"
    PAUSED = "Paused"


def api_state(api: Path, generation: str, expected_pid: int) -> State:
    """A matching pidfd alone cannot attest to a VM or a particular generation.

    Firecracker answers or ends, and its end closes this connection."""
    with socket.socket(socket.AF_UNIX, socket.SOCK_STREAM) as peer:
        peer.connect(str(api))
        cred = peer.getsockopt(socket.SOL_SOCKET, socket.SO_PEERCRED, _CREDENTIAL.size)
        pid, uid, _ = _CREDENTIAL.unpack(cred)
        if pid != expected_pid or uid != os.geteuid():
            raise Refusal("Firecracker API peer is not the recorded process")
        peer.sendall(b"GET / HTTP/1.1\r\nHost: localhost\r\nConnection: close\r\n\r\n")
        with http.client.HTTPResponse(peer) as response:
            response.begin()
            if (response.status != http.client.OK or response.length is None
                    or not 0 < response.length <= _MAX_INFO_BYTES):
                raise Refusal("invalid Firecracker instance response")
            body = decode(response.read().decode())
    if text(body, "id") != generation:
        raise Refusal("Firecracker instance ID mismatch")
    return State(text(body, "state"))


def verify_absent(api: Path) -> None:
    # A live listener contradicts a dead pid. Never reuse that work disk.
    with socket.socket(socket.AF_UNIX, socket.SOCK_STREAM) as peer:
        try:
            peer.connect(str(api))
        except (FileNotFoundError, ConnectionRefusedError):
            return
        raise Refusal("an unexpected process is still serving the guest API")


# Exec_ssh_protocol.Relay, whose agent listens in every guest.
_AGENT_PORT = 1023
_CHUNK = struct.Struct(">BI")
_HELLO, _EXIT, _UNSAVED = 1, 4, 5
_MAX_CHUNK_BYTES = 65536


def _agent_chunk(answers: BinaryIO) -> tuple[int, bytes]:
    header = answers.read(_CHUNK.size)
    if len(header) == _CHUNK.size:
        kind, size = _CHUNK.unpack(header)
        if size <= _MAX_CHUNK_BYTES:
            payload = answers.read(size)
            if len(payload) == size:
                return kind, payload
    raise Refusal("the guest agent did not answer")


def save_work_disk(vsock: Path, within: float | None) -> None:
    """Have the guest's agent put everything that was written to the work disk on it.

    [within] is how long that may take in all. None leaves it to whoever runs
    this process."""
    until = None if within is None else monotonic() + within
    with socket.socket(socket.AF_UNIX, socket.SOCK_STREAM) as peer:
        def wait_no_longer() -> None:
            if until is not None:
                left = until - monotonic()
                if left <= 0:
                    # A timeout of 0 would not wait at all, and read nothing.
                    raise TimeoutError("the guest agent did not answer in time")
                peer.settimeout(left)

        wait_no_longer()
        peer.connect(str(vsock))
        peer.sendall(b"CONNECT %d\n" % _AGENT_PORT)
        with peer.makefile("rb") as answers:
            if not answers.readline(32).startswith(b"OK "):
                raise Refusal("the guest agent did not answer")
            wait_no_longer()
            if _agent_chunk(answers)[0] != _HELLO:
                raise Refusal("the guest agent did not answer")
            peer.sendall(b"S")
            wait_no_longer()
            kind, payload = _agent_chunk(answers)
    if kind == _UNSAVED:
        raise Refusal(payload.decode(errors="replace"))
    if (kind, payload) != (_EXIT, bytes(5)):
        raise Refusal("the guest agent did not confirm the save")


def terminate(fd: int, *, force: bool) -> None:
    """Return once the process is gone. A busy host takes a while to take its memory back."""
    with suppress(ProcessLookupError):
        signal.pidfd_send_signal(fd, signal.SIGKILL if force else signal.SIGTERM)
    exited(fd, None)


@contextmanager
def disk_lock(disk: Path) -> Iterator[int | None]:
    """The lock follows this open file description through fork and exec."""
    fd = os.open(disk, os.O_RDWR | os.O_NOFOLLOW | os.O_NONBLOCK)
    try:
        try:
            fcntl.flock(fd, fcntl.LOCK_EX | fcntl.LOCK_NB)
            held = True
        except BlockingIOError:
            held = False
        yield fd if held else None
    finally:
        os.close(fd)


def verify_disk_in_use(disk: Path) -> None:
    with disk_lock(disk) as fd:
        if fd is not None:
            raise Refusal("running Firecracker does not hold the requested disk")


def _child(read: int, write: int, leases: tuple[int, ...], argv: tuple[str, ...], run: Path) -> NoReturn:
    try:
        os.close(write)
        os.setsid()
        os.chdir(run)
        # The parent owns the slot lock. EOF before publication means the
        # parent died and this generation must never open the work volume.
        if os.read(read, 1) == b"\x01":
            # Save the locks above every destination before remapping:
            # the TAP can already occupy the disk's destination or vice versa.
            first_unused = _DISK_FD + len(leases)
            kept = tuple(fcntl.fcntl(fd, fcntl.F_DUPFD_CLOEXEC, first_unused) for fd in leases)
            null = os.open(os.devnull, os.O_RDWR)
            for target in (0, 1, 2):
                os.dup2(null, target)
            for target, source in enumerate(kept, _DISK_FD):
                os.dup2(source, target, inheritable=True)
            os.closerange(first_unused, os.sysconf("SC_OPEN_MAX"))
            os.execve(argv[0], argv, {"PATH": os.defpath})
    finally:
        os._exit(os.EX_OSERR)


def _await_api(fd: int, pid: int, run: Path, generation: str) -> None:
    # Firecracker gets there or ends. A host without a free CPU delays both,
    # so how long to wait is for whoever runs the launcher.
    while True:
        try:
            state = api_state(run / "api", generation, pid)
        except (FileNotFoundError, ConnectionRefusedError):
            state = State.BOOTING
        if state == State.RUNNING:
            return
        if state == State.PAUSED:
            raise Refusal("Firecracker paused during startup")
        if exited(fd, _API_POLL_SECONDS):
            result = os.waitid(os.P_PIDFD, fd, os.WEXITED | os.WNOWAIT)
            detail = result.si_status if result is not None else "unknown"
            raise Refusal(
                f"Firecracker exited before the API was running (status {detail}). "
                "Check the kernel, rootfs, TAP and KVM permissions."
            )


def launch(command: tuple[str, ...], run: Path, generation: str, disk: Path,
           publish: Callable[[Process], None], *, tap_fd: int | None) -> None:
    """Fork in the single-threaded Linux CLI, never in the multi-domain MASC server."""
    # The calling service may ignore SIGCHLD. Preserve this child's exit
    # status until the launcher has read it and released the pidfd.
    signal.signal(signal.SIGCHLD, signal.SIG_DFL)
    argv = (*command, "--id", generation, "--api-sock", str(run / "api"),
            "--config-file", str(run / "machine.json"))
    with disk_lock(disk) as disk_fd:
        if disk_fd is None:
            raise Refusal("work disk is already in use")
        read, write = os.pipe()
        try:
            pid = os.fork()
        except OSError:
            os.close(read)
            os.close(write)
            raise
        if not pid:
            leases = (disk_fd,) if tap_fd is None else (disk_fd, tap_fd)
            _child(read, write, leases, argv, run)
        os.close(read)
    running = False
    try:
        with os.fdopen(write, "wb", buffering=0) as gate:
            process = identity(pid)
            with pinned(process) as fd:
                if fd is None:
                    raise Refusal("Firecracker launcher exited")
                publish(process)
                try:
                    gate.write(b"\x01")
                    _await_api(fd, pid, run, generation)
                    verify_disk_in_use(disk)
                    running = True
                finally:
                    # This is still our unreaped direct child. We can abort
                    # this launch even when a config error leaves no API.
                    if not running and not exited(fd):
                        terminate(fd, force=True)
    finally:
        if not running:
            os.waitpid(pid, os.WNOHANG)
