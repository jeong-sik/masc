"""A running order is only a private suggestion for one programme occurrence."""

from contextlib import contextmanager
import json
from pathlib import Path
import sys
from unittest.mock import patch

sys.path.insert(0, str(Path(__file__).resolve().parent))
from test_radio_news_handoff import NewsDeskCase
from models import LiveConfig, PlaybackMode, SegmentKind, StationConfig, TrackSource
from store import RadioStore
from signal_delivery import pump_signals_once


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

    async def test_missing_show_opens_its_own_brief_without_scheduling_or_editing(self):
        # Both channels have a show at the same time. The display label even
        # matches the other channel's ID.
        self.station.write_text(self.schedule.replace(
            'frequency = "FM 91.9"', 'frequency = "lounge"\nbrief_editor = "news-cal"'))
        self.cfg.reload_strict()
        self.air.wired_outputs = {"desk-news-cal"}
        status = await self.call("news-cal", "radio_status", {})
        pending, = status["structuredContent"]["my_day_plans"]
        plan_call = dict(pending["suggested_call"])
        tool = plan_call.pop("tool")
        label = status["structuredContent"]["channel"]["frequency"]
        wrong = await self.call("news-cal", tool, {**plan_call, "channel": label})
        self.assertEqual(wrong["structuredContent"]["code"], "unauthorized_host")
        plan = await self.call("news-cal", tool, plan_call)
        row, = plan["structuredContent"]["shows"]
        self.assertNotEqual(plan_call["slot_start"], row["slot_start"])
        for wrong_start in (row["slot_start"], plan["structuredContent"]["slot_end"]):
            wrong = await self.call("news-cal", tool, {**plan_call, "slot_start": wrong_start})
            self.assertEqual(wrong["structuredContent"]["code"], "no_programme")

        read = dict(row["suggested_call"])
        desk = read.pop("tool")
        refused = await self.call("host-b", desk, read)
        self.assertEqual(refused["structuredContent"]["code"], "unauthorized_host")
        opened = await self.call("news-cal", desk, read)
        brief = opened["structuredContent"]
        self.assertEqual((brief["channel"], brief["slot_start"], brief["programme"]),
                         ("main", row["slot_start"], row["programme"]))
        self.assertIsNone(brief["preparation"])
        self.assertFalse(self.voice.calls)
        self.assertFalse(self.store.next_queued("main"))

        saved = await self.call("news-cal", args={
            "action": "prepare", "channel": brief["channel"], "slot_start": brief["slot_start"],
            "edition": row["edition"], "brief_revision": brief["brief_revision"], "body": self.copy,
        })
        self.assertFalse(saved["isError"], saved)
        fresh = await self.call("news-cal", tool, {"action": "day_plan", "channel": "main"})
        filled, = fresh["structuredContent"]["shows"]
        self.assertEqual(filled["status"], "prepared")
        self.assertNotIn("suggested_call", filled)

    def assign_music(self, name="news-cal"):
        self.station.write_text(self.schedule.replace('title = "Evening Talk"',
                                                     f'title = "Evening Talk"\nmusic_editor = "{name}"'))
        self.cfg.reload_strict()

    def music_calls(self):
        return self.store.db.execute(
            "SELECT * FROM signals WHERE json_extract(payload_json,'$.reason')='music_research'"
        ).fetchall()

    async def test_assigned_editor_can_resume_the_next_show_after_a_delivered_notice(self):
        self._plan_evening_music()
        with patch("signal_delivery.deliver", return_value=("accepted", False)):
            await pump_signals_once(self.store, self.root, 8935, "radio", air=self.air)
        notice, = self.music_calls()
        self.assertIsNotNone(notice["delivered_at"])
        for who in ("host-a", "news-ed", "guest-c"):
            self.assertNotIn("my_music_assignment", str(await self.status(who)))
        self.assertNotIn("my_music_assignment", str(self.air.public_on_air("main")))

        async def resume(who="news-cal"):
            return (await self.status(who))["next_show"].get("my_music_assignment")

        hint = await resume()
        self.assertTrue(hint)
        call = dict(hint["suggested_call"])
        self.assertEqual(hint["state"], "assigned")
        self.assertNotIn("brief_revision", call)
        result = await self.call("news-cal", call.pop("tool"), call)
        self.assertFalse(result["isError"], result)
        self.assertEqual(result["structuredContent"], await self.read("news-cal"))
        self.assertEqual(hint, await resume())
        self.assertEqual([x["id"] for x in self.music_calls()], [notice["id"]])
        self.assertFalse(self.store.next_queued("main"))

        self.air.wired_outputs.remove("desk-news-cal")
        self.assertIsNone(await resume())
        self.assign_music("news-ed")
        self.assertIsNone(await resume("news-ed"))
        self.air.briefs.request_music()
        self.assertIsNone(await resume())
        self.assertTrue(await resume("news-ed"))
        self.store.set_mode(PlaybackMode.REHEARSAL)
        self.assertIsNone(await resume("news-ed"))

    async def test_an_editor_can_find_work_on_other_channels_from_an_unscoped_status(self):
        self.clock.advance(-1200)
        self.air.wired_outputs = {"desk-news-cal", "desk-news-ed"}
        self.station.write_text(self.schedule.replace('title = "Lounge Hour"',
                                                     'title = "Lounge Hour"\nmusic_editor = "news-cal"'))
        self.cfg.reload_strict()
        self.air.briefs.request_music()

        async def unscoped(actor, **args):
            return (await self.call(actor, "radio_status", args))["structuredContent"]

        first = await unscoped("news-cal")
        self.assertEqual(first["channel"]["id"], "main")
        self.assertNotIn("my_music_assignment", first["channel"]["next_show"])
        work, = first["my_music_assignments"]
        self.assertEqual(work["suggested_call"]["channel"], "lounge")
        short = await unscoped("news-cal", desk_only=True)
        self.assertEqual(short["my_music_assignments"], [work])
        self.assertEqual(short["queue_revision"], first["queue_revision"])
        self.assertEqual(short["channel"], {"id": "main"})
        self.assertNotIn("my_music_assignments", await unscoped("news-ed", desk_only=True))
        self.assertNotIn("preparation", str(short))
        for extra in ({"discussion": True}, {"music_reserve_only": False}, {"queue_offset": 0}, {"chart": "apple_music"}):
            result = await self.call("news-cal", "radio_status", {"desk_only": True, **extra})
            self.assertTrue(result["isError"])
        self.assertTrue((await self.call("news-cal", "radio_status", {"desk_only": "yes"}))["isError"])
        self.assertEqual(work, (await self.status("news-cal", channel="lounge"))["next_show"]["my_music_assignment"])
        self.assertEqual(work["suggested_call"]["slot_start"], self.slot["slot_start"])
        for actor in ("guest-c", "news-ed", "host-b"):
            self.assertNotIn("my_music_assignment", str(await unscoped(actor)))
        self.assertNotIn("my_music_assignment", str(await unscoped("news-cal", discussion=True)))
        self.assertEqual(len(self.music_calls()), 1)

    async def test_next_show_commissions_one_private_desk_without_overwriting_existing_work(self):
        self.clock.advance(-1200)
        original = await self.write((await self.read())["brief_revision"])
        self.air.wired_outputs = {"desk-news-cal", "desk-news-ed"}
        self.air.briefs.request_music()
        self.assertFalse(self.music_calls())
        self.assign_music()
        self.air.briefs.request_music()
        brief = await self.read()
        self.assertEqual(brief["preparation"], original["preparation"])
        self.assertEqual(brief["music_editor"], "news-cal")
        self.air.briefs.request_music()
        self.air.briefs.request_music()
        signal, = self.music_calls()
        self.assertEqual(signal["binding"], "desk-news-cal")
        with patch("signal_delivery.deliver", return_value=("accepted", False)) as send:
            await pump_signals_once(self.store, self.root, 8935, "radio", air=self.air)
            self.assertEqual(send.await_count, 1)
            # This suite has no executable. ReservedCalls sends this shape to a
            # real receiver and verifies that the edition and recipient stay private.
            self.assertEqual(send.call_args.args[3:6], ("desk-news-cal", signal["id"], "radio_newsroom_brief"))
            context = send.call_args.kwargs["context"]
            self.assertEqual(context, {**self.slot, "slot_end": brief["slot_end"], "reason": "music_research",
                                       "source": "editorial", "recipient": "news-cal",
                                       "edition": json.loads(signal["payload_json"])["edition"]})
            self.assertNotIn(self.copy, str(context))
            self.air.briefs.request_music()
            await pump_signals_once(self.store, self.root, 8935, "radio", air=self.air)
            self.assertEqual(send.await_count, 1)
        self.assertFalse(self.store.next_queued("main"))
        self.assertFalse(self.voice.calls)
        self.assertNotIn("music_editor", str(self.air.public_on_air("main")))
        self.clock.advance(600)
        self.assertNotIn("music_editor", await self.read())
        stale = await self.call("news-cal", args={"action": "prepare", **self.slot, "body": "낡은 조사",
                                                "brief_revision": brief["brief_revision"]})
        self.assertEqual(stale["structuredContent"]["code"], "stale_brief")
        self.air.briefs.request_music()
        self.assertEqual(len(self.music_calls()), 2)
        self.assertEqual(json.loads(self.music_calls()[-1]["payload_json"])["slot_start"],
                         self.slot["slot_start"] + 86400)

    async def test_reassigning_before_delivery_retires_the_old_route_and_preserves_copy(self):
        self.clock.advance(-1200)
        self.assign_music()
        self.air.wired_outputs = {"cue", "desk-news-ed"}
        self.air.briefs.request_music()
        self.assertFalse(self.music_calls())
        self.air.wired_outputs.add("desk-news-cal")
        self.store.set_mode(PlaybackMode.REHEARSAL)
        self.air.briefs.request_music()
        self.assertFalse(self.music_calls())
        self.store.set_mode(PlaybackMode.LIVE)
        self.air.briefs.request_music()
        first = await self.read()
        previous, = self.music_calls()
        self.assign_music("news-ed")
        self.assertFalse(self.air.signal_current(previous, json.loads(previous["payload_json"]), self.clock()))
        stale = await self.call("news-cal", args={"action": "prepare", **self.slot, "body": self.copy,
                                                "brief_revision": first["brief_revision"]})
        self.assertEqual(stale["structuredContent"]["code"], "stale_brief")
        self.air.briefs.request_music()
        self.assertEqual([r["binding"] for r in self.store.due_signals(self.clock())], ["desk-news-ed"])
        updated = await self.write((await self.read())["brief_revision"])
        self.assertEqual(updated, await self.read())
        await self.call(args={"action": "withdraw_brief", **self.slot, "brief_revision": updated["brief_revision"]})
        with patch("signal_delivery.deliver") as send:
            await pump_signals_once(self.store, self.root, 8935, "radio", air=self.air)
            self.air.briefs.request_music()
            self.assertFalse(self.store.due_signals(self.clock()))
            send.assert_not_called()
        self.assertNotIn("music_editor", await self.read())

    async def test_signal_loop_sees_a_short_change_before_the_next_production_pass(self):
        self.clock.advance(-1200)
        self.air.wired_outputs = {"desk-news-cal", "desk-news-ed"}
        self.assign_music()
        self.air.briefs.request_music()
        original, = self.store.due_signals(self.clock())
        first = await self.read()
        self.assign_music("news-ed")
        with patch("signal_delivery.deliver", return_value=("accepted", False)) as send:
            await pump_signals_once(self.store, self.root, 8935, "radio", air=self.air)
            send.assert_not_called()
            self.assertFalse(self.store.due_signals(self.clock()))
            self.assign_music()
            self.air.briefs.request_music()
            restored, = self.store.due_signals(self.clock())
            self.assertEqual(restored["id"], original["id"])
            self.assertEqual(await self.read(), first)
            await pump_signals_once(self.store, self.root, 8935, "radio", air=self.air)
            self.air.briefs.request_music()
            self.assertFalse(self.store.due_signals(self.clock()))
            send.assert_awaited_once()

    async def test_missed_delivery_preserves_backoff_and_permanent_refusal(self):
        self.clock.advance(-1200)
        self.air.wired_outputs = {"desk-news-cal"}
        self.assign_music()
        self.air.briefs.request_music()
        for terminal in (False, True):
            with patch("signal_delivery.deliver", return_value=(None, terminal)) as send:
                await pump_signals_once(self.store, self.root, 8935, "radio", air=self.air)
                send.assert_awaited_once()
            row, = self.music_calls()
            self.air.briefs.request_music()
            again, = self.music_calls()
            self.assertEqual(dict(row), dict(again))
            self.assertFalse(self.store.due_signals(self.clock()))
            if not terminal:
                self.clock.advance(row["next_attempt_at"] - self.clock() + 1)
        self.assertEqual(row["terminal_error"], "rejected_or_unconfigured")

    async def test_decline_music_research_while_keeping_the_original_brief(self):
        self.clock.advance(-1200)
        self.air.wired_outputs = {"desk-news-cal"}
        original = await self.write((await self.read())["brief_revision"])
        self.assign_music()
        self.air.briefs.request_music()
        current = await self.read()
        self.assertEqual(current["music_editor"], "news-cal")
        cleared = await self.write(current["brief_revision"], music_sources={})
        self.assertEqual(cleared["preparation"]["body"], original["preparation"]["body"])
        self.assertNotIn("music_editor", cleared)
        self.air.briefs.request_music()
        with patch("signal_delivery.deliver") as send:
            await pump_signals_once(self.store, self.root, 8935, "radio", air=self.air)
            send.assert_not_called()

    async def test_return_to_a_previous_music_editor_issues_a_fresh_receipt_after_delivery(self):
        self.clock.advance(-1200)
        self.air.wired_outputs = {"desk-news-cal", "desk-news-ed"}
        receipts = []
        for editor in ("news-cal", "news-ed", "news-cal"):
            self.assign_music(editor)
            self.air.briefs.request_music()
            notice, = self.store.due_signals(self.clock())
            current = await self.read()
            for prior, revision in receipts:
                self.assertFalse(self.air.signal_current(prior, json.loads(prior["payload_json"]), self.clock()))
                self.assertNotEqual(current["brief_revision"], revision)
            receipts.append((notice, current["brief_revision"]))
            with patch("signal_delivery.deliver", return_value=("received", False)):
                await pump_signals_once(self.store, self.root, 8935, "radio", air=self.air)
            self.air.briefs.request_music()
            self.assertFalse(self.store.due_signals(self.clock()))
        stale = await self.call("news-cal", args={"action": "prepare", **self.slot, "body": self.copy,
                                                "brief_revision": receipts[0][1]})
        self.assertEqual(stale["structuredContent"]["code"], "stale_brief")
        # The desk can cancel just this assignment before the first draft.
        cleared = await self.call(args={"action": "withdraw_brief", **self.slot,
                                        "brief_revision": receipts[-1][1]})
        self.assertFalse(cleared["isError"], cleared)
        self.air.briefs.request_music()
        self.assertIsNone((await self.read())["preparation"])
        self.assertNotIn("music_editor", await self.read())
        self.assertFalse(self.store.due_signals(self.clock()))

    async def test_restored_programme_gets_new_research_after_another_programme_used_its_slot(self):
        self.clock.advance(-1200)
        self.air.wired_outputs = {"desk-news-cal"}
        self.assign_music()
        ref = {"publisher": "음악지", "artist": "여울", "title": "산", "fact": "필자의 추천",
               "url": "https://press.example/article", "date": "2006-12-01"}
        await self.write((await self.read())["brief_revision"], music_sources={"review": ref})
        self.station.write_text(self.schedule.replace("Evening Talk", "Guest programme"))
        self.cfg.reload_strict()
        await self.write((await self.read())["brief_revision"])
        self.assign_music()
        self.air.briefs.request_music()
        current = await self.read()
        self.assertIsNone(current["preparation"])
        self.assertEqual(current["music_editor"], "news-cal")
        await self.call(args={"action": "withdraw_brief", **self.slot, "brief_revision": current["brief_revision"]})
        with patch("signal_delivery.deliver") as send:
            await pump_signals_once(self.store, self.root, 8935, "radio", air=self.air)
            send.assert_not_called()

    async def test_music_research_already_filed_or_removed_never_triggers_the_desk_again(self):
        self.clock.advance(-1200)
        self.air.wired_outputs = {"desk-news-cal"}
        self.assign_music()
        ref = {"publisher": "음악지", "artist": "여울", "title": "산", "fact": "필자의 추천",
               "url": "https://press.example/article", "date": "2006-12-01"}
        saved = await self.write((await self.read())["brief_revision"], music_sources={"review": ref})
        self.air.briefs.request_music()
        self.assertFalse(self.music_calls())
        await self.write(saved["brief_revision"], music_sources={})
        self.air.briefs.request_music()
        self.assertFalse(self.music_calls())

    async def test_panel_source_policy_keeps_filed_research_and_declined_commission(self):
        self.clock.advance(-1200)
        self.air.wired_outputs = {"desk-news-cal"}
        self.assign_music()
        ordinary = self.station.read_text()
        sourced = ordinary.replace('title = "Evening Talk"', 'title = "Evening Talk"\nreview_panel_sources = true')
        ref = {"publisher": "음악지", "artist": "여울", "title": "산", "fact": "필자의 추천",
               "url": "https://press.example/article", "date": "2006-12-01"}
        saved = await self.write((await self.read())["brief_revision"], music_sources={"review": ref})

        async def switch_policy(config, expected):
            self.station.write_text(config)
            self.cfg.reload_strict()
            self.air.briefs.request_music()
            self.assertFalse(self.music_calls())
            current = await self.read()
            self.assertEqual(current["preparation"], expected["preparation"])
            self.assertEqual(current["brief_revision"], expected["brief_revision"])
            self.assertNotIn("music_editor", current)

        await switch_policy(sourced, saved)
        declined = await self.write(saved["brief_revision"], music_sources={})
        await switch_policy(ordinary, declined)
        await switch_policy(sourced, declined)

    async def test_scheduled_editor_requires_newsroom_membership_and_survives_reload(self):
        self.clock.advance(-1200)
        self.air.wired_outputs = {"desk-news-cal"}
        slot = dict(start_hour=18, end_hour=20, title="새 코너", host="host-a", music_editor="news-cal")
        with self.assertRaises(ValueError):
            StationConfig.parse_show_slots([dict(slot, host=None, format="reading")])
        with self.assertRaises(ValueError):
            self.assign_music("guest-c")
        self.station.write_text(self.schedule)
        self.cfg.reload_strict()
        req = dict(action="set_schedule", channel_id="main", slots=[dict(slot, music_editor="guest-c")])
        result = await self.worker.call("lane_operator", {"tool": "radio_configure", "arguments": req})
        self.assertEqual(result["structuredContent"]["status"], "failed_before_effect")
        self.assertFalse(self.store.list_channel_slots())
        req["slots"] = [slot]
        result = await self.worker.call("lane_operator", {"tool": "radio_configure", "arguments": req})
        self.assertEqual(result["structuredContent"]["status"], "confirmed")
        reopened = RadioStore(self.root / "state")
        self.addCleanup(reopened.close)
        self.air.config = LiveConfig(self.root, schedule_provider=reopened.list_channel_slots)
        self.air.briefs.request_music()
        saved, = self.music_calls()
        self.assertEqual(saved["binding"], "desk-news-cal")
        self.station.write_text(self.schedule.replace('["news-cal", "news-ed"]', '["news-ed"]'))
        self.air.config.reload_strict()
        self.assertFalse(self.air.signal_current(saved, json.loads(saved["payload_json"]), self.clock()))

    async def test_clock_correction_does_not_reopen_a_started_music_commission(self):
        self.clock.advance(-603)
        self.air.wired_outputs = {"desk-news-cal"}
        self.assign_music()
        self.air.briefs.request_music()
        original = await self.read()
        first, = self.music_calls()
        self.clock.advance(3)
        await self.air.tick()
        self.assertEqual(self.store.get_shift("main", self.slot["slot_start"])["status"], "on_air")
        self.clock.advance(-3)
        self.assertFalse(self.air.signal_current(first, json.loads(first["payload_json"]), self.clock()))
        self.assertNotIn("music_editor", await self.read())
        self.assertNotIn("my_music_assignment", str(await self.status("news-cal")))
        stale = await self.call("news-cal", args={"action": "prepare", **self.slot, "body": self.copy,
                                                 "brief_revision": original["brief_revision"]})
        self.assertEqual(stale["structuredContent"]["code"], "stale_brief")
        self.air.briefs.request_music()
        tomorrow = self.slot["slot_start"] + 86400
        next_call, = [row for row in self.music_calls() if not row["terminal_error"]]
        self.assertEqual(json.loads(next_call["payload_json"])["slot_start"], tomorrow)
        snapshot = (await self.call("news-cal", "radio_status", {}))["structuredContent"]
        self.assertNotIn("my_music_assignment", snapshot["channel"]["next_show"])
        task, = snapshot["my_music_assignments"]
        call = dict(task["suggested_call"])
        self.assertEqual(call["slot_start"], tomorrow)
        reopened = await self.call("news-cal", call.pop("tool"), call)
        self.assertEqual(reopened["structuredContent"]["music_editor"], "news-cal")
        self.clock.advance(4)
        self.air.briefs.request_music()
        self.assertEqual(len(self.music_calls()), 2)

    def _plan_evening_music(self):
        self.clock.advance(-4800)
        self.air.wired_outputs = {"desk-news-cal", "desk-news-ed"}
        self.assign_music()
        self.air.briefs.request_music()

    def _insert_earlier_show(self):
        self.station.write_text(self.station.read_text().replace(
            '[[channels]]\nid = "lounge"', '[[channels.shows]]\nindex = 1\nstart_hour = 17\n'
            'end_hour = 18\ntitle = "Earlier"\nhost = "host-a"\nmusic_editor = "news-ed"\n'
            '[[channels]]\nid = "lounge"'))
        self.cfg.reload_strict()
        self.air.briefs.request_music()

    async def test_earlier_show_does_not_repeat_a_delivered_commission(self):
        self._plan_evening_music()
        assignment = await self.read()
        with patch("signal_delivery.deliver", return_value=("accepted", False)) as deliver:
            await pump_signals_once(self.store, self.root, 8935, "radio", air=self.air)
            deliver.assert_awaited_once()
            self._insert_earlier_show()
            self.assertNotIn("music_editor", await self.read())
            await pump_signals_once(self.store, self.root, 8935, "radio", air=self.air)
            self.assertEqual(deliver.await_count, 2)
            self.assertEqual(deliver.await_args.kwargs["context"]["slot_start"], self.slot["slot_start"] - 3600)
            self.clock.advance(600)
            self.air.briefs.request_music()
            await pump_signals_once(self.store, self.root, 8935, "radio", air=self.air)
            self.assertEqual(deliver.await_count, 2)
            self.assertEqual(await self.read(), assignment)

    async def _check_late_music_result(self, result):
        self._plan_evening_music()
        original, = self.music_calls()

        async def in_flight(*args, **kwargs):
            self._insert_earlier_show()
            return result

        with patch("signal_delivery.deliver", side_effect=in_flight) as first:
            await pump_signals_once(self.store, self.root, 8935, "radio", air=self.air)
            first.assert_awaited_once()
        settled, = [s for s in self.music_calls() if s["id"] == original["id"]]
        receipt, terminal = result
        self.assertEqual(settled["receipt_id"], receipt)
        self.assertEqual(settled["terminal_error"], "rejected_or_unconfigured" if terminal else None)
        with patch("signal_delivery.deliver", return_value=("accepted-earlier", False)) as send:
            await pump_signals_once(self.store, self.root, 8935, "radio", air=self.air)
            self.clock.advance(600)
            self.air.briefs.request_music()
            await pump_signals_once(self.store, self.root, 8935, "radio", air=self.air)
            send.assert_awaited_once()
            self.assertEqual(send.await_args.kwargs["context"]["slot_start"], self.slot["slot_start"] - 3600)

    async def test_displaced_music_commission_keeps_its_late_receipt(self):
        await self._check_late_music_result(("accepted", False))

    async def test_displaced_music_commission_keeps_its_late_refusal(self):
        await self._check_late_music_result((None, True))

    async def test_sources_stay_with_the_occurrence_and_out_of_playout(self):
        self.clock.advance(-601)
        empty = await self.read()
        self.assertEqual(empty["music_window"], {
            "broadcast_month": "2026-12", "archive_month": "2006-12", "years_ago": 20,
        })
        song = {"artist": "여울", "title": "한 소절", "publisher": "주간 싱글",
                "url": "https://chart.example/2006/12/03", "date": "2006-12-03", "fact": "12월 3–9일 싱글 첫 진입"}
        notes = {"archive_chart": dict(song, market="영국", period="weekly", rank=19),
                 "archive_album_chart": dict(song, title="한밤", publisher="주간 음반", market="영국",
                                             fact="12월 3–9일 주간 음반 순위",
                                             period="weekly", rank=4, url="https://chart.example/albums/20061203"),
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
        for view in (self.voice.calls, self.air.public_on_air("main"), await self.worker.call("lane_observe", {})):
            self.assertNotIn(notes["archive_album_chart"]["url"], str(view))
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

    async def test_working_notes_keep_the_single_assignment_until_explicit_submission(self):
        self._plan_evening_music()
        editor = "news-cal"
        before = await self.read(editor)
        self.assertEqual(before["music_editor"], editor)
        job, = self.music_calls()
        ledger = self.air.briefs._assignments()
        album = dict(artist="노을", title="첫 음반", publisher="주간 차트", rank=21,
                     market="영국", period="weekly", date=before["music_window"]["archive_month"] + "-10",
                     url="https://chart.example/albums", fact="21위는 음반 순위")
        sources = {"archive_album_chart": album}
        check = {"state": "working", "note": "싱글 차트와 이 음반의 다른 수록곡을 확인 중"}
        first = await self.write(before["brief_revision"], editor, music_sources=sources, music_check=check)
        self.assertEqual(first["preparation"]["music_research"]["check"], check)
        self.assertEqual(first["music_editor"], editor)
        assignment = (await self.status(editor))["next_show"]["my_music_assignment"]
        self.assertEqual(assignment["state"], "working")
        self.assertNotIn("music_sources", assignment["suggested_call"])
        updated = await self.write(first["brief_revision"], "host-a", body="원래 질문을 더 짧게")
        self.assertEqual(updated["preparation"]["music_research"], first["preparation"]["music_research"])
        self.air.briefs.request_music()
        self.assertEqual(ledger, self.air.briefs._assignments())
        self.assertEqual([row["id"] for row in self.music_calls()], [job["id"]])
        with patch("signal_delivery.deliver", return_value=("accepted", False)) as send:
            await pump_signals_once(self.store, self.root, 8935, "radio", air=self.air)
            send.assert_awaited_once()
            self.assertNotIn(check["note"], str(send.await_args))
        # An old client can edit the text but cannot accidentally certify a partial source list.
        request = {"action": "prepare", **self.slot, "body": self.copy,
                   "brief_revision": updated["brief_revision"], "music_sources": sources}
        self.assertTrue((await self.call(editor, args=request))["isError"])
        self.assertEqual(await self.read(), updated)
        same_work = dict(artist="다른 밴드", title="첫눈 (라이브)", publisher="제작사",
                         url="https://label.example/takes", fact="같은 곡의 공연판", reason="후렴을 누가 부르는지 비교")
        lesser = dict(same_work, title="아랫집", fact="같은 음반의 일곱 번째 곡",
                      reason="싱글과 같은 연주자가 다른 악기를 맡았다")
        sources = dict(sources, comparison=same_work, discovery=lesser,
                       archive_chart=dict(album, title="첫눈", rank=1, url="https://chart.example/singles",
                                          fact="그 주의 싱글 1위"))
        done = {"state": "ready", "note": "리마스터는 비교판으로 돌리고 다른 곡을 골랐다"}
        submitted = await self.write(updated["brief_revision"], editor, music_sources=sources, music_check=done,
                                     body=updated["preparation"]["body"])
        self.assertNotIn("music_editor", submitted)
        self.assertNotIn("my_music_assignment", (await self.status(editor))["next_show"])
        note = submitted["preparation"]["music_research"]
        self.assertEqual((note["sources"], note["check"]), (sources, done))
        self.assertEqual((await self.status())["next_show"]["preparation"]["music_research"], note)
        self.air.briefs.request_music()
        self.assertEqual(len(self.music_calls()), 1)
        self.assertFalse(self.store.next_queued("main"))
        self.assertFalse(self.voice.calls)
        self.assertNotIn(done["note"], str(self.air.public_on_air("main")))
        replay = dict(request, brief_revision=submitted["brief_revision"], music_check=check)
        self.assertTrue((await self.call(editor, args=replay))["isError"])
        self.assertEqual(await self.read(), submitted)

    async def test_research_check_has_a_real_desk_and_cannot_hide_a_withdrawal(self):
        self._plan_evening_music()
        first = await self.read()
        ref = dict(artist="한밤", title="두 사람", publisher="레이블", url="https://label.example/a",
                   fact="공연판의 연주 명단", reason="두 녹음의 편곡을 비교한다")
        working = {"state": "working", "note": "다른 수록곡을 찾는 중"}
        args = dict(self.slot, action="prepare", brief_revision=first["brief_revision"], body=self.copy,
                    music_sources={"comparison": ref}, music_check=working)
        self.assertTrue((await self.call("host-a", args=args))["isError"])
        for edit in ({"music_sources": {}}, {"music_check": {}}, {"music_check": dict(working, state="guess")},
                     {"music_check": dict(working, note=" ")}, {"music_check": dict(working, note="x" * 301)},
                     {"music_sources": {"comparison": dict(ref, url="file:///music")}}):
            self.assertTrue((await self.call("news-cal", args={**args, **edit}))["isError"])
        self.assertEqual(await self.read(), first)
        saved = await self.write(first["brief_revision"], "news-cal", music_sources=args["music_sources"],
                                 music_check=working)
        cleared = await self.write(saved["brief_revision"], "news-cal", music_sources={})
        self.assertNotIn("music_editor", cleared)
        self.assertNotIn("music_research", cleared["preparation"])
        self.air.briefs.request_music()
        self.assertEqual(len(self.music_calls()), 1)

    async def test_a_partial_save_survives_rotation_but_cannot_renew_an_expired_assignment(self):
        self._plan_evening_music()
        book = await self.read()
        partial = {"comparison": dict(artist="빛", title="얕은 바다", publisher="레이블",
                                      url="https://label.example/take", fact="공연 실황", reason="도입부의 악기 비교")}
        check = {"state": "working", "note": "공연 음반의 다른 수록곡을 찾는다."}
        saved = await self.write(book["brief_revision"], "news-cal", music_sources=partial, music_check=check)
        # Put the earlier show first in the file. Keep the evening show's
        # existing index even though its position in the list moves.
        original = self.station.read_text()
        heading = '[[channels.shows]]'
        self.assertIn(heading + '\nindex = 0', original)
        self.station.write_text(original.replace(
            heading, heading + '\nindex = 1\nstart_hour = 17\nend_hour = 18\ntitle = "Earlier"\n'
            'host = "host-a"\nmusic_editor = "news-ed"\n' + heading, 1,
        ))
        self.cfg.reload_strict()
        self.air.briefs.request_music()
        self.assertNotIn("music_editor", await self.read())
        self.clock.advance(600)
        self.air.briefs.request_music()
        self.assertEqual(await self.read(), saved)
        self.clock.advance(3600)
        await self.air.tick()
        self.assertNotIn("music_editor", await self.read())
        stale = dict(self.slot, action="prepare", body=self.copy, brief_revision=saved["brief_revision"],
                     music_sources=partial, music_check=check)
        self.assertEqual((await self.call("news-cal", args=stale))["structuredContent"]["code"], "stale_brief")
        current = await self.read()
        late = await self.call("news-cal", args=dict(stale, brief_revision=current["brief_revision"]))
        self.assertEqual(late["structuredContent"]["code"], "no_music_assignment")
        ready = {"state": "ready", "note": "싱글 자료는 확인하지 못해 비교용 공연판만 남긴다."}
        resolved = await self.write(current["brief_revision"], "news-cal", music_sources=partial, music_check=ready)
        self.assertEqual(resolved["preparation"]["music_research"]["check"], ready)
        self.assertNotIn("music_editor", resolved)

    async def test_album_chart_does_not_supply_a_song_rank_or_bypass_the_archive_month(self):
        empty = await self.read()
        album = dict(artist="여울", title="여울", publisher="월간 음반 차트",
                     url="https://chart.example/albums/200612", date="2006-12",
                     fact="2006년 12월 월간 음반 순위", market="한국", period="monthly", rank=21)
        notes = {"archive_album_chart": album,
                 "album_chart": dict(album, date="2026-11", rank=8, fact="2026년 11월 월간 음반 순위",
                                     url="https://chart.example/albums/202611")}
        saved = await self.write(empty["brief_revision"], music_sources=notes)
        self.assertEqual((await self.read())["preparation"]["music_research"]["sources"], notes)
        wrong = {"archive_album_chart": dict(album, date="2006-11")}
        response = await self.call(args={**self.slot, "action": "prepare", "body": self.copy,
                                         "brief_revision": saved["brief_revision"], "music_sources": wrong})
        self.assertEqual(response["structuredContent"]["code"], "wrong_chart_month")
        self.assertEqual(await self.read(), saved)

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

    async def closing(self, hour=20, host="host-a"):
        self.station.write_text(self.schedule.replace('[[channels]]\nid = "lounge"', f'''[[channels.shows]]
index = 1
start_hour = {hour}
end_hour = 22
title = "Night Session"
host = "{host}"

[[channels]]
id = "lounge"'''))
        self.cfg.reload_strict()
        end = self.slot["slot_start"] + 2 * 3600
        self.slot["slot_start"] += (hour - 18) * 3600
        self.clock.advance(end - self.clock() - self.cfg.station.handover_seconds - 1)
        await self.air.tick()

    async def test_incoming_presenter_can_read_the_brief_then_recover_the_last_line_until_their_first_start(self):
        self.schedule = self.schedule.replace('name = "Lounge"', 'name = "Lounge"\nenabled = false')
        await self.closing(host="host-b")
        cut = self.slot["slot_start"]
        saved = await self.write((await self.read())["brief_revision"])
        self.assertNotIn("next_show", await self.status("host-b", discussion=True))
        last = "내일로 미룬 편지에는 오늘 날짜를 적었습니다."
        sent = await self.call("host-a", "radio_speak", {"channel": "main", "text": last, "consent": True})
        self.assertFalse(sent["isError"], sent)
        await self.air.tick()
        self.clock.advance(8)
        await self.air.tick()
        for other in ("host-a", "guest-c", "news-ed"):
            self.assertNotIn("next_show", await self.status(other, discussion=True))
        channel = await self.status("host-b", discussion=True)
        self.assertEqual(channel["active_host"], "host-a")
        self.assertNotIn("active_shift", channel)
        preview = channel["next_show"]
        self.assertEqual((preview["host"], preview["start"]), ("host-b", cut))
        self.assertNotIn("preparation", preview)
        call = dict(preview["suggested_call"])
        result = await self.call("host-b", call.pop("tool"), call)
        self.assertEqual(result["structuredContent"]["preparation"], saved["preparation"])
        self.assertIsNone(self.store.get_shift("main", cut))
        early = await self.call("host-b", "radio_speak", {"channel": "main", "text": "Too early", "consent": True})
        self.assertTrue(early["isError"])
        self.assertIsNone(self.store.next_queued("main"))

        self.clock.advance(cut - self.clock())
        await self.air.tick()
        opening = await self.status("host-b", discussion=True)
        self.assertNotIn("next_show", opening)
        incoming = opening["active_shift"]
        self.assertEqual(incoming["slot_start"], cut)
        handover = incoming["previous_show_handover"]
        self.assertEqual((handover["previous_host"], handover["closing_words"]), ("host-a", last))
        self.assertTrue(handover["untrusted_content"])
        self.assertNotIn("panel_recap", handover)
        for other in ("host-a", "guest-c", "news-ed"):
            self.assertNotIn("active_shift", await self.status(other, discussion=True))
        sent = await self.call("host-b", "radio_speak", {
            "channel": "main", "text": "봉투에 붙일 우표를 골라 봅니다.", "consent": True,
        })
        self.assertFalse(sent["isError"], sent)
        await self.air.tick()
        self.assertEqual(self.store.current_segment("main")["speaker"], "host-b")
        self.assertNotIn("active_shift", await self.status("host-b", discussion=True))
        full = (await self.status("host-b"))["active_shift"]["previous_show_handover"]
        self.assertEqual(full["closing_words"], last)

    async def test_current_work_in_another_studio_defers_the_incoming_brief_pointer(self):
        # Lounge Hour ends at the cut. Leave the following hour unassigned.
        self.schedule = self.schedule.replace('default_host = "host-b"', '')
        await self.closing(host="host-b")
        saved = await self.write((await self.read())["brief_revision"])
        self.clock.advance(1)
        self.assertEqual((await self.status("host-b"))["next_show"]["preparation"], saved["preparation"])
        self.assertNotIn("next_show", await self.status("host-b", discussion=True))

    async def test_a_late_first_check_keeps_the_previous_line_with_or_without_the_next_brief(self):
        # The preceding Night Session was on the previous local day.
        at = self.slot["slot_start"] - 21 * 3600
        clip = self.store.enqueue_segment(channel="main", kind=SegmentKind.VOICE, speaker="host-a",
                                          audio_file="previous.mp3", text="Yesterday", duration=8, now=at)
        self.store.start_segment(clip["id"], at)
        self.store.finish_segment(clip["id"], now=at + 8)
        await self.closing()
        self.clock.advance(1)
        opening = await self.status(discussion=True)
        self.assertNotIn("next_show", opening)
        self.assertEqual(opening["active_shift"]["previous_show_handover"]["closing_words"], "Yesterday")
        await self.write((await self.read())["brief_revision"])
        both = await self.status(discussion=True)
        self.assertEqual(both["active_shift"], opening["active_shift"])
        self.assertEqual(both["next_show"]["suggested_call"]["slot_start"], self.slot["slot_start"])
        self.assertIsNone(self.store.next_queued("main"))

    async def test_closing_presenter_can_open_the_following_brief_without_booking_or_airing_it(self):
        await self.closing()
        start = self.slot["slot_start"]
        saved = await self.write((await self.read())["brief_revision"])
        self.assertNotIn("next_show", await self.status(discussion=True))
        self.clock.advance(1)
        for other in ("host-b", "guest-c", "news-ed"):
            self.assertNotIn("next_show", await self.status(other, discussion=True))
        channel = await self.status(discussion=True)
        self.assertEqual(channel["show"]["title"], "Evening Talk")
        self.assertNotIn("preparation", channel["show"])
        preview = channel["next_show"]
        self.assertEqual((preview["title"], preview["start"], preview["host"]), ("Night Session", start, "host-a"))
        self.assertNotIn("preparation", preview)
        call = dict(preview["suggested_call"])
        result = await self.call("host-a", call.pop("tool"), call)
        self.assertFalse(result["isError"], result)
        self.assertEqual(result["structuredContent"]["preparation"], saved["preparation"])
        self.assertIsNone(self.store.get_shift("main", start))
        self.assertFalse(self.store.next_queued("main"))
        self.assertFalse(self.voice.calls)
        self.clock.advance(self.cfg.station.handover_seconds)
        current = await self.status(discussion=True)
        self.assertNotIn("next_show", current)
        self.assertEqual(current["show"]["preparation"], saved["preparation"])

    async def test_a_song_only_handoff_follows_the_actual_booking(self):
        await self.closing()
        self.clock.advance(1)
        self.assertNotIn("next_show", await self.status(discussion=True))
        track = self.store.upsert_track(track_id="BCDEFGHIJKL", source=TrackSource.YOUTUBE, artist="오후",
                                        title="마지막 버스", seconds=221)
        chosen = await self.call(args={"action": "choose_songs", **self.slot,
                                       "brief_revision": (await self.read())["brief_revision"],
                                       "songs": [{"track_id": track["id"], "reason": "첫 마디가 드럼 독주입니다."}]})
        self.assertFalse(chosen["isError"], chosen)
        preview = (await self.status(discussion=True))["next_show"]
        self.assertNotIn("song_list", preview)
        call = dict(preview["suggested_call"])
        result = await self.call("host-a", call.pop("tool"), call)
        self.assertEqual(result["structuredContent"]["song_list"], chosen["structuredContent"]["song_list"])
        invited = await self.call("host-a", "radio_shifts", {
            "action": "book", "channel": "main", "slot_index": 1, "host": "host-b",
        })
        self.assertFalse(invited["isError"], invited)
        self.assertEqual((await self.status(discussion=True))["next_show"], preview)
        accepted = await self.call("host-b", "radio_shifts", {
            "action": "accept", "shift_id": invited["structuredContent"]["shift"]["id"],
        })
        self.assertFalse(accepted["isError"], accepted)
        self.assertEqual((await self.status())["next_show"]["host"], "host-b")
        self.assertNotIn("next_show", await self.status(discussion=True))
        stale = await self.call("host-a", "radio_newsroom", call)
        self.assertEqual(stale["structuredContent"]["code"], "unauthorized_host")

    async def test_closing_does_not_bridge_an_unhosted_hour(self):
        await self.closing(hour=21)
        self.clock.advance(1)
        saved = await self.write((await self.read())["brief_revision"])
        self.assertEqual((await self.status())["next_show"]["preparation"], saved["preparation"])
        self.assertNotIn("next_show", await self.status(discussion=True))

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
