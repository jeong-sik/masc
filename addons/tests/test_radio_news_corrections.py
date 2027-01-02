"""An updated article invalidates its unplayed recommendation, script and reading."""

import asyncio
from email.utils import formatdate
import json
import sqlite3
from pathlib import Path
import sys
from unittest.mock import patch

sys.path.insert(0, str(Path(__file__).resolve().parent))
from test_radio_news_handoff import NewsDeskCase
from news_wire import NoPublication, PublisherPreview, sync_feeds
from radio_fixture import refresh_news
from store import RadioStore


class NewsCorrectionTests(NewsDeskCase):
    async def refresh(self, title="Concert postponed", *, culture=None, published_at=None,
                      offline=None, identifier=1, pause=None):
        stamp = formatdate(published_at or self.published, usegmt=True)

        async def fetch(key):
            if key == offline:
                raise OSError("offline")
            if pause:
                pause[0].set()
                await pause[1].wait()
            if key == "seoul-culture" and culture == "":
                return b"<rss><channel/></rss>"
            text = culture if key == "seoul-culture" and culture else title
            return (f"<rss><channel><item><link>https://mediahub.seoul.go.kr/archives/{identifier}</link>"
                    f"<title>{text}</title><pubDate>{stamp}</pubDate></item></channel></rss>").encode()

        await refresh_news(self.air, self.root, fetch)
        return await self.news()

    async def test_lookup_at_the_same_url_requires_the_corrected_id_and_edition(self):
        lookup = {"action": "lookup", "channel": "main",
                  "source_url": self.store.get_newsroom_item(self.item)["source"]["url"]}
        old = (await self.call("host-a", args=lookup))["structuredContent"]
        self.assertEqual(old["item_id"], self.item)
        changed, = (await self.refresh("Concert moved to Friday"))["leads"]
        # A newer article at /10 must not shadow the correction at /1.
        other = self.add_lead(10)
        other_url = self.store.get_newsroom_item(other)["source"]["url"]
        reply = await self.operator_press({**lookup, "source_url": other_url})
        neighbor = reply["structuredContent"]["result"]
        self.assertEqual((neighbor["item_id"], neighbor["source"]["url"]), (other, other_url))
        fresh = (await self.call(args=lookup))["structuredContent"]
        self.assertEqual((fresh["item_id"], fresh["title"]), (changed["id"], changed["title"]))
        self.assertEqual(fresh["source"]["url"], lookup["source_url"])
        self.assertNotEqual(old["edition"], fresh["edition"])
        request = {**self.recommend, "channel": "main", "item_id": fresh["item_id"], "edition": fresh["edition"]}
        for wrong in ({"item_id": self.item}, {"edition": old["edition"]}):
            self.assertTrue((await self.call(args={**request, **wrong}))["isError"])
            self.assertIsNone((await self.news())["editor_pick"])
        self.assertFalse((await self.call(args=request))["isError"])
        self.assertEqual((await self.news())["editor_pick"]["item_id"], changed["id"])
        self.assertEqual((await self.call("host-a", args=lookup))["structuredContent"], fresh)
        self.assertFalse(self.voice.calls)
        self.clock.advance(fresh["source"]["expires_at"] - self.clock())
        self.assertTrue((await self.call(args=lookup))["isError"])

    async def test_selecting_the_correcting_feed_releases_the_hold_at_its_original_deadline(self):
        before = self.store.get_newsroom_item(self.item)
        self.feeds.write_text('{"version":1,"channels":{"main":["seoul","seoul-culture"]}}')
        held = await self.refresh("New edition 1", culture="Postponed")
        self.assertFalse(held["leads"])
        self.assertEqual(held["refresh"]["conflicts"], 1)

        self.feeds.write_text('{"version":1,"channels":{"main":["seoul-culture"]}}')
        self.clock.advance(601)
        replacement, = (await self.refresh("Postponed"))["leads"]
        self.assertEqual(replacement["expires_at"], self.published + 72 * 3600)
        original = self.store.get_newsroom_item(self.item)
        self.assertEqual(original["source"], before["source"])
        self.assertEqual(original["superseded_by"], replacement["id"])

    async def test_late_feed_can_continue_review_after_a_partial_refresh(self):
        self.feeds.write_text('{"version":1,"channels":{"main":["seoul","seoul-culture"]}}')
        held = await self.refresh("Postponed", offline="seoul")
        self.assertFalse(held["leads"])
        self.feeds.write_text('{"version":1,"channels":{"main":["seoul-culture"]}}')
        replacement, = (await self.refresh("Postponed"))["leads"]
        self.assertEqual(replacement["title"], "Postponed")
        self.assertNotEqual(replacement["id"], self.item)

    async def test_correction_between_shows_retires_the_lead_without_alerting_an_empty_booth(self):
        first = await self.refresh("Open", identifier=2)
        lead, = (entry for entry in first["leads"] if entry["title"] == "Open")
        pick = {**self.recommend, "item_id": lead["id"]}
        self.assertFalse((await self.call(args=pick))["isError"])
        self.clock.advance(2 * 3600)
        before = self.store.pending_signals_count()
        await self.refresh("Closed", identifier=2)
        await self.refresh("Another story", identifier=3)
        self.assertEqual(self.store.pending_signals_count(), before)
        self.assertEqual(self.store.get_newsroom_item(lead["id"])["status"], "dismissed")
        self.assertTrue((await self.call(args=pick))["isError"])
        self.clock.advance(21 * 3600 + 50 * 60)
        stale = await self.news()
        self.assertFalse(stale["leads"])
        self.assertIsNone(stale["editor_pick"])
        corrected, = (await self.refresh("Closed", identifier=2))["leads"]
        self.assertEqual(corrected["title"], "Closed")
        self.assertNotEqual(corrected["id"], lead["id"])

    async def test_another_feed_can_resolve_an_initial_dispute_after_joining_late(self):
        self.cross_post()
        stamp = formatdate(self.published, usegmt=True)

        async def duplicates(key):
            titles = ["Open", "Closed"] if key == "seoul" else []
            items = "".join(f"<item><title>{title}</title><link>https://mediahub.seoul.go.kr/archives/2</link>"
                            f"<pubDate>{stamp}</pubDate></item>" for title in titles)
            return f"<rss><channel>{items}</channel></rss>".encode()

        await refresh_news(self.air, self.root, duplicates)
        await self.refresh("Closed", identifier=2, offline="seoul")
        self.feeds.write_text('{"version":1,"channels":{"main":["seoul-culture"]}}')
        news = await self.refresh("Closed", identifier=2)
        self.assertEqual(news["refresh"]["new_items"], 1)
        self.assertIn("Closed", [lead["title"] for lead in news["leads"]])

    async def test_fresh_review_and_new_id_without_extending_the_deadline(self):
        self.assertFalse((await self.call())["isError"])
        before = self.store.get_newsroom_item(self.item)
        self.clock.advance(30)
        update = await self.refresh()
        self.assertIsNone(update["editor_pick"])
        replacement, = update["leads"]
        self.assertNotEqual(replacement["id"], self.item)
        self.assertEqual(replacement["title"], "Concert postponed")
        self.assertEqual(replacement["expires_at"], before["source"]["expires_at"])
        self.assertIsNone(self.store.get_newsroom_item(replacement["id"])["source"]["verified_at"])
        old = self.store.get_newsroom_item(self.item)
        self.assertEqual((old["status"], old["source"], old["title"]), ("dismissed", before["source"], before["title"]))
        self.assertEqual(old["superseded_by"], replacement["id"])
        self.assertTrue((await self.call())["isError"])
        self.assertEqual(update["refresh"]["new_items"], 1)
        again = await self.refresh()
        self.assertEqual(again["leads"], update["leads"])
        self.assertEqual(again["refresh"]["new_items"], 0)
        confirmed = await self.call(args={**self.recommend, "item_id": replacement["id"]})
        self.assertFalse(confirmed["isError"], confirmed)
        self.assertEqual((await self.news())["editor_pick"]["item_id"], replacement["id"])
        self.assertFalse(self.voice.calls)

    async def test_correction_pulls_queued_bulletin_only(self):
        stale = await self.queue_behind_presenter()
        presenter = self.store.current_segment("main")
        fresh = await self.refresh()
        self.assertEqual(self.store.current_segment("main")["id"], presenter["id"])
        self.assertEqual(self.store.get_segment(stale["id"])["status"], "cancelled")
        self.clock.advance(8)
        await self.air.tick()
        self.assertIsNone(self.store.get_segment(stale["id"])["started_at"])
        self.assertEqual(self.store.get_newsroom_item(self.item)["spoken_text"], stale["text"])
        self.assertEqual(len(fresh["leads"]), 1)

    async def test_started_bulletin_keeps_its_original_credit(self):
        queued = await self.queue_behind_presenter()
        self.clock.advance(8)
        await self.air.tick()
        before = self.store.get_newsroom_item(self.item)
        self.assertEqual(before["status"], "aired")
        self.assertEqual((await self.refresh())["leads"], [])
        self.assertEqual(self.store.get_newsroom_item(self.item), before)
        self.assertEqual(self.store.current_segment("main")["id"], queued["id"])

    async def test_corrected_aircheck_leaves_the_daily_notes_without_rewriting_history(self):
        self.cross_post()
        await self.queue_behind_presenter()
        self.clock.advance(8)
        await self.air.tick()
        self.clock.advance(8)
        await self.air.tick()
        before = self.store.get_newsroom_item(self.item)

        async def notes():
            result = await self.call("host-a", "radio_status", {"channel": "main", "discussion": True})
            return result["structuredContent"]["channel"]["today"]

        await self.refresh("New edition 1", culture="New   edition 1")
        self.assertEqual((await notes())["bulletin"]["url"], before["source"]["url"])
        update = await self.refresh("New edition 1", culture="Concert postponed")
        self.assertNotIn("bulletin", await notes())
        self.assertFalse(update["leads"])
        self.assertEqual(self.store.get_newsroom_item(self.item), before)
        # A late copy of the old headline cannot restore its reuse.
        await self.refresh("New edition 1")
        self.assertNotIn("bulletin", await notes())

    async def test_spacing_change_is_not_a_new_edition(self):
        self.assertFalse((await self.call())["isError"])
        repeated = await self.refresh("New  edition 1")
        self.assertEqual(repeated["editor_pick"]["item_id"], self.item)
        self.assertEqual(repeated["refresh"]["new_items"], 0)

    async def test_disagreeing_copies_hold_the_queue_until_the_feeds_agree(self):
        short_deadline = self.store.get_newsroom_item(self.item)["source"]["expires_at"]
        self.cross_post()
        queued = await self.queue_behind_presenter()
        before = self.store.get_newsroom_item(self.item)
        for keys in (["seoul", "seoul-culture"], ["seoul-culture", "seoul"]):
            self.feeds.write_text(json.dumps({"version": 1, "channels": {"main": keys}}))
            news = await self.refresh("New edition 1", culture="Concert postponed")
            self.assertFalse(news["leads"])
            self.assertIsNone(news["editor_pick"])
            self.assertEqual(news["refresh"]["new_items"], 0)
            self.assertEqual(news["refresh"]["conflicts"], 1)
            self.assertEqual(self.store.get_segment(queued["id"])["status"], "cancelled")
        self.assertFalse((await self.refresh(offline="seoul-culture"))["leads"])
        self.clock.advance(1)
        clear = await self.refresh()
        self.assertEqual(clear["refresh"]["new_items"], 1)
        replacement, = clear["leads"]
        self.assertNotEqual(replacement["id"], self.item)
        self.assertEqual(replacement["expires_at"], before["source"]["expires_at"])
        self.assertEqual(self.store.get_newsroom_item(self.item)["superseded_by"], replacement["id"])
        self.feeds.write_text(json.dumps({"version": 1, "channels": {"main": ["seoul"]}}))
        self.assertEqual((await self.news())["leads"][0]["expires_at"], short_deadline)
        self.assertFalse(list(self.store.db.execute("PRAGMA foreign_key_check")))

    async def test_changed_publication_does_not_refresh_or_air_the_prior_copy(self):
        queued = await self.queue_behind_presenter()
        seen = await self.refresh(published_at=self.published + 20)
        self.assertFalse(seen["leads"])
        self.assertEqual(self.store.get_segment(queued["id"])["status"], "cancelled")
        self.assertEqual(self.store.get_newsroom_item(self.item)["source"]["published_at"], self.published)
        self.clock.advance(601)
        self.assertFalse((await self.refresh())["leads"])

    async def test_explicit_withdrawal_cannot_reopen_a_disputed_article(self):
        self.cross_post()
        await self.refresh("New edition 1", culture="Concert cancelled")
        selection = self.feeds.read_bytes()
        self.feeds.unlink()
        sync_feeds(self.air, self.root)
        self.feeds.write_bytes(selection)
        self.assertFalse((await self.refresh())["leads"])

    async def test_failed_replacement_rolls_back_the_whole_queue_change(self):
        line = await self.queue_behind_presenter()
        old = self.store.get_newsroom_item(self.item)
        with patch.object(self.store, "_create_lead", side_effect=RuntimeError("interrupted")):
            with self.assertRaises(RuntimeError):
                await self.refresh()
        self.assertEqual(self.store.get_newsroom_item(self.item), old)
        self.assertEqual(self.store.get_segment(line["id"])["status"], "queued")
        self.assertEqual(len((await self.refresh())["leads"]), 1)

    async def test_correction_during_voice_render_cannot_attach_old_copy_to_the_new_id(self):
        synthesize = self.voice.synthesize

        async def revise(*args, **kwargs):
            audio = await synthesize(*args, **kwargs)
            await self.refresh()
            return audio

        self.voice.synthesize = revise
        stale = await self.call("host-a", args={
            "action": "resolve", "item_id": self.item, "air_now": True, "verified_source": True,
            "consent": True, "spoken_text": "Tonight in Seoul.",
        })
        self.assertTrue(stale["isError"])
        self.assertIsNone(self.store.current_segment("main"))
        self.assertFalse(self.store.queued_segments("main"))
        item, = (await self.news())["leads"]
        self.assertNotEqual(item["id"], self.item)
        self.assertIsNone(self.store.get_newsroom_item(item["id"])["spoken_text"])

    async def test_same_feed_conflict_does_not_hide_an_unrelated_story(self):
        queued = await self.queue_behind_presenter()

        async def feed(_):
            when = formatdate(self.published, usegmt=True)
            stories = [(1, "Concert postponed"), (2, "Museum opens"), (1, "New edition 1")]
            return ("<rss><channel>" + "".join(
                f"<item><title>{title}</title><link>https://mediahub.seoul.go.kr/archives/{key}</link>"
                f"<pubDate>{when}</pubDate></item>" for key, title in stories
            ) + "</channel></rss>").encode()

        await refresh_news(self.air, self.root, feed)
        self.assertEqual(self.store.get_segment(queued["id"])["status"], "cancelled")
        other, = (await self.news())["leads"]
        self.assertEqual(other["title"], "Museum opens")

    def test_reopening_early_conflicts_still_requires_a_complete_refresh(self):
        directory = self.root / "prior"
        directory.mkdir(mode=0o700)
        url = "https://mediahub.seoul.go.kr/archives/3"
        db = sqlite3.connect(directory / "radio.sqlite3")
        try:
            with db:
                db.execute("""CREATE TABLE news_initial_conflicts (
                    channel TEXT NOT NULL, url TEXT NOT NULL, published_at REAL NOT NULL,
                    PRIMARY KEY(channel, url))""")
                db.execute("INSERT INTO news_initial_conflicts VALUES ('main',?,?)", (url, self.published))
        finally:
            db.close()
        desk = RadioStore(directory)
        self.addCleanup(desk.close)
        desk.withdraw_feeds({"main": ("seoul", "seoul-culture")}, self.clock())
        source = self.store.get_newsroom_item(self.item)["source"]
        article = {**source, "title": "Updated", "url": url}
        self.assertEqual(desk.accept_news_copies("main", [article], self.clock(), complete=False), (None, True))
        self.assertIsNotNone(desk.accept_lead("main", article, self.clock()))

    async def test_first_conflict_survives_a_partial_poll(self):
        self.cross_post()
        conflict = await self.refresh("Open", culture="Closed", identifier=2)
        self.assertEqual(conflict["refresh"]["conflicts"], 1)
        incomplete = await self.refresh("Open", identifier=2, offline="seoul-culture")
        self.assertEqual([x["id"] for x in incomplete["leads"]], [self.item])
        self.assertEqual(incomplete["refresh"]["new_items"], 0)
        clear = await self.refresh("Open", identifier=2)
        self.assertEqual(clear["refresh"]["new_items"], 1)

    async def test_removing_every_source_withdraws_a_first_seen_conflict_too(self):
        self.cross_post()
        await self.refresh("Open", culture="Closed", identifier=2)
        selection = self.feeds.read_bytes()
        self.feeds.unlink()
        sync_feeds(self.air, self.root)
        self.feeds.write_bytes(selection)
        restored = await self.refresh("Open", identifier=2)
        self.assertFalse(restored["leads"])
        self.assertEqual(restored["refresh"]["new_items"], 0)

    async def test_two_stale_but_disagreeing_copies_cannot_leave_a_third_reading_queued(self):
        self.cross_post()
        await self.refresh("Delayed")
        current, = (await self.refresh("Closed"))["leads"]
        self.recommend["item_id"] = self.item = current["id"]
        queued = await self.queue_behind_presenter()
        conflicting = await self.refresh("New edition 1", culture="Delayed")
        self.assertEqual(conflicting["refresh"]["conflicts"], 1)
        self.assertEqual(self.store.get_segment(queued["id"])["status"], "cancelled")
        self.clock.advance(8)
        await self.air.tick()
        self.assertIsNone(self.store.get_segment(queued["id"])["started_at"])

    async def test_only_feeds_carrying_the_revised_title_can_extend_its_window(self):
        deadline = self.store.get_newsroom_item(self.item)["source"]["expires_at"]
        self.cross_post()
        fresh, = (await self.refresh(culture=""))["leads"]
        self.assertEqual(fresh["publisher"], "내 손안에 서울")
        self.assertEqual(fresh["expires_at"], deadline)
        self.feeds.write_text(json.dumps({"version": 1, "channels": {"main": ["seoul-culture"]}}))
        self.assertEqual((await self.news())["leads"], [])

    async def test_a_retired_headline_does_not_reappear_when_one_copy_lags(self):
        first = await self.refresh("Concert postponed")
        self.assertEqual(first["refresh"]["new_items"], 1)
        stale = await self.refresh("New edition 1")
        self.assertEqual(stale["refresh"]["new_items"], 0)
        self.assertFalse(any(t["title"] == "New edition 1" for t in stale["leads"]))
        next_poll = await self.refresh("Concert postponed")
        self.assertEqual(next_poll["leads"], first["leads"])
        self.assertEqual(next_poll["refresh"]["new_items"], 0)

    async def test_out_of_order_refresh_cannot_overwrite_a_newer_result_at_the_same_clock_time(self):
        started, resume = asyncio.Event(), asyncio.Event()
        late = asyncio.create_task(self.refresh("Delay", pause=(started, resume)))
        try:
            await started.wait()
            fresh = await self.refresh("Cancelled")
        finally:
            resume.set()
            await late
        self.assertEqual((await self.news()), fresh)

    async def test_ineligible_date_is_evidence_against_playing_an_old_reading(self):
        queued = await self.queue_behind_presenter()
        changed = await self.refresh(published_at=self.clock() + 60)
        self.assertEqual(changed["refresh"]["conflicts"], 1)
        self.assertEqual(self.store.get_segment(queued["id"])["status"], "cancelled")
        self.clock.advance(8)
        await self.air.tick()
        self.assertIsNone(self.store.get_segment(queued["id"])["started_at"])

    async def test_past_the_deadline_date_can_withdraw_but_not_add_a_lead(self):
        queued = await self.queue_behind_presenter()
        await self.refresh(published_at=self.clock() - 86400)
        self.assertEqual(self.store.get_segment(queued["id"])["status"], "cancelled")
        other = await self.refresh(published_at=self.clock() - 86400, identifier=2)
        self.assertFalse(other["leads"])
        self.assertEqual(other["refresh"]["new_items"], 0)

    async def test_a_fresh_check_after_a_dispute_does_not_return_cached_words(self):
        self.cross_post()
        args = {"action": "read_source", "channel": "main", "item_id": self.item}
        pages = [PublisherPreview(text, NoPublication.MISSING) for text in ("Before", "After")]
        with patch("news_wire.read_preview", side_effect=pages) as read:
            for expected in ("Before", "After"):
                check = (await self.call(args=args))["structuredContent"]
                self.assertEqual(check["state"], "checking")
                await asyncio.gather(*(job for _, job in self.air.publisher_previews.jobs.values()))
                result = (await self.call(args=args))["structuredContent"]
                self.assertEqual(result["publisher_summary"], expected)
                if expected == "Before":
                    await self.refresh("New edition 1", culture="Concert postponed")
                    current, = (await self.refresh("New edition 1"))["leads"]
                    args["item_id"] = current["id"]
            self.assertEqual(read.await_count, 2)
