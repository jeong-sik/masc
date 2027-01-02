"""The OCaml station's news desk asks and tells the same as the Python station's.

Both live through a few days of the same station, as in
test_radio_presenters_in_ocaml. Publishers bring articles, correct them and
sometimes do not answer, while the operator changes the feeds, the programme and
the news editor. radio-store-driver and news_loop of news_wire.py must ask at
the same time and leave the same leads and alerts, and both must judge an alert
the same when its turn comes. Python asks deliver_signal of signal_delivery.py.
"""

from __future__ import annotations

import asyncio
from collections.abc import Callable, Iterator
from contextlib import closing, contextmanager
import copy
from dataclasses import dataclass
from datetime import datetime, timedelta, timezone
from functools import partial
import html
import json
from pathlib import Path
import random
import re
import shutil
import sqlite3
import sys
import tempfile
import unittest
from unittest import mock
from xml.etree import ElementTree

sys.path.insert(0, str(Path(__file__).resolve().parent))
sys.path.insert(0, str(Path(__file__).resolve().parents[1]))
sys.path.insert(0, str(Path(__file__).resolve().parents[1] / "radio"))

from models import SignalKind, binding_id, identity  # noqa: E402
import news_wire  # noqa: E402
from test_radio_feeds_in_ocaml import expected_articles  # noqa: E402
from news_wire import DC_DATE, FEEDS, PublisherPreviews  # noqa: E402
import test_radio_presenters_in_ocaml as presenters  # noqa: E402
import test_radio_store_in_ocaml as records  # noqa: E402
from test_radio_briefs_in_ocaml import Driver  # noqa: E402
import signal_delivery  # noqa: E402

type Fields = dict[str, object]
type Answers = dict[str, str | None]

FOLDERS = 10
STEPS = 70
PAGE_ROUNDS = 40
HOUR = 3600.0
KST = timezone(timedelta(hours=9))
EDITORS = ("ed-a", "ed-b")
# Two feeds of one publisher share articles.
TAKEN = ("yonhap-politics", "yonhap-world", "seoul", "seoul-culture", "khan-world", "donga-world")
HEADLINES = ("눈 오는 날의 음악회", "Concert update", "AT&T, 새 요금제", "값 3% ↑", "한 해의 마지막")
BROKEN = "{"


# -- The publishers. --

@dataclass
class Article:
    publisher: str
    address: str
    # What each feed says about it: the headline and the date.
    said: dict[str, tuple[str, datetime]]


def new_address(rng: random.Random, publisher: str) -> str:
    def digits(count: int) -> str:
        return "".join(rng.choices("0123456789", k=count))

    return {"seoul": f"https://mediahub.seoul.go.kr/archives/{digits(7)}",
            "yonhap": f"https://www.yna.co.kr/view/AKR{digits(17)}",
            "khan": f"https://www.khan.co.kr/article/{digits(15)}",
            "donga": f"https://www.donga.com/news/Inter/article/all/{digits(8)}/{digits(9)}/1"}[publisher]


def rss(key: str, articles: list[Article]) -> str:
    feed = FEEDS[key]
    items = []
    for article in articles:
        if said := article.said.get(key):
            headline, at = said
            date = f"<dc:date>{at.isoformat()}</dc:date>" if feed.date_field == DC_DATE else (
                f"<pubDate>{at.strftime('%a, %d %b %Y %H:%M:%S %z')}</pubDate>")
            link = html.escape(article.address + feed.rss_suffix)
            items.append(f"<item><title>{html.escape(headline)}</title><link>{link}</link>{date}</item>")
    return ('<rss version="2.0" xmlns:dc="http://purl.org/dc/elements/1.1/"><channel><title>뉴스</title>'
            + "".join(items) + "</channel></rss>")


MORNING_NEWS: Answers = {"seoul": rss("seoul", [Article("seoul", "https://mediahub.seoul.go.kr/archives/2012345", {
    "seoul": (HEADLINES[0], datetime.fromtimestamp(presenters.MORNING_AT - 60, KST))})])}


