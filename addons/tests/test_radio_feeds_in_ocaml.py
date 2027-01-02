"""Check the station's feed reader against independent XML and date readers.

Generate publisher feeds, article pages and channel selections from a fixed
seed. Each document can contain both usable and damaged entries.
"""

from __future__ import annotations

from collections import Counter
from collections.abc import Mapping
from dataclasses import dataclass
from datetime import UTC, datetime, timedelta, timezone
from email.utils import format_datetime, parsedate_to_datetime
import html
import json
from pathlib import Path
import random
import shutil
import sys
import tempfile
import tomllib
import unittest
from xml.etree import ElementTree

sys.path.insert(0, str(Path(__file__).resolve().parent))
sys.path.insert(0, str(Path(__file__).resolve().parents[1]))
sys.path.insert(0, str(Path(__file__).resolve().parents[1] / "radio"))

import news_wire  # noqa: E402
import test_radio_store_in_ocaml as records  # noqa: E402
from models import plain  # noqa: E402
from news_wire import DC_DATE, FEEDS  # noqa: E402
from radio_fixture import parse_feed  # noqa: E402

CATALOG = (Path(__file__).resolve().parents[1] / "radio" / "news-sources.toml").read_text(encoding="utf-8")
SOURCES = tomllib.loads(CATALOG)
PREFIX = {row["id"]: row["article_prefix"] for row in SOURCES["publishers"]}
PUBLISHER_BYTES = 2 * 1024 * 1024
FEED_TEXTS = 300
PAGES = 400
SETTINGS = 200
KST = timezone(timedelta(hours=9))
HEADLINES = ("눈 오는 날의 음악회", "Concert update", "'매력일자리' 참여 신청하세요", "AT&T, 새 요금제", "28∼29일 예고", "값 3% ↑",
             "한 해의 마지막", "a" * 140)
ODD_HEADLINES = ("", "  ", "가" * 141, "<b>속보</b>", "1 < 2", "2 > 1", "줄\u200b바꿈", "두\n줄", "\ue000")
SUMMARIES = ("서울시가 참여자를 모집한다. 공공형은 1월에 뽑는다.", "Piano & strings on Saturday.", "①", "가…", "음악회 " * 100)
# Characters written as numbers. The first four are not in Unicode, and XML refuses those of the second list too.
NUMBERS = ("&#x110000;", "&#1114112;", "&#x7FFFFFFFFFFFFFFF;", "&#xD800;", "&#9;", "&#x1F600;", "&#x00000000000000000041;")
NOT_IN_XML = ("&#1;", "&#xFFFE;", "&#xFFFF;")
ODD_SUMMARIES = ("", "(", "···", "<body>", "눈" * 1201, "영\u200b하")

type Request = records.Request


def address(rng: random.Random, publisher: str) -> str:
    def digits(least: int, most: int) -> str:
        return "".join(rng.choices("0123456789", k=rng.randint(least, most)))

    match publisher:
        case "seoul":
            tail = digits(1, 9)
        case "yonhap":
            tail = digits(17, 17)
        case "khan":
            tail = digits(15, 15)
        case "donga":
            section = rng.choice(("Inter", "Society", "a", "A" * 24))
            page = rng.choice(("1", "9", "10", "42"))
            tail = f"{section}/article/all/{digits(8, 8)}/{digits(8, 10)}/{page}"
        case _:
            raise AssertionError(f"No article sample for {publisher}")
    return PREFIX[publisher] + tail


