"""The OCaml station reads news feeds and articles as the Python station does.

Each feed and each page of an article is made from a seed, in the shapes that the
publishers use, and many are spoiled in one place. radio-store-driver and
addons/radio/news_wire.py must find the same articles in it, or both refuse it.
"""

from __future__ import annotations

from collections import Counter
from datetime import UTC, datetime, timedelta, timezone
from email.utils import format_datetime
import html
import json
from pathlib import Path
import random
import shutil
import sys
import tempfile
import unittest
from xml.etree import ElementTree

sys.path.insert(0, str(Path(__file__).resolve().parent))
sys.path.insert(0, str(Path(__file__).resolve().parents[1]))
sys.path.insert(0, str(Path(__file__).resolve().parents[1] / "radio"))

import news_wire  # noqa: E402
import test_radio_store_in_ocaml as records  # noqa: E402
from news_wire import DC_DATE, FEEDS  # noqa: E402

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
            return f"https://mediahub.seoul.go.kr/archives/{digits(1, 9)}"
        case "yonhap":
            return f"https://www.yna.co.kr/view/AKR{digits(17, 17)}"
        case "khan":
            return f"https://www.khan.co.kr/article/{digits(15, 15)}"
        case _:
            section = rng.choice(("Inter", "Society", "a", "A" * 24))
            page = rng.choice(("1", "9", "10", "42"))
            return f"https://www.donga.com/news/{section}/article/all/{digits(8, 8)}/{digits(8, 10)}/{page}"


