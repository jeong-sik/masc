"""A question and its answer on the air, the chime between them and the recap."""

from __future__ import annotations

import asyncio
import json
from unittest.mock import patch

from radio_fixture import FakeVoice, MULTI_CHANNEL_TOML, _kst_ts
from radio_broadcast_case import BroadcastCase
from air import THREAD_HISTORY_TURNS
from models import (
    AskState,
    ControlCommand,
    PlaybackMode,
    ReplyDecision,
    SegmentKind,
    SegmentStatus,
    SignalKind,
    TrackSource,
)
from store import RadioStore
from voice import DialogueChime, SpeechTiming


class PanelTurns(BroadcastCase):
    async def test_ready_panel_reply_plays_immediately_after_its_question(self):
        self.air.dialogue_chime = DialogueChime(b"test", 3.0)
        turn = await self.ask_before_music()
        self.now += 2.0
        reply = await self.answer_panel(turn)
        song = turn["track_segment"]["id"]
        view = self.air.public_on_air("main")
        self.assertEqual(view["playing"]["id"], turn["voice_segment"]["id"])
        self.assertEqual([s["id"] for s in view["up_next"]], [reply["id"], song])
        read = await self._call_keeper("host-a", "radio_status", {"channel": "main"})
        self.assertEqual([s["id"] for s in read["structuredContent"]["channel"]["queued"]], [reply["id"], song])
        self.assertEqual(self.store.next_queued("main")["id"], reply["id"])
        self.assertEqual((await self.finish_current())["id"], reply["id"])
        self.assertEqual((await self.finish_current())["id"], song)
        self.assertIsNone(self.store.next_queued("main"))

    async def test_question_queued_during_a_song_keeps_its_reply_window(self):
        await self.air.play_track(actor="host-a", channel="main", track_id=self.track["id"])
        self.now += 1
        turn = await self.ask_before_music()
        ask_id = turn["panel_ask"]["ask_id"]
        self.now += self.config.station.panel_ask_timeout_seconds + 1
        await self.air.tick()
        self.assertEqual(self.store.current_segment("main")["kind"], SegmentKind.TRACK)
        self.assertEqual(self.store.get_panel_ask(ask_id)["state"], AskState.OPEN)
        self.assertEqual((await self.finish_current())["id"], turn["voice_segment"]["id"])
        self.now += 1
        reply = await self.answer_panel(turn)
        self.assertEqual((await self.finish_current())["id"], reply["id"])
        self.assertEqual((await self.finish_current())["id"], turn["track_segment"]["id"])

    async def test_standby_keeps_a_guest_reserved_from_queue_until_the_broadcast_reply_deadline(self):
        await self.air.play_track(actor="host-a", channel="main", track_id=self.track["id"])
        turn = await self.ask_before_music()
        timeout = self.config.station.panel_ask_timeout_seconds
        guest = turn["panel_ask"]["guest"]

        def reserved():
            return self.store.open_panel_guests({"main"}, self.now - timeout)

        self.now += timeout + 1
        await self.air.tick()
        self.assertIn(guest, reserved())
        question = await self.finish_current()
        self.assertEqual(question["id"], turn["voice_segment"]["id"])
        self.now = question["started_at"] + timeout - 1
        self.assertIn(guest, reserved())
        self.now += 1
        self.assertNotIn(guest, reserved())
        await self.air.tick()
        self.assertEqual(self.store.get_panel_ask(turn["panel_ask"]["ask_id"])["state"], AskState.EXPIRED)

    async def test_panel_deadline_applies_before_the_next_tick(self):
        turn = await self.ask_before_music()
        aid = turn["panel_ask"]["ask_id"]
        deadline = self.store.current_segment("main")["started_at"] + self.config.station.panel_ask_timeout_seconds
        await self.finish_current()
        self.now = deadline
        calls = len(self.voice.calls)
        for decision in ({"decision": "accept", "consent": True, "text": "Too late."}, {"decision": "decline"}):
            reply = await self._call_keeper("guest-c", "radio_panel_reply", {"ask_id": aid, **decision})
            self.assertTrue(reply["isError"], reply)
        self.assertEqual(len(self.voice.calls), calls)
        inbox = await self._call_keeper("guest-c", "radio_inbox", {})
        self.assertEqual(inbox["structuredContent"]["questions"], [])
        status = await self._call_keeper("host-a", "radio_status", {"channel": "main"})
        self.assertEqual(status["structuredContent"]["channel"]["open_panel_asks"], [])
        await self.air.tick()
        self.assertEqual(self.store.get_panel_ask(aid)["state"], AskState.EXPIRED)
        status = await self._call_keeper("host-a", "radio_status", {"channel": "main"})
        recap = status["structuredContent"]["channel"]["panel_recap"]
        self.assertEqual((recap["expired"], recap["answers_queued"], recap["declined"]), (1, 0, 0))

    async def test_panel_deadline_is_rechecked_after_synthesis(self):
        turn = await self.ask_before_music()
        deadline = self.store.current_segment("main")["started_at"] + self.config.station.panel_ask_timeout_seconds
        await self.finish_current()
        self.now = deadline - 0.1
        files = set(self.store.audio_dir.iterdir())
        self.voice.on_before_finish = lambda: setattr(self, "now", deadline + 0.1)
        reply = await self._call_keeper("guest-c", "radio_panel_reply", {
            "ask_id": turn["panel_ask"]["ask_id"], "decision": "accept", "consent": True, "text": "Too late.",
        })
        self.assertTrue(reply["isError"], reply)
        self.assertEqual(set(self.store.audio_dir.iterdir()), files)
        self.assertFalse(any(s["is_panel"] for s in self.store.queued_segments("main")))

    async def test_panel_timeout_retires_only_the_expired_guest_cue(self):
        first = await self.ask_before_music()
        self.now += 1
        second = await self.ask_before_music(channel="cinema")
        self.now += self.config.station.panel_ask_timeout_seconds - 1
        await self.air.tick()
        signals = self.store.due_signals(self.now, limit=50)
        asks = [json.loads(s["payload_json"])["ask_id"] for s in signals if s["kind"] == SignalKind.PANEL_ASK]
        self.assertEqual(asks, [second["panel_ask"]["ask_id"]])
        reminders = [json.loads(s["payload_json"]) for s in signals if s["kind"] == SignalKind.BREAK_DUE]
        self.assertEqual([r["panel_missed"]["ask_id"] for r in reminders if r.get("reason") == "panel_timeout"],
                         [first["panel_ask"]["ask_id"]])
        self.assertEqual(self.store.get_panel_ask(first["panel_ask"]["ask_id"])["state"], AskState.EXPIRED)

    async def test_only_aired_questions_can_time_out(self):
        def ask(segment):
            return self.store.create_panel_ask(
                guest="guest-c", prompt="Any thoughts?", ask_segment_id=segment["id"], now=self.now,
            )["id"]

        first = self.store.enqueue_segment(kind=SegmentKind.VOICE, duration=6, speaker="host-a",
                                           thread_id="first", now=self.now)
        second = self.store.enqueue_segment(kind=SegmentKind.VOICE, duration=6, speaker="host-a",
                                            thread_id="second", now=self.now)
        spoken, cancelled = ask(first), ask(second)
        self.store.start_segment(first["id"], self.now + 20)
        self.store.cancel_queued("main")
        expired = self.store.expire_stale_panel_asks("main", self.now, now=self.now + 120)
        self.assertEqual(expired, [])
        expired = self.store.expire_stale_panel_asks("main", self.now + 20, now=self.now + 140)
        self.assertEqual([a["id"] for a in expired], [spoken])
        await self.air.tick()
        self.assertEqual(self.store.get_panel_ask(cancelled)["state"], AskState.WITHDRAWN)

    async def test_dialogue_voice_follows_thread_and_requires_consent(self):
        dialogue = FakeVoice(self.store.audio_dir)
        self.air.dialogue_voice = dialogue
        turn = await self.ask_before_music()
        ask = turn["panel_ask"]
        denied = await self._call_keeper("guest-c", "radio_panel_reply", {
            "ask_id": ask["ask_id"], "decision": "accept", "text": "Do not render."})
        self.assertTrue(denied["isError"])
        await self.answer_panel(turn)
        await self.air.speak(actor="host-a", text="Listen again.", consent=True,
                             channel="main", thread_id=ask["thread_id"])
        await self.air.speak(actor="host-a", text="Regular show.", consent=True, channel="main")
        self.assertEqual([actor for actor, _ in dialogue.calls], ["host-a", "guest-c", "host-a"])
        self.assertEqual(dialogue.calls[1][1], "I hear the bass.")
        self.assertEqual(dialogue.timings, [SpeechTiming.QUESTION, SpeechTiming.REPLY, SpeechTiming.NORMAL])
        self.assertEqual(self.voice.calls, [("host-a", "Regular show.")])

    async def test_reply_after_the_song_starts_keeps_full_lead_in(self):
        dialogue = FakeVoice(self.store.audio_dir)
        self.air.dialogue_voice = dialogue
        turn = await self.ask_before_music()
        await self.finish_current()
        await self.answer_panel(turn)
        self.assertEqual(dialogue.timings, [SpeechTiming.QUESTION, SpeechTiming.NORMAL])
        self.assertEqual(self.store.current_segment("main")["id"], turn["track_segment"]["id"])

    async def test_failed_dialogue_render_never_confirms_a_silent_turn(self):
        self.air.dialogue_voice = FakeVoice(self.store.audio_dir)
        with patch.object(self.air.dialogue_voice, "synthesize", return_value=(None, 8.0)):
            with self.assertRaises(ValueError):
                await self.air.speak(actor="host-a", text="Who plays here?", consent=True,
                                     channel="main", ask_guest="guest-c", track_id=self.track["id"])
        self.assertEqual(self.store.count_open_panel_asks(), 0)
        self.assertIsNone(self.store.current_segment("main"))
        self.assertEqual(self.store.queued_segments(), [])
        turn = await self.ask_before_music()
        aid = turn["panel_ask"]["ask_id"]
        signals = self.store.due_signals(self.now)
        with patch.object(self.air.dialogue_voice, "synthesize", return_value=(None, 8.0)):
            with self.assertRaises(ValueError):
                await self.air.speak(actor="host-a", text="Another angle.", consent=True,
                                     channel="main", thread_id=turn["panel_ask"]["thread_id"])
            with self.assertRaises(ValueError):
                await self.air.panel_reply(actor="guest-c", ask_id=aid, decision=ReplyDecision.ACCEPT,
                                           consent=True, text="Bass.")
        self.assertEqual(self.store.get_panel_ask(aid)["state"], AskState.OPEN)
        self.assertIsNone(self.store.get_panel_ask(aid)["reply_segment_id"])
        self.assertEqual(self.store.due_signals(self.now), signals)
        self.assertEqual([s["id"] for s in self.store.queued_segments()], [turn["track_segment"]["id"]])
        await self.answer_panel(turn)
        self.assertEqual(self.store.get_panel_ask(aid)["state"], AskState.ANSWERED)

    async def test_pause_during_render_after_the_question_ends_leaves_the_invitation_open(self):
        turn = await self.ask_before_music()
        await self.finish_current()
        aid = turn["panel_ask"]["ask_id"]
        self.assertEqual(self.store.get_segment(turn["voice_segment"]["id"])["status"], SegmentStatus.FINISHED)
        before = set(self.store.audio_dir.iterdir())
        self.air.dialogue_voice = FakeVoice(
            self.store.audio_dir, on_before_finish=lambda: self.store.set_mode(PlaybackMode.OFF, now=self.now))
        with self.assertRaises(ValueError):
            await self.air.panel_reply(actor="guest-c", ask_id=aid, decision=ReplyDecision.ACCEPT,
                                       consent=True, text="멈추기 전 답변.")
        self.assertEqual(self.store.mode(), PlaybackMode.OFF)
        self.assertEqual(self.store.get_panel_ask(aid)["state"], AskState.OPEN)
        self.assertEqual(set(self.store.audio_dir.iterdir()), before)
        self.air.dialogue_voice.on_before_finish = None
        await self.air.control(actor=None, command=ControlCommand.RESUME)
        self.assertFalse(any(s["kind"] == SignalKind.PANEL_REPLY for s in self.store.due_signals(self.now)))
        answer = await self.answer_panel(turn)
        self.assertEqual(self.store.get_panel_ask(aid)["reply_segment_id"], answer["id"])

    async def test_missing_latest_question_does_not_reopen_an_earlier_turn(self):
        first = await self.ask_before_music()
        thread = first["panel_ask"]["thread_id"]
        latest = await self.ask_before_music(thread_id=thread)
        self.store.db.execute("UPDATE panel_asks SET ask_segment_id=NULL WHERE id=?",
                              (latest["panel_ask"]["ask_id"],))
        calls = len(self.voice.calls)
        followup = await self._call_keeper("host-a", "radio_speak", {
            "channel": "main", "text": "거기서부터 이어볼까요?", "consent": True, "thread_id": thread})
        self.assertTrue(followup["isError"])
        self.assertEqual(len(self.voice.calls), calls)

    async def test_rehearsal_preserves_open_ask_before_and_during_synthesis(self):
        turn = await self.ask_before_music()
        aid = turn["panel_ask"]["ask_id"]
        before = set(self.store.audio_dir.iterdir())
        self.air.dialogue_voice = FakeVoice(
            self.store.audio_dir, on_before_finish=lambda: self.store.set_mode(PlaybackMode.REHEARSAL))
        for mode, calls in ((PlaybackMode.REHEARSAL, 0), (PlaybackMode.LIVE, 1)):
            self.store.set_mode(mode)
            with self.assertRaises(ValueError):
                await self.air.panel_reply(actor="guest-c", ask_id=aid, decision=ReplyDecision.ACCEPT,
                                           consent=True, text="Bass.")
            self.assertEqual(len(self.air.dialogue_voice.calls), calls)
            self.assertEqual(self.store.get_panel_ask(aid)["state"], AskState.OPEN)
            self.assertEqual(set(self.store.audio_dir.iterdir()), before)

        signals = self.store.due_signals(self.now)
        with self.assertRaises(ValueError):
            await self.air.panel_reply(actor="guest-c", ask_id=aid, decision=ReplyDecision.DECLINE)
        self.assertEqual(self.store.get_panel_ask(aid)["state"], AskState.OPEN)
        self.assertEqual(self.store.due_signals(self.now), signals)
        self.store.set_mode(PlaybackMode.LIVE)
        await self.air.panel_reply(actor="guest-c", ask_id=aid, decision=ReplyDecision.DECLINE)
        self.assertEqual(self.store.get_panel_ask(aid)["state"], AskState.DECLINED)

    async def test_each_consent_stays_with_its_question_across_restart_and_channels(self):
        await self.air.play_track(actor="host-a", channel="main", track_id=self.track["id"])
        self.now += 1.0
        first = await self.ask_before_music()
        # Consecutive calls may share one clock reading. Preserve the admission
        # order of whole question/song pairs even when the second guest answers first.
        second = await self.ask_before_music(thread_id=first["panel_ask"]["thread_id"])
        other = await self.ask_before_music(channel="cinema")

        # Restore a historical queue that already contains decisions for
        # both upcoming questions. Live invitations can have a later opening time.
        def restore_answer(turn):
            ask = turn["panel_ask"]
            seg = self.store.enqueue_segment(
                channel="main", kind=SegmentKind.VOICE, duration=6, is_panel=True,
                speaker="guest-c", thread_id=ask["thread_id"], now=self.now)
            self.assertTrue(self.store.resolve_panel_ask(
                ask["ask_id"], AskState.ANSWERED, reply_segment_id=seg["id"], now=self.now))
            return seg

        self.now += 1.0
        last_reply = restore_answer(second)
        other_reply = await self.answer_panel(other)
        self.now += 1.0
        first_reply = restore_answer(first)
        wanted = [first["voice_segment"]["id"], first_reply["id"], first["track_segment"]["id"],
                  second["voice_segment"]["id"], last_reply["id"], second["track_segment"]["id"]]
        reopened = RadioStore(self.root / "state")
        try:
            self.assertEqual([s["id"] for s in reopened.queued_segments("main")], wanted)
            self.assertEqual([s["id"] for s in reopened.queued_segments("main", limit=2)], wanted[:2])
            self.assertEqual(reopened.next_queued("cinema")["id"], other_reply["id"])
            for segment_id in wanted:
                current = reopened.current_segment("main")
                reopened.finish_segment(current["id"], now=current["ends_at"])
                self.assertEqual(reopened.next_queued("main")["id"], segment_id)
                reopened.start_segment(segment_id, current["ends_at"])
        finally:
            reopened.close()

    async def test_upgrade_does_not_move_old_replies_across_another_introduction(self):
        first = await self.ask_before_music()
        self.now += 1
        second = await self.ask_before_music()
        self.now += 1
        old_reply = await self.answer_panel(first)
        # The old player ran the first song despite having its reply.
        first_seg = self.store.current_segment("main")
        self.store.finish_segment(first_seg["id"])
        song = self.store.start_segment(first["track_segment"]["id"], first_seg["ends_at"])
        self.store.finish_segment(song["id"])
        current = self.store.start_segment(second["voice_segment"]["id"], song["ends_at"])
        self.now = current["started_at"] + 1
        current_reply = await self.answer_panel(second)
        reopened = RadioStore(self.root / "state")
        try:
            wanted = [current_reply["id"], second["track_segment"]["id"], old_reply["id"]]
            self.assertEqual([s["id"] for s in reopened.queued_segments("main")], wanted)
            reopened.reconcile_orphaned_playing(current["ends_at"])
            self.assertEqual([s["id"] for s in reopened.queued_segments("main")], wanted)
        finally:
            reopened.close()

    async def test_music_does_not_wait_for_a_late_guest_or_stop_for_them(self):
        self.air.dialogue_chime = DialogueChime(b"test", 3.0)
        turn = await self.ask_before_music()
        playing = await self.finish_current()
        self.assertEqual(playing["id"], turn["track_segment"]["id"])
        self.now += 1.0
        reply = await self.answer_panel(turn)
        self.assertEqual(self.store.current_segment("main")["id"], playing["id"])
        self.assertEqual((await self.finish_current())["id"], reply["id"])

    async def _traffic_desk(self):
        path = self.data_dir / "traffic.json"
        path.write_text('{"version":1,"source":"seoul_topis","interval_minutes":15,"channels":["main"]}')
        path.chmod(0o600)
        await self.air.traffic.refresh(self.air, self.data_dir, fetch=self._traffic_reading)

    async def _traffic_reading(self, clock):
        from traffic import Report, Speed
        return Report(clock(), Speed(172, "서행"), Speed(115, "정체"))

    async def test_panel_report_before_first_question_stays_inside_its_preparation_window(self):
        self._buffer_discussion(160)
        await self._traffic_desk()
        turn = await self.ask_without_track()
        self.assertNotIn("main", self.air.traffic.demand)
        self.now += self.config.station.break_reminder_seconds
        await self.air.tick()
        self.assertIn("main", self.air.traffic.demand)
        await self._traffic_desk()
        report = await self.finish_current()
        self.assertEqual(report["audio_file"], self.air.traffic.latest.filename)
        self.assertIsNone(self.store.get_segment(turn["voice_segment"]["id"])["started_at"])
        answer = await self.answer_panel(turn)
        close = await self.air.speak(actor="host-a", channel="main", consent=True, text="Now I hear it.",
                                     thread_id=turn["panel_ask"]["thread_id"], no_reply=True)
        for item in (turn["voice_segment"], answer, close["voice_segment"]):
            self.assertEqual((await self.finish_current())["id"], item["id"])

    async def test_panel_report_after_a_finished_reply_leaves_the_microphone_with_the_host(self):
        self._limit_pickup_hold(3600)
        await self._traffic_desk()
        turn = await self.ask_without_track()
        reply = await self.answer_panel(turn)
        self.assertEqual((await self.finish_current())["id"], reply["id"])
        self.assertEqual((await self.finish_current())["audio_file"], "station-notice.mp3")
        self.assertNotIn("main", self.air.traffic.demand)
        self.now += self.config.station.break_reminder_seconds
        await self.air.tick()
        self.assertIn("main", self.air.traffic.demand)
        await self._traffic_desk()
        report = await self.finish_current()
        self.assertEqual(report["audio_file"], self.air.traffic.latest.filename)
        self.assertTrue(self.store.panel_pickup_pending("main", report["programme_key"]))
        self.assertEqual((await self.finish_current())["audio_file"], "station-notice.mp3")
        self.assertTrue(self.store.panel_pickup_pending("main", report["programme_key"]))
        close = await self.air.speak(actor="host-a", channel="main", consent=True, text="Now I hear it.",
                                     thread_id=turn["panel_ask"]["thread_id"], no_reply=True)
        self.assertEqual((await self.finish_current())["id"], close["voice_segment"]["id"])
        self.assertFalse(self.store.panel_pickup_pending("main", report["programme_key"]))

    def _limit_pickup_hold(self, seconds):
        self.cfg_path.write_text(MULTI_CHANNEL_TOML.replace(
            "[station]", f"[station]\npanel_pickup_hold_seconds = {seconds}", 1,
        ))
        self.config.reload_strict()
        self._add_breaks()

    async def _signed_off_reply(self):
        turn = await self.ask_without_track()
        answer = await self.answer_panel(turn)
        reply = await self.finish_current()
        self.assertEqual(reply["id"], answer["id"])
        current = await self.finish_current()
        return reply, self.store.get_segment(reply["id"])["ends_at"], current

    async def test_pickup_hold_limit_gives_the_air_to_music_when_the_presenter_stays_away(self):
        limit = 20
        self._limit_pickup_hold(limit)
        reply, signoff, current = await self._signed_off_reply()
        key = reply["programme_key"]
        while self.now - signoff < limit:
            self.assertEqual(current["audio_file"], "station-notice.mp3")
            self.assertTrue(self.store.panel_pickup_pending("main", key))
            current = await self.finish_current()
        self.assertNotEqual(current["audio_file"], "station-notice.mp3")
        self.assertTrue(current["kind"] == SegmentKind.TRACK or current["audio_file"] == "station-original.mp3")

    async def test_pickup_hold_limit_lets_the_auto_dj_take_over_a_station_without_notices(self):
        limit = 20
        self._limit_pickup_hold(limit)
        self.air.breaks = None
        answer = await self.answer_panel(await self.ask_without_track())
        reply = await self.finish_current()
        self.assertEqual(reply["id"], answer["id"])
        signoff = self.store.get_segment(reply["id"])["ends_at"]
        self.assertIsNone(await self.finish_current())
        self.now = signoff + limit - 1
        await self.air.tick()
        self.assertIsNone(self.store.current_segment("main"))
        self.assertTrue(self.store.panel_pickup_pending("main", reply["programme_key"]))
        self.now = signoff + limit + self.config.station.idle_spot_delay_seconds
        await self.air.tick()
        self.assertEqual(self.store.current_segment("main")["kind"], SegmentKind.TRACK)
        # The station's song covers the wait. The presenter can still answer the guest.
        self.assertTrue(self.store.panel_pickup_pending("main", reply["programme_key"]))

    async def test_pickup_hold_limit_opens_the_report_gate_before_the_late_report_delay(self):
        limit = 30
        self.cfg_path.write_text(MULTI_CHANNEL_TOML.replace(
            "[station]", f"[station]\npanel_pickup_hold_seconds = {limit}\nbreak_reminder_seconds = 300", 1,
        ))
        self.config.reload_strict()
        self._add_breaks()
        _, signoff, _ = await self._signed_off_reply()
        channel = self.config.station.channel("main")
        self.assertFalse(self.air.report_gap(channel, signoff + limit - 1))
        self.assertTrue(self.air.report_gap(channel, signoff + limit))

    async def test_pickup_hold_limit_counts_from_the_guests_sign_off(self):
        limit = 20
        self._limit_pickup_hold(limit)
        turn = await self.ask_without_track()
        answer = await self.answer_panel(turn)
        reply = await self.finish_current()
        self.assertEqual(reply["id"], answer["id"])
        key = reply["programme_key"]
        # A reply still on air holds the floor, however late the clock is.
        self.assertTrue(self.air.pickup_holds_floor("main", key, self.now + 10 * limit))
        await self.finish_current()
        signoff = self.store.get_segment(reply["id"])["ends_at"]
        self.assertTrue(self.air.pickup_holds_floor("main", key, signoff + limit - 1))
        self.assertFalse(self.air.pickup_holds_floor("main", key, signoff + limit))

    async def test_presenter_returning_inside_the_limit_still_closes_the_exchange(self):
        self._limit_pickup_hold(600)
        turn = await self.ask_without_track()
        answer = await self.answer_panel(turn)
        reply = await self.finish_current()
        self.assertEqual(reply["id"], answer["id"])
        self.assertEqual((await self.finish_current())["audio_file"], "station-notice.mp3")
        close = await self.air.speak(actor="host-a", channel="main", consent=True, text="Now I hear it.",
                                     thread_id=turn["panel_ask"]["thread_id"], no_reply=True)
        self.assertEqual((await self.finish_current())["id"], close["voice_segment"]["id"])
        self.assertFalse(self.store.panel_pickup_pending("main", reply["programme_key"]))

    async def test_panel_report_cannot_replace_a_live_guests_turn_after_a_long_wait(self):
        self._add_breaks()
        await self._traffic_desk()
        turn = await self.ask_without_track()
        await self.finish_current()
        self.now += self.config.station.break_reminder_seconds
        await self.air.tick()
        self.assertNotIn("main", self.air.traffic.demand)
        answer = await self.answer_panel(turn)
        self.assertEqual((await self.finish_current())["id"], answer["id"])

    async def test_panel_report_cannot_extend_preparation_when_the_clip_no_longer_fits(self):
        self._buffer_discussion(88)
        await self._traffic_desk()
        turn = await self.ask_without_track()
        self.now += 75
        await self.air.tick()
        await self._traffic_desk()
        self.assertIsNotNone(self.air.traffic.latest)
        self.assertEqual((await self.finish_current())["id"], turn["voice_segment"]["id"])
        self.assertFalse(self.store.traffic_since("main", self.now - 100))

    async def test_panel_report_demand_expires_when_the_guest_answers(self):
        self._buffer_discussion(160)
        await self._traffic_desk()
        turn = await self.ask_without_track()
        self.now += self.config.station.break_reminder_seconds
        await self.air.tick()
        self.assertIn("main", self.air.traffic.demand)
        await self.answer_panel(turn)
        with patch.object(self, "_traffic_reading") as fetch:
            await self._traffic_desk()
        fetch.assert_not_awaited()

    async def test_panel_report_respects_listener_priority_even_during_preparation(self):
        self._buffer_discussion(160)
        await self._traffic_desk()
        await self.ask_without_track()
        self.store.add_listener_request(channel="main", listener_name="A", query_text="Next track",
                                        now=self.now)
        self.now += self.config.station.break_reminder_seconds
        await self.air.tick()
        self.assertNotIn("main", self.air.traffic.demand)

    async def queued_idle_notice(self, channel):
        # Stations upgraded from the queue-based publisher may have pending notices.
        filename, duration = await self.voice.synthesize("station", "Stay tuned.")
        return self.store.enqueue_segment(
            channel=channel, kind=SegmentKind.SPOT, duration=duration, speaker="station",
            title="Notice", text="Stay tuned.", audio_file=filename, now=self.now,
        )

    async def prepared_notice(self, channel):
        pending = self.air._standby[channel].pending
        self.assertIsNotNone(pending)
        notice = await pending
        self.assertIsNotNone(notice)
        self.assertIsNone(self.store.next_queued(channel))
        return notice

    async def test_one_station_id_bridges_a_reply_ready_during_the_chime(self):
        self.air.dialogue_voice = FakeVoice(self.store.audio_dir)
        self.air.dialogue_chime = DialogueChime(b"station-id", 3.0)
        turn = await self.ask_without_track()
        cue = await self.finish_current()
        self.assertEqual(cue["kind"], SegmentKind.SPOT)
        self.assertEqual(cue["speaker"], "station")
        self.assertEqual((self.store.audio_dir / cue["audio_file"]).read_bytes(), b"station-id")
        self.assertEqual(self.store.count_open_panel_asks(), 1)
        self.now += 2.47
        self.assertAlmostEqual(self.air.next_tick_delay(1), 0.53, places=5)
        answer = await self.answer_panel(turn)
        self.assertEqual(self.air.dialogue_voice.timings[-1], SpeechTiming.REPLY)
        self.assertEqual(self.store.current_segment("main")["id"], cue["id"])
        self.assertEqual((await self.finish_current())["id"], answer["id"])
        self.assertIsNone(await self.finish_current())
        await self.air.speak(actor="host-a", text="Thanks. Now listen for that bass.", consent=True,
                             thread_id=turn["panel_ask"]["thread_id"], track_id=self.track["id"])
        self.assertEqual((await self.finish_current())["kind"], SegmentKind.TRACK)

    async def test_reel_holds_music_for_the_guest_and_the_presenter_across_station_ids(self):
        self._add_breaks()
        self.air.dialogue_chime = DialogueChime(b"station-id", 3.0)
        turn = await self.ask_without_track()
        await self.finish_current()
        for _ in range(2):
            self.assertEqual((await self.finish_current())["audio_file"], "station-notice.mp3")
        reply = await self.answer_panel(turn)
        self.assertEqual((await self.finish_current())["id"], reply["id"])
        key = self.store.current_segment("main")["programme_key"]
        for _ in range(2):
            self.assertEqual((await self.finish_current())["audio_file"], "station-notice.mp3")
        reopened = RadioStore(self.store.state_dir)
        try:
            self.assertTrue(reopened.panel_pickup_pending("main", key))
            self.assertFalse(reopened.panel_pickup_pending("main", "different-programme"))
        finally:
            reopened.close()
        second = await self._prepared_followup(turn)
        self.assertEqual((await self.finish_current())["id"], second["voice_segment"]["id"])
        answer = await self.answer_panel(second)
        self.assertEqual((await self.finish_current())["id"], answer["id"])
        audio, duration = await self.voice.synthesize("station", "A bulletin.")
        notice = self.store.enqueue_segment(channel="main", kind=SegmentKind.VOICE, duration=duration,
                                            speaker="station", audio_file=audio,
                                            text="A bulletin.", programme_key=key, now=self.now)
        self.assertEqual((await self.finish_current())["id"], notice["id"])
        self.assertTrue(self.store.panel_pickup_pending("main", key))
        closing = await self.air.speak(actor="host-a", channel="main", consent=True, text="Now I hear it.",
                                      thread_id=turn["panel_ask"]["thread_id"])
        self.assertEqual((await self.finish_current())["id"], closing["voice_segment"]["id"])
        self.assertFalse(self.store.panel_pickup_pending("main", key))
        self.assertEqual((await self.finish_current())["audio_file"], "station-original.mp3")

    async def test_returning_presenter_does_not_inherit_a_previous_panel_turn(self):
        config = MULTI_CHANNEL_TOML.split("  [[channels.shows]]", 1)[0]
        self.cfg_path.write_text(config)
        self.config.reload_strict()
        await self.answer_panel(await self.ask_without_track())
        reply = await self.finish_current()
        self.assertIsNone(await self.finish_current())
        self.assertTrue(self.store.panel_pickup_pending("main", reply["programme_key"]))

        # Let the next host speak without starting a song, which would itself release the turn.
        self.cfg_path.write_text(config.replace('default_host = "host-a"', 'default_host = "host-b"'))
        self.config.reload_strict()
        await self.air.speak(actor="host-b", channel="main", text="Another programme.", consent=True)
        self.assertEqual(self.store.current_segment("main")["speaker"], "host-b")
        self.cfg_path.write_text(config)
        self.config.reload_strict()
        track = await self.finish_current()
        self.assertFalse(self.store.panel_pickup_pending("main", reply["programme_key"]))
        self.assertEqual(track["kind"], SegmentKind.TRACK)

    async def test_disabled_channel_drops_a_finished_panel_turn_without_any_queue(self):
        await self.answer_panel(await self.ask_without_track())
        reply = await self.finish_current()
        self.assertIsNone(await self.finish_current())
        self.cfg_path.write_text(MULTI_CHANNEL_TOML.replace('id = "main"', 'id = "main"\nenabled = false'))
        self.config.reload_strict()
        await self.air.tick()
        self.cfg_path.write_text(MULTI_CHANNEL_TOML)
        self.config.reload_strict()
        await self.air.tick()
        self.now += self.config.station.idle_spot_delay_seconds
        await self.air.tick()
        self.assertFalse(self.store.panel_pickup_pending("main", reply["programme_key"]))
        self.assertEqual(self.store.current_segment("main")["kind"], SegmentKind.TRACK)

    async def test_channel_stop_releases_the_return_to_the_host(self):
        turn = await self.ask_without_track()
        await self.answer_panel(turn)
        reply = await self.finish_current()
        self.assertTrue(self.store.panel_pickup_pending("main", reply["programme_key"]))
        await self.air.control(actor="host-a", channel="main", command=ControlCommand.STOP)
        self.assertFalse(self.store.panel_pickup_pending("main", reply["programme_key"]))

    async def test_a_different_conversation_cannot_schedule_music_over_the_guest(self):
        first = await self._question_during_music()
        await self.answer_panel(first)
        other = await self.air.speak(actor="host-a", consent=True, text="What did you hear?", ask_guest="guest-c")
        with self.assertRaises(ValueError):
            await self.air.speak(actor="host-a", text="Closing.", consent=True, track_id=self.track["id"],
                                 thread_id=first["panel_ask"]["thread_id"])
        self.assertEqual(self.store.queued_segments("main")[-1]["id"], other["voice_segment"]["id"])

    async def test_unanswered_standalone_question_reserves_the_guest_turn_before_music(self):
        turn = await self.ask_without_track()
        before = len(self.voice.calls)
        song = {"channel": "main", "track_id": self.track["id"]}
        for delivery in ("ad_lib", "scripted"):
            result = await self._call_keeper("host-a", "radio_speak", {
                **song, "text": "Next song.", "consent": True, "delivery": delivery,
            })
            self.assertTrue(result["isError"], result)
        with self.assertRaises(ValueError):
            await self.air.play_track(actor="host-a", **song)
        self.assertEqual(len(self.voice.calls), before)
        self.assertFalse(self.store.queued_segments("main"))
        reply = await self.answer_panel(turn)
        closing = await self.air.speak(actor="host-a", **song, text="Thanks. Let's listen.", consent=True)
        self.assertEqual((await self.finish_current())["id"], reply["id"])
        self.assertEqual((await self.finish_current())["id"], closing["voice_segment"]["id"])
        self.assertEqual((await self.finish_current())["id"], closing["track_segment"]["id"])

    async def test_chime_does_not_loop_or_cover_unrelated_speech(self):
        self.disable_auto_dj()
        self.air.dialogue_chime = DialogueChime(b"station-id", 3.0)
        await self.ask_without_track()
        self.assertEqual((await self.finish_current())["kind"], SegmentKind.SPOT)
        self.assertIsNone(await self.finish_current())
        await self.air.speak(actor="host-a", channel="main", text="Another thought.", consent=True)
        self.assertIsNone(await self.finish_current())
        self.assertEqual(self.store.count_open_panel_asks(), 1)

    async def test_unanswered_chime_keeps_automatic_music_out_of_the_exchange(self):
        self.air.dialogue_chime = DialogueChime(b"station-id", 3.0)
        turn = await self.ask_without_track()
        self.assertEqual((await self.finish_current())["kind"], SegmentKind.SPOT)
        self.assertIsNone(await self.finish_current())
        self.assertEqual(self.store.count_open_panel_asks("main"), 1)
        reply = await self.answer_panel(turn)
        self.assertEqual(self.store.current_segment("main")["id"], reply["id"])
        self.assertIsNone(await self.finish_current())
        await self.air.speak(actor="host-a", text="Thanks for coming.", consent=True)
        self.assertEqual((await self.finish_current())["kind"], SegmentKind.TRACK)

    def install_notice(self):
        spots = self.data_dir / "spots.json"
        spots.write_text(json.dumps([{"id": "notice", "title": "Notice", "words": "Stay tuned."}]))
        spots.chmod(0o600)

    async def test_spot_after_chime_rechecks_the_exact_pending_turn(self):
        self.disable_auto_dj()
        self.install_notice()
        self.air.dialogue_chime = DialogueChime(b"station-id", 3.0)
        await self.ask_without_track()
        await self.finish_current()
        self.assertIsNone(await self.finish_current())
        prepared = await self.prepared_notice("main")
        await self.air.tick()
        self.assertEqual(self.store.current_segment("main")["id"], prepared.segment_id)
        await self.ask_without_track()
        self.assertEqual(self.store.count_open_panel_asks("main"), 2)
        self.assertEqual((await self.finish_current())["kind"], SegmentKind.VOICE)
        self.air.stage_active_fn = lambda channel, now: channel == "main"
        self.assertIsNone(await self.finish_current())
        self.air.stage_active_fn = None
        pending = self.air._standby["main"].pending
        if pending:
            await asyncio.gather(pending, return_exceptions=True)
            self.assertTrue(pending.cancelled())
        await self.air.tick()
        self.assertIsNone(self.store.current_segment("main"))
        self.assertIsNone(self.air._standby["main"].pending)

    async def check_notice_crossing_boundary(self, channel, host, closing):
        self.disable_auto_dj()
        self.install_notice()
        self.air.dialogue_chime = DialogueChime(b"station-id", 3.0)
        self.now = _kst_ts(closing, 59) + 39
        await self.air.speak(actor=host, channel=channel, text="What happened?",
                             ask_guest="guest-c", consent=True)
        self.assertEqual((await self.finish_current(channel))["kind"], SegmentKind.SPOT)
        self.assertIsNone(await self.finish_current(channel))
        notice = await self.prepared_notice(channel)
        self.now += 14
        await self.air.tick()
        self.assertIsNone(self.store.get_segment(notice.segment_id))
        self.assertIsNone(self.store.current_segment(channel))

    async def test_notice_after_chime_cannot_cross_into_the_next_show(self):
        await self.check_notice_crossing_boundary("main", "host-a", 23)

    async def test_notice_after_chime_cannot_start_off_air(self):
        await self.check_notice_crossing_boundary("cinema", "host-b", 17)

    async def test_stage_started_after_render_displaces_the_queued_notice(self):
        self.disable_auto_dj()
        self.air.dialogue_chime = DialogueChime(b"station-id", 3.0)
        turn = await self.ask_without_track()
        await self.finish_current()
        await self.finish_current()
        queued = await self.queued_idle_notice("main")
        self.air.stage_active_fn = lambda channel, now: channel == "main"
        await self.air.tick()
        self.assertIsNone(self.store.current_segment("main"))
        self.assertEqual(self.store.get_segment(queued["id"])["status"], SegmentStatus.CANCELLED)
        self.assertIsNone(self.store.get_segment(queued["id"])["started_at"])
        self.air.stage_active_fn = None
        answer = await self.answer_panel(turn)
        self.assertEqual(self.store.current_segment("main")["id"], answer["id"])

    async def test_cancelled_notice_does_not_force_a_song_on_a_continuous_channel(self):
        self.install_notice()
        self.cfg_path.write_text(MULTI_CHANNEL_TOML.split("[[channels.shows]]", 1)[0])
        queued = await self.queued_idle_notice("main")
        self.air.stage_active_fn = lambda channel, now: True
        await self.air.tick()
        self.assertIsNone(self.store.current_segment("main"))
        self.assertEqual(self.store.get_segment(queued["id"])["status"], SegmentStatus.CANCELLED)
        self.assertEqual(self.air._standby["main"].spot_streak, 0)
        self.air.stage_active_fn = None
        await self.air.speak(actor="host-a", channel="main", text="Welcome back.", consent=True)
        ready = await self.prepared_notice("main")
        self.assertEqual((await self.finish_current())["id"], ready.segment_id)

    async def test_queued_notice_cannot_start_in_a_later_slot(self):
        self.install_notice()
        self.now = _kst_ts(17, 59) + 50
        queued = await self.queued_idle_notice("cinema")
        self.now += 11
        await self.air.tick()
        self.assertIsNone(self.store.current_segment("cinema"))
        self.assertEqual(self.store.get_segment(queued["id"])["status"], SegmentStatus.CANCELLED)

    async def test_a_short_song_that_fits_still_waits_for_the_guest(self):
        self.install_notice()
        self.air.dialogue_chime = DialogueChime(b"station-id", 3.0)
        self.now = _kst_ts(17, 59) + 36
        await self.air.speak(actor="host-b", channel="cinema", text="Your take?",
                             ask_guest="guest-c", consent=True)
        await self.finish_current("cinema")
        await self.finish_current("cinema")
        self.now += self.config.station.idle_spot_delay_seconds
        await self.prepared_notice("cinema")
        await self.air.tick()
        self.assertIsNone(self.store.current_segment("cinema"))
        self.now += 0.5
        await self.air.tick()
        self.assertIsNone(self.store.current_segment("cinema"))
        self.store.upsert_track(track_id="abcdefghijk", source=TrackSource.YOUTUBE,
                                artist="Test", title="Outro", seconds=4, added_by="host-b")
        self.now += 0.5
        await self.air.tick()
        self.assertIsNone(self.store.current_segment("cinema"))
        self.assertEqual(self.store.count_open_panel_asks("cinema"), 1)

    async def test_continuous_channel_keeps_a_notice_rendered_across_the_hour(self):
        self.install_notice()
        self.cfg_path.write_text(MULTI_CHANNEL_TOML.split("[[channels.shows]]", 1)[0])
        self.assertEqual(self.config.station.channel("main").schedule_mode(), "continuous")
        self.now = _kst_ts(17, 59) + 58
        await self.air.speak(actor="host-a", channel="main", text="Stay with us.", consent=True)
        prepared = await self.prepared_notice("main")
        self.assertEqual((await self.finish_current())["id"], prepared.segment_id)

    async def test_no_chime_for_declined_stage_or_off_air_turns(self):
        self.disable_auto_dj()
        self.air.dialogue_chime = DialogueChime(b"station-id", 3.0)
        turn = await self.ask_without_track()
        await self.air.panel_reply(actor="guest-c", decision=ReplyDecision.DECLINE,
                                   ask_id=turn["panel_ask"]["ask_id"])
        self.assertIsNone(await self.finish_current())
        await self.ask_without_track()
        self.air.stage_active_fn = lambda channel, now: channel == "main"
        self.assertIsNone(await self.finish_current())
        self.air.stage_active_fn = None
        self.now = _kst_ts(23, 59) + 52
        await self.ask_without_track()
        self.assertIsNone(await self.finish_current())

    async def test_chime_write_failure_preserves_invitation_and_reply(self):
        self.air.dialogue_chime = DialogueChime(b"station-id", 3.0)
        turn = await self.ask_without_track()
        with patch.object(DialogueChime, "publish", side_effect=OSError("offline")):
            self.assertIsNone(await self.finish_current())
        answer = await self.answer_panel(turn)
        self.assertEqual(self.store.current_segment("main")["id"], answer["id"])

    async def test_late_reply_cannot_jump_into_an_unrelated_track_introduction(self):
        turn = await self.ask_before_music()
        await self.finish_current()
        self.now += 1
        other = await self.air.speak(actor="host-a", text="Next up {song}", consent=True,
                                     track_id=self.track["id"])
        self.now += 1
        reply = await self.answer_panel(turn)
        for expected in (other["voice_segment"], other["track_segment"], reply):
            self.assertEqual((await self.finish_current())["id"], expected["id"])

    async def test_declined_guest_does_not_delay_music(self):
        turn = await self.ask_before_music()
        self.now += 1
        result = await self._call_keeper("guest-c", "radio_panel_reply", {
            "ask_id": turn["panel_ask"]["ask_id"], "decision": "decline"})
        self.assertFalse(result["isError"], result)
        self.assertEqual((await self.finish_current())["id"], turn["track_segment"]["id"])
        self.assertIsNone(self.store.next_queued("main"))

    async def test_withdrawn_panel_reply_leaves_the_song_in_place(self):
        turn = await self.ask_before_music()
        self.now += 1.0
        await self.answer_panel(turn)
        result = await self._call_keeper("guest-c", "radio_panel_withdraw", {
            "ask_id": turn["panel_ask"]["ask_id"]})
        self.assertFalse(result["isError"], result)
        self.assertEqual((await self.finish_current())["id"], turn["track_segment"]["id"])
        self.assertIsNone(self.store.next_queued("main"))

    async def test_panel_recap_tracks_aired_words_not_the_prompt_or_a_queued_answer(self):
        async def status(channel="cinema"):
            reply = await self._call_keeper("host-b", "radio_status", {"channel": channel})
            return reply["structuredContent"]["channel"]

        before = await status()
        self.assertIsNone(before["panel_recap"])
        self.assertEqual(before["panel_thread"], [])
        ask = await self._call_keeper("host-b", "radio_speak", {
            "channel": "cinema", "text": "어떤 소리가 남았어요?", "consent": True,
            "ask_guest": "guest-c", "question": "Internal planning note",
        })
        info = ask["structuredContent"]["panel_ask"]
        await self._call_keeper("guest-c", "radio_panel_reply", {
            "ask_id": info["ask_id"], "decision": "accept", "consent": True,
            "text": "발걸음이 멎은 순간이요.",
        })
        pending = (await status())["panel_recap"]
        self.assertEqual(pending["questions_started"], 1)
        self.assertEqual(pending["answers_queued"], 1)
        self.assertEqual(pending["answers_started"], 0)
        self.assertIsNone(pending["last_exchange"])
        self.now += 9
        await self.air.tick()
        aired = (await status())["panel_recap"]
        self.assertEqual(aired["answers_started"], 1)
        self.assertEqual(aired["answers_queued"], 0)
        pair = aired["last_exchange"]
        self.assertEqual(pair["thread_id"], info["thread_id"])
        self.assertEqual(pair["question"], "어떤 소리가 남았어요?")
        self.assertEqual(pair["answer"], "발걸음이 멎은 순간이요.")
        self.assertEqual(pair["gap_seconds"], 3)
        self.assertTrue(pair["answer_playing"])
        self.assertIsNone((await status("main"))["panel_recap"])

        self.now += 6
        await self.air.tick()
        for i in range(10):
            self.now += 5
            row = self.store.enqueue_segment(
                channel="cinema", kind=SegmentKind.SPOT, duration=5, speaker="station", now=self.now,
            )
            self.store.start_segment(row["id"], self.now)
            self.store.finish_segment(row["id"], now=self.now + 5)
        self.assertTrue(all(not s["is_panel"] for s in (await status())["recent"]))
        completed = {**pair, "answer_playing": False}
        self.assertEqual((await status())["panel_recap"]["last_exchange"], completed)
        # The spots pushed the exchange out of `recent`; the host still reads it.
        self.assertEqual(
            [(s["speaker"], s["text"]) for s in (await status())["panel_thread"]],
            [("host-b", "어떤 소리가 남았어요?"), ("guest-c", "발걸음이 멎은 순간이요.")],
        )
        self.now = _kst_ts(18, 1)
        next_slot = await status()
        self.assertIsNone(next_slot["panel_recap"])
        # The show is over, so its conversation cannot be continued.
        self.assertEqual(next_slot["panel_thread"], [])
        previous = next_slot["active_shift"]["previous_show_handover"]
        self.assertEqual(previous["panel_recap"]["last_exchange"], completed)
        await self.air.panel_withdraw(actor="guest-c", ask_id=info["ask_id"])
        redacted = (await status())["active_shift"]["previous_show_handover"]["panel_recap"]
        self.assertEqual((redacted["questions_started"], redacted["answers_started"]), (1, 0))
        self.assertIsNone(redacted["last_exchange"])

    async def test_conversation_keeps_the_brief_and_each_speakers_own_direction(self):
        self.cfg_path.write_text(MULTI_CHANNEL_TOML.replace('title = "All-Day Main"', """
  title = "All-Day Main"
  audience = "처음 혼자 공연을 보러 온 사람"
  lens = "공연을 마치고 집에 가는 길"
  direction = "청취자가 떠오르는 기차역의 소리를 함께 찾는다."
""") + """
[participants.speech.host-a]
direction = "Let the guest challenge your premise."
[participants.speech.guest-c]
direction = "Take the side of the sound engineer."
""")
        self.config.reload_strict()
        asked = await self.ask_without_track()
        entry = await self._panel_inbox_entry(asked)
        host = (await self._call_keeper("host-a", "radio_status",
                                       {"channel": "main", "discussion": True}))["structuredContent"]
        self.assertEqual(entry["show"], host["channel"]["show"])
        self.assertEqual(host["my_speech"], {"direction": "Let the guest challenge your premise."})
        self.assertEqual(entry["my_speech"], {"direction": "Take the side of the sound engineer."})
        self.assertNotIn(entry["my_speech"]["direction"], json.dumps(host))
        self.assertNotIn(host["my_speech"]["direction"], json.dumps(entry))
        public = json.dumps(self.air.public_on_air("main"), ensure_ascii=False)
        for detail in (entry["show"]["direction"], entry["my_speech"]["direction"], host["my_speech"]["direction"]):
            self.assertNotIn(detail, public)

    async def test_guest_can_recall_an_earlier_answer_outside_the_recent_window(self):
        self.disable_auto_dj()
        first = await self.ask_without_track()
        await self.answer_panel(first)
        await self.finish_current()
        await self.finish_current()
        earlier = await self._prepared_followup(first, question="막차에서 무슨 소리가 들렸어요?")
        reply = await self.answer_panel(earlier)
        await self.finish_current()
        await self.finish_current()
        for i in range(THREAD_HISTORY_TURNS // 2 + 1):
            turn = await self._prepared_followup(first, question=f"Another subject {i}?")
            # Identical private instructions cannot stand in for an aired question.
            self.assertIsNone((await self._panel_inbox_entry(turn))["previous_exchange"])
            await self.air.panel_reply(actor="guest-c", ask_id=turn["panel_ask"]["ask_id"],
                                       decision=ReplyDecision.ACCEPT, consent=True, text=f"Another reply {i}.")
            await self.finish_current()
            await self.finish_current()
        current = await self._prepared_followup(first, question=earlier["voice_segment"]["text"])
        entry = await self._panel_inbox_entry(current)
        self.assertNotIn(reply["id"], [row["id"] for row in entry["thread_history"]])
        previous = entry["previous_exchange"]
        self.assertEqual(previous["ask_id"], earlier["panel_ask"]["ask_id"])
        self.assertEqual((previous["question"], previous["answer"]), (entry["host_text"], reply["text"]))
        self.assertNotIn(entry["question"], json.dumps(previous, ensure_ascii=False))
        self.assertNotIn("previous_exchange", await self._panel_inbox_entry(current, history=False))
        # The clock was corrected after the question aired. An addressed
        # fork still needs the original exchange beyond its voice window.
        self.store.db.execute("UPDATE segments SET started_at=? WHERE id=?",
                              (previous["asked_at"] - 1, reply["id"]))
        event = (await self._live_fork(current))["webhook_event_id"]
        invitation = await self.worker.dispatch("guest-c", "radio_inbox", {"webhook_event_id": event},
                                                lambda: None, grant=event)
        self.assertEqual(invitation["question"]["previous_exchange"]["ask_id"], previous["ask_id"])
        await self.air.panel_withdraw(actor="guest-c", ask_id=earlier["panel_ask"]["ask_id"])
        self.assertIsNone((await self._panel_inbox_entry(current))["previous_exchange"])

    async def test_panel_fork_uses_playout_order_across_clock_corrections(self):
        self.disable_auto_dj()
        turn = await self.ask_without_track()
        answer = await self.answer_panel(turn)
        await self.finish_current()
        await self.finish_current()
        first = self.store.get_panel_ask(turn["panel_ask"]["ask_id"])
        question = self.store.get_segment(first["ask_segment_id"])
        reply = self.store.get_segment(answer["id"])
        followup = {**first, "turn_index": first["turn_index"] + 1}

        def end(now):
            return self.store.preceding_reply_end(followup, question["programme_key"], now)

        self.assertEqual(end(self.now), reply["ends_at"])
        self.store.db.execute("UPDATE segments SET started_at=? WHERE id=?",
                              (question["started_at"] - 1, reply["id"]))
        self.assertEqual(end(self.now), reply["ends_at"])
        self.assertIsNone(end(reply["ends_at"] - 1))
        # A later wall time cannot legitimize an earlier playout position.
        self.store.db.execute("UPDATE segments SET start_seq=0, started_at=? WHERE id=?",
                              (reply["started_at"], reply["id"]))
        self.assertIsNone(end(self.now))
        # Rows from before position tracking retain the timestamp rule.
        self.store.db.execute("UPDATE segments SET start_seq=0 WHERE id=?", (question["id"],))
        self.assertEqual(end(self.now), reply["ends_at"])
        self.store.db.execute("UPDATE segments SET started_at=? WHERE id=?",
                              (question["started_at"] - 1, reply["id"]))
        self.assertIsNone(end(self.now))

    async def test_on_demand_recall_belongs_to_the_actual_presenter(self):
        self.cfg_path.write_text(MULTI_CHANNEL_TOML.split("  [[channels.shows]]", 1)[0]
                                 .replace('default_host = "host-a"', ''))
        self.config.reload_strict()
        self.disable_auto_dj()
        first = await self.ask_without_track()
        await self.answer_panel(first)
        await self.finish_current()
        await self.finish_current()
        later = await self._prepared_followup(first, question="Anything else?")
        await self.answer_panel(later)
        await self.finish_current()
        await self.finish_current()
        for actor in ("host-a", "host-b", "guest-c"):
            result = await self._call_keeper(actor, "radio_status", {"channel": "main", "discussion": True})
            self.assertFalse(result["isError"], result)
            channel = result["structuredContent"]["channel"]
            self.assertIsNone(channel["active_host"])
            if actor == "host-a":
                self.assertEqual(channel["previous_exchange"]["ask_id"], first["panel_ask"]["ask_id"])
            else:
                self.assertNotIn("previous_exchange", channel)
        op = await self._call_op("radio_status", {"channel": "main", "discussion": True})
        self.assertNotIn("previous_exchange", op["structuredContent"]["result"]["channel"])

    async def test_host_sees_an_earlier_exchange_when_an_answer_recurs_under_another_question(self):
        self.disable_auto_dj()
        async def discussion(actor):
            result = await self._call_keeper(actor, "radio_status", {"channel": "main", "discussion": True})
            self.assertFalse(result["isError"], result)
            return result["structuredContent"]["channel"]

        first = await self.ask_without_track()
        await self.answer_panel(first)
        await self.finish_current()
        await self.finish_current()
        self.assertIsNone((await discussion("host-a"))["previous_exchange"])
        changed = await self._prepared_followup(first, question="What did you hear next?")
        self.assertIsNone((await self._panel_inbox_entry(changed))["previous_exchange"])
        await self.answer_panel(changed)
        await self.finish_current()
        await self.finish_current()
        host = await discussion("host-a")
        earlier = host["previous_exchange"]
        self.assertEqual(earlier["ask_id"], first["panel_ask"]["ask_id"])
        self.assertNotEqual(earlier["question"], host["panel_recap"]["last_exchange"]["question"])
        self.assertEqual(earlier["answer"], host["panel_recap"]["last_exchange"]["answer"])
        self.assertNotIn("previous_exchange", await discussion("guest-c"))
        self.assertNotIn("previous_exchange", self.air.public_on_air("main"))
        await self.air.panel_withdraw(actor="guest-c", ask_id=first["panel_ask"]["ask_id"])
        self.assertIsNone((await discussion("host-a"))["previous_exchange"])
        another = await self.ask_without_track()
        self.assertIsNone((await self._panel_inbox_entry(another))["previous_exchange"])

    async def test_panel_opening_survives_followups_but_never_overrides_consent(self):
        async def status():
            result = await self._call_keeper("host-a", "radio_status", {"channel": "main"})
            return result["structuredContent"]["channel"]

        self.disable_auto_dj()
        opening = await self.air.speak(actor="host-a", channel="main", consent=True,
                                       ask_guest="guest-c", text="What made you stay?", question="Opening")
        reply = await self.answer_panel(opening)
        self.assertIsNone((await status())["panel_opening"])
        await self.finish_current()
        self.assertIsNone((await status())["panel_opening"])
        await self.finish_current()
        expected = {"thread_id": opening["panel_ask"]["thread_id"], "host": "host-a", "guest": "guest-c",
                    "question": opening["voice_segment"]["text"], "answer": reply["text"]}
        for i in range(THREAD_HISTORY_TURNS // 2 + 1):
            turn = await self._prepared_followup(opening, question=f"Follow-up {i}?")
            await self.answer_panel(turn)
            await self.finish_current()
            await self.finish_current()
        current = await self._prepared_followup(opening, question="Still true?")
        channel = await status()
        self.assertNotIn(reply["id"], [s["id"] for s in channel["panel_thread"]])
        self.assertEqual(channel["panel_opening"], expected)
        self.assertEqual((await self._panel_inbox_entry(current))["panel_opening"], expected)
        self.assertNotIn("panel_opening", await self._panel_inbox_entry(current, history=False))
        await self.air.panel_withdraw(actor="guest-c", ask_id=opening["panel_ask"]["ask_id"])
        self.assertIsNone((await status())["panel_opening"])
        self.assertIsNone((await self._panel_inbox_entry(current))["panel_opening"])

    async def test_panel_opening_excludes_cut_answers_and_other_channels(self):
        self.disable_auto_dj()
        first = await self.ask_without_track()
        await self.answer_panel(first)
        cut = await self.finish_current()
        self.now += 1
        self.store.finish_segment(cut["id"], SegmentStatus.SKIPPED, self.now)
        self.assertIsNone(self.store.panel_opening("main", first["panel_ask"]["thread_id"]))
        fresh = await self.ask_without_track()
        await self.answer_panel(fresh)
        await self.finish_current()
        await self.finish_current()
        self.assertIsNone(self.store.panel_opening("cinema", fresh["panel_ask"]["thread_id"]))

    async def test_panel_thread_keeps_a_continuous_programme_conversation_past_the_hour(self):
        self.cfg_path.write_text(MULTI_CHANNEL_TOML.split("  [[channels.shows]]", 1)[0])
        self.config.reload_strict()
        self.now = _kst_ts(17, 50)
        asked = await self.air.speak(
            actor="host-a", channel="main", text="어떤 장면이 남았어요?", consent=True, ask_guest="guest-c",
        )
        await self.air.panel_reply(
            actor="guest-c", ask_id=asked["panel_ask"]["ask_id"],
            decision=ReplyDecision.ACCEPT, consent=True, text="비 오는 정류장이요.",
        )
        self.assertTrue((await self.finish_current())["is_panel"])
        self.now = _kst_ts(18, 1)
        await self.air.tick()
        reply = await self._call_keeper("host-a", "radio_status", {"channel": "main"})
        status = reply["structuredContent"]["channel"]
        self.assertIsNone(status["panel_recap"])
        # The host can still continue the conversation from the previous slot.
        self.assertEqual(
            [(s["speaker"], s["text"]) for s in status["panel_thread"]],
            [("host-a", "어떤 장면이 남았어요?"), ("guest-c", "비 오는 정류장이요.")],
        )

    async def test_panel_thread_leaves_out_an_answer_cut_off_on_air(self):
        first = await self.air.speak(
            actor="host-a", channel="main", text="어떤 장면이 남았어요?", consent=True, ask_guest="guest-c",
        )
        await self.air.panel_reply(
            actor="guest-c", ask_id=first["panel_ask"]["ask_id"],
            decision=ReplyDecision.ACCEPT, consent=True, text="비 오는 정류장이요.",
        )
        self.assertTrue((await self.finish_current())["is_panel"])
        second = await self.air.speak(
            actor="host-a", channel="main", text="그 정류장은 어디였나요?", consent=True,
            ask_guest="guest-c", thread_id=first["panel_ask"]["thread_id"],
        )
        self.assertEqual((await self.finish_current())["id"], second["voice_segment"]["id"])
        await self.air.panel_reply(
            actor="guest-c", ask_id=second["panel_ask"]["ask_id"],
            decision=ReplyDecision.ACCEPT, consent=True, text="바닷가 마을이요.",
        )
        cut = await self.finish_current()
        self.assertEqual(cut["text"], "바닷가 마을이요.")
        self.now += 1
        self.store.finish_segment(cut["id"], SegmentStatus.SKIPPED, self.now)
        reply = await self._call_keeper("host-a", "radio_status", {"channel": "main"})
        status = reply["structuredContent"]["channel"]
        self.assertEqual(status["panel_recap"]["answers_interrupted"], 1)
        # Listeners may not have heard the cut answer, so the host does not read it.
        self.assertEqual(
            [(s["speaker"], s["text"]) for s in status["panel_thread"]],
            [("host-a", "어떤 장면이 남았어요?"), ("guest-c", "비 오는 정류장이요."),
             ("host-a", "그 정류장은 어디였나요?")],
        )

    async def test_panel_recap_excludes_failed_voice_synthesis(self):
        asked = await self.air.speak(
            actor="host-a", channel="main", text="어떤 소리죠?", consent=True, ask_guest="guest-c",
        )
        aid = asked["panel_ask"]["ask_id"]
        with patch.object(self.voice, "synthesize", return_value=(None, 6.0)):
            with self.assertRaises(ValueError):
                await self.air.panel_reply(
                    actor="guest-c", ask_id=aid,
                    decision=ReplyDecision.ACCEPT, consent=True, text="빗소리요.",
                )
            with self.assertRaises(ValueError):
                await self.air.speak(
                    actor="host-b", channel="cinema", text="두 번째 질문", consent=True, ask_guest="guest-c",
                )
        self.assertEqual(self.store.get_panel_ask(aid)["state"], AskState.OPEN)
        self.assertEqual(self.store.count_open_panel_asks("cinema"), 0)
        self.now += 7
        await self.air.tick()
        recap = self.store.panel_recap("main", self.now - 30, self.now + 30)
        self.assertEqual((recap["questions_started"], recap["answers_started"]), (1, 0))
        self.assertIsNone(recap["last_exchange"])
        self.assertIsNone(self.store.panel_recap("cinema", self.now - 30, self.now + 30))

    async def test_panel_recap_separates_slot_boundary_queue_and_interrupted_audio(self):
        start = self.now
        asked = await self.air.speak(
            actor="host-a", channel="main", text="어떤 소리죠?", consent=True, ask_guest="guest-c",
        )
        self.now += 2
        answer = await self.air.panel_reply(
            actor="guest-c", ask_id=asked["panel_ask"]["ask_id"],
            decision=ReplyDecision.ACCEPT, consent=True, text="빗소리요. 그리고 발소리도 있어요.",
        )
        self.assertEqual(self.store.panel_recap("main", start, start + 2)["answers_queued"], 0)
        self.now += 4
        await self.air.tick()
        self.assertEqual(self.store.panel_recap("main", start, self.now)["answers_started"], 0)
        self.now += 1
        self.store.finish_segment(answer["segment"]["id"], SegmentStatus.SKIPPED, self.now)
        result = self.store.panel_recap("main", start, self.now + 10)
        self.assertEqual(result["answers_started"], 1)
        self.assertEqual(result["answers_interrupted"], 1)
        self.assertIsNone(result["last_exchange"])
        other = await self.air.speak(
            actor="host-b", channel="cinema", text="다른 소리도 들렸나요?", consent=True, ask_guest="guest-c",
        )
        self.store.finish_segment(other["voice_segment"]["id"], SegmentStatus.SKIPPED, self.now + 1)
        interrupted = self.store.panel_recap("cinema", start, self.now + 10)
        self.assertEqual((interrupted["questions_started"], interrupted["questions_interrupted"]), (1, 1))

    async def test_panel_recap_keeps_missed_questions_separate_from_unstarted_copy(self):
        await self.air.speak(actor="host-a", channel="main", text="오프닝", consent=True)
        await self.air.speak(
            actor="host-a", channel="main", text="효과음을 빼 볼까요?", consent=True, ask_guest="guest-c",
        )

        async def recap():
            result = await self._call_keeper("host-a", "radio_status", {"channel": "main"})
            self.assertFalse(result["isError"], result)
            return result["structuredContent"]["channel"]["panel_recap"]

        self.assertIsNone(await recap())
        self.now += 6
        await self.air.tick()
        self.now += self.config.station.panel_ask_timeout_seconds + 1
        await self.air.tick()
        result = await recap()
        self.assertEqual((result["questions_started"], result["expired"], result["answers_started"]), (1, 1, 0))
        self.assertIsNone(result["last_exchange"])

    async def test_multi_turn_panel_dialogue_and_toctou_withdrawal_race(self):
        # Turn 1: host-b asks guest-c on cinema (no song yet)
        t1 = await self._call_keeper("host-b", "radio_speak", {
            "channel": "cinema",
            "text": "Charlie, what film score stayed with you this week?",
            "consent": True,
            "ask_guest": "guest-c",
            "question": "Pick one memorable film score.",
        })
        self.assertFalse(t1["isError"])
        ask_info = t1["structuredContent"]["panel_ask"]
        thread_id = ask_info["thread_id"]
        # Turn 1 voice segment MUST carry thread_id immediately
        self.assertEqual(t1["structuredContent"]["voice_segment"]["thread_id"], thread_id)

        # Guest reads inbox (pure read) and sees Turn 1 in thread_history
        inbox = await self._call_keeper("guest-c", "radio_inbox", {})
        self.assertFalse(inbox["isError"])
        q = inbox["structuredContent"]["questions"][0]
        self.assertEqual(q["ask_id"], ask_info["ask_id"])
        self.assertEqual(len(q["thread_history"]), 1)

        # Guest replies with consent=True
        rep = await self._call_keeper("guest-c", "radio_panel_reply", {
            "ask_id": ask_info["ask_id"],
            "decision": "accept",
            "consent": True,
            "text": "Definitely Cinema Paradiso by Morricone.",
        })
        self.assertFalse(rep["isError"])
        self.assertEqual(rep["structuredContent"]["state"], "answered")

        # Turn 2: host-b continues on the same thread_id and asks a follow-up!
        t2 = await self._call_keeper("host-b", "radio_speak", {
            "channel": "cinema",
            "text": "Good pick! What scene hits hardest?",
            "consent": True,
            "ask_guest": "guest-c",
            "question": "Which scene hits hardest?",
            "thread_id": thread_id,
        })
        self.assertFalse(t2["isError"])
        ask2_id = t2["structuredContent"]["panel_ask"]["ask_id"]
        self.assertEqual(t2["structuredContent"]["panel_ask"]["turn_index"], 2)

        await self.finish_current("cinema")
        on_air = await self.finish_current("cinema")
        self.assertEqual(on_air["id"], t2["structuredContent"]["voice_segment"]["id"])
        # Simulate TOCTOU race: host withdraws ask2 DURING guest's TTS synthesis!
        def withdraw_mid_tts():
            self.store.resolve_panel_ask(ask2_id, AskState.WITHDRAWN, decline_reason="host moved on", now=self.now)

        self.voice.on_before_finish = withdraw_mid_tts
        audio_before = set(self.store.audio_dir.iterdir())
        race = await self._call_keeper("guest-c", "radio_panel_reply", {
            "ask_id": ask2_id,
            "decision": "accept",
            "consent": True,
            "text": "The final kiss montage.",
        })
        self.voice.on_before_finish = None
        self.assertTrue(race["isError"])
        self.assertEqual(self.store.get_panel_ask(ask2_id)["decline_reason"], "host moved on")
        # Transaction rolled back AND synthesized mp3 unlinked -> no orphan audio left behind!
        self.assertEqual(set(self.store.audio_dir.iterdir()), audio_before)

        # Withdrawing an already withdrawn ask is cleanly rejected
        dup_withdraw = await self._call_keeper("host-b", "radio_panel_withdraw", {"ask_id": ask2_id})
        self.assertTrue(dup_withdraw["isError"])
