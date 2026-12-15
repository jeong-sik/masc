"""Private transport for persistent local voice engines. Only mono PCM16 crosses back."""

from __future__ import annotations

from collections.abc import Callable
from contextlib import contextmanager
import fcntl
import io
import json
import logging
import math
import os
from pathlib import Path
import socket
import stat
import struct
import time
import wave

from models import MAX_LOCAL_VOICE_TIMEOUT, LocalVoiceEngine, VoiceRoute, canonical, identity, plain, spoken

LOG = logging.getLogger("radio.local_voice")
Render = Callable[[str, str, str], tuple[int, bytes]]

MAX_REQUEST_BYTES = 16 * 1024
MAX_AUDIO_SECONDS = 120
HEADER = struct.Struct("!II")  # sample rate, byte count (little-endian signed PCM)


def socket_path(data_dir: Path, model: str, *, create: bool = False) -> Path:
    # sockaddr_un is shorter than many installation paths on macOS. Both
    # processes must agree even when a venv or sandbox changes TMPDIR.
    run = Path("/tmp") / f"masc-radio-{os.geteuid()}"
    if create:
        run.mkdir(mode=0o700, exist_ok=True)
    info = run.lstat()
    if not stat.S_ISDIR(info.st_mode) or info.st_uid != os.geteuid() or info.st_mode & 0o077:
        raise ValueError("Local voice socket directory must be private")
    name = identity("radio-tts-v1", str(data_dir.resolve(strict=True)), model)[:32]
    return run / f"{name}.sock"


def bound_socket(data_dir: Path, model: str) -> Path:
    path = socket_path(data_dir, model)
    info = path.lstat()
    if not stat.S_ISSOCK(info.st_mode) or info.st_uid != os.geteuid() or info.st_mode & 0o077:
        raise ValueError("Expected a private local voice socket")
    return path


def receive(conn: socket.socket, size: int, deadline: float) -> bytes:
    data = bytearray(size)
    view = memoryview(data)
    while view:
        wait = deadline - time.monotonic()
        if wait <= 0:
            raise TimeoutError("Local speech timed out")
        conn.settimeout(wait)
        count = conn.recv_into(view)
        if not count:
            raise ValueError("Incomplete local voice response")
        view = view[count:]
    return bytes(data)


def check_pcm(rate: int, size: int):
    if not 8000 <= rate <= 48000 or size % 2 or not 0 < size <= rate * 2 * MAX_AUDIO_SECONDS:
        raise ValueError("Invalid local audio format or length")


def synthesize_local(data_dir: Path, route: VoiceRoute, words: str, language: str) -> bytes:
    if not (route.timeout_seconds and route.version and route.voice):
        raise ValueError("Incomplete local voice registration")
    deadline = time.monotonic() + route.timeout_seconds
    request = canonical({"model": route.model, "version": route.version, "voice": route.voice,
                         "language": language, "text": words, "deadline": deadline})
    if len(request) > MAX_REQUEST_BYTES:
        raise ValueError("Local voice request too long")
    with socket.socket(socket.AF_UNIX, socket.SOCK_STREAM) as conn:
        conn.settimeout(route.timeout_seconds)
        conn.connect(str(bound_socket(data_dir, route.model)))
        conn.sendall(struct.pack("!I", len(request)) + request)
        rate, size = HEADER.unpack(receive(conn, HEADER.size, deadline))
        check_pcm(rate, size)
        pcm = receive(conn, size, deadline)
    out = io.BytesIO()
    with wave.open(out, "wb") as wav:
        wav.setparams((1, 2, rate, 0, "NONE", "not compressed"))
        wav.writeframes(pcm)
    return out.getvalue()


@contextmanager
def reserve_model(data_dir: Path, model: str):
    """Claim the model before loading it and leave no discoverable stale socket."""
    path = socket_path(data_dir, model, create=True)
    with os.fdopen(os.open(path.with_suffix(".lock"), os.O_CREAT | os.O_RDWR | os.O_NOFOLLOW, 0o600), "wb") as lock:
        fcntl.flock(lock, fcntl.LOCK_EX | fcntl.LOCK_NB)
        if path.exists() or path.is_symlink():
            bound_socket(data_dir, model).unlink()
        lock.truncate(0)
        yield path, lock


def engine_stamp(engine: LocalVoiceEngine) -> bytes:
    return identity(engine.version, sorted(engine.voices)).encode("ascii")


@contextmanager
def listener(slot, engine: LocalVoiceEngine):
    path, lock = slot
    with socket.socket(socket.AF_UNIX, socket.SOCK_STREAM) as server:
        server.bind(str(path))
        try:
            path.chmod(0o600)
            server.listen()
            lock.write(engine_stamp(engine))
            lock.flush()
            yield server
        finally:
            path.unlink(missing_ok=True)


def engine_running(data_dir: Path, model: str, engine: LocalVoiceEngine) -> bool:
    """Check a live lock and registration without queueing a synth or touching the model."""
    try:
        lock_file = bound_socket(data_dir, model).with_suffix(".lock")
        with os.fdopen(os.open(lock_file, os.O_RDONLY | os.O_NOFOLLOW | os.O_NONBLOCK), "rb") as lock:
            try:
                fcntl.flock(lock, fcntl.LOCK_SH | fcntl.LOCK_NB)
            except BlockingIOError:
                return lock.read(65) == engine_stamp(engine)
    except (ValueError, OSError):
        pass
    return False


def serve_request(conn: socket.socket, model: str, engine: LocalVoiceEngine, render: Render):
    """One bounded request per connection. Never start queued work after its deadline."""
    until = time.monotonic() + 3
    (size,) = struct.unpack("!I", receive(conn, 4, until))
    if not 0 < size <= MAX_REQUEST_BYTES:
        raise ValueError("Invalid voice request size")
    request = json.loads(receive(conn, size, until))
    route = VoiceRoute.parse({"model": request["model"], "voice": request["voice"]}, {model: engine})
    if route.version != request["version"] or route.model != model:
        raise ValueError("Reload the local voice engine after changing the model version")
    deadline = float(request["deadline"])
    now = time.monotonic()
    # The station can change its per-request timeout while this engine stays warm.
    if not math.isfinite(deadline) or not now < deadline <= now + MAX_LOCAL_VOICE_TIMEOUT:
        raise ValueError("Expired local voice request")
    words = spoken(request["text"], MAX_REQUEST_BYTES)
    rate, pcm = render(route.voice, words, plain(request["language"], 32))
    check_pcm(rate, len(pcm))
    if time.monotonic() >= deadline:
        return
    conn.settimeout(3)
    conn.sendall(HEADER.pack(rate, len(pcm)) + pcm)


def serve(server: socket.socket, model: str, engine: LocalVoiceEngine, render: Render):
    """Keep the model on one thread. Inference frameworks need not be reentrant."""
    while True:
        conn, _ = server.accept()
        with conn:
            try:
                serve_request(conn, model, engine, render)
            except Exception as exc:
                LOG.warning("Local voice request failed (%s)", type(exc).__name__)