def spoiled_address(rng: random.Random, publisher: str, good: str) -> str:
    odd = [good[:-1] + "x", good[:-1], good + "?input=1195m", good + "/", good + "0" * 18, "",
           good.replace("https", "http"), good.replace(".kr", ".kr.example").replace(".com", ".com.example"), "https://www.yna.co.kr/view/MYH1"]
    if publisher == "donga":
        prefix = PREFIX[publisher]
        section, article, every, day, number, page = good.removeprefix(prefix).split("/")
        odd = [prefix + "/".join(parts) for parts in (
            ("", article, every, day, number, page), ("In-ter", article, every, day, number, page),
            ("S" * 25, article, every, day, number, page), (section, "opinion", every, day, number, page),
            (section, article, "some", day, number, page), (section, article, every, day[1:], number, page),
            (section, article, every, day, "1234567", page), (section, article, every, day, "12345678901", page),
            (section, article, every, day, number, "0" + page[:1]), (section, article, every, day, number, ""),
            (section, article, every, day, number), (section, article, every, day, number, page, "more"))]
    return rng.choice(odd)


def written(rng: random.Random, text: str) -> str:
    """Text as an RSS feed holds it."""
    if rng.random() < 0.5 and "]]>" not in text:
        return f"<![CDATA[{text}]]>"
    return html.escape(text, quote=rng.random() < 0.5)


def date_of(rng: random.Random, feed: news_wire.Feed, at: datetime) -> str:
    if feed.date_field == DC_DATE:
        good = at.isoformat()
        odd = (good[:-6], "", good.replace("-", "/", 2), "2026-02-30T09:00:00+09:00", format_datetime(at))
    else:
        good = rng.choice((format_datetime(at), format_datetime(at), format_datetime(at.astimezone(UTC), usegmt=True),
                           format_datetime(at.astimezone(timezone(-timedelta(hours=3, minutes=30))))))
        if rng.random() < 0.2:
            good = good.replace(", 0", ", ")
        odd = (format_datetime(at.replace(tzinfo=None)), good[:-6], "", "yesterday", at.isoformat(),
               good.replace(" Dec ", " Dez "), "Wed, 32 Dec 2026 09:00:00 +0900")
    return good if rng.random() < 0.93 else rng.choice(odd)


def item(rng: random.Random, key: str, before: list[tuple[str, str, datetime]]) -> str:
    feed = FEEDS[key]
    if before and rng.random() < 0.3:
        where, headline, at = rng.choice(before)
        headline = rng.choice((headline, headline, headline.replace(" ", "  "), rng.choice(HEADLINES)))
        at = rng.choice((at, at, at + timedelta(minutes=1)))
        if rng.random() < 0.2:
            where = address(rng, feed.publisher)
    else:
        where = address(rng, feed.publisher)
        headline = rng.choice(HEADLINES)
        time = (rng.randint(1, 31), rng.randint(0, 23), rng.randint(0, 59), rng.randint(0, 59))
        at = datetime(2026, 12, *time, tzinfo=KST)
        before.append((where, headline, at))
    if rng.random() < (0.3 if feed.publisher == "donga" else 0.08):
        where = spoiled_address(rng, feed.publisher, where)
    if rng.random() < 0.08:
        headline = rng.choice(ODD_HEADLINES)
    link = where + (feed.rss_suffix if rng.random() < 0.9 else rng.choice(("", "/?utm_source=else")))
    pad = rng.choice(("", " ", "\n\t"))
    date = "dc:date" if feed.date_field == DC_DATE else "pubDate"
    fields = [f"<title>{pad}{written(rng, headline)}{pad}</title>", f"<link>{pad}{written(rng, link)}{pad}</link>",
              f"<{date}>{pad}{date_of(rng, feed, at)}{pad}</{date}>",
              f"<description>{written(rng, '<img src=1> 본문은 읽지 않는다')}</description>",
              '<atom:link href="https://example.com/" rel="self"/>', "<dc:creator><![CDATA[기자]]></dc:creator>"]
    if rng.random() < 0.1:
        fields.append(rng.choice(("<title>둘째 제목</title>", "<link>https://example.com/</link>",
                                  "<media:title>사진</media:title>", "<!-- 덧붙임 -->")))
    if rng.random() < 0.05:
        del fields[rng.randrange(3)]
    if rng.random() < 0.5:
        rng.shuffle(fields)
    return "<item>" + rng.choice(("", "\n  ")).join(fields) + "</item>"


