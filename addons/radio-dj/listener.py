"""Loopback listening page. An episode capability authorizes one visible player."""

import asyncio
from dataclasses import dataclass
from enum import StrEnum
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer
import json
from pathlib import Path
import re
import secrets
import sqlite3
from threading import Thread
from typing import Callable

from audience import MailUnavailable
from media import Provider, ProviderTrack
from inputs import Refusal
from protocol import InvalidInput, validate_json

PAGE = Path(__file__).resolve().parent / "player"
# A browser that misses this lease stops its own player. Its silence is not
# evidence that a segment finished or accepted a stop.
LEASE_SECONDS = 8
STATIC = {
    "/": ("text/html; charset=utf-8", "index.html"),
    "/player.js": ("application/javascript; charset=utf-8", "player.js"),
    "/playbar.js": ("application/javascript; charset=utf-8", "playbar.js"),
    "/player.css": ("text/css; charset=utf-8", "player.css"),
}
CSP = ("default-src 'none'; base-uri 'none'; frame-ancestors 'none'; "
       "script-src 'self' https://www.youtube.com https://s.ytimg.com https://js-cdn.music.apple.com; "
       "style-src 'self'; frame-src https://www.youtube.com https://*.apple.com; "
       "connect-src 'self' https://*.apple.com https://*.mzstatic.com; "
       "media-src blob: https://*.apple.com https://*.mzstatic.com; "
       "img-src 'self' data: https://*.apple.com https://*.mzstatic.com; worker-src blob:")


class Result(StrEnum):
    ENDED = "ended"
    SKIPPED = "skipped"
    STOPPED = "stopped"
    FAILED = "browser_playback_failed"
    DISCONNECTED = "listener_disconnected"


@dataclass
class BrowserSegment:
    index: int
    title: str
    track: ProviderTrack
    finished: asyncio.Future[Result]
    on_playing_changed: Callable[[bool], None]
    started: bool = False
    cancel: bool = False


