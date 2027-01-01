"""Station-local observations of speech synthesis. Never store the script or a provider response."""

from __future__ import annotations

from contextlib import contextmanager
from contextvars import ContextVar
from dataclasses import dataclass
from enum import StrEnum
import hashlib
import http.client
import json
import threading
import time
import urllib.error


class Engine(StrEnum):
    RECORDED = "elevenlabs"
    FLASH = "flash"
    TURBO = "turbo"
    RUNTIME = "runtime"
    PRESET = "supertonic"
    SYSTEM = "system"
    LOCAL = "local"


class Reason(StrEnum):
    INVALID_KEY = "invalid_api_key"
    QUOTA = "quota_exceeded"
    NO_VOICE = "voice_not_found"
    HTTP = "http"
    WEBSOCKET = "websocket"
    TIMEOUT = "timeout"
    CONNECTION = "connection"
    AUDIO = "invalid_audio"
    PROCESSING = "local_processing"
    UNAVAILABLE = "unavailable"


class Credential(StrEnum):
    MISSING = "missing"
    UNTESTED = "untested"
    ACCEPTED = "accepted"
    REJECTED = "rejected"
    UNCONFIRMED = "unconfirmed"


def runtime_refusal(code: bytes) -> tuple[Reason, int | None, str]:
    """Read a voice-render status, never the diagnostic or the provider's response."""
    if code == b"provider_timeout":
        return Reason.TIMEOUT, None, "provider_timeout"
    if code in (b"invalid_audio", b"empty_audio"):
        return Reason.AUDIO, None, code.decode("ascii")
    if code in (b"server_not_running", b"server_unavailable", b"session_unavailable", b"request_failed",
                b"empty_message", b"no_tts_configured", b"invalid_configuration", b"clip_unavailable",
                b"provider_failed"):
        return Reason.UNAVAILABLE, None, code.decode("ascii")
    for prefix in (b"provider_http_", b"http_"):
        if code.startswith(prefix):
            digits = code[len(prefix):]
            if len(digits) == 3 and digits.isdigit() and digits[0] in b"1345":
                if prefix == b"provider_http_":
                    return Reason.HTTP, int(digits), code.decode("ascii")
                return Reason.UNAVAILABLE, None, code.decode("ascii")
    return Reason.UNAVAILABLE, None, "unknown"


def refusal(response: urllib.error.HTTPError) -> Reason:
    """Decode only documented detail.status values. A bare 401 has several causes."""
    if response.code not in (400, 401, 403, 404):
        return Reason.HTTP
    try:
        data = response.read(4097)
        if len(data) > 4096:
            return Reason.HTTP
        body = json.loads(data)
    except (OSError, http.client.HTTPException, ValueError, RecursionError):
        return Reason.HTTP
    detail = body.get("detail") if isinstance(body, dict) else None
    match detail.get("status") if isinstance(detail, dict) else None:
        case "invalid_api_key" if response.code == 401:
            return Reason.INVALID_KEY
        case "quota_exceeded" if response.code != 404:
            return Reason.QUOTA
        case "voice_not_found":
            return Reason.NO_VOICE
        case _:
            return Reason.HTTP


def _tag(key: str) -> bytes:
    return hashlib.sha256(key.encode()).digest()


@dataclass
class _Observation:
    success: float | None = None
    failure: dict | None = None


class VoiceHealth:
    """Shared by one station's on-air renderers. Auditions have their own state."""

    def __init__(self):
        self._lock = threading.Lock()
        self._fallback: ContextVar[Engine | None] = ContextVar("radio_fallback_from", default=None)
        self._key: bytes | None = None
        self._generation = 0
        self._credential = Credential.UNTESTED
        self._engines: dict[Engine, _Observation] = {}
        self._latest: dict | None = None

    def begin(self, key: str) -> int | None:
        """One generation per uninterrupted use, including a switch back to an earlier key."""
        fingerprint = _tag(key)
        with self._lock:
            if self._key != fingerprint:
                self._key = fingerprint
                self._generation += 1
                self._credential = Credential.UNTESTED
            if self._credential == Credential.REJECTED:
                return None
            return self._generation

    def accepted(self, tag: int):
        with self._lock:
            if tag == self._generation and self._credential != Credential.REJECTED:
                self._credential = Credential.ACCEPTED

    def failed(self, engine: Engine, reason: Reason, *, tag: int | None = None,
               status: int | None = None, close_code: int | None = None):
        with self._lock:
            # A request from before rotation cannot invalidate a newer observation.
            if tag is not None and tag != self._generation:
                return
            if tag is not None and self._credential != Credential.REJECTED:
                if reason == Reason.INVALID_KEY:
                    self._credential = Credential.REJECTED
                elif status == 401:
                    self._credential = Credential.UNCONFIRMED
            self._engines.setdefault(engine, _Observation()).failure = {
                "at": time.time(), "reason": reason, "http_status": status, "ws_close_code": close_code,
            }

    @contextmanager
    def route(self, fallback_from: Engine | None):
        # Each dialogue has its own route. asyncio.to_thread copies this
        # context for the attempt that actually renders a new recording.
        token = self._fallback.set(fallback_from)
        try:
            yield
        finally:
            self._fallback.reset(token)

    def rendered(self, primary: Engine, used: Engine):
        original = self._fallback.get()
        with self._lock:
            now = time.time()
            self._engines.setdefault(used, _Observation()).success = now
            self._latest = {"at": now, "requested": original or primary, "used": used,
                            "fallback": original is not None or primary != used}

    def snapshot(self, key: str | None) -> dict:
        # Observing a replaced or temporarily missing key must never clear a refusal.
        with self._lock:
            state = Credential.MISSING
            if key:
                state = self._credential if _tag(key) == self._key else Credential.UNTESTED
            return {
                "elevenlabs_key": state,
                "latest_render": self._latest,
                "engines": [{"engine": engine, "last_success_at": entry.success, "failure": entry.failure}
                            for engine, entry in sorted(self._engines.items())],
            }
