"""The table's screen, served by the worker on a loopback port.

The worker owns the table, so it serves the table's screen: the page that
draws it, how its lines are laid out, the frames a replay plays back, and a
stream that follows the table as it is played. Every request reads and
nothing here writes. The console does not carry the page: a person opens the
address that the `trpg/screen` row names, in a tab of their own. The tab stays
open when a worker of another package takes over, so the stream names the page
that is served now.

The port is the package's own (`--screen-port` in lane.toml). The table plays
on without it. A worker that cannot take the port says why in that row and
tries again, so a worker that replaced another takes the port once the one
before lets it go.

The worker reads the page's files once, before it takes the port: a package's
files do not change while its worker runs. It writes the page's name into the
page it serves, so a tab knows the page it was opened with, whatever it reads
after."""
from __future__ import annotations

from dataclasses import dataclass
from enum import StrEnum
import hashlib
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer
import json
from pathlib import Path
import sys
import threading
from types import MappingProxyType
from typing import Callable, Mapping, cast
from urllib.parse import parse_qsl, urlsplit

from designs import Designs, ProposalId
from frames import (UNOPENED, Drawing, Drawn, Frames, Listed, Missing, Page, Readable, Refused, Unasked, Unreadable,
                    Unserved)
from pictures import picture_to_json
from projection import WIDEST_TIME, row
from screen import layout, next_designs, opened_from, picked

HOST = "127.0.0.1"
# The largest TCP port, and so the longest a port is in the screen's row.
PORT_MOST = 65535
LANE = "trpg/screen"
SITE = Path(__file__).resolve().parent / "screen"
PAGES = {"/": ("index.html", "text/html; charset=utf-8"),
         "/screen.mjs": ("screen.mjs", "text/javascript; charset=utf-8"),
         "/play.mjs": ("play.mjs", "text/javascript; charset=utf-8"),
         "/screen.css": ("screen.css", "text/css; charset=utf-8"),
         "/themes.json": ("themes.json", "application/json; charset=utf-8")}
# Where index.html holds the name of the page, empty as the package ships it.
NAME_SLOT = b'data-page=""'
POLICY = ("default-src 'none'; script-src 'self'; style-src 'self'; connect-src 'self'; img-src 'self' data:; "
          "base-uri 'none'; form-action 'none'; frame-ancestors 'none'")
# The most frames one read of a replay brings.
PAGE_LIMIT = 100
# The query that names a campaign by its number, on the page and its frames.
CAMPAIGN = "campaign"
AFTER, BEFORE, LIMIT = "after", "before", "limit"
EDITION, ROUND = "edition", "round"
EDITION_GONE = 409
# An edition the worker names is its reader, 16 hex digits, a dot and a count, or "c" and a campaign's number.
EDITION_MOST = 64
# Seconds between the comments that keep a quiet stream open.
KEEPALIVE_SECONDS = 15.0
# Seconds a worker waits before it tries a port it could not take again.
RETRY_SECONDS = 5.0
# A number in a query is a count of lines, not a big integer.
LARGEST = 10 ** 9
DIGITS = len(str(LARGEST))



def _reason(designs: Designs | str, proposal: ProposalId | None) -> str | None:
    """Why the proposal a campaign opened from chose its difficulty: None for
    a campaign opened directly, and while the design log cannot be read."""
    if proposal is None or isinstance(designs, str):
        return None
    found = designs.proposal(proposal)
    return None if found is None else found.reason

@dataclass(frozen=True, slots=True)
class Serving:
    url: str


class Why(StrEnum):
    """Why the screen is not served."""

    WAITING = "waiting"
    PORT_TAKEN = "port_taken"
    PAGE_UNREAD = "page_unread"
    PAGE_UNNAMED = "page_unnamed"


@dataclass(frozen=True, slots=True)
class Unavailable:
    """The screen is not served, for [why]. [said] is what the system said
    of it: it goes to stderr and into no reply, so the screen's row is one
    of a few sentences and the replies can be measured with the widest."""

    why: Why
    said: str


