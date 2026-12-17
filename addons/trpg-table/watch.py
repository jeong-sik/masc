"""The table's screen, served by the worker on a loopback port.

The worker owns the table, so it serves the table's screen: the page that
draws it, the frames a replay plays back, and a stream that follows the table
as it is played, and the letters it counts as two columns wide. Every
request reads and nothing here writes. The console
does not carry the page: a person opens the address that the `trpg/screen`
row names, in a tab of their own.

The port is the package's own (`--screen-port` in lane.toml). The table plays
on without it. A worker that cannot take the port says why in that row and
tries again, so a worker that replaced another takes the port once the one
before lets it go."""
from __future__ import annotations

from dataclasses import dataclass
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer
import json
from pathlib import Path
import sys
import threading
from typing import Callable, cast
from urllib.parse import parse_qsl, urlsplit

from frames import UNOPENED, Frames, Page, Readable, Unreadable
from projection import row
from screen import layout, wide_letters

HOST = "127.0.0.1"
LANE = "trpg/screen"
SITE = Path(__file__).resolve().parent / "screen"
PAGES = {"/": ("index.html", "text/html; charset=utf-8"),
         "/screen.mjs": ("screen.mjs", "text/javascript; charset=utf-8"),
         "/play.mjs": ("play.mjs", "text/javascript; charset=utf-8"),
         "/screen.css": ("screen.css", "text/css; charset=utf-8"),
         "/themes.json": ("themes.json", "application/json; charset=utf-8")}
POLICY = ("default-src 'none'; script-src 'self'; style-src 'self'; connect-src 'self'; img-src 'self' data:; "
          "base-uri 'none'; form-action 'none'; frame-ancestors 'none'")
# The most frames one page of a replay holds.
PAGE_LIMIT = 100
# Seconds between the comments that keep a quiet stream open.
KEEPALIVE_SECONDS = 15.0
# Seconds a worker waits before it tries a port it could not take again.
RETRY_SECONDS = 5.0
# A number in a query is a count of lines, not a big integer.
LARGEST = 10 ** 9
DIGITS = len(str(LARGEST))


@dataclass(frozen=True, slots=True)
class Serving:
    url: str


@dataclass(frozen=True, slots=True)
class Unavailable:
    reason: str


Screen = Serving | Unavailable


class Watch:
    """The screen's server. It answers from threads of its own; the worker's
    thread only refreshes the frames it serves."""

    def __init__(self, frames: Frames, port: int, clock: Callable[[], float], retry_seconds: float = RETRY_SECONDS):
        self.frames = frames
        self.port = port
        self._clock = clock
        self._retry_seconds = retry_seconds
        self._lock = threading.Lock()
        self._screen: Screen = Unavailable(f"the screen has not taken port {port} yet")
        self._since = clock()
        self._stopped = threading.Event()
        self._server: _Server | None = None

    def start(self) -> None:
        """Takes the port now if it can, so the first observation names the
        address. If it cannot, a thread tries again until it can."""
        if not self._take():
            threading.Thread(target=self._retry, name="trpg-screen-retry", daemon=True).start()

    def stop(self) -> None:
        self._stopped.set()
        with self._lock:
            server = self._server
        if server is not None:
            server.shutdown()
            server.server_close()

    def screen(self) -> Screen:
        with self._lock:
            return self._screen

    def observed(self) -> dict[str, object]:
        """Where the screen is, as a row on its own lane. It is not a fact of
        the log, so it is not one of the table's rows."""
        with self._lock:
            screen, since = self._screen, self._since
        match screen:
            case Serving(url):
                fields: dict[str, object] = {"state": "serving", "text": url}
            case Unavailable(reason):
                fields = {"state": "unavailable", "text": reason}
        return row(LANE, "screen", "Screen", since, fields)

    def _take(self) -> bool:
        try:
            server = _Server((HOST, self.port), self)
        except OSError as error:
            self._set(Unavailable(f"the screen cannot take port {self.port} on {HOST}: {error.strerror or error}"))
            return False
        with self._lock:
            self._server = server
        self._set(Serving(f"http://{HOST}:{server.server_port}/"))
        threading.Thread(target=server.serve_forever, name="trpg-screen", daemon=True).start()
        return True

    def _retry(self) -> None:
        while not self._stopped.wait(self._retry_seconds):
            if self._take():
                return

    def _set(self, screen: Screen) -> None:
        with self._lock:
            if screen == self._screen:
                return
            self._screen, self._since = screen, self._clock()
        if isinstance(screen, Unavailable):
            print(f"trpg-table: {screen.reason}", file=sys.stderr, flush=True)


