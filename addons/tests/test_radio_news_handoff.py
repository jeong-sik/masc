"""An editor can pass a checked story to the booth without requesting playout."""

from pathlib import Path
import json
import sys
import tempfile
import unittest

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
        self.notes = {"action": "resolve", "item_id": self.item, "status": "approved",
                      "editor_note": "Private desk angle", "verified_source": True}

    def add_lead(self, key):
        return self.store.accept_lead("main", {
            "title": f"New edition {key}", "url": f"https://mediahub.seoul.go.kr/archives/{key}",
            "publisher": "Seoul", "source_id": "seoul",
            "published_at": self.clock() - 100 + key, "expires_at": self.clock() + 600,
        }, self.clock())

    async def call(self, actor="news-ed", tool="radio_newsroom", args=None):
        req = {"tool": tool, "arguments": self.notes if args is None else args,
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
        self.assertEqual(seen["editor_pick"]["note"], "Private desk angle")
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

    async def test_only_the_assigned_desk_or_operator_can_record_a_source_check(self):
        for who in ("host-a", "host-b", "news-cal", "guest-c"):
            self.assertTrue((await self.call(who))["isError"], who)
        for change in ({"verified_source": False}, {"verified_source": 1}, {"status": "dismissed"},
                       {"action": "submit"}, {"action": "list"}, {"channel": "lounge"},
                       {"editor_note": " "}, {"editor_note": "x" * 481},
                       {"air_now": True}, {"spoken_text": "Copy"}, {"consent": True}):
            self.assertTrue((await self.call(args={**self.notes, **change}))["isError"], change)
        self.assertEqual(self.store.get_newsroom_item(self.item)["status"], "pending")
        result = await self.worker.call("lane_operator", {"tool": "radio_newsroom", "arguments": self.notes})
        self.assertFalse(result.get("isError"), result)
        pick = (await self.news())["editor_pick"]
        self.assertIsNone(pick["editor"])
        self.assertEqual(pick["note"], self.notes["editor_note"])
        self.assertEqual(pick["source"]["url"], "https://mediahub.seoul.go.kr/archives/1")
        self.assertFalse(self.voice.calls)

    async def test_not_exposed_to_listeners_panels_or_other_microphones(self):
        self.assertFalse((await self.call())["isError"])
        for actor in ("guest-c", "host-b"):
            self.assertIsNone((await self.news(actor))["editor_pick"])
        self.assertIsNone((await self.news("news-ed", "lounge"))["editor_pick"])
        self.assertEqual((await self.news("news-cal"))["editor_pick"]["item_id"], self.item)
        for view in (self.air.public_on_air("main"),
                     await self.call("guest-c", args={"action": "list", "status": "all"})):
            self.assertNotIn(self.notes["editor_note"], str(view))
        self.station.write_text(self.schedule.replace('news_editor = "news-ed"', 'news_editor = "news-cal"'))
        self.assertIsNone((await self.news())["editor_pick"])
        self.assertTrue((await self.call())["isError"])
        self.assertFalse((await self.call("news-cal"))["isError"])
        self.assertEqual((await self.news())["editor_pick"]["editor"], "news-cal")

    async def test_latest_check_does_not_refresh_expiry_or_outrank_a_withdrawal(self):
        self.assertFalse((await self.call())["isError"])
        other = self.add_lead(2)
        self.clock.advance(2)
        self.assertFalse((await self.call(args={**self.notes, "item_id": other}))["isError"])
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
        for change in ({"verified_source": False}, {"consent": False}, {"spoken_text": "Private desk angle"},
                       {"spoken_text": "Private   desk\nangle", "delivery": "scripted"}):
            self.assertTrue((await self.call("host-a", args={**read, **change}))["isError"], change)
        self.assertFalse(self.voice.calls)
        result = await self.call("host-a", args=read)
        self.assertFalse(result.get("isError"), result)
        self.assertIsNone((await self.news())["editor_pick"])
        public = self.air.public_on_air("main")["playing"]
        self.assertEqual(public["text"], read["spoken_text"])
        self.assertEqual(public["source"]["verified_at"], self.clock())
        self.assertNotIn(self.notes["editor_note"], str(public))

    async def test_open_script_reservation_hides_the_pitch_and_prevents_a_second_edit(self):
        self.air.wired_outputs = {"mic-host-a", "script_review", "script-host-a", "desk-news-ed"}
        self.assertFalse((await self.call())["isError"])
        sent = await self.call("host-a", args={
            "action": "resolve", "item_id": self.item, "air_now": True, "delivery": "scripted",
            "verified_source": True, "consent": True, "spoken_text": "Today Seoul announced a new programme.",
        })
        self.assertFalse(sent.get("isError"), sent)
        self.assertIsNone((await self.news())["editor_pick"])
        self.assertTrue((await self.call())["isError"])
        self.assertFalse(self.voice.calls)

    async def test_check_again_after_audio_generation(self):
        self.assertFalse((await self.call())["isError"])
        original = self.voice.synthesize
        words = "New note during recording."

        async def during_recording(*args, **kwargs):
            audio = await original(*args, **kwargs)
            response = await self.call(args={**self.notes, "editor_note": words})
            self.assertFalse(response.get("isError"), response)
            return audio

        self.voice.synthesize = during_recording
        sent = await self.call("host-a", args={
            "action": "resolve", "item_id": self.item, "air_now": True, "spoken_text": words,
            "verified_source": True, "consent": True,
        })
        self.assertTrue(sent["isError"])
        self.assertEqual((await self.news())["editor_pick"]["note"], words)
        self.assertFalse(self.store.queued_segments("main"))
        self.assertIsNone(self.store.current_segment("main"))
        self.assertIsNone(self.store.get_newsroom_item(self.item)["source"]["verified_at"])
