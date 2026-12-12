"""Private loopback monitor. A slow listener never controls the station clock."""

from collections import deque
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer
import json
from pathlib import Path
import secrets
import select
import sys
from threading import Condition, Thread
import tomllib

from reel import FRAME_BYTES, RATE

# One UTF-8 JSON line, followed by exactly one second of interleaved s16le.
# Bound metadata by the station package's existing reply envelope.
FRAME_MIME = "application/vnd.masc.radio-frames.v1"
METADATA_BYTES = tomllib.loads(Path(__file__).with_name("lane.toml").read_text())["resources"]["max_reply_bytes"]


class Dial:
    def __init__(self, port):
        self.buffer = deque(maxlen=2)  # Current second and the previous packet for read jitter.
        self.frames = deque(maxlen=self.buffer.maxlen)
        self.condition = Condition()
        self.now = {}
        self.resume_at = None
        self.closed = False
        self.token = secrets.token_urlsafe(32)
        self.http = ThreadingHTTPServer(("127.0.0.1", port), self.handler())
        self.host = f"127.0.0.1:{self.http.server_port}"
        self.url = f"http://{self.host}/#{self.token}"
        self.thread = Thread(target=self.http.serve_forever, daemon=True)

    def pause_until(self, second):
        with self.condition:
            self.resume_at = second
            # Preserve the last description, but do not send an old packet
            # on a new subscription, even between publish and describe.
            self.buffer.clear()
            self.frames.clear()
        print(f"System clock moved backwards. Check the time. Audio resumes with Unix second {second}.",
              file=sys.stderr, flush=True)

    def publish(self, packet):
        with self.condition:
            if ((self.resume_at is not None and packet.second < self.resume_at)
                    or (self.buffer and packet.second <= self.buffer[-1][0].second)):
                return False
            self.resume_at = None
            self.buffer.append((packet, None))
            self.condition.notify_all()
            return True

    def describe(self, packet, state):
        # Raw listening never waits on the journal. Only expose a relay frame
        # once metadata for the exact packet sent on that path is available.
        with self.condition:
            if not self.buffer or self.buffer[-1][0] is not packet:
                return
            if self.frames and self.frames[-1][0].second >= packet.second:
                return
            if (state["second"] != packet.second or state["source"] != packet.source
                    or state["label"] != packet.label or state["rate"] != RATE
                    or len(packet.pcm) != RATE * FRAME_BYTES):
                raise ValueError("Mismatched station frame")
            self.now = dict(state)
            self.frames.append((packet, self.now))
            self.condition.notify_all()

    def close(self):
        with self.condition:
            self.closed = True
            self.condition.notify_all()
        if self.thread.is_alive():
            self.http.shutdown()
            self.thread.join()
        self.http.server_close()

    def handler(self):
        dial = self

        class Listener(BaseHTTPRequestHandler):
            def log_message(self, *_):
                pass

            def headers_for(self, mime, size=None):
                self.send_response(200)
                self.send_header("Content-Type", mime)
                self.send_header("Cache-Control", "no-store")
                self.send_header("Referrer-Policy", "no-referrer")
                self.send_header("X-Content-Type-Options", "nosniff")
                self.send_header("Content-Security-Policy", "default-src 'self'; base-uri 'none'; frame-ancestors 'none'")
                if size is not None:
                    self.send_header("Content-Length", str(size))
                self.end_headers()

            def do_GET(self):
                if self.headers.get("Host") != dial.host or self.headers.get("Origin") not in (None, "http://" + dial.host):
                    return self.send_error(403)
                static = {"/": ("index.html", "text/html; charset=utf-8"),
                          "/station.js": ("station.js", "text/javascript; charset=utf-8"),
                          "/station.css": ("station.css", "text/css; charset=utf-8")}
                if self.path in static:
                    name, mime = static[self.path]
                    data = (Path(__file__).parent / "player" / name).read_bytes()
                else:
                    auth = self.headers.get("Authorization", "")
                    if not auth.isascii() or not secrets.compare_digest(auth, "Bearer " + dial.token):
                        return self.send_error(403)
                    if self.path == "/stream":
                        return self.stream(dial.buffer, "application/octet-stream")
                    if self.path == "/frames":
                        return self.stream(dial.frames, FRAME_MIME)
                    if self.path != "/now":
                        return self.send_error(404)
                    mime = "application/json"
                    with dial.condition:
                        state = dial.now if dial.resume_at is None else {"resume_at": dial.resume_at}
                    data = json.dumps(state, ensure_ascii=False).encode()
                self.headers_for(mime, len(data))
                self.wfile.write(data)

            def stream(self, buffer, mime):
                self.headers_for(mime)
                last = None
                while True:
                    with dial.condition:
                        ready = dial.condition.wait_for(lambda: dial.closed or (
                            buffer and (last is None or buffer[-1][0].second > last)),
                            timeout=1)
                        if dial.closed:
                            return
                        if ready:
                            packet, state = next((p for p in buffer if last is not None and p[0].second > last),
                                                 buffer[-1])
                    try:
                        if not ready:
                            # During a clock pause there may be no write for
                            # hours. A relay that timed out has closed its GET.
                            if select.select([self.connection], [], [], 0)[0]:
                                return
                            continue
                        if state is not None:
                            header = json.dumps(state, ensure_ascii=False).encode("utf-8")
                            if len(header) > METADATA_BYTES:
                                return
                            self.wfile.write(header + b"\n")
                        self.wfile.write(packet.pcm)
                    except OSError:
                        return
                    last = packet.second

        return Listener