def spoiled_address(rng: random.Random, good: str) -> str:
    odd = [good[:-1] + "x", good[:-1], good + "?input=1195m", good + "/", good + "0" * 18, "",
           good.replace("https", "http"), good.replace(".kr", ".kr.example").replace(".com", ".com.example"), "https://www.yna.co.kr/view/MYH1"]
    if "donga" in good:
        head, _, tail = good.partition("/news/")
        section, article, every, day, number, page = tail.split("/")
        odd = ["/".join((head, "news", *parts)) for parts in (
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
            where = address(rng, key.split("-")[0])
    else:
        where = address(rng, key.split("-")[0])
        headline = rng.choice(HEADLINES)
        time = (rng.randint(1, 31), rng.randint(0, 23), rng.randint(0, 59), rng.randint(0, 59))
        at = datetime(2026, 12, *time, tzinfo=KST)
        before.append((where, headline, at))
    if rng.random() < (0.3 if key.startswith("donga") else 0.08):
        where = spoiled_address(rng, where)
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


def page(rng: random.Random) -> Request:
    key = rng.choice(sorted(FEEDS))
    where = address(rng, key.split("-")[0])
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

    def meta(name: str, content: str) -> str:
        quote = rng.choice("\"'")
        kept = html.escape(content, quote=False).replace('"', "&quot;").replace("'", "&#39;")
        return f"<meta property={quote}{name}{quote} content={quote}{kept}{quote}{rng.choice(('', '/', ' /'))}>"

    tags = [meta(name, content) for name, content in said.items()]
    if rng.random() < 0.3:
        name = rng.choice(sorted(said or {"og:url": ""}))
        tags.append(meta(name, rng.choice((said.get(name, ""), said.get(name, ""), "다른 말"))))
    tags += rng.sample(['<meta charset="utf-8">', '<meta name="description" content="다른 요약">', "<title>기사</title>",
                        "<script>var a = '<meta property=\"og:url\" content=\"x\">';</script>", "<style>a{}</style>",
                        "<link rel=canonical href=/>", "<!-- 광고 -->", "<base href=/>",
                        '<meta property="og:image" content="a.jpg">', '<meta name="a" content="&#x7FFFFFFFFFFFFFFF;">',
                        '<template><meta property="og:description" content="속의 말"></template>'], k=rng.randint(0, 8))
    rng.shuffle(tags)
    if rng.random() < 0.15:
        # From here on it is not the head of the page any more.
        end = rng.choice(("<main>", "본문", "</head><body><head>", "<body>", "<template>"))
        tags.insert(rng.randint(0, len(tags)), end)
    start = rng.choice(("<!DOCTYPE html>", "", "\ufeff<!doctype html>"))
    text = (f"{start}\n<html lang=ko><head>\n" + "\n".join(tags) + '</head>\n<body><p>본문</p><meta property="og:title" content="몸의 제목"></body></html>')
    return ["article summary", key, where, asked, text]


def numbers(rng: random.Random) -> list[Request]:
    """Feeds and pages with every number in the text, in an attribute and where it is no number."""
    where = address(rng, "seoul")
    date = "<pubDate>Thu, 24 Dec 2026 09:00:00 +0900</pubDate>"
    feeds = [(f"값 {number}", "2.0") for number in NUMBERS + NOT_IN_XML]
    feeds += [("값", number) for number in NUMBERS + NOT_IN_XML]
    feeds += [(f"<![CDATA[{number}]]>", "2.0") for number in NUMBERS + NOT_IN_XML]
    found: list[Request] = [["articles", "seoul", (
        f'<rss version="{version}"><channel><item><title>{title}</title><link>{where}</link>{date}</item></channel></rss>')]
        for title, version in feeds]
    for number in NUMBERS:
        said = {"og:title": "값" + FEEDS["seoul"].page_title_suffix, "og:url": where, "og:description": f"말 {number}"}
        tags = "".join(f'<meta property="{name}" content="{content}">' for name, content in said.items())
        found.append(["article summary", "seoul", where, "값", f"<html><head>{tags}</head></html>"])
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


def answer(request: Request) -> dict[str, object]:
    """What the Python station makes of it."""
    try:
        match request:
            case ["news feeds"]:
                return {"ok": [[key, feed.label, feed.url, feed.section, feed.lifetime] for key, feed in FEEDS.items()]}
            case ["articles", str() as key, str() as text]:
                found = news_wire.parse_feed(key, text.encode(), 0.0, include_inactive=True)
                return {"ok": [[row["url"], row["title"], row["published_at"], row["expires_at"]] for row in found]}
            case ["article summary", str() as key, str() as where, str() as headline, str() as text]:
                return {"ok": news_wire.article_summary(text.encode(), headline, where, FEEDS[key].page_title_suffix)}
            case ["channel feeds", str() as path]:
                sources = news_wire.load_sources(Path(path).parent)
                return {"ok": [[channel, list(keys)] for channel, keys in sources.items()]}
            case _:
                raise AssertionError(f"not a request: {request}")
    except (ElementTree.ParseError, ValueError, TypeError) as error:
        return {"refused": str(error)}


@unittest.skipUnless(shutil.which(records.PROGRAM), f"{records.PROGRAM} is not built")
class FeedsInOcaml(unittest.TestCase):
    def test_the_same_feeds_hold_the_same_articles(self) -> None:
        rng = random.Random(65_000)
        done: Counter[str] = Counter()
        with tempfile.TemporaryDirectory() as folder:
            home = Path(folder).resolve()
            requests: list[Request] = [["news feeds"]]
            requests += [feed_text(rng) for _ in range(FEED_TEXTS)] + [page(rng) for _ in range(PAGES)]
            requests += [settings(rng, home, index) for index in range(SETTINGS)]
            requests += [["articles", "seoul", "<rss><channel/></rss>".ljust(news_wire.MAX_FEED_BYTES + more)] for more in (0, 1)]
            requests += numbers(rng)
            for request, said in zip(requests, records.ask(home, requests), strict=True):
                wanted = answer(request)
                done[f"{request[0]}: {'refused' if 'refused' in wanted else 'taken'}"] += 1
                with self.subTest(request=request, wanted=wanted):
                    self.assertEqual(records.comparable(said), records.comparable(wanted))
        del done["news feeds: taken"]
        self.assertGreater(min(done.values()), 40, done)


if __name__ == "__main__":
    unittest.main()
