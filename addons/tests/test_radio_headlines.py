"""A private press comparison uses the same active editions as the radio newsroom."""
import asyncio
from datetime import datetime
from email.utils import formatdate
import json
from pathlib import Path
import sys
import unittest
from unittest.mock import patch
from xml.sax.saxutils import escape

sys.path.insert(0, str(Path(__file__).resolve().parent))
from test_radio_news_handoff import NewsDeskCase
from fed_program import BulletinError, read_bulletin
import news_wire
from news_wire import FEEDS
from protocol import webhook_event_id
from radio_fixture import parse_feed, publisher_page, read_summary, refresh_news


KHAN = "https://www.khan.co.kr/article/202612130820001"
CAMPAIGN = "/?utm_source=khan_rss&utm_medium=rss&utm_campaign=kh_world"
DONGA = "https://www.donga.com/news/Inter/article/all/20261213/135208587/1"
PUBLISHED = "2026-12-13T08:20:00+09:00"
STAMP = datetime.fromisoformat(PUBLISHED).timestamp()


def feed(*items):
    return ('<rss xmlns:dc="http://purl.org/dc/elements/1.1/"><channel>'
            + "".join(items) + '</channel></rss>').encode()


def entry(link, date, *, dc=False, title="Trade talks"):
    field = "dc:date" if dc else "pubDate"
    return (f"<item><link>{escape(link)}</link><title>{escape(title)}</title>"
            f"<{field}>{date}</{field}><description>discard me</description></item>")