class _Server(ThreadingHTTPServer):
    daemon_threads = True

    def __init__(self, address: tuple[str, int], watch: Watch):
        super().__init__(address, _Handler)
        self.watch = watch


def _count(text: str) -> int | None:
    """[text] as a count of lines: ASCII digits, no more than LARGEST. The
    length is checked first, so a long run of digits is never made a number."""
    if not (0 < len(text) <= DIGITS and text.isascii() and text.isdigit()):
        return None
    value = int(text)
    return value if value <= LARGEST else None


def _numbers(query: str, names: frozenset[str]) -> dict[str, int] | None:
    """The query as exactly [names], each a count. Anything else is no query."""
    try:
        pairs = parse_qsl(query, keep_blank_values=True, strict_parsing=True) if query else []
    except ValueError:
        return None
    if sorted(name for name, _ in pairs) != sorted(names):
        return None
    counts: dict[str, int] = {}
    for name, value in pairs:
        count = _count(value)
        if count is None:
            return None
        counts[name] = count
    return counts


class _Handler(BaseHTTPRequestHandler):
    @property
    def watch(self) -> Watch:
        return cast(_Server, self.server).watch

    def watch_port(self) -> int:
        return cast(_Server, self.server).server_port

    def log_message(self, format: str, *args: object) -> None:
        """Requests are not news: the worker's stderr is the host's log."""

    def allowed(self) -> bool:
        """A request from this machine, for this port, from the page itself or
        typed in by a person. A page on another site gets nothing: not the
        frames, and not the page to frame it in."""
        port = self.watch_port()
        hosts = self.headers.get_all("Host", [])
        if len(hosts) != 1 or hosts[0] not in (f"{HOST}:{port}", f"localhost:{port}"):
            return False
        # A person who opens the page from a link elsewhere gets the page; it reads and writes nothing.
        if (urlsplit(self.path).path == "/" and self.headers.get("Sec-Fetch-Mode") == "navigate"
                and self.headers.get("Sec-Fetch-Dest") == "document" and self.headers.get("Sec-Fetch-User") == "?1"):
            return True
        origins = self.headers.get_all("Origin", [])
        return ((not origins or origins == [f"http://{hosts[0]}"])
                and self.headers.get("Sec-Fetch-Site", "none") in ("none", "same-origin"))

    def headed(self, status: int, mime: str) -> None:
        self.send_response(status)
        self.send_header("Content-Type", mime)
        self.send_header("Content-Security-Policy", POLICY)
        self.send_header("X-Content-Type-Options", "nosniff")
        self.send_header("Cross-Origin-Resource-Policy", "same-origin")
        self.send_header("Referrer-Policy", "no-referrer")
        self.send_header("Cache-Control", "no-store")

    def send(self, status: int, body: bytes, mime: str) -> None:
        self.headed(status, mime)
        self.send_header("Content-Length", str(len(body)))
        self.end_headers()
        self.wfile.write(body)

    def answer(self, status: int, value: object) -> None:
        self.send(status, json.dumps(value, ensure_ascii=False, separators=(",", ":")).encode("utf-8"),
                  "application/json; charset=utf-8")

    def refuse(self) -> None:
        self.answer(405, {"problem": "the screen only reads"})

    do_POST = do_PUT = do_PATCH = do_DELETE = do_OPTIONS = refuse

    def do_GET(self) -> None:
        if not self.allowed():
            return self.answer(403, {"problem": "not from this screen"})
        split = urlsplit(self.path)
        if split.path in PAGES and not split.query:
            name, mime = PAGES[split.path]
            return self.send(200, (SITE / name).read_bytes(), mime)
        if split.path == "/api/wide" and not split.query:
            return self.answer(200, {"wide": wide_letters()})
        if split.path == "/api/layout" and not split.query:
            return self.answer(200, {**layout(), "limit": PAGE_LIMIT})
        if split.path == "/api/frames":
            query = _numbers(split.query, frozenset({"after", "limit"}))
            if query is None or not 1 <= query["limit"] <= PAGE_LIMIT:
                return self.answer(400, {"problem": f"after is a count, and limit is 1 to {PAGE_LIMIT}"})
            match self.watch.frames.page(query["after"], query["limit"]):
                case Page(edition, total, frames):
                    return self.answer(200, {"edition": edition, "total": total, "frames": list(frames),
                                             "unopened": list(UNOPENED)})
                case Unreadable(reason):
                    return self.answer(500, {"problem": reason})
        if split.path == "/api/live":
            query = _numbers(split.query, frozenset({"after"}))
            # The browser names the last frame it had when it connects again.
            header = self.headers.get("Last-Event-ID")
            resumed = 0 if header is None else _count(header)
            if query is None or resumed is None:
                return self.answer(400, {"problem": "after is a count"})
            return self.stream(max(query["after"], resumed))
        return self.answer(404, {"problem": "no such page"})

    def event(self, name: str, seq: int | None, data: object) -> None:
        head = f"id: {seq}\n" if seq is not None else ""
        body = json.dumps(data, ensure_ascii=False, separators=(",", ":"))
        self.wfile.write(f"{head}event: {name}\ndata: {body}\n\n".encode("utf-8"))
        self.wfile.flush()

    def stream(self, after: int) -> None:
        """The frames after [after], as they are written.

        A stream first names the edition of the frames and how many there are
        (a `table` event), and names them again when the edition changes under
        it or the log can be read again. The frames that follow a `table`
        event are of its edition. A stream that starts far behind sends the
        newest frame only: a replay reads the frames between page by page."""
        frames = self.watch.frames
        sent, behind = after, 1
        # What the page was last told: the edition of its frames, and the problem it shows.
        edition: str | None = None
        problem: str | None = None
        try:
            self.headed(200, "text/event-stream; charset=utf-8")
            self.end_headers()
            version, served = frames.watch(-1, 0)
            while True:
                match served:
                    case Unreadable(reason):
                        if reason != problem:
                            self.event("problem", None, {"problem": reason})
                            problem = reason
                    case Readable(now, total):
                        if now != edition or problem is not None:
                            self.event("table", None, {"edition": now, "total": total})
                            # A page told of another edition drops its frames and reads the ones it shows: the
                            # stream sends only what comes after. A page that names more lines than the log
                            # holds followed another log.
                            sent = total if edition is not None and now != edition else min(sent, total)
                            edition, problem = now, None
                        if total > sent:
                            start = sent + 1 if total - sent <= behind else total
                            page = frames.page(start - 1, total - start + 1)
                            # The log changed in between: the change wakes the next turn, which says it.
                            if isinstance(page, Page) and page.edition == edition:
                                for seq, shown in enumerate(page.frames, start=start):
                                    self.event("frame", seq, shown)
                                sent = start - 1 + len(page.frames)
                behind = PAGE_LIMIT
                before = version
                version, served = frames.watch(version, KEEPALIVE_SECONDS)
                if version == before:
                    self.wfile.write(b": the table is quiet\n\n")
                    self.wfile.flush()
        except OSError:
            # The page went away: a closed tab, a lost connection, a write that timed out.
            return