class Publishers:
    def __init__(self, rng: random.Random) -> None:
        self.rng = rng
        self.articles: list[Article] = []
        self.numbers = 0

    def headline(self) -> str:
        self.numbers += 1
        return f"{self.rng.choice(HEADLINES)} {self.numbers}"

    def write(self, now: float) -> None:
        publisher = self.rng.choice(sorted({FEEDS[key].publisher for key in TAKEN}))
        own = [key for key in TAKEN if FEEDS[key].publisher == publisher]
        # Some come late, and some are dated in advance.
        ago = self.rng.choice((0.0, 60.0, 600.0, HOUR, 5 * HOUR, 23.9 * HOUR, 25 * HOUR, -900.0))
        at = datetime.fromtimestamp(int(now - ago), KST)
        said = (self.headline(), at)
        feeds = self.rng.sample(own, self.rng.randint(1, len(own)))
        self.articles.append(Article(publisher, new_address(self.rng, publisher), {key: said for key in feeds}))
        if len(feeds) > 1 and self.rng.random() < 0.3:
            self.articles[-1].said[feeds[0]] = (self.headline(), at)

    def correct(self) -> None:
        if not self.articles:
            return
        article = self.rng.choice(self.articles[-12:])
        headline, at = self.rng.choice(sorted(article.said.values()))
        if self.rng.random() < 0.7:
            headline = self.headline()
        if self.rng.random() < 0.3:
            at += timedelta(seconds=self.rng.choice((-HOUR, 60, 600)))
        own = [key for key in TAKEN if FEEDS[key].publisher == article.publisher]
        both = self.rng.random() < 0.7
        for key in own if both else [self.rng.choice(own)]:
            article.said[key] = (headline, at)

    def answers(self) -> Answers:
        def answer(key: str) -> str | None:
            chance = self.rng.random()
            if chance < 0.08:
                return None
            return "<rss" if chance < 0.1 else rss(key, self.articles)

        return {key: answer(key) for key in TAKEN}


# -- Both stations. --

class Desk:
    """The Python station's desk. Its loop goes on for one round at a time."""

    def __init__(self, python: presenters.Python, home: Path) -> None:
        self.python, self.home = python, home
        self.air = python.air
        self.answers: Answers = {}
        self.asked: list[str] = []
        self.later: tuple[object, ...] | None = None
        self.woken = False
        self.withdrawn: list[str] = []
        self.task: asyncio.Task[None] | None = None
        self.paused: asyncio.Queue[float] = asyncio.Queue()
        self.goes_on = asyncio.Event()
        # A missing program cannot issue an outbound request if a later
        # change disconnects the reference reader from the station loop.
        self.air.news_program = str(home / "no-network-reader")
        python.store.register_signal_listener(self.wake)
        self.air.scripts.dismiss_newsroom = lambda story, _: self.withdrawn.append(story)

    def wake(self) -> None:
        self.woken = True

    async def read(self, program: str, keys: list[str]) -> Fields:
        # Compare station decisions against the independent RSS reference.
        # Neither station in this comparison should call a publisher.
        if not self.asked and self.later is not None:
            self.meanwhile(*self.later)
        self.asked.extend(keys)
        result = {}
        for key in keys:
            text = self.answers[key]
            if text is None:
                result[key] = None
                continue
            try:
                rows = expected_articles(key, text.encode())
            except (ValueError, ElementTree.ParseError):
                result[key] = None
            else:
                result[key] = [dict(url=url, title=title, published_at=published, expires_at=expires)
                               for url, title, published, expires in rows]
        return result

    def meanwhile(self, station: object, at: float, feeds: str | None, mode: str | None) -> None:
        self.python.config.station = station
        self.python.now = at
        if feeds is not None:
            (self.home / news_wire.CONFIG).write_text(feeds, encoding="utf-8")
        if mode is not None:
            self.python.store.set_meta("mode", mode)

    async def rest(self, seconds: float) -> None:
        self.paused.put_nowait(seconds)
        await self.goes_on.wait()
        self.goes_on.clear()

    async def one_round(self) -> float:
        if self.task is None:
            self.task = asyncio.create_task(news_wire.news_loop(self.air, self.home, read=self.read))
        else:
            self.goes_on.set()
        return await self.paused.get()

    def look(self, answers: Answers, later: tuple[object, ...] | None) -> Fields:
        self.answers, self.later = answers, later
        self.asked, self.withdrawn, self.woken = [], [], False
        with mock.patch.object(news_wire.asyncio, "sleep", self.rest):
            pause = self.python.loop.run(self.one_round())
        return {"config_error": self.air.news_config_error,
                "asked": sorted(self.asked), "pause": pause, "woken": self.woken, "withdrawn": self.withdrawn,
                "checks": {ch.id: self.check(ch.id) for ch in self.python.config.station.channels}}

    def check(self, channel: str) -> list[object] | None:
        found = self.air.news_updates.get(channel)
        return found and [found[name] for name in ("checked_at", "available", "unavailable", "new_items", "conflicts")]

    def alert(self, signal: dict[str, object]) -> list[bool]:
        self.woken = False
        with mock.patch.object(signal_delivery, "_deliver_one_signal", new_callable=mock.AsyncMock) as sent:
            self.python.loop.run(signal_delivery.deliver_signal(self.air, self.home, 0, "radio", signal))
        return [sent.await_count > 0, self.woken]