class NewspaperTests(unittest.IsolatedAsyncioTestCase):
    def test_invalid_article_commands_never_reach_a_publisher(self):
        local = "http://127.0.0.1:1/article"
        frame = news_wire._preview_frame(local, "Trade talks")
        for mode in ("--preview", "--observe-article"):
            for key, raw in (("seoul", frame), ("seoul", b"{}\n"), ("seoul", b""),
                             ("unknown", frame), ("seoul", b'["u","t", "extra"]\n')):
                with self.subTest(key=key, mode=mode, raw=raw), self.assertRaisesRegex(BulletinError, "invalid_frame"):
                    read_bulletin(["masc-addon-worker", "radio-news", mode, key], raw, timeout=10)

    async def test_retiring_the_last_check_stops_the_child_and_does_not_replay(self):
        pending = asyncio.Event()
        calls = []

        class Reader:
            returncode = None

            async def communicate(self, request=None):
                if request is not None:
                    calls.append(json.loads(request))
                    pending.set()
                    await asyncio.Future()
                return b"", None

            def kill(self):
                self.returncode = -9

        reader = Reader()
        source = dict(url=DONGA, source_id="donga-world", published_at=STAMP, expires_at=STAMP + 1)
        item = dict(source=source, title="Trade talks")
        desk = news_wire.PublisherPreviews("/test/companion")
        with patch("news_wire.asyncio.create_subprocess_exec", return_value=reader) as spawn:
            self.assertEqual(desk.lookup(item, STAMP), (False, None))
            await asyncio.wait_for(pending.wait(), timeout=2)
            self.assertEqual(desk.lookup(item, STAMP), (False, None))
            _, task = next(iter(desk.jobs.values()))
            desk.retire(STAMP + 1)
            with self.assertRaises(asyncio.CancelledError):
                await task
            self.assertEqual(reader.returncode, -9)
            self.assertEqual(calls, [[DONGA, "Trade talks"]])
            self.assertEqual(spawn.await_count, 1)
            self.assertEqual(spawn.await_args.args, ("/test/companion", "radio-news", "--preview", "donga-world"))
            self.assertFalse(desk.jobs)
            await desk.close()

    async def test_foreign_credit_cannot_borrow_a_cached_article(self):
        source = dict(url=DONGA, source_id="donga-world", published_at=STAMP, expires_at=STAMP + 60)
        item = dict(source=source, title="Trade talks")
        crossed = dict(item, source=dict(source, source_id="seoul"))
        desk = news_wire.PublisherPreviews("/test/companion")
        with patch("news_wire._fetch_preview", return_value={"summary": "Meeting", "published": ["missing"]}) as read:
            self.assertEqual(desk.lookup(item, STAMP), (False, None))
            await asyncio.gather(*(job for _, job in desk.jobs.values()))
            self.assertEqual(desk.cached(item, STAMP).summary, "Meeting")
            self.assertIsNone(desk.cached(crossed, STAMP))
            self.assertEqual(desk.lookup(crossed, STAMP), (True, None))
            expired = dict(item, source=dict(source, expires_at=STAMP))
            self.assertEqual(desk.lookup(expired, STAMP), (True, None))
            self.assertIsNone(desk.cached(expired, STAMP))
            self.assertEqual(desk.cached(item, STAMP).summary, "Meeting")
            read.assert_awaited_once()
            self.assertEqual(desk.lookup(crossed, STAMP + 60), (True, None))
            self.assertFalse(desk.jobs)
            await desk.close()

    def test_no_guessed_dates_from_malformed_reader_replies(self):
        for date in (None, "missing", ["unknown"], ["published"], ["published", "2026-12-13"],
                     ["invalid", PUBLISHED], ["published", PUBLISHED, "extra"], [True]):
            with self.subTest(date=date), self.assertRaises(ValueError):
                news_wire._preview({"summary": "Some words", "published": date})

    def test_refuse_a_bad_selection_before_any_fetch(self):
        for keys in ([], ["seoul", "seoul"], ["seoul", "https://example.org/"], ["unknown"]):
            with self.subTest(keys=keys), self.assertRaisesRegex(BulletinError, "invalid_frame"):
                read_bulletin(["masc-addon-worker", "radio-news", "--fetch", *keys], b"", timeout=5)

    def test_offline_reader_never_calls_an_oversized_or_broken_feed_empty(self):
        for raw in (b"<rss>", b"\0", b"x" * (2 * 1024 * 1024 + 1)):
            with self.subTest(size=len(raw)):
                self.assertEqual(read_bulletin(
                    ["masc-addon-worker", "radio-news", "--observe", "seoul"], raw, timeout=10,
                ), {"seoul": None})

    async def test_canonical_link_date_and_checked_preview(self):
        raw = feed(entry(KHAN + CAMPAIGN, PUBLISHED, dc=True), entry(KHAN, PUBLISHED, dc=True))
        lead, = parse_feed("khan-world", raw, STAMP)
        self.assertEqual((lead["url"], lead["published_at"], lead["publisher"]), (KHAN, STAMP, "경향신문"))
        self.assertNotIn("discard me", str(lead))
        self.assertEqual(parse_feed("khan-world", raw, STAMP - 1), [])
        self.assertEqual(parse_feed("khan-world", raw, STAMP + 86400), [])
        self.assertEqual(parse_feed("khan-world", raw, STAMP - 1, include_inactive=True), [lead])

        page = (f'<head><meta property="og:url" content="{KHAN}">'
                '<meta property="og:title" content="Trade talks">'
                '<meta property="og:description" content="Delegations met today."></head>').encode()
        with publisher_page(return_value=page) as get:
            self.assertEqual(await read_summary({"title": lead["title"], "source": lead}), "Delegations met today.")
            get.assert_awaited_once_with(KHAN)
            with self.assertRaises(ValueError):
                await read_summary({"title": "Old headline", "source": lead})
            get.assert_awaited_with(KHAN)
            self.assertEqual(get.await_count, 2)
        with publisher_page() as rejected, self.assertRaises(ValueError):
            await read_summary({"title": lead["title"], "source": {**lead, "url": KHAN + CAMPAIGN}})
        rejected.assert_not_called()

    def test_reject_wrong_publisher_paths_campaign_or_missing_zone(self):
        raw = feed(entry(KHAN + CAMPAIGN + "&ref=extra", PUBLISHED, dc=True),
                   entry(KHAN + CAMPAIGN.replace("kh_world", "society_news"), PUBLISHED, dc=True),
                   entry(KHAN, PUBLISHED[:-6], dc=True), entry(KHAN, formatdate(STAMP, usegmt=True)),
                   entry(KHAN + "/other", PUBLISHED, dc=True), entry(DONGA, PUBLISHED, dc=True))
        self.assertEqual(parse_feed("khan-world", raw, STAMP), [])
        date = formatdate(STAMP, usegmt=True)
        raw = feed(*(entry(url, date) for url in [DONGA, DONGA + "?more", KHAN,
                   DONGA.replace("www.donga.com", "www.donga.com.example")]))
        article, = parse_feed("donga-society", raw, STAMP)
        self.assertEqual((article["url"], article["published_at"]), (DONGA, STAMP))

    def test_separate_wire_sections_use_existing_credit_and_deadline(self):
        url = "https://www.yna.co.kr/view/AKR20261213012300001"
        raw = feed(entry(url, formatdate(STAMP, usegmt=True)))
        for section in ("politics", "culture", "world", "society", "entertainment"):
            key = "yonhap-" + section
            story, = parse_feed(key, raw, STAMP)
            self.assertEqual((story["publisher"], story["expires_at"], FEEDS[key].section),
                             ("연합뉴스", STAMP + 86400, section))