def feed_text(rng: random.Random) -> Request:
    key = rng.choice(sorted(FEEDS))
    before: list[tuple[str, str, datetime]] = []
    items = "\n".join(item(rng, key, before) for _ in range(rng.choice((0, 1, 5, 20))))
    head = rng.choice(('<?xml version="1.0" encoding="UTF-8"?>\n', "<?xml version='1.0' encoding='utf-8' ?>\n", "",
                       "\ufeff", '<?xml version="1.0" encoding="windows-1252"?>\n'))
    spaces = ('xmlns:dc="http://purl.org/dc/elements/1.1/" xmlns:atom="http://www.w3.org/2005/Atom" '
              'xmlns:media="http://search.yahoo.com/mrss/"')
    image = "<image><title>뉴스</title><link>https://example.com/</link></image>"
    text = (f'{head}<rss version="2.0" {spaces}><channel><title>뉴스</title><link>https://example.com/</link>{image}'
            f"{items}</channel></rss>\n")
    if rng.random() < 0.25:
        text = rng.choice((
            lambda: text.replace("<rss", "<feed").replace("</rss>", "</feed>"),
            lambda: text.replace("channel>", "canal>"),
            lambda: text.replace("</channel>", ""),
            lambda: text.replace("</title>", "</titel>", 1),
            lambda: text.replace("<rss", "<!DOCTYPE rss>\n<rss", 1),
            lambda: text.replace("뉴스", "&nbsp;", 1),
            lambda: text.replace(' xmlns:dc="http://purl.org/dc/elements/1.1/"', ' xmlns:dc="urn:other"'),
            lambda: text.replace('version="2.0"', 'xmlns="urn:other"', 1),
            lambda: text + "<rss/>",
            lambda: "",
        ))()
    return ["articles", key, text]


@dataclass(frozen=True, slots=True)
class ArticlePage:
    key: str
    address: str
    headline: str
    text: str
    # Original direct child properties before the generator ended the head.
    properties: tuple[tuple[str, str], ...]

    def request(self) -> Request:
        return ["article summary", self.key, self.address, self.headline, self.text]

    def summary(self, requested: str) -> str | None:
        """Use the source fields, independently of quoting, markup and tag order."""
        pairs = {(name, " ".join(value.split())) for name, value in self.properties}
        fields = dict(pairs)
        if fields.keys() != {"og:title", "og:url", "og:description"} or len(pairs) != len(fields):
            return None
        try:
            title = plain(fields["og:title"].removesuffix(FEEDS[self.key].page_title_suffix), 140)
            body = plain(fields["og:description"], 1200)
        except ValueError:
            return None
        if fields["og:url"] != requested or title != " ".join(self.headline.split()):
            return None
        if body == title or "<" in body or ">" in body or not any(map(str.isalnum, body)):
            return None
        return body


