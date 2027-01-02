"""The OCaml station keeps the newsroom's stories as the Python station does.

As in test_radio_store_in_ocaml.py, radio-store-driver and store.py do the same
random work in a folder each, and must answer alike and leave the same rows. The
queue, the playout and the scripts are not in OCaml yet, so SQL plays them on
both sides.
"""

from __future__ import annotations

from collections.abc import Callable
from pathlib import Path
import random
import shutil
import sqlite3
import sys
import tempfile
import unittest

sys.path.insert(0, str(Path(__file__).resolve().parent))
sys.path.insert(0, str(Path(__file__).resolve().parents[1]))
sys.path.insert(0, str(Path(__file__).resolve().parents[1] / "radio"))

import test_radio_panel_in_ocaml as panel  # noqa: E402
import test_radio_signals_in_ocaml as signals  # noqa: E402
import test_radio_store_in_ocaml as records  # noqa: E402
from models import NewsroomKind, NewsroomStatus  # noqa: E402
from store_newsroom import _active_leads, latest_by_feed  # noqa: E402

FOLDERS = 24
STEPS = 260
DAWN = 1_800_000_000.0
APART = 2.0 ** -20
HOUR = 3600.0
CHANNELS = ("main", "main", "pop")
# How long an article of each feed may be used.
LASTS = {"yna": 2 * HOUR, "bbc": 2 * HOUR, "kbs": 3 * HOUR, "wired": 4 * HOUR}
PUBLISHERS = {"yna": "연합뉴스", "bbc": "BBC \"News\"", "kbs": "KBS 뉴스", "wired": "WIRED"}
PAGE = "https://news.example.org/"
WORDS = ("비가", "그쳤다", "Storm", "ends", "공항이", "다시", "열렸다", "\u3000밤", "a \"quote\"", "a\\b")

type Request = records.Request
sql = panel.sql


def source_row(source: dict | None) -> dict[str, object] | None:
    return source and {"feed": source["source_id"], "publisher": source["publisher"], "url": source["url"],
                       "published": source["published_at"], "until": source["expires_at"],
                       "verified": source["verified_at"]}


def story_row(row: dict | None) -> dict[str, object] | None:
    return row and {
        "id": row["id"], "channel": row["channel"], "kind": row["kind"], "author": row["author"], "title": row["title"],
        "body": row["body"], "spoken": row["spoken_text"], "priority": row["priority"], "state": row["status"],
        "by": row["handled_by"], "piece": row["aired_segment_id"], "created": row["created_at"],
        "updated": row["updated_at"], "source": source_row(row.get("source")), "replaces": row.get("replaces"),
        "replaced by": row.get("superseded_by")}


def lead_row(lead: dict) -> list[object]:
    source = lead.get("source", lead)
    return [lead["id"], [source["publisher"], source["expires_at"]]]


def feeds_of(value: object) -> dict[str, tuple[str, ...]] | None:
    return {str(channel): tuple(names) for channel, names in value.items()} if isinstance(value, dict) else None


def names_of(value: object) -> tuple[str, ...] | None:
    return None if value is None else tuple(signals.names(value))


