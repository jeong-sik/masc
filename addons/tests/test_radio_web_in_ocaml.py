"""The door of the station's pages in OCaml (lib/radio_web, RFC #60381).

Both stations serve the same settings on this computer, and a listener sends
them the same bytes: the page, live news, parts of a recording, and requests
that change something, some of them wrong. What a browser acts on in the two
answers has to be the same. Limits and waiting news are also asked without a
connection, for many listeners and long times.
"""

from __future__ import annotations

import asyncio
from collections.abc import AsyncIterator, Callable, Sequence
from contextlib import asynccontextmanager, suppress
from dataclasses import dataclass
from datetime import datetime, timedelta, timezone
from html.parser import HTMLParser
import json
from pathlib import Path
import random
import shutil
import sys
import tempfile
import unittest

sys.path.insert(0, str(Path(__file__).resolve().parents[1]))
sys.path.insert(0, str(Path(__file__).resolve().parents[1] / "radio"))
sys.path.insert(0, str(Path(__file__).resolve().parent))

try:
    from aiohttp import web
    import web as radio_web  # noqa: F401  (the station's pages, which need aiohttp)
except ImportError:
    web = None

from air import AirEngine  # noqa: E402
from models import LiveConfig, PlaybackMode, SegmentKind, TrackSource  # noqa: E402
from search import TrackSearcher  # noqa: E402
from store import RadioStore  # noqa: E402
import test_radio_store_in_ocaml as records  # noqa: E402
from radio_fixture import FakeVoice  # noqa: E402
from test_radio_briefs_in_ocaml import Driver  # noqa: E402

NOW = datetime(2027, 1, 15, 15, 5, tzinfo=timezone(timedelta(hours=9))).timestamp()
SETTINGS = """
[station]
name = "Test Network FM"
timezone = "Asia/Seoul"
trust_cf_headers = {trusts}

[participants]
hosts = ["ann"]

[[channels]]
id = "main"
name = "One"
default_host = "ann"

[[channels]]
id = "night"
name = "Two"

[[channels]]
id = "late"
name = "Three"
enabled = {late}

[[channels]]
id = "shut"
name = "Four"
enabled = false
"""
LOCAL = "local:" + "a" * 64
MIME = {".mp3": "audio/mpeg", ".flac": "audio/flac"}
TOKEN = "eyJhbGciOiJFUzI1NiJ9.eyJpc3MiOiJURUFNIn0.c2lnbmF0dXJl"

# What a browser acts on.
HEADERS = ("content-type", "content-length", "content-range", "accept-ranges", "cache-control", "x-accel-buffering",
           "content-security-policy", "x-content-type-options", "x-frame-options", "referrer-policy",
           "cross-origin-resource-policy")
OF_EVERY_ANSWER = HEADERS[-5:]
PATIENCE = 20.0


@dataclass(frozen=True, slots=True)
class Page:
    status: int
    headers: dict[str, list[str]]
    body: bytes

    def header(self, name: str) -> str | None:
        return ", ".join(self.headers[name]) if name in self.headers else None


async def head_of(reader: asyncio.StreamReader) -> Page:
    first, *lines = (await reader.readuntil(b"\r\n\r\n")).decode("latin1").split("\r\n")[:-2]
    headers: dict[str, list[str]] = {}
    for line in lines:
        name, _, value = line.partition(":")
        headers.setdefault(name.lower(), []).append(value.strip())
    return Page(int(first.split(" ")[1]), headers, b"")


async def page_of(reader: asyncio.StreamReader, *, only_head: bool) -> Page:
    page = await head_of(reader)
    length = int(page.header("content-length") or 0)
    return Page(page.status, page.headers, b"" if only_head or not length else await reader.readexactly(length))


type Headers = list[tuple[str, str]]


def written(method: str, target: str, headers: Headers, body: bytes = b"") -> bytes:
    lines = [f"{method} {target} HTTP/1.1", *(f"{name}: {value}" for name, value in headers)]
    return "\r\n".join([*lines, "", ""]).encode("latin1") + body


async def ask(port: int, raw: bytes) -> Page:
    reader, writer = await asyncio.open_connection("127.0.0.1", port)
    try:
        writer.write(raw)
        return await asyncio.wait_for(page_of(reader, only_head=raw.startswith(b"HEAD ")), PATIENCE)
    finally:
        writer.close()


