"""An editor can pass a checked story to the booth without requesting playout."""

from pathlib import Path
import json
import sys
import tempfile
import tomllib
import unittest
from unittest.mock import patch

sys.path.insert(0, str(Path(__file__).resolve().parent))
from test_radio_realtime_ops import FakeClock, FakeVoice, STATION_TOML
from air import AirEngine
from models import LiveConfig, NewsroomKind
from radio_fixture import publisher_page
from radio_mcp import HostResult, frame_bytes
from search import TrackSearcher
from stdio_decider import ExchangeFailure
from store import RadioStore
from worker import RadioWorker


class NewsDeskCase(unittest.IsolatedAsyncioTestCase):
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
        from radio_fixture import attach_station_host
        attach_station_host(self, self.worker)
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

    async def operator_press(self, args):
        reply = await self.worker.call("lane_operator", {"tool": "radio_newsroom", "arguments": args})
        self.assertIsInstance(reply, HostResult)
        self.assertFalse(reply["isError"], reply)
        payload = reply["structuredContent"]
        self.assertEqual(payload["status"], "confirmed")
        self.assertEqual(payload["io.github.jeong-sik/masc.observation-effect"], "reads_only")
        return reply

    async def news(self, who="host-a", channel="main"):
        response = await self.call(who, "radio_status", {"channel": channel})
        self.assertFalse(response.get("isError"), response)
        return response["structuredContent"]["channel"]["news"]

    def cross_post(self):
        self.feeds.write_text(json.dumps({"version": 1, "channels": {"main": ["seoul", "seoul-culture"]}}))
        item = self.store.get_newsroom_item(self.item)
        self.store.accept_lead("main", {
            **item["source"], "title": item["title"], "expires_at": self.clock() + 900,
            "publisher": "Seoul culture", "source_id": "seoul-culture",
        }, self.clock())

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