class Station(signals.Station):
    """The Python store, asked as the worker, the newsroom and the playout ask it."""

    def story(self, name: str) -> dict:
        row = self.store.get_newsroom_item(name)
        if row is None:
            raise ValueError("no such story")
        return row

    def rename(self, story: str, name: str) -> None:
        self.store.db.execute("PRAGMA defer_foreign_keys = ON")
        for table, column in (("newsroom_items", "id"), ("news_sources", "item_id"),
                              ("news_feed_memberships", "item_id"), ("news_corrections", "superseded_by")):
            self.store.db.execute(f"UPDATE {table} SET {column} = ? WHERE {column} = ?", (name, story))

    def request(self, request: Request) -> object:
        store = self.store
        match request:
            case ["story", str() as name, str() as channel, str() as kind, str() as author, str() as title,
                  str() as body, spoken, int() as priority, str() as state, by, piece, float() as at]:
                with store.transaction():
                    row = store.create_newsroom_item(
                        channel=channel, kind=NewsroomKind(kind), author=author, title=title, body=body,
                        spoken_text=panel.optional(spoken), priority=priority, status=NewsroomStatus(state),
                        handled_by=panel.optional(by), aired_segment_id=panel.optional(piece), now=at)
                    self.rename(row["id"], name)
                return story_row(store.get_newsroom_item(name))
            case ["find story", str() as name]:
                return story_row(store.get_newsroom_item(name))
            case ["stories", channel, kind, state, int() as most, float() as at, taken]:
                rows = list(store._visible_news(
                    panel.optional(channel), NewsroomStatus(state) if state else None,
                    NewsroomKind(kind) if kind else None, at, feeds_of(taken)))
                return [len(rows), *(story_row(row) for row in rows[:most])]
            case ["decide", str() as name, str() as state, str() as by, piece, spoken, float() as at]:
                return store.update_newsroom_item(
                    name, status=NewsroomStatus(state), handled_by=by, aired_segment_id=panel.optional(piece),
                    spoken_text=panel.optional(spoken), now=at) is not None
            case ["read out", str() as name, str() as words, float() as at]:
                with store.transaction():
                    return store.record_news_script(name, words, at)
            case ["story of", str() as piece]:
                heard = store.bulletin_source(piece)
                return [story_row(store.segment_news(piece)), heard and list(heard.values())]
            case ["edition", str() as name]:
                row = self.story(name)
                return [store.wire_edition(row), store.news_deadline(row)]
            case ["airs", str() as piece, float() as at]:
                # As start_segment in store_segments.py.
                with store.transaction():
                    store.db.execute("UPDATE newsroom_items SET status='aired', updated_at=? "
                                     "WHERE aired_segment_id=? AND status='queued'", (at, piece))
                return None
            case ["expire bulletin", str() as piece, float() as at]:
                return store.expire_bulletin(piece, at)
            case ["recommend", str() as name, editor, float() as at, float() as start, float() as until]:
                with store.transaction():
                    return store.record_editor_pick(self.story(name), panel.optional(editor), at, start, until)
            case ["recommended", str() as channel, editor, float() as at]:
                return [list(row) for row in store.editor_picks(channel, panel.optional(editor), at)]
            case ["copies", str() as name, str() as channel, str() as url, list() as copies, float() as at,
                  bool() as on_air, bool() as complete]:
                return self.takes(name, channel, url, copies, at, on_air, complete)
            case ["follow", taken, float() as at]:
                return store.withdraw_feeds(feeds_of(taken) or {}, at)
            case ["retire", taken, float() as at]:
                feeds = feeds_of(taken)
                return store.retire_news(
                    at, sources_for=lambda channel: None if feeds is None else feeds.get(channel, ()))
            case ["leads", str() as channel, float() as at, taken, int() as most]:
                return [lead_row(lead) for lead in store.unreported_leads(channel, at, most, selected=names_of(taken))]
            case ["by deadline", str() as channel, str() as state, float() as at, taken]:
                active = _active_leads(store.db, channel, at, names_of(taken))
                rows = sorted((lead for lead in active if lead["status"] == state),
                              key=lambda lead: (lead["expires_at"], lead["id"]))
                return [lead_row(dict(lead)) for lead in rows]
            case ["by feed", str() as channel, float() as at, list() as taken]:
                return [lead_row(lead) for lead in latest_by_feed(store.db, channel, at, names_of(taken))]
            case ["waiting", str() as channel, float() as at, items]:
                return [store.pending_lead_ids(channel, at),
                        store.edition_pending(channel, None if items is None else signals.names(items), at)]
            case _:
                return super().request(request)

    def takes(self, name: str, channel: str, url: str, copies: list, at: float, on_air: bool,
              complete: bool) -> list[object]:
        """As refresh_news in news_wire.py."""
        withdrawn: list[str] = []
        articles = [{"source_id": feed, "publisher": publisher, "title": title, "url": url, "published_at": published,
                     "expires_at": until} for feed, publisher, title, published, until in copies]
        with self.store.transaction():
            fresh, disputed = self.store.accept_news_copies(
                channel, articles, at, withdraw=lambda story, _: withdrawn.append(story), complete=complete,
                on_air=on_air)
            if fresh is not None:
                self.rename(fresh, name)
        return [fresh is not None, disputed, withdrawn]