def meaning(page: Page) -> object:
    if page.status >= 400:
        # Each says in its own words what is wrong.
        return page.status, [page.header(name) for name in ("content-range", *OF_EVERY_ANSWER)], \
            set((page.header("allow") or "").replace(" ", "").split(","))
    body = json.loads(page.body) if (page.header("content-type") or "").startswith("application/json") \
        and page.body else page.body
    length = None if isinstance(body, dict) else page.header("content-length")
    return page.status, length, [page.header(name) for name in HEADERS if name != "content-length"], body


@dataclass
class Stations:
    """The Python station and the OCaml one, with the same records and settings."""

    test: unittest.TestCase
    air: AirEngine
    settings: Path
    python: int
    ocaml: int
    max_header_bytes: int
    host: str
    store: RadioStore
    records: Path

    async def both(self, method: str, target: str, headers: Headers = [], body: bytes = b"", *,
                   ocaml_target: str | None = None, host: bool = True) -> Page:
        headers = [("Host", self.host), *headers] if host else headers
        if body or method == "POST":
            headers = [*headers, ("Content-Length", str(len(body)))]
        theirs, ours = await asyncio.gather(
            ask(self.python, written(method, target, headers, body)),
            ask(self.ocaml, written(method, ocaml_target or target, headers, body)))
        self.test.assertEqual(meaning(ours), meaning(theirs), (method, target, headers, body[:80]))
        if ours.status >= 400 and ours.status != 416 and method != "HEAD":
            self.test.assertTrue(json.loads(ours.body)["error"])
        return ours

    async def get_and_head(self, target: str) -> Page:
        # Measure through EOF. Reading exactly the announced size would miss extra bytes,
        # including a body sent in spite of HEAD.
        async def fetch(port: int, method: str) -> Page:
            reader, writer = await asyncio.open_connection("127.0.0.1", port)
            try:
                async with asyncio.timeout(PATIENCE):
                    writer.write(written(method, target, [("Host", self.host), ("Connection", "close")]))
                    page = await head_of(reader)
                    return Page(page.status, page.headers, await reader.read())
            finally:
                writer.close()

        async def read(port: int) -> Page:
            get = await fetch(port, "GET")
            head = await fetch(port, "HEAD")
            self.test.assertEqual((head.status, head.body), (get.status, b""), target)
            if get.status < 400:
                # Encoders may space JSON differently. Each server must advertise
                # the size in bytes of its own representation for both methods.
                self.test.assertEqual(get.header("content-length"), str(len(get.body)), target)
                for name in HEADERS:
                    self.test.assertEqual(head.header(name), get.header(name), (target, name))
            else:
                self.test.assertEqual(meaning(head), meaning(get), target)
            return get

        ours, theirs = await asyncio.gather(read(self.ocaml), read(self.python))
        self.test.assertEqual(meaning(ours), meaning(theirs), target)
        if ours.status >= 400:
            self.test.assertTrue(json.loads(ours.body)["error"])
        return ours

    async def tell(self, what: str, **query: str) -> None:
        """Only to the OCaml station: what the test does to it."""
        text = "&".join(f"{name}={value}" for name, value in query.items())
        page = await ask(self.ocaml, written("GET", f"/test/{what}?{text}", [("Host", self.host)]))
        self.test.assertEqual(page.status, 204)

    async def say(self, channel: str | None, category: str, reason: str) -> None:
        self.air.notify_change(channel, reason, category=category, data={"more": reason})
        named = {} if channel is None else {"channel": channel}
        await self.tell("say", category=category, reason=reason, more=reason, **named)