class DeadlineTests(NewsDeskCase):
    def setUp(self):
        super().setUp()
        self.request = {"action": "leads", "channel": "main"}

    async def page(self, actor="news-ed", **changes):
        result = await self.call(actor, args={**self.request, **changes})
        self.assertFalse(result.get("isError"), result)
        return result["structuredContent"]

    async def test_news_pages_do_not_bypass_a_missing_or_failed_host(self):
        url = self.store.get_newsroom_item(self.item)["source"]["url"]
        host = self.worker.station_host
        for args in (self.request, {"action": "headlines", "channel": "main"},
                     {"action": "lookup", "channel": "main", "source_url": url}):
            with self.subTest(action=args["action"]):
                with patch.object(self.worker, "station_host", None):
                    missing = await self.worker.call("lane_operator", {"tool": "radio_newsroom", "arguments": args})
                failure = missing["structuredContent"]
                self.assertEqual(failure["status"], "failed_before_effect")
                self.assertEqual(failure["result"]["code"], "unavailable")
                with patch.object(host, "request_until", return_value=ExchangeFailure.EXITED) as exchange:
                    lost = await self.call(args=args)
                    exchange.assert_awaited_once()
                self.assertTrue(lost["isError"], lost)
                self.assertEqual(lost["structuredContent"]["code"], "unavailable")
                self.assertEqual(lost["_meta"]["io.github.jeong-sik/masc.lane.failure"],
                                 {"class": "runtime_failure", "effect": "proven_pre_effect"})
                with patch.object(host, "request_until", return_value=ExchangeFailure.LATE) as exchange:
                    late = await self.worker.call("lane_operator", {"tool": "radio_newsroom", "arguments": args})
                    exchange.assert_awaited_once()
                self.assertEqual(late["structuredContent"]["status"], "failed_before_effect")
                self.assertEqual(late["structuredContent"]["result"]["code"], "unavailable")
                recovered = await self.call(args=args)
                self.assertIsInstance(recovered, HostResult)
                self.assertFalse(recovered["isError"], recovered)

    async def test_a_reported_edit_and_a_lost_write_are_not_read_failures(self):
        host = self.worker.station_host
        contradictory = json.dumps({
            "reply": {"isError": False, "structuredContent": {}},
            "settings_changed": True, "signals_ready": False,
        }).encode()
        for tool, arguments, result in (
            ("radio_newsroom", self.request, contradictory),
            ("radio_shifts", {"action": "book", "channel": "main"}, ExchangeFailure.EXITED),
        ):
            with self.subTest(tool=tool), patch.object(host, "request_until", return_value=result) as exchange:
                lost = await self.call(tool=tool, args=arguments)
                exchange.assert_awaited_once()
                self.assertTrue(lost["isError"], lost)
                self.assertEqual(lost["_meta"]["io.github.jeong-sik/masc.lane.failure"],
                                 {"class": "runtime_failure", "effect": "effect_outcome_unknown"})

    async def test_wire_lookup_is_local_channel_scoped_and_never_confirms_the_source(self):
        article = self.store.get_newsroom_item(self.item)
        url = article["source"]["url"]
        lookup = {"action": "lookup", "channel": "main", "source_url": url}
        with publisher_page() as fetch:
            for role in ("guest-c", "host-b"):
                self.assertTrue((await self.call(role, args=lookup))["isError"])
            for bad in ({"source_url": url + "?another"}, {"channel": "lounge"}, {"item_id": self.item},
                        {"air_now": True}, {"action": "list"}, {"source_url": 1}):
                self.assertTrue((await self.call(args={**lookup, **bad}))["isError"], bad)
            self.cross_post()
            for role in ("host-a", "news-ed"):
                saved = (await self.call(role, args=lookup))["structuredContent"]
                self.assertEqual((saved["item_id"], saved["source"]["url"]), (self.item, url))
                self.assertEqual(saved["source"]["expires_at"], self.clock() + 900)
                self.assertIsNone(saved["source"]["verified_at"])
            self.feeds.write_text('{"version":1,"channels":{"main":["seoul"]}}')
            remaining = (await self.call(args=lookup))["structuredContent"]
            self.assertEqual(remaining["edition"], saved["edition"])
            self.assertEqual(remaining["source"]["expires_at"], self.clock() + 600)
            self.feeds.unlink()
            self.assertTrue((await self.call(args=lookup))["isError"])
            self.assertFalse(self.air.publisher_previews.jobs)
            fetch.assert_not_called()
        self.assertEqual(self.store.get_newsroom_item(self.item)["status"], "pending")
        self.assertFalse(self.voice.calls)

    async def test_wrong_bulletin_cannot_receive_checked_copy_or_its_credit(self):
        story = self.store.get_newsroom_item(self.item)
        selection = (await self.call("host-a", args={
            "action": "lookup", "channel": "main", "source_url": story["source"]["url"],
        }))["structuredContent"]
        wrong = self.add_lead(2)
        other = self.store.create_newsroom_item(
            channel="main", kind=NewsroomKind.BULLETIN, author="news-ed", title="Studio note",
            body="An unrelated bulletin.", priority=5, now=self.clock(),
        )
        air = {"action": "resolve", "channel": "main", "item_id": selection["item_id"],
               "edition": selection["edition"], "verified_source": True, "air_now": True, "consent": True,
               "spoken_text": "The city has confirmed a new concert date."}
        missing = {k: v for k, v in air.items() if k != "edition"}
        for bad in ({**air, "item_id": wrong}, {**air, "item_id": other["id"]},
                    {**missing, "item_id": other["id"]}, {**missing, "channel": "lounge"},
                    {**air, "verified_source": False}, {**air, "consent": False},
                    {**air, "air_now": False, "status": "approved"}):
            self.assertTrue((await self.call("host-a", args=bad))["isError"], bad)
        self.assertFalse(self.voice.calls)
        self.assertFalse(self.store.queued_segments())
        self.assertFalse((await self.call("host-a", args=air))["isError"])
        playing = self.air.public_on_air("main")["playing"]
        self.assertEqual(playing["source"]["url"], story["source"]["url"])
        self.assertEqual(self.store.get_newsroom_item(self.item)["status"], "aired")
        for item_id in (wrong, other["id"]):
            self.assertEqual(self.store.get_newsroom_item(item_id)["status"], "pending")

    async def test_deadlines_cover_old_stories_and_refuse_mismatched_pages(self):
        later = self.store.accept_lead("main", {
            "title": "Later deadline", "url": "https://mediahub.seoul.go.kr/archives/5",
            "publisher": "Seoul", "source_id": "seoul",
            "published_at": self.clock() - 10, "expires_at": self.clock() + 900,
        }, self.clock())
        for key in (2, 3):
            self.add_lead(key)
        self.assertNotIn(self.item, {r["id"] for r in (await self.news())["leads"]})
        first = await self.page("host-a", limit=3)
        self.assertEqual((first["total"], first["next_offset"]), (4, 3))
        self.assertIn(self.item, {r["id"] for r in first["leads"]})
        next_page = {**self.request, "offset": 3, "edition": first["edition"]}
        last = await self.page(**next_page)
        self.assertEqual([r["id"] for r in last["leads"]], [later])
        self.assertIsNone(last["next_offset"])
        for invalid in ({"offset": 1}, {**next_page, "status": "approved"},
                        {**next_page, "channel": "lounge"}, {"status": "aired"}, {"air_now": True}):
            self.assertTrue((await self.call(args={**self.request, **invalid}))["isError"])
        self.clock.advance(600)
        stale = await self.call(args=next_page)
        self.assertTrue(stale["isError"])
        self.assertEqual(stale["structuredContent"]["code"], "leads_changed")
        self.assertEqual([r["id"] for r in (await self.page())["leads"]], [later])

    async def test_deadlines_follow_feed_and_desk_authority(self):
        for role in ("guest-c", "host-b"):
            self.assertTrue((await self.call(role, args=self.request))["isError"])
        self.assertEqual((await self.page(channel="lounge"))["leads"], [])
        self.cross_post()
        page = await self.page()
        self.assertEqual(page["leads"][0]["source"]["expires_at"], self.clock() + 900)
        self.assertTrue(page["leads"][0]["untrusted_content"])
        self.feeds.write_text(json.dumps({"version": 1, "channels": {"main": ["seoul"]}}))
        self.assertTrue((await self.call(args={**self.request, "edition": page["edition"]}))["isError"])
        self.assertEqual((await self.page())["leads"][0]["source"]["expires_at"], self.clock() + 600)
        self.assertFalse((await self.call())["isError"])
        self.assertEqual((await self.page())["total"], 0)
        approved = await self.page(status="approved")
        self.assertEqual([r["id"] for r in approved["leads"]], [self.item])
        self.feeds.write_text("{")
        self.assertTrue((await self.call(args={**self.request, "status": "approved"}))["isError"])

    async def test_deadlines_fit_one_operator_frame_even_with_full_drafts_and_long_links(self):
        for i in range(100):
            self.store.create_newsroom_item(
                channel="main", kind=NewsroomKind.BULLETIN, author="news-ed", title="Private pitch",
                body="가" * 1200, spoken_text="나" * 480, priority=5, now=self.clock(),
            )
            self.store.accept_lead("main", {
                "title": "🎵" * 140, "url": "https://mediahub.seoul.go.kr/archives/" + "7" * 8192 + str(i),
                "source_id": "seoul", "publisher": "Seoul",
                "published_at": self.clock() - 5, "expires_at": self.clock() + 150,
            }, self.clock())
        result = await self.operator_press({**self.request, "limit": 100})
        page = result["structuredContent"]["result"]
        self.assertEqual((len(page["leads"]), page["total"], page["next_offset"]), (100, 101, 100))
        frame = frame_bytes({"id": 1, "jsonrpc": "2.0", "result": result})
        manifest = Path(__file__).resolve().parents[1] / "radio" / "lane.toml"
        self.assertLessEqual(len(frame), tomllib.loads(manifest.read_text())["resources"]["max_reply_bytes"])
        self.assertNotIn(b"Private pitch", frame)
        self.assertNotIn(b"spoken_text", frame)
        self.assertNotIn(b"/archives/", frame)
        self.assertEqual(self.store.get_newsroom_item(self.item)["status"], "pending")


class NewsHandoffTests(NewsDeskCase):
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