class Days(presenters.Days):
    """What happens at the station, and what its news desk makes of it."""

    def __init__(self, test: unittest.TestCase, rng: random.Random, folder: Path, now: float,
                 document: partial[Fields]) -> None:
        self.editor: str | None = EDITORS[0]
        super().__init__(test, rng, folder, now, lambda: self.edited(document()))
        self.homes = {side: folder / f"{side}-settings" for side in ("ocaml", "python")}
        for home in self.homes.values():
            home.mkdir(mode=0o700)
        self.feeds: dict[str, list[str]] = {}
        self.takes(self.some_feeds())
        self.outputs: list[str] = []
        self.wires()
        self.publishers = Publishers(rng)
        self.desk = Desk(self.python, self.homes["python"])

    # -- The operator. --

    def edited(self, document: Fields) -> Fields:
        people = document["participants"]
        assert isinstance(people, dict)
        people["newsroom"] = list(EDITORS)
        people.pop("news_editor", None)
        if self.editor:
            people["news_editor"] = self.editor
        return document

    def change(self) -> None:
        local = datetime.fromtimestamp(self.now, self.python.config.station.tz())
        self.put(self.edited(presenters.changed(self.rng, self.document, local.hour)))

    def other_editor(self) -> None:
        self.editor = self.rng.choice((*EDITORS, None))
        self.put(self.edited(copy.deepcopy(self.document)))

    def some_feeds(self) -> dict[str, list[str]]:
        channels = self.rng.sample(("main", "late", "talk", "loop"), self.rng.randint(1, 3))
        return {channel: self.rng.sample(TAKEN, self.rng.randint(1, 4)) for channel in channels}

    def written(self) -> str:
        """Mostly the same channels with a few other feeds, seldom a file that nobody can read."""
        if self.rng.random() < 0.25:
            return BROKEN
        if self.feeds and self.rng.random() < 0.7:
            channel = self.rng.choice(sorted(self.feeds))
            self.feeds = {**self.feeds, channel: self.rng.sample(TAKEN, self.rng.randint(1, 4))}
        else:
            self.feeds = self.some_feeds()
        return json.dumps({"version": 1, "channels": self.feeds})

    def takes(self, feeds: dict[str, list[str]]) -> None:
        self.feeds = feeds
        self.settle(json.dumps({"version": 1, "channels": feeds}))

    def settle(self, text: str) -> None:
        for home in self.homes.values():
            path = home / news_wire.CONFIG
            path.write_text(text, encoding="utf-8")
            path.chmod(0o600)

    def other_feeds(self) -> None:
        self.settle(self.written())

    def wires(self) -> None:
        """Somebody without an output hears of news over the shared one, but an editor does not."""
        mics = [binding_id("mic", who) for who in presenters.EVERYBODY if self.rng.random() < 0.9]
        desks = [binding_id("desk", who) for who in EDITORS if self.rng.random() < 0.85]
        self.outputs = [] if self.rng.random() < 0.05 else [*mics, *desks]
        self.python.air.wired_outputs = set(self.outputs)

    def plays(self, mode: str) -> None:
        self.shift_request(["run", f"INSERT INTO meta(key, value) VALUES('mode', '{mode}') "
                                   "ON CONFLICT(key) DO UPDATE SET value = excluded.value"])

    # -- The desk. --

    def later(self) -> tuple[tuple[object, ...] | None, list[object] | None]:
        """What changes while the publishers are asked, for each side."""
        if self.rng.random() > 0.15:
            return None, None
        self.now += self.rng.choice((0.0, 0.25, 8.0))
        match self.rng.randrange(4):
            case 0:
                feeds, mode = self.written(), None
            case 1:
                feeds, mode = None, "off"
            case 2:
                self.change()
                feeds, mode = None, None
            case _:
                feeds, mode = None, None
        return ((self.python.config.station, self.now, feeds, mode), [str(self.file), self.now, feeds, mode])

    def looks(self, calm: Answers | None = None) -> Fields:
        """With answers to give, nothing else happens meanwhile."""
        python, at, answers = self.python, self.now, calm or self.publishers.answers()
        python.now = at
        station, file = python.config.station, self.file.read_text(encoding="utf-8")
        now = self.file.with_name("now.toml")
        now.write_text(file, encoding="utf-8")
        now.chmod(0o600)
        there, here = self.later() if calm is None else (None, None)
        settings = str(self.homes["ocaml"] / news_wire.CONFIG)
        request = ["the desk looks", settings, str(now), self.outputs, at, answers, here]
        python.config.station = station
        wanted = self.desk.look(answers, there)
        said = self.ocaml.ask(request)["ok"]
        if there and not wanted["asked"]:
            # Nobody was asked, so nothing happened meanwhile. Now it does, on both sides.
            changed, _, feeds, mode = there
            python.config.station = changed
            if feeds is not None:
                self.settle(str(feeds))
            if mode is not None:
                self.plays(str(mode))
        python.now = self.now
        self.test.assertEqual(self.named("ocaml", said), self.named("python", wanted), request[2:])
        return wanted

    def signals(self) -> list[dict[str, object]]:
        return [dict(row) for row in self.python.store.db.execute("SELECT * FROM signals ORDER BY rowid")]

    def judged(self, number: int, *, current: bool = True) -> str:
        """What becomes of an alert when its turn comes."""
        before = self.signals()
        python, signal = self.python, before[number]
        python.now = self.now
        python.config.last_error = None if current else "broken"
        settings = str(self.homes["ocaml"] / news_wire.CONFIG)
        said = self.ocaml.ask(["an alert", settings, str(self.file), current, self.outputs, self.now, number])["ok"]
        wanted = self.desk.alert(signal)
        python.config.last_error = None
        payload = json.loads(str(signal["payload_json"]))
        self.test.assertEqual(said, wanted, payload)
        after = self.signals()
        if wanted[0]:
            came = "goes"
        elif after[number]["terminal_error"] is None:
            came = "waits"
        elif len(after) > len(before) or self.forgotten(signal, payload):
            came = "passes on"
        else:
            came = "stops"
        return came

    def forgotten(self, signal: dict[str, object], payload: Fields) -> bool:
        """Whether this alert was for the desk that the records do not name any more."""
        return (payload.get("reason") == "news_review"
                and self.python.store.get_meta(f"news_desk:{payload['channel']}") == ""
                and self.python.store.edition_pending(payload["channel"], payload["items"], self.now))

    # -- What the desk and the playout do with the leads. --

    def decides(self) -> None:
        stories = self.python.store.db.execute("SELECT count(*) FROM newsroom_items").fetchone()[0]
        if not stories:
            return
        story = f"(SELECT id FROM newsroom_items ORDER BY rowid LIMIT 1 OFFSET {self.rng.randrange(stories)})"
        state = self.rng.choice(("approved", "dismissed", "aired", "queued"))
        piece = "NULL"
        if state == "queued":
            self.pieces += 1
            piece = f"'news-{self.pieces}'"
            self.shift_request(["run", "INSERT INTO segments(id, channel, kind, status, duration, created_at) "
                                       f"VALUES({piece}, 'main', 'voice', 'queued', 30.0, {self.now})"])
        self.shift_request(["run", f"UPDATE newsroom_items SET status='{state}', aired_segment_id={piece} "
                                   f"WHERE id={story} AND status IN ('pending', 'approved')"])

    def arrives(self, number: int) -> None:
        """An alert reaches its Keeper."""
        self.shift_request(["run", f"UPDATE signals SET delivered_at={self.now}, receipt_id='receipt' WHERE id="
                                   f"(SELECT id FROM signals ORDER BY rowid LIMIT 1 OFFSET {number})"])

    def step(self) -> None:
        self.now += self.rng.choice((1.0, 15.0, 15.0, 15.0, 60.0, 400.0, 901.0, 901.0, 1800.0, HOUR, 4 * HOUR))
        for happens, chance in ((self.change, 0.15), (self.other_editor, 0.1), (self.other_feeds, 0.12),
                                (self.wires, 0.12), (self.decides, 0.3), (self.book, 0.2), (self.move, 0.15),
                                (self.publishers.correct, 0.5)):
            if self.rng.random() < chance:
                happens()
        for _ in range(self.rng.randint(0, 3)):
            self.publishers.write(self.now)
        self.plays(self.rng.choice(("live",) * 14 + ("rehearsal", "off")))
        self.looks()
        if self.python.store.mode() != "live":
            return
        waiting = [number for number, row in enumerate(self.signals())
                   if row["delivered_at"] is None and row["terminal_error"] is None]
        for number in self.rng.sample(waiting, min(len(waiting), self.rng.randint(0, 3))):
            if self.judged(number) == "goes" and self.rng.random() < 0.5:
                self.arrives(number)

    # -- The records. --

    def db(self, side: str) -> sqlite3.Connection:
        db = sqlite3.connect(self.file.parent / side / "radio.sqlite3")
        db.row_factory = sqlite3.Row
        return db

    def names(self, db: sqlite3.Connection) -> dict[str, str]:
        """A number for each random id, and for each that is made of one."""
        names: dict[str, str] = {}
        for table, name in (("newsroom_items", "story"), ("signals", "signal"), ("shifts", "shift")):
            for number, (one,) in enumerate(db.execute(f"SELECT id FROM {table} ORDER BY rowid")):
                names[one] = f"{name} {number}"
        return names

    def named(self, side: str, said: object) -> object:
        db = self.db(side)
        try:
            return renamed(self.names(db), said)
        finally:
            db.close()

    def leads(self, side: str) -> dict[str, list[object]]:
        """Everything that the desk writes."""
        db = self.db(side)
        try:
            names = self.names(db)
            tables = ("newsroom_items", "news_sources", "news_feed_memberships", "news_corrections",
                      "news_air_corrections", "news_initial_conflicts", "meta", "segments")
            found: dict[str, list[object]] = {
                table: sorted((renamed(names, dict(row)) for row in db.execute(f"SELECT * FROM {table}")), key=repr)
                for table in tables}
            found["signals"] = [self.signal(names, dict(row)) for row in db.execute(
                "SELECT * FROM signals ORDER BY rowid")]
            return found
        finally:
            db.close()

    def signal(self, names: dict[str, str], row: Fields) -> Fields:
        payload = json.loads(str(row.pop("payload_json")))
        items, channel = payload["items"], payload["channel"]
        if payload["source"] == "wire":
            # The first item names a new alert. An alert that is passed on is named after the one before.
            editions = [items[0], *(one for one, name in names.items() if name.startswith("signal"))]
            keys = [f"wire:{channel}:{edition}" for edition in editions]
        else:
            editions = [payload["edition"]]
            keys = [f"{payload['reason']}:{channel}:{payload['edition']}"]
            if items is not None:
                self.test.assertEqual(payload.pop("edition"), identity(items))
                self.test.assertEqual(items, sorted(items))
                payload["items"] = sorted(names[item] for item in items)
        ids = [self.python.store._signal_id(row["binding"], SignalKind(row["kind"]), key) for key in keys]
        named = names.get(str(editions[ids.index(row["id"])]))
        return {**row, "id": None, "named after": named, "payload": renamed(names, payload)}