@asynccontextmanager
async def stations(test: unittest.TestCase, *, origin: str = "http://127.0.0.1:19425", local: bool = True,
                   trusts: bool = False, token: str | None = None, mode: PlaybackMode = PlaybackMode.LIVE,
                   recording: str = "song.mp3", size: int = 11, template: str = SETTINGS,
                   prepare: Callable[[RadioStore], None] = lambda store: None, outputs: Sequence[str] = (),
                   replies: Sequence[object] = (), expected_warnings: int = 0) -> AsyncIterator[Stations]:
    with tempfile.TemporaryDirectory() as folder:
        root = Path(folder).resolve()
        settings = root / "station.toml"
        settings.write_text(template.format(trusts=str(trusts).lower(), late="true"))
        settings.chmod(0o600)
        apple = root / "apple.token"
        if token is not None:
            apple.write_text(token)
            apple.chmod(0o600)
        music = root / "music"
        music.mkdir(mode=0o700)
        song = music / recording
        song.write_bytes(random.Random(size).randbytes(size))
        song.chmod(0o600)
        store = RadioStore(root / "python")
        config = LiveConfig(root)
        air = AirEngine(store, config, FakeVoice(store.audio_dir), clock=lambda: NOW, wired_outputs=set(outputs))
        store.upsert_track(track_id=LOCAL, source=TrackSource.LOCAL, artist="한 사람", title="첫차", seconds=190,
                           local_path=str(song))
        store.enqueue_segment(kind=SegmentKind.TRACK, track_id=LOCAL, duration=190, now=NOW)
        await air.tick()
        store.set_mode(mode)
        prepare(store)
        searcher = TrackSearcher(store, music_dir=music, allow_youtube=False, allow_live_network=bool(replies))
        app = radio_web.build_app(store, config, searcher, air, allowed_origin=origin, local_only=local,
                                  apple_token_file=apple)
        # The stage of this page is older than the policy.
        runner = web.AppRunner(app, access_log=None, auto_decompress=False)
        await runner.setup()
        site = web.TCPSite(runner, "127.0.0.1", 0)
        await site.start()
        shutil.copytree(root / "python", root / "ocaml")
        request = ["answer pages", origin, local, str(apple), str(settings), str(song), MIME[song.suffix], NOW,
                   list(outputs), list(replies)]
        server = await asyncio.create_subprocess_exec(records.PROGRAM, str(root / "ocaml"),
                                                      stdin=asyncio.subprocess.PIPE, stdout=asyncio.subprocess.PIPE)
        try:
            assert server.stdin and server.stdout
            server.stdin.write((json.dumps(request) + "\n").encode())
            await server.stdin.drain()
            server.stdin.close()
            ready = json.loads(await asyncio.wait_for(server.stdout.readline(), PATIENCE))
            test.assertIn("listening", ready)
            both = Stations(test, air, settings, runner.addresses[0][1], ready["listening"], ready["max_header_bytes"],
                            origin.partition("://")[2], store, root / "ocaml" / "radio.sqlite3")
            try:
                yield both
            finally:
                await both.tell("stop")
            said = await asyncio.wait_for(server.stdout.readline(), PATIENCE)
            result = json.loads(said)
            test.assertIn("ok", result)
            test.assertEqual(len(result["ok"]), expected_warnings, result)
            test.assertEqual(await asyncio.wait_for(server.wait(), PATIENCE), 0)
        finally:
            await runner.cleanup()
            if server.returncode is None:
                with suppress(ProcessLookupError):
                    server.kill()
                await server.wait()
            await air.shutdown()
            store.close()


# -- Live news. --

class Listener:
    """Reads events as they come."""

    def __init__(self, reader: asyncio.StreamReader, writer: asyncio.StreamWriter, page: Page) -> None:
        self.reader, self.writer, self.page = reader, writer, page
        self.chunked = page.header("transfer-encoding") == "chunked"
        self.text = b""

    @classmethod
    async def joins(cls, port: int, raw: bytes) -> Listener:
        reader, writer = await asyncio.open_connection("127.0.0.1", port)
        writer.write(raw)
        return cls(reader, writer, await asyncio.wait_for(head_of(reader), PATIENCE))

    async def more(self) -> bytes:
        if not self.chunked:
            return await self.reader.read(4096)
        size = int((await self.reader.readline()).strip() or b"0", 16)
        data = await self.reader.readexactly(size) if size else b""
        await self.reader.readline()
        return data

    async def event(self) -> object:
        """The next one, or the word for the end."""
        while b"\n\n" not in self.text:
            data = await asyncio.wait_for(self.more(), PATIENCE)
            if not data:
                return "the end"
            self.text += data
        event, _, self.text = self.text.partition(b"\n\n")
        name, _, data = event.decode().partition("\n")
        return name, json.loads(data.removeprefix("data: ")) if data else None


@dataclass
class Heard:
    """One listener at each station."""

    test: unittest.TestCase
    python: Listener
    ocaml: Listener

    async def next(self) -> object:
        ours, theirs = await asyncio.gather(self.ocaml.event(), self.python.event())
        self.test.assertEqual(ours, theirs)
        return ours

    def leaves(self) -> None:
        self.python.writer.close()
        self.ocaml.writer.close()