@unittest.skipUnless(shutil.which(records.PROGRAM), f"{records.PROGRAM} is not built")
class NewsInOcaml(unittest.TestCase):
    def setUp(self) -> None:
        folder = tempfile.TemporaryDirectory()
        self.addCleanup(folder.cleanup)
        self.folder = Path(folder.name).resolve()

    def test_after_expiry_only_aired_news_remembers_the_first_changed_copy(self) -> None:
        self.check_changed_copy("A new day")

    def test_after_airing_a_previous_headline_is_also_a_change(self) -> None:
        self.check_changed_copy("Original headline")

    def check_changed_copy(self, changed: str) -> None:
        ours, theirs = self.folder / "ocaml", self.folder / "python"
        work = Work(random.Random(1))
        piece, insert = work.piece("main")
        expiry = DAWN + LASTS["yna"]

        def edition(name, story, title, at, published=DAWN):
            return ["copies", name, "main", PAGE + story, [work.exact("yna", title, published)],
                    at, at < expiry, True]

        requests = [
            edition("before", "first", "Original headline", DAWN),
            edition("news", "first", "One day", DAWN),
            edition("behind", "first", "Original headline", DAWN),
            edition("unused", "other", "One day", DAWN),
            insert, ["decide", "news", "queued", "ann", piece, "읽을 말", DAWN + 1],
            ["read out", "news", "읽을 말", DAWN + 2], ["airs", piece, DAWN + 3],
            edition("lag", "first", "One  day", expiry),
            edition("late", "other", "A new day", expiry + 1),
            edition("changed", "first", changed, expiry + 2),
            edition("same", "first", changed, expiry + 2.5),
            edition("dated", "first", "One day", expiry + 3, DAWN - 1),
            ["find story", "news"], ["leads", "main", expiry + 4, None, 5],
        ]
        station = Station(theirs)
        try:
            expected = [station.answer(step) for step in requests]
            self.assertTrue(all("ok" in reply for reply in expected), expected)
            self.assertEqual(expected[2]["ok"], [False, True, []])
            self.assertEqual(expected[-5]["ok"], [False, False, []])
            self.assertEqual(expected[-4]["ok"], [False, False, []])
            self.assertEqual(expected[-2]["ok"]["state"], "aired")
            self.assertEqual(expected[-2]["ok"]["title"], "One day")
            self.assertEqual(expected[-1], {"ok": []})
            rows = station.store.db.execute("SELECT item_id, corrected_at FROM news_air_corrections")
            self.assertEqual([tuple(row) for row in rows], [("news", expiry + 2)])
        finally:
            station.store.close()
        self.assertEqual(records.ask(ours, requests), expected)
        self.assertEqual(records.rows(ours / "radio.sqlite3"), records.rows(theirs / "radio.sqlite3"))

    def test_the_same_work_leaves_the_same_stories(self) -> None:
        rng = random.Random(63_100)
        done: dict[str, int] = {}
        for folder in range(FOLDERS):
            ours, theirs = self.folder / f"ocaml-{folder}", self.folder / f"python-{folder}"
            requests, expected = Work(rng).done_by_python(theirs)
            for request, wanted, said in zip(requests, expected, records.ask(ours, requests), strict=True):
                with self.subTest(folder=folder, request=request):
                    self.assertEqual(comparable(request, said), comparable(request, wanted))
                count(done, request, wanted)
            self.assertEqual(records.rows(ours / "radio.sqlite3"), records.rows(theirs / "radio.sqlite3"), folder)
        # The comparison means something only while the work is done and finds something.
        self.assertGreater(min(done.values()), 10, done)


def comparable(request: Request, said: dict[str, object]) -> dict[str, object]:
    """Without the wording of a refusal: SQLite and Python have their own."""
    return {"refused": True} if "refused" in said else said