def renamed(names: dict[str, str], said: object) -> object:
    match said:
        case dict():
            return {name: renamed(names, value) for name, value in said.items()}
        case list() | tuple():
            return [renamed(names, value) for value in said]
        case str():
            return re.sub(r"[0-9a-f]{64}", lambda found: names.get(found[0], found[0]), said)
        case _:
            return said


# -- Pages of articles. --

class Pages:
    """The Python station's previews. A page stays open until the test says what is on it."""

    def __init__(self) -> None:
        self.open: list[tuple[str, asyncio.Future[str | None], asyncio.Task]] = []
        self.opened = asyncio.Event()
        self.editions: dict[str, tuple[str, datetime]] = {}

    async def read(self, url: str) -> bytes:
        task = asyncio.current_task()
        assert task is not None
        # Capture the requested edition before waiting. A correction can
        # open another reader at this address while the page is in flight.
        headline, published = self.editions[url]
        page = (url, asyncio.get_running_loop().create_future(), task)
        self.open.append(page)
        self.opened.set()
        try:
            text = await page[1]
        finally:
            self.open = [other for other in self.open if other is not page]
        if text is None:
            raise ValueError("the page is gone")
        return (f'<head><meta property="og:url" content="{html.escape(url)}">'
                f'<meta property="og:title" content="{html.escape(headline)}">'
                f'<meta property="article:published_time" content="{published.isoformat()}">'
                f'<meta property="og:description" content="{html.escape(text)}"></head>').encode()

    async def answers(self, steps: list[list[object]]) -> list[object]:
        previews = PublisherPreviews()
        answers: list[object] = []
        for step in steps:
            before = {task for _, task in previews.jobs.values()}
            self.opened = asyncio.Event()
            said: object = None
            match step:
                case ["look", [feed, url, published, until, title, replaces], float() as now]:
                    assert isinstance(url, str) and isinstance(title, str) and isinstance(published, float)
                    stamp = datetime.fromtimestamp(published, timezone.utc)
                    self.editions[url] = (title, stamp)
                    source = {"source_id": feed, "url": url, "published_at": published, "expires_at": until}
                    item = {"title": title, "source": source, **({"replaces": replaces} if replaces else {})}
                    ready, preview = previews.lookup(item, now)
                    if preview is not None:
                        assert preview.published == stamp, (preview, step)
                    said = "checking" if not ready else "unavailable" if preview is None else [preview.summary]
                case ["answer", str() as url, text]:
                    if page := next((page for page in self.open if page[0] == url), None):
                        page[1].set_result(text if isinstance(text, str) else None)
                        await page[2]
                case ["tidy", float() as now]:
                    previews.retire(now)
            after = {task for _, task in previews.jobs.values()}
            # Retired readers have left. A lookup creates at most one new reader.
            await asyncio.gather(*(before - after), return_exceptions=True)
            for task in after - before:
                # Invalid sources finish before they can open a page.
                task.add_done_callback(lambda _, opened=self.opened: opened.set())
                await self.opened.wait()
            answers.append([said, sorted(url for url, _, _ in self.open)])
        await previews.close()
        return answers


