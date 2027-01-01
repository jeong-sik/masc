"""An approved script while the voice engines are silent, late or refused."""

import asyncio
import json
import math
from pathlib import Path
import sqlite3
import tomllib
from unittest.mock import AsyncMock, patch

from radio_fixture import _kst_ts, publication_companion
from radio_script_desk_case import EDITOR, NOTE, REVISION, STATION, ScriptDeskCase
from test_radio_web import _load_script
from models import (AskState, FillSource, SegmentKind, SignalKind, TrackSource)
from signal_delivery import pump_signals_once


class ApprovedRecording(ScriptDeskCase):
    async def approve_in_silence(self, ref, *, wire=False):
        """The editor accepts the copy while no speech engine answers."""
        self.engine, self.voice.synthesize = self.voice.synthesize, AsyncMock(return_value=(None, 0.0))
        return await self.review(EDITOR, **ref, decision="approve", verified_source=wire,
                                 feedback="서울시의 공연 변경 공지를 대조했어요." if wire else "편지를 쓰던 순간이 잘 들려요.")

    async def begin_recording(self):
        """Let the station clock reach the first attempt after the editor's own."""
        self.now += self.cfg_live.station.speech_retry_seconds
        await self.air.tick()

    async def next_recording(self):
        await self.begin_recording()
        await asyncio.gather(*self.air.scripts.recordings.values())

    async def hang_recording(self, ref, *, wire=False):
        """Leave the station's attempt inside an engine. Returns the event that lets the engine answer."""
        await self.approve_in_silence(ref, wire=wire)
        started, answer = asyncio.Event(), asyncio.Event()

        async def slow(*args, **options):
            started.set()
            await answer.wait()
            return await self.engine(*args, **options)

        self.voice.synthesize = slow
        await self.begin_recording()
        await started.wait()
        self.voice.synthesize = self.engine
        return answer

    async def test_an_approval_outlives_its_failed_recordings_until_an_engine_speaks(self):
        ref = await self.draft()
        approved = await self.approve_in_silence(ref)
        decided, tried = self.now, []
        self.assertEqual((approved["state"], approved["awaiting_recording"], approved["next_for_review"]),
                         ("in_review", True, False))
        self.voice.synthesize = AsyncMock(side_effect=lambda *_, **__: tried.append(self.now - decided) or (None, 0.0))
        for _ in range(20):
            self.now += 10
            await self.air.tick()
            await asyncio.gather(*self.air.scripts.recordings.values())
        self.assertEqual(tried, [30, 90, 180])  # Each failure adds one more speech_retry_seconds.
        waiting = (await self.call("host-a", "radio_status", channel="main"))["my_active_shift"]["pending_script"]
        self.assertTrue(waiting["awaiting_recording"])
        self.assertIn("Speech synthesis unavailable", waiting["last_refusal"])
        self.assertFalse(self.store.queued_segments())

        self.voice.synthesize = self.engine
        self.now = decided + 300
        await self.air.tick()
        await asyncio.gather(*self.air.scripts.recordings.values())
        done = await self.call("host-a", "radio_scripts", script_id=ref["script_id"])
        self.assertEqual(done["state"], "queued")
        self.assertFalse({"awaiting_recording", "last_refusal"} & done.keys())
        self.assertEqual(self.store.get_segment(done["voice_segment_id"])["text"], done["history"][0]["copy"]["text"])
        self.assertEqual([done["history"][0][k] for k in ("reviewer", "decision", "feedback", "reviewed_at")],
                         [EDITOR, "approve", "편지를 쓰던 순간이 잘 들려요.", decided])
        self.now += 600
        await self.air.tick()
        self.assertFalse(self.air.scripts.recordings)
        self.assertEqual(len(self.voice.calls), 1)

    async def test_an_unrecorded_approval_survives_a_restart(self):
        ref = await self.draft()
        await self.approve_in_silence(ref)
        await self.air.shutdown()
        self.open_worker()
        await self.next_recording()
        self.assertEqual((await self.call("host-a", "radio_scripts", script_id=ref["script_id"]))["state"], "queued")

    async def test_an_unrecorded_approval_ends_with_its_programme(self):
        ref = await self.draft()
        await self.approve_in_silence(ref)
        self.voice.synthesize = self.engine
        self.now += 86400
        await self.next_recording()
        gone = await self.call("host-a", "radio_scripts", script_id=ref["script_id"])
        self.assertEqual((gone["state"], gone["cancellation_reason"]), ("cancelled", "programme_changed"))
        self.assertFalse(self.voice.calls)

    async def test_an_unrecorded_approval_is_final_for_requests_but_not_for_its_editor(self):
        ref = await self.draft()
        grant, delivery = self.retain_review(ref)
        self.voice.synthesize = AsyncMock(return_value=(None, 0.0))
        decide = dict(who=EDITOR, tool="radio_script_review", grant=grant, **ref)
        await self.call(**decide, decision="approve")
        again = await self.call(**decide, decision="approve")
        self.assertTrue(again["awaiting_recording"])
        self.voice.synthesize.assert_awaited_once()
        await self.call(None, "radio_script_redispatch", **ref, delivery_id=delivery, rejected=True)
        back = await self.call(**decide, decision="revise", feedback=NOTE)
        self.assertEqual(back["state"], "changes_requested")
        await self.next_recording()
        self.voice.synthesize.assert_awaited_once()

    async def approve_again(self, ref, *, first, second, meanwhile=lambda: None):
        """No engine answers the first approval or one more attempt. Another editor approves once more.

        Returns the decision on record and its age at that second approval.
        """
        decided = self.now
        self.engine, self.voice.synthesize = self.voice.synthesize, AsyncMock(return_value=(None, 0.0))
        await self.review(EDITOR, **ref, decision="approve", **first)
        meanwhile()
        await self.next_recording()
        self.voice.synthesize = self.engine
        await self.air.tick()
        self.assertFalse(self.air.scripts.recordings)  # The pause has grown to a minute.
        self.assertTrue((await self.review("editor-c", **ref, decision="approve", **second))["awaiting_recording"])
        await self.air.tick()
        await asyncio.gather(*self.air.scripts.recordings.values())
        done = await self.call("host-a", "radio_scripts", script_id=ref["script_id"])
        self.assertEqual(done["state"], "queued")
        record = done["history"][0]
        return record["reviewer"], record["feedback"], record["reviewed_at"] - decided

    async def question_for_a_guest(self):
        self.air.prepare_panel = True
        self.air.wired_outputs.add("mic-host-a")
        await self.call("host-a", "radio_play", channel="main", track_id=self.track["id"])  # Time for the guest.
        return await self.draft(track_id=None, text="같은 북소리가 왜 다르게 들릴까요?", ask_guest="guest-c")

    def review_answers_too(self):
        """From now on approving a question for a guest needs feedback."""
        self.cfg.write_text(STATION.replace("[station]", "[station]\nreview_prepared_replies = true"))
        self.cfg_live.reload_strict()

    async def test_approving_again_records_at_once_and_keeps_the_first_decision(self):
        self.review_answers_too()
        kept = await self.approve_again(await self.question_for_a_guest(), first={"feedback": "듣는 법을 묻습니다."}, second={})
        self.assertEqual(kept, (EDITOR, "듣는 법을 묻습니다.", 0))

    async def test_approving_again_replaces_the_decision_when_given_new_feedback(self):
        new = await self.approve_again(await self.question_for_a_guest(), first={},
                                       second={"feedback": "듣는 법을 묻습니다."})
        self.assertEqual(new, ("editor-c", "듣는 법을 묻습니다.", self.cfg_live.station.speech_retry_seconds))

    async def test_enabling_prepared_reply_review_withdraws_unrecorded_question_and_wakes_next(self):
        ref = await self.question_for_a_guest()
        self.engine, self.voice.synthesize = self.voice.synthesize, AsyncMock(return_value=(None, 0.0))
        await self.review(EDITOR, **ref, decision="approve")
        waiting = await self.draft(track_id=None, text="다음 이야기로 넘어가 볼게요.")
        self.assertIsNone(self.event(waiting))
        self.review_answers_too()
        self.voice.synthesize = self.engine
        await self.next_recording()
        gone = await self.call("host-a", "radio_scripts", script_id=ref["script_id"])
        self.assertEqual((gone["state"], gone["cancellation_reason"]), ("cancelled", "review_policy_changed"))
        self.assertFalse(self.voice.calls)
        self.assertIsNotNone(self.event(waiting))
        done = await self.review(EDITOR, **waiting, decision="approve")
        self.assertEqual(done["state"], "queued")

    async def test_unwiring_prepared_panel_withdraws_unrecorded_question_and_wakes_next(self):
        self.review_answers_too()
        ref = await self.question_for_a_guest()
        await self.approve_in_silence(ref)
        waiting = await self.draft(track_id=None, text="다음 이야기로 넘어가 볼게요.")
        self.assertIsNone(self.event(waiting))
        self.air.prepare_panel = False
        self.voice.synthesize = self.engine
        await self.next_recording()
        gone = await self.call("host-a", "radio_scripts", script_id=ref["script_id"])
        self.assertEqual((gone["state"], gone["cancellation_reason"]), ("cancelled", "prepared_reply_unwired"))
        self.assertFalse(self.voice.calls)
        self.assertIsNotNone(self.event(waiting))

    async def test_missing_speaker_renderer_withdraws_unrecorded_script_and_wakes_next(self):
        ref = await self.draft()
        await self.approve_in_silence(ref)
        waiting = await self.draft(track_id=None, text="다음 이야기로 넘어가 볼게요.")
        self.assertIsNone(self.event(waiting))
        self.cfg.write_text(STATION + '\n[participants.speech.host-a]\nmodels = ["runtime"]\n')
        self.cfg_live.reload_strict()
        self.air.dialogue_voice = None
        self.voice.synthesize = self.engine
        await self.next_recording()
        gone = await self.call("host-a", "radio_scripts", script_id=ref["script_id"])
        self.assertEqual((gone["state"], gone["cancellation_reason"]), ("cancelled", "speech_renderer_unavailable"))
        self.assertFalse(self.voice.calls)
        self.assertIsNotNone(self.event(waiting))

    async def test_synthesis_races_and_plain_value_error_keep_approved_script_awaiting_recording(self):
        from inputs import Refusal, RetryableRefusal
        from script_desk import State, Verdict

        # (1) Real _check_intro recording-changed race during LIVE retake synthesis
        ref = await self.draft()
        answer = await self.hang_recording(ref)
        waiting = await self.draft(track_id=None, text="다음 이야기로 넘어가 볼게요.")
        self.assertIsNone(self.event(waiting))
        self.store.upsert_track(
            track_id=self.track["id"], source=TrackSource.YOUTUBE, artist="다른 가수", title="다른 곡", seconds=181,
        )
        answer.set()
        await asyncio.gather(*self.air.scripts.recordings.values())
        row = self.air.scripts._get(ref["script_id"])
        self.assertEqual((row["state"], row["decision"]), (State.REVIEW, Verdict.APPROVE))
        status = await self.call("host-a", "radio_scripts", script_id=ref["script_id"])
        self.assertEqual((status["state"], status["awaiting_recording"]), ("in_review", True))
        self.assertIn("Selected recording changed during synthesis", status["last_refusal"])
        self.assertIsNone(self.event(waiting))
        # Restore original track so subsequent retake scenarios start clean.
        self.store.upsert_track(
            track_id=self.track["id"], source=TrackSource.YOUTUBE, artist="하늘", title="먼 바다", seconds=181,
        )

        # (2) Direct _check_intro {previous_song} changed race raises RetryableRefusal
        other_track = self.store.upsert_track(
            track_id="BCDEFGHIJKL", source=TrackSource.YOUTUBE, artist="바다", title="새벽", seconds=180,
        )
        await self.call("host-a", "radio_play", channel="main", track_id=other_track["id"])
        playing = self.store.current_segment("main")
        self.assertIsNotNone(playing)
        with self.assertRaises(RetryableRefusal) as prev_ctx:
            self.air._check_intro("main", None, "other-segment-id", now=self.now)
        self.assertEqual(prev_ctx.exception.code, "previous_song_changed")
        self.assertIn("{previous_song} changed during synthesis", str(prev_ctx.exception))

        # (3) Unknown plain ValueError and non-permanent Refusal keep approval intact in LIVE mode
        for exc in (
            ValueError("unexpected transient failure"),
            ValueError("Programme changed during speech synthesis"),
            Refusal("queue_changed", "Read radio_status again."),
        ):
            with self.subTest(exc=type(exc).__name__, msg=str(exc)):
                retake = self.air.scripts._retakes["main"][(ref["script_id"], ref["revision"])]
                self.now = max(self.now, retake.due)
                with patch.object(self.air.scripts, "_record", side_effect=exc):
                    await self.air.tick()
                    await asyncio.gather(*self.air.scripts.recordings.values())
                row = self.air.scripts._get(ref["script_id"])
                self.assertEqual((row["state"], row["decision"]), (State.REVIEW, Verdict.APPROVE))
                status = await self.call("host-a", "radio_scripts", script_id=ref["script_id"])
                self.assertEqual((status["state"], status["awaiting_recording"]), ("in_review", True))
                self.assertIsNone(self.event(waiting))

        # (4) Real check_presenter programme-changed race during LIVE retake synthesis
        retake = self.air.scripts._retakes["main"][(ref["script_id"], ref["revision"])]
        self.now = max(self.now, retake.due)
        started, prog_answer = asyncio.Event(), asyncio.Event()

        async def slow_prog(*args, **options):
            started.set()
            await prog_answer.wait()
            return await self.engine(*args, **options)

        self.voice.synthesize = slow_prog
        await self.air.tick()
        await asyncio.wait_for(started.wait(), timeout=5.0)
        self.voice.synthesize = self.engine
        self.now += 86400
        prog_answer.set()
        await asyncio.gather(*self.air.scripts.recordings.values())
        row = self.air.scripts._get(ref["script_id"])
        self.assertEqual((row["state"], row["decision"]), (State.REVIEW, Verdict.APPROVE))
        retake = self.air.scripts._retakes["main"][(ref["script_id"], ref["revision"])]
        self.assertIn("Programme changed during speech synthesis", retake.refusal)
        self.assertIsNone(self.event(waiting))

    async def test_check_presenter_guest_and_panel_races_keep_approved_script_awaiting_recording(self):
        from inputs import RetryableRefusal
        from script_desk import State, Verdict

        # (1) Guest removed from panel roster during LIVE synthesis (check_presenter line 524)
        ref = await self.question_for_a_guest()
        answer = await self.hang_recording(ref)
        waiting = await self.draft(track_id=None, text="다음 이야기로 넘어가 볼게요.")
        self.assertIsNone(self.event(waiting))
        self.cfg.write_text(STATION.replace('panelists = ["host-b", "guest-c"]', 'panelists = ["host-b"]'))
        self.cfg_live.reload_strict()
        answer.set()
        await asyncio.gather(*self.air.scripts.recordings.values())
        row = self.air.scripts._get(ref["script_id"])
        self.assertEqual((row["state"], row["decision"]), (State.REVIEW, Verdict.APPROVE))
        retake = self.air.scripts._retakes["main"][(ref["script_id"], ref["revision"])]
        self.assertIn("The guest is no longer on the panel roster", retake.refusal)
        self.assertIsNone(self.event(waiting))

        # (2) Guest starts hosting another channel during LIVE synthesis (check_presenter line 526)
        self.cfg.write_text(STATION)
        self.cfg_live.reload_strict()
        self.now = max(self.now, retake.due)
        started, busy_answer = asyncio.Event(), asyncio.Event()

        async def slow_busy(*args, **options):
            started.set()
            await busy_answer.wait()
            return await self.engine(*args, **options)

        self.voice.synthesize = slow_busy
        await self.air.tick()
        await asyncio.wait_for(started.wait(), timeout=5.0)
        self.voice.synthesize = self.engine
        self.cfg.write_text(
            STATION.replace('hosts = ["host-a", "host-b"]', 'hosts = ["host-a", "host-b", "guest-c"]')
                   .replace('title = "Afternoon Cinema"\n  host = "host-b"',
                            'title = "Afternoon Cinema"\n  host = "guest-c"'),
        )
        self.cfg_live.reload_strict()
        busy_answer.set()
        await asyncio.gather(*self.air.scripts.recordings.values())
        row = self.air.scripts._get(ref["script_id"])
        self.assertEqual((row["state"], row["decision"]), (State.REVIEW, Verdict.APPROVE))
        retake = self.air.scripts._retakes["main"][(ref["script_id"], ref["revision"])]
        self.assertIn("is now hosting another channel", retake.refusal)
        self.assertIsNone(self.event(waiting))

        # (3) Panel exchange changes during LIVE synthesis (check_presenter line 521)
        self.cfg.write_text(STATION)
        self.cfg_live.reload_strict()
        self.now = max(self.now, retake.due)
        with patch.object(self.air.scripts, "_record", side_effect=RetryableRefusal(
            "panel_exchange_changed", "Panel exchange changed during speech synthesis",
        )):
            await self.air.tick()
            await asyncio.gather(*self.air.scripts.recordings.values())
        row = self.air.scripts._get(ref["script_id"])
        self.assertEqual((row["state"], row["decision"]), (State.REVIEW, Verdict.APPROVE))
        retake = self.air.scripts._retakes["main"][(ref["script_id"], ref["revision"])]
        self.assertIn("Panel exchange changed during speech synthesis", retake.refusal)
        self.assertIsNone(self.event(waiting))

    async def test_explicit_permanent_refusal_codes_withdraw_and_wake_next(self):
        from inputs import PERMANENT_RETAKE_REFUSAL_CODES, PermanentRefusal, PermanentRefusalCode, Refusal
        from script_desk import State, Verdict

        # (1) Real mid-synthesis permanent refusal (prepared_reply_unwired in check_inputs)
        self.review_answers_too()
        ref = await self.question_for_a_guest()
        answer = await self.hang_recording(ref)
        waiting = await self.draft(track_id=None, text="다음 이야기로 넘어가 볼게요.")
        self.assertIsNone(self.event(waiting))
        self.air.prepare_panel = False
        answer.set()
        await asyncio.gather(*self.air.scripts.recordings.values())
        gone = await self.call("host-a", "radio_scripts", script_id=ref["script_id"])
        self.assertEqual((gone["state"], gone["cancellation_reason"]), ("cancelled", "prepared_reply_unwired"))
        self.assertIsNotNone(self.event(waiting))
        await self.call("host-a", "radio_script_cancel", **waiting)
        self.air.prepare_panel = True
        self.cfg.write_text(STATION)
        self.cfg_live.reload_strict()

        # (2) Every explicit permanent refusal code withdraws and wakes next in LIVE mode
        for code in sorted(PERMANENT_RETAKE_REFUSAL_CODES):
            with self.subTest(code=code):
                item = await self.draft(track_id=None, text=f"영구 거절 시험 {code}")
                await self.approve_in_silence(item)
                queued = await self.draft(track_id=None, text=f"다음 대본 {code}")
                self.assertIsNone(self.event(queued))
                exc = (PermanentRefusal(PermanentRefusalCode(code), f"permanent {code}")
                       if code != "invalid_input" else Refusal(code, f"permanent {code}"))
                with patch.object(self.air.scripts, "_record", side_effect=exc):
                    await self.next_recording()
                result = await self.call("host-a", "radio_scripts", script_id=item["script_id"])
                self.assertEqual((result["state"], result["cancellation_reason"]), ("cancelled", code))
                self.assertIsNotNone(self.event(queued))
                await self.call("host-a", "radio_script_cancel", **queued)

        # (3) Even a permanent refusal code does not withdraw when config has a reload error
        guarded = await self.draft(track_id=None, text="설정 오류 중에는 철회하지 않아요.")
        await self.approve_in_silence(guarded)
        self.cfg_live.last_error = "invalid station.toml"
        try:
            with patch.object(
                self.air.scripts, "_record",
                side_effect=PermanentRefusal(PermanentRefusalCode.SPEECH_RENDERER_UNAVAILABLE, "no renderer"),
            ):
                await self.next_recording()
        finally:
            self.cfg_live.last_error = None
        kept = self.air.scripts._get(guarded["script_id"])
        self.assertEqual((kept["state"], kept["decision"]), (State.REVIEW, Verdict.APPROVE))

    async def test_retake_backoff_is_bounded(self):
        from script_desk import MAX_SPEECH_RETRY_SECONDS

        ref = await self.draft()
        await self.approve_in_silence(ref)
        retake = self.air.scripts._retakes["main"][(ref["script_id"], ref["revision"])]
        for _ in range(30):
            self.air.scripts._postpone(retake)
        self.assertEqual(retake.due - self.now, MAX_SPEECH_RETRY_SECONDS)

    async def test_voice_config_hot_reload_during_retake_retries_and_queues(self):
        from voice import DialogueVoices, VoiceSynthesizer

        self.cfg.write_text(STATION + '\n[participants.speech.host-a]\nmodels = ["runtime", "eleven_flash_v2_5"]\n')
        self.cfg_live.reload_strict()
        self.air.dialogue_voice = DialogueVoices(self.cfg_live, None, audio_dir=self.store.audio_dir)
        ref = await self.draft()
        with patch.object(VoiceSynthesizer, "synthesize", AsyncMock(return_value=(None, 0.0))):
            await self.review(EDITOR, **ref, decision="approve")

        switched = False

        async def hot_reload_once(synth, speaker, words, **options):
            nonlocal switched
            out_file, dur = await self.voice.synthesize(speaker, words)
            if not switched:
                switched = True
                self.cfg.write_text(
                    self.cfg.read_text().replace('"runtime", "eleven_flash_v2_5"', '"runtime"'),
                )
                self.cfg_live.reload_strict()
            return out_file, dur

        with patch.object(VoiceSynthesizer, "synthesize", hot_reload_once):
            await self.next_recording()
            waiting = await self.call("host-a", "radio_scripts", script_id=ref["script_id"])
            self.assertEqual((waiting["state"], waiting["awaiting_recording"]), ("in_review", True))
            self.assertIn("Speaker configuration changed", waiting["last_refusal"])
            self.now += self.cfg_live.station.speech_retry_seconds
            await self.next_recording()
        done = await self.call("host-a", "radio_scripts", script_id=ref["script_id"])
        self.assertEqual(done["state"], "queued")

    async def test_shutdown_during_in_flight_retake_keeps_approval_intact(self):
        ref = await self.draft()
        answer = await self.hang_recording(ref)
        attempt, = self.air.scripts.recordings.values()
        # Simulate the shutdown race where _shutting_down is set and _host_turns cleared
        # before the in-flight synthesis task observes task cancellation.
        self.air._shutting_down = True
        self.air._host_turns.clear()
        answer.set()
        await attempt
        self.air._shutting_down = False
        kept = await self.call("host-a", "radio_scripts", script_id=ref["script_id"])
        self.assertEqual((kept["state"], kept["awaiting_recording"]), ("in_review", True))
        await self.air.shutdown()
        self.open_worker()
        await self.next_recording()
        self.assertEqual((await self.call("host-a", "radio_scripts", script_id=ref["script_id"]))["state"], "queued")

    async def test_approving_again_skips_the_pause_of_an_attempt_under_way(self):
        ref = await self.draft()
        answer = await self.hang_recording(ref)
        await self.review(EDITOR, **ref, decision="approve")
        engine, self.engine = self.engine, AsyncMock(return_value=(None, 0.0))
        answer.set()
        await asyncio.gather(*self.air.scripts.recordings.values())
        self.engine.assert_awaited_once()  # That attempt failed.
        self.voice.synthesize = engine
        await self.air.tick()
        await asyncio.gather(*self.air.scripts.recordings.values())
        self.assertEqual((await self.call("host-a", "radio_scripts", script_id=ref["script_id"]))["state"], "queued")

    async def test_an_attempt_under_way_does_not_undo_a_later_approval(self):
        ref = await self.draft()
        answer = await self.hang_recording(ref)
        await self.review("editor-c", **ref, decision="approve", feedback="숨소리를 남긴 게 좋아요.")
        answer.set()
        await asyncio.gather(*self.air.scripts.recordings.values())
        # The first voice belongs to the superseded decision. It must
        # finish before the clock starts the new one, without a retry delay.
        waiting = await self.call("host-a", "radio_scripts", script_id=ref["script_id"])
        self.assertEqual((waiting["state"], waiting["awaiting_recording"]), ("in_review", True))
        self.assertEqual(len(self.voice.calls), 1)
        self.assertFalse(self.store.queued_segments())
        await self.air.tick()
        await asyncio.gather(*self.air.scripts.recordings.values())
        done = await self.call("host-a", "radio_scripts", script_id=ref["script_id"])
        self.assertEqual((done["state"], len(self.voice.calls)), ("queued", 2))
        self.assertEqual([done["history"][0][k] for k in ("reviewer", "feedback")], ["editor-c", "숨소리를 남긴 게 좋아요."])
        # The idle channel starts the introduction immediately. Only
        # the associated song is still waiting by the time we observe it.
        def check_pair():
            self.assertEqual(self.store.current_segment()["id"], done["voice_segment_id"])
            self.assertEqual([item["id"] for item in self.store.queued_segments()], [done["track_segment_id"]])

        check_pair()
        self.air.scripts.record_approved("main", self.now)
        self.assertFalse(self.air.scripts.recordings)
        check_pair()

    async def test_an_attempt_that_fails_to_set_its_next_time_does_not_block_that_attempt(self):
        ref = await self.draft()
        await self.approve_in_silence(ref)
        with patch.object(self.air.scripts, "_postpone", side_effect=sqlite3.OperationalError("disk I/O error")):
            await self.begin_recording()
            await asyncio.gather(*self.air.scripts.recordings.values(), return_exceptions=True)
        self.voice.synthesize = self.engine
        await self.next_recording()
        self.assertEqual((await self.call("host-a", "radio_scripts", script_id=ref["script_id"]))["state"], "queued")

    async def test_a_copy_cancelled_while_the_engines_are_silent_keeps_no_approval(self):
        ref = await self.draft()

        async def silent(*_, **__):
            await self.call("host-a", "radio_script_cancel", **ref)
            return None, 0.0

        self.voice.synthesize = silent
        await self.review(EDITOR, **ref, decision="approve", rejected=True)
        gone = await self.call("host-a", "radio_scripts", script_id=ref["script_id"])
        self.assertEqual((gone["state"], gone["history"][0]["decision"]), ("cancelled", None))

    async def test_a_recording_that_no_longer_fits_is_made_once_and_gives_way_to_the_next_script(self):
        self.now = _kst_ts(23, 59) + 60 - self.cfg_live.station.speech_retry_seconds - 5
        ref = await self.draft()
        await self.approve_in_silence(ref)
        waiting = await self.draft(track_id=None, text="오늘 이야기는 여기까지예요.")
        self.assertIsNone(self.event(waiting))
        self.voice.synthesize = self.engine
        await self.next_recording()  # Five seconds remain for a six second line.
        gone = await self.call("host-a", "radio_scripts", script_id=ref["script_id"])
        self.assertEqual((gone["state"], gone["cancellation_reason"]), ("cancelled", "no_airtime"))
        self.assertFalse(self.store.queued_segments())
        self.assertFalse(list(self.store.audio_dir.iterdir()))
        self.assertIsNotNone(self.event(waiting))
        self.now += 1
        await self.air.tick()
        self.assertFalse(self.air.scripts.recordings)
        self.assertEqual(len(self.voice.calls), 1)

    async def test_a_requested_song_too_long_to_replace_a_station_song_is_introduced_once(self):
        end = _kst_ts(23, 59) + 60
        self.now = end - self.track["seconds"] - 20
        ref = await self.draft(request_id=self.request())
        await self.approve_in_silence(ref)
        self.voice.synthesize = self.engine
        (self.store.audio_dir / "chapter-song.mp3").write_bytes(b"ID3FAKEAUDIO")
        fill = self.store.enqueue_segment(kind=SegmentKind.SPOT, audio_file="chapter-song.mp3", speaker="station",
                                          programme_key=self.air._programme_key(self.cfg_live.station.channel("main"), self.now),
                                          text="바다", duration=190, now=self.now)
        self.store.start_segment(fill["id"], self.now, fill=FillSource.STATION)
        with patch.object(self.air, "_reading_song_on_air", return_value=fill["id"]):
            await self.next_recording()
        gone = await self.call("host-a", "radio_scripts", script_id=ref["script_id"])
        self.assertEqual((gone["state"], gone["cancellation_reason"]), ("cancelled", "no_airtime"))
        self.assertEqual(self.store.current_segment("main")["id"], fill["id"])
        self.assertEqual(len(self.voice.calls), 1)

    async def test_an_approval_waits_unrecorded_while_the_queue_leaves_no_room(self):
        item_id = self.wire_story(ttl=300)
        draft = await self.call("producer", "radio_newsroom", action="resolve", item_id=item_id,
                                consent=True, air_now=True, verified_source=True, spoken_text="공연 시간이 바뀌었습니다.")
        await self.approve_in_silence({k: draft[k] for k in ("script_id", "revision")}, wire=True)
        self.voice.synthesize = self.engine
        self.store.upsert_track(track_id="ZYXWVUTSRQP", source=TrackSource.YOUTUBE, artist="바람", title="긴 밤", seconds=181)
        key = self.air._programme_key(self.cfg_live.station.channel("main"), self.now)
        for name in (self.track["id"], "ZYXWVUTSRQP"):
            self.store.enqueue_segment(kind=SegmentKind.TRACK, track_id=name, speaker="host-a", duration=181,
                                       programme_key=key, now=self.now)
        await self.next_recording()
        held = await self.call("producer", "radio_scripts", script_id=draft["script_id"])
        self.assertEqual(held["last_refusal"], "Bulletin cannot finish before its deadline")
        self.assertFalse(self.voice.calls)
        await self.call("host-a", "radio_control", command="skip", channel="main")
        await self.next_recording()
        await self.next_recording()
        self.assertEqual([words for _, words in self.voice.calls], ["공연 시간이 바뀌었습니다."])

    async def test_a_recording_waits_for_room_when_the_queue_grew_during_its_attempt(self):
        item_id = self.wire_story(ttl=300)
        draft = await self.call("producer", "radio_newsroom", action="resolve", item_id=item_id,
                                consent=True, air_now=True, verified_source=True, spoken_text="공연 시간이 바뀌었습니다.")
        answer = await self.hang_recording({k: draft[k] for k in ("script_id", "revision")}, wire=True)
        self.store.upsert_track(track_id="ZYXWVUTSRQP", source=TrackSource.YOUTUBE, artist="바람", title="긴 밤", seconds=181)
        for name in (self.track["id"], "ZYXWVUTSRQP"):
            await self.call("host-a", "radio_play", channel="main", track_id=name)
        answer.set()
        await asyncio.gather(*self.air.scripts.recordings.values())
        held = await self.call("producer", "radio_scripts", script_id=draft["script_id"])
        self.assertEqual((held["state"], held["last_refusal"]), ("in_review", "Bulletin cannot finish before its deadline"))
        await self.call("host-a", "radio_control", command="skip", channel="main")
        await self.next_recording()
        await self.next_recording()
        done = await self.call("producer", "radio_scripts", script_id=draft["script_id"])
        self.assertEqual(done["state"], "queued")

    async def record_an_offered_song(self, *, seconds_left, play=None):
        """Record the introduction of a curator's offer that needs its whole song before the programme ends.

        `play` starts another song while the engine is at work.
        """
        end = _kst_ts(23, 59) + 60
        self.now = end - seconds_left
        ref = await self.draft()
        copy, = self.store.db.execute("SELECT copy_json FROM radio_script_versions").fetchone()
        offer = {"proposals": [{"edition": "e" * 64, "curator": "curator-x"}], "deadline": end}
        self.store.db.execute("UPDATE radio_script_versions SET copy_json=?",
                              (json.dumps({**json.loads(copy), "music_offer": offer}, ensure_ascii=False),))
        with patch.object(self.air.reserve, "_playable", side_effect=lambda _air, ids: set(ids)):
            answer = await self.hang_recording(ref)
            if play:
                await self.call("host-a", "radio_play", channel="main", track_id=play)
            answer.set()
            await asyncio.gather(*self.air.scripts.recordings.values())
            done = await self.call("host-a", "radio_scripts", script_id=ref["script_id"])
        self.assertEqual(len(self.voice.calls), 1)
        return done

    async def test_an_offered_song_waits_while_only_the_song_on_air_is_in_its_way(self):
        self.store.upsert_track(track_id="ZYXWVUTSRQP", source=TrackSource.YOUTUBE, artist="바람", title="긴 밤", seconds=320)
        held = await self.record_an_offered_song(seconds_left=520, play="ZYXWVUTSRQP")
        self.assertEqual((held["state"], held["awaiting_recording"]), ("in_review", True))
        self.assertIn("cannot finish before handover", held["last_refusal"])

    async def test_an_offered_song_too_long_for_its_programme_is_introduced_once(self):
        gone = await self.record_an_offered_song(seconds_left=self.track["seconds"] + 35)
        self.assertEqual((gone["state"], gone["cancellation_reason"]), ("cancelled", "no_airtime"))

    async def test_a_station_song_must_be_over_in_time_for_an_approved_request(self):
        end = _kst_ts(23, 59) + 60
        ref = await self.draft(request_id=self.request())
        limit = self.air.scripts.fill_deadline
        self.assertEqual(limit("main", self.now), math.inf)  # Under review it holds the air by itself.
        await self.approve_in_silence(ref)
        song = end - self.track["seconds"]
        words = song - limit("main", self.now)
        self.assertTrue(6 < words < 20, words)  # The engine will take six seconds for these words.
        self.assertEqual(limit("cinema", self.now), math.inf)
        # The estimate is on the long side, so the limit holds as long as the song alone fits.
        self.assertEqual(limit("main", song), song - words)
        # A copy that is too late anyway must not cost the station its music as well.
        self.assertEqual(limit("main", song + 1), math.inf)

    async def test_the_station_leaves_the_presenters_own_pick_its_introduction_or_its_whole_song(self):
        end = _kst_ts(23, 59) + 60
        await self.approve_in_silence(await self.draft())
        limit = self.air.scripts.fill_deadline
        words = end - limit("main", self.now)
        self.assertTrue(6 < words < 20, words)
        whole = end - self.track["seconds"] - words
        self.assertEqual(limit("main", self.now, whole_picks=True), whole)
        # The end of the programme can cut this song, so the rest of it still counts.
        self.assertEqual(limit("main", end - 1, whole_picks=True), whole)

    async def test_an_attempt_the_station_refuses_says_why_and_is_repeated(self):
        ref = await self.draft()
        await self.approve_in_silence(ref)
        self.voice.synthesize = AsyncMock(side_effect=OSError("/private/audio"))
        await self.next_recording()
        waiting = await self.call("host-a", "radio_scripts", script_id=ref["script_id"])
        self.assertEqual((waiting["awaiting_recording"], waiting["last_refusal"]),
                         (True, "The attempt failed (OSError)"))
        self.voice.synthesize = self.engine
        await self.next_recording()
        await self.next_recording()
        self.assertEqual((await self.call("host-a", "radio_scripts", script_id=ref["script_id"]))["state"], "queued")

    async def test_a_revision_the_editor_has_not_seen_is_never_recorded(self):
        ref = await self.draft()
        grant, _ = self.retain_review(ref)
        self.engine, self.voice.synthesize = self.voice.synthesize, AsyncMock(return_value=(None, 0.0))
        await self.call(EDITOR, "radio_script_review", grant=grant, **ref, decision="approve")
        self.voice.synthesize = self.engine
        self.now += self.cfg_live.station.speech_retry_seconds
        self.air.scripts.record_approved("main", self.now)
        # Both decisions land before the attempt gets its first turn on the loop.
        await self.call(EDITOR, "radio_script_review", grant=grant, **ref, decision="revise", feedback=NOTE)
        await self.call("host-a", "radio_script_revise", **ref, consent=True, text=REVISION)
        await asyncio.gather(*self.air.scripts.recordings.values())
        self.assertFalse(self.voice.calls)
        draft = await self.call("host-a", "radio_scripts", script_id=ref["script_id"])
        self.assertEqual((draft["state"], draft["revision"], draft["history"][0]["decision"]), ("in_review", 2, None))

    async def test_a_guest_who_starts_hosting_elsewhere_ends_an_unrecorded_question(self):
        self.now = _kst_ts(15, 59) + 40
        ref = await self.draft(track_id=None, text="같은 북소리가 왜 다르게 들릴까요?", ask_guest="host-b")
        await self.approve_in_silence(ref)
        waiting = await self.draft(track_id=None, text="잠깐 창밖 이야기를 해 볼게요.")
        self.voice.synthesize = self.engine
        await self.next_recording()  # The guest's own programme began at four.
        gone = await self.call("host-a", "radio_scripts", script_id=ref["script_id"])
        self.assertEqual((gone["state"], gone["cancellation_reason"]), ("cancelled", "guest_unavailable"))
        self.assertIsNotNone(self.event(waiting))
        self.assertFalse(self.voice.calls)

    async def test_a_newsreader_who_starts_hosting_elsewhere_ends_an_unrecorded_bulletin(self):
        self.enable_newsroom()
        self.cfg.write_text(self.cfg.read_text().replace('hosts = ["host-a", "host-b"]', 'hosts = ["host-a", "host-b", "producer"]')
                            .replace('title = "Afternoon Cinema"\n  host = "host-b"', 'title = "Afternoon Cinema"\n  host = "producer"'))
        self.cfg_live.reload_strict()
        self.now = _kst_ts(15, 59) + 40
        draft = await self.call("producer", "radio_newsroom", action="submit", kind="bulletin", title="공연 안내",
                                body="공연 시간이 바뀌었습니다.", consent=True, air_now=True, channel="main", delivery="scripted")
        await self.approve_in_silence({k: draft[k] for k in ("script_id", "revision")})
        self.voice.synthesize = self.engine
        await self.next_recording()
        gone = await self.call("producer", "radio_scripts", script_id=draft["script_id"])
        self.assertEqual((gone["state"], gone["cancellation_reason"]), ("cancelled", "presenter_unavailable"))
        self.assertFalse(self.voice.calls)

    async def test_a_repeated_recording_leaves_the_microphone_to_the_presenter(self):
        ref = await self.draft()
        answer = await self.hang_recording(ref)
        line = await asyncio.wait_for(self.call("host-a", "radio_speak", channel="main", consent=True, delivery="ad_lib",
                                                text="잠깐 창밖 이야기를 해 볼게요."), 5)
        self.assertEqual(self.store.current_segment("main")["id"], line["voice_segment"]["id"])
        for _ in range(5):
            await self.begin_recording()
        answer.set()
        await asyncio.gather(*self.air.scripts.recordings.values())
        self.assertEqual((await self.call("host-a", "radio_scripts", script_id=ref["script_id"]))["state"], "queued")
        self.assertEqual(len(self.voice.calls), 2)  # The same copy had one attempt at a time.

    async def test_a_stop_refuses_the_recording_that_was_under_way(self):
        answer = await self.hang_recording(await self.draft())
        attempt, = self.air.scripts.recordings.values()
        await self.call("host-a", "radio_control", command="stop", channel="main")
        answer.set()
        await attempt
        self.assertFalse(self.store.current_segment())
        self.assertFalse(self.store.queued_segments())
        self.assertFalse(list(self.store.audio_dir.iterdir()))

    async def test_a_shutdown_waits_until_its_recordings_are_over(self):
        await self.hang_recording(await self.draft())
        attempt, = self.air.scripts.recordings.values()
        await self.air.shutdown()
        self.assertTrue(attempt.done())
        self.assertFalse(self.air.scripts.recordings)

    async def test_an_unrecorded_guest_answer_does_not_wait_for_the_presenters_engine(self):
        ask = await self.review_invitation()
        await self.approve_in_silence(await self.draft(track_id=None, text="잠깐 창밖 이야기를 해 볼게요."))
        draft = await self.call("guest-c", "radio_panel_reply", ask_id=ask["ask_id"], decision="accept",
                                consent=True, text="잠깐 쉬는 박자가 달라요.", submit_for_review=True)
        await self.review(EDITOR, decision="approve", feedback="좋아요.",
                          **{k: draft[k] for k in ("script_id", "revision")})
        self.assertEqual(self.store.get_panel_ask(ask["ask_id"])["state"], "open")
        silent = asyncio.Event()

        async def by_speaker(speaker, words, **options):
            if speaker == "host-a":
                await silent.wait()
                return None, 0.0
            return await self.engine(speaker, words, **options)

        self.voice.synthesize = by_speaker
        await self.begin_recording()
        await asyncio.wait(self.air.scripts.recordings.values(), return_when=asyncio.FIRST_COMPLETED)
        answer = self.store.get_panel_ask(ask["ask_id"])
        self.assertEqual(answer["state"], "answered")
        self.assertEqual(self.store.get_segment(answer["reply_segment_id"])["text"], "잠깐 쉬는 박자가 달라요.")
        self.assertEqual(len(self.air.scripts.recordings), 1)
        silent.set()
        await asyncio.gather(*self.air.scripts.recordings.values())

    async def test_an_unrecorded_bulletin_is_recorded_before_its_deadline(self):
        item_id = self.wire_story()
        draft = await self.call("producer", "radio_newsroom", action="resolve", item_id=item_id,
                                consent=True, air_now=True, verified_source=True, spoken_text="공연 시간이 바뀌었습니다.")
        approved = await self.approve_in_silence({k: draft[k] for k in ("script_id", "revision")}, wire=True)
        self.assertTrue(approved["awaiting_recording"])
        self.voice.synthesize = self.engine
        await self.next_recording()
        self.assertEqual([words for _, words in self.voice.calls], ["공연 시간이 바뀌었습니다."])
        self.assertEqual(self.store.get_newsroom_item(item_id)["status"], "aired")

    async def test_a_guest_without_an_output_is_refused_before_the_question_is_recorded(self):
        self.cfg.write_text(STATION.replace("[station]", "[station]\nreview_prepared_replies = true"))
        self.cfg_live.reload_strict()
        ref = await self.draft(track_id=None, text="같은 북소리가 왜 다르게 들릴까요?", ask_guest="guest-c")
        await self.review(EDITOR, **ref, decision="approve", feedback="듣는 법을 묻습니다.", rejected=True)
        self.assertFalse(self.voice.calls)

    async def test_an_unreviewed_line_reports_the_silent_engines_to_its_speaker(self):
        self.voice.synthesize = AsyncMock(return_value=(None, 0.0))
        refused = await self.call("host-a", "radio_speak", **self.speech, delivery="ad_lib", rejected=True)
        self.assertEqual(refused["code"], "speech_unavailable")

    async def test_a_guest_whose_question_closed_is_not_told_that_the_engines_were_silent(self):
        await self.call("host-a", "radio_speak", channel="main", consent=True, delivery="ad_lib",
                        ask_guest="guest-c", text="어떤 소리가 오래 남았나요?")
        await self.air.tick()
        ask, = (await self.call("guest-c", "radio_inbox"))["questions"]

        async def closed(*_, **__):
            self.store.resolve_panel_ask(ask["ask_id"], AskState.EXPIRED, now=self.now)
            return None, 0.0

        self.voice.synthesize = closed
        refused = await self.call("guest-c", "radio_panel_reply", ask_id=ask["ask_id"], decision="accept",
                                  consent=True, text="잠깐 쉬는 박자요.", rejected=True)
        self.assertEqual(refused["message"], "Panel ask changed, expired or closed while synthesizing")

    async def test_changed_recording_keeps_review_pending(self):
        ref = await self.draft()
        self.voice.on_before_finish = lambda: self.store.upsert_track(
            track_id=self.track["id"], source=TrackSource.YOUTUBE, artist="다른 가수", title="다른 곡", seconds=181)
        await self.review(EDITOR, **ref, decision="approve", rejected=True)
        self.assertEqual((await self.call("host-a", "radio_scripts"))["scripts"][0]["state"], "in_review")
        self.assertFalse(self.store.current_segment())
        self.assertFalse(self.store.queued_segments())

    async def test_outbox_failure_rolls_back_approval_and_audio(self):
        ref = await self.draft()
        with patch.object(self.store, "enqueue_signal", side_effect=ValueError("delivery failed")):
            await self.review(EDITOR, **ref, decision="approve", rejected=True)
        self.assertFalse(self.store.current_segment())
        self.assertFalse(self.store.queued_segments())
        self.assertFalse(list(self.store.audio_dir.iterdir()))
        self.assertEqual((await self.call("host-a", "radio_scripts"))["count"], 1)

    async def test_installation_and_signed_webhook_send_only_script_reference(self):
        installer = _load_script("install-radio.py")
        ws = self.root / "workspace"
        (ws / ".masc").mkdir(parents=True, mode=0o700)
        args = installer.build_parser().parse_args([
            "--base-path", str(ws), "--masc-port", "8935", "--data-dir", str(self.root),
            "--patchbay-worker", publication_companion(self.root),
            "--review-to", "group:evening-desk.in.dispatch_one",
        ])
        with patch.object(installer, "_release_source", return_value="test-main"):
            res = installer.install_radio(args)
        installed = Path(res["manifest_path"])
        self.assertTrue((installed.parent / "script_desk.py").is_file())
        manifest = tomllib.loads(installed.read_text())
        self.assertIn("radio_script_review", manifest["world"]["tools"]["export"])
        self.assertIn("script_review", manifest["world"]["outputs"])
        cables = tomllib.loads(res["patch_toml"])["cables"]
        endpoints = {c["from"]: c["to"] for c in cables}
        self.assertEqual(endpoints["addon:radio/radio.out.script_review"], "group:evening-desk.in.dispatch_one")
        self.assertEqual(endpoints["addon:radio/radio.out.script-host-a"], "keeper:host-a.in.inbox")

        patch_path = Path(res["patch_path"])
        rewired = patch_path.read_text().replace("group:evening-desk.in.dispatch_one", "keeper:another.in.inbox")
        patch_path.write_text(rewired, encoding="utf-8")
        with patch.object(installer, "_release_source", return_value="test-main"):
            again = installer.install_radio(args)
        self.assertTrue(again["patch_preserved"])
        self.assertEqual(patch_path.read_text(), rewired)
        self.assertEqual(again["digest"], res["digest"])

        ref = await self.draft()
        sender = AsyncMock(returncode=0)
        sender.communicate.return_value = (b'{"outcome":"unknown"}', b"")
        with (patch("patchbay_signal.asyncio.create_subprocess_exec", return_value=sender),
              patch("signal_delivery.time.time", return_value=self.now)):
            await pump_signals_once(self.store, ws / ".masc", 8935, "radio", now=self.now)
        sender.communicate.assert_awaited_once()
        request = json.loads(sender.communicate.call_args.args[0])
        self.assertEqual((request["binding"], request["kind"]), ("script_review", SignalKind.SCRIPT_REVIEW))
        self.assertEqual(request["payload"], {"channel": "main", **ref})
        self.assertEqual(len(self.store.due_signals(self.now + 30)), 1)