class Listener:
    def __init__(self, port: int, token_file: Path | None):
        self.port = port
        self.token_file = token_file
        self.server: ThreadingHTTPServer | None = None
        self.loop: asyncio.AbstractEventLoop | None = None
        self.lease: asyncio.TimerHandle | None = None
        self.session = ""
        self.client: str | None = None
        self.title = ""
        self.phase = ""
        self.segment: BrowserSegment | None = None
        self.playbar = None

    @property
    def origin(self):
        return f"http://127.0.0.1:{self.server.server_port}"

    @property
    def failed(self):
        if self.segment is None:
            return False
        result = self.segment.finished
        return result.done() and (result.cancelled() or result.exception() is not None
                                  or result.result() in (Result.FAILED, Result.DISCONNECTED))

    def retire(self):
        self.session = ""
        self.client = None
        self.playbar = None
        self.clear_lease()

    def open(self, title: str, playbar):
        self.loop = asyncio.get_running_loop()
        if self.server is None:
            self.server = ThreadingHTTPServer(("127.0.0.1", self.port), self.handler())
            Thread(target=self.server.serve_forever, daemon=True).start()
        self.session = secrets.token_urlsafe(32)
        self.title = title
        self.playbar = playbar
        self.phase = "preparing"
        self.client = None
        self.clear_lease()
        return f"{self.origin}/#{self.session}"

    async def play(self, index: int, title: str, track: ProviderTrack, on_playing_changed: Callable[[bool], None]):
        current = BrowserSegment(index, title, track, self.loop.create_future(), on_playing_changed)
        self.segment = current
        try:
            return await current.finished
        finally:
            self.segment = None

    def request_stop(self):
        current = self.segment
        if current is not None and not current.finished.done() and not current.cancel:
            current.cancel = True
            if self.client is None:
                current.finished.set_result(Result.STOPPED)
            else:
                # A heartbeat cannot stand in for the player's stop ACK.
                self.renew()

    def end(self, phase):
        self.phase = phase

    def clear_lease(self):
        if self.lease is not None:
            self.lease.cancel()
            self.lease = None

    def renew(self):
        self.clear_lease()
        self.lease = self.loop.call_later(LEASE_SECONDS, self.disconnect)

    def disconnect(self):
        self.client = None
        if self.segment is not None and not self.segment.finished.done():
            self.segment.finished.set_result(Result.DISCONNECTED)

    async def close(self):
        self.clear_lease()
        if self.server is not None:
            await asyncio.to_thread(self.server.shutdown)
            self.server.server_close()

    async def request(self, method, path, token, client, payload):
        if not self.session or not token.isascii() or not secrets.compare_digest(token, self.session):
            return 403, {"error": "episode_link_required"}
        if not client or len(client) > 64:
            return 400, {"error": "listener_id_required"}
        if method == "POST" and path == "/join":
            if self.client is not None and self.client != client:
                return 409, {"error": "episode_already_has_a_listener"}
            self.client = client
        if self.client != client:
            return 403, {"error": "listener_not_connected"}
        if self.segment is None or not self.segment.cancel:
            self.renew()
        try:
            if method == "POST":
                validate_json(payload)
                if path == "/message":
                    return 200, self.playbar.message(payload)
                if path == "/control":
                    return 200, self.playbar.control(payload)
            if path == "/state":
                view = self.playbar.read({} if method == "GET" else payload)
        except Refusal as error:
            return 409, {"error": error.code}
        except InvalidInput:
            return 400, {"error": "invalid_listener_input"}
        except MailUnavailable:
            return 503, {"error": "mail_unavailable"}
        except sqlite3.Error:
            return 503, {"error": "receipt_unavailable"}
        if path == "/state":
            current = self.segment
            value = {"title": self.title, "phase": self.phase, "segment": None, "playbar": view}
            if current is not None and not current.finished.done():
                value["segment"] = {
                    "index": current.index, "title": current.title, "provider": current.track.provider,
                    "lease_ms": int(LEASE_SECONDS * 1000),
                    "id": current.track.id, "url": current.track.url, "stopping": current.cancel,
                }
            return 200, value
        if method == "POST" and path == "/join":
            return 200, {"connected": True}
        current = self.segment
        if current is None or current.finished.done():
            return 409, {"error": "segment_already_settled"}
        if method == "GET" and path == "/apple-token" and current.track.provider is Provider.APPLE_MUSIC:
            try:
                with self.token_file.open(encoding="utf-8") as source:
                    token = source.read(16385).strip()
            except (AttributeError, OSError, UnicodeError):
                return 503, {"error": "apple_music_token_unavailable"}
            if len(token) > 16384 or not re.fullmatch(r"[A-Za-z0-9_-]+\.[A-Za-z0-9_-]+\.[A-Za-z0-9_-]+", token):
                return 503, {"error": "apple_music_token_unavailable"}
            return 200, {"developer_token": token}
        if method != "POST" or path != "/event" or not isinstance(payload, dict):
            return 404, {"error": "unknown_listener_request"}
        if type(payload.get("index")) is not int or payload["index"] != current.index:
            return 409, {"error": "stale_segment"}
        match payload.get("event"):
            case "playing" | "paused":
                if current.cancel:
                    return 200, {"recorded": False}
                playing = payload["event"] == "playing"
                if playing or current.started:
                    try:
                        current.on_playing_changed(playing)
                    except sqlite3.Error as error:
                        current.finished.set_exception(error)
                        return 503, {"error": "playback_receipt_unavailable"}
                    current.started = True
            case "ended" if current.started:
                current.finished.set_result(Result.ENDED)
            case "stopped" | "skipped" | "ended" | "failed" if current.cancel:
                current.finished.set_result(Result.STOPPED)
            case "skipped":
                current.finished.set_result(Result.SKIPPED)
            case "failed":
                current.finished.set_result(Result.FAILED)
            case _:
                return 409, {"error": "invalid_playback_transition"}
        return 200, {"recorded": True}

    def handler(self):
        listener = self

        class Handler(BaseHTTPRequestHandler):
            def setup(self):
                super().setup()
                self.connection.settimeout(3)

            def log_message(self, *_args):
                pass

            def send(self, code, body, content_type="application/json; charset=utf-8"):
                self.send_response(code)
                self.send_header("Content-Type", content_type)
                self.send_header("Content-Length", str(len(body)))
                self.send_header("Cache-Control", "no-store")
                self.send_header("Content-Security-Policy", CSP)
                # YouTube requires Referer or equivalent client identification.
                self.send_header("Referrer-Policy", "strict-origin-when-cross-origin")
                self.send_header("X-Content-Type-Options", "nosniff")
                self.end_headers()
                self.wfile.write(body)

            def serve(self):
                if self.headers.get("Host") != f"127.0.0.1:{self.server.server_port}":
                    self.send(403, b'{"error":"loopback_host_required"}')
                    return
                if self.command == "GET" and self.path in STATIC:
                    content_type, name = STATIC[self.path]
                    self.send(200, (PAGE / name).read_bytes(), content_type)
                    return
                payload = None
                if self.command == "POST":
                    if (self.headers.get("Origin") != listener.origin
                            or self.headers.get_content_type() != "application/json"):
                        self.send(403, b'{"error":"listener_origin_required"}')
                        return
                    try:
                        size = int(self.headers.get("Content-Length", "0"))
                        # A valid mail body and ID can each expand sixfold
                        # when encoded with JSON unicode escapes.
                        limit = 2048 + 6 * (1500 + 128) if self.path == "/message" else 2048
                        if not 1 <= size <= limit:
                            raise ValueError("Invalid event size")
                        payload = json.loads(self.rfile.read(size))
                    except (ValueError, RecursionError, OSError):
                        self.send(400, b'{"error":"invalid_listener_input"}')
                        return
                future = asyncio.run_coroutine_threadsafe(listener.request(
                    self.command, self.path, self.headers.get("X-Radio-Session", ""),
                    self.headers.get("X-Radio-Client", ""), payload), listener.loop)
                try:
                    code, result = future.result(timeout=3)
                except TimeoutError:
                    future.cancel()
                    self.send(503, b'{"error":"worker_unavailable"}')
                    return
                self.send(code, json.dumps(result).encode())

            do_GET = serve
            do_POST = serve

        return Handler