async def listens(both: Stations, channel: str, headers: Headers = []) -> Heard:
    raw = written("GET", f"/events?ch={channel}", [("Host", both.host), *headers])
    heard = Heard(both.test, *await asyncio.gather(Listener.joins(both.python, raw), Listener.joins(both.ocaml, raw)))
    both.test.assertEqual(*(
        (one.page.status, [one.page.header(name) for name in HEADERS if name != "content-length"]
         if one.page.status == 200 else None) for one in (heard.ocaml, heard.python)))
    return heard


# -- Without a connection. --

def visits(rng: random.Random) -> list[list[object]]:
    names = [f"10.0.0.{number}" for number in range(6)]
    now, asked = rng.uniform(0, 1e6), []
    for _ in range(600):
        now += rng.choice((0.0, 0.0, 0.001, 0.5, 2.0, 20.0, 60.0))
        asked.append([4, rng.choice(names), now])
    return asked


def at_the_edge() -> list[list[object]]:
    return [[2, "one", now] for now in (100.0, 100.5, 159.5, 160.0, 160.25, 160.5, 220.0)]


def crowd() -> list[list[object]]:
    """So many that the one not heard for the longest time is forgotten."""
    early = [[1, "first", 1.0], [1, "second", 1.0], [1, "first", 2.0]]
    others = [[1, f"other {number}", 3.0] for number in range(4095)]
    return [*early, *others, [1, "second", 4.0], [1, "other 4094", 4.0], [1, "first", 4.0]]


def happenings(rng: random.Random) -> list[list[object]]:
    steps: list[list[object]] = []
    channels = ("main", "night")
    for number in range(700):
        match rng.randrange(20):
            case 0 | 1:
                steps.append(["join", number, rng.choice(channels), f"client {rng.randrange(3)}"])
            case 2:
                steps.append(["leave", rng.randrange(number + 1)])
            case 3 | 4 | 5 | 6:
                joined = [step[1] for step in steps if step[0] == "join"][-24:]
                if joined:
                    steps.append(["hear", rng.choice(joined)])
            case _:
                steps.append(["say", rng.choice((*channels, None)), "playback", f"cue {number}", {"number": number},
                              rng.uniform(1e9, 2e9)])
    joined = [step[1] for step in steps if step[0] == "join"]
    return [*steps, ["close"], ["join", 9_999, "main", "late"], ["say", None, "playback", "nobody", {}, 1e9],
            *(["hear", number] for number in joined[-30:] for _ in range(34))]


def full_house() -> list[list[object]]:
    return [*(["join", number, "main", f"client {number // 8}"] for number in range(257)), ["leave", 3],
            ["join", 300, "main", "client 1"], ["join", 301, "main", "client 0"], ["join", 302, "main", "client 0"]]


def python_news(steps: list[list[object]]) -> list[object]:
    hub, queues, answers = radio_web.EventBroadcaster(), {}, []
    for step in steps:
        match step:
            case ["join", number, channel, client]:
                queue, why = hub.subscribe(channel, client)
                if queue is not None:
                    queues[number] = queue
                answers.append(why or "welcome")
            case ["leave", number]:
                if number in queues:
                    hub.unsubscribe(queues[number])
                answers.append(None)
            case ["say", channel, category, reason, more, at]:
                hub.publish(channel, reason, category=category, data=more, now=at)
                answers.append(None)
            case ["close"]:
                hub.close_all()
                answers.append(None)
            case ["hear", number] if number not in queues:
                answers.append(None)
            case ["hear", number] if queues[number].empty():
                answers.append("quiet")
            case ["hear", number]:
                answers.append(queues[number].get_nowait() or "over")
    return answers


REACTION = b'{"channel": "main", "kind": "enjoy"}'
JSON = ("Content-Type", "application/json")


class ListenerScripts(HTMLParser):
    """Follow the delivered page independently of the servers' route table."""

    def __init__(self) -> None:
        super().__init__()
        self.paths: tuple[str, ...] = ()

    def handle_starttag(self, tag: str, attrs: list[tuple[str, str | None]]) -> None:
        if tag == "script" and (src := dict(attrs).get("src")):
            self.paths += (src,)