class HeadlinesTests(NewsDeskCase):
    async def test_one_exchange_for_the_selection_preserves_a_failed_source(self):
        self.feeds.write_text(json.dumps({"version": 1, "channels": {
            "main": ["seoul-culture", "seoul"], "lounge": ["seoul"]}}))
        self.air.news_program = "/test/companion"
        kept = self.store.get_newsroom_item(self.item)
        with patch("news_wire.read_bulletin", return_value={"seoul": None, "seoul-culture": []}) as call:
            await news_wire.refresh_news(self.air, self.root)
        call.assert_called_once_with(
            ["/test/companion", "radio-news", "--fetch", "seoul", "seoul-culture"], b"",
            timeout=news_wire.READER_TIMEOUT_SECONDS)
        self.assertEqual(self.air.news_updates["main"]["available"], ["seoul-culture"])
        self.assertEqual(self.air.news_updates["main"]["unavailable"], ["seoul"])
        self.assertEqual(self.store.get_newsroom_item(self.item), kept)

    async def test_a_reply_for_a_different_desk_cannot_retract_a_valid_story(self):
        kept = self.store.get_newsroom_item(self.item)
        source = kept["source"]
        story = dict(url=source["url"], title="Changed", published_at=source["published_at"],
                     expires_at=source["published_at"] + FEEDS["seoul"].lifetime)
        for reply in ({"seoul": [story], "seoul-culture": []}, {},
                      {"seoul": [story, {**story, "published_at": True}]},
                      {"seoul": [story, {**story, "expires_at": float("nan")}]},
                      {"seoul": [{**story, "url": DONGA}]},
                      {"seoul": [dict(story, expires_at=story["expires_at"] + 1)]},
                      {"seoul": [dict(story, private="text")]}, {"seoul": ["bad"]}):
            with self.subTest(reply=reply), patch("news_wire.read_bulletin", return_value=reply):
                await news_wire.refresh_news(self.air, self.root)
            self.assertEqual(self.air.news_updates["main"]["unavailable"], ["seoul"])
            self.assertEqual(self.store.get_newsroom_item(self.item), kept)
        with patch("news_wire.read_bulletin", side_effect=BulletinError()):
            await news_wire.refresh_news(self.air, self.root)
        self.assertEqual(self.air.news_updates["main"]["unavailable"], ["seoul"])
        self.assertEqual(self.store.get_newsroom_item(self.item), kept)

    request = {"action": "headlines", "channel": "main"}

    async def test_publication_dates_come_from_the_article_not_its_url_or_modification_time(self):
        self.feeds.write_text(json.dumps({"version": 1, "channels": {"main": ["donga-world"]}}))
        # The address contains yesterday's date. The page and feed can describe
        # the same instant on different calendar days.
        day = "2026-12-13T04:30:00+09:00"
        prev = "2026-12-12T19:30:00Z"
        later = "2026-12-13T04:31:00+09:00"
        posted = datetime.fromisoformat(day).timestamp()

        def meta(value):
            return f'<meta property="article:published_time" content="{value}">'

        for index, (data, status, actual) in enumerate((
            (meta(prev), "matches", day),
            (meta(prev) + meta(day), "matches", day),
            (meta(later), "different", later),
            ("", "missing", None),
            (meta(day[:-6]), "invalid", None),
            (meta("2026-02-29T04:30:00+09:00"), "invalid", None),
            (meta("2026-12-12T19:30:00-00:00"), "invalid", None),
            (meta("2026-12-12T19:30:00+08:60"), "invalid", None),
            (meta("2026-12-12T19:30:60Z"), "invalid", None),
            (meta("2026-12-12T19:30:00.0000001Z"), "invalid", None),
            (meta("2026-12-12T19:30:00.1Z") + meta("2026-12-13T04:30:00.100000+09:00"),
             "different", "2026-12-13T04:30:00.100000+09:00"),
            (meta("9999-12-31T23:59:59Z"), "invalid", None),
            (meta(day) + meta(later), "ambiguous", None),
            (meta(day) + meta(later) + meta("yesterday"), "invalid", None),
            (f'<meta property="keywords" content="a" content="b">{meta(day)}', "matches", day),
            (f'<meta property="article:published_time" content="{day}" content="{later}">', "invalid", None),
            (f'<template>{meta(day)}</template>', "missing", None),
        ), 1):
            with self.subTest(data=data):
                url = f"https://www.donga.com/news/Inter/article/all/20261212/135208587/{index}"
                raw = feed(entry(url, formatdate(posted, usegmt=True)))
                lead, = parse_feed("donga-world", raw, self.clock())
                item = self.store.accept_lead("main", lead, self.clock())
                args = dict(action="read_source", channel="main", item_id=item)
                page = (f'<head><meta property="og:url" content="{url}">'
                        '<meta property="og:title" content="Trade talks">'
                        '<meta property="og:description" content="The parties are meeting.">'
                        f'<meta property="article:modified_time" content="{day}">'
                        f'{data}</head><body>{meta(day)}</body>').encode()
                with publisher_page(return_value=page) as fetch:
                    first = await self.call("host-a", args=args)
                    self.assertEqual(first["structuredContent"]["state"], "checking")
                    await asyncio.gather(*(job for _, job in self.air.publisher_previews.jobs.values()))
                    result = (await self.call("news-ed", args=args))["structuredContent"]
                    self.assertEqual(result["publication"], dict(
                        timezone="Asia/Seoul", feed=day, article=actual, status=status))
                    self.assertEqual(result["source"]["published_at"], posted)
                    self.assertEqual(result["source"]["expires_at"], posted + 86400)
                    self.assertIsNone(result["source"]["verified_at"])
                    self.assertEqual(self.store.get_newsroom_item(item)["status"], "pending")
                    fetch.assert_awaited_once_with(url)
        self.assertFalse(self.voice.calls)

    async def page(self, actor="news-ed", **kwargs):
        reply = await self.call(actor, args={**self.request, **kwargs})
        self.assertFalse(reply.get("isError"), reply)
        return reply["structuredContent"]

    async def test_section_keeps_each_publisher_and_withdraws_corrected_copy(self):
        self.feeds.write_text(json.dumps({"version": 1, "channels": {
            "main": ["khan-world", "donga-world", "yonhap-entertainment"]}}))
        title = "Latest edition"

        async def articles(key):
            stamp = formatdate(self.clock() - 20, usegmt=True)
            if key == "khan-world":
                return feed(entry(KHAN + CAMPAIGN, PUBLISHED, dc=True))
            if key == "donga-world":
                return feed(entry(DONGA, stamp, title=title),
                            entry(DONGA[:-1] + "2", formatdate(self.clock() - 200, usegmt=True)))
            return feed(entry("https://www.yna.co.kr/view/AKR20261213012300001", stamp))

        await refresh_news(self.air, self.root, articles)
        page = await self.page("host-a")
        self.assertEqual(set(page["sections"]), {"world", "entertainment"})
        first, second = page["sections"]["world"]
        self.assertEqual([row["source"]["url"] for row in (first, second)], [DONGA, KHAN])
        self.assertTrue(first["untrusted_content"])
        self.assertNotIn("body", first)
        self.assertEqual((await self.page())["edition"], page["edition"])
        self.assertFalse(self.store.queued_segments("main"))
        title = "Correction"
        await refresh_news(self.air, self.root, articles)
        changed = await self.page()
        replacement = changed["sections"]["world"][0]
        self.assertEqual(replacement["title"], title)
        self.assertNotEqual(replacement["id"], first["id"])
        self.assertNotEqual(page["edition"], changed["edition"])
        with publisher_page() as fetch:
            self.assertTrue((await self.call(args={
                "action": "read_source", "item_id": first["id"], "channel": "main"}))["isError"])
            self.assertFalse(self.air.publisher_previews.jobs)
            fetch.assert_not_called()

    async def test_membership_selection_and_expiry_before_sync(self):
        self.cross_post()
        page = await self.page()
        self.assertEqual(list(page["sections"]), ["culture"])
        self.assertEqual(page["sections"]["culture"][0]["id"], self.item)
        self.feeds.write_text('{"version":1,"channels":{"main":["seoul"]}}')
        self.assertEqual(list((await self.page())["sections"]), ["local"])
        self.clock.advance(600)
        self.assertFalse((await self.page())["sections"])

    async def test_later_single_section_story_leaves_the_crosspost_for_the_other_section(self):
        self.feeds.write_text(json.dumps({"version": 1, "channels": {
            "main": ["khan-world", "khan-society"]}}))
        newest = KHAN[:-1] + "2"

        async def articles(key):
            shared = entry(KHAN + FEEDS[key].rss_suffix, PUBLISHED, dc=True, title="Shared")
            if key == "khan-world":
                return feed(shared, entry(newest, "2026-12-13T08:23:00+09:00", dc=True, title="World"))
            return feed(shared)

        await refresh_news(self.air, self.root, articles)
        sections = (await self.page())["sections"]
        self.assertEqual([row["source"]["url"] for row in sections["world"]], [newest])
        self.assertEqual([row["source"]["url"] for row in sections.get("society", [])], [KHAN])
        self.assertEqual(sections["society"][0]["source"]["source_id"], "khan-society")

    async def test_role_channel_and_read_only_boundary(self):
        for role, code in (("guest-c", "unauthorized_host"), ("host-b", "unauthorized_host"),
                           ("operator", "unauthorized_participant")):
            refused = await self.call(role, args=self.request)
            self.assertTrue(refused["isError"], role)
            self.assertEqual(refused["structuredContent"]["code"], code)
        grant = webhook_event_id("radio", "desk-news-ed", self.item)
        refused = await self.worker.call("lane_call", {
            "tool": "radio_newsroom", "arguments": self.request, "webhook_event_id": grant,
            "caller": {"kind": "keeper", "name": "news-ed"},
        })
        self.assertTrue(refused["isError"], refused)
        self.assertEqual(refused["structuredContent"]["code"], "unexpected_delivery")
        self.assertFalse((await self.page(channel="lounge"))["sections"])
        for invalid in ({"status": "pending"}, {"air_now": True}, {"offset": 1}):
            self.assertTrue((await self.call(args={**self.request, **invalid}))["isError"])
        self.assertFalse((await self.call())["isError"])
        page = await self.page()
        operator = await self.operator_press(self.request)
        self.assertEqual(operator["structuredContent"]["result"], page)
        marked, = page["sections"]["local"]
        self.assertEqual(marked["status"], "approved")
        self.assertNotIn("verified_at", marked["source"])
        self.feeds.write_text("{")
        self.assertTrue((await self.call(args=self.request))["isError"])
        self.feeds.unlink()
        self.assertFalse((await self.page())["sections"])

    async def test_headlines_accepts_optional_limit_and_validates_bounds(self):
        self.feeds.write_text(json.dumps({"version": 1, "channels": {
            "main": ["khan-world", "donga-world", "yonhap-entertainment"]}}))
        newest_url = "https://www.yna.co.kr/view/AKR20261213012300001"
        t_newest = formatdate(self.clock() - 10, usegmt=True)
        t_mid = formatdate(self.clock() - 30, usegmt=True)

        async def articles(key):
            if key == "khan-world":
                return feed(entry(KHAN + CAMPAIGN, PUBLISHED, dc=True, title="Oldest"))
            if key == "donga-world":
                return feed(entry(DONGA, t_mid, title="Middle"))
            return feed(entry(newest_url, t_newest, title="Newest"))

        await refresh_news(self.air, self.root, articles)
        full = await self.page("host-a")
        self.assertEqual(sum(len(rows) for rows in full["sections"].values()), 3)

        top_one = await self.page("host-a", limit=1)
        self.assertEqual(list(top_one["sections"]), ["entertainment"])
        self.assertEqual([row["source"]["url"] for row in top_one["sections"]["entertainment"]], [newest_url])
        self.assertNotEqual(top_one["edition"], full["edition"])

        top_two = await self.page("host-a", limit=2)
        self.assertEqual(sum(len(rows) for rows in top_two["sections"].values()), 2)
        self.assertEqual(
            [row["source"]["url"] for rows in top_two["sections"].values() for row in rows],
            [newest_url, DONGA],
        )

        # Limit >= available count returns the same full edition.
        all_capped = await self.page("host-a", limit=100)
        self.assertEqual(all_capped["sections"], full["sections"])
        self.assertEqual(all_capped["edition"], full["edition"])

        # Out-of-range or non-integer limits are refused cleanly.
        for bad in (0, -1, 101, "2", True):
            reply = await self.call("host-a", args={**self.request, "limit": bad})
            self.assertTrue(reply["isError"], f"expected error for limit={bad!r}")
