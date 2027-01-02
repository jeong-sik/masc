"""The station asks for reports and other resources.

A server on this computer stands in for the weather service, the traffic centre,
the publishers and the music services. It answers whole, in pieces, too much, with
another status, half, or not at all. The expected bulletins and publisher pages
come from the fixture data. The Python search client also uses this server.
"""

from __future__ import annotations

from collections import Counter
import contextlib
from dataclasses import dataclass, field, replace
from email.utils import formatdate
from functools import partial
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer
import json
import os
from pathlib import Path
import random
import shutil
import sqlite3
import sys
import tempfile
import threading
import unittest
from unittest import mock
from urllib.request import ProxyHandler, Request as WebRequest, build_opener
from xml.etree import ElementTree

sys.path.insert(0, str(Path(__file__).resolve().parent))
sys.path.insert(0, str(Path(__file__).resolve().parents[1]))
sys.path.insert(0, str(Path(__file__).resolve().parents[1] / "radio"))

import news_wire  # noqa: E402
import search  # noqa: E402
import traffic  # noqa: E402
import weather_desk  # noqa: E402
import test_radio_feeds_in_ocaml as feeds  # noqa: E402
import test_radio_reports_in_ocaml as reports  # noqa: E402
import test_radio_store_in_ocaml as records  # noqa: E402

STEPS = 200
KIB = 1024
# The most that is read of a page.
MOST = {"weather": reports.PAGE_BYTES, "traffic": reports.TRAFFIC_BYTES,
        "articles": feeds.PUBLISHER_BYTES, "summary": feeds.PUBLISHER_BYTES, "search": 512 * KIB}
SOURCES = {"weather": (reports.URL, None), "traffic": (reports.TRAFFIC["source"], "no-cache")}
# Nobody waits for a page that never comes as long as a station does.
IMPATIENT = 1 / 40
LONG = 20.0
STATION = "MASC-Radio/1.0 (+https://github.com/jeong-sik/masc)"
SEARCHES = ("https://itunes.apple.com/search?term=IU%20%ED%8C%94%EB%A0%88%ED%8A%B8&media=music&country=KR",
            "https://www.youtube.com/oembed?url=https%3A%2F%2Fwww.youtube.com%2Fwatch%3Fv%3DpaletteIU_1&format=json",
            "https://open.spotify.com/oembed?url=https%3A%2F%2Fopen.spotify.com%2Ftrack%2F7abc")

type Json = dict[str, object] | list[object] | str | float | None


@dataclass(slots=True)
class Page:
    """What the server says to a request, and how."""

    body: bytes
    status: int = 200
    headers: dict[str, str] = field(default_factory=dict)
    manner: str = "whole"
    report: dict[str, object] | None = None
    summary: str | None = None


@dataclass(frozen=True, slots=True)
class Step:
    question: list[object]
    page: Page

    @property
    def patience(self) -> float:
        return IMPATIENT if self.page.manner in ("never", "never the rest") else 1.0


@dataclass(frozen=True, slots=True)
class Asked:
    by: str
    step: int
    method: str
    address: str
    headers: dict[str, str]
    body: bytes


class Everybody(ThreadingHTTPServer):
    """Answers a request for /<who asks>/<step>/<host>/<path> with the page of that step."""

    daemon_threads = True

    def __init__(self, pages: list[Page]):
        super().__init__(("127.0.0.1", 0), partial(Answer))
        self.pages = pages
        self.asked: list[Asked] = []
        self.over = threading.Event()

    def here(self, who: str, step: int) -> str:
        # Both clients put the original destination in the path of this loopback URL.
        return f"http://127.0.0.1:{self.server_port}/{who}/{step}"

    def handle_error(self, request: object, client_address: object) -> None:
        """Some do not wait for the end of an answer."""


