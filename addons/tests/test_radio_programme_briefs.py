"""A running order is only a private suggestion for one programme occurrence."""

from contextlib import contextmanager
import json
from pathlib import Path
import sys
from unittest.mock import patch

sys.path.insert(0, str(Path(__file__).resolve().parent))
from test_radio_news_handoff import NewsDeskCase
from store import RadioStore


class PreparationTests(NewsDeskCase):
    def setUp(self):
        super().setUp()
        self.slot = {"channel": "main", "slot_start": int(self.clock()) - 600}
        self.copy = "오늘 첫 질문 후보. 발소리가 멎은 다음엔 누구 표정이 보이나요?"

    async def read(self, actor="news-ed", **change):
        reply = await self.call(actor, args={"action": "brief", **self.slot, **change})
        self.assertFalse(reply.get("isError"), reply)
        return reply["structuredContent"]

    async def write(self, revision, actor="news-ed", **change):
        request = {"action": "prepare", **self.slot, "brief_revision": revision, "body": self.copy, **change}
        reply = await self.call(actor, args=request)
        self.assertFalse(reply.get("isError"), reply)
        return reply["structuredContent"]

    async def status(self, actor="host-a", **args):
        reply = await self.call(actor, "radio_status", {"channel": "main", **args})
        self.assertFalse(reply.get("isError"), reply)
        return reply["structuredContent"]["channel"]

    async def test_sources_stay_with_the_occurrence_and_out_of_playout(self):
        self.clock.advance(-601)
        empty = await self.read()
        self.assertEqual(empty["music_window"], {
            "broadcast_month": "2026-12", "archive_month": "2006-12", "years_ago": 20,
        })
        song = {"artist": "여울", "title": "한 소절", "publisher": "주간 싱글",
                "url": "https://chart.example/2006/12/03", "date": "2006-12-03", "fact": "첫 진입"}
        notes = {"archive_chart": dict(song, market="영국", period="weekly", rank=19),
                 "review": dict(song, publisher="음악지", url="https://press.example/list",
                                date="2006-12-15", fact="한 필자가 연말에 고른 곡"),
                 "discovery": {"artist": "여울", "title": "다음 마디", "publisher": "발매사",
                               "url": "https://label.example/record", "fact": "같은 음반의 뒷면 두 번째 곡",
                               "reason": "처음 떠오르는 박자가 같은지 함께 들어 보기"}}
        saved = await self.write(empty["brief_revision"], music_sources=notes)
        research = saved["preparation"]["music_research"]
        self.assertEqual(research["sources"], notes)
        self.assertEqual(research["author"], "news-ed")
        self.assertTrue(research["untrusted_content"])
        self.assertEqual((await self.status())["next_show"]["preparation"]["music_research"], research)
        self.assertNotIn(song["url"], str(await self.status("host-b")))
        updated = await self.write(saved["brief_revision"], "host-a", body="선곡 전 질문")
        self.assertEqual(updated["preparation"]["music_research"], research)
        self.assertFalse(self.voice.calls)
        self.assertFalse(self.store.next_queued("main"))
        self.clock.advance(1)
        await self.air.speak(channel="main", actor="host-a", text="어느 쪽이 먼저 생각나요?",
                             consent=True, ask_guest="guest-c")
        inbox = await self.call("guest-c", "radio_inbox", {"include_history": False})
        question = inbox["structuredContent"]["questions"][0]
        self.assertEqual(question["show"]["preparation"]["music_research"], research)
        self.assertNotIn(song["url"], str(self.voice.calls))
        self.assertNotIn(song["url"], str(self.air.public_on_air("main")))
        self.assertNotIn(song["url"], str(await self.worker.call("lane_observe", {})))
        cleared = await self.write(updated["brief_revision"], music_sources={})
        self.assertNotIn("music_research", cleared["preparation"])
        self.assertNotIn(song["url"], str(await self.status()))
        self.assertTrue((await self.call(args={"action": "prepare", **self.slot, "body": self.copy,
                                              "brief_revision": saved["brief_revision"],
                                              "music_sources": notes}))["isError"])
        self.assertEqual(await self.read(), cleared)

    async def test_local_archive_month_is_checked_independently_of_year_end_reviews(self):
        before = await self.read(years_ago=10)
        self.assertEqual(before["music_window"]["archive_month"], "2016-12")
        hit = {"publisher": "월간 싱글", "artist": "여울", "title": "눈", "fact": "전월보다 상승",
               "url": "https://chart.example/201612", "date": "2016-12",
               "market": "한국", "period": "monthly", "rank": 2}
        saved = await self.write(before["brief_revision"], years_ago=10, music_sources={"archive_chart": hit})
        self.assertEqual((await self.read())["music_window"], before["music_window"])
        self.assertEqual((await self.read(years_ago=20))["music_window"]["archive_month"], "2006-12")
        args = {"action": "prepare", **self.slot, "brief_revision": saved["brief_revision"], "body": self.copy}
        for invalid in ({"archive_chart": dict(hit, date="2016-11")}, {"archive_chart": dict(hit, date="2016-13")},
                        {"archive_chart": dict(hit, rank=True)}, {"chart": dict(hit, market=" ")},
                        {"archive_chart": dict(hit, period="weekly")}, {"review": hit},
                        {"discovery": {"url": "https://label.example/lp"}}, {"chart": dict(hit, rank=0)},
                        {"chart": dict(hit, url="javascript:void(0)")}, {"chart": dict(hit, url="https://not here/")},
                        {"review": dict(hit, period="annual")}, {"press": hit}, None):
            with self.subTest(invalid=invalid):
                self.assertTrue((await self.call(args={**args, "music_sources": invalid}))["isError"])
        self.assertTrue((await self.call(args={"action": "brief", **self.slot, "years_ago": False}))["isError"])
        self.assertEqual(await self.read(), saved)
        self.assertTrue((await self.call(args={**args, "music_sources": {}, "years_ago": 10}))["isError"])
        cleared = await self.write(saved["brief_revision"], music_sources={})
        self.assertEqual(cleared["music_window"]["archive_month"], "2006-12")
        self.assertEqual(cleared, await self.read())
        restored = await self.write(cleared["brief_revision"], years_ago=10, music_sources={"archive_chart": hit})
        withdrawal = await self.call(args={"action": "withdraw_brief", **self.slot,
                                           "brief_revision": restored["brief_revision"]})
        withdrawn = withdrawal["structuredContent"]
        self.assertEqual(withdrawn["music_window"]["archive_month"], "2006-12")
        self.assertEqual(withdrawn, await self.read())
        self.assertFalse(self.voice.calls)
        self.assertFalse(self.store.next_queued("main"))

    async def test_upcoming_current_guest_and_next_day_without_playout(self):
        self.clock.advance(-601)
        before = await self.status()
        start = before["next_show"]["start"]
        self.assertEqual(start, self.slot["slot_start"])
        empty = await self.read("host-a")
        self.assertIsNone(empty["preparation"])
        change = await self.write(empty["brief_revision"])
        cue = change["preparation"]
        self.assertEqual((cue["body"], cue["author"], cue["untrusted_content"]), (self.copy, "news-ed", True))
        self.assertEqual((await self.status())["next_show"]["preparation"], cue)
        self.assertEqual((await self.status("guest-c"))["next_show"]["preparation"], cue)
        self.assertNotIn(self.copy, str(await self.status("host-b")))
        self.assertNotIn(self.copy, str(await self.status("guest-d", channel="lounge")))
        self.assertNotIn(self.copy, str((await self.status())["show"]))
        self.assertFalse(self.store.get_shift("main", start))
        self.assertFalse(self.voice.calls)
        for table in ("radio_scripts", "segments", "signals", "panel_asks"):
            self.assertEqual(self.store.db.execute(f"SELECT count(*) FROM {table}").fetchone()[0], 0)
        self.assertNotIn(self.copy, str(await self.call("host-b", args={"action": "list", "status": "all"})))
        self.clock.advance(1)
        self.assertEqual((await self.status(discussion=True))["show"]["preparation"], cue)
        self.assertNotIn(self.copy, str((await self.status())["next_show"]))
        self.assertNotIn(self.copy, json.dumps(self.air.public_on_air("main"), ensure_ascii=False))
        await self.air.speak(channel="main", actor="host-a", text="들리는 소리가 있나요?",
                             consent=True, ask_guest="guest-c")
        inbox = await self.call("guest-c", "radio_inbox", {"include_history": False})
        q = inbox["structuredContent"]["questions"][0]
        self.assertEqual(q["show"]["preparation"], cue)
        self.assertEqual(q["host_text"], "들리는 소리가 있나요?")
        self.assertNotIn(self.copy, str(self.voice.calls))
        self.assertNotIn(self.copy, json.dumps(self.air.public_on_air("main"), ensure_ascii=False))
        self.clock.advance(86400)
        self.assertNotIn(self.copy, str(await self.status()))
        self.assertTrue((await self.call(args={"action": "brief", **self.slot}))["isError"])

    async def test_same_time_two_channels_and_reopen(self):
        for channel, text in (("main", "봄 바다"), ("lounge", "음반의 뒷면")):
            initial = await self.read(channel=channel)
            await self.write(initial["brief_revision"], channel=channel, body=text)
        self.assertEqual((await self.status())["show"]["preparation"]["body"], "봄 바다")
        other = await self.status("host-b", channel="lounge")
        self.assertEqual(other["show"]["preparation"]["body"], "음반의 뒷면")
        restarted = RadioStore(self.root / "state")
        self.addCleanup(restarted.close)
        self.assertEqual(restarted.db.execute("SELECT count(*) FROM programme_briefs").fetchone()[0], 2)

    async def test_changed_schedule_and_stale_editor_do_not_replace_or_revive_copy(self):
        initial = await self.read()
        updated = await self.write(initial["brief_revision"], "host-a")
        stale = {"action": "prepare", **self.slot, "brief_revision": initial["brief_revision"], "body": "stale"}
        self.assertTrue((await self.call(args=stale))["isError"])
        self.assertEqual(await self.read(), updated)
        self.station.write_text(self.schedule.replace('title = "Evening Talk"',
                                                       'title = "Evening Talk"\ntopic = "New subject"'))
        self.cfg.reload_strict()
        self.assertNotIn(self.copy, str(await self.status()))
        stale["brief_revision"] = updated["brief_revision"]
        self.assertTrue((await self.call(args=stale))["isError"])
        new = await self.write((await self.read())["brief_revision"], body="새 주제")
        clear = {"action": "withdraw_brief", **self.slot, "brief_revision": new["brief_revision"]}
        self.assertFalse((await self.call(args=clear))["isError"])
        self.assertIsNone((await self.read())["preparation"])
        self.assertTrue((await self.call(args=clear))["isError"])
        self.station.write_text(self.schedule)
        self.cfg.reload_strict()
        self.assertNotIn("preparation", (await self.status())["show"])

    async def test_only_desk_or_assigned_presenter_can_change_it_and_never_air_it(self):
        initial = await self.read()
        args = {"action": "prepare", **self.slot, "brief_revision": initial["brief_revision"], "body": self.copy}
        for actor in ("host-b", "guest-c", "relief-e"):
            self.assertTrue((await self.call(actor, args=args))["isError"])
        for forbidden in ({"air_now": True, "consent": True}, {"spoken_text": "hello"}, {"slot_start": True},
                          {"slot_start": self.slot["slot_start"] + 1}, {"slot_start": 10**16}, {"channel": "lounge"},
                          {"action": "submit", "kind": "schedule_note", "title": "wrong"}, {"body": "x" * 1201}):
            with self.subTest(forbidden=list(forbidden)):
                self.assertTrue((await self.call(args={**args, **forbidden}))["isError"])
        self.assertEqual(initial, await self.read())
        self.assertFalse(self.voice.calls)
        self.assertFalse(self.store.next_queued("main"))

    async def test_an_accepted_substitute_needs_new_material_but_a_roster_tick_keeps_it(self):
        self.clock.advance(-901)
        first = await self.write((await self.read())["brief_revision"])
        swap = {"action": "book", "channel": "main", "slot_index": 0, "host": "relief-e"}
        booking = await self.worker.call("lane_operator", {"tool": "radio_shifts", "arguments": swap})
        self.assertEqual(booking["structuredContent"]["status"], "confirmed", booking)
        self.assertNotIn(self.copy, str(await self.status("relief-e")))
        self.assertTrue((await self.call("host-a", args={"action": "brief", **self.slot}))["isError"])
        self.assertTrue((await self.call("relief-e", args={
            "action": "prepare", **self.slot, "brief_revision": first["brief_revision"], "body": "wrong",
        }))["isError"])
        current = await self.read("relief-e")
        self.assertEqual(current["host"], "relief-e")
        self.assertIsNone(current["preparation"])
        replacement = await self.write(current["brief_revision"], "relief-e", body="대타 원고")
        lounge = await self.read("host-b", channel="lounge")
        default = await self.write(lounge["brief_revision"], "host-b", channel="lounge", body="음악 이야기")
        self.clock.advance(301)
        await self.air.tick()
        self.assertEqual(await self.read(), replacement)
        self.assertEqual(await self.read(channel="lounge"), default)

    async def test_deleting_a_slot_or_a_failed_reload_hides_the_draft(self):
        await self.write((await self.read())["brief_revision"])
        self.station.write_text("invalid [")
        _ = self.cfg.station
        self.assertIsNotNone(self.cfg.last_error)
        self.assertNotIn(self.copy, str(await self.status()))
        self.assertTrue((await self.call(args={"action": "brief", **self.slot}))["isError"])
        self.station.write_text(self.schedule.split("[[channels.shows]]", 1)[0])
        self.cfg.reload_strict()
        self.assertTrue((await self.call(args={"action": "brief", **self.slot}))["isError"])
        self.assertNotIn(self.copy, str(await self.status()))

    async def test_operator_readback_and_no_air_side_effect_on_malformed_write(self):
        req = {"tool": "radio_newsroom", "arguments": {"action": "brief", **self.slot}}
        res = (await self.worker.call("lane_operator", req))["structuredContent"]["result"]
        args = {**self.slot, "action": "prepare", "brief_revision": res["brief_revision"], "body": self.copy}
        req["arguments"] = {**args, "consent": True}
        refused = (await self.worker.call("lane_operator", req))["structuredContent"]
        self.assertEqual(refused["status"], "failed_before_effect")
        req["arguments"] = args
        saved = (await self.worker.call("lane_operator", req))["structuredContent"]
        self.assertEqual(saved["result"], await self.read())
        self.assertEqual(saved["result"]["preparation"]["author"], "operator")
        self.assertNotIn(self.copy, str(await self.worker.call("lane_observe", {})))
        self.assertNotIn(self.copy, str(await self.call("relief-e", "radio_status", {"channel": "main"})))
        self.assertFalse(self.voice.calls)

    async def test_guest_visibility_follows_a_different_channels_mid_show_handover(self):
        self.station.write_text(self.schedule.replace(
            'hosts = ["host-a", "host-b"]', 'hosts = ["host-a", "host-b", "guest-c", "guest-d"]',
        ).replace('end_hour = 20\ntitle = "Lounge Hour"\nhost = "host-b"\npanelists = ["guest-c"]',
                  'end_hour = 19\ntitle = "First"\nhost = "guest-c"\n'
                  '[[channels.shows]]\nindex = 1\nstart_hour = 19\nend_hour = 20\n'
                  'title = "Second"\nhost = "guest-d"'))
        self.cfg.reload_strict()
        self.clock.advance(-601)
        await self.write((await self.read())["brief_revision"])
        self.assertNotIn("preparation", (await self.status("guest-c"))["next_show"])
        self.assertIn("preparation", (await self.status("guest-d"))["next_show"])
        self.clock.advance(3601)
        self.assertNotIn("preparation", (await self.status("guest-d"))["show"])
        self.assertIn("preparation", (await self.status("guest-c"))["show"])
        await self.air.speak(channel="main", actor="host-a", text="이제 어떻게 들리세요?",
                             consent=True, ask_guest="guest-c")
        reply = await self.call("guest-c", "radio_inbox", {"include_history": False})
        question = reply["structuredContent"]["questions"][0]
        self.assertEqual(question["show"]["preparation"]["body"], self.copy)

    async def test_inviting_and_confirming_the_scheduled_host_does_not_change_their_copy(self):
        self.clock.advance(-901)
        original = await self.write((await self.read())["brief_revision"])
        invite = await self.call("host-b", "radio_shifts", {
            "action": "book", "channel": "main", "slot_index": 0, "host": "host-a",
        })
        self.assertFalse(invite.get("isError"), invite)
        row = invite["structuredContent"]["shift"]
        self.assertEqual(row["status"], "invited")
        self.assertEqual(await self.read(), original)
        second = await self.write(original["brief_revision"], "host-a", body="다음 질문")
        accept = await self.call("host-a", "radio_shifts", {"action": "accept", "shift_id": row["id"]})
        self.assertFalse(accept.get("isError"), accept)
        self.assertEqual(await self.read(), second)
        self.clock.advance(301)
        await self.air.tick()
        self.assertEqual(await self.read(), second)

    async def test_revalidate_after_the_write_lock_when_the_show_ends_or_the_desk_changes(self):
        current = await self.read()
        before = self.clock()
        original = self.store.transaction

        for change in ("end", "remove_editor", "change_show", "broken_config"):
            self.clock.now = before
            self.station.write_text(self.schedule)
            self.cfg.reload_strict()

            @contextmanager
            def lock():
                with original():
                    if change == "end":
                        self.clock.now = current["slot_end"]
                    elif change == "remove_editor":
                        self.station.write_text(self.schedule.replace('"news-cal", ', ""))
                    elif change == "change_show":
                        self.station.write_text(self.schedule.replace('title = "Evening Talk"',
                                                                      'title = "Special Edition"'))
                    else:
                        self.station.write_text("invalid [")
                    yield

            args = {**self.slot, "action": "prepare", "brief_revision": current["brief_revision"], "body": self.copy}
            with self.subTest(change=change), patch.object(self.store, "transaction", lock):
                result = await self.call("news-cal", args=args)
                self.assertTrue(result["isError"], result)
                self.assertEqual(self.store.db.execute("SELECT count(*) FROM programme_briefs").fetchone()[0], 0)
