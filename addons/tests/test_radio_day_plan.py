"""Tomorrow's production desk uses the running station's private Patchbay outbox."""
from datetime import datetime
import json
from pathlib import Path
import sys
from unittest.mock import patch
from zoneinfo import ZoneInfo

sys.path.insert(0, str(Path(__file__).resolve().parent))
from test_radio_news_handoff import NewsDeskCase
from air import AirEngine
from models import Delivery, LiveConfig, PlaybackMode, TrackSource
from script_desk import Verdict
from store import RadioStore
from signal_delivery import pump_signals_once


class DayPlanTests(NewsDeskCase):
    def setUp(self):
        super().setUp()
        self.air.wired_outputs = {"desk-news-cal", "desk-news-ed"}
        self.midnight = self.cfg.station.broadcast_day(self.clock())[1]
        self.plan = {"action": "day_plan", "channel": "main", "slot_start": self.midnight}

    def assign(self, editor="news-cal", schedule=None):
        text = (schedule or self.schedule).replace('id = "main"', f'id = "main"\nbrief_editor = "{editor}"')
        self.station.write_text(text)
        self.cfg.reload_strict()

    def calls(self):
        return self.store.db.execute(
            "SELECT * FROM signals WHERE json_extract(payload_json,'$.reason')='day_plan' ORDER BY rowid"
        ).fetchall()

    async def get(self, actor="news-cal", **extra):
        out = await self.call(actor, args={**self.plan, **extra})
        self.assertFalse(out["isError"], out)
        return out["structuredContent"]

    async def file(self, start, *, withdraw=False):
        address = {"channel": "main", "slot_start": start}
        r = await self.call(args={"action": "brief", **address})
        self.assertFalse(r["isError"], r)
        args = ({"action": "withdraw_brief"} if withdraw else
                {"action": "prepare", "body": "내일 한 번만 확인할 비공개 첫 질문"})
        r = await self.call(args={**args, **address, "brief_revision": r["structuredContent"]["brief_revision"]})
        self.assertFalse(r["isError"], r)

    async def desk(self, actor="news-cal", **kwargs):
        out = await self.call(actor, "radio_status", {"channel": "main", **kwargs})
        self.assertFalse(out["isError"], out)
        return out["structuredContent"].get("my_day_plans")

    async def test_status_reopens_just_the_missing_work_after_receipt_and_a_change_of_programme(self):
        self.assign(schedule=self.two_shows())
        self.air.briefs.request_day_plans()
        with patch("signal_delivery.deliver", return_value=("accepted", False)) as send:
            await pump_signals_once(self.store, self.root, 8935, "radio", air=self.air)
            self.assertEqual(send.await_count, 1)
        self.assertEqual(await self.desk(), [
            {"missing": 2, "suggested_call": {"tool": "radio_newsroom", **self.plan}}
        ])
        await self.file(self.midnight)
        remaining, = await self.desk()
        self.assertEqual(remaining["missing"], 1)
        args = dict(remaining["suggested_call"])
        opened = await self.call("news-cal", args.pop("tool"), args)
        self.assertEqual([s["status"] for s in opened["structuredContent"]["shows"]], ["prepared", "missing"])
        evening = self.midnight + 18 * 3600
        await self.file(evening)
        self.assertIsNone(await self.desk())
        await self.file(evening, withdraw=True)
        self.assertIsNone(await self.desk())
        self.assign(schedule=self.two_shows().replace("Evening Talk", "New show"))
        self.assertEqual(await self.desk(), [remaining])
        self.air.briefs.request_day_plans()
        self.assertEqual(len(self.calls()), 1)
        self.assertFalse(self.store.due_signals(self.clock()))
        self.assertFalse(self.voice.calls)

    async def test_only_the_connected_current_editor_sees_the_live_plan_in_full_status(self):
        self.assign()
        self.assertIsNone(await self.desk("news-ed"))
        self.assertIsNone(await self.desk("host-a"))
        self.assertIsNone(await self.desk(discussion=True))
        self.assertIsNone(await self.desk(music_reserve_only=True))
        self.assertNotIn("my_day_plans", self.air.public_on_air("main"))
        self.assign("news-ed")
        self.assertIsNone(await self.desk())
        self.assertTrue(await self.desk("news-ed"))
        self.air.wired_outputs = {"cue", "desk-news-cal"}
        self.assertIsNone(await self.desk("news-ed"))
        self.assign()
        self.store.set_mode(PlaybackMode.OFF)
        self.assertIsNone(await self.desk())
        self.store.set_mode(PlaybackMode.LIVE)
        self.clock.advance(self.midnight - self.clock())
        plan, = await self.desk()
        self.assertEqual(plan["suggested_call"]["slot_start"], self.midnight + 86400)
        self.assertFalse(self.calls())

    def two_shows(self):
        return self.schedule.replace('[[channels]]\nid = "lounge"', '''[[channels.shows]]
index = 1
start_hour = 0
end_hour = 2
title = "Midnight show"
host = "host-a"
topic = "Tomorrow at midnight"
[[channels]]
id = "lounge"''')

    async def test_one_notice_for_multiple_shows_reader_gets_current_needs(self):
        self.assign(schedule=self.two_shows())
        self.air.briefs.request_day_plans()
        self.air.briefs.request_day_plans()
        signal, = self.calls()
        self.assertEqual(signal["binding"], "desk-news-cal")
        result = await self.get()
        self.assertEqual(result["date"], "2026-12-14")
        self.assertEqual([r["slot_start"] for r in result["shows"]],
                         [self.midnight, self.midnight + 18 * 3600])
        self.assertEqual([r["status"] for r in result["shows"]], ["missing", "missing"])
        self.assertEqual(result["shows"][0]["topic"], "Tomorrow at midnight")
        await self.file(self.midnight)
        self.assertEqual([r["status"] for r in (await self.get())["shows"]], ["prepared", "missing"])
        with patch("signal_delivery.deliver", return_value=("accepted", False)) as send:
            await pump_signals_once(self.store, self.root, 8935, "radio", air=self.air)
            self.assertEqual(send.await_count, 1)
            self.assertEqual(send.call_args.args[3:6], ("desk-news-cal", signal["id"], "radio_newsroom_brief"))
            self.assertEqual(send.call_args.kwargs["context"], {
                "channel": "main", "source": "editorial", "reason": "day_plan", "recipient": "news-cal",
                "edition": json.loads(signal["payload_json"])["edition"],
                "slot_start": self.midnight, "slot_end": self.midnight + 86400})
            self.air.briefs.request_day_plans()
            await pump_signals_once(self.store, self.root, 8935, "radio", air=self.air)
            self.assertEqual(send.await_count, 1)
        self.assertNotIn("내일 한 번만", str(await self.get()))
        self.assertNotIn("brief_editor", str(self.air.public_on_air("main")))
        self.assertFalse(self.voice.calls)
        self.assertFalse(self.store.next_queued("main"))

    async def test_withdrawn_or_already_filed_does_not_request_replacement(self):
        self.assign()
        start = self.midnight + 18 * 3600
        await self.file(start)
        self.air.briefs.request_day_plans()
        self.assertFalse(self.calls())
        await self.file(start, withdraw=True)
        self.assertEqual((await self.get())["shows"][0]["status"], "withdrawn")
        self.air.briefs.request_day_plans()
        self.assertFalse(self.calls())
        self.assign(schedule=self.schedule.replace("Evening Talk", "Different show"))
        self.assertEqual((await self.get())["shows"][0]["status"], "missing")
        self.air.briefs.request_day_plans()
        self.assertEqual(len(self.calls()), 1)

    async def file_from_plan(self, row, actor="news-cal", **more):
        address = {"channel": "main", "slot_start": row["slot_start"]}
        r = await self.call(actor, args={"action": "brief", **address})
        self.assertFalse(r["isError"], r)
        return await self.call(actor, args={"action": "prepare", **address,
                                            "brief_revision": r["structuredContent"]["brief_revision"],
                                            "edition": row["edition"], "body": "내일 확인할 쟁점", **more})

    async def test_editor_can_fill_each_gap_once_and_only_offer_a_story_to_a_solo_host(self):
        self.assign(schedule=self.two_shows())
        first, last = (await self.get())["shows"]
        self.assertEqual(first["story_after_songs_max"], 3)
        self.assertNotIn("story_after_songs_max", last)
        self.assertTrue((await self.file_from_plan(first, actor="news-ed"))["isError"])
        self.assertTrue((await self.file_from_plan(first, edition=last["edition"]))["isError"])
        for count in (True, -1, 4):
            self.assertTrue((await self.file_from_plan(first, story_after_songs=count))["isError"])
        for count in (0, 3):
            self.assertTrue((await self.file_from_plan(last, story_after_songs=count))["isError"])
        self.assertTrue((await self.file_from_plan(first, story_after_songs=3, years_ago=5))["isError"])
        saved = await self.file_from_plan(first, story_after_songs=3)
        self.assertEqual(saved["structuredContent"]["preparation"]["story_after_songs"], 3)
        self.assertTrue((await self.file_from_plan(first, body="덮어쓰면 안 됨"))["isError"])
        self.assertTrue((await self.file_from_plan(first, story_after_songs=1))["isError"])
        self.assertFalse((await self.file_from_plan(last))["isError"])
        await self.file(first["slot_start"], withdraw=True)
        self.assertTrue((await self.file_from_plan(first))["isError"])
        self.assertTrue((await self.file_from_plan(first, story_after_songs=2))["isError"])
        completed = (await self.get())["shows"]
        self.assertEqual([r["status"] for r in completed], ["withdrawn", "prepared"])
        self.assertTrue(all("edition" not in row for row in completed))
        self.assertTrue(all("story_after_songs_max" not in row for row in completed))
        self.assertEqual(self.store.db.execute("SELECT count(*) FROM programme_briefs").fetchone()[0], 3)
        self.assertFalse(self.voice.calls)
        self.assertFalse(self.store.next_queued("main"))

    async def test_private_story_from_tomorrows_plan_waits_for_an_introduced_song_to_start(self):
        self.assign(schedule=self.two_shows())
        self.air.wired_outputs.update({"script_review", "script-host-a", "mic-host-a", "return-host-a"})
        first, _ = (await self.get())["shows"]
        result = await self.file_from_plan(first, story_after_songs=1)
        self.assertFalse(result["isError"], result)
        self.assertFalse(self.store.next_queued("main"))
        self.clock.advance(self.midnight - self.clock() + 15)
        await self.air.tick()

        async def status(actor):
            response = await self.call(actor, "radio_status", {"channel": "main", "discussion": True})
            self.assertFalse(response["isError"], response)
            return response["structuredContent"]["channel"]["next_break"]

        track = self.store.upsert_track(track_id="abcdefghijk", source=TrackSource.YOUTUBE,
                                        artist="아침", title="우편함", seconds=180)
        draft = await self.air.speak(actor="host-a", channel="main", consent=True, delivery=Delivery.SCRIPTED,
                                     text="아침의 우편함입니다.", track_id=track["id"])
        desk, script = self.air.scripts, draft["script_id"]
        event = desk._get(script)["review_event_id"]
        await desk.review("news-ed", script, 1, Verdict.APPROVE, None, None, event, lambda: None)
        await self.air.tick()
        self.assertNotIn("prepare_story", await status("host-a"))
        self.clock.advance(8)
        await self.air.tick()
        self.assertEqual(self.store.current_segment()["track_id"], track["id"])
        self.assertTrue((await status("host-a"))["prepare_story"])
        self.assertNotIn("prepare_story", await status("host-b"))
        self.assertNotIn("story_after_songs", str(self.air.public_on_air("main")))

    async def test_fresh_brief_revision_cannot_repurpose_an_old_plan(self):
        self.assign()
        original, = (await self.get())["shows"]
        self.assign("news-ed")
        self.assertTrue((await self.file_from_plan(original, actor="news-ed"))["isError"])
        self.assign(schedule=self.schedule.replace("Evening Talk", "Different show"))
        self.assertTrue((await self.file_from_plan(original))["isError"])
        replacement, = (await self.get())["shows"]
        self.store.set_mode(PlaybackMode.OFF)
        self.assertTrue((await self.file_from_plan(replacement))["isError"])
        self.store.set_mode(PlaybackMode.LIVE)
        self.clock.advance(self.midnight - self.clock())
        self.assertTrue((await self.file_from_plan(replacement))["isError"])
        self.assertEqual(self.store.db.execute("SELECT count(*) FROM programme_briefs").fetchone()[0], 0)

    async def test_durable_receipt_and_two_channels_share_an_editor_without_crossing(self):
        self.assign(schedule=self.schedule.replace('id = "lounge"', 'id = "lounge"\nbrief_editor = "news-cal"'))
        self.air.briefs.request_day_plans()
        self.assertEqual({json.loads(r["payload_json"])["channel"] for r in self.calls()}, {"main", "lounge"})
        with patch("signal_delivery.deliver", side_effect=[("main-receipt", False), ("lounge-receipt", False)]) as send:
            # The delivery pump serializes requests on a shared desk binding.
            await pump_signals_once(self.store, self.root, 8935, "radio", air=self.air)
            await pump_signals_once(self.store, self.root, 8935, "radio", air=self.air)
            self.assertEqual(send.await_count, 2)
        reopened = RadioStore(self.root / "state")
        self.addCleanup(reopened.close)
        air = AirEngine(reopened, LiveConfig(self.root), self.voice, clock=self.clock)
        self.addAsyncCleanup(air.shutdown)
        air.wired_outputs = {"desk-news-cal"}
        air.briefs.request_day_plans()
        self.worker = type(self.worker)(reopened, air.config, self.worker.search, air)
        calls = [plan["suggested_call"] for plan in await self.desk() or []]
        self.assertCountEqual(calls, [{"tool": "radio_newsroom", **self.plan, "channel": name}
                                      for name in ("main", "lounge")])
        self.assertFalse(reopened.due_signals(self.clock()))
        self.assertEqual(len(self.calls()), 2)
        other, = (await self.get(channel="lounge"))["shows"]
        self.assertEqual(other["host"], "host-b")
        self.assertTrue((await self.file_from_plan(other))["isError"])

    async def test_clock_rollback_does_not_reopen_started_day(self):
        self.assign(schedule=self.two_shows())
        self.air.briefs.request_day_plans()
        original, = self.calls()
        self.clock.now = self.midnight + 1
        await self.air.tick()
        self.assertEqual(self.store.get_shift("main", self.midnight)["status"], "on_air")
        self.clock.advance(-2)
        self.assertFalse(self.air.signal_current(original, json.loads(original["payload_json"]), self.clock()))
        self.assertTrue((await self.call("news-cal", args=self.plan))["isError"])
        self.air.briefs.request_day_plans()
        self.assertEqual(len(self.calls()), 1)

    async def test_submission_before_delivery_retires_the_notice(self):
        self.assign()
        self.air.briefs.request_day_plans()
        await self.file(self.midnight + 18 * 3600)
        with patch("signal_delivery.deliver") as send:
            await pump_signals_once(self.store, self.root, 8935, "radio", air=self.air)
            send.assert_not_called()
        self.assertEqual(self.calls()[0]["terminal_error"], "superseded")

    async def test_brief_withdrawal_follows_the_exact_programme_when_restored(self):
        self.assign()
        original, = (await self.get())["shows"]
        start = original["slot_start"]
        await self.file(start)
        await self.file(start, withdraw=True)
        self.assign(schedule=self.schedule.replace("Evening Talk", "Other programme"))
        alternate, = (await self.get())["shows"]
        self.assertFalse((await self.file_from_plan(alternate))["isError"])
        self.assign()
        restored, = (await self.get())["shows"]
        self.assertEqual(restored["status"], "withdrawn")
        self.assertNotIn("edition", restored)
        self.assertTrue((await self.file_from_plan(original))["isError"])
        self.air.briefs.request_day_plans()
        self.assertFalse(self.calls())
        # The production team can make a new explicit edit in the ordinary desk.
        await self.file(start)
        self.assertEqual((await self.get())["shows"][0]["status"], "prepared")

    async def test_rollback_without_a_midnight_host_cannot_reopen_the_previous_plan(self):
        self.assign()
        self.air.briefs.request_day_plans()
        first, = self.calls()
        original, = (await self.get())["shows"]
        self.clock.now = self.midnight + 1
        self.air.briefs.request_day_plans()
        self.assertEqual(len(self.calls()), 2)
        self.assertFalse(self.store.get_shift("main", self.midnight))
        self.clock.advance(-2)
        self.assertFalse(self.air.signal_current(first, json.loads(first["payload_json"]), self.clock()))
        self.assertTrue((await self.call("news-cal", args=self.plan))["isError"])
        self.assertTrue((await self.file_from_plan(original))["isError"])
        reopened = RadioStore(self.root / "state")
        self.addCleanup(reopened.close)
        air = AirEngine(reopened, LiveConfig(self.root), self.voice, clock=self.clock)
        self.addAsyncCleanup(air.shutdown)
        air.wired_outputs = {"desk-news-cal"}
        air.briefs.request_day_plans()
        self.assertFalse(air.signal_current(first, json.loads(first["payload_json"]), self.clock()))
        self.assertEqual(len(self.calls()), 2)
        self.clock.advance(2)
        self.assertEqual((await self.get(slot_start=self.midnight + 86400))["date"], "2026-12-15")

    async def test_fully_prepared_day_advances_without_a_notice_and_without_wiring(self):
        self.assign()
        original, = (await self.get())["shows"]
        await self.file(original["slot_start"] + 86400)
        self.clock.now = self.midnight + 1
        self.air.wired_outputs = {"cue"}
        self.air.briefs.request_day_plans()
        self.assertFalse(self.calls())
        self.clock.advance(-2)
        self.air.wired_outputs.add("desk-news-cal")
        self.air.briefs.request_day_plans()
        self.assertFalse(self.calls())
        self.assertTrue((await self.file_from_plan(original))["isError"])

    async def test_rollover_between_planning_passes_retires_earlier_plan(self):
        self.assign()
        self.air.briefs.request_day_plans()
        original, = self.calls()
        self.clock.now = self.midnight + 1
        await self.air.tick()
        self.clock.advance(-2)
        self.assertFalse(self.air.signal_current(original, json.loads(original["payload_json"]), self.clock()))
        self.assertTrue((await self.call("news-cal", args=self.plan))["isError"])
        # Simulate an exit before the next pass through the production desk.
        reopened = RadioStore(self.root / "state")
        self.addCleanup(reopened.close)
        air = AirEngine(reopened, LiveConfig(self.root), self.voice, clock=self.clock)
        self.addAsyncCleanup(air.shutdown)
        air.wired_outputs = {"desk-news-cal"}
        air.briefs.request_day_plans()
        self.assertFalse(air.signal_current(original, json.loads(original["payload_json"]), self.clock()))

    async def test_restoring_a_past_draft_instead_requires_new_copy(self):
        self.assign()
        first, = (await self.get())["shows"]
        await self.file(first["slot_start"])
        self.assign(schedule=self.schedule.replace("Evening Talk", "Other programme"))
        await self.file(first["slot_start"])
        self.assign()
        restored, = (await self.get())["shows"]
        self.assertEqual(restored["status"], "missing")
        self.assertNotEqual(restored["edition"], first["edition"])
        self.assertTrue((await self.file_from_plan(first))["isError"])
        self.assertFalse((await self.file_from_plan(restored))["isError"])

    async def test_clock_only_records_the_first_observation_and_survives_a_desk_failure(self):
        original = self.store.set_meta
        writes = []
        def count(key, value):
            if key == "production_day_start":
                writes.append(value)
                if len(writes) == 1:
                    raise OSError("temporary failure")
            return original(key, value)
        with patch.object(self.store, "set_meta", side_effect=count):
            await self.air.tick()
            self.assertFalse(writes)
            self.assign()
            with self.assertLogs("radio.air", level="WARNING"):
                await self.air.tick()
            self.assertIsNotNone(self.air.heartbeat_summary()["heartbeat_at"])
            await self.air.tick()
            self.air.briefs.request_day_plans()
            self.clock.advance(61)
            await self.air.tick()
            self.assertEqual(len(writes), 2)
            self.assertEqual(writes[0], writes[1])

    async def test_requires_enabled_private_assignment_and_live_station(self):
        self.air.briefs.request_day_plans()
        self.assertFalse(self.calls())
        with self.assertRaises(ValueError):
            self.assign("host-a")
        self.assign()
        self.air.wired_outputs = {"cue", "desk-news-ed"}
        self.air.briefs.request_day_plans()
        self.assertFalse(self.calls())
        self.air.wired_outputs.add("desk-news-cal")
        self.store.set_mode(PlaybackMode.REHEARSAL)
        self.air.briefs.request_day_plans()
        self.assertFalse(self.calls())
        self.store.set_mode(PlaybackMode.LIVE)
        self.assign(schedule=self.schedule.replace('id = "main"', 'id = "main"\nenabled = false'))
        self.air.briefs.request_day_plans()
        self.assertFalse(self.calls())
        self.assign()
        self.air.briefs.request_day_plans()
        original, = self.calls()
        payload = json.loads(original["payload_json"])
        self.assertTrue(self.air.signal_current(original, payload, self.clock()))
        self.assign("news-ed")
        self.assertFalse(self.air.signal_current(original, payload, self.clock()))
        self.air.briefs.request_day_plans()
        self.assertEqual([r["binding"] for r in self.store.due_signals(self.clock())], ["desk-news-ed"])
        for actor in ("news-cal", "guest-c", "host-a"):
            self.assertTrue((await self.call(actor, args=self.plan))["isError"])
        self.assertEqual((await self.get("news-ed"))["shows"][0]["status"], "missing")
        for extra in ({"body": "never submit"}, {"slot_start": self.midnight + 1}, {"channel": "lounge"}):
            self.assertTrue((await self.call("news-ed", args={**self.plan, **extra}))["isError"])

    async def test_station_midnight_retires_yesterdays_assignment(self):
        self.assign()
        self.air.briefs.request_day_plans()
        old, = self.calls()
        self.clock.advance(self.midnight - self.clock())
        self.assertFalse(self.air.signal_current(old, json.loads(old["payload_json"]), self.clock()))
        self.assertTrue((await self.call("news-cal", args=self.plan))["isError"])
        self.air.briefs.request_day_plans()
        new, = self.store.due_signals(self.clock())
        self.assertNotEqual(old["id"], new["id"])
        self.assertEqual(json.loads(new["payload_json"])["slot_start"], self.midnight + 86400)

    async def test_local_calendar_days_and_reading_only_shows(self):
        self.assign(schedule=self.schedule.replace("Asia/Seoul", "America/New_York"))
        tz = ZoneInfo("America/New_York")
        for before, hours in [((2026, 3, 7), 23), ((2026, 10, 31), 25)]:
            self.clock.now = datetime(*before, 19, tzinfo=tz).timestamp()
            start = self.cfg.station.broadcast_day(self.clock())[1]
            today = await self.get(slot_start=start)
            self.assertEqual(today["slot_end"] - today["slot_start"], hours * 3600)
            self.assertEqual(datetime.fromtimestamp(today["shows"][0]["slot_start"], tz).hour, 18)
        self.assign(schedule=self.schedule.replace('host = "host-a"\npanelists = ["guest-c", "guest-d"]',
                                                   'format = "reading"'))
        self.air.briefs.request_day_plans()
        self.assertFalse(self.calls())

    async def test_date_change_with_identical_instants_retires_previous_plan(self):
        self.clock.now = datetime(2026, 12, 30, 12, tzinfo=ZoneInfo("Pacific/Honolulu")).timestamp()
        self.assign(schedule=self.schedule.replace("Asia/Seoul", "Pacific/Honolulu"))
        start = self.cfg.station.broadcast_day(self.clock())[1]
        before = await self.get(slot_start=start)
        self.air.briefs.request_day_plans()
        original, = self.calls()
        self.assign(schedule=self.schedule.replace("Asia/Seoul", "Pacific/Kiritimati"))
        after = await self.get(slot_start=start)
        self.assertEqual((before["date"], after["date"]), ("2026-12-31", "2027-01-01"))
        self.assertEqual(before["slot_end"], after["slot_end"])
        self.assertFalse(self.air.signal_current(original, json.loads(original["payload_json"]), self.clock()))
        self.assertTrue((await self.file_from_plan(before["shows"][0]))["isError"])
        self.air.briefs.request_day_plans()
        fresh, = self.store.due_signals(self.clock())
        self.assertNotEqual(original["id"], fresh["id"])
        self.assertFalse((await self.file_from_plan(after["shows"][0]))["isError"])

    async def test_same_date_reschedules_only_undelivered_notices(self):
        self.assign()
        self.air.briefs.request_day_plans()
        self.assign(schedule=self.schedule.replace("Asia/Seoul", "Asia/Shanghai"))
        start = self.cfg.station.broadcast_day(self.clock())[1]
        self.assertEqual((await self.get(slot_start=start))["date"], "2026-12-14")
        with patch("signal_delivery.deliver", return_value=("accepted", False)) as send:
            self.air.briefs.request_day_plans()
            await pump_signals_once(self.store, self.root, 8935, "radio", air=self.air)
            self.assertEqual(send.await_count, 1)
            self.assertEqual(send.call_args.kwargs["context"]["slot_start"], start)
            self.assign()
            self.air.briefs.request_day_plans()
            await pump_signals_once(self.store, self.root, 8935, "radio", air=self.air)
            self.assertEqual(send.await_count, 1)

    async def test_editor_can_read_the_direction_that_changed_the_programme(self):
        def schedule(direction):
            return self.schedule.replace('title = "Evening Talk"', f'title = "Evening Talk"\ndirection = "{direction}"')

        self.assign(schedule=schedule("First question"))
        first, = (await self.get())["shows"]
        self.assertNotIn("reason", first)
        self.assertFalse((await self.file_from_plan(first))["isError"])
        self.assign(schedule=schedule("New angle"))
        changed, = (await self.get())["shows"]
        self.assertEqual(changed["status"], "missing")
        self.assertEqual(changed["reason"], "programme_changed")
        self.assertEqual(changed["direction"], "New angle")
        self.assertNotIn("New angle", str(self.air.public_on_air("main")))
        self.assertTrue((await self.file_from_plan(first))["isError"])
        self.assertFalse((await self.file_from_plan(changed))["isError"])
        new, = (await self.get())["shows"]
        self.assertEqual(new["status"], "prepared")
        self.assertNotIn("reason", new)

    async def test_late_receipt_prevents_second_call_after_timezone_edit(self):
        self.assign()
        self.air.briefs.request_day_plans()
        original, = self.calls()

        async def move_station(*args, **kwargs):
            self.assign(schedule=self.schedule.replace("Asia/Seoul", "Asia/Shanghai"))
            self.air.briefs.request_day_plans()
            return "accepted-original", False

        with patch("signal_delivery.deliver", side_effect=move_station) as send:
            await pump_signals_once(self.store, self.root, 8935, "radio", air=self.air)
            await pump_signals_once(self.store, self.root, 8935, "radio", air=self.air)
            self.air.briefs.request_day_plans()
            await pump_signals_once(self.store, self.root, 8935, "radio", air=self.air)
            send.assert_awaited_once()
        settled, = [r for r in self.calls() if r["id"] == original["id"]]
        self.assertEqual(settled["receipt_id"], "accepted-original")
        self.assertFalse(self.store.due_signals(self.clock()))

    async def test_late_refusal_survives_temporarily_switching_editors(self):
        self.assign()
        self.air.briefs.request_day_plans()
        original, = self.calls()

        async def change_editor(*args, **kwargs):
            self.assign("news-ed")
            self.air.briefs.request_day_plans()
            return None, True

        with patch("signal_delivery.deliver", side_effect=change_editor) as send:
            await pump_signals_once(self.store, self.root, 8935, "radio", air=self.air)
            self.assign()
            self.air.briefs.request_day_plans()
            await pump_signals_once(self.store, self.root, 8935, "radio", air=self.air)
            send.assert_awaited_once()
        settled, = [r for r in self.calls() if r["id"] == original["id"]]
        self.assertEqual(settled["terminal_error"], "rejected_or_unconfigured")