def sentence(why: Why, port: int) -> str:
    """Why the screen is not served at [port], as its row says it."""
    match why:
        case Why.WAITING:
            return f"the screen has not taken port {port} yet"
        case Why.PORT_TAKEN:
            return f"the screen cannot take port {port} on {HOST}"
        case Why.PAGE_UNREAD:
            return "the screen cannot read its page"
        case Why.PAGE_UNNAMED:
            return "the screen's index.html does not hold one slot for its name"


@dataclass(frozen=True, slots=True)
class Site:
    """The page as the worker serves it. [layout] is what /api/layout answers:
    how the lines are laid out and the most frames one read brings. [name] is
    a digest of the page's files and of [layout]. How a frame is read is in
    those, so a page of another name may read it wrong. [files] are the
    bodies served at each path; index.html carries [name] in its slot."""
    files: Mapping[str, tuple[bytes, str]]
    layout: Mapping[str, object]
    name: str


def read_site(site: Path = SITE, limit: int = PAGE_LIMIT) -> Site | Unavailable:
    """The page in the folder [site], as a worker that reads [limit] frames
    at most serves it."""
    laid = {**layout(), "limit": limit}
    try:
        bodies = {path: ((site / name).read_bytes(), mime) for path, (name, mime) in PAGES.items()}
    except OSError as error:
        return Unavailable(Why.PAGE_UNREAD, str(error))
    made = hashlib.sha256(json.dumps(laid, sort_keys=True, allow_nan=False).encode("utf-8"))
    for body, _ in bodies.values():
        made.update(body)
    name = made.hexdigest()
    page, mime = bodies["/"]
    # A page without its name would take every worker for another and load itself again and again.
    if page.count(NAME_SLOT) != 1:
        return Unavailable(Why.PAGE_UNNAMED, f"index.html holds {page.count(NAME_SLOT)} slots for its name")
    named = page.replace(NAME_SLOT, b'data-page="' + name.encode("ascii") + b'"')
    return Site(MappingProxyType({**bodies, "/": (named, mime)}), MappingProxyType(laid), name)


Screen = Serving | Unavailable


def _widest() -> dict[str, object]:
    """The widest row the screen may show: its longest sentence or address
    under the longest port, and the longest time. A write is measured with
    it, so the replies still fit when the screen's row changes on its own."""
    texts = (f"http://{HOST}:{PORT_MOST}/", *(sentence(why, PORT_MOST) for why in Why))
    text = max(texts, key=lambda said: len(json.dumps(said, ensure_ascii=False, allow_nan=False).encode("utf-8")))
    return row(LANE, "screen", "Screen", WIDEST_TIME, {"state": "unavailable", "text": text})


WIDEST_ROW = MappingProxyType(_widest())


class Watch:
    """The screen's server. It answers from threads of its own; the worker's
    thread only refreshes the frames it serves."""

    def __init__(self, frames: Frames, port: int, clock: Callable[[], float], retry_seconds: float = RETRY_SECONDS):
        self.frames = frames
        self.port = port
        self._clock = clock
        self._retry_seconds = retry_seconds
        self._lock = threading.Lock()
        self._screen: Screen = Unavailable(Why.WAITING, "")
        self._since = clock()
        self._stopped = threading.Event()
        self._server: _Server | None = None

    def start(self) -> None:
        """Reads the page, then takes the port now if it can, so the first
        observation names the address. If it cannot take the port, a thread
        tries again until it can. A page it cannot read is not read again."""
        match read_site():
            case Unavailable() as unread:
                self._set(unread)
            case Site() as site:
                if not self._take(site):
                    threading.Thread(target=self._retry, args=(site,), name="trpg-screen-retry", daemon=True).start()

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
            case Unavailable(why, _):
                fields = {"state": "unavailable", "text": sentence(why, self.port)}
        return row(LANE, "screen", "Screen", since, fields)

    def _take(self, site: Site) -> bool:
        try:
            server = _Server((HOST, self.port), self, site)
        except OSError as error:
            self._set(Unavailable(Why.PORT_TAKEN, error.strerror or str(error)))
            return False
        with self._lock:
            self._server = server
        self._set(Serving(f"http://{HOST}:{server.server_port}/"))
        threading.Thread(target=server.serve_forever, name="trpg-screen", daemon=True).start()
        return True

    def _retry(self, site: Site) -> None:
        while not self._stopped.wait(self._retry_seconds):
            if self._take(site):
                return

    def _set(self, screen: Screen) -> None:
        with self._lock:
            if screen == self._screen:
                return
            self._screen, self._since = screen, self._clock()
        if isinstance(screen, Unavailable):
            print(f"trpg-table: {sentence(screen.why, self.port)}: {screen.said}", file=sys.stderr, flush=True)