def page(rng: random.Random) -> ArticlePage:
    key = rng.choice(sorted(FEEDS))
    where = address(rng, FEEDS[key].publisher)
    headline = rng.choice(HEADLINES)
    summary = rng.choice(SUMMARIES)
    title = headline.replace(" ", rng.choice((" ", "  ", "\n"))) + FEEDS[key].page_title_suffix
    said = {"og:title": title, "og:url": where, "og:description": summary}
    asked = headline.replace(" ", rng.choice((" ", " ", "  ")))
    if rng.random() < 0.35:
        match rng.randrange(8):
            case 0:
                said["og:description"] = rng.choice((*ODD_SUMMARIES, headline))
            case 1:
                said["og:title"] = rng.choice((*ODD_HEADLINES, "다른 제목", headline + " | 연합뉴스"))
            case 2:
                said["og:url"] = where + rng.choice(("?a", "1", " "))
            case 3:
                del said[rng.choice(sorted(said))]
            case 4:
                asked = rng.choice(HEADLINES)
            case 5:
                asked = rng.choice(ODD_HEADLINES)
                said["og:title"] = asked + FEEDS[key].page_title_suffix
            case _:
                pass

    def meta(name: str, content: str) -> tuple[str, tuple[str, str] | None]:
        quote = rng.choice("\"'")
        kept = html.escape(content, quote=False).replace('"', "&quot;").replace("'", "&#39;")
        tag = f"<meta property={quote}{name}{quote} content={quote}{kept}{quote}{rng.choice(('', '/', ' /'))}>"
        return tag, (name, content)

    tags = [meta(name, content) for name, content in said.items()]
    if rng.random() < 0.3:
        name = rng.choice(sorted(said or {"og:url": ""}))
        tags.append(meta(name, rng.choice((said.get(name, ""), said.get(name, ""), "다른 말"))))
    noise = rng.sample(['<meta charset="utf-8">', '<meta name="description" content="다른 요약">', "<title>기사</title>",
                        "<script>var a = '<meta property=\"og:url\" content=\"x\">';</script>", "<style>a{}</style>",
                        "<link rel=canonical href=/>", "<!-- 광고 -->", "<base href=/>",
                        '<meta property="og:image" content="a.jpg">', '<meta name="a" content="&#x7FFFFFFFFFFFFFFF;">',
                        '<template><meta property="og:description" content="속의 말"></template>'], k=rng.randint(0, 8))
    tags.extend((tag, None) for tag in noise)
    rng.shuffle(tags)
    cut = len(tags)
    if rng.random() < 0.15:
        # From here on it is not the head of the page any more.
        end = rng.choice(("<main>", "본문", "</head><body><head>", "<body>", "<template>"))
        cut = rng.randint(0, len(tags))
        tags.insert(cut, (end, None))
    start = rng.choice(("<!DOCTYPE html>", "", "\ufeff<!doctype html>"))
    text = (f"{start}\n<html lang=ko><head>\n" + "\n".join(tag for tag, _ in tags)
            + '</head>\n<body><p>본문</p><meta property="og:title" content="몸의 제목"></body></html>')
    return ArticlePage(key, where, asked, text, tuple(pair for _, pair in tags[:cut] if pair is not None))


def numbers(rng: random.Random) -> list[Request | ArticlePage]:
    """Feeds and pages with every number in the text, in an attribute and where it is no number."""
    where = address(rng, "seoul")
    date = "<pubDate>Thu, 24 Dec 2026 09:00:00 +0900</pubDate>"
    feeds = [(f"값 {number}", "2.0") for number in NUMBERS + NOT_IN_XML]
    feeds += [("값", number) for number in NUMBERS + NOT_IN_XML]
    feeds += [(f"<![CDATA[{number}]]>", "2.0") for number in NUMBERS + NOT_IN_XML]
    found: list[Request | ArticlePage] = [["articles", "seoul", (
        f'<rss version="{version}"><channel><item><title>{title}</title><link>{where}</link>{date}</item></channel></rss>')]
        for title, version in feeds]
    for number in NUMBERS:
        said = {"og:title": "값" + FEEDS["seoul"].page_title_suffix, "og:url": where, "og:description": f"말 {number}"}
        tags = "".join(f'<meta property="{name}" content="{content}">' for name, content in said.items())
        properties = tuple((name, html.unescape(value)) for name, value in said.items())
        found.append(ArticlePage("seoul", where, "값", f"<html><head>{tags}</head></html>", properties))
    return found


