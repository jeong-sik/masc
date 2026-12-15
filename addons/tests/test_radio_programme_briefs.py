"""A running order is only a private suggestion for one programme occurrence."""

import json
from pathlib import Path
import sys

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