class _Server(ThreadingHTTPServer):
    daemon_threads = True

    def __init__(self, address: tuple[str, int], watch: Watch, site: Site):
        super().__init__(address, _Handler)
        self.watch = watch
        self.site = site


def _count(text: str) -> int | None:
    """[text] as a count of lines: ASCII digits, no more than LARGEST. The
    length is checked first, so a long run of digits is never made a number."""
    if not (0 < len(text) <= DIGITS and text.isascii() and text.isdigit()):
        return None
    # One count has one text: a page named 01 is not the page of campaign 1.
    if len(text) > 1 and text.startswith("0"):
        return None
    value = int(text)
    return value if value <= LARGEST else None


def _campaign(query: dict[str, int]) -> bool:
    """A query that names a campaign names one from 1."""
    return query.get(CAMPAIGN, 1) >= 1


def _picture(query: str) -> tuple[str, int] | None:
    """The query as an edition and a round from 1, and nothing else."""
    try:
        pairs = parse_qsl(query, keep_blank_values=True, strict_parsing=True) if query else []
    except ValueError:
        return None
    if sorted(name for name, _ in pairs) != [EDITION, ROUND]:
        return None
    named = dict(pairs)
    edition, round_no = named[EDITION], _count(named[ROUND])
    if round_no is None or round_no < 1 or not (0 < len(edition) <= EDITION_MOST and edition.isascii()
                                                 and edition.isprintable()):
        return None
    return edition, round_no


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

    @property
    def site(self) -> Site:
        return cast(_Server, self.server).site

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
        self.send(status, json.dumps(value, ensure_ascii=False, separators=(",", ":"), allow_nan=False).encode("utf-8"),
                  "application/json; charset=utf-8")

    def refuse(self) -> None:
        self.answer(405, {"problem": "the screen only reads"})

    do_POST = do_PUT = do_PATCH = do_DELETE = do_OPTIONS = refuse

    def do_GET(self) -> None:
        if not self.allowed():
            return self.answer(403, {"problem": "not from this screen"})
        split = urlsplit(self.path)
        if split.path in self.site.files and not split.query:
            body, mime = self.site.files[split.path]
            return self.send(200, body, mime)
        # The page of a campaign that ended is the same page, told which campaign to read.
        if split.path == "/" and (named := _numbers(split.query, frozenset({CAMPAIGN}))) is not None \
                and _campaign(named):
            body, mime = self.site.files[split.path]
            return self.send(200, body, mime)
        if split.path == "/api/campaigns":
            query = (_numbers(split.query, frozenset({LIMIT}))
                     or _numbers(split.query, frozenset({BEFORE, LIMIT})))
            if query is None or not 1 <= query[LIMIT] <= PAGE_LIMIT or query.get(BEFORE, 1) < 1:
                return self.answer(400, {"problem": f"before is a campaign's number, and limit is 1 to {PAGE_LIMIT}"})
            match self.watch.frames.listed(query.get(BEFORE), query[LIMIT]):
                case Listed(total, current, tallies, designs, opens, designs_next, language, listed):
                    # The page shows what the package words, as it shows each campaign's label. The
                    # tallies themselves are trpg_table's: the picker needs no more than the number.
                    return self.answer(200, {"total": total, "current": current,
                                             "campaigns": [{"number": tally.number, "label": picked(tally),
                                                            "opened": opened_from(tally, _reason(designs, tally.design))}
                                                           for tally in tallies],
                                             "designs": next_designs(designs, opens, designs_next, language),
                                             "listed": listed})
                case Unreadable(reason):
                    return self.answer(500, {"problem": reason})
        if split.path == "/api/layout" and not split.query:
            return self.answer(200, dict(self.site.layout))
        if split.path == "/api/frames":
            query = (_numbers(split.query, frozenset({AFTER, LIMIT}))
                     or _numbers(split.query, frozenset({AFTER, LIMIT, CAMPAIGN})))
            if query is None or not 1 <= query[LIMIT] <= PAGE_LIMIT or not _campaign(query):
                return self.answer(400, {"problem": f"after is a count, limit is 1 to {PAGE_LIMIT}, and a campaign "
                                                    "is a number from 1"})
            # The last campaign opened is the default.
            campaign = query.get(CAMPAIGN)
            served = (self.watch.frames.page(query[AFTER], query[LIMIT]) if campaign is None
                      else self.watch.frames.of(campaign, query[AFTER], query[LIMIT]))
            match served:
                case Page(edition, total, frames):
                    return self.answer(200, {"edition": edition, "total": total, "frames": list(frames),
                                             "unopened": list(UNOPENED)})
                case Unreadable(reason):
                    return self.answer(500, {"problem": reason})
                case Missing(number):
                    return self.answer(404, {"problem": f"no campaign {number} ended before the last one opened"})
        if split.path == "/api/pictures":
            asked = _picture(split.query)
            if asked is None:
                return self.answer(400, {"problem": "edition is the one the frames came in, and round a number from 1"})
            edition, round_no = asked
            # A round's picture may be answered after the frames that show it were read: the page asks again.
            match self.watch.frames.picture(edition, round_no):
                case Drawing():
                    return self.answer(200, {"kind": "drawing"})
                case Drawn(shapes):
                    return self.answer(200, {"kind": "drawn", **picture_to_json(shapes)})
                case Refused(reason):
                    return self.answer(200, {"kind": "refused", "reason": reason})
                case Unasked(number):
                    return self.answer(404, {"problem": f"no picture of round {number} was asked"})
                case Unserved(named):
                    # Not 404: the page that asked holds an edition gone, and loads anew (screen.mjs).
                    return self.answer(EDITION_GONE, {"problem": f"the screen serves no edition {named}"})
                case Unreadable(reason):
                    return self.answer(500, {"problem": reason})
                case Missing(number):
                    return self.answer(404, {"problem": f"no campaign {number} ended before the last one opened"})
        if split.path == "/api/live":
            query = _numbers(split.query, frozenset({AFTER}))
            # The browser names the last frame it had when it connects again.
            header = self.headers.get("Last-Event-ID")
            resumed = 0 if header is None else _count(header)
            if query is None or resumed is None:
                return self.answer(400, {"problem": "after is a count"})
            return self.stream(max(query[AFTER], resumed))
        return self.answer(404, {"problem": "no such page"})

    def event(self, name: str, seq: int | None, data: object) -> None:
        head = f"id: {seq}\n" if seq is not None else ""
        body = json.dumps(data, ensure_ascii=False, separators=(",", ":"), allow_nan=False)
        self.wfile.write(f"{head}event: {name}\ndata: {body}\n\n".encode("utf-8"))
        self.wfile.flush()

    def stream(self, after: int) -> None:
        """The frames after [after], as they are written.

        A stream first names the edition of the frames, how many there are and
        the page served (a `table` event), and names them again when the edition
        changes under it or the log can be read again. The frames that follow a `table`
        event are of its edition. A stream that starts far behind sends the
        newest frame only: a replay reads the frames between page by page."""
        frames = self.watch.frames
        sent, behind = after, 1
        # What the page was last told: the edition of its frames, and the problem it shows.
        edition: str | None = None
        problem: str | None = None
        # How many times the list changed, as the page was last told.
        listed: int | None = None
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
                    case Readable(now, total, changes):
                        if now != edition or problem is not None:
                            # The page reads the list again when the edition or the count is not the one it
                            # read the list for: a stream that starts again names both.
                            self.event("table", None, {"edition": now, "total": total, "page": self.site.name,
                                                       "listed": changes})
                            # A page told of another edition drops its frames and reads the ones it shows: the
                            # stream sends only what comes after. A page that names more lines than the log
                            # holds followed another log.
                            sent = total if edition is not None and now != edition else min(sent, total)
                            edition, problem = now, None
                        elif changes != listed:
                            # A campaign's label, the proposals, the notes, or whether the next campaign
                            # waits for one changed.
                            self.event("list", None, {"listed": changes})
                        listed = changes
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