async def at_once[**P, T](work: Callable[P, T], *given: P.args, **named: P.kwargs) -> T:
    """Without a thread, so that nobody has to wait for one."""
    return work(*given, **named)


def page_steps(rng: random.Random) -> list[list[object]]:
    now = 1_800_000_000.0
    articles: list[list[object]] = []
    for _ in range(7):
        publisher = rng.choice(("seoul", "yonhap", "khan"))
        feed = {"seoul": "seoul", "yonhap": "yonhap-world", "khan": "khan-world"}[publisher]
        published = now - rng.choice((0.0, 600.0))
        articles.append([feed, new_address(rng, publisher), published, now + rng.choice((400.0, 2000.0, 90_000.0)),
                         rng.choice(HEADLINES), None])
    # The same page for another channel, corrected articles, and pages that nobody may read.
    twin, other_words, other_date, no_article, no_feed = (list(article) for article in articles[:5])
    twin[4] = str(twin[4]).replace(" ", "  ")
    other_words[4] = f"{other_words[4]} (수정)"
    other_date[2] = now - 5.0
    no_article[1] = f"{no_article[1]}?page=2"
    no_feed[0] = "times"
    again = [*articles[5][:5], "an earlier story"]
    everything = [*articles, twin, other_words, other_date, no_article, no_feed, again]
    steps: list[list[object]] = []
    for _ in range(40):
        now += rng.choice((0.0, 1.0, 30.0, 200.0, 500.0))
        one = rng.choice(everything)
        steps.append(["look", one, now])
        if rng.random() < 0.5:
            steps.append(["answer", one[1], rng.choice(("요약", "요약", None))])
            now += rng.choice((0.0, 1.0, 300.0, 850.0))
            steps.append(["look", rng.choice((one, one, *(other for other in everything if other[1] == one[1]))), now])
        if rng.random() < 0.1:
            steps.append(["tidy", now])
    return steps