class Answer(BaseHTTPRequestHandler):
    protocol_version = "HTTP/1.1"
    server: Everybody

    def log_message(self, format: str, *args: object) -> None:
        pass

    def do_GET(self) -> None:
        who, step, address = self.path[1:].split("/", 2)
        body = self.rfile.read(int(self.headers.get("Content-Length") or 0))
        self.server.asked.append(Asked(who, int(step), self.command, address, dict(self.headers), body))
        page = self.server.pages[int(step)]
        if page.manner == "never":
            self.wait()
            return
        self.send_response_only(page.status)
        for name, value in page.headers.items():
            self.send_header(name, value)
        match page.manner:
            case "in pieces":
                self.send_header("Transfer-Encoding", "chunked")
                self.end_headers()
                size = max(1, len(page.body) // 5)
                for start in range(0, len(page.body), size):
                    piece = page.body[start:start + size]
                    self.wfile.write(b"%x\r\n%b\r\n" % (len(piece), piece))
                self.wfile.write(b"0\r\n\r\n")
            case "until the end":
                self.send_header("Connection", "close")
                self.end_headers()
                self.wfile.write(page.body)
                self.close_connection = True
            case "half" | "never the rest":
                self.send_header("Content-Length", str(len(page.body)))
                self.end_headers()
                self.wfile.write(page.body[:len(page.body) // 2])
                self.wfile.flush()
                if page.manner == "never the rest":
                    self.wait()
                self.close_connection = True
            case _:
                if page.status != 204:
                    self.send_header("Content-Length", str(len(page.body)))
                self.end_headers()
                self.wfile.write(page.body)

    do_POST = do_GET

    def wait(self) -> None:
        self.server.over.wait(LONG)
        self.close_connection = True


def question_and_page(rng: random.Random) -> tuple[list[object], Page]:
    match rng.choice(tuple(MOST)):
        case "weather":
            (_, text, now, _), expected = reports.weather(rng)
            assert isinstance(text, str)
            report = expected.get("ok")
            # An HTTP request asks for the present observation only.
            weather = {k: v for k, v in report.items() if k != "holds"} if isinstance(report, dict) else None
            return ["weather", now], Page(text.encode(), headers={"Content-Type": "text/html; charset=utf-8"}, report=weather)
        case "traffic":
            road = reports.roads(rng)
            kind, valid = rng.choice((("application/json", True), ("application/json", True),
                                      ("application/json;charset=UTF-8", True), ("Application/JSON ; charset=utf-8", True),
                                      ("text/html", False), ("application/json-seq", False)))
            date = rng.choice(("Date", "date"))
            headers = {date: road.date, "Age": road.age, "Content-Type": kind}
            for name in ("Age", "Content-Type", date):
                if rng.random() < 0.06:
                    headers.pop(name, None)
            supplied = valid and "Content-Type" in headers and date in headers and ("Age" not in headers or road.age_ok)
            return ["traffic", road.now], Page(road.body.encode(), headers=headers, report=road.report if supplied else None)
        case "articles":
            _, key, text = feeds.feed_text(rng)
            assert isinstance(text, str)
            return ["articles", key], Page(text.encode(), headers={"Content-Type": "application/rss+xml"})
        case "summary":
            article = feeds.page(rng)
            asked = article.address
            if rng.random() < 0.15:
                asked = feeds.spoiled_address(rng, news_wire.FEEDS[article.key].publisher, asked)
            page = Page(article.text.encode(), headers={"Content-Type": "text/html"}, summary=article.summary(asked))
            return ["summary", article.key, asked, article.headline], page
        case _:
            found = {"title": rng.choice(("팔레트", "밤편지")), "results": rng.sample(range(1_000), rng.randint(0, 9))}
            return (["search", rng.choice(SEARCHES), {}, None],
                    Page(json.dumps(found, ensure_ascii=False).encode(), headers={"Content-Type": "text/javascript"}))


def sized(page: Page, size: int) -> None:
    """Blanks at the end say nothing."""
    page.body += b" " * (size - len(page.body))


def spoil(rng: random.Random, kind: str, page: Page) -> None:
    match rng.randrange(8):
        case 0:
            page.manner = "never"
        case 1:
            page.manner = "never the rest"
        case 2:
            page.manner = "half"
        case 3:
            page.status = rng.choice((201, 204, 206, 400, 404, 429, 500, 503))
            if page.status == 204:
                page.body = b""
        case 4:
            page.status = rng.choice((301, 302, 303, 307, 308))
            page.headers["Location"] = "/elsewhere/0/example.com/"
        case 5:
            page.body = page.body.decode().encode("euc-kr", errors="replace")
            if kind == "weather":  # Traffic samples are ASCII in either encoding.
                page.report = None
        case 6:
            page.body = b""
            page.report = None
        case _:
            sized(page, MOST[kind] + 1)
            page.manner = rng.choice(("whole", "in pieces", "until the end"))


def steps(rng: random.Random) -> list[Step]:
    made: list[Step] = []
    for _ in range(STEPS):
        question, page = question_and_page(rng)
        page.manner = rng.choice(("whole", "whole", "in pieces", "until the end"))
        chance = rng.random()
        if chance < 0.35:
            spoil(rng, str(question[0]), page)
        elif chance < 0.45:
            sized(page, MOST[str(question[0])])
        made.append(Step(question, page))
    return made


def edges(step: Step) -> list[tuple[bool, Step]]:
    """An answer that is taken, almost changed: whether it still is, and the step."""
    kind = str(step.question[0])
    most = MOST[kind]

    def with_page(*, size: int, manner: str = "whole", **headers: str) -> Step:
        page = replace(step.page, manner=manner, headers=step.page.headers | headers)
        sized(page, size)
        return Step(step.question, page)

    size = len(step.page.body)
    found = [(True, with_page(size=most)), (False, with_page(size=most + 1)),
             (False, with_page(size=most + 1, manner="in pieces"))]
    if kind != "search":
        # The half that comes has all the words. addons/radio does not notice that in a search.
        found.append((False, with_page(size=2 * size + 1, manner="half")))
    if kind == "traffic":
        found += [(True, with_page(size=size, Age=str(reports.MAX_AGE))),
                  (False, with_page(size=size, Age=str(reports.MAX_AGE + 1)))]
        for omitted, usable in (("age", True), ("date", False), ("content-type", False)):
            kept = {name: value for name, value in step.page.headers.items() if name.lower() != omitted}
            found.append((usable, Step(step.question, replace(step.page, headers=kept))))
    return found


def expected_search(server: Everybody, number: int, address: str, patience: float) -> object:
    """Only search still uses urllib. Disable ambient proxies and refuse redirects."""
    opener = build_opener(ProxyHandler({}), search._NoRedirectHandler())

    def opened(request: WebRequest, *, timeout: float) -> object:
        if request.full_url != address or address not in SEARCHES:
            raise AssertionError("Unexpected search destination")
        request.full_url = server.here("python", number) + "/" + address.removeprefix("https://")
        return opener.open(request, timeout=timeout * patience)

    with mock.patch.object(search, "_NO_REDIRECT_OPENER", mock.Mock(open=opened)):
        return search._http_get_json_sync(address)


def publisher_address(question: list[object]) -> str | None:
    """An unsupported article URL must be refused before contacting the server."""
    match question:
        case ["articles", str() as key]:
            return news_wire.FEEDS[key].url
        case ["summary", str() as key, str() as address, _]:
            return address if news_wire.FEEDS[key].article.fullmatch(address) else None
        case _:
            raise AssertionError(f"not a publisher question: {question}")


def expected_reply(server: Everybody, number: int, step: Step) -> object:
    kind, page = str(step.question[0]), step.page
    if kind == "search":
        return expected_search(server, number, str(step.question[1]), step.patience)
    if (page.status != 200 or page.manner not in ("whole", "in pieces", "until the end")
            or not page.body or len(page.body) > MOST[kind]):
        return None
    if kind in SOURCES:
        return page.report
    if publisher_address(step.question) is None:
        return None
    try:
        if kind == "articles":
            return feeds.expected_articles(str(step.question[1]), page.body)
        page.body.decode("utf-8-sig")
        return page.summary
    except (ValueError, TypeError, ElementTree.ParseError):
        return None


def replies_by_ocaml(folder: Path, server: Everybody, made: list[Step]) -> list[dict]:
    [answer] = records.ask(folder, [["ask others", [
        [server.here("ocaml", number), step.patience, step.question] for number, step in enumerate(made)]]])
    said = answer["ok"]
    assert isinstance(said, list)
    return said


def said_by_ocaml(folder: Path, server: Everybody, made: list[Step]) -> list[object]:
    said = replies_by_ocaml(folder, server, made)
    return [usable(step, reply.get("ok")) for step, reply in zip(made, said, strict=True)]


def usable(step: Step, answer: object) -> object:
    match step.question, answer:
        case ["weather", now], dict():
            # The sender and parser run the same fetch command as the station.
            # Check the full reply before comparing the independent observations.
            weather_desk._report(answer, now)
            return {k: answer[k] for k in ("observed", "expires", "readings", "national", "closing", "local")}
        case ["traffic", _], dict():
            traffic._report(answer)
            return {k: answer[k] for k in ("checked", "city", "centre", "words")}
        case ["search", *_], [200, str() as letters]:
            # Each letter is a byte. Radio_search reads the answer, which has a test of its own.
            # It takes no answer that is not UTF-8. addons/radio replaces the bytes that are not.
            with contextlib.suppress(ValueError):
                return json.loads(letters.encode("latin-1").decode(errors="replace"))
            return None
        case ["search", *_], _:
            return None
        case _:
            return answer


def program(folder: Path, name: str, text: str, mode: int = 0o700) -> str:
    file = folder / name
    file.write_text(f"#!/bin/sh\n{text}\n")
    file.chmod(mode)
    return str(file)


@unittest.skipUnless(shutil.which(records.PROGRAM), f"{records.PROGRAM} is not built")
class OutsideInOcaml(unittest.TestCase):
    def folder(self) -> Path:
        folder = tempfile.TemporaryDirectory()
        self.addCleanup(folder.cleanup)
        return Path(folder.name).resolve()

    def everybody(self, pages: list[Page]) -> Everybody:
        server = Everybody(pages)
        threading.Thread(target=server.serve_forever, kwargs={"poll_interval": 0.05}, daemon=True).start()
        for end in (server.server_close, server.shutdown, server.over.set):
            self.addCleanup(end)
        return server

    def test_one_stalled_resolver_keeps_every_other_completed_edition(self) -> None:
        deadline = float(feeds.SOURCES["edition_timeout_seconds"])
        late = float(feeds.SOURCES["reader_timeout_seconds"]) + 10
        empty = "<rss><channel></channel></rss>"
        item = ("<rss><channel><item><link>https://mediahub.seoul.go.kr/archives/1234</link>"
                "<title>오늘의 소식</title><pubDate>Wed, 02 Dec 2026 00:00:00 GMT</pubDate>"
                "</item></channel></rss>")
        selected = list(news_wire.FEEDS)
        stalled = news_wire.FEEDS["khan-world"].publisher
        rows = [[key, late if news_wire.FEEDS[key].publisher == stalled else 1.0,
                 item if key == "seoul" else empty] for key in selected]
        first, second, third = records.ask(self.folder() / "state", [
            ["news deadline", rows],
            ["news deadline", [["seoul", 1.0, item], ["seoul-culture", 2.0, "<rss"]]],
            ["news deadline", [["seoul", deadline, item], ["seoul-culture", deadline - 0.5, empty]]],
        ])
        edition = feeds.expected_articles("seoul", item.encode())
        self.assertEqual(len(edition), 1)
        self.assertEqual(first["ok"], [True, deadline, [
            [key, None if delay == late else feeds.expected_articles(key, body.encode())]
            for key, delay, body in rows
        ]])
        self.assertEqual(second["ok"], [False, 2.0, [["seoul", edition], ["seoul-culture", None]]])
        self.assertEqual(third["ok"], [True, deadline, [["seoul", None], ["seoul-culture", []]]])

    def test_a_blocked_resolver_cannot_extend_the_article_deadline(self) -> None:
        limit = float(feeds.SOURCES["request_timeout_seconds"])
        calls = [["article deadline", seconds] for seconds in (limit / 2, limit, 2 * limit)]
        fast, edge, late = records.ask(self.folder() / "state", calls)
        self.assertEqual(fast["ok"], [limit / 2, "confirmed"])
        self.assertEqual(edge["ok"], [limit, None])
        self.assertEqual(late["ok"], [limit, None])

    def test_an_over_budget_head_never_publishes_partial_metadata(self) -> None:
        from fed_program import BulletinError
        from radio_fixture import observed_preview

        url, title = "https://mediahub.seoul.go.kr/archives/42", "Friday"
        head = (f'<!doctype html><html><head><meta property="og:url" content="{url}">'
                f'<meta property="og:title" content="{title}">'
                '<meta property="og:description" content="Morning edition">').encode()
        tail = b"</head></html>"
        def inspect(extra):
            return observed_preview(head + extra + tail, title, url, "seoul")

        self.assertEqual(inspect(b"")["summary"], "Morning edition")
        for markup in (b'<meta name="a" name="b">' * (feeds.SOURCES["max_html_errors"] + 1),
                       b"<template>" + b"<section>" * 110 + b"</section>" * 110 + b"</template>",
                       b"<template>" + b"<b class=q>a<p>" * 2048 + b"</template>"):
            with self.subTest(size=len(markup)), self.assertRaisesRegex(BulletinError, "article_unavailable"):
                inspect(markup)
        self.assertEqual(inspect(b"<template>template text</template>")["summary"], "Morning edition")

    def test_only_the_requested_publisher_page_can_supply_the_preview(self) -> None:
        key, title = "seoul", "주말 음악회"
        url = feeds.PREFIX[news_wire.FEEDS[key].publisher] + "1234"
        question = ["summary", key, url, title]

        def article(description: str) -> bytes:
            return (f'<html><head><meta property="og:url" content="{url}">'
                    f'<meta property="og:title" content="{title}">'
                    '<template><meta property="og:description" content="다른 기사"></template>'
                    f'{description}</head><body><meta property="og:description" content="본문 광고">'
                    '</body></html>').encode()

        claim = '<meta property="og:description" content="피아노  &amp; 기타">'
        same = '<meta property="og:description" content="피아노 &amp; 기타">'
        other = '<meta property="og:description" content="다른 일정">'
        good = article(claim + same)
        made = [
            Step(["summary", key, url + "?next=1", title], Page(good)),
            Step(["summary", key, url + "0", title], Page(good)),
            Step(question, Page(good, status=302, headers={"Location": "/redirect/0/elsewhere"})),
            Step(question, Page(good + b"<!--\xff-->")),
            Step(question, Page(article(claim + other))),
            Step(question, Page(article(""))),
            Step(question, Page(good, manner="in pieces")),
        ]
        server = self.everybody([step.page for step in made])
        *refused, last = replies_by_ocaml(self.folder(), server, made)
        self.assertEqual(len(refused), len(made) - 1)
        for reply in refused:
            self.assertEqual(set(reply), {"refused"})
            self.assertIsInstance(reply["refused"], str)
        self.assertEqual(last, {"ok": "피아노 & 기타"})
        # No fetch for the query string, no redirect and one GET for each admitted address.
        self.assertEqual([(r.by, r.step, r.method, r.address, r.body) for r in server.asked],
                         [("ocaml", i, "GET", str(step.question[2]).removeprefix("https://"), b"")
                          for i, step in enumerate(made[1:], 1)])

    def test_weather_rejects_invalid_utf8_in_the_http_body_before_markup_recovery(self) -> None:
        stamp, text = reports.january("2027.1.2.9:00")
        rows = text.encode()
        # These bytes go over HTTP, outside the JSON requests to the driver.
        pages = [Page(rows + b"<!--\xff-->"), Page(rows)]
        steps = [Step(["weather", stamp], page) for page in pages]
        server = self.everybody(pages)
        bad, reply = replies_by_ocaml(self.folder(), server, steps)
        self.assertEqual(bad, {"refused": "weather_encoding"})
        good = usable(steps[1], reply["ok"])
        self.assertEqual({row["id"] for row in good["readings"]}, set(reports.POINTS))

    def test_fetch_distinguishes_transport_status_mime_and_expired_reports(self) -> None:
        stamp, _ = reports.january("2027.1.2.9:00")
        stamp = float(stamp)
        headers = {"Date": formatdate(stamp, usegmt=True), "Content-Type": "application/json"}
        body = b'{"rows":[{"val1":"27.1","val2":"16.8","trfClsCd1":"1","trfClsCd2":"2"}]}'
        pages = [
            Page(b"private upstream message", status=503),
            Page(b"private redirect", status=302, headers={"Location": "/private"}),
            Page(body, headers={"Content-Type": "text/html"}),
            Page(body, headers={**headers, "Age": str(reports.MAX_AGE + 1)}),
            Page(b"private invalid document", headers=headers),
            Page(body, headers=headers),
        ]
        server = self.everybody(pages)
        steps = [Step(["weather" if number == 0 else "traffic", stamp], page)
                 for number, page in enumerate(pages)]
        *failures, good = replies_by_ocaml(self.folder(), server, steps)
        self.assertEqual(failures, [{"refused": reason} for reason in
                                   ("weather_status", "traffic_status", "traffic_content_type",
                                    "traffic_freshness", "traffic_observation")])
        report = traffic._report(good["ok"])
        self.assertEqual((report.checked, report.city, report.centre), (stamp, 271, 168))
        self.assertEqual([request.step for request in server.asked], list(range(len(pages))))

    def test_the_same_answers_are_taken(self) -> None:
        made = steps(random.Random(71_000))
        server = self.everybody([step.page for step in made])
        expected = [expected_reply(server, number, step) for number, step in enumerate(made)]
        for kind, most in MOST.items():
            taken = next(step for step, wanted in zip(made, expected)
                         if step.question[0] == kind and wanted is not None and len(step.page.body) < most // 2)
            for still, step in edges(taken):
                server.pages.append(step.page)
                if kind in SOURCES:
                    expected.append(taken.page.report if still else None)
                else:
                    expected.append(expected_reply(server, len(made), step))
                    self.assertEqual(expected[-1] is not None, still, step.question)
                made.append(step)
        said = replies_by_ocaml(self.folder(), server, made)
        done: Counter[str] = Counter()
        for number, (step, wanted, reply) in enumerate(zip(made, expected, said, strict=True)):
            answer = usable(step, reply.get("ok"))
            done[f"{step.question[0]}: {'nothing' if wanted is None else 'taken'}"] += 1
            with self.subTest(step=number, question=step.question, status=step.page.status, manner=step.page.manner,
                              size=len(step.page.body)):
                self.assertEqual(answer, wanted, reply.get("refused"))
                python, ocaml = ([(one.method, one.address, one.headers.get("Cache-Control"), one.body)
                                  for one in server.asked if (one.by, one.step) == (who, number)]
                                 for who in ("python", "ocaml"))
                if step.patience < 1 and (not ocaml or step.question[0] == "search"):
                    # The time may be over before anything was sent.
                    continue
                if step.question[0] in SOURCES:
                    url, cache = SOURCES[step.question[0]]
                    self.assertEqual(ocaml, [("GET", url.removeprefix("https://"), cache, b"")])
                elif step.question[0] in ("articles", "summary"):
                    url = publisher_address(step.question)
                    self.assertEqual(ocaml, [] if url is None else [("GET", url.removeprefix("https://"), None, b"")])
                else:
                    self.assertEqual(ocaml, python)
        self.assertTrue(all(one.by in ("python", "ocaml") for one in server.asked))
        self.assertEqual(len(done), 2 * len(MOST), done)
        self.assertGreater(min(done.values()), 5, done)
        self.assertEqual({one.headers["User-Agent"] for one in server.asked if one.by == "ocaml"}, {STATION})

    def test_oversized_covers_are_remembered_but_unanswered_requests_are_retried(self) -> None:
        jpeg = b"\xff\xd8\xff picture"
        exact = jpeg.ljust(400 * KIB, b"x")
        large = jpeg.ljust(MOST["search"] + 1, b"x")
        # First HTTP response, whether a later lookup must ask again, final picture size.
        cases = [
            (Page(exact), False, len(exact)),
            (Page(exact + b"x"), False, None),
            (Page(large), False, None),
            (Page(large, manner="in pieces"), False, None),
            (Page(large, status=404), False, None),
            (Page(large, status=503, manner="in pieces"), True, len(jpeg)),
            (Page(jpeg, manner="half"), True, len(jpeg)),
        ]
        folder = self.folder()
        made: list[Step] = []
        videos = [f"cover{n:06d}" for n in range(len(cases))]
        for video, (page, _, _) in zip(videos, cases, strict=True):
            made.append(Step(["cover", str(folder), 1000.0, video], page))
            made.append(Step(["cover", str(folder), 1061.0, video], Page(jpeg)))
        # Metadata still has its own, larger limit. Its overflow is a failed request.
        metadata = b"{}".ljust(MOST["search"])
        made.extend(Step(["metadata", SEARCHES[0]], Page(data)) for data in (metadata, metadata + b"x"))
        server = self.everybody([step.page for step in made])
        *replies, complete, overflow = replies_by_ocaml(folder, server, made)
        self.assertEqual(complete, {"ok": [200, len(metadata)]})
        self.assertEqual(set(overflow), {"refused"})

        shelf = (folder / "song-notes.sqlite3").as_uri() + "?mode=ro"
        with contextlib.closing(sqlite3.connect(shelf, uri=True)) as db:
            covers = {key: json.loads(body) for key, body in db.execute("SELECT key,body FROM answers")}
            sizes = dict(db.execute("SELECT key,length(body) FROM pictures"))
        self.assertEqual(set(sizes), {key for key in covers.values() if key is not None})
        for request in server.asked:
            self.assertEqual((request.method, request.headers.get("User-Agent"), request.body), ("GET", STATION, b""))
            self.assertNotIn("authorization", {name.lower() for name in request.headers})
        requests = Counter(request.step for request in server.asked)
        for n, (video, (page, retry, size)) in enumerate(zip(videos, cases, strict=True)):
            with self.subTest(status=page.status, manner=page.manner, size=len(page.body)):
                index = 2 * n
                first, later = (reply["ok"] for reply in replies[index:index + 2])
                self.assertEqual(set(first), {"unanswered"} if retry else {"valid_until"})
                self.assertEqual(set(later), {"valid_until"})
                self.assertEqual((requests[index], requests[index + 1]), (1, int(retry)))
                if not retry:
                    self.assertEqual(first, later)
                key = covers[f"cover:{video}"]
                if size is None:
                    self.assertIsNone(key)
                else:
                    self.assertEqual(sizes[key], size)

    def test_a_login_is_sent_as_a_form(self) -> None:
        server = self.everybody([Page(b'{"access_token": "abc"}')])
        login = {"Authorization": "Basic b25lOnR3bw==", "Content-Type": "application/x-www-form-urlencoded"}
        form = "grant_type=client_credentials"
        question: list[object] = ["search", "https://accounts.spotify.com/api/token", login, form]
        said = said_by_ocaml(self.folder(), server, [Step(question, server.pages[0])])
        self.assertEqual(said, [{"access_token": "abc"}])
        [asked] = server.asked
        self.assertEqual((asked.method, asked.address, asked.body),
                         ("POST", "accounts.spotify.com/api/token", form.encode()))
        self.assertEqual({name: asked.headers[name] for name in login}, login)

    def test_a_program_has_so_much_time_and_room(self) -> None:
        folder = self.folder()
        started = folder / "started"
        programs: list[tuple[str, list[object], float, str | None]] = [
            (program(folder, "says", "printf '%s\\n' \"$@\""), ["--", "아이유 팔레트", "a  b", "$HOME"], LONG,
             "--\n아이유 팔레트\na  b\n$HOME\n"),
            (program(folder, "asks", "cat; echo 'nothing more' >&2; echo done"), [], LONG, "done\n"),
            (program(folder, "fails", "echo half; exit 3"), [], LONG, None),
            (program(folder, "dies", "echo half; kill -9 $$"), [], LONG, None),
            (program(folder, "waits", f"echo half; echo $$ > '{started}'; exec sleep {LONG:.0f}"), [], 1.0, None),
            (program(folder, "never-ends", "exec yes"), [], LONG, None),
            (program(folder, "writes-too-much", "exec head -c 17000000 /dev/zero"), [], LONG, None),
            (program(folder, "not-a-program", "echo done", 0o600), [], LONG, None),
            (str(folder / "missing"), [], LONG, None),
        ]
        said = records.ask(folder / "state", [["run", *asked] for *asked, _ in programs])
        for (path, _, _, wanted), answer in zip(programs, said, strict=True):
            with self.subTest(Path(path).name, answer=answer.get("refused")):
                self.assertEqual(answer.get("ok"), wanted)
        with self.assertRaises(ProcessLookupError):
            os.kill(int(started.read_text()), 0)


if __name__ == "__main__":
    unittest.main()