def count(done: dict[str, int], request: Request, wanted: dict[str, object]) -> None:
    """How often each request had each of its answers."""
    kind, said = str(request[0]), wanted.get("ok")
    if kind == "run":
        return
    if "refused" in wanted:
        kind = f"{kind}: refused"
    elif kind == "copies" and isinstance(said, list):
        kind = f"copies: {said[0]}, {said[1]}, {len(said[2])}"
    elif kind == "waiting" and isinstance(said, list):
        kind = f"waiting: {said[1]}"
    elif isinstance(said, bool):
        kind = f"{kind}: {said}"
    elif kind in ("leads", "by deadline", "by feed", "recommended"):
        kind = f"{kind}: {'some' if said else 'none'}"
    done[kind] = done.get(kind, 0) + 1


class Article:
    """What the publishers say about one address."""

    def __init__(self, url: str, title: str, published: float) -> None:
        self.url = url
        self.title = title
        self.published = published
        self.former: list[str] = []


class Work:
    """Four feeds bring articles to two channels, the desk and presenters take some, and the choice of feeds changes."""

    def __init__(self, rng: random.Random) -> None:
        self.rng = rng
        self.clock = DAWN
        self.instants = 0
        self.names = 0
        self.articles: dict[str, list[Article]] = {channel: [] for channel in CHANNELS}
        self.taken: dict[str, list[str]] = {"main": ["yna", "bbc", "kbs"], "pop": ["wired", "yna"]}
        self.station: Station | None = None

    def done_by_python(self, folder: Path) -> tuple[list[Request], list[dict[str, object]]]:
        self.station = Station(folder)
        requests: list[Request] = []
        answers: list[dict[str, object]] = []
        try:
            for _ in range(STEPS):
                self.clock += self.rng.choice((1.0, 60.0, 240.0, 420.0, -30.0))
                for request in self.step():
                    requests.append(request)
                    answers.append(self.station.answer(request))
        finally:
            self.station.store.close()
        return requests, answers

    def now(self) -> float:
        self.instants += 1
        return self.clock + self.instants * APART

    def name(self, kind: str) -> str:
        self.names += 1
        return f"{kind}-{self.names}"

    def there(self, query: str, *values: object) -> list[sqlite3.Row]:
        assert self.station is not None
        return self.station.store.db.execute(query, values).fetchall()

    def story(self, where: str = "1") -> str:
        found = self.there(f"SELECT id FROM newsroom_items WHERE {where} ORDER BY rowid DESC LIMIT 12")
        return str(self.rng.choice(found)["id"]) if found and self.rng.random() < 0.96 else "no such story"

    def headline(self) -> str:
        return " ".join(self.rng.choices(WORDS, k=self.rng.randint(2, 5))).strip()

    # -- The feeds. --

    def article(self, channel: str, published: float | None = None) -> Article:
        """Something new happened."""
        rng = self.rng
        # An address of more than 240 characters does not fit in one of the desk's lists.
        url = f"{PAGE}{self.name('page')}" + ("x" * 220 if rng.random() < 0.1 else "")
        if published is None:
            published = self.clock + rng.choice((-10.0, -900.0, -2400.0, -5400.0, 300.0))
        article = Article(url, self.headline(), published)
        self.articles[channel].append(article)
        return article

    def goes_on(self, channel: str) -> Article:
        """An address gets a new headline, seldom another date."""
        rng, known = self.rng, self.articles[channel]
        if len(known) < 3 or rng.random() < 0.12:
            return self.article(channel)
        article = rng.choice(known[-5:])
        if rng.random() < 0.15:
            article.former.append(article.title)
            article.title = self.headline()
        elif rng.random() < 0.04:
            article.published += 60.0
        return article

    def copy(self, feed: str, article: Article) -> list[object]:
        """One feed can lag behind, or write the same with other blanks."""
        rng, title, published = self.rng, article.title, article.published
        drawn = rng.random()
        if drawn < 0.06 and article.former:
            title = rng.choice(article.former)
        elif drawn < 0.10:
            title = self.headline()
        elif drawn < 0.25:
            title = title.replace(" ", rng.choice(("  ", "\u3000", "\u00a0 ")))
        if rng.random() < 0.04:
            published -= rng.choice((60.0, 3 * HOUR))
        return self.exact(feed, title, published, rng.choice((0.0, 0.0, 0.0, 0.0, 600.0)))

    def exact(self, feed: str, title: str, published: float, more: float = 0.0) -> list[object]:
        return [feed, PUBLISHERS[feed], title, published, published + LASTS[feed] + more]

    def copies(self, channel: str, article: Article, copies: list[list[object]], *, on_air: bool = True,
               complete: bool = True) -> Request:
        return ["copies", self.name("lead"), channel, article.url, copies, self.now(), on_air, complete]

    def reads(self) -> list[Request]:
        """One address in one reading of the channel's feeds."""
        rng, channel = self.rng, self.rng.choice(CHANNELS)
        article = self.goes_on(channel)
        feeds = self.taken[channel] or ["bbc"]
        copies = [self.copy(feed, article) for feed in rng.sample(feeds, rng.randint(1, len(feeds)))]
        if rng.random() < 0.02:
            copies = [[*copy[:2], "x" * 141, *copy[3:]] for copy in copies]
        return [self.copies(channel, article, copies, on_air=rng.random() < 0.85, complete=rng.random() < 0.85)]

    def lags(self) -> list[Request]:
        """After a new headline every feed that answers still has the old one. The new one can be on the air by then."""
        article = self.article("pop", self.clock - 600.0)
        old, article.title = article.title, self.headline()
        article.former.append(old)
        titles = (old, article.title, old.replace(" ", "  "), article.title)
        first, new, *late = (self.copies("pop", article, [self.exact(feed, title, article.published)])
                             for feed, title in zip(("yna", "yna", "bbc", "bbc"), titles, strict=True))
        on_the_air: Request = ["decide", new[1], "aired", "ann", None, "낭독", self.now()]
        return [first, new, *([on_the_air] if self.rng.random() < 0.5 else []), *late]

    def takes_only(self, channel: str, *feeds: str) -> dict[str, list[str]]:
        return {**self.taken, channel: list(feeds)}

    def covers(self) -> list[Request]:
        """The feed with the credit is given up, and gets it back when the other one's edition is over."""
        article = self.article("pop", self.clock + 100.0 - LASTS["yna"])
        both = [self.exact(feed, article.title, article.published) for feed in ("yna", "kbs")]
        first = self.copies("pop", article, both)
        lead = str(first[1])
        piece, queued = self.piece("pop")
        reader = [queued, ["decide", lead, "queued", "ann", piece, None, self.now()]]
        waits = reader if self.rng.random() < 0.5 else self.script("pop", lead)
        requests: list[Request] = [first, ["follow", self.takes_only("pop", "yna"), self.now()], *waits]
        self.clock += 200.0
        # At this very instant the edition is over.
        over = article.published + LASTS["yna"]
        return [*requests, ["retire", self.takes_only("pop", "yna", "kbs"), self.rng.choice((over, self.now()))],
                ["story of", piece]]

    def holds(self) -> list[Request]:
        """A new headline waits until every feed answers. Until then the credit follows the feeds, and more can join."""
        article = self.article("pop", self.clock - 600.0)
        both = [self.exact(feed, article.title, article.published) for feed in ("yna", "kbs")]
        article.title = self.headline()
        new = [self.exact(feed, article.title, article.published) for feed in ("kbs", "yna")]
        first, waits = (both, new) if self.rng.random() < 0.5 else (both[:1], new[1:])
        agreed = [self.copies("pop", article, new)] if self.rng.random() < 0.7 else []
        return [self.copies("pop", article, first), self.copies("pop", article, waits, complete=False),
                self.copies("pop", article, new, complete=False),
                ["follow", self.takes_only("pop", "yna"), self.now()], *agreed]

    def comes_too_late(self) -> list[Request]:
        """A feed whose edition is over brings a new headline with more time than it had."""
        article = self.article("pop", self.clock + 100.0 - LASTS["yna"])
        both = [self.exact(feed, article.title, article.published) for feed in ("yna", "kbs")]
        first = self.copies("pop", article, both)
        self.clock += 200.0
        article.title = self.headline()
        return [first, self.copies("pop", article, [self.exact("yna", article.title, article.published, 600.0)])]

    def disputes(self) -> list[Request]:
        """Two feeds disagree about something new, a third one joins, and then they agree or are given up."""
        article = self.article("pop", self.clock - 600.0)
        differ = [self.exact("yna", article.title, article.published), self.exact("bbc", "Another", article.published)]
        third = self.exact("kbs", article.title, article.published - self.rng.choice((0.0, 60.0)))
        agree = [self.exact(feed, article.title, article.published) for feed in ("bbc", "yna", "kbs")]
        given_up: Request = ["follow", self.takes_only("pop", *self.rng.choice((("wired",), ("kbs",)))), self.now()]
        ends = [given_up] if self.rng.random() < 0.5 else []
        return [self.copies("pop", article, differ), self.copies("pop", article, [third], complete=False), *ends,
                self.copies("pop", article, agree)]

    def follows(self) -> list[Request]:
        """The channel takes other feeds, or none."""
        rng, channel = self.rng, self.rng.choice(CHANNELS)
        self.taken[channel] = rng.sample(tuple(LASTS), rng.choice((0, 1, 2, 2, 3, 3)))
        taken = {one: feeds for one, feeds in self.taken.items() if feeds or rng.random() < 0.5}
        return [["follow", taken, self.now()]]

    def choice(self) -> dict[str, list[str]] | None:
        """Mostly what the channels take now, seldom settings that nobody could read."""
        drawn = self.rng.random()
        if drawn < 0.15:
            return None
        if drawn < 0.3:
            return {"main": self.rng.sample(tuple(LASTS), 2)}
        return {channel: list(feeds) for channel, feeds in self.taken.items()}

    def sets_back(self) -> list[Request]:
        """The clock goes back to before two articles of one instant."""
        both = [self.article("pop", self.clock - 5.0) for _ in range(2)]
        reads = [self.copies("pop", article, [self.exact("bbc", article.title, article.published)]) for article in both]
        now = self.now()
        looks: list[Request] = [[*question, taken] for taken in (["bbc"], None) for at in (now, now - 20.0)
                                for question in (["by deadline", "pop", "pending", at],)]
        return [*reads, *looks, ["waiting", "pop", now - 20.0, None]]

    # -- The desk and the presenters. --

    def piece(self, channel: str) -> tuple[str, Request]:
        name = self.name("piece")
        values = (name, channel, "voice", "queued", "ann", "a title", 30.0, self.now())
        return name, ["run", "INSERT INTO segments(id, channel, kind, status, speaker, title, duration, created_at) "
                             f"VALUES({', '.join(map(sql, values))})"]

    def writes(self) -> list[Request]:
        """Somebody at the station writes a story. Some of them are for the air at once."""
        rng, channel = self.rng, self.rng.choice(CHANNELS)
        state = rng.choice(("pending", "pending", "approved", "queued", "aired"))
        piece, queued = self.piece(channel)
        kind = rng.choice(("bulletin", "bulletin", "spot", "pitch", "schedule_note"))
        on_air = state in ("queued", "aired")
        story: Request = [
            "story", self.name("story"), channel, kind, "ann", self.headline(), "본문", rng.choice((None, "", "낭독할 말")),
            rng.randint(1, 5), state, "ben" if on_air else None, piece if on_air else None, self.now()]
        if rng.random() < 0.1:
            place, wrong = rng.choice(((2, "No Slug"), (4, "two words"), (5, " "), (5, "x" * 141), (6, "a\nb"),
                                       (7, "x" * 481)))
            story[place] = wrong
        return [queued, story] if on_air else [story]

    def decides(self) -> list[Request]:
        rng, name = self.rng, self.story("status IN ('pending', 'approved')" if self.rng.random() < 0.85 else "1")
        found = self.there("SELECT channel FROM newsroom_items WHERE id = ?", name)
        channel = found[0]["channel"] if found else "main"
        match rng.choice(("approved", "approved", "approved", "dismissed", "queued", "queued", "read", "script")):
            case "queued":
                piece, queued = self.piece(channel)
                return [queued, ["decide", name, "queued", "ann", piece, rng.choice((None, "낭독")), self.now()],
                        ["read out", name, "읽을 말", self.now()], ["story of", piece]]
            case "read":
                piece, queued = self.piece(channel)
                return [queued, ["decide", name, "aired", "ann", piece, "낭독", self.now()], ["story of", piece]]
            case "script":
                return self.script(channel, name)
            case state:
                return [["decide", name, state, "ben", None, None, self.now()]]

    def script(self, channel: str, story: str) -> list[Request]:
        """A reviewed script for the story waits in the queue under the name of the publisher."""
        piece, queued = self.piece(channel)
        name = self.name("script")
        copy = f'{{"text": "말", "newsroom": {{"id": "{story}"}}}}'
        return [queued,
                ["run", "INSERT INTO radio_scripts(script_id, channel, author, programme, context_json, revision, "
                        f"state, voice_segment_id) VALUES({sql(name)}, {sql(channel)}, 'ann', 'p', '{{}}', 2, 'queued', "
                        f"{sql(piece)})"],
                ["run", "INSERT INTO radio_script_versions(script_id, revision, copy_json, submitted_at) "
                        f"VALUES({sql(name)}, 2, {sql(copy)}, {self.now()!r})"]]

    def plays(self) -> list[Request]:
        found = self.there("SELECT id FROM segments WHERE status = 'queued' ORDER BY rowid DESC LIMIT 6")
        name = str(self.rng.choice(found)["id"]) if found else "no such piece"
        if self.rng.random() < 0.25:
            return [["expire bulletin", name, self.now()], ["story of", name]]
        now = self.now()
        return [["run", "UPDATE segments SET status = 'finished' WHERE status = 'playing' AND channel = "
                        f"(SELECT channel FROM segments WHERE id = {sql(name)})"],
                ["run", f"UPDATE segments SET status = 'playing', started_at = {now!r} WHERE id = {sql(name)}"],
                ["airs", name, now], ["story of", name]]

    def recommends(self) -> list[Request]:
        rng, name = self.rng, self.story("status IN ('pending', 'approved') AND author = 'station-wire'")
        now = self.now()
        start = now + rng.choice((0.0, 0.0, -60.0, 1200.0))
        recommend: Request = ["recommend", name, rng.choice((None, "ed", "ed", "eve")), now, start,
                              start + rng.choice((600.0, 1800.0, 1800.0, 5400.0, 5400.0, 0.0))]
        approve: Request = ["decide", name, "approved", "ed", None, None, now]
        return [approve, recommend] if rng.random() < 0.8 else [recommend]

    def looks(self) -> list[Request]:
        rng, channel, now = self.rng, self.rng.choice(CHANNELS), self.now()
        taken = self.choice()
        names = None if taken is None else taken.get(channel, [])
        items = [row["id"] for row in self.there("SELECT id FROM newsroom_items ORDER BY rowid DESC LIMIT 12")
                 if rng.random() < 0.2]
        state = rng.choice((None, "pending", "pending", "approved", "queued", "aired", "dismissed", "expired"))
        return [["stories", rng.choice((None, channel)), rng.choice((None, None, "bulletin", "pitch")), state,
                 rng.choice((3, 100)), now, taken],
                ["leads", channel, now, names, rng.choice((1, 3, 100))],
                ["by deadline", channel, rng.choice(("pending", "approved")), now, names],
                ["by feed", channel, now, names or []], ["waiting", channel, now, rng.choice((None, items))],
                ["recommended", channel, rng.choice((None, "ed", "eve")), now],
                ["find story", self.story()], ["edition", self.story()]]

    def retires(self) -> list[Request]:
        return [["retire", self.choice(), self.now()]]

    def step(self) -> list[Request]:
        kinds: tuple[tuple[int, Callable[[], list[Request]]], ...] = (
            (40, self.reads), (3, self.follows), (6, self.writes), (12, self.decides), (6, self.plays),
            (5, self.recommends), (14, self.looks), (5, self.retires), (1, self.lags), (1, self.covers),
            (1, self.holds), (1, self.comes_too_late), (1, self.disputes),
            (1, self.sets_back))
        return self.rng.choices([requests for _, requests in kinds], [weight for weight, _ in kinds])[0]()


if __name__ == "__main__":
    unittest.main()