def settings(rng: random.Random, folder: Path, index: int) -> Request:
    def ids() -> list[object]:
        chosen: list[object] = list(rng.sample(sorted(FEEDS), k=rng.randint(1, 4)))
        if rng.random() < 0.1:
            chosen.append(rng.choice((chosen[0], "times", 7, None)))
        return chosen if rng.random() < 0.97 else []

    names = rng.sample(("main", "pop-1", "night-2", "reading"), k=rng.randint(0, 4))
    if rng.random() < 0.05:
        names.append(rng.choice(("No Slug", "", "a--b")))
    document: object = {"version": 1, "channels": {name: ids() for name in names}}
    if rng.random() < 0.15:
        document = rng.choice(({"version": 2, "channels": {}}, {"version": 1}, {"version": 1, "channels": []},
                               {"version": 1, "channels": {}, "note": ""}, {"version": 1, "channels": {"main": "seoul"}},
                               [document]))
    path = folder / f"feeds-{index}" / news_wire.CONFIG
    path.parent.mkdir(mode=0o700)
    if rng.random() < 0.95:
        path.write_text(json.dumps(document), encoding="utf-8")
        path.chmod(0o600 if rng.random() < 0.95 else 0o666)
    return ["channel feeds", str(path)]


def expected_articles(key: str, raw: bytes) -> list[list[object]]:
    """All dated editions in a supplied document, before the desk applies its clock."""
    if len(raw) > PUBLISHER_BYTES or any(token in raw for token in (b"\0", b"<!DOCTYPE", b"<!ENTITY")):
        raise ValueError("Not a plain feed within the byte limit")
    root = ElementTree.fromstring(raw.decode("utf-8-sig"))
    if root.tag != "rss" or root.find("channel") is None:
        raise ValueError("Missing RSS channel")
    feed = FEEDS[key]
    editions: dict[tuple[str, float, str], list[object]] = {}
    for row in root.iterfind("channel/item"):
        url = row.findtext("link", "").strip().removesuffix(feed.rss_suffix)
        if not feed.article.fullmatch(url):
            continue
        try:
            date = row.findtext(feed.date_field, "").strip()
            instant = datetime.fromisoformat(date) if feed.date_field == DC_DATE else parsedate_to_datetime(date)
            title = plain(row.findtext("title", ""), 140)
            if instant.tzinfo is None or "<" in title or ">" in title:
                continue
            published = instant.timestamp()
        except (ValueError, TypeError, OverflowError, OSError):
            continue
        # Keep the first spelling of a repeated edition and every conflicting headline.
        identity = url, published, " ".join(title.split())
        editions.setdefault(identity, [url, title, published, published + feed.lifetime])
    newest = sorted(editions, key=lambda edition: edition[1], reverse=True)
    return [editions[edition] for edition in newest]


def answer(request: Request | ArticlePage) -> dict[str, object]:
    """Expected public content or refusal for one input."""
    try:
        match request:
            case ["news feeds"]:
                return {"ok": [[key, feed.label, feed.url, feed.section, feed.lifetime] for key, feed in FEEDS.items()]}
            case ["articles", str() as key, str() as text]:
                return {"ok": expected_articles(key, text.encode())}
            case ArticlePage():
                summary = request.summary(request.address)
                return {"ok": summary} if summary is not None else {"refused": True}
            case ["channel feeds", str() as path]:
                sources = news_wire.load_sources(Path(path).parent)
                return {"ok": [[channel, list(keys)] for channel, keys in sources.items()]}
            case _:
                raise AssertionError(f"not a request: {request}")
    except (ElementTree.ParseError, ValueError, TypeError) as error:
        return {"refused": str(error)}


