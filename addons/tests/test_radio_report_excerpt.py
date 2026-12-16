"""A timing proposal is private until the specific presentation has been reviewed."""

import json
from pathlib import Path
import sys
from unittest.mock import patch

sys.path.insert(0, str(Path(__file__).resolve().parent))
from test_radio_news_handoff import NewsDeskCase
from air import AirEngine
from models import SignalKind
from patchbay_signal import event_id
from search import TrackSearcher
from store import RadioStore
from worker import RadioWorker


SOURCE = {"channel_url": "https://www.youtube.com/@report", "credit": "지역 방송"}
REPORT = {
    "video_id": "ABCDEFGHIJK", "published_on": "2026-12-10",
    "transcript_url": "https://report.example.org/story/4",
    "corroboration_url": "https://museum.example.org/exhibitions/5",
    "before": "개관일 안내", "passage": "관장이 관람객 동선을 설명한다.", "after": "다음 전시 소개",
    "start_ms": 31500, "end_ms": 48200, "duration_ms": 126000,
}
INTRO = {"text": "전시실을 거꾸로 걸어 보니 출구에서 입구까지 이야기가 달라졌습니다.",
         "consent": True, "delivery": "scripted", "channel": "main"}


class ReportTests(NewsDeskCase):
    def setUp(self):
        super().setUp()
        self.slot = {"channel": "main", "slot_start": int(self.clock()) - 600}
        self.policy = self.root / "report-sources.json"
        self.policy.write_text(json.dumps({"publishers": {"report.example.org": SOURCE}}))
        self.worker = RadioWorker(self.store, self.cfg, TrackSearcher(self.store), self.air)

    async def brief(self):
        result = await self.call(args={"action": "brief", **self.slot})
        self.assertFalse(result["isError"], result)
        return result["structuredContent"]

    async def prepare(self, **changes):
        revision = (await self.brief())["brief_revision"]
        return await self.call(args={"action": "prepare", **self.slot, "brief_revision": revision,
                                     "body": "동선이 바뀌면 작품도 다르게 보일까요?", **changes})

    async def ready(self):
        with patch("report_excerpt.youtube_metadata", return_value={"author_url": SOURCE["channel_url"]}) as fetch:
            result = await self.prepare(excerpt=REPORT)
        self.assertFalse(result["isError"], result)
        fetch.assert_called_once_with(REPORT["video_id"])
        return result["structuredContent"]["preparation"]["excerpt"]

    async def submit(self, excerpt):
        response = await self.call("host-a", "radio_speak", {**INTRO, "excerpt_id": excerpt["id"]})
        self.assertFalse(response["isError"], response)
        receipt = response["structuredContent"]
        cue, = [s for s in self.store.due_signals(self.clock()) if s["kind"] == SignalKind.SCRIPT_REVIEW]
        return {"script_id": receipt["script_id"], "revision": receipt["revision"],
                "webhook_event_id": event_id("radio", cue["binding"], cue["id"])}

    async def editor(self, ref, **args):
        event = ref["webhook_event_id"]
        return await self.worker.call("lane_call", {
            "caller": {"kind": "keeper", "name": "news-cal"}, "webhook_event_id": event,
            "tool": "radio_script_review" if args else "radio_scripts",
            "arguments": {**ref, **args} if args else {"webhook_event_id": event},
        })

    async def test_recover_unread_review_does_not_count_the_excerpt_producer_as_its_reviewer(self):
        self.air.wired_outputs = {"script_review", "script-host-a"}
        self.station.write_text(self.schedule.replace("[station]", "[station]\nrecover_unread_reviews = true"))
        self.cfg.reload_strict()
        self.air.controller_attached()
        excerpt = await self.ready()
        ref = await self.submit(excerpt)
        grant = ref["webhook_event_id"]
        first, = [row for row in self.store.due_signals(self.clock()) if row["kind"] == SignalKind.SCRIPT_REVIEW]
        self.store.mark_signal_delivered(first["id"], grant, self.clock())
        envelope = {"caller": {"kind": "keeper", "name": excerpt["prepared_by"]}, "webhook_event_id": grant}
        read = await self.worker.call("lane_call", {
            **envelope, "tool": "radio_scripts", "arguments": {"webhook_event_id": grant},
        })
        self.assertFalse(read["isError"], read)
        refused = await self.worker.call("lane_call", {
            **envelope, "tool": "radio_script_review",
            "arguments": {**ref, "decision": "approve", "verified_excerpt_id": excerpt["id"]},
        })
        self.assertTrue(refused["isError"], refused)
        self.air.controller_attached()
        self.air.scripts.reconcile("main", self.clock())
        second, = [row for row in self.store.due_signals(self.clock()) if row["kind"] == SignalKind.SCRIPT_REVIEW]
        self.assertNotEqual(first["id"], second["id"])
        self.assertEqual(json.loads(second["payload_json"])["script_id"], ref["script_id"])

    async def test_requires_a_real_cut_surrounding_context_and_confirmed_uploader(self):
        initial = await self.brief()
        self.assertEqual(initial["excerpt_sources"]["report.example.org"], SOURCE)
        with patch("report_excerpt.youtube_metadata", return_value={"author_url": SOURCE["channel_url"]}) as fetch:
            for change in ({"before": ""}, {"after": None}, {"passage": " "}, {"video_id": "invalid"},
                           {"published_on": "2026-12-14"}, {"start_ms": True}, {"end_ms": 31500},
                           {"end_ms": 126001}, {"start_ms": 0, "end_ms": 126000},
                           {"transcript_url": "https://report.example.org.other.example/story"},
                           {"corroboration_url": REPORT["transcript_url"]}):
                with self.subTest(change=change):
                    result = await self.prepare(excerpt={**REPORT, **change})
                    self.assertTrue(result["isError"], result)
            fetch.assert_not_called()
            fetch.return_value = {"author_name": SOURCE["credit"], "author_url": SOURCE["channel_url"] + "2"}
            self.assertTrue((await self.prepare(excerpt=REPORT))["isError"])
            fetch.return_value = None
            self.assertTrue((await self.prepare(excerpt=REPORT))["isError"])
        self.assertEqual(initial, await self.brief())
        self.assertIsNone(self.store.get_track(REPORT["video_id"]))

    async def test_lookup_cannot_override_a_new_brief_or_a_withdrawn_source(self):
        async def race(*_):
            self.assertFalse((await self.prepare(body="새 기획"))["isError"])
            return {"author_url": SOURCE["channel_url"]}

        with patch("report_excerpt.asyncio.to_thread", side_effect=race):
            self.assertTrue((await self.prepare(excerpt=REPORT))["isError"])
        self.assertEqual((await self.brief())["preparation"]["body"], "새 기획")

        def remove(_):
            self.policy.unlink()
            return {"author_url": SOURCE["channel_url"]}

        with patch("report_excerpt.youtube_metadata", side_effect=remove):
            self.assertTrue((await self.prepare(excerpt=REPORT))["isError"])
        self.assertNotIn("excerpt", (await self.brief())["preparation"])

    async def test_a_commission_can_include_a_report_but_a_late_lookup_cannot_cross_its_start(self):
        self.clock.advance(-1200)
        self.air.wired_outputs = {"desk-news-cal"}
        self.station.write_text(self.schedule.replace('title = "Evening Talk"',
                                                      'title = "Evening Talk"\nmusic_editor = "news-cal"'))
        self.cfg.reload_strict()
        self.air.briefs.request_music()
        self.assertEqual((await self.brief())["music_editor"], "news-cal")
        first = await self.ready()

        async def at_start(*_):
            self.clock.advance(1200)
            return {"author_url": SOURCE["channel_url"]}

        with patch("report_excerpt.asyncio.to_thread", side_effect=at_start):
            refused = await self.prepare(excerpt={**REPORT, "start_ms": 33000})
        self.assertEqual(refused["structuredContent"]["code"], "stale_brief")
        self.assertEqual((await self.brief())["preparation"]["excerpt"], first)

    async def test_one_proposal_is_shared_privately_and_bound_to_its_script(self):
        excerpt = await self.ready()
        result = await self.call("guest-c", "radio_status", {"channel": "main", "discussion": True})
        self.assertEqual(result["structuredContent"]["channel"]["show"]["preparation"]["excerpt"], excerpt)
        other = await self.call("host-b", "radio_status", {"channel": "main"})
        self.assertNotIn(REPORT["video_id"], str(other))
        for value in ({"excerpt_id": "f" * 64}, {"excerpt_id": excerpt["id"], "delivery": "ad_lib"}):
            self.assertTrue((await self.call("host-a", "radio_speak", {**INTRO, **value}))["isError"])
        ref = await self.submit(excerpt)
        detail = (await self.editor(ref))["structuredContent"]
        self.assertEqual(detail["excerpt"], excerpt)
        self.assertNotIn(REPORT["video_id"], str(self.store.due_signals(self.clock())))
        self.assertNotIn(REPORT["video_id"], str(self.air.public_on_air("main")))
        for args in ({}, {"verified_excerpt_id": "a" * 64}):
            self.assertTrue((await self.editor(ref, decision="approve", **args))["isError"])
        self.assertFalse(self.voice.calls)
        self.assertFalse(self.store.queued_segments())
        ok = await self.editor(ref, decision="approve", verified_excerpt_id=excerpt["id"])
        self.assertFalse(ok["isError"], ok)
        self.assertIsNone(self.store.get_track(REPORT["video_id"]))
        self.assertNotIn(REPORT["video_id"], str(self.voice.calls))

    async def test_producer_cannot_approve_their_own_cut_and_music_research_survives(self):
        self.enable_listener()
        music = {"discovery": {"artist": "여울", "title": "다음 마디", "publisher": "발매사",
                               "url": "https://label.example/record", "fact": "같은 음반의 두 번째 곡",
                               "reason": "달라진 동선처럼 같은 선율을 다른 악기가 받는다."}}
        saved = await self.prepare(music_sources=music)
        self.assertFalse(saved["isError"], saved)
        excerpt = await self.ready()
        self.assertEqual(excerpt["prepared_by"], "news-ed")
        self.assertEqual((await self.brief())["preparation"]["music_research"]["sources"], music)
        ref = await self.submit(excerpt)
        event = ref["webhook_event_id"]
        rejected = await self.worker.call("lane_call", {
            "caller": {"kind": "keeper", "name": "news-ed"}, "webhook_event_id": event,
            "tool": "radio_script_review",
            "arguments": {**ref, "decision": "approve", "verified_excerpt_id": excerpt["id"]},
        })
        self.assertTrue(rejected["isError"])
        self.assertFalse(self.voice.calls)
        self.assertNotIn("report_excerpt", self.air.public_on_air("main"))
        approved = await self.editor(ref, decision="approve", verified_excerpt_id=excerpt["id"])
        self.assertFalse(approved["isError"], approved)
        await self.air.tick()
        self.assertNotIn("music_research", self.air.public_on_air("main"))

    async def test_a_replacement_even_with_the_same_words_retires_pending_review(self):
        old = await self.ready()
        ref = await self.submit(old)
        new = await self.ready()
        self.assertNotEqual(old["id"], new["id"])
        failed = await self.editor(ref, decision="approve", verified_excerpt_id=old["id"])
        self.assertTrue(failed["isError"])
        self.assertFalse(self.voice.calls)
        await self.air.tick()
        draft = await self.call("host-a", "radio_scripts", {"script_id": ref["script_id"]})
        self.assertEqual(draft["structuredContent"]["cancellation_reason"], "excerpt_withdrawn")

    def enable_listener(self):
        self.policy.write_text(json.dumps({"publishers": {"report.example.org": SOURCE}, "listener_playback": True}))

    async def test_only_the_approved_aired_range_is_public_and_a_fresh_brief_removes_it(self):
        self.enable_listener()
        excerpt = await self.ready()
        ref = await self.submit(excerpt)
        self.assertNotIn("report_excerpt", self.air.public_on_air("main"))
        result = await self.editor(ref, decision="approve", verified_excerpt_id=excerpt["id"])
        self.assertFalse(result["isError"], result)
        await self.air.tick()
        broadcast = self.air.public_on_air("main")
        self.assertEqual(broadcast["playing"]["text"], INTRO["text"])
        self.assertEqual(broadcast["report_excerpt"], {
            "segment_id": broadcast["playing"]["id"], "current": True, "credit": SOURCE["credit"],
            **{k: REPORT[k] for k in ("video_id", "published_on", "start_ms", "end_ms", "duration_ms")},
        })
        self.assertNotIn("report_excerpt", self.air.public_on_air("lounge"))
        self.assertFalse((await self.prepare())["isError"])
        self.assertNotIn("report_excerpt", self.air.public_on_air("main"))

    async def test_private_review_does_not_turn_public_if_enabled_later(self):
        excerpt = await self.ready()
        ref = await self.submit(excerpt)
        self.enable_listener()
        result = await self.editor(ref, decision="approve", verified_excerpt_id=excerpt["id"])
        self.assertFalse(result["isError"], result)
        await self.air.tick()
        broadcast = self.air.public_on_air("main")
        self.assertEqual(broadcast["playing"]["text"], INTRO["text"])
        self.assertNotIn("report_excerpt", broadcast)

    async def test_truncated_metadata_leaves_the_prior_brief_intact(self):
        from http.client import IncompleteRead
        excerpt = await self.ready()
        with patch("search._NO_REDIRECT_OPENER.open") as upstream:
            response = upstream.return_value.__enter__.return_value
            response.status = 200
            response.read.side_effect = IncompleteRead(b"")
            refused = await self.prepare(excerpt=REPORT)
            self.assertTrue(refused["isError"])
            self.assertEqual(refused["structuredContent"]["code"], "unconfirmed_channel")
        self.assertEqual((await self.brief())["preparation"]["excerpt"], excerpt)

    async def test_recovery_keeps_the_same_review_and_honors_withdrawal_before_playout(self):
        self.enable_listener()
        excerpt = await self.ready()
        ref = await self.submit(excerpt)
        self.air.reconcile_on_boot()
        self.assertEqual((await self.editor(ref))["structuredContent"]["excerpt"], excerpt)
        self.assertFalse((await self.prepare())["isError"])
        self.air.reconcile_on_boot()
        draft = await self.call("host-a", "radio_scripts", {"script_id": ref["script_id"]})
        self.assertEqual(draft["structuredContent"]["cancellation_reason"], "excerpt_withdrawn")

    async def test_station_restart_checks_an_approved_line_before_its_first_start(self):
        await self.air.speak(actor="host-a", channel="main", text="앞 이야기입니다.", consent=True)
        self.enable_listener()
        excerpt = await self.ready()
        ref = await self.submit(excerpt)
        ok = await self.editor(ref, decision="approve", verified_excerpt_id=excerpt["id"])
        self.assertFalse(ok["isError"], ok)
        voice, = self.store.queued_segments("main")
        self.assertNotIn("report_excerpt", self.air.public_on_air("main"))
        await self.air.shutdown()
        for enabled in (True, False):
            fresh = RadioStore(self.root / "state")
            self.addCleanup(fresh.close)
            engine = AirEngine(fresh, self.cfg, self.voice, clock=self.clock)
            self.addAsyncCleanup(engine.shutdown)
            RadioWorker(fresh, self.cfg, TrackSearcher(fresh, allow_youtube=enabled), engine)
            engine.reconcile_on_boot()
            self.assertEqual(fresh.get_segment(voice["id"])["status"], "queued" if enabled else "cancelled")
            self.assertNotIn("report_excerpt", engine.public_on_air("main"))
            await engine.shutdown()

    async def test_station_policy_and_roster_gate_network_access(self):
        revision = (await self.brief())["brief_revision"]
        with patch("report_excerpt.youtube_metadata") as lookup:
            refused = await self.call("guest-c", args={"action": "prepare", **self.slot, "body": "취재",
                                                      "brief_revision": revision, "excerpt": REPORT})
            self.assertTrue(refused["isError"])
            self.worker = RadioWorker(self.store, self.cfg, TrackSearcher(self.store, allow_youtube=False), self.air)
            self.assertNotIn("excerpt_sources", await self.brief())
            self.assertTrue((await self.prepare(excerpt=REPORT))["isError"])
            lookup.assert_not_called()

    async def test_references_follow_their_own_line_and_respect_an_embargo(self):
        self.enable_listener()
        excerpt = await self.ready()
        ref = await self.submit(excerpt)
        ok = await self.editor(ref, decision="approve", verified_excerpt_id=excerpt["id"])
        self.assertFalse(ok["isError"], ok)
        await self.air.tick()
        first = self.air.public_on_air("main")["report_excerpt"]
        self.station.write_text(self.schedule.replace("[station]", '[station]\nunavailable_youtube_embeds = ["ABCDEFGHIJK"]'))
        self.cfg.reload_strict()
        self.assertNotIn("report_excerpt", self.air.public_on_air("main"))
        self.station.write_text(self.schedule)
        self.cfg.reload_strict()
        await self.air.speak(channel="main", actor="host-a", text="이제 다음 주제로 갑니다.", consent=True)
        self.clock.advance(9)
        await self.air.tick()
        later = self.air.public_on_air("main")
        self.assertNotEqual(later["playing"]["id"], first["segment_id"])
        self.assertEqual(later["report_excerpt"], {**first, "current": False})
        self.store.record_channel_closure("main", self.clock())
        self.assertNotIn("report_excerpt", self.air.public_on_air("main"))
