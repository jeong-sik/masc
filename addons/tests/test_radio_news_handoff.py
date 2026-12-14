"""An editor can pass a checked story to the booth without requesting playout."""

from pathlib import Path
import json
import sys
import tempfile
import unittest
from email.utils import formatdate
from unittest.mock import patch

sys.path.insert(0, str(Path(__file__).resolve().parent))
from test_radio_realtime_ops import FakeClock, FakeVoice, STATION_TOML
from air import AirEngine
from models import LiveConfig
from search import TrackSearcher
from store import RadioStore
from worker import RadioWorker


class NewsHandoffTests(unittest.IsolatedAsyncioTestCase):
    def setUp(self):
        work = tempfile.TemporaryDirectory()
        self.addCleanup(work.cleanup)
        self.root = Path(work.name)
        self.station = self.root / "station.toml"
        self.schedule = STATION_TOML.replace("[participants]", '[participants]\nnews_editor = "news-ed"')
        self.station.write_text(self.schedule)
        self.feeds = self.root / "news-feeds.json"
        self.feeds.write_text(json.dumps({"version": 1, "channels": {"main": ["seoul"]}}))
        self.clock = FakeClock(1797153000)  # 2026-12-13 18:10 KST
        self.cfg = LiveConfig(self.root)
        self.store = RadioStore(self.root / "state")
        self.addCleanup(self.store.close)
        self.voice = FakeVoice(self.store.audio_dir)
        self.air = AirEngine(self.store, self.cfg, self.voice, clock=self.clock)
        self.addAsyncCleanup(self.air.shutdown)
        search = TrackSearcher(self.store, allow_youtube=False, allow_live_network=False)
        self.worker = RadioWorker(self.store, self.cfg, search, self.air)
        self.item = self.add_lead(1)
        self.published = self.store.get_newsroom_item(self.item)["source"]["published_at"]
        self.recommend = {"action": "resolve", "item_id": self.item, "status": "approved",
                          "verified_source": True}

    def add_lead(self, key):
        return self.store.accept_lead("main", {
            "title": f"New edition {key}", "url": f"https://mediahub.seoul.go.kr/archives/{key}",
            "publisher": "Seoul", "source_id": "seoul",
            "published_at": self.clock() - 100 + key, "expires_at": self.clock() + 600,
        }, self.clock())

    async def call(self, actor="news-ed", tool="radio_newsroom", args=None):
        req = {"tool": tool, "arguments": self.recommend if args is None else args,
               "caller": {"kind": "keeper", "name": actor}}
        return await self.worker.call("lane_call", req)

    async def news(self, who="host-a", channel="main"):
        response = await self.call(who, "radio_status", {"channel": channel})
        self.assertFalse(response.get("isError"), response)
        return response["structuredContent"]["channel"]["news"]

    async def test_desk_recommendation_is_separate_from_headlines_and_airing(self):
        for i in range(2, 6):
            self.add_lead(i)
        before = (await self.news())["leads"]
        self.assertNotIn(self.item, {lead["id"] for lead in before})
        result = await self.call()
        self.assertFalse(result.get("isError"), result)
        seen = await self.news()
        self.assertEqual(seen["leads"], before)
        self.assertEqual(seen["editor_pick"]["item_id"], self.item)
        self.assertNotIn("note", seen["editor_pick"])
        self.assertEqual(seen["editor_pick"]["editor"], "news-ed")
        self.assertEqual(seen["editor_pick"]["checked_at"], self.clock())
        self.assertTrue(seen["editor_pick"]["untrusted_content"])
        self.assertFalse(self.voice.calls)
        self.assertIsNone(self.store.get_newsroom_item(self.item)["source"]["verified_at"])
        self.assertFalse(self.store.pending_signals_count())

    async def test_generic_approval_does_not_claim_a_desk_check(self):
        result = await self.call(args={"action": "resolve", "item_id": self.item, "status": "approved"})
        self.assertFalse(result.get("isError"), result)
        self.assertIsNone((await self.news()).get("editor_pick"))

    async def test_time_slot_without_changing_publication_or_triggering_the_mic(self):
        now = int(self.clock())
        for first, last in ((now, now), (now + 4, now + 3), (now, now + 601), (now - 2, now - 1),
                            (now - 101, now + 4), (True, now + 2), (now, now + 3.5)):
            result = await self.call(args={**self.recommend, "recommend_from": first, "recommend_until": last})
            self.assertTrue(result["isError"], result)
            self.assertEqual(self.store.get_newsroom_item(self.item)["status"], "pending")
        result = await self.call(args={**self.recommend, "recommend_from": now + 5, "recommend_until": now + 20})
        self.assertFalse(result.get("isError"), result)
        self.assertIsNone((await self.news())["editor_pick"])
        self.clock.advance(5)
        pick = (await self.news())["editor_pick"]
        self.assertEqual((pick["recommend_from"], pick["recommend_until"]), (now + 5, now + 20))
        self.clock.advance(15)
        current = await self.news()
        self.assertIsNone(current["editor_pick"])
        self.assertEqual(current["leads"][0]["expires_at"], now + 600)
        self.assertFalse(self.voice.calls)
        self.assertFalse(self.store.pending_signals_count())

    async def test_editor_replaced_while_approving_cannot_overwrite_the_new_desk(self):
        retire = self.store.retire_news

        def replace_editor(now, **options):
            retire(now, **options)
            self.station.write_text(self.schedule.replace('news_editor = "news-ed"', 'news_editor = "news-cal"'))

        self.store.retire_news = replace_editor
        self.assertTrue((await self.call())["isError"])
        self.assertEqual(self.store.get_newsroom_item(self.item)["status"], "pending")
        self.assertIsNone((await self.news())["editor_pick"])

    async def test_a_late_recommendation_cannot_replace_a_valid_one(self):
        self.assertFalse((await self.call())["isError"])
        before = (await self.news())["editor_pick"]
        retire = self.store.retire_news

        def advance(now, **options):
            retire(now, **options)
            self.clock.advance(2)

        self.store.retire_news = advance
        result = await self.call(args={**self.recommend, "recommend_until": int(self.clock()) + 1})
        self.assertTrue(result["isError"])
        self.assertEqual((await self.news())["editor_pick"], before)

    def cross_post(self):
        self.feeds.write_text(json.dumps({"version": 1, "channels": {"main": ["seoul", "seoul-culture"]}}))
        item = self.store.get_newsroom_item(self.item)
        self.store.accept_lead("main", {
            **item["source"], "title": item["title"], "expires_at": self.clock() + 900,
            "publisher": "Seoul culture", "source_id": "seoul-culture",
        }, self.clock())

    async def test_no_early_retirement_when_the_remaining_feed_has_a_later_known_deadline(self):
        self.cross_post()
        self.assertFalse((await self.call())["isError"])
        self.store.withdraw_feeds({"main": ("seoul",)}, self.clock())
        self.feeds.write_text('{"version":1,"channels":{"main":["seoul-culture"]}}')
        self.clock.advance(600)
        before = self.store.db.total_changes
        news = await self.news()
        self.assertEqual(news["leads"][0]["publisher"], "Seoul culture")
        self.assertEqual(news["editor_pick"]["recommend_until"], self.clock() + 300)
        self.assertEqual(before, self.store.db.total_changes)
        await self.air.tick()
        item = self.store.get_newsroom_item(self.item)
        self.assertEqual(item["status"], "approved")
        self.assertEqual(item["source"]["expires_at"], self.clock() + 300)
        self.clock.advance(300)
        self.assertIsNone((await self.news())["editor_pick"])
        await self.air.tick()
        self.assertEqual(self.store.get_newsroom_item(self.item)["status"], "expired")

    async def test_one_remaining_source_is_projected_on_read_and_committed_at_start(self):
        self.cross_post()
        self.assertFalse((await self.call())["isError"])
        self.assertEqual((await self.news())["editor_pick"]["recommend_until"], self.clock() + 900)
        basic = json.dumps({"version": 1, "channels": {"main": ["seoul"]}})
        self.feeds.write_text(basic)
        before = self.store.db.total_changes
        news = await self.news()
        self.assertEqual(news["editor_pick"]["source"]["publisher"], "Seoul")
        self.assertEqual(news["editor_pick"]["recommend_until"], self.clock() + 600)
        self.assertEqual(news["leads"][0]["publisher"], "Seoul")
        self.assertEqual(news["leads"][0]["expires_at"], self.clock() + 600)
        self.assertEqual(before, self.store.db.total_changes)
        self.cross_post()
        self.assertFalse((await self.call("host-a", "radio_speak", {
            "text": "Good morning.", "channel": "main", "consent": True,
        }))["isError"])
        read = await self.call("host-a", args={
            "action": "resolve", "item_id": self.item, "air_now": True, "consent": True,
            "spoken_text": "The city reports a new schedule.", "verified_source": True,
        })
        self.assertFalse(read.get("isError"), read)
        self.feeds.write_text(basic)
        self.clock.advance(8)
        await self.air.tick()
        playing = self.air.public_on_air("main")["playing"]
        self.assertEqual(playing["title"], "Seoul")
        self.assertEqual(playing["source"]["expires_at"], self.clock() + 592)

    async def news_with_change_after_headlines(self, change):
        read_leads = self.store.unreported_leads

        def after_headlines(*args, **kwargs):
            leads = read_leads(*args, **kwargs)
            change()
            return leads

        with patch.object(self.store, "unreported_leads", after_headlines):
            return await self.news()

    async def test_headlines_and_recommendation_share_the_feed_selection_for_one_status(self):
        self.cross_post()
        self.assertFalse((await self.call())["isError"])
        news = await self.news_with_change_after_headlines(
            lambda: self.feeds.write_text('{"version":1,"channels":{"main":["seoul"]}}'))
        lead, = news["leads"]
        self.assertEqual(lead["publisher"], "Seoul culture")
        self.assertEqual(news["editor_pick"]["source"]["publisher"], lead["publisher"])
        self.assertEqual(news["editor_pick"]["recommend_until"], lead["expires_at"])
        updated = await self.news()
        self.assertEqual(updated["editor_pick"]["source"]["publisher"], "Seoul")
        self.assertEqual(updated["editor_pick"]["recommend_until"], self.clock() + 600)

    async def test_a_recommendation_expiring_during_status_uses_the_headline_clock(self):
        self.assertFalse((await self.call())["isError"])
        self.clock.advance(599)
        news = await self.news_with_change_after_headlines(lambda: self.clock.advance(1))
        self.assertEqual(news["leads"][0]["expires_at"], self.clock())
        self.assertIsNotNone(news["editor_pick"])
        self.assertEqual(news["editor_pick"]["item_id"], self.item)
        self.assertTrue((await self.call())["isError"])
        updated = await self.news()
        self.assertFalse(updated["leads"])
        self.assertIsNone(updated["editor_pick"])

    async def test_recovery_during_status_restores_the_pick_on_the_next_read(self):
        self.assertFalse((await self.call())["isError"])
        valid = self.feeds.read_bytes()
        self.feeds.write_text("{")
        news = await self.news_with_change_after_headlines(lambda: self.feeds.write_bytes(valid))
        self.assertTrue(news["config_error"])
        self.assertIsNone(news["editor_pick"])
        self.assertEqual((await self.news())["editor_pick"]["item_id"], self.item)

    async def test_approval_and_queue_use_the_same_publication_and_deadline_as_the_booth(self):
        self.cross_post()
        self.feeds.write_text('{"version":1,"channels":{"main":["seoul"]}}')
        result = await self.call()
        self.assertFalse(result.get("isError"), result)
        expected = result["structuredContent"]["item"]["source"]
        self.assertEqual(expected["publisher"], "Seoul")
        self.assertEqual(expected["expires_at"], self.clock() + 600)
        before = self.store.db.total_changes
        args = {"action": "list", "status": "approved", "limit": 1}
        row, = (await self.call(args=args))["structuredContent"]["items"]
        self.assertEqual(row["source"], expected)
        self.clock.advance(601)
        self.assertFalse((await self.call(args=args))["structuredContent"]["items"])
        row, = (await self.call(args={**args, "status": "expired"}))["structuredContent"]["items"]
        self.assertEqual(row["source"], expected)
        self.assertEqual(self.store.db.total_changes, before)

    async def test_reopening_a_known_cross_post_restores_only_its_original_deadline(self):
        self.cross_post()
        self.store.withdraw_feeds({"main": ("seoul",)}, self.clock())
        self.clock.advance(599)
        self.assertFalse((await self.call())["isError"])
        self.assertEqual((await self.news())["editor_pick"]["recommend_until"], self.clock() + 301)
        read = await self.call("host-a", args={
            "action": "resolve", "item_id": self.item, "air_now": True, "consent": True,
            "spoken_text": "The city published a concert announcement.", "verified_source": True,
        })
        self.assertFalse(read.get("isError"), read)
        playing = self.air.public_on_air("main")["playing"]
        self.assertEqual(playing["title"], "Seoul culture")
        self.assertEqual(playing["source"]["expires_at"], self.clock() + 301)

    async def test_only_the_assigned_desk_or_operator_can_record_a_source_check(self):
        for who in ("host-a", "host-b", "news-cal", "guest-c"):
            self.assertTrue((await self.call(who))["isError"], who)
        for change in ({"verified_source": False}, {"verified_source": 1}, {"status": "dismissed"},
                       {"action": "submit"}, {"action": "list"}, {"channel": "lounge"},
                       {"editor_note": "Private desk copy"}, {"body": "Private desk copy"},
                       {"air_now": True}, {"spoken_text": "Copy"}, {"consent": True}):
            args = {**self.recommend, "recommend_until": int(self.clock()) + 60, **change}
            self.assertTrue((await self.call(args=args))["isError"], change)
        self.assertEqual(self.store.get_newsroom_item(self.item)["status"], "pending")
        result = await self.worker.call("lane_operator", {"tool": "radio_newsroom", "arguments": self.recommend})
        self.assertFalse(result.get("isError"), result)
        pick = (await self.news())["editor_pick"]
        self.assertIsNone(pick["editor"])
        self.assertEqual(pick["item_id"], self.item)
        self.assertEqual(pick["source"]["url"], "https://mediahub.seoul.go.kr/archives/1")
        self.assertFalse(self.voice.calls)

    async def test_the_check_is_not_exposed_to_listeners_panels_or_other_microphones(self):
        self.assertFalse((await self.call())["isError"])
        for actor in ("guest-c", "host-b"):
            self.assertIsNone((await self.news(actor))["editor_pick"])
        self.assertIsNone((await self.news("news-ed", "lounge"))["editor_pick"])
        self.assertEqual((await self.news("news-cal"))["editor_pick"]["item_id"], self.item)
        for view in (self.air.public_on_air("main"),
                     await self.call("guest-c", args={"action": "list", "status": "all"})):
            self.assertNotIn("editor_pick", str(view))
        self.station.write_text(self.schedule.replace('news_editor = "news-ed"', 'news_editor = "news-cal"'))
        self.assertIsNone((await self.news())["editor_pick"])
        self.assertTrue((await self.call())["isError"])
        self.assertFalse((await self.call("news-cal"))["isError"])
        self.assertEqual((await self.news())["editor_pick"]["editor"], "news-cal")

    async def test_latest_check_does_not_refresh_expiry_or_outrank_a_withdrawal(self):
        self.assertFalse((await self.call())["isError"])
        other = self.add_lead(2)
        self.clock.advance(2)
        self.assertFalse((await self.call(args={**self.recommend, "item_id": other}))["isError"])
        self.assertEqual((await self.news())["editor_pick"]["item_id"], other)
        self.assertFalse((await self.call(args={
            "action": "resolve", "item_id": other, "status": "dismissed",
        }))["isError"])
        self.assertEqual((await self.news())["editor_pick"]["item_id"], self.item)
        self.clock.advance(597)
        self.assertFalse((await self.call())["isError"])
        self.assertEqual((await self.news())["editor_pick"]["source"]["expires_at"], self.clock() + 1)
        self.clock.advance(1)
        self.assertIsNone((await self.news())["editor_pick"])
        self.assertTrue((await self.call())["isError"])

    async def test_source_and_role_are_checked_between_refreshes(self):
        self.assertFalse((await self.call())["isError"])
        for spec in ("{", '{"version":1,"channels":{}}'):
            self.feeds.write_text(spec)
            self.assertIsNone((await self.news())["editor_pick"])
            self.assertTrue((await self.call())["isError"])
        self.feeds.write_text(json.dumps({"version": 1, "channels": {"main": ["seoul"]}}))
        self.store.db.execute("UPDATE newsroom_items SET title='Revised headline' WHERE id=?", (self.item,))
        self.assertIsNone((await self.news())["editor_pick"])
        self.assertFalse((await self.call())["isError"])
        self.assertEqual((await self.news())["editor_pick"]["title"], "Revised headline")
        self.station.unlink()
        self.assertIsNone((await self.news())["editor_pick"])
        self.assertTrue((await self.call())["isError"])

    async def test_presenter_still_checks_and_contributes_original_words(self):
        self.assertFalse((await self.call())["isError"])
        read = {"action": "resolve", "item_id": self.item, "air_now": True,
                "verified_source": True, "consent": True, "spoken_text": "Seoul announced the schedule today."}
        for change in ({"verified_source": False}, {"consent": False}, {"spoken_text": "New edition 1"}):
            self.assertTrue((await self.call("host-a", args={**read, **change}))["isError"], change)
        self.assertFalse(self.voice.calls)
        result = await self.call("host-a", args=read)
        self.assertFalse(result.get("isError"), result)
        self.assertIsNone((await self.news())["editor_pick"])
        public = self.air.public_on_air("main")["playing"]
        self.assertEqual(public["text"], read["spoken_text"])
        self.assertEqual(public["source"]["verified_at"], self.clock())
        self.assertNotIn("editor_pick", str(public))

    async def test_reservation_exposes_the_next_eligible_recommendation(self):
        prior = self.add_lead(6)
        self.assertFalse((await self.call(args={**self.recommend, "item_id": prior}))["isError"])
        self.air.wired_outputs = {"mic-host-a", "script_review", "script-host-a", "desk-news-ed"}
        self.assertFalse((await self.call())["isError"])
        sent = await self.call("host-a", args={
            "action": "resolve", "item_id": self.item, "air_now": True, "delivery": "scripted",
            "verified_source": True, "consent": True, "spoken_text": "Today Seoul announced a new programme.",
        })
        self.assertFalse(sent.get("isError"), sent)
        self.assertEqual((await self.news())["editor_pick"]["item_id"], prior)
        self.assertTrue((await self.call())["isError"])
        self.assertFalse(self.voice.calls)

    async def test_check_again_after_audio_generation(self):
        self.assertFalse((await self.call())["isError"])
        original = self.voice.synthesize
        words = "The afternoon concert starts at four."

        async def during_recording(*args, **kwargs):
            audio = await original(*args, **kwargs)
            self.feeds.unlink()
            return audio

        self.voice.synthesize = during_recording
        sent = await self.call("host-a", args={
            "action": "resolve", "item_id": self.item, "air_now": True, "spoken_text": words,
            "verified_source": True, "consent": True,
        })
        self.assertTrue(sent["isError"])
        self.assertIsNone((await self.news())["editor_pick"])
        self.assertFalse(self.store.queued_segments("main"))
        self.assertIsNone(self.store.current_segment("main"))
        self.assertIsNone(self.store.get_newsroom_item(self.item)["source"]["verified_at"])

    async def test_withdrawn_feed_refuses_an_old_pick_even_before_the_next_sync(self):
        self.assertFalse((await self.call())["isError"])
        self.feeds.unlink()
        for delivery in ("ad_lib", "scripted"):
            sent = await self.call("host-a", args={
                "action": "resolve", "item_id": self.item, "air_now": True, "delivery": delivery,
                "verified_source": True, "consent": True, "spoken_text": "Today Seoul announced a concert.",
            })
            self.assertTrue(sent["isError"])
        self.assertFalse(self.voice.calls)
        self.assertIsNone((await self.news())["editor_pick"])

    async def queue_behind_presenter(self):
        self.assertFalse((await self.call())["isError"])
        self.assertFalse((await self.call("host-a", "radio_speak", {
            "text": "Here is the morning programme.", "channel": "main", "consent": True,
        }))["isError"])
        sent = await self.call("host-a", args={
            "action": "resolve", "item_id": self.item, "air_now": True, "verified_source": True,
            "consent": True, "spoken_text": "Today Seoul announced a concert.",
        })
        self.assertFalse(sent.get("isError"), sent)
        queued, = self.store.queued_segments("main")
        return queued

    async def test_unreadable_configuration_preserves_the_verified_queue(self):
        queued = await self.queue_behind_presenter()
        deadline = self.store.get_newsroom_item(self.item)["source"]["expires_at"]
        self.feeds.write_text("{")
        self.clock.advance(8)
        await self.air.tick()
        self.assertIsNotNone(self.store.get_segment(queued["id"])["started_at"])
        self.assertEqual(self.store.bulletin_source(queued["id"])["expires_at"], deadline)

    async def test_invalid_selection_preserves_the_pick_but_cannot_extend_it(self):
        self.assertFalse((await self.call())["isError"])
        before = await self.news()
        valid = self.feeds.read_bytes()
        self.feeds.write_text('{"version": 1, "channels": {"main": ["unknown"]}}')
        seen = await self.news()
        self.assertTrue(seen["config_error"])
        self.assertIsNone(seen["editor_pick"])
        self.assertEqual(seen["leads"], before["leads"])
        refused = await self.call("host-a", args={
            "action": "resolve", "item_id": self.item, "air_now": True, "verified_source": True,
            "consent": True, "spoken_text": "A new request during a read failure.",
        })
        self.assertTrue(refused["isError"])
        self.assertFalse(self.voice.calls)
        item, = (await self.call(args={"action": "list", "status": "approved"}))["structuredContent"]["items"]
        self.assertEqual(item["id"], self.item)
        self.feeds.write_bytes(valid)
        self.assertEqual((await self.news())["editor_pick"], before["editor_pick"])
        self.feeds.write_text("{")
        self.clock.advance(600)
        await self.air.tick()
        self.assertIsNone((await self.news())["editor_pick"])
        self.assertEqual(self.store.get_newsroom_item(self.item)["status"], "expired")

    async def test_deleting_a_feed_while_the_microphone_is_busy_stops_the_next_bulletin(self):
        queued = await self.queue_behind_presenter()
        self.feeds.unlink()
        self.clock.advance(8)
        await self.air.tick()
        self.assertIsNone(self.store.get_segment(queued["id"])["started_at"])
        self.assertIsNone(self.store.bulletin_source(queued["id"]))

    async def refresh(self, title="Concert postponed", *, culture=None, published_at=None, offline=None):
        from news_wire import refresh_news
        stamp = formatdate(published_at or self.published, usegmt=True)

        async def fetch(key):
            if key == offline:
                raise OSError("offline")
            text = culture if key == "seoul-culture" and culture else title
            return (f"<rss><channel><item><link>https://mediahub.seoul.go.kr/archives/1</link>"
                    f"<title>{text}</title><pubDate>{stamp}</pubDate></item></channel></rss>").encode()

        await refresh_news(self.air, self.root, fetch)
        return await self.news()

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
        from news_wire import sync_feeds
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
        from news_wire import refresh_news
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