@unittest.skipUnless(shutil.which(records.PROGRAM), f"{records.PROGRAM} is not built")
class FeedsInOcaml(unittest.TestCase):
    def test_the_catalog_selects_the_publisher_and_the_article_rules(self) -> None:
        prefix = "https://city.example.org/local/"
        campaign = "/?from=feed&desk=weekend"
        publisher = dict(id="harbour", article_prefix=prefix, article_tail="[0-9]{3}",
                         title_suffix=" | Harbour", date_field="dc:date")
        weekend = dict(id="weekend", publisher="harbour", credit="항구 주말", url="https://feeds.example.org/weekend.xml",
                       section="culture", lifetime_seconds=91, rss_suffix=campaign)
        morning = dict(id="morning", publisher="harbour", credit="항구 아침", url="https://feeds.example.org/morning.xml",
                       section="local", lifetime_seconds=123, rss_suffix="")
        limits = dict(request_timeout_seconds=2, edition_timeout_seconds=5, reader_timeout_seconds=9,
                      preview_concurrency=3, max_html_errors=20, max_parse_cpu_seconds=1,
                      max_parse_allocated_mib=128)

        def source(*, publishers: tuple[Mapping[str, object], ...] = (publisher,),
                   feeds: tuple[Mapping[str, object], ...] = (weekend, morning),
                   settings: Mapping[str, object] = limits, **root: object) -> str:
            def fields(table: Mapping[str, object]) -> list[str]:
                return [f"{key} = {json.dumps(value, ensure_ascii=False)}" for key, value in table.items()]

            lines = fields({"refresh_seconds": 127, **settings, **root})
            for name, rows in (("publishers", publishers), ("feeds", feeds)):
                for row in rows:
                    lines += [f"[[{name}]]", *fields(row)]
            return "\n".join(lines)

        at = datetime(2026, 12, 24, 9, tzinfo=KST)
        stamp = at.timestamp()
        where = prefix + "123"

        def item(link: str, title: str = "Update", when: datetime = at) -> str:
            return (f"<item><link>{html.escape(link)}</link><title>{title}</title>"
                    f"<dc:date>{when.isoformat()}</dc:date></item>")

        rows = [
            item(where, "Morning edition", at - timedelta(seconds=1)),
            item(where + campaign, "Harbour  closes"),
            item(where + campaign, "Harbour closes"),
            item(where + campaign, "Harbour opens"),
            item(prefix + "12"), item(prefix + "1234"), item(where + "/"), item(where + campaign + "x"),
            item("https://city.example.org.invalid/local/123"), item("https://cityXexampleYorg/local/123"),
            item("https://city.example.org/other/123"),
            f"<item><link>{where}</link><title>Different clock</title><pubDate>{format_datetime(at)}</pubDate></item>",
        ]
        rss = ('<rss xmlns:dc="http://purl.org/dc/elements/1.1/"><channel>' + "".join(rows) + "</channel></rss>")
        page = (f'<html><head><meta property="og:url" content="{where}">'
                '<meta property="og:title" content="Harbour closes | Harbour">'
                '<meta property="og:description" content="Boats return tomorrow"></head></html>')
        custom = source()
        pub_date = source(publishers=(publisher | {"date_field": "pubDate", "title_suffix": ""},))
        # A broad path expression must not admit an extra query, fragment or path traversal.
        broad = source(publishers=(publisher | {"article_tail": ".+"},))
        paths = ("east/123", "east?other=1", "east#1", "east/../west", "east/%2e%2e/west")
        links = "".join(item(prefix + path) for path in paths)
        path_rss = f'<rss xmlns:dc="http://purl.org/dc/elements/1.1/"><channel>{links}</channel></rss>'
        alternate = publisher | {"id": "inland", "article_prefix": "https://inland.example.org/news/"}
        invalid = {
            "refresh": source(refresh_seconds=0),
            "not seconds": source(refresh_seconds=True),
            "zero preview concurrency": source(preview_concurrency=0),
            "zero parser CPU time": source(max_parse_cpu_seconds=0),
            "zero parser allocation": source(max_parse_allocated_mib=0),
            "zero request": source(request_timeout_seconds=0),
            "request equals edition": source(request_timeout_seconds=limits["edition_timeout_seconds"]),
            "request exceeds edition": source(request_timeout_seconds=limits["edition_timeout_seconds"] + 1),
            "reader equals edition": source(reader_timeout_seconds=limits["edition_timeout_seconds"]),
            "reader ends before edition": source(reader_timeout_seconds=limits["edition_timeout_seconds"] - 1),
            "unknown root key": source(hours=1),
            "repeated publisher": source(publishers=(publisher, alternate | {"id": "harbour"})),
            "repeated article prefix": source(publishers=(publisher, alternate | {"article_prefix": prefix})),
            "absent feed": source(feeds=()),
            "missing RSS suffix": source(feeds=(weekend, {k: v for k, v in morning.items() if k != "rss_suffix"})),
        }
        for key, value in limits.items():
            invalid[f"missing {key}"] = source(settings={k: v for k, v in limits.items() if k != key})
            invalid[f"float {key}"] = source(**{key: float(value)})
            invalid[f"negative {key}"] = source(**{key: -1})
            invalid[f"boolean {key}"] = source(**{key: True})
        for reason, change in (
            ("bad prefix", {"article_prefix": "http://inland.example.org/news/"}),
            ("bad expression", {"article_tail": "["}), ("empty match", {"article_tail": "[0-9]*"}),
            ("unknown date field", {"date_field": "posted"}), ("unknown publisher key", {"version": 1}),
        ):
            invalid[reason] = source(publishers=(publisher, alternate | change))
        for reason, change in (
            ("repeated feed", {"id": "weekend"}), ("repeated URL", {"url": weekend["url"]}),
            ("unknown publisher", {"publisher": "inland"}), ("unknown section", {"section": "other"}),
            ("nonpositive lifetime", {"lifetime_seconds": -1}), ("unknown feed key", {"region": "local"}),
            ("insecure URL", {"url": "http://feeds.example.org/news"}),
            ("credentials", {"url": "https://x@feeds.example.org/news"}),
            ("port", {"url": "https://feeds.example.org:443/news"}),
            ("query", {"url": "https://feeds.example.org/news?mode=xml"}),
            ("fragment", {"url": "https://feeds.example.org/news#latest"}),
            ("parent path", {"url": "https://feeds.example.org/latest/../news"}),
        ):
            invalid[reason] = source(feeds=(weekend, morning | change))
        catalog = {"refresh_seconds": 127, "feeds": [
            ["weekend", "항구 주말", weekend["url"], "culture", 91],
            ["morning", "항구 아침", morning["url"], "local", 123],
        ]}
        bundled = [[row["id"], row["credit"], row["url"], row["section"], row["lifetime_seconds"]]
                   for row in SOURCES["feeds"]]
        # A sound first row must not hide an invalid, unselected row.
        cases: list[tuple[str, Request, object]] = [
            (reason, ["news catalog", document, "weekend", rss], None) for reason, document in invalid.items()
        ]
        cases += [
            ("bundled ID in custom catalog", ["news catalog", custom, "seoul", rss], None),
            ("no HTML recovery", ["news catalog", source(max_html_errors=0), "weekend", "<rss><channel/></rss>"],
             {**catalog, "articles": []}),
            ("wrong title suffix", ["article summary", pub_date, "weekend", where, "Harbour closes", page], None),
            ("publisher title", ["article summary", custom, "weekend", where, "Harbour closes", page],
             "Boats return tomorrow"),
            ("exact campaign", ["news catalog", custom, "weekend", rss], {**catalog, "articles": [
                [where, "Harbour  closes", stamp, stamp + 91],
                [where, "Harbour opens", stamp, stamp + 91],
                [where, "Morning edition", stamp - 1, stamp + 90],
            ]}),
            ("custom ID stays local", ["articles", "weekend", rss], None),
            ("other lifetime and campaign", ["news catalog", custom, "morning", rss],
             {**catalog, "articles": [[where, "Morning edition", stamp - 1, stamp + 122]]}),
            ("other date field", ["news catalog", pub_date, "morning", rss],
             {**catalog, "articles": [[where, "Different clock", stamp, stamp + 123]]}),
            ("literal path", ["news catalog", broad, "morning", path_rss],
             {**catalog, "articles": [[prefix + "east/123", "Update", stamp, stamp + 123]]}),
            ("bundled catalog", ["news catalog", CATALOG, "seoul", "<rss><channel/></rss>"],
             {"refresh_seconds": SOURCES["refresh_seconds"], "feeds": bundled, "articles": []}),
        ]
        with tempfile.TemporaryDirectory() as folder:
            replies = records.ask(Path(folder).resolve(), [request for _, request, _ in cases])
        for (reason, _, wanted), reply in zip(cases, replies, strict=True):
            with self.subTest(reason=reason):
                if wanted is None:
                    self.assertEqual(set(reply), {"refused"})
                    self.assertIsInstance(reply["refused"], str)
                else:
                    self.assertEqual(reply, {"ok": wanted})

    def test_many_headlines_for_one_publication_keep_the_first_spelling_in_feed_order(self) -> None:
        key = "khan-world"
        feed = FEEDS[key]
        prefix = PREFIX[feed.publisher]
        address = prefix + "202612240000001"
        other = prefix + "202612240000002"
        time = "2026-12-24T00:00:00Z"
        stamp = datetime.fromisoformat(time).timestamp()

        def entry(title: str, url: str = address, at: str = time) -> str:
            return (f"<item><title>{title}</title><link>{html.escape(url)}</link>"
                    f"<dc:date>{at}</dc:date></item>")

        # Every title competes at one URL and instant. Feed order differs from
        # lexical order, and the first title uses a space the next copy omits.
        titles = [f"Ed {n}" for n in range(15_501, 0, -1)]
        repeated = titles[0]
        titles[0] = repeated.replace(" ", "  ")
        items = "".join(entry(title) for title in titles)
        items += entry(repeated, address + feed.rss_suffix) + entry(titles[-1])
        items += entry(repeated, other) + entry(repeated, at="2026-12-24T00:00:00.25Z")
        raw = (f'<rss xmlns:dc="http://purl.org/dc/elements/1.1/"><channel>{items}</channel></rss>').encode()
        self.assertLessEqual(len(raw), PUBLISHER_BYTES)

        articles = parse_feed(key, raw, stamp + 0.25)
        self.assertEqual(len(articles), len(titles) + 2)
        expected = [(address, repeated, stamp + 0.25)]
        expected.extend((address, title, stamp) for title in titles)
        expected.append((other, repeated, stamp))
        for row, (url, title, published) in zip(articles, expected, strict=True):
            self.assertEqual((row["url"], row["title"], row["published_at"], row["expires_at"]),
                             (url, title, published, published + feed.lifetime))

    def test_the_same_feeds_hold_the_same_articles(self) -> None:
        rng = random.Random(65_000)
        done: Counter[str] = Counter()
        with tempfile.TemporaryDirectory() as folder:
            home = Path(folder).resolve()
            cases: list[Request | ArticlePage] = [["news feeds"]]
            cases.extend(feed_text(rng) for _ in range(FEED_TEXTS))
            cases.extend(page(rng) for _ in range(PAGES))
            cases.extend(settings(rng, home, index) for index in range(SETTINGS))
            cases += [["articles", "seoul", "<rss><channel/></rss>".ljust(PUBLISHER_BYTES + more)] for more in (0, 1)]
            cases += numbers(rng)
            requests = [case.request() if isinstance(case, ArticlePage) else case for case in cases]
            for case, request, said in zip(cases, requests, records.ask(home, requests), strict=True):
                wanted = answer(case)
                done[f"{request[0]}: {'refused' if 'refused' in wanted else 'taken'}"] += 1
                with self.subTest(request=request, wanted=wanted):
                    self.assertEqual(records.comparable(said), records.comparable(wanted))
        del done["news feeds: taken"]
        self.assertEqual(set(done), {f"{kind}: {outcome}" for kind in ("articles", "article summary", "channel feeds")
                                     for outcome in ("taken", "refused")})
        self.assertGreater(min(done.values()), 40, done)


if __name__ == "__main__":
    unittest.main()
