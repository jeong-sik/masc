"""A discussion waits for its guests: buffered pairs, songs between them, the idle clock."""

from __future__ import annotations

from datetime import datetime
import json

from radio_fixture import MULTI_CHANNEL_TOML, _kst_ts
from radio_broadcast_case import BroadcastCase
from air import HANDOVER_SECONDS
from models import (
    ControlCommand,
    PlaybackMode,
    SignalKind,
)
from station_breaks import Rotation, StationBreaks, StationClip


class PanelDiscussion(BroadcastCase):
    def _buffer_followups(self, seconds=48):
        self.air.prepare_panel = True
        self.cfg_path.write_text(MULTI_CHANNEL_TOML.replace(
            "[station]", f"[station]\npanel_followup_seconds = {seconds}", 1,
        ))
        self.config.reload_strict()
        self._add_breaks()

    async def _live_followup(self, seconds=48, guest="guest-c"):
        self._buffer_followups(seconds)
        turn = await self.ask_without_track()
        self.assertEqual(self.store.current_segment()["id"], turn["voice_segment"]["id"])
        reply = await self.answer_panel(turn)
        self.assertEqual((await self.finish_current())["id"], reply["id"])
        await self.finish_current()
        return await self._prepared_followup(turn, guest=guest)

    async def test_buffered_discussion_does_not_wait_for_a_retry_after_handover_protection(self):
        self._buffer_discussion()
        self.now = _kst_ts(18, 0) - HANDOVER_SECONDS - 24
        turn = await self.air.speak(actor="host-b", channel="cinema", text="무슨 소리였죠?",
                                    ask_guest="guest-c", consent=True)
        cue, = [s for s in self.store.due_signals(self.now, prepare_panel=True)
                if s["kind"] == SignalKind.PANEL_ASK]
        # At the next boundary the notice could fit, but the retry cannot
        # reach the panel before the question and handover need the floor.
        self.store.db.execute("UPDATE signals SET next_attempt_at=? WHERE id=?", (self.now + 22, cue["id"]))
        self.store.db.commit()
        self.assertEqual((await self.finish_current("cinema"))["id"], turn["voice_segment"]["id"])

    async def test_panel_answer_needs_time_before_the_guest_takes_another_channel(self):
        self._buffer_followups()
        self.now = _kst_ts(16, 0) - 10
        turn = await self.air.speak(actor="host-a", text="어느 대목이었죠?", consent=True, ask_guest="host-b")
        answer = await self._call_keeper("host-b", "radio_panel_reply", {
            "ask_id": turn["panel_ask"]["ask_id"], "decision": "accept",
            "consent": True, "text": "맨 마지막 발소리요."})
        self.assertTrue(answer["isError"])
        self.assertEqual(self.store.get_panel_ask(turn["panel_ask"]["ask_id"])["state"], "open")
        self.assertFalse(self.store.queued_segments())

    async def test_panel_answer_ignores_a_retired_guest_booking_before_the_next_tick(self):
        self._add_substitute()
        self.cfg_path.write_text(self.cfg_path.read_text().replace(
            "[station]", "[station]\npanel_followup_seconds = 48", 1,
        ))
        self.config.reload_strict()
        self.now = _kst_ts(16, 0) - 10
        booked = await self._call_op("radio_shifts", {
            "action": "book", "channel": "cinema", "host": "guest-c", "slot_index": 0,
        })
        self.assertEqual(booked["structuredContent"]["status"], "confirmed")
        question = await self.ask_without_track()
        args = {"ask_id": question["panel_ask"]["ask_id"], "decision": "accept",
                "consent": True, "text": "I hear the bass."}
        self.assertTrue((await self._call_keeper("guest-c", "radio_panel_reply", args))["isError"])

        self.cfg_path.write_text(self.cfg_path.read_text().replace(
            'id = "cinema"', 'id = "cinema"\nenabled = false',
        ))
        self.config.reload_strict()
        answer = await self.answer_panel(question)
        self.assertEqual((await self.finish_current())["id"], answer["id"])
        await self.finish_current()
        self.assertEqual(self.store.get_segment(answer["id"])["status"], "finished")

    async def test_a_late_tick_cannot_start_half_a_reply_before_another_channel(self):
        shift = _kst_ts(16, 0)
        self.now = shift - 18
        turn = await self.air.speak(actor="host-a", text="어느 대목이었죠?", consent=True, ask_guest="host-b")
        result = await self._call_keeper("host-b", "radio_panel_reply", {
            "ask_id": turn["panel_ask"]["ask_id"], "decision": "accept",
            "consent": True, "text": "맨 마지막 발소리요."})
        self.assertFalse(result["isError"], result)
        self.now = shift - 3
        await self.air.tick()
        reply = self.store.get_segment(result["structuredContent"]["segment"]["id"])
        self.assertIsNone(reply["started_at"])
        self.assertEqual(reply["status"], "cancelled")

    async def test_buffered_followup_leaves_room_for_an_answer_before_the_guest_changes_channel(self):
        shift = _kst_ts(16, 0)
        self.now = shift - 36
        turn = await self._live_followup(16, guest="host-b")
        self.assertEqual(self.store.current_segment()["audio_file"], "station-notice.mp3")
        next_line = await self.finish_current()
        self.now += 1
        answer = await self._call_keeper("host-b", "radio_panel_reply", {
            "ask_id": turn["panel_ask"]["ask_id"], "decision": "accept",
            "consent": True, "text": "I heard the same thing."})
        self.assertFalse(answer["isError"], answer)
        self.assertEqual(next_line["id"], turn["voice_segment"]["id"])
        reply = await self.finish_current()
        self.assertEqual(reply["id"], answer["structuredContent"]["segment"]["id"])
        self.assertLess(reply["ends_at"], shift)
        await self.finish_current()
        self.assertEqual(self.store.get_segment(reply["id"])["status"], "finished")

    async def test_buffered_followup_puts_the_notice_before_the_question_and_releases_the_pair(self):
        turn = await self._live_followup()
        self.assertEqual((await self._panel_inbox_entry(turn))["phase"], "preparing")
        self.assertEqual(self.store.current_segment()["audio_file"], "station-notice.mp3")
        self.assertEqual((await self.finish_current())["audio_file"], "station-notice.mp3")
        answer = await self.answer_panel(turn)
        self.assertEqual((await self.finish_current())["id"], turn["voice_segment"]["id"])
        self.assertEqual((await self.finish_current())["id"], answer["id"])

    async def test_buffered_followup_does_not_reset_after_a_restart(self):
        turn = await self._live_followup(seconds=16)
        created = self.store.get_segment(turn["voice_segment"]["id"])["created_at"]
        await self.finish_current()
        self.now += 2
        await self._restart_for_panel(connected=True)
        self._add_breaks()
        self.assertEqual(self.store.current_segment()["audio_file"], "station-notice.mp3")
        live = await self.finish_current()
        self.assertEqual(live["id"], turn["voice_segment"]["id"])
        self.assertLessEqual(live["started_at"], created + 16)
        self.assertEqual((await self._panel_inbox_entry(turn))["phase"], "live")

    async def test_buffered_followup_releases_if_the_private_wire_disappears(self):
        turn = await self._live_followup()
        self.air.wired_outputs.remove("panel-guest-c")
        self.assertEqual((await self.finish_current())["id"], turn["voice_segment"]["id"])

    async def test_buffered_followup_does_not_renew_the_opening_queue(self):
        self._buffer_discussion(16)
        self.cfg_path.write_text(self.cfg_path.read_text().replace(
            "[station]", "[station]\npanel_followup_seconds = 80", 1,
        ))
        self.config.reload_strict()
        turn = await self.ask_without_track()
        answer = await self.answer_panel(turn)
        second = await self._prepared_followup(turn)
        await self.finish_current()
        self.assertEqual((await self.finish_current())["id"], turn["voice_segment"]["id"])
        self.assertEqual((await self.finish_current())["id"], answer["id"])
        self.assertEqual((await self.finish_current())["id"], second["voice_segment"]["id"])

    async def _return_during_song(self, *, enabled=True, seconds_left=14, idle=32, while_intro=False,
                                  before_tick=None):
        self._buffer_discussion(80, idle=idle)
        settings = "panel_followup_seconds = 16"
        if enabled:
            settings += "\nbuffer_panel_after_song = true"
        self.cfg_path.write_text(self.cfg_path.read_text().replace("[station]", "[station]\n" + settings, 1))
        self.config.reload_strict()
        first = await self.ask_without_track()
        answer = await self.answer_panel(first)
        track = await self.air.speak(
            actor="host-a", thread_id=first["panel_ask"]["thread_id"], consent=True,
            text="저는 목소리에 끌렸어요. {song} 듣겠습니다.", track_id=self.track["id"],
        )
        for item in (first["voice_segment"], answer, track["voice_segment"]):
            self.assertEqual((await self.finish_current())["id"], item["id"])
        if while_intro:
            return await self._prepared_followup(first)
        if before_tick is not None:
            self.now = self.store.current_segment()["ends_at"] + before_tick
            return await self._prepared_followup(first)
        playing = await self.finish_current()
        self.assertEqual(playing["id"], track["track_segment"]["id"])
        self.now = playing["ends_at"] - seconds_left
        await self.air.tick()
        return await self._prepared_followup(first)

    async def test_panel_return_allows_a_rebuttal_and_close_after_a_real_song(self):
        again = await self._return_during_song()
        thread = again["panel_ask"]["thread_id"]
        self.assertEqual(again["panel_ask"]["turn_index"], 2)
        reply = await self.answer_panel(again)
        self.assertEqual((await self.finish_current())["audio_file"], "station-notice.mp3")
        self.assertEqual((await self._discussion_wait())["thread_id"], thread)
        challenge = await self._prepared_followup(again, question="저는 반대로 들었는데요. 왜 그럴까요?")
        self.now += 1
        answer = await self.answer_panel(challenge)
        self.assertEqual((await self.finish_current())["audio_file"], "station-notice.mp3")
        close = await self.air.speak(actor="host-a", text="그 부분은 다시 들어 봐야겠네요.",
                                     thread_id=thread, consent=True, no_reply=True)
        self.assertIsNone(await self._discussion_wait())
        for item in (again["voice_segment"], reply, challenge["voice_segment"], answer, close["voice_segment"]):
            self.assertEqual((await self.finish_current())["id"], item["id"])

    async def test_panel_start_can_release_a_complete_return_after_the_song(self):
        again = await self._return_during_song()
        self.cfg_path.write_text(self.cfg_path.read_text().replace("[station]", "[station]\npanel_start_seconds = 12"))
        self.config.reload_strict()
        self.assertIsNotNone(await self._discussion_wait())
        reply = await self.answer_panel(again)
        self.assertIsNone(await self._discussion_wait())
        self.assertEqual((await self.finish_current())["id"], again["voice_segment"]["id"])
        self.assertEqual((await self.finish_current())["id"], reply["id"])

    async def test_panel_return_defaults_to_the_ready_followup_pair(self):
        again = await self._return_during_song(enabled=False)
        reply = await self.answer_panel(again)
        self.assertIsNone(await self._discussion_wait())
        self.assertEqual((await self.finish_current())["id"], again["voice_segment"]["id"])
        self.assertEqual((await self.finish_current())["id"], reply["id"])

    async def test_panel_return_never_uses_a_song_queued_but_not_yet_started(self):
        again = await self._return_during_song(while_intro=True)
        reply = await self.answer_panel(again)
        self.assertEqual((await self.finish_current())["kind"], "track")
        self.assertIsNone(await self._discussion_wait())
        self.assertEqual((await self.finish_current())["id"], again["voice_segment"]["id"])
        self.assertEqual((await self.finish_current())["id"], reply["id"])

    async def test_panel_return_spends_time_under_the_song_and_keeps_the_deadline_after_restart(self):
        again = await self._return_during_song(seconds_left=10, idle=20)
        self.now += 1
        reply = await self.answer_panel(again)
        due = self.now + 20
        self.assertEqual((await self._discussion_wait())["hold_limit_at"], due)
        await self._restart_for_panel(connected=True)
        self._add_breaks()
        self.assertEqual((await self._discussion_wait())["hold_limit_at"], due)
        self.assertEqual((await self.finish_current())["audio_file"], "station-notice.mp3")
        self.assertEqual((await self.finish_current())["id"], again["voice_segment"]["id"])
        self.assertEqual((await self.finish_current())["id"], reply["id"])

    async def test_panel_return_cannot_borrow_the_same_song_for_the_next_live_question(self):
        again = await self._return_during_song(idle=10)
        reply = await self.answer_panel(again)
        self.assertEqual((await self.finish_current())["id"], again["voice_segment"]["id"])
        self.assertEqual((await self.finish_current())["id"], reply["id"])
        await self.finish_current()
        live = await self._prepared_followup(again, question="베이스 말고 또 있나요?")
        answer = await self.answer_panel(live)
        self.assertIsNone(await self._discussion_wait())
        self.assertEqual((await self.finish_current())["id"], live["voice_segment"]["id"])
        self.assertEqual((await self.finish_current())["id"], answer["id"])

    async def test_panel_return_does_not_hold_a_pair_after_the_host_skips_the_song(self):
        again = await self._return_during_song()
        reply = await self.answer_panel(again)
        self.assertIsNotNone(await self._discussion_wait())
        await self.air.control(actor="host-a", command=ControlCommand.SKIP, channel="main")
        await self.air.tick()
        self.assertEqual(self.store.current_segment()["id"], again["voice_segment"]["id"])
        self.assertEqual((await self.finish_current())["id"], reply["id"])

    async def test_panel_return_keeps_an_expired_wait_after_clock_rollback(self):
        again = await self._return_during_song(seconds_left=45, idle=20)
        reply = await self.answer_panel(again)
        self.now += 21
        await self.air.tick()
        self.now -= 10
        await self._restart_for_panel(connected=True)
        self._add_breaks()
        self.assertIsNone(await self._discussion_wait())
        self.assertEqual((await self.finish_current())["id"], again["voice_segment"]["id"])
        self.assertEqual((await self.finish_current())["id"], reply["id"])

    async def test_panel_return_preserves_a_campaign_but_cannot_book_a_second_song(self):
        again = await self._return_during_song(idle=60)
        reply = await self.answer_panel(again)
        plan = self.data_dir / "music-reserve.json"
        plan.write_text(json.dumps({"version": 1, "channels": ["main"], "before_panel": True,
                                    "after_seconds": 1, "min_seconds": 120,
                                    "introductions": ["지난 {month}월 {day}일의 선곡입니다. {artist}, {title}."]}))
        plan.chmod(0o600)
        reserve = self.air.reserve
        reserve.home = self.data_dir
        reserve._configure()
        self.assertEqual((await self.finish_current())["audio_file"], "station-notice.mp3")
        self.now += 2
        channel = self.config.station.channel("main")
        self.assertIsNotNone(reserve._opening(self.air, channel, self.now, booking=True))
        self.assertGreater(self.store.announcement_seconds("main", self.air._programme_key(channel, self.now),
                                                          self.now), 1)
        self.assertIsNone(reserve._opening(self.air, channel, self.now))
        self._book_return_campaign()
        self.assertEqual((await self.finish_current())["title"], "Campaign")
        self.assertEqual(self.store.next_queued()["id"], again["voice_segment"]["id"])
        self.assertIsNone(self.store.get_segment(reply["id"])["started_at"])

    def _book_return_campaign(self):
        start = self.store.current_segment()["ends_at"]
        minute = datetime.fromtimestamp(start, self.config.station.tz()).minute
        spot = StationClip("Campaign", "Our campaign", "campaign.mp3", 9, None,
                           Rotation("campaign", minute=minute))
        (self.store.audio_dir / spot.filename).write_bytes(b"ID3EXAMPLE")
        reel = self.air.breaks
        self.air.breaks = StationBreaks(self.store.audio_dir, [*reel.short, *reel.music, spot])

    async def test_panel_return_queued_before_the_tick_cannot_borrow_an_equal_song_start(self):
        again = await self._return_during_song(before_tick=0.25)
        track = self.store.current_segment()
        self.assertEqual(track["kind"], "track")
        self.assertEqual(track["started_at"], self.store.get_segment(again["voice_segment"]["id"])["created_at"])
        await self.answer_panel(again)
        self.assertIsNone(await self._discussion_wait())

    async def test_panel_return_already_playing_at_the_same_time_as_admission_qualifies(self):
        again = await self._return_during_song(seconds_left=self.track["seconds"])
        question = self.store.get_segment(again["voice_segment"]["id"])
        self.assertEqual(self.store.current_segment()["started_at"], question["created_at"])
        await self.answer_panel(again)
        self.assertIsNotNone(await self._discussion_wait())

    async def test_panel_start_respects_a_booking_due_when_the_answer_arrives_during_a_notice(self):
        again = await self._return_during_song(seconds_left=10, idle=60)
        self.cfg_path.write_text(self.cfg_path.read_text().replace("[station]", "[station]\npanel_start_seconds = 12"))
        self.config.reload_strict()
        self.assertEqual((await self.finish_current())["audio_file"], "station-notice.mp3")
        self._book_return_campaign()
        reply = await self.answer_panel(again)
        self.assertIsNone(await self._discussion_wait())
        self.assertEqual((await self.finish_current())["title"], "Campaign")
        self.assertEqual((await self.finish_current())["id"], again["voice_segment"]["id"])
        self.assertEqual((await self.finish_current())["id"], reply["id"])

    async def test_panel_return_can_air_a_booking_with_no_reserve_plan(self):
        again = await self._return_during_song(idle=60)
        await self.answer_panel(again)
        self.assertEqual((await self.finish_current())["audio_file"], "station-notice.mp3")
        self._book_return_campaign()
        self.assertEqual((await self.finish_current())["title"], "Campaign")
        self.assertEqual(self.store.next_queued()["id"], again["voice_segment"]["id"])

    async def test_panel_return_keeps_a_due_campaign_with_auto_dj_off(self):
        again = await self._return_during_song(idle=60)
        await self.answer_panel(again)
        self.disable_auto_dj()
        self.config.reload_strict()
        self.assertEqual((await self.finish_current())["audio_file"], "station-notice.mp3")
        self._book_return_campaign()
        self.assertEqual((await self.finish_current())["title"], "Campaign")
        self.assertEqual(self.store.next_queued()["id"], again["voice_segment"]["id"])

    async def _song_between_discussions(self, *, threaded):
        self._buffer_discussion(80, idle=32)
        self.cfg_path.write_text(self.cfg_path.read_text().replace(
            "[station]", "[station]\nbuffer_panel_after_song = true", 1))
        self.config.reload_strict()
        older = await self.ask_without_track()
        await self.answer_panel(older)
        await self.air.speak(actor="host-a", thread_id=older["panel_ask"]["thread_id"],
                             text="그 얘기는 다시 하죠.", consent=True, no_reply=True)
        for _ in range(3):
            await self.finish_current()
        recent = await self.ask_without_track()
        await self.answer_panel(recent)
        thread = recent["panel_ask"]["thread_id"]
        if not threaded:
            await self.air.speak(actor="host-a", text="잠깐 쉬어갈게요.", thread_id=thread,
                                 consent=True, no_reply=True)
        await self.air.speak(actor="host-a", thread_id=thread if threaded else None, consent=True,
                             text="다음은 {song}입니다.", track_id=self.track["id"])
        for _ in range(4 if threaded else 5):
            await self.finish_current()
        playing = self.store.current_segment()
        self.assertEqual(playing["kind"], "track")
        self.now = playing["ends_at"] - 10
        return older, recent

    async def test_panel_return_cannot_take_music_introduced_in_another_discussion(self):
        older, _ = await self._song_between_discussions(threaded=True)
        turn = await self._prepared_followup(older)
        await self.answer_panel(turn)
        self.assertIsNone(await self._discussion_wait())
        self.assertEqual((await self.finish_current())["id"], turn["voice_segment"]["id"])

    async def test_panel_return_one_unthreaded_song_cannot_hold_two_discussions(self):
        older, recent = await self._song_between_discussions(threaded=False)
        turn = await self._prepared_followup(recent)
        await self.answer_panel(turn)
        self.assertEqual((await self.finish_current())["audio_file"], "station-notice.mp3")
        end = await self.air.speak(actor="host-a", consent=True, text="그런 뜻이군요.", no_reply=True,
                                   thread_id=recent["panel_ask"]["thread_id"])
        for _ in range(3):
            await self.finish_current()
        self.assertEqual(self.store.current_segment()["id"], end["voice_segment"]["id"])
        await self._restart_for_panel(connected=True)
        self._add_breaks()
        other = await self._prepared_followup(older)
        await self.answer_panel(other)
        self.assertIsNone(await self._discussion_wait())
        self.assertEqual((await self.finish_current())["id"], other["voice_segment"]["id"])

    async def test_panel_return_unthreaded_song_belongs_to_the_latest_conversation(self):
        older, _ = await self._song_between_discussions(threaded=False)
        turn = await self._prepared_followup(older)
        await self.answer_panel(turn)
        self.assertIsNone(await self._discussion_wait())
        self.assertEqual((await self.finish_current())["id"], turn["voice_segment"]["id"])

    async def test_panel_return_clock_rollback_cannot_revive_the_older_song(self):
        _, recent = await self._song_between_discussions(threaded=False)
        await self.air.speak(actor="host-a", text="다음 곡은 {song}입니다.", track_id=self.track["id"],
                             consent=True, thread_id=recent["panel_ask"]["thread_id"])
        await self.finish_current()
        song = await self.finish_current()
        self.assertEqual(song["kind"], "track")
        self.now += 1
        await self.air.tick()
        self.now -= 1.5
        again = await self._prepared_followup(recent)
        self.now += 2.5
        await self.answer_panel(again)
        await self.air.control(actor="host-a", command=ControlCommand.SKIP, channel="main")
        await self.air.tick()
        self.assertIsNone(await self._discussion_wait())
        self.assertEqual(self.store.current_segment()["id"], again["voice_segment"]["id"])

    async def test_panel_return_rejects_non_boolean_policy(self):
        revision = self.config.station.revision
        for enabled in (False, True):
            self.cfg_path.write_text(MULTI_CHANNEL_TOML.replace(
                "[station]", f"[station]\nbuffer_panel_after_song = {str(enabled).lower()}", 1))
            self.config.reload_strict()
            self.assertEqual(self.config.station.revision != revision, enabled)
        self.cfg_path.write_text(MULTI_CHANNEL_TOML.replace(
            "[station]", '[station]\nbuffer_panel_after_song = "true"', 1))
        with self.assertRaisesRegex(ValueError, "buffer_panel_after_song"):
            self.config.reload_strict()

    async def test_buffered_followup_stays_live_by_default_and_rejects_invalid_waits(self):
        self.assertEqual(self.config.station.panel_followup_seconds, 0)
        for value in ("true", "-1", "901", "5.5"):
            with self.subTest(value=value), self.assertRaisesRegex(ValueError, "panel_followup_seconds"):
                self._buffer_followups(value)
        turn = await self._live_followup(seconds=0)
        self.assertEqual((await self.finish_current())["id"], turn["voice_segment"]["id"])
        self.assertEqual((await self._panel_inbox_entry(turn))["phase"], "live")

    async def test_buffered_discussion_waits_for_real_replies_and_the_presenters_close(self):
        self._buffer_discussion()
        turn = await self.ask_without_track()
        thread = turn["panel_ask"]["thread_id"]
        order = []
        for question in ("Which detail?", "How can you tell?", "Would you still choose it?", None):
            self.assertEqual(self.store.current_segment()["audio_file"], "station-notice.mp3")
            self.assertEqual((await self._panel_inbox_entry(turn))["phase"], "preparing")
            self.assertIsNone(self.store.get_segment(turn["voice_segment"]["id"])["started_at"])
            answer = await self.answer_panel(turn)
            order.extend((turn["voice_segment"]["id"], answer["id"]))
            self.assertEqual((await self.finish_current())["audio_file"], "station-notice.mp3")
            self.assertFalse(self.store.aired_thread_history("main", thread, 20))
            self.assertNotIn(answer["id"], [v["id"] for v in self.air.public_on_air("main")["up_next"]])
            if question:
                turn = await self._prepared_followup(turn, question=question)
        close = await self.air.speak(
            actor="host-a", channel="main", thread_id=thread, text="Now I hear the difference.", consent=True,
        )
        order.append(close["voice_segment"]["id"])
        for expected in order:
            self.assertEqual((await self.finish_current())["id"], expected)
        self.assertEqual(len(set(order)), 9)

    async def _discussion_wait(self, actor="host-a"):
        result = await self._call_keeper(actor, "radio_status", {"channel": "main", "discussion": True})
        self.assertFalse(result["isError"], result)
        return result["structuredContent"]["channel"].get("panel_preparation")

    async def test_panel_start_uses_ready_seconds_at_the_cut_and_keeps_the_thread_open(self):
        self._buffer_discussion(80, idle=40, start=24)
        first = await self.ask_without_track()
        reply = await self.answer_panel(first)
        self.assertIsNotNone(await self._discussion_wait())
        await self.finish_current()
        again = await self._prepared_followup(first)
        answer = await self.answer_panel(again)
        self.assertIsNone(await self._discussion_wait())
        self.assertEqual(self.store.current_segment()["audio_file"], "station-notice.mp3")
        self.assertEqual((await self.finish_current())["id"], first["voice_segment"]["id"])
        challenge = await self._prepared_followup(again, question="그 숫자를 다시 보면 어떨까요?")
        response = await self.answer_panel(challenge)
        for line in (reply, again["voice_segment"], answer, challenge["voice_segment"], response):
            self.assertEqual((await self.finish_current())["id"], line["id"])

    async def test_panel_start_pairs_two_guests_who_answer_in_reverse_order(self):
        self.now = _kst_ts(12)
        self._buffer_discussion(80, idle=40, start=24)
        first = await self.ask_without_track()
        self.now += 1
        second = await self._prepared_followup(first, "host-b", "다른 악기는요?")
        self.now += 1
        reply = await self._call_keeper("host-b", "radio_panel_reply", {
            "ask_id": second["panel_ask"]["ask_id"], "decision": "accept",
            "consent": True, "text": "저는 건반 소리 쪽이에요."})
        self.assertFalse(reply["isError"], reply)
        self.assertIsNotNone(await self._discussion_wait())
        self.now += 1
        bass = await self.answer_panel(first)
        self.assertIsNone(await self._discussion_wait())
        for line in (first["voice_segment"], bass, second["voice_segment"], reply["structuredContent"]["segment"]):
            self.assertEqual((await self.finish_current())["id"], line["id"])

    async def test_panel_start_waits_for_the_slowest_admission_even_after_restart(self):
        self._buffer_discussion(80, idle=40, start=12)
        first = await self.ask_without_track()
        await self.finish_current()
        await self.finish_current()
        await self.answer_panel(first)
        # Twelve seconds of voice cannot cover a sixteen second gap.
        await self._restart_for_panel(connected=True)
        self._add_breaks()
        self.assertIsNotNone(await self._discussion_wait())
        self.assertEqual((await self.finish_current())["audio_file"], "station-notice.mp3")
        again = await self._prepared_followup(first)
        # The question is queued but the answer is still missing.
        self.assertIsNotNone(await self._discussion_wait())
        await self.answer_panel(again)
        self.assertIsNone(await self._discussion_wait())
        self.assertEqual((await self.finish_current())["id"], first["voice_segment"]["id"])

    async def test_panel_start_excludes_tick_margin_and_rechecks_an_open_invitation(self):
        self._buffer_discussion(80, idle=40, start=13)
        first = await self.ask_without_track()
        await self.answer_panel(first)
        self.assertIsNotNone(await self._discussion_wait())
        self._buffer_discussion(80, idle=40, start=12)
        self.assertIsNone(await self._discussion_wait())
        again = await self._prepared_followup(first)
        self.assertIsNotNone(await self._discussion_wait())
        self.assertEqual((await self.finish_current())["audio_file"], "station-notice.mp3")
        await self.answer_panel(again)
        self.assertEqual((await self.finish_current())["id"], first["voice_segment"]["id"])

    async def test_discussion_idle_clock_tracks_actual_voices_then_releases_the_whole_exchange(self):
        self._buffer_discussion(80, idle=16)
        first = await self.ask_without_track()
        opening = first["voice_segment"]["id"]
        thread = first["panel_ask"]["thread_id"]
        start = self.now
        self.assertEqual(await self._discussion_wait(), {"thread_id": thread, "hold_limit_at": start + 16})
        self.assertIsNone(await self._discussion_wait("host-b"))
        self.assertIsNone(await self._discussion_wait("guest-c"))
        self.assertNotIn("panel_preparation", self.air.public_on_air("main"))
        await self.finish_current()
        reply = await self.answer_panel(first)
        self.assertEqual((await self._discussion_wait())["hold_limit_at"], start + 24)
        await self.finish_current()
        question = await self._prepared_followup(first, question="I disagree. What would you try instead?")
        self.assertEqual((await self._discussion_wait())["hold_limit_at"], start + 32)
        await self.finish_current()
        answer = await self.answer_panel(question)
        self.assertEqual((await self._discussion_wait())["hold_limit_at"], start + 40)
        close = await self.air.speak(actor="host-a", channel="main", thread_id=thread,
                                     text="That does change my mind.", consent=True)
        self.assertIsNone(await self._discussion_wait())
        for expected in [opening, reply["id"], question["voice_segment"]["id"],
                         answer["id"], close["voice_segment"]["id"]]:
            self.assertEqual((await self.finish_current())["id"], expected)

    async def test_discussion_idle_clock_survives_restart_without_a_presenter_close(self):
        self._buffer_discussion(80, idle=16)
        first = await self.ask_without_track()
        await self.finish_current()
        answer = await self.answer_panel(first)
        release = self.now + 16
        self.now += 3
        await self._restart_for_panel(connected=True)
        self._add_breaks()
        self.assertEqual((await self._discussion_wait())["hold_limit_at"], release)
        await self.finish_current()
        self.assertEqual((await self._discussion_wait())["hold_limit_at"], release)
        started = await self.finish_current()
        self.assertEqual((started["id"], started["started_at"]), (first["voice_segment"]["id"], release))
        self.assertEqual((await self.finish_current())["id"], answer["id"])

    async def test_discussion_idle_clock_never_extends_the_opening_budget(self):
        self._buffer_discussion(24, idle=16)
        first = await self.ask_without_track()
        start = self.now
        await self.finish_current()
        reply = await self.answer_panel(first)
        await self.finish_current()
        second = await self._prepared_followup(first)
        answer = await self.answer_panel(second)
        self.assertEqual((await self._discussion_wait())["hold_limit_at"], start + 24)
        for expected in [first["voice_segment"]["id"], reply["id"],
                         second["voice_segment"]["id"], answer["id"]]:
            self.assertEqual((await self.finish_current())["id"], expected)

    async def test_discussion_idle_clock_cannot_reopen_after_a_late_reply_behind_music(self):
        self._buffer_discussion(500, idle=110)
        await self.air.speak(actor="host-a", consent=True, text="Next, {song}.", track_id=self.track["id"])
        self.assertEqual((await self.finish_current())["kind"], "track")
        turn = await self.ask_without_track()
        self.now += 110
        self.assertIsNone(await self._discussion_wait())
        reply = await self.answer_panel(turn)
        self.assertIsNone(await self._discussion_wait())
        await self._restart_for_panel(connected=True)
        self._add_breaks()
        self.assertEqual((await self.finish_current())["id"], turn["voice_segment"]["id"])
        self.assertEqual((await self.finish_current())["id"], reply["id"])

    async def test_discussion_idle_clock_does_not_reuse_an_older_reply_after_clock_correction(self):
        self._buffer_discussion(500, idle=110)
        await self.air.speak(actor="host-a", consent=True, text="Next, {song}.", track_id=self.track["id"])
        self.assertEqual((await self.finish_current())["kind"], "track")
        first = await self.ask_without_track()
        self.now += 100
        await self.answer_panel(first)
        self.now -= 50
        second = await self._prepared_followup(first)
        self.now += 2
        await self.answer_panel(second)
        await self._restart_for_panel(connected=True)
        self._add_breaks()
        self.now += 48
        self.assertIsNone(await self._discussion_wait())
        self.assertEqual((await self.finish_current())["id"], first["voice_segment"]["id"])

    async def test_discussion_idle_clock_tick_keeps_expiry_after_clock_rollback_and_restart(self):
        self._buffer_discussion(500, idle=110)
        await self.air.speak(actor="host-a", consent=True, text="Next, {song}.", track_id=self.track["id"])
        self.assertEqual((await self.finish_current())["kind"], "track")
        first = await self.ask_without_track()
        self.now += 111
        await self.air.tick()
        self.assertIsNone(await self._discussion_wait())
        self.now -= 11
        reply = await self.answer_panel(first)
        await self._restart_for_panel(connected=True)
        self._add_breaks()
        self.assertIsNone(await self._discussion_wait())
        self.assertEqual((await self.finish_current())["id"], first["voice_segment"]["id"])
        self.assertEqual((await self.finish_current())["id"], reply["id"])
        await self.finish_current()
        await self.ask_without_track()
        self.assertIsNotNone(await self._discussion_wait())

    async def _two_openings_with_clock_change(self, *, decline_first):
        self.now = _kst_ts(13, 0)  # both guests are available on this channel
        self._buffer_discussion(500, idle=110)
        await self.air.speak(actor="host-a", consent=True, text="Next, {song}.", track_id=self.track["id"])
        self.assertEqual((await self.finish_current())["kind"], "track")
        start = self.now
        first = await self.ask_without_track()
        self.now += 19
        other = await self.air.speak(actor="host-a", channel="main", consent=True,
                                     text="What about a different subject?", ask_guest="host-b")
        self.assertNotEqual(first["panel_ask"]["thread_id"], other["panel_ask"]["thread_id"])
        if not decline_first:
            self.now = start + 111
            await self.air.tick()
        self.now = start + (109 if decline_first else 100)
        result = await self._call_keeper("host-b", "radio_panel_reply",
                                         {"ask_id": other["panel_ask"]["ask_id"], "decision": "decline"})
        self.assertFalse(result["isError"], result)
        if decline_first:
            self.now = start + 111
        await self.air.tick()
        self.now = start + 100
        await self.answer_panel(first)
        await self._restart_for_panel(connected=True)
        self._add_breaks()
        self.assertIsNone(await self._discussion_wait())
        self.assertEqual((await self.finish_current())["id"], first["voice_segment"]["id"])

    async def test_discussion_idle_clock_other_thread_cannot_renew_a_wait(self):
        await self._two_openings_with_clock_change(decline_first=False)

    async def test_discussion_idle_clock_observes_survivors_of_a_decline_on_the_expiry_tick(self):
        await self._two_openings_with_clock_change(decline_first=True)

    async def _concurrent_openings(self, first_at, second_at):
        self.now = _kst_ts(13, 0)
        self._buffer_discussion(500, idle=110)
        await self.air.speak(actor="host-a", consent=True, text="Next, {song}.", track_id=self.track["id"])
        song = await self.finish_current()
        start = song["started_at"]
        self.now = start + first_at
        first = await self.ask_without_track()
        self.now = start + second_at
        second = await self.air.speak(actor="host-a", channel="main", consent=True,
                                      text="What about a different subject?", ask_guest="host-b")
        return first, second, song

    async def _decline_opening(self, guest, turn):
        declined = await self._call_keeper(guest, "radio_panel_reply",
                                          {"ask_id": turn["panel_ask"]["ask_id"], "decision": "decline"})
        self.assertFalse(declined["isError"], declined)

    async def test_discussion_idle_clock_ignores_another_threads_backward_timestamp(self):
        first, other, song = await self._concurrent_openings(95, 75)
        await self.air.tick()
        self.now = song["started_at"] + 105
        await self._decline_opening("host-b", other)
        await self.air.tick()
        await self._restart_for_panel(connected=True)
        self._add_breaks()
        self.assertEqual(await self._discussion_wait(), {
            "thread_id": first["panel_ask"]["thread_id"], "hold_limit_at": song["started_at"] + 205,
        })
        self.assertEqual((await self.finish_current())["audio_file"], "station-notice.mp3")

    async def test_discussion_idle_clock_keeps_the_survivor_if_a_guest_declines_at_the_cut(self):
        first, other, song = await self._concurrent_openings(145, 155)
        self.now = song["ends_at"] - 0.05
        await self._decline_opening("host-b", other)
        self.assertEqual((await self.finish_current())["audio_file"], "station-notice.mp3")
        self.assertEqual(await self._discussion_wait(), {
            "thread_id": first["panel_ask"]["thread_id"], "hold_limit_at": song["started_at"] + 255,
        })

    async def test_discussion_idle_clock_cannot_enable_an_unbuffered_discussion(self):
        self._buffer_discussion(0, idle=80)
        turn = await self.ask_without_track()
        self.assertIsNone(await self._discussion_wait())
        self.assertEqual(self.store.current_segment()["id"], turn["voice_segment"]["id"])

    async def test_buffered_discussion_releases_after_the_original_deadline(self):
        self._buffer_discussion(16)
        turn = await self.ask_without_track()
        first = self.store.current_segment()
        self.assertEqual(first["audio_file"], "station-notice.mp3")
        await self.answer_panel(turn)
        self.assertEqual((await self.finish_current())["audio_file"], "station-notice.mp3")
        second = await self._prepared_followup(turn)
        original = await self.finish_current()
        self.assertEqual(original["started_at"], first["started_at"] + 16)
        self.assertEqual(original["id"], turn["voice_segment"]["id"])
        self.assertTrue((await self.finish_current())["is_panel"])
        self.assertEqual((await self.finish_current())["id"], second["voice_segment"]["id"])

    async def test_buffered_discussion_releases_on_a_lost_route(self):
        self._buffer_discussion()
        turn = await self.ask_without_track()
        self.air.wired_outputs.remove("panel-guest-c")
        self.assertEqual((await self.finish_current())["id"], turn["voice_segment"]["id"])
        self.assertEqual((await self._panel_inbox_entry(turn))["phase"], "live")

    async def test_buffered_discussion_resumes_without_waiting_for_an_unsent_invitation(self):
        self._buffer_discussion()
        self.store.set_mode(PlaybackMode.OFF)
        turn = await self.ask_without_track()
        self.store.set_mode(PlaybackMode.LIVE)
        await self.air.tick()
        self.assertEqual(self.store.current_segment()["id"], turn["voice_segment"]["id"])
        live, = await self._pump_invitations()
        self.assertEqual(live.args[3], "panel-guest-c")
        self.assertEqual((await self._panel_inbox_entry(turn))["phase"], "live")

    async def test_buffered_discussion_releases_after_a_failed_invitation(self):
        self._buffer_discussion()
        turn = await self.ask_without_track()
        cue, = [s for s in self.store.due_signals(self.now, prepare_panel=True)
                if s["kind"] == SignalKind.PANEL_ASK]
        self.store.fail_signal(cue["id"], self.now, terminal="max_attempts")
        self.assertEqual((await self.finish_current())["id"], turn["voice_segment"]["id"])

    async def test_buffered_discussion_checks_each_open_invitation(self):
        self._buffer_discussion()
        first = await self.ask_without_track()
        cue, = [s for s in self.store.due_signals(self.now, prepare_panel=True)
                if s["kind"] == SignalKind.PANEL_ASK]
        await self._prepared_followup(first)
        self.store.fail_signal(cue["id"], self.now, terminal="max_attempts")
        self.assertEqual((await self.finish_current())["id"], first["voice_segment"]["id"])

    async def test_buffered_discussion_uses_the_last_turn_in_either_storage_order(self):
        self._buffer_discussion()
        first = await self.ask_without_track()
        await self.answer_panel(first)
        second = await self._prepared_followup(first)
        await self.answer_panel(second)
        last = next(s for s in self.store.due_signals(self.now, prepare_panel=True)
                    if s["kind"] == SignalKind.PANEL_REPLY
                    and json.loads(s["payload_json"])["ask_id"] == second["panel_ask"]["ask_id"])
        self.store.fail_signal(last["id"], self.now, terminal="max_attempts")
        # queued_ownership does not promise the order in which those turns were admitted.
        self.store.db.execute("PRAGMA reverse_unordered_selects=ON")
        self.assertEqual((await self.finish_current())["id"], first["voice_segment"]["id"])

    async def test_buffered_discussion_cannot_change_the_pinned_return(self):
        self._buffer_discussion()
        self.air.wired_outputs.add("return-guest-c")
        self.store.configure_returns(self.config.station, self.air.wired_outputs)
        turn = await self.ask_without_track()
        self.air.wired_outputs.remove("return-guest-c")
        self.assertEqual((await self.finish_current())["id"], turn["voice_segment"]["id"])

    async def test_buffered_discussion_keeps_an_already_delivered_invitation(self):
        self._buffer_discussion()
        self.air.wired_outputs.add("return-guest-c")
        self.store.configure_returns(self.config.station, self.air.wired_outputs)
        await self.ask_without_track()
        sent, = await self._pump_invitations()
        self.assertEqual(sent.args[3], "return-guest-c")
        self.air.wired_outputs.remove("return-guest-c")
        self.assertEqual((await self.finish_current())["audio_file"], "station-notice.mp3")
        self.assertEqual(await self._pump_invitations(), [])

    async def test_buffered_discussion_releases_when_the_presenter_cannot_get_the_answer(self):
        self._buffer_discussion()
        self.air.wired_outputs.add("return-host-a")
        self.store.configure_returns(self.config.station, self.air.wired_outputs)
        turn = await self.ask_without_track()
        answer = await self.answer_panel(turn)
        self.air.wired_outputs.remove("return-host-a")
        self.assertEqual((await self.finish_current())["id"], turn["voice_segment"]["id"])
        self.assertEqual((await self.finish_current())["id"], answer["id"])

    async def test_buffered_discussion_airs_before_the_guest_takes_another_channel(self):
        self._buffer_discussion()
        shift = _kst_ts(16, 0)
        self.now = shift - 20 - self.track["seconds"] - 6
        await self.air.speak(actor="host-a", text="Next, {song}.", track_id=self.track["id"], consent=True)
        self.assertEqual((await self.finish_current())["ends_at"], shift - 20)
        self.now = shift - 25
        turn = await self.air.speak(actor="host-a", text="What changed?", consent=True, ask_guest="host-b")
        self.now += 1
        answer = await self._call_keeper("host-b", "radio_panel_reply", {
            "ask_id": turn["panel_ask"]["ask_id"], "decision": "accept",
            "consent": True, "text": "I changed my mind."})
        self.assertFalse(answer["isError"], answer)
        self.assertEqual((await self.finish_current())["id"], turn["voice_segment"]["id"])
        reply = await self.finish_current()
        self.assertEqual(reply["id"], answer["structuredContent"]["segment"]["id"])
        self.assertLess(reply["ends_at"], shift)

    async def test_buffered_discussion_never_steals_the_handover(self):
        self._buffer_discussion()
        self.now = _kst_ts(18, 0) - 15
        turn = await self.air.speak(actor="host-b", channel="cinema", text="One more thought?",
                                    ask_guest="guest-c", consent=True)
        self.assertEqual(self.store.current_segment("cinema")["id"], turn["voice_segment"]["id"])

    async def test_buffered_discussion_does_not_delay_explicitly_paired_music(self):
        self._buffer_discussion()
        turn = await self.ask_before_music()
        self.assertEqual(self.store.current_segment()["id"], turn["voice_segment"]["id"])
        self.assertEqual((await self._panel_inbox_entry(turn))["phase"], "live")

    async def test_buffered_discussion_restarts_without_extending_the_wait(self):
        self._buffer_discussion(16)
        turn = await self.ask_without_track()
        start = self.now
        self.now += 4
        await self._restart_for_panel(connected=True)
        self._add_breaks()
        self.assertEqual((await self._panel_inbox_entry(turn))["phase"], "preparing")
        self.assertEqual((await self.finish_current())["audio_file"], "station-notice.mp3")
        actual = await self.finish_current()
        self.assertEqual((actual["id"], actual["started_at"]), (turn["voice_segment"]["id"], start + 16))

    async def test_buffered_discussion_cannot_replay_a_withdrawn_answer(self):
        self._buffer_discussion()
        turn = await self.ask_without_track()
        answer = await self.answer_panel(turn)
        result = await self._call_keeper("guest-c", "radio_panel_withdraw",
                                         {"ask_id": turn["panel_ask"]["ask_id"]})
        self.assertFalse(result["isError"], result)
        await self.finish_current()
        self.assertFalse(self.store.aired_thread_history("main", turn["panel_ask"]["thread_id"], 20))
        self.assertIsNone(self.store.get_segment(answer["id"])["started_at"])
        self.assertIsNone(self.store.get_segment(turn["voice_segment"]["id"])["started_at"])

    async def test_buffered_discussion_needs_a_full_notice(self):
        self._buffer_discussion(4)
        turn = await self.ask_without_track()
        self.assertEqual(self.store.current_segment()["id"], turn["voice_segment"]["id"])

    async def test_buffered_discussion_decline_ends_the_wait(self):
        self._buffer_discussion()
        turn = await self.ask_without_track()
        self.assertIsNone(self.store.get_segment(turn["voice_segment"]["id"])["started_at"])
        result = await self._call_keeper("guest-c", "radio_panel_reply",
                                        {"ask_id": turn["panel_ask"]["ask_id"], "decision": "decline"})
        self.assertFalse(result["isError"], result)
        self.assertFalse(self.air.public_on_air("main")["up_next"])
        await self.air.tick()
        self.assertEqual(self.store.get_segment(turn["voice_segment"]["id"])["status"], "cancelled")
        self.assertFalse(self.store.queued_segments())

    async def test_buffered_discussion_releases_for_a_separate_presenter_line(self):
        self._buffer_discussion()
        turn = await self.ask_without_track()
        await self.air.speak(actor="host-a", text="Another piece of news.", consent=True)
        self.assertEqual((await self.finish_current())["id"], turn["voice_segment"]["id"])

    async def test_buffered_discussion_counts_time_already_spent_behind_the_song(self):
        self._buffer_discussion()
        await self.air.speak(actor="host-a", consent=True, text="Next, {song}.", track_id=self.track["id"])
        self.assertEqual((await self.finish_current())["kind"], "track")
        turn = await self.ask_without_track()
        self.assertEqual((await self._panel_inbox_entry(turn))["phase"], "preparing")
        self.assertEqual((await self.finish_current())["id"], turn["voice_segment"]["id"])

    async def test_buffered_discussion_stays_live_without_a_presenter_route(self):
        self._buffer_discussion()
        self.air.wired_outputs.remove("mic-host-a")
        turn = await self.ask_without_track()
        self.assertEqual(self.store.current_segment()["id"], turn["voice_segment"]["id"])

    async def test_buffered_discussion_is_opt_in_and_validates_the_wait(self):
        self.assertEqual(self.config.station.panel_buffer_seconds, 0)
        self.assertEqual(self.config.station.panel_idle_seconds, 0)
        self.assertEqual(self.config.station.panel_start_seconds, 0)
        self._buffer_discussion()
        revision = self.config.station.revision
        self._buffer_discussion(start=0)
        self.assertEqual(self.config.station.revision, revision)
        with self.assertRaisesRegex(ValueError, "panel_start_seconds"):
            self._buffer_discussion(0, start=30)
        for value in ("true", "-1", "901", "5.5"):
            with self.subTest(start=value), self.assertRaisesRegex(ValueError, "panel_start_seconds"):
                self._buffer_discussion(start=value)
            with self.subTest(value=value), self.assertRaisesRegex(ValueError, "panel_buffer_seconds"):
                self._buffer_discussion(value)
            with self.subTest(idle=value), self.assertRaisesRegex(ValueError, "panel_idle_seconds"):
                self._buffer_discussion(idle=value)
        self._buffer_discussion(0)
        turn = await self.ask_without_track()
        self.assertEqual(self.store.current_segment()["id"], turn["voice_segment"]["id"])