@unittest.skipUnless(shutil.which(records.PROGRAM), f"{records.PROGRAM} is not built")
class NewsroomInOcaml(unittest.TestCase):
    def test_the_same_days_bring_the_same_news(self) -> None:
        for number in range(FOLDERS):
            rng = random.Random(66_000 + number)
            zone, start = rng.choice(presenters.STARTS)
            with tempfile.TemporaryDirectory() as folder, self.subTest(folder=number):
                days = Days(self, rng, Path(folder).resolve(),
                            start.timestamp() + rng.randrange(24 * presenters.HOUR),
                            partial(presenters.station, rng, zone))
                try:
                    for _ in range(STEPS):
                        days.step()
                finally:
                    days.close()
                leads = days.leads("python")
                self.assertEqual(days.leads("ocaml"), leads)

    @contextmanager
    def station(self, channel: str, now: float) -> Iterator[Days]:
        """A station where only the test makes something happen."""
        with tempfile.TemporaryDirectory() as folder:
            days = Days(self, random.Random(67_000), Path(folder).resolve(), now,
                        partial(copy.deepcopy, presenters.MORNING))
            try:
                days.takes({channel: ["seoul"]})
                days.outputs = [binding_id("mic", "ann"), *(binding_id("desk", editor) for editor in EDITORS)]
                days.python.air.wired_outputs = set(days.outputs)
                yield days
            finally:
                days.close()

    @contextmanager
    def quiet(self, channel: str, now: float) -> Iterator[Days]:
        with self.station(channel, now) as days:
            yield days
            self.assertEqual(days.leads("ocaml"), days.leads("python"))

    def test_broken_settings_keep_leads_but_an_empty_selection_withdraws_them(self) -> None:
        with self.quiet("main", presenters.MORNING_AT) as days:
            days.looks(MORNING_NEWS)
            days.settle(BROKEN)
            paused = days.looks(MORNING_NEWS)
            self.assertIs(paused["config_error"], True)
            self.assertEqual(paused["asked"], [])
            self.assertEqual([days.judged(i) for i in (0, 1)], ["waits", "waits"])
            days.takes({"main": ["seoul"]})
            days.now += 20
            self.assertIs(days.looks(MORNING_NEWS)["config_error"], False)
            self.assertEqual([days.judged(i) for i in (0, 1)], ["goes", "goes"])
            days.takes({})
            cleared = days.looks(MORNING_NEWS)
            self.assertIs(cleared["config_error"], False)
            self.assertEqual(cleared["asked"], [])
            self.assertEqual([days.judged(i) for i in (0, 1)], ["stops", "stops"])

    def decide(self, days: Days, number: int) -> dict[str, object]:
        settings = str(days.homes["ocaml"] / news_wire.CONFIG)
        return days.ocaml.ask(["an alert", settings, str(days.file), True, days.outputs, days.now, number])

    def test_a_bad_letter_leaves_room_for_the_next_one(self) -> None:
        with self.station("main", presenters.MORNING_AT) as days:
            days.looks(MORNING_NEWS)
            with closing(days.db("ocaml")) as db:
                for number, key, value in ((0, "items", []), (0, "items", ["one", None]),
                                           (0, "channel", None), (0, "slot_start", "bad"),
                                           (1, "reason", "unknown"), (1, "source", "unknown"),
                                           (1, "recipient", ""), (1, "items", None)):
                    with self.subTest(number=number, key=key, value=value):
                        row = db.execute("SELECT * FROM signals ORDER BY rowid LIMIT 1 OFFSET ?", (number,)).fetchone()
                        bad = {**json.loads(row["payload_json"]), key: value}
                        with db:
                            db.execute("UPDATE signals SET payload_json = ? WHERE id = ?", (json.dumps(bad), row["id"]))
                        answer = self.decide(days, number)
                        self.assertIn(row["id"], answer["refused"])
                        self.assertIn(key, answer["refused"])
                        self.assertEqual(days.ocaml.ask(["desk warnings"])["ok"], [answer["refused"]])
                        due = days.ocaml.ask(["due", [], True, 1, days.now])["ok"]
                        self.assertEqual(len(due), 1)
                        self.assertNotEqual(due[0]["id"], row["id"])
                        saved = db.execute("SELECT * FROM signals WHERE id = ?", (row["id"],)).fetchone()
                        self.assertGreater(saved["next_attempt_at"], days.now)
                        self.assertEqual(saved["attempts"], row["attempts"])
                        self.assertIsNone(saved["terminal_error"])
                        self.assertIsNone(saved["delivered_at"])
                        with db:
                            db.execute("UPDATE signals SET payload_json = ? WHERE id = ?", (row["payload_json"], row["id"]))
                        days.now = saved["next_attempt_at"]
                        self.assertEqual(self.decide(days, number)["ok"], [True, False])

    def test_a_deferred_letter_reports_the_same_fault_once_until_repair(self) -> None:
        with self.station("main", presenters.MORNING_AT) as days:
            days.looks(MORNING_NEWS)
            with closing(days.db("ocaml")) as db:
                row = db.execute("SELECT * FROM signals ORDER BY rowid LIMIT 1").fetchone()
                good = row["payload_json"]
                bad = json.dumps({**json.loads(good), "items": []})
                for payload, warn in ((bad, True), (bad, False), (good, False), (bad, True)):
                    with db:
                        db.execute("UPDATE signals SET payload_json = ? WHERE id = ?", (payload, row["id"]))
                    answer = self.decide(days, 0)
                    if payload == good:
                        self.assertEqual(answer["ok"], [True, False])
                    else:
                        self.assertIn(row["id"], answer["refused"])
                        current = db.execute("SELECT * FROM signals WHERE id = ?", (row["id"],)).fetchone()
                        self.assertEqual(current["attempts"], row["attempts"])
                        self.assertGreater(current["next_attempt_at"], days.now)
                        days.now = current["next_attempt_at"]
                    self.assertEqual(days.ocaml.ask(["desk warnings"])["ok"], [answer["refused"]] if warn else [])

    def test_a_restart_holds_news_until_the_feeds_are_known(self) -> None:
        with self.station("main", presenters.MORNING_AT) as days:
            days.looks(MORNING_NEWS)
            days.ocaml.close()
            days.ocaml = Driver(days.file.parent / "ocaml")
            for i in (0, 1):
                self.assertEqual(self.decide(days, i)["ok"], [False, False])
            with closing(days.db("ocaml")) as db:
                rows = list(db.execute("SELECT next_attempt_at, terminal_error FROM signals"))
            self.assertEqual(len(rows), 2)
            for until, terminal in rows:
                self.assertIsNone(terminal)
                self.assertGreater(until, days.now)
            days.now = max(row[0] for row in rows)
            days.ocaml.ask(["the desk looks", str(days.homes["ocaml"] / news_wire.CONFIG), str(days.file),
                            days.outputs, days.now, MORNING_NEWS, None])["ok"]
            for i in (0, 1):
                self.assertEqual(self.decide(days, i)["ok"], [True, False])

    def test_old_wire_alerts_cover_pending_news_but_other_desks_keep_their_letters(self) -> None:
        with self.station("main", presenters.MORNING_AT) as days:
            days.looks(MORNING_NEWS)
            with closing(days.db("ocaml")) as db:
                first = db.execute("SELECT * FROM signals ORDER BY rowid LIMIT 1").fetchone()
                old = json.loads(first["payload_json"])
                del old["items"]
                for payload, decision in ((old, True), ({**old, "items": None}, True),
                                          ({"source": "music"}, "check with owner"),
                                          ({"item_id": "one"}, "check with owner"),
                                          *(({"source": "editorial", "reason": reason}, "check with owner")
                                            for reason in ("calendar_review", "music_research", "day_plan"))):
                    with db:
                        db.execute("UPDATE signals SET payload_json = ? WHERE id = ?", (json.dumps(payload), first["id"]))
                    self.assertEqual(self.decide(days, 0)["ok"], [decision, False])
                with db:
                    db.execute("UPDATE signals SET payload_json = ? WHERE id = ?", (first["payload_json"], first["id"]))
            days.plays("off")
            for i in (0, 1):
                self.assertEqual(self.decide(days, i)["ok"], [False, False])
            with closing(days.db("ocaml")) as db:
                self.assertEqual([row[0] for row in db.execute("SELECT terminal_error FROM signals")],
                                 ["superseded", "superseded"])

    def test_one_raising_feed_does_not_discard_the_other_feed(self) -> None:
        with self.station("main", presenters.MORNING_AT) as days:
            days.takes({"main": ["seoul", "khan-world"]})
            answer = days.ocaml.ask(["the desk looks", str(days.homes["ocaml"] / news_wire.CONFIG), str(days.file),
                                     days.outputs, days.now, {**MORNING_NEWS, "khan-world": False}, None])["ok"]
            _, answered, silent, fresh, _ = answer["checks"]["main"]
            self.assertEqual((answered, silent, fresh), (["seoul"], ["khan-world"], 1))
            [warning] = days.ocaml.ask(["desk warnings"])["ok"]
            self.assertIn("khan-world", warning)
            self.assertNotIn("failure injected", warning)
            self.assertEqual(self.decide(days, 0)["ok"], [True, False])
            with closing(days.db("ocaml")) as db:
                self.assertEqual(db.execute("SELECT count(*) FROM newsroom_items").fetchone()[0], 1)

    def test_an_alert_waits_while_nobody_knows_who_edits(self) -> None:
        with self.quiet("main", presenters.MORNING_AT) as days:
            days.looks(MORNING_NEWS)
            self.assertEqual([days.judged(number, current=False) for number in (0, 1)], ["goes", "waits"])
            self.assertEqual([days.judged(number) for number in (0, 1)], ["goes", "goes"])

    def test_an_editor_who_comes_back_gets_everything(self) -> None:
        with self.quiet("main", presenters.MORNING_AT) as days:
            before = copy.deepcopy(days.document)
            days.looks(MORNING_NEWS)
            presenters.late_reads_a_book(days.document, "main")
            for editor, document, came in ((EDITORS[1], days.document, ["waits", "passes on"]),
                                           (EDITORS[0], before, ["goes", "goes"])):
                days.now += 20
                days.editor = editor
                days.put(days.edited(copy.deepcopy(document)))
                days.looks(MORNING_NEWS)
                self.assertEqual([days.judged(number) for number in (0, 1)], came)

    def test_a_silent_feed_is_told_anew_every_day(self) -> None:
        midnight = presenters.MORNING_AT + 14 * HOUR + 50 * 60
        with self.quiet("loop", midnight - 120) as days:
            days.looks({"seoul": None})
            days.now = midnight + 60
            days.looks({"seoul": None})
            self.assertEqual(days.judged(0), "stops")
            days.now += 900
            days.looks({"seoul": None})
            self.assertEqual(days.judged(1), "goes")

    def test_the_same_pages_are_read_once(self) -> None:
        with tempfile.TemporaryDirectory() as folder:
            driver = Driver(Path(folder).resolve())
            try:
                for number in range(PAGE_ROUNDS):
                    steps = page_steps(random.Random(68_000 + number))
                    pages = Pages()
                    with (mock.patch.object(news_wire, "_publisher_bytes", pages.read),
                          mock.patch.object(news_wire.asyncio, "to_thread", at_once)):
                        wanted = asyncio.run(pages.answers(steps))
                    said = driver.ask(["pages", steps])["ok"]
                    for step, ours, theirs in zip(steps, said, wanted, strict=True):
                        self.assertEqual(ours, theirs, (number, step))
            finally:
                driver.close()


if __name__ == "__main__":
    unittest.main()