@unittest.skipUnless(shutil.which(records.PROGRAM), f"{records.PROGRAM} is not built")
@unittest.skipIf(web is None, "aiohttp is not installed")
class WebInOcaml(unittest.IsolatedAsyncioTestCase):
    async def test_both_stations_serve_the_scripts_the_listener_opens(self) -> None:
        async with stations(self) as both:
            page = await both.get_and_head("/")
            self.assertEqual(page.status, 200)
            scripts = ListenerScripts()
            scripts.feed(page.body.decode("utf-8"))
            scripts.close()
            self.assertTrue(scripts.paths)
            for path in scripts.paths:
                asset = await both.get_and_head(path)
                self.assertEqual(asset.status, 200, path)
                self.assertEqual(asset.header("content-type"), "application/javascript; charset=utf-8", path)
                self.assertTrue(asset.body, path)
            for path in ("/site-routes.toml", "/weather-points.toml", "/receiver-inputs.toml", "/station-reader.toml",
                         "/spot-mix.toml",
                         "/public-search.toml", "/catalogue-search.toml",
                         "/queue-order.sql", "/queue-songs.sql", "/playout-tail.sql", "/playlist.sql",
                         "/station-schema.sql", "/station-constraints.sql", "/media-assets.sql", "/stage-cues.sql",
                         "/studio_art.js", "/studio_frame.mjs"):
                private = await both.get_and_head(path)
                self.assertEqual(private.status, 404, path)
            for path in ("/art.js", "/frame.mjs", "/layers.mjs"):
                asset = await both.get_and_head(path)
                self.assertEqual(asset.status, 200, path)
                self.assertEqual(asset.header("content-type"), "application/javascript; charset=utf-8", path)
                self.assertTrue(asset.body, path)

    async def test_the_same_page_opens(self) -> None:
        targets = [*radio_web.STATIC_FILES, "/app%2Ejs", "/app.js?v=1", "/app.js/", "//app.js", "/nothing",
                   "/%2e%2e/web.py", "/apple-token"]
        scenes = [
            {"token": TOKEN}, {"token": f" {TOKEN}\n", "mode": PlaybackMode.REHEARSAL}, {"token": "no.token.at all"},
            {"origin": "https://radio.example.org/", "local": False},
        ]
        for scene in scenes:
            async with stations(self, **scene) as both:
                both.host = both.host.rstrip("/")
                for target in targets:
                    await both.get_and_head(target)
                    await both.both("POST", target)
                await both.both("HEAD", "/events")
                await both.both("DELETE", "/")

    async def test_the_token_is_read_again_after_a_change(self) -> None:
        async with stations(self, token=TOKEN) as both:
            token = both.settings.with_name("apple.token")
            self.assertEqual(json.loads((await both.both("GET", "/apple-token")).body), {"token": TOKEN})
            token.chmod(0o644)
            self.assertEqual((await both.both("GET", "/apple-token")).status, 404)
            token.chmod(0o600)
            token.write_text(TOKEN.replace("eyJpc3", "eyJzdW"))
            self.assertEqual((await both.both("GET", "/apple-token")).status, 200)
            token.unlink()
            self.assertEqual((await both.both("GET", "/apple-token")).status, 404)

    async def test_only_our_names_are_answered(self) -> None:
        names = ["radio.example.org", "RADIO.example.org", "radio.example.org:443", "radio.example.org:80", "127.0.0.1",
                 "localhost", "127.0.0.1:19425", "localhost:19425", "[::1]:19425", "localhost:1", "evil.example", ""]
        for scene in ({}, {"origin": "https://radio.example.org", "local": False},
                      {"origin": "http://localhost", "local": True}):
            async with stations(self, **scene) as both:
                for name in names:
                    await both.both("GET", "/mark.svg", [("Host", name)], host=False)
                self.assertEqual((await both.both("GET", "/mark.svg")).status, 200)
                self.assertEqual((await both.both("GET", "/mark.svg", [("Host", "evil.example")], host=False)).status, 403)
                self.assertEqual((await both.both("GET", "/mark.svg", [("Content-Encoding", "gzip")])).status, 415)
                # aiohttp itself refuses these.
                for headers in ([], [("Host", both.host), ("Host", both.host)]):
                    raw = written("GET", "/mark.svg", headers)
                    for port in (both.python, both.ocaml):
                        self.assertIn((await ask(port, raw)).status, (400, 403))

    async def test_a_connection_can_be_used_again(self) -> None:
        async with stations(self) as both:
            for port in (both.python, both.ocaml):
                reader, writer = await asyncio.open_connection("127.0.0.1", port)
                for method in ("GET", "HEAD", "GET"):
                    writer.write(written(method, "/mark.svg", [("Host", both.host)]))
                    page = await asyncio.wait_for(page_of(reader, only_head=method == "HEAD"), PATIENCE)
                    self.assertEqual((page.status, page.header("connection")), (200, None))
                writer.close()
            # What was sent with a request nobody read it for is not the next request.
            hidden = written("GET", "/mark.svg", [("Host", both.host)])
            reader, writer = await asyncio.open_connection("127.0.0.1", both.ocaml)
            announced = [("Host", both.host), ("Content-Length", str(len(hidden)))]
            writer.write(written("GET", "/dial.css", announced, hidden))
            page = await asyncio.wait_for(page_of(reader, only_head=False), PATIENCE)
            self.assertEqual((page.status, page.header("connection")), (200, "close"))
            self.assertEqual(await asyncio.wait_for(reader.read(), PATIENCE), b"")
            writer.close()

    async def test_idle_and_incomplete_connections_release_their_places(self) -> None:
        async with stations(self) as both:
            async def closed(first: bytes, *, reuse: bool = False) -> None:
                reader, writer = await asyncio.open_connection("127.0.0.1", both.ocaml)
                try:
                    writer.write(first)
                    await writer.drain()
                    if reuse:
                        reply = await asyncio.wait_for(page_of(reader, only_head=False), PATIENCE)
                        self.assertEqual(reply.status, 200)
                    try:
                        first_byte = await asyncio.wait_for(reader.read(1), PATIENCE)
                    except ConnectionResetError:
                        # Closing with unread input can reset the peer.
                        return
                    self.assertEqual(first_byte, b"")
                finally:
                    writer.close()

            current = written("GET", "/mark.svg", [("Host", both.host)])
            # No individual field is near the cap. Include the final CRLF.
            fields = [f"X-Pad-{i}: ".encode() for i in range(32)]
            size = len(current) + sum(len(name) + 2 for name in fields)
            length, extra = divmod(both.max_header_bytes - size, len(fields))
            block = b"".join(name + b"a" * (length + (i < extra)) + b"\r\n" for i, name in enumerate(fields))
            exact = current[:-2] + block + b"\r\n"
            self.assertEqual((await ask(both.ocaml, exact)).status, 200)
            over = exact[:-4] + b"b\r\n\r\n"
            await asyncio.gather(closed(current[:-2]), closed(current, reuse=True), closed(over),
                                 closed(current + over, reuse=True),
                                 closed(b"GET /mark.svg HTTP/1.1\r\nX-Padding: " + b"a" * both.max_header_bytes))
            self.assertEqual((await both.both("GET", "/mark.svg")).status, 200)

    async def test_the_same_parts_of_a_recording(self) -> None:
        rng = random.Random(1)
        for recording, size in (("song.mp3", 11), ("song.flac", 700_003), ("song.mp3", 256 * 1024)):
            async with stations(self, recording=recording, size=size) as both:
                ranges = ["", "bytes=0-", "bytes=-5", "bytes=5-3", "bytes=0-0", "bytes=abc", "bytes=1-2,4-5",
                          "items=0-5", "bytes=-0", "bytes=-", "bytes=99999999999999999999-", f"bytes={size}-",
                          f"bytes={size - 1}-", f"bytes=0-{size * 2}", f"bytes=-{size * 2}", "bytes= 1-2", "BYTES=1-2"]
                for _ in range(24):
                    low, high = sorted(rng.randrange(size + size // 8 + 1) for _ in range(2))
                    ranges.append(rng.choice((f"bytes={low}-{high}", f"bytes={low}-", f"bytes=-{high}")))
                for number, asked in enumerate([None, *ranges]):
                    headers = [] if asked is None else [("Range", asked)]
                    for method in ("GET", "HEAD") if number % 3 == 0 else ("GET",):
                        reply = await both.both(method, f"/track/{LOCAL}", headers, ocaml_target="/test/recording")
                        if asked is None:
                            self.assertEqual(reply.status, 200)
                        elif asked == "bytes=0-0":
                            self.assertEqual((reply.status, len(reply.body)), (206, 0 if method == "HEAD" else 1))
                        elif asked == f"bytes={size}-":
                            self.assertEqual(reply.status, 416)

    async def test_who_may_change_something(self) -> None:
        rng = random.Random(2)
        origin = "https://radio.example.org"
        kinds = [JSON[1]] * 6 + ["application/json; charset=utf-8", "Application/JSON", "text/plain", "", None,
                                 "application/x-www-form-urlencoded"]
        sites = [[origin]] * 6 + [[origin.upper()], [origin + "/"], ["null"], ["https://evil.example"],
                                  [origin, origin], [], ["http://radio.example.org"], [""]]
        bodies = [REACTION] * 4 + [b"[]", b"nope", b"", b"{", b'"text"', b"\xff\xfe", REACTION.ljust(4096),
                                   REACTION.ljust(4097), REACTION.ljust(300_000), b"[" * 3000]
        async with stations(self, origin=origin, local=False, trusts=True) as both:
            own_headers = [JSON, ("Origin", origin)]
            for extra, body, expected in (([], REACTION, 200), ([], b"[]", 400), ([], REACTION.ljust(4096), 200),
                                          ([], REACTION.ljust(4097), 413), ([("Content-Encoding", "gzip")], REACTION, 415),
                                          ([("Origin", origin)], REACTION, 403)):
                self.assertEqual(await self.changes(both, [*own_headers, *extra], body), expected)
            for number in range(220):
                kind, own, body = rng.choice(kinds), rng.choice(sites), rng.choice(bodies)
                headers = [("CF-Connecting-IP", f"10.1.0.{number}"), *(("Origin", site) for site in own)]
                if kind is not None:
                    headers.append(("Content-Type", kind))
                if rng.random() < 0.05:
                    headers.append(("Content-Encoding", rng.choice(("gzip", "identity"))))
                await self.changes(both, headers, body)
            await both.both("GET", "/react", ocaml_target="/test/react")

    async def changes(self, both: Stations, headers: Headers, body: bytes) -> int:
        """The station's reaction counts are not this piece's, so only the answer to being asked is compared."""
        raw = [("Host", both.host), *headers, ("Content-Length", str(len(body)))]
        theirs, ours = await asyncio.gather(
            ask(both.python, written("POST", "/react", raw, body)),
            ask(both.ocaml, written("POST", "/test/react", raw, body)))
        self.assertEqual(ours.status, theirs.status, (headers, body[:80]))
        if ours.status == 200:
            self.assertEqual(json.loads(ours.body), {"taken": json.loads(body)})
        return ours.status

    async def test_nobody_asks_too_often(self) -> None:
        public = {"origin": "https://radio.example.org", "local": False}
        for scene in ({"trusts": True}, {**public, "trusts": True}, public):
            async with stations(self, **scene) as both:
                believed = scene == {**public, "trusts": True}
                own = [JSON, ("Origin", f"{'https' if 'origin' in scene else 'http'}://{both.host}")]
                statuses = [await self.changes(both, [*own, ("CF-Connecting-IP", f"10.2.0.{number % 2}")], REACTION)
                            for number in range(40)]
                # Two listeners only where Cloudflare is believed.
                self.assertEqual(statuses.count(200), 40 if believed else 30)
                self.assertEqual((await self.changes(both, [JSON, ("Origin", "https://evil.example")], REACTION)), 403)

    async def test_a_text_that_comes_in_two_parts(self) -> None:
        """Python takes what has come and calls it no JSON. OCaml waits five seconds for the rest."""
        async with stations(self) as both:
            headers = [("Host", both.host), JSON, ("Origin", f"http://{both.host}")]
            raw = written("POST", "/test/react", [*headers, ("Content-Length", str(len(REACTION)))], REACTION)
            reader, writer = await asyncio.open_connection("127.0.0.1", both.ocaml)
            writer.write(raw[:-20])
            await writer.drain()
            await both.tell("reading")
            writer.write(raw[-20:])
            page = await asyncio.wait_for(page_of(reader, only_head=False), PATIENCE)
            self.assertEqual((page.status, json.loads(page.body)), (200, {"taken": json.loads(REACTION)}))
            writer.close()
            self.assertEqual((await ask(both.ocaml, raw[:-20])).status, 408)

    async def test_the_same_news_as_it_happens(self) -> None:
        async with stations(self) as both:
            main, night, late = await listens(both, "main"), await listens(both, "night"), await listens(both, "late")
            for one, channel in ((main, "main"), (night, "night"), (late, "late")):
                self.assertEqual(await one.next(), ("event: hello", {"channel": channel, "mode": "live"}))
            await both.say("main", "playback", "track_started")
            await both.say("night", "reaction", "reaction")
            await both.say(None, "config", "station")
            await both.say("main", "playback", "track_ended")
            heard = [(await one.next())[1]["reason"] for one in (main, main, main, night, night)]
            self.assertEqual(heard, ["track_started", "station", "track_ended", "reaction", "station"])
            self.assertEqual((await late.next())[1]["channel"], "*")
            # A channel that closes says so, and its stream ends. The others stay.
            both.settings.write_text(SETTINGS.format(trusts="false", late="false"))
            await both.say(None, "config", "station")
            self.assertEqual((await late.next())[1]["reason"], "channel_disabled")
            self.assertEqual(await late.next(), "the end")
            self.assertEqual((await main.next())[1]["reason"], "station")
            for channel in ("late", "shut", "nowhere", "No%20Name", "%ED%95%9C"):
                refused = await listens(both, channel)
                self.assertEqual(refused.ocaml.page.status, 400)
                refused.leaves()
            main.leaves()
            night.leaves()

    async def test_so_many_streams_and_no_more(self) -> None:
        async with stations(self, origin="https://radio.example.org", local=False, trusts=True) as both:
            def of(client: int) -> Headers:
                return [("CF-Connecting-IP", f"10.3.0.{client}")]
            open_ones = [await listens(both, "", of(1)) for _ in range(9)]
            self.assertEqual([one.ocaml.page.status for one in open_ones], [200] * 8 + [429])
            other = await listens(both, "main", of(2))
            self.assertEqual(other.ocaml.page.status, 200)
            # Who closes the page gives the place back, once the station notices.
            open_ones[0].leaves()
            async with asyncio.timeout(PATIENCE):
                while True:
                    await both.say(None, "playback", "tick")
                    pages = await asyncio.gather(*(ask(port, written("GET", path, [("Host", both.host)]))
                                                   for port, path in ((both.python, "/health"),
                                                                      (both.ocaml, "/test/listeners"))))
                    counts = [json.loads(page.body)["sse_subscribers"] for page in pages]
                    if counts == [8, 8]:
                        break
                    for count in counts:
                        self.assertIn(count, (8, 9))
            again = await listens(both, "main", of(1))
            self.assertEqual(again.ocaml.page.status, 200)
            for _ in range(20):
                (await listens(both, "nowhere", of(1))).leaves()
            # So often that even a channel which is not there is not looked up.
            self.assertEqual((await listens(both, "nowhere", of(1))).ocaml.page.status, 429)
            for one in (*open_ones[1:8], other, again):
                one.leaves()

    async def test_the_same_limits(self) -> None:
        with tempfile.TemporaryDirectory() as folder:
            driver = Driver(Path(folder).resolve())
            try:
                for asked in [*(visits(random.Random(seed)) for seed in range(12)), at_the_edge(), crowd()]:
                    limiter = radio_web.RateLimiter(limit=asked[0][0])
                    theirs = [limiter.allow(who, now) for _, who, now in asked]
                    self.assertEqual(driver.ask(["visits", asked]), {"ok": theirs})
                    self.assertEqual({*theirs}, {True, False})
            finally:
                driver.close()

    async def test_the_same_news_for_a_slow_listener(self) -> None:
        with tempfile.TemporaryDirectory() as folder:
            driver = Driver(Path(folder).resolve())
            try:
                # The global cap comes first. Releasing one seat does not let a full client take it.
                self.assertEqual(driver.ask(["live news", full_house()])["ok"],
                                 ["welcome"] * 256 + ["global_cap", None, "ip_cap", "welcome", "global_cap"])
                steps = [["join", 0, "main", "one"],
                         *[["say", "main", "config", str(i), {}, float(i)] for i in range(33)],
                         *[["hear", 0] for _ in range(33)], ["close"], ["hear", 0], ["join", 1, "main", "two"]]
                result = driver.ask(["live news", steps])["ok"]
                self.assertEqual([message["seq"] for message in result[34:66]], list(range(2, 34)))
                self.assertEqual(result[66:], ["quiet", None, "over", "global_cap"])
                for steps in [happenings(random.Random(seed)) for seed in range(12)]:
                    theirs = python_news(steps)
                    ours = driver.ask(["live news", steps])["ok"]
                    for number, (one, other) in enumerate(zip(ours, theirs, strict=True)):
                        self.assertEqual(one, other, (number, steps[number]))
            finally:
                driver.close()


if __name__ == "__main__":
    unittest.main()
