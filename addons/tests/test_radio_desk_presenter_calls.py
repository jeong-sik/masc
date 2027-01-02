"""When the station calls a presenter for the next script, and whom it calls when nobody answers."""

import asyncio
import json
from unittest.mock import AsyncMock, patch

from radio_fixture import seed_request, MULTI_CHANNEL_TOML, _kst_ts
from radio_script_desk_case import EDITOR, NOTE, STATION, ScriptDeskCase
from models import (FillSource, PresenterReview, RequestStatus, SegmentKind, SegmentStatus, ShiftStatus, SignalKind, TrackSource)
from patchbay_signal import event_id
from station_breaks import Rotation, StationBreaks, StationClip
from signal_delivery import deliver_signal, pump_signals_once


class PresenterCalls(ScriptDeskCase):
    def solo_script_wakes(self):
        return [(s, p) for s in self.store.due_signals(self.now, limit=50)
                if s["kind"] == SignalKind.BREAK_DUE and (p := json.loads(s["payload_json"])).get("voice_segment_id")]

    async def solo_opening(self, *, steer=True, continuous=False, **args):
        self.daily_rotation()
        if continuous:
            self.cfg.write_text(self.cfg.read_text().split("[[channels.shows]]", 1)[0])
            self.cfg_live.reload_strict()
        self.air.wired_outputs.add("cue")
        if steer:
            self.steer_presenter()
        await self.air.tick()
        for event in self.store.due_signals(self.now, limit=50):
            self.store.mark_signal_delivered(event["id"], "webhook:opening", self.now)
        ref = await self.draft(text="한쪽 양말만 신고도 아침이 시작될까요?", track_id=None, **args)
        self.assertEqual(self.solo_script_wakes(), [])
        approved = await self.review(EDITOR, **ref, decision="approve")
        await self.air.tick()
        line = self.store.current_segment()
        self.assertEqual(line["id"], approved["voice_segment_id"])
        return line

    async def test_solo_followup_voice_hands_the_next_script_to_the_live_presenter(self):
        line = await self.solo_opening()
        (event, payload), = self.solo_script_wakes()
        self.assertEqual(payload["reason"], "prepare_script")
        self.assertEqual(payload["voice_segment_id"], line["id"])
        self.assertNotIn("track_segment_id", payload)
        self.assertNotIn(line["text"], event["payload_json"])
        self.assertEqual((event["binding"], event["return_binding"]), ("mic-host-a", "return-host-a"))
        self.assertLess(event["created_at"], line["ends_at"])
        self.assertTrue(self.air.return_ready(event, payload, self.now))
        self.assertTrue(self.air.signal_current(event, payload, self.now))
        state = (await self.call("host-a", "radio_status", channel="main"))["channel"]
        self.assertEqual(state["now_playing"]["text"], line["text"])
        self.assertFalse(state["next_break"]["script_ready"])
        self.assertFalse(state["next_break"].get("song_reserved"))
        self.now += 1
        following = await self.draft(text="아니요. 저는 신발 끈을 묶어야 마음이 놓여요.", track_id=None)
        self.assertFalse(self.air.return_ready(event, payload, self.now))
        self.assertFalse(self.air.signal_current(event, payload, self.now))
        self.assertEqual(self.solo_script_wakes(), [])
        await self.air.tick()
        self.assertEqual(self.solo_script_wakes(), [])
        self.assertIsNone(self.store.next_queued("main"))
        await self.review(EDITOR, **following, decision="approve")
        self.assertEqual(self.solo_script_wakes(), [])
        self.assertEqual(self.store.current_segment()["id"], line["id"])
        next_line = await self.next_daily_item()
        self.assertEqual(next_line["started_at"], line["ends_at"])
        self.assertIn("신발 끈", next_line["text"])
        self.assertNotEqual(self.solo_script_wakes()[0][0]["id"], event["id"])

    async def solo_review_during_delivery(self, receipt):
        await self.solo_opening()
        (event, _), = self.solo_script_wakes()
        ref = {}

        async def send(*args, **kwargs):
            if args[4] == event["id"]:
                self.now += 1
                ref.update(await self.draft(text="다음은 처음 출근하는 길이에요.", track_id=None))
                self.assertFalse(self.store.signal_pending(event["id"]))
                return receipt, False
            return "other", False

        with patch("signal_delivery.deliver", side_effect=send):
            await pump_signals_once(self.store, self.root, 8935, "radio", air=self.air)
        self.now += 1
        await self.call("host-a", "radio_script_cancel", **ref)
        await self.air.tick()
        return event

    async def test_solo_followup_late_receipt_survives_a_cancelled_review(self):
        event = await self.solo_review_during_delivery("received")
        with patch("signal_delivery.deliver", return_value=("duplicate", False)) as send:
            await pump_signals_once(self.store, self.root, 8935, "radio", air=self.air)
        self.assertFalse(any(call.args[4] == event["id"] for call in send.call_args_list))
        row = self.store.db.execute("SELECT receipt_id FROM signals WHERE id=?", (event["id"],)).fetchone()
        self.assertEqual(row["receipt_id"], "received")

    async def test_solo_followup_late_failure_keeps_backoff_across_a_cancelled_review(self):
        event = await self.solo_review_during_delivery(None)
        self.assertEqual(self.solo_script_wakes(), [])
        self.now += 1
        (retry, _), = self.solo_script_wakes()
        self.assertEqual((retry["id"], retry["attempts"]), (event["id"], 1))
        with patch("signal_delivery.deliver", return_value=("received", False)) as send:
            await pump_signals_once(self.store, self.root, 8935, "radio", air=self.air)
        attempts = [call for call in send.call_args_list if call.args[4] == event["id"]]
        self.assertEqual([call.kwargs.get("retry") for call in attempts], [True])

    async def test_solo_followup_checks_a_late_call_even_before_the_next_tick(self):
        line = await self.solo_opening()
        (event, payload), = self.solo_script_wakes()
        for when in [line["started_at"] - 1, line["ends_at"]]:
            self.assertFalse(self.air.return_ready(event, payload, when))
            self.assertFalse(self.air.signal_current(event, payload, when))
        self.air.stage_active_fn = lambda channel, now: channel == "main"
        self.assertFalse(self.air.return_ready(event, payload, self.now))
        self.air.stage_active_fn = None
        self.assertFalse(self.air.signal_current(event, {**payload, "voice_segment_id": "wrong"}, self.now))
        self.assertFalse(self.air.return_ready(event, {**payload, "channel": "cinema"}, self.now))
        self.assertFalse(self.air.signal_current(event, {**payload, "shift_id": "expired"}, self.now))
        self.assertFalse(self.air.signal_current(event, {**payload, "host": "host-b"}, self.now))

    async def check_continuous_followup(self, *, steer):
        self.now = _kst_ts(14, 59) + 57
        line = await self.solo_opening(steer=steer, continuous=True)
        (event, _), = self.solo_script_wakes()
        self.now += 3.1
        self.assertLess(self.now, line["ends_at"])
        # The delivery loop wakes before the hourly row is created.
        with patch("signal_delivery.deliver", return_value=("receipt", False)) as send:
            await pump_signals_once(self.store, self.root, 8935, "radio", air=self.air)
        dest = [call.args[3] for call in send.call_args_list if call.args[4] == event["id"]]
        self.assertEqual(dest, ["return-host-a" if steer else "cue"])
        await self.air.tick()
        self.assertEqual(self.store.current_segment()["id"], line["id"])
        self.assertEqual(self.solo_script_wakes(), [])

    async def test_solo_followup_continues_across_an_hour_on_the_presenter_return(self):
        await self.check_continuous_followup(steer=True)

    async def test_solo_followup_continues_across_an_hour_on_the_shared_cue(self):
        await self.check_continuous_followup(steer=False)

    async def test_solo_followup_once_per_voice_after_adding_a_dedicated_mic_at_restart(self):
        line = await self.solo_opening(steer=False)
        (event, payload), = self.solo_script_wakes()
        self.assertIsNone(event["return_binding"])
        self.assertTrue(self.air.signal_current(event, payload, self.now))
        self.store.mark_signal_delivered(event["id"], "receipt", self.now)
        self.now += 1
        await self.air.tick()
        await self.air.shutdown()
        self.store.close()
        self.open_worker()
        self.steer_presenter()
        self.air.reconcile_on_boot()
        await self.air.tick()
        self.assertEqual(self.store.current_segment()["id"], line["id"])
        self.assertEqual(self.solo_script_wakes(), [])
        self.assertEqual(self.store.db.execute(
            "SELECT count(*) FROM signals WHERE json_extract(payload_json, '$.voice_segment_id')=? "
            "AND kind=?", (line["id"], SignalKind.BREAK_DUE)).fetchone()[0], 1)

    async def reopen_solo(self, *outputs):
        self.now += 1
        await self.air.shutdown()
        self.store.close()
        self.open_worker()
        self.air.wired_outputs.update(outputs)
        self.store.configure_returns(self.cfg_live.station, self.air.wired_outputs)
        self.air.reconcile_on_boot()
        await self.air.tick()

    async def pump_solo(self, receipt="received"):
        with patch("signal_delivery.deliver", return_value=(receipt, False)) as send:
            await pump_signals_once(self.store, self.root, 8935, "radio", air=self.air)
        return [(call.args[3], call.args[4], bool(call.kwargs.get("retry"))) for call in send.call_args_list
                if (call.kwargs.get("context") or {}).get("voice_segment_id")]

    async def test_solo_followup_waits_for_the_original_cue_after_adding_a_mic(self):
        await self.solo_opening(steer=False)
        (event, _), = self.solo_script_wakes()
        await self.reopen_solo("mic-host-a", "return-host-a")
        self.assertEqual(await self.pump_solo(), [])
        self.assertTrue(self.store.signal_pending(event["id"]))
        self.now += 1
        self.air.wired_outputs.add("cue")
        self.assertEqual(await self.pump_solo(), [("cue", event["id"], False)])

    async def test_solo_followup_expires_without_any_presenter_output(self):
        line = await self.solo_opening(steer=False)
        (event, _), = self.solo_script_wakes()
        await self.reopen_solo()
        self.assertEqual(await self.pump_solo(), [])
        self.assertTrue(self.store.signal_pending(event["id"]))
        self.now = line["ends_at"]
        self.air.wired_outputs.add("cue")
        self.assertEqual(await self.pump_solo(), [])
        self.assertFalse(self.store.signal_pending(event["id"]))

    async def test_solo_followup_retries_on_its_return_without_a_mic(self):
        await self.solo_opening()
        (event, _), = self.solo_script_wakes()
        self.assertEqual(await self.pump_solo(None), [("return-host-a", event["id"], False)])
        await self.reopen_solo("cue", "return-host-a")
        self.now += 1
        self.assertEqual(await self.pump_solo(), [("return-host-a", event["id"], True)])

    async def test_solo_followup_cancel_after_reinstall_restores_the_same_cue(self):
        await self.solo_opening(steer=False)
        (event, _), = self.solo_script_wakes()
        ref = await self.draft(text="다음은 처음 출근하는 길이에요.", track_id=None)
        await self.reopen_solo("cue", "mic-host-a", "return-host-a")
        self.assertEqual(await self.pump_solo(), [])
        await self.call("host-a", "radio_script_cancel", **ref)
        await self.air.tick()
        self.assertEqual(await self.pump_solo(), [("cue", event["id"], False)])

    async def test_solo_followup_never_talks_over_a_guest(self):
        await self.solo_opening(ask_guest="guest-c")
        self.assertTrue(self.store.open_panel_asks(channel="main"))
        self.assertEqual(self.solo_script_wakes(), [])

    async def solo_during_recording(self, *, steer, fail):
        self.now = _kst_ts(14, 59) + 57
        await self.solo_opening(steer=steer, continuous=fail)
        (event, _), = self.solo_script_wakes()
        original = self.voice.synthesize

        async def render(*args, **kwargs):
            self.now += 3.1  # The continuous show crosses the hour during recording.
            with patch("signal_delivery.deliver", return_value=("duplicate", False)) as send:
                await pump_signals_once(self.store, self.root, 8935, "radio", air=self.air)
            self.assertFalse(any(call.args[4] == event["id"] for call in send.call_args_list))
            self.assertTrue(self.store.signal_pending(event["id"]))
            return (None, 0.0) if fail else await original(*args, **kwargs)

        with patch.object(self.voice, "synthesize", render):
            await self.call("host-a", "radio_speak", channel="main", delivery="ad_lib", consent=True,
                            text="양말을 찾아 침대 아래까지 들여다봤어요.", rejected=fail)
        self.now += 1
        with patch("signal_delivery.deliver", return_value=("received", False)) as send:
            await pump_signals_once(self.store, self.root, 8935, "radio", air=self.air)
        sent = [call.args[4] for call in send.call_args_list if call.args[4] == event["id"]]
        self.assertEqual(sent, [event["id"]] if fail else [])
        self.assertFalse(self.store.signal_pending(event["id"]))

    async def test_solo_followup_waits_for_an_ad_lib_in_the_booth(self):
        await self.solo_during_recording(steer=True, fail=False)

    async def test_solo_followup_returns_if_the_ad_lib_fails(self):
        await self.solo_during_recording(steer=False, fail=True)

    async def test_solo_followup_yields_to_shift_closing(self):
        self.now = _kst_ts(23, 59)
        await self.solo_opening()
        self.assertEqual(self.solo_script_wakes(), [])

    async def test_solo_followup_waits_for_a_new_listener_and_never_prepares_the_reply(self):
        self.daily_rotation()
        self.steer_presenter()
        await self.air.tick()
        ref = await self.draft(track_id=None, text="여러분의 아침은 어떤가요?")
        await self.review(EDITOR, **ref, decision="approve")
        await self.air.tick()
        (event, payload), = self.solo_script_wakes()
        self.now += 1
        req = seed_request(self.store,
            channel="main", listener_name="Listener", query_text="첫차", note="야간 근무를 마쳤어요.", now=self.now)
        self.assertFalse(self.air.signal_current(event, payload, self.now))
        self.assertFalse(self.air.return_ready(event, payload, self.now))
        reply = await self.draft(track_id=None, request_id=req["id"], text="마침 두 분 다 같은 버스를 타시겠네요.")
        await self.review(EDITOR, **reply, decision="approve")
        self.assertIsNotNone(await self.next_daily_item())
        self.assertEqual(self.store.get_listener_request(req["id"])["status"], RequestStatus.REPLIED)
        self.assertEqual(self.solo_script_wakes(), [])

    async def test_solo_followup_leaves_the_introduced_recording_next(self):
        self.daily_rotation()
        self.steer_presenter()
        await self.air.tick()
        ref = await self.draft()
        result = await self.review(EDITOR, **ref, decision="approve")
        await self.air.tick()
        self.assertEqual(self.store.current_segment()["id"], result["voice_segment_id"])
        self.assertEqual(self.solo_script_wakes(), [])
        self.assertFalse(self.store.standalone_voice(result["voice_segment_id"]))
        song = await self.next_daily_item()
        self.assertEqual(song["id"], result["track_segment_id"])
        self.assertEqual(self.solo_script_wakes(), [])

    async def test_solo_followup_leaves_the_hosts_bulletin_to_the_newsroom(self):
        key = self.wire_story()
        self.steer_presenter()
        ref = await self.call("host-a", "radio_newsroom", action="resolve", item_id=key,
                              consent=True, air_now=True, verified_source=True, spoken_text="공연장 소식입니다.")
        await self.review(EDITOR, script_id=ref["script_id"], revision=1, decision="approve",
                          verified_source=True, feedback="행사 공지의 장소와 날짜를 대조했습니다.")
        await self.air.tick()
        self.assertTrue(self.air.public_on_air("main")["playing"]["is_newsroom"])
        self.assertEqual(self.solo_script_wakes(), [])

    async def test_solo_followup_rechecks_current_voice_before_delivery(self):
        line = await self.solo_opening()
        (event, payload), = self.solo_script_wakes()
        self.now = line["ends_at"]
        with patch("signal_delivery.deliver", return_value=("receipt", False)) as send:
            await pump_signals_once(self.store, self.root, 8935, "radio", air=self.air)
        self.assertFalse(any(call.args[4] == event["id"] for call in send.call_args_list))
        self.assertFalse(self.store.signal_pending(event["id"]))
        self.assertFalse(self.air.receipt_current(event))

    async def test_solo_followup_sends_only_on_the_presenters_original_return(self):
        await self.solo_opening()
        (event, payload), = self.solo_script_wakes()
        self.air.wired_outputs.remove("return-host-a")
        self.assertIsNone(self.air.return_ready(event, payload, self.now))
        self.air.wired_outputs.add("return-host-a")
        with patch("signal_delivery.deliver", return_value=("receipt", False)) as send:
            await pump_signals_once(self.store, self.root, 8935, "radio", air=self.air)
        dest = [call.args[3] for call in send.call_args_list if call.args[4] == event["id"]]
        self.assertEqual(dest, ["return-host-a"])
        self.assertFalse(self.store.signal_pending(event["id"]))

    async def test_review_retires_an_unsent_request_to_prepare_the_next_script(self):
        other = self.store.upsert_track(track_id="ZYXWVUTSRQP", source=TrackSource.YOUTUBE,
                                        artist="DJ", title="Autumn", seconds=181)
        await self.call("host-a", "radio_play", track_id=other["id"])
        await self.air.tick()
        calls = [json.loads(sig["payload_json"])["reason"] for sig in self.store.due_signals(self.now, limit=50)
                 if sig["kind"] == SignalKind.BREAK_DUE and json.loads(sig["payload_json"])["channel"] == "main"]
        self.assertIn("prepare_script", calls)
        await self.draft()
        self.assertEqual(self.main_wakes(), [])
        self.now += 65
        await self.air.tick()
        self.assertEqual(self.main_wakes(), [])

    async def test_cancelled_review_can_call_the_host_again_during_the_same_song(self):
        self.now = _kst_ts(11, 12)
        for _ in range(16):
            await self.air.tick()
            self.now += 5
        self.assertIn(SignalKind.BREAK_DUE, self.main_wakes())
        ref = await self.draft(text="Queued for review.", track_id=None)
        self.assertEqual(self.main_wakes(), [])
        self.now += 1
        await self.call("host-a", "radio_script_cancel", **ref)
        await self.air.tick()
        self.assertEqual(self.main_wakes(), [SignalKind.BREAK_DUE])

    async def test_abandoned_intro_cancels_queued_receipt_but_keeps_playout_credit(self):
        self.cfg.write_text(STATION.split("  [[channels.shows]]", 1)[0])
        self.cfg_live.reload_strict()
        spoken = await self.draft(track_id=None, text="We will take a short break.")
        aired = await self.review(EDITOR, **spoken, decision="approve")
        self.assertEqual(aired["voice_status"], "playing")
        ref = await self.draft()
        accepted = await self.review(EDITOR, **ref, decision="approve")
        self.assertEqual(accepted["voice_status"], "queued")
        await self.call(None, "radio_control", command="pause")
        self.now += 8 * 86400
        await self.air.tick()
        late = await self.call(None, "radio_scripts", script_id=ref["script_id"])
        self.assertEqual((late["voice_status"], late["track_status"]), ("cancelled", "cancelled"))
        self.assertEqual((late["state"], late["delivery"]["status"]), ("cancelled", "withdrawn"))
        self.assertNotEqual(self.air.scripts._get(spoken["script_id"])["state"], "cancelled")

    async def test_resume_between_file_sweeps_cannot_air_stale_copy_or_call_its_panel(self):
        self.cfg.write_text(STATION.split("  [[channels.shows]]", 1)[0])
        self.cfg_live.reload_strict()
        spoken = await self.draft(track_id=None, text="잠시 쉬고 돌아올게요.")
        await self.review(EDITOR, **spoken, decision="approve")
        expired = await self.draft(ask_guest="guest-c", question="오늘의 곡은 어떤가요?")
        accepted = await self.review(EDITOR, **expired, decision="approve")
        self.assertEqual(accepted["voice_status"], "queued")
        await self.call(None, "radio_control", command="pause")
        self.now += self.store.AUDIO_RETENTION_SECONDS - 10
        await self.air.tick()
        self.assertEqual(self.store.get_segment(accepted["voice_segment_id"])["status"], "queued")
        self.now += 11
        await self.call(None, "radio_control", command="resume")
        item = await self.call(None, "radio_scripts", script_id=expired["script_id"])
        self.assertEqual((item["voice_status"], item["track_status"]), ("cancelled", "cancelled"))
        self.assertEqual(item["cancellation_reason"], "queue_expired")
        self.assertEqual(item["delivery"]["status"], "withdrawn")
        self.assertIsNone(self.store.get_segment(item["voice_segment_id"])["ends_at"])
        self.assertFalse(self.store.open_panel_asks(channel="main"))
        self.assertFalse(any(s["kind"] == SignalKind.PANEL_ASK for s in self.store.due_signals(self.now)))

    async def queue_live_question(self):
        self.cfg.write_text(MULTI_CHANNEL_TOML.split("  [[channels.shows]]", 1)[0])
        self.cfg_live.reload_strict()
        await self.call("host-a", "radio_speak", text="다음 코너입니다.", consent=True)
        question = await self.call("host-a", "radio_speak", **self.speech,
                                   ask_guest="guest-c", question="연주에서 무엇이 들렸나요?")
        sid = question["voice_segment"]["id"]
        tid = question["track_segment"]["id"]
        ask = question["panel_ask"]["ask_id"]
        return sid, tid, ask

    async def test_resume_waiting_for_the_clock_does_not_air_an_expired_question(self):
        sid, tid, ask = await self.queue_live_question()
        await self.call(None, "radio_control", command="pause")
        self.now += self.store.AUDIO_RETENTION_SECONDS
        async with self.air._tick_lock:
            resuming = asyncio.create_task(self.call(None, "radio_control", command="resume"))
            await asyncio.sleep(0)
            self.assertFalse(resuming.done())
            self.now += 1
        await resuming
        self.assertEqual(self.store.get_panel_ask(ask)["state"], "withdrawn")
        for part in (sid, tid):
            self.assertEqual(self.store.get_segment(part)["status"], "cancelled")
            self.assertIsNone(self.store.get_segment(part)["started_at"])

    async def test_retiring_another_channel_can_cross_the_playout_deadline(self):
        sid, _, ask = await self.queue_live_question()
        self.now += self.store.AUDIO_RETENTION_SECONDS

        async def pending_audio():
            try:
                await asyncio.Event().wait()
            finally:
                self.now += 1

        self.air._buffer("removed").pending = asyncio.create_task(pending_audio())
        await asyncio.sleep(0)
        fresh = await self.call("host-a", "radio_speak", channel="main", text="새 소식입니다.", consent=True)
        self.assertEqual(self.store.get_segment(fresh["voice_segment"]["id"])["status"], "playing")
        self.assertIsNone(self.store.get_segment(sid)["started_at"])
        self.assertEqual(self.store.get_panel_ask(ask)["state"], "withdrawn")

    async def test_boot_withdraws_a_legacy_unplayed_question_before_it_can_time_out(self):
        sid, tid, ask = await self.queue_live_question()
        await self.call(None, "radio_control", command="pause")
        self.now += self.store.AUDIO_RETENTION_SECONDS + 1
        # The older booth retired the sound but left its invitation open.
        self.store.db.execute("UPDATE segments SET status='cancelled' WHERE id IN (?,?)", (sid, tid))
        self.assertEqual(self.store.get_panel_ask(ask)["state"], "open")
        self.open_worker()
        self.air.reconcile_on_boot()
        await self.call(None, "radio_control", command="resume")
        invitation = self.store.get_panel_ask(ask)
        self.assertEqual((invitation["state"], invitation["decline_reason"]), ("withdrawn", "queue_expired"))
        self.assertFalse(any(json.loads(s["payload_json"]).get("panel_missed", {}).get("ask_id") == ask
                             for s in self.store.due_signals(self.now)))

    async def test_stale_live_question_releases_only_its_own_guest_and_track(self):
        sid, tid, ask = await self.queue_live_question()
        # A pre-upgrade booth may have inserted the song slightly later.
        self.store.db.execute("UPDATE segments SET created_at=created_at+2 WHERE id=?", (tid,))
        sent, pending, other = [
            self.store.enqueue_signal(binding="panel-guest-c", kind=SignalKind.PANEL_ASK,
                                      payload={"channel": "main", "ask_id": target},
                                      dedup_key=key, now=self.now)
            for key, target in (("sent", ask), ("waiting", ask), ("other", "newer"))
        ]
        self.store.mark_signal_delivered(sent, "accepted", self.now)
        await self.call(None, "radio_control", command="pause")
        self.now += self.store.AUDIO_RETENTION_SECONDS - 10
        await self.air.tick()
        self.now += 11
        # A separate, recent announcement survives the expiry of the question.
        fresh = self.store.enqueue_segment(kind=SegmentKind.SPOT, channel="main", duration=8, now=self.now)
        await self.air.tick()
        self.assertEqual(self.store.get_panel_ask(ask)["state"], "withdrawn")
        for seg_id in (sid, tid):
            self.assertEqual(self.store.get_segment(seg_id)["status"], "cancelled")
            self.assertIsNone(self.store.get_segment(seg_id)["started_at"])
        self.assertEqual(self.store.get_segment(fresh["id"])["status"], "queued")
        signals = {r["id"]: (r["receipt_id"], r["terminal_error"])
                   for r in self.store.db.execute("SELECT * FROM signals")}
        self.assertEqual(signals[sent], ("accepted", None))
        self.assertEqual(signals[pending], (None, "panel_withdrawn"))
        self.assertEqual(signals[other], (None, None))

    async def test_script_dispatch_racing_the_clock_expires_only_the_unplayed_receipt(self):
        self.cfg.write_text(STATION.split("  [[channels.shows]]", 1)[0])
        self.cfg_live.reload_strict()
        first = await self.draft(track_id=None, text="광고 듣고 돌아올게요.")
        await self.review(EDITOR, **first, decision="approve")
        ref = await self.draft()
        await self.review(EDITOR, **ref, decision="approve")
        self.now += self.store.AUDIO_RETENTION_SECONDS + 1
        with patch("signal_delivery.deliver", return_value=("receipt", False)) as send:
            for _ in range(2):
                await pump_signals_once(self.store, self.root, 8935, "radio", air=self.air)
        sent = [call.kwargs["script_ref"]["script_id"] for call in send.call_args_list
                if call.args[5] == SignalKind.SCRIPT_QUEUED]
        self.assertEqual(sent, [first["script_id"]])
        item = await self.call(None, "radio_scripts", script_id=ref["script_id"])
        self.assertEqual(item["delivery"]["status"], "withdrawn")

    async def test_legacy_cancelled_voice_keeps_its_expired_queue_notice_off_the_wire(self):
        self.cfg.write_text(STATION.split("  [[channels.shows]]", 1)[0])
        self.cfg_live.reload_strict()
        first = await self.draft(track_id=None, text="다음 순서를 소개할게요.")
        await self.review(EDITOR, **first, decision="approve")
        ref = await self.draft()
        item = await self.review(EDITOR, **ref, decision="approve")
        self.store.db.execute("UPDATE segments SET status='cancelled' WHERE status='queued'")
        self.now += self.store.AUDIO_RETENTION_SECONDS + 1
        await self.air.shutdown()
        self.open_worker()
        self.air.reconcile_on_boot()
        state = await self.call(None, "radio_scripts", script_id=item["script_id"])
        self.assertEqual(state["cancellation_reason"], "queue_expired")
        self.assertEqual(state["delivery"]["status"], "withdrawn")

    async def queued_guest_reply(self):
        self.cfg.write_text(MULTI_CHANNEL_TOML.split("  [[channels.shows]]", 1)[0])
        self.cfg_live.reload_strict()
        self.air.wired_outputs.add("mic-host-a")
        q = await self.call("host-a", "radio_speak", **self.speech, ask_guest="guest-c")
        ask_id = q["panel_ask"]["ask_id"]
        self.now += 8
        await self.air.tick()
        self.assertEqual(self.store.current_segment()["kind"], SegmentKind.TRACK)
        reply = await self.call("guest-c", "radio_panel_reply", ask_id=ask_id, decision="accept",
                                text="저는 베이스 소리가 좋아요.", consent=True)
        rid = reply["segment"]["id"]
        self.assertEqual(self.store.get_segment(rid)["status"], "queued")
        return rid, ask_id

    async def test_unplayed_panel_reply_expires_even_if_dispatch_runs_before_the_clock(self):
        rid, ask = await self.queued_guest_reply()
        self.now += self.store.AUDIO_RETENTION_SECONDS + 1
        with patch("signal_delivery.deliver", return_value=("receipt", False)) as send:
            await pump_signals_once(self.store, self.root, 8935, "radio", air=self.air)
        self.assertNotIn(SignalKind.PANEL_REPLY, [c.args[5] for c in send.call_args_list])
        self.assertEqual(self.store.get_segment(rid)["status"], "cancelled")
        self.assertEqual(self.store.get_panel_ask(ask)["state"], "answered")

    async def test_legacy_expired_panel_reply_cannot_wake_the_host_after_restart(self):
        rid, ask = await self.queued_guest_reply()
        self.now += self.store.AUDIO_RETENTION_SECONDS + 1
        # An old worker retired the audio but left the outgoing answer queued.
        self.store.db.execute("UPDATE segments SET status='cancelled' WHERE id=?", (rid,))
        await self.air.shutdown()
        self.open_worker()
        self.air.wired_outputs.add("mic-host-a")
        with patch("signal_delivery.deliver", return_value=("receipt", False)) as send:
            await pump_signals_once(self.store, self.root, 8935, "radio", air=self.air)
        self.assertNotIn(SignalKind.PANEL_REPLY, [c.args[5] for c in send.call_args_list])
        self.assertEqual(self.store.get_panel_ask(ask)["reply_segment_id"], rid)

    async def test_withdrawal_can_wake_an_idle_host_in_the_same_minute(self):
        self.cfg.write_text(STATION.replace("[station]", "[station]\nauto_dj_enabled = false", 1))
        await self.air.tick()
        self.assertIn(SignalKind.BREAK_DUE, self.main_wakes())
        ref = await self.draft()
        self.assertEqual(self.main_wakes(), [])
        self.now += 2
        await self.call("host-a", "radio_script_cancel", **ref)
        await self.air.tick()
        self.assertEqual(self.main_wakes(), [SignalKind.BREAK_DUE])
        await self.air.shutdown()
        self.open_worker()
        self.air.reconcile_on_boot()
        await self.air.tick()
        self.assertEqual(self.main_wakes(), [SignalKind.BREAK_DUE])

    async def test_review_does_not_summon_a_substitute_or_delay_station_music(self):
        await self.draft(text="Good evening.", track_id=None)
        await self.advance_failover()
        playing = self.store.current_segment("main")
        self.assertEqual((playing["speaker"], playing["track_id"]), ("station", self.track["id"]))
        self.assertEqual(self.main_wakes(), [])
        self.assertFalse(self.store.open_standby_offers(channel="main"))

    async def test_retained_before_auto_dj_start_calls_once_across_the_boundary(self):
        ref = await self.draft(text="The next break.", track_id=None)
        await self.air.tick()
        self.retain_review(ref)
        self.now += self.cfg_live.station.idle_spot_delay_seconds
        await self.air.tick()
        playing = self.store.current_segment("main")
        wake = self.host_call()
        payload = json.loads(wake["payload_json"])
        self.assertEqual((payload["reason"], payload["track_segment_id"]), ("prepare_script", playing["id"]))
        self.store.mark_signal_delivered(wake["id"], "received", self.now)
        self.now += 1
        await self.air.tick()
        self.assertEqual(self.main_wakes(), [])

    async def test_retained_review_releases_one_track_cue_for_auto_dj_after_restart(self):
        ref = await self.draft(text="The next break.", track_id=None)
        await self.air.tick()
        self.now += self.cfg_live.station.idle_spot_delay_seconds
        await self.air.tick()
        playing = self.store.current_segment("main")
        self.assertEqual(playing["track_id"], self.track["id"])
        self.assertEqual(self.main_wakes(), [])
        self.retain_review(ref)
        await self.air.shutdown()
        self.open_worker()
        self.air.reconcile_on_boot()
        await self.air.tick()
        payload = json.loads(self.host_call()["payload_json"])
        self.assertEqual((payload["reason"], payload["track_segment_id"]), ("prepare_script", playing["id"]))
        self.now += self.cfg_live.station.standby_failover_seconds
        await self.air.tick()
        self.assertEqual(len(self.store.open_standby_offers(channel="main", active_at=self.now)), 1)

    def break_calls(self):
        """Every microphone call made for this channel, sent or not."""
        return [json.loads(row["payload_json"]) for row in self.store.db.execute(
            "SELECT payload_json FROM signals WHERE kind IN (?, ?) ORDER BY rowid",
            (SignalKind.BREAK_DUE, SignalKind.BREAK_REMINDER))
            if json.loads(row["payload_json"])["channel"] == "main"]

    async def play_out(self, segment):
        """Tick through the rest of a segment and return what the station airs next."""
        while self.now < segment["ends_at"]:
            await self.air.tick()
            self.now = min(self.now + 5, segment["ends_at"])
        await self.air.tick()
        return self.store.current_segment("main")

    async def draft_during_auto_dj(self):
        self.store.upsert_track(track_id="ZYXWVUTSRQP", source=TrackSource.YOUTUBE,
                                artist="DJ", title="Autumn", seconds=181)
        await self.air.tick()
        self.now += self.cfg_live.station.idle_spot_delay_seconds
        await self.air.tick()
        playing = self.store.current_segment("main")
        self.assertTrue(playing["is_fill"])
        self.now += 5
        ref = await self.draft(text="The next break.", track_id=None)
        return ref, playing, len(self.break_calls())

    async def test_a_patch_question_does_not_cover_silence(self):
        self.cfg.write_text(STATION.replace("[station]", "[station]\nauto_dj_enabled = false", 1))
        self.cfg_live.reload_strict()
        self.air.scripts.presenter_review = PresenterReview.PATCH
        self.air.wired_outputs.add("mic-host-a")
        ref = await self.draft(text="Good evening.", track_id=None)
        self.assertIsNone(self.event(ref))
        await self.air.tick()
        self.assertIsNone(self.store.current_segment("main"))
        self.assertEqual(self.main_wakes(), [SignalKind.BREAK_DUE])

    async def test_patch_wait_ends_with_the_song_playing_at_submission(self):
        self.air.scripts.presenter_review = PresenterReview.PATCH
        ref, playing, before = await self.draft_during_auto_dj()
        self.assertIsNone(self.event(ref))
        following = await self.play_out(playing)
        self.now += 1
        await self.air.tick()
        self.assertNotEqual(following["id"], playing["id"])
        self.assertEqual([c.get("track_segment_id") for c in self.break_calls()[before:]], [following["id"]])

    async def test_station_song_on_air_at_submission_covers_the_review(self):
        ref, playing, before = await self.draft_during_auto_dj()
        self.retain_review(ref)
        following = await self.play_out(playing)
        self.assertNotEqual(following["id"], playing["id"])
        self.assertNotIn(playing["id"], [c.get("track_segment_id") for c in self.break_calls()[before:]])
        # The editor has had the whole song. The next one can call the host.
        self.now += 1
        await self.air.tick()
        self.assertEqual([c.get("track_segment_id") for c in self.break_calls()[before:]], [following["id"]])

    async def test_song_on_air_at_a_rewrite_request_covers_the_rewrite(self):
        ref, playing, before = await self.draft_during_auto_dj()
        await self.review(EDITOR, **ref, decision="revise", feedback=NOTE)
        following = await self.play_out(playing)
        self.assertNotIn(playing["id"], [c.get("track_segment_id") for c in self.break_calls()[before:]])
        self.now += 1
        await self.air.tick()
        self.assertEqual([c.get("track_segment_id") for c in self.break_calls()[before:]], [following["id"]])

    async def test_withdrawing_a_rewrite_calls_the_host_during_the_same_song(self):
        ref, playing, before = await self.draft_during_auto_dj()
        await self.review(EDITOR, **ref, decision="revise", feedback=NOTE)
        await self.air.tick()
        self.assertEqual(self.break_calls()[before:], [])
        self.now += 1
        await self.call("host-a", "radio_script_cancel", **ref)
        await self.air.tick()
        self.assertEqual([c["track_segment_id"] for c in self.break_calls()[before:]], [playing["id"]])

    async def test_undelivered_rewrite_request_calls_the_host_during_the_same_song(self):
        ref, playing, before = await self.draft_during_auto_dj()
        await self.review(EDITOR, **ref, decision="revise", feedback=NOTE)
        notice, = [s for s in self.store.due_signals(self.now, limit=50) if s["kind"] == SignalKind.SCRIPT_CHANGES]
        self.store.fail_signal(notice["id"], self.now)
        await self.air.tick()
        self.assertEqual([c["track_segment_id"] for c in self.break_calls()[before:]], [playing["id"]])

    async def test_station_credit_alone_cannot_turn_a_selected_song_into_auto_dj(self):
        ref = await self.draft(text="The next break.", track_id=None)
        track = self.store.enqueue_segment(kind=SegmentKind.TRACK, speaker="station", duration=181,
                                           track_id=self.track["id"], now=self.now)
        self.store.start_segment(track["id"], self.now)
        self.retain_review(ref)
        await self.air.shutdown()
        self.store.db.execute("ALTER TABLE segments DROP COLUMN standby_fill")
        self.open_worker()
        self.air.reconcile_on_boot()
        await self.air.tick()
        self.assertEqual(self.store.current_segment("main")["id"], track["id"])
        self.assertEqual(self.main_wakes(), [])

    async def pending_during_station_music(self):
        from station_breaks import Rotation, StationBreaks, StationClip

        clip = StationClip("Music", "Original", "station-original.mp3", 37, 6)
        notice = StationClip("Notice", "ID", "station-id.mp3", 5, None, Rotation("promo", channels=("other",)))
        for item in (notice, clip):
            (self.store.audio_dir / item.filename).write_bytes(b"ID3EXAMPLE")
        self.air.breaks = StationBreaks(self.store.audio_dir, [notice, clip])
        ref = await self.draft()
        await self.air.tick()
        self.assertEqual(self.main_wakes(), [])
        playing = self.store.current_segment("main")
        self.assertEqual(playing["audio_file"], clip.filename)
        self.now += 1
        return ref, playing["id"]

    def host_call(self):
        wake, = [s for s in self.store.due_signals(self.now, limit=50)
                 if s["kind"] == SignalKind.BREAK_DUE and json.loads(s["payload_json"])["channel"] == "main"]
        return wake

    async def start_unanswered_fill(self, *, reminder=60):
        self.cfg.write_text(STATION.replace("[station]", f"[station]\nbreak_reminder_seconds = {reminder}"))
        self.cfg_live.reload_strict()
        self.air.wired_outputs.update({"mic-host-a", "return-host-a"})
        self.store.configure_returns(self.cfg_live.station, self.air.wired_outputs)
        ref, _ = await self.pending_during_station_music()
        for sig in self.store.due_signals(self.now):
            if sig["kind"] == SignalKind.SHIFT_START:
                self.store.mark_signal_delivered(sig["id"], "webhook:opening", self.now)
        self.fill_ref = ref
        _, self.fill_delivery = self.retain_review(ref)
        await self.air.tick()
        call = self.host_call()
        self.assertEqual((call["binding"], call["return_binding"]), ("mic-host-a", None))
        return call

    async def next_station_clip(self):
        self.now = self.store.current_segment("main")["ends_at"]
        await self.air.tick()
        return [s for s in self.store.due_signals(self.now, limit=50)
                if s["kind"] == SignalKind.BREAK_REMINDER and json.loads(s["payload_json"])["channel"] == "main"]

    async def test_unanswered_station_fill_reminds_once_on_the_presenter_return_route(self):
        call = await self.start_unanswered_fill()
        # The receipt can lag the initial call. The second boundary is 73s
        # after creating the call but only 53s after it reached Patchbay.
        self.now += 20
        self.store.mark_signal_delivered(call["id"], "webhook:received", self.now)
        self.assertEqual(await self.next_station_clip(), [])
        self.assertEqual(await self.next_station_clip(), [])
        reminder, = await self.next_station_clip()
        self.assertEqual(reminder["return_binding"], "return-host-a")
        self.assertEqual(json.loads(reminder["payload_json"])["reason"], "station_fill")
        clip = self.store.current_segment("main")
        # One poll can dispatch other channels too. A receipt names its
        # actual reservation, independently of completion order.
        sent = []

        async def receive(data):
            message = json.loads(data)
            sent.append(message)
            receipt = event_id(message["installation"], message["binding"], message["delivery_id"])
            return json.dumps({"outcome": "arrived", "event_id": receipt}).encode(), b""

        send = AsyncMock(returncode=0)
        send.communicate.side_effect = receive
        with patch("patchbay_signal.asyncio.create_subprocess_exec", return_value=send) as request:
            await pump_signals_once(self.store, self.root, 8935, "radio", air=self.air)
        for launch in request.await_args_list:
            self.assertEqual(launch.args, ("masc-addon-worker", "radio-signal"))
        message, = [one for one in sent if one["delivery_id"] == reminder["id"]]
        self.assertEqual((message["installation"], message["binding"]), ("radio", "return-host-a"))
        self.assertEqual(message["kind"], SignalKind.BREAK_REMINDER)
        self.assertEqual(message["payload"], json.loads(reminder["payload_json"]))
        self.assertFalse(self.store.signal_pending(reminder["id"]))
        self.assertEqual(self.store.current_segment("main")["id"], clip["id"])
        for _ in range(5):
            self.assertEqual(await self.next_station_clip(), [])
            self.assertNotIn(SignalKind.BREAK_DUE, self.main_wakes())

    async def sent_fill_reminder(self, *, use_return=True):
        call = await self.start_unanswered_fill(reminder=20)
        if not use_return:
            self.air.wired_outputs.remove("return-host-a")
            self.store.configure_returns(self.cfg_live.station, self.air.wired_outputs)
        self.store.mark_signal_delivered(call["id"], "webhook:first", self.now)
        reminder, = await self.next_station_clip()
        self.store.mark_signal_delivered(reminder["id"], "webhook:second", self.now)
        self.now += 1

    async def assert_no_more_presenter_calls(self):
        for _ in range(3):
            self.assertNotIn(SignalKind.BREAK_DUE, self.main_wakes())
            self.assertNotIn(SignalKind.BREAK_REMINDER, self.main_wakes())
            await self.next_station_clip()

    async def test_uncovered_after_an_editor_bulletin_returns_to_the_host(self):
        await self.bulletin_return()

    async def test_uncovered_after_an_editor_bulletin_restart_keeps_the_first_deadline(self):
        await self.bulletin_return(restart=True)

    async def test_uncovered_after_an_editor_bulletin_tick_preserves_the_wait(self):
        await self.bulletin_return(middle=True)

    async def test_uncovered_after_an_editor_bulletin_finished_offline(self):
        await self.bulletin_return(restart=True, boundary=True)

    async def bulletin_return(self, *, restart=False, boundary=False, middle=False):
        track, when = await self.before_song_end(timed=False)
        self.now = track["ends_at"] - 20
        desk = await self.call(None, "radio_newsroom", action="submit", channel="main", kind="bulletin",
                               body="Fresh observations from the weather desk.", title="Weather", consent=True,
                               air_now=True)
        self.now = track["ends_at"]
        await self.air.tick()
        self.assertEqual(self.store.current_segment("main")["id"], desk["segment"]["id"])
        self.assertNotIn(SignalKind.BREAK_DUE, self.main_wakes())
        ends = self.store.current_segment("main")["ends_at"]
        self.now = ends if boundary else self.now + 1
        if restart:
            await self.restart_filling(self.air.wired_outputs)
        elif middle:
            await self.air.tick()
        if not boundary:
            self.now = ends
            await self.air.tick()
        follow = self.host_call()
        data = json.loads(follow["payload_json"])
        self.assertEqual(data["segment_id"], self.store.current_segment("main")["id"])
        self.assertEqual(self.air._host_silent_since["main"][2], when)
        await self.deliver_return_call(follow)
        await self.restart_filling(self.air.wired_outputs)
        self.assertNotIn(SignalKind.BREAK_DUE, self.main_wakes())
        self.assertEqual(self.air._host_silent_since["main"][2], when)
        self.assertEqual(self.air._pending_wake_at[("main", "host-a")][1], when)
        await self.check_relief_deadline(when)

    async def check_relief_deadline(self, since):
        self.now = since + self.cfg_live.station.standby_failover_seconds
        await self.air.tick()
        relief, = self.store.open_standby_offers(channel="main")
        self.assertEqual(relief["primary_host"], "host-a")

    async def deliver_return_call(self, signal):
        with patch("signal_delivery.deliver", return_value=("webhook:back", False)) as send:
            await deliver_signal(self.air, self.root, 8935, "radio", signal)
        send.assert_awaited_once()
        self.assertEqual(send.call_args.args[3:6], ("mic-host-a", signal["id"], SignalKind.BREAK_DUE))
        self.assertFalse(self.store.signal_pending(signal["id"]))

    async def test_uncovered_after_song_still_reaches_the_primary_mic(self):
        await self.uncovered_song_return(timed=False)

    async def test_uncovered_after_song_waits_for_a_booked_spot_to_finish(self):
        await self.uncovered_song_return(timed=True)

    async def test_uncovered_after_song_restart_during_the_song(self):
        await self.uncovered_song_return(timed=True, restart="song")

    async def test_a_wait_on_the_current_song_does_not_belong_to_another_call(self):
        track, since = await self.before_song_end(timed=False)
        self.now = track["ends_at"] - 20
        self.store.save_mic_wait("main", "other-call", track["id"], since)
        await self.air.shutdown()
        self.open_worker()
        self.air.reconcile_on_boot()
        self.assertNotIn("main", self.air._host_silent_since)
        self.assertIsNone(self.store.get_meta("mic_wait:main"))

    async def test_uncovered_after_song_restart_during_the_spot(self):
        await self.uncovered_song_return(timed=True, restart="spot")

    async def test_uncovered_after_song_ended_at_boot(self):
        await self.uncovered_song_return(timed=False, restart="boundary")

    async def test_uncovered_after_song_and_spot_ended_at_boot(self):
        await self.uncovered_song_return(timed=True, restart="after-spot")

    async def test_pause_releases_a_pre_break_wait_even_if_the_same_song_resumes(self):
        track, since = await self.before_song_end(timed=False)
        self.now = track["ends_at"] - 20
        await self.call(None, "radio_control", command="pause")
        await self.restart_filling(self.air.wired_outputs)
        await self.call(None, "radio_control", command="resume")
        self.assertEqual(self.store.current_segment("main")["id"], track["id"])
        self.assertEqual(self.air._host_silent_since["main"][2], self.now)
        self.now = since + self.cfg_live.station.standby_failover_seconds
        await self.air.tick()
        self.assertFalse(self.store.open_standby_offers(channel="main"))

    async def test_submission_releases_a_pre_break_wait_across_restart(self):
        track, since = await self.before_song_end(timed=True)
        self.now = track["ends_at"] - 20
        await self.draft(track_id=None, text="Get ready for another set.")
        await self.restart_filling(self.air.wired_outputs)
        self.assertNotIn("main", self.air._host_silent_since)
        self.now = since + self.cfg_live.station.standby_failover_seconds
        await self.air.tick()
        self.assertFalse(self.store.open_standby_offers(channel="main"))

    async def test_ready_script_prevents_a_pre_break_recall_at_boot(self):
        track, _ = await self.before_song_end(timed=False)
        self.now = track["ends_at"] - 20
        ref = await self.draft(track_id=None, text="Thank you for listening.")
        queued = await self.review(EDITOR, decision="approve", **ref)
        self.now = track["ends_at"]
        await self.restart_filling(self.air.wired_outputs)
        self.assertEqual(self.store.current_segment("main")["id"], queued["voice_segment_id"])
        # The old song's pre-break call is over. Only the new spoken
        # segment may ask for preparation, without starting a relief clock.
        self.assertEqual(self.main_wakes(), [SignalKind.BREAK_DUE])
        (_, payload), = self.solo_script_wakes()
        self.assertEqual(payload["reason"], "prepare_script")
        self.assertEqual(payload["voice_segment_id"], queued["voice_segment_id"])
        self.assertNotIn("track_segment_id", payload)
        self.assertNotIn("main", self.air._host_silent_since)
        self.assertFalse(self.store.open_standby_offers(channel="main"))

    async def test_dismissing_the_hosts_unheard_bulletin_preserves_the_pre_break_deadline(self):
        track, since = await self.before_song_end(timed=False)
        self.now = track["ends_at"] - 20
        item = await self.call(None, "radio_newsroom", action="submit", channel="main", kind="bulletin",
                               title="새 소식", body="잠시 후 만나요.")
        key = item["item"]["id"]
        ref = await self.call("host-a", "radio_newsroom", action="resolve", item_id=key,
                              air_now=True, consent=True, delivery="scripted")
        approved = await self.review(EDITOR, script_id=ref["script_id"], revision=1, decision="approve")
        self.assertEqual(approved["voice_status"], "queued")
        self.now += 1
        await self.restart_filling(self.air.wired_outputs)
        self.assertNotIn(SignalKind.BREAK_DUE, self.main_wakes())
        await self.call(None, "radio_newsroom", action="resolve", item_id=key, status="dismissed")
        self.now += 1
        await self.air.tick()
        self.assertEqual(self.air._host_silent_since["main"][2], since)
        await self.check_relief_deadline(since)

    async def before_song_end(self, *, timed):
        self.now = _kst_ts(10, 12)
        self.air.wired_outputs.update({"mic-host-a", "return-host-a"})
        self.store.configure_returns(self.cfg_live.station, self.air.wired_outputs)
        await self.call("host-a", "radio_speak", **self.speech, delivery="ad_lib")
        self.now = self.store.current_segment("main")["ends_at"]
        await self.air.tick()
        track = self.store.current_segment("main")
        self.assertEqual(track["kind"], SegmentKind.TRACK)
        clips = [StationClip("Notice", "Station", "station-notice.mp3", 12, None),
                 StationClip("Theme", "Short music", "station-theme.mp3", 10, 2, Rotation("original"))]
        if timed:
            clips.append(StationClip("Booked", "Ad", "station-ad.mp3", 10, None, Rotation("ad", minute=15)))
        for c in clips:
            (self.store.audio_dir / c.filename).write_bytes(b"ID3TEST")
        self.air.breaks = StationBreaks(self.store.audio_dir, clips)
        for sig in self.store.due_signals(self.now, limit=50):
            self.store.mark_signal_delivered(sig["id"], "webhook:prepare", self.now)
        self.now = track["ends_at"] - 75
        await self.air.tick()
        for sig in self.store.due_signals(self.now, limit=50):
            self.store.mark_signal_delivered(sig["id"], "webhook:early", self.now)
        return track, self.air._host_silent_since["main"][2]

    async def uncovered_song_return(self, *, timed, restart=None):
        track, since = await self.before_song_end(timed=timed)
        if restart == "song":
            self.now = track["ends_at"] - 20
            await self.restart_filling(self.air.wired_outputs)
        self.now = track["ends_at"]
        if restart == "boundary":
            await self.restart_filling(self.air.wired_outputs)
        else:
            await self.air.tick()
        if timed:
            self.assertEqual(self.store.current_segment("main")["title"], "Booked")
            self.assertNotIn(SignalKind.BREAK_DUE, self.main_wakes())
            if restart == "spot":
                self.now += 5
                await self.restart_filling(self.air.wired_outputs)
            self.now = self.store.current_segment("main")["ends_at"]
            if restart == "after-spot":
                await self.restart_filling(self.air.wired_outputs)
            else:
                await self.air.tick()
        due = self.host_call()
        self.assertEqual(due["binding"], "mic-host-a")
        self.assertEqual(json.loads(due["payload_json"])["reason"], "station_fill")
        self.assertEqual(self.air._host_silent_since["main"][2], since)
        await self.deliver_return_call(due)
        await self.restart_filling(self.air.wired_outputs)
        self.assertEqual(self.air._host_silent_since["main"][2], since)
        await self.check_relief_deadline(since)
        await self.next_station_clip()
        self.assertNotIn(SignalKind.BREAK_DUE, self.main_wakes())

    async def test_worker_restart_keeps_the_same_fill_call_and_reminder(self):
        await self.sent_fill_reminder()
        await self.restart_filling(self.air.wired_outputs)
        await self.assert_no_more_presenter_calls()

    async def remaining_standby_offer(self, *, use_return=True):
        self.now = _kst_ts(10, 12)  # Both relief presenters are off duty.
        await self.sent_fill_reminder(use_return=use_return)
        self.now += self.cfg_live.station.standby_failover_seconds
        await self.air.tick()
        first, = self.store.open_standby_offers(channel="main")
        await self.call(first["relief_host"], "radio_standby_reply", offer_id=first["id"],
                        decision="decline", reason="Private reason")
        self.assertEqual(await self.next_station_clip(), [])
        second, = self.store.open_standby_offers(channel="main")
        self.assertNotEqual(first["relief_host"], second["relief_host"])
        return second

    async def unfilled_standby_return(self, last=None):
        if last is None:
            last = await self.remaining_standby_offer()
        self.now = last["expires_at"]
        await self.air.tick()
        self.assertEqual(self.store.get_standby_offer(last["id"])["state"], "expired")
        reminder, = [s for s in self.store.due_signals(self.now, limit=50)
                     if s["kind"] == SignalKind.BREAK_REMINDER
                     and json.loads(s["payload_json"])["channel"] == "main"]
        return reminder

    async def relief_while_other_channel_is_live(self, *, main_end: int):
        self.now = _kst_ts(16, 12)
        schedule = STATION.replace("end_hour = 24", f"end_hour = {main_end}")
        with patch(__name__ + ".STATION", schedule):
            await self.sent_fill_reminder()
        self.now += self.cfg_live.station.standby_failover_seconds
        await self.air.tick()
        guest, = self.store.open_standby_offers(channel="main")
        self.assertEqual(guest["relief_host"], "guest-c")
        return guest

    async def test_unfilled_standby_does_not_wait_for_a_presenter_on_duty_until_handover(self):
        last = await self.relief_while_other_channel_is_live(main_end=18)
        outcome = await self.unfilled_standby_return(last)
        self.assertEqual(outcome["return_binding"], "return-host-a")
        self.assertTrue(json.loads(outcome["payload_json"])["standby_unfilled"])
        self.assertNotIn("host-b", outcome["payload_json"])
        self.assertNotIn("guest-c", outcome["payload_json"])
        self.store.mark_signal_delivered(outcome["id"], "webhook:outcome", self.now)
        await self.restart_filling(self.air.wired_outputs)
        await self.assert_no_more_presenter_calls()

    async def test_unfilled_standby_does_not_count_a_shorter_duty_as_a_refusal(self):
        guest = await self.relief_while_other_channel_is_live(main_end=24)
        self.now = guest["expires_at"]
        await self.air.tick()
        await self.assert_no_more_presenter_calls()
        self.now = _kst_ts(18, 0)
        await self.air.tick()
        next_guest, = self.store.open_standby_offers(channel="main")
        self.assertEqual(next_guest["relief_host"], "host-b")

    async def test_unfilled_standby_rechecks_the_other_show_on_return(self):
        last = await self.relief_while_other_channel_is_live(main_end=18)
        outcome = await self.unfilled_standby_return(last)
        self.cfg.write_text(self.cfg.read_text().replace('id = "cinema"', 'id = "cinema"\nenabled = false'))
        self.cfg_live.reload_strict()
        with patch("signal_delivery.deliver") as send:
            await deliver_signal(self.air, self.root, 8935, "radio", outcome)
        send.assert_not_called()
        self.assertTrue(self.store.signal_pending(outcome["id"]))
        self.now += 1
        await self.air.tick()
        next_guest, = self.store.open_standby_offers(channel="main")
        self.assertEqual(next_guest["relief_host"], "host-b")

    async def test_consecutive_duty_elsewhere_counts_until_handover(self):
        split = STATION.replace('  end_hour = 18', '''  end_hour = 17
  title = "Film talk"
  host = "host-b"

  [[channels.shows]]
  start_hour = 17
  end_hour = 18''')
        with patch(__name__ + ".STATION", split):
            last = await self.relief_while_other_channel_is_live(main_end=18)
        await self.unfilled_standby_return(last)

    async def test_later_booking_does_not_backdate_the_presenters_absence(self):
        schedule = STATION.replace("end_hour = 24", "end_hour = 18")
        with patch(__name__ + ".STATION", schedule.replace('id = "cinema"', 'id = "cinema"\nenabled = false')):
            await self.sent_fill_reminder()
        self.cfg.write_text(self.cfg.read_text().replace("enabled = false", "enabled = true"))
        self.cfg_live.reload_strict()
        self.store.upsert_shift(channel="cinema", slot_start=int(_kst_ts(16, 0)), slot_end=int(_kst_ts(18, 0)),
                                show_title="Afternoon Cinema", host="host-b", now=self.now)
        self.now += self.cfg_live.station.standby_failover_seconds
        await self.air.tick()
        guest, = self.store.open_standby_offers(channel="main")
        self.assertEqual(guest["relief_host"], "guest-c")
        self.now = guest["expires_at"]
        await self.air.tick()
        await self.assert_no_more_presenter_calls()

    async def queue_news(self, speaker=None):
        await self.call(speaker, "radio_newsroom", action="submit", kind="bulletin", channel="main",
                        title="주말 극장", body="새 영화가 개봉했습니다.", consent=True, air_now=True,
                        delivery="ad_lib")

    async def test_completed_cover_then_another_channel_still_counts_through_handover(self):
        split = STATION.replace('  end_hour = 18', '  end_hour = 17')
        schedule = split.replace('  host = "host-b"', '  host = "guest-c"') + """
[[channels]]
id = "evening"
name = "After work"
frequency = "FM 98.7"
  [[channels.shows]]
  start_hour = 17
  end_hour = 18
  title = "Evening"
  host = "host-b"
"""
        start, handoff, end = [int(_kst_ts(h, 0)) for h in (16, 17, 18)]
        self.store.upsert_shift(channel="cinema", slot_start=start, slot_end=handoff, host="host-b",
                                show_title="Afternoon Cinema", status=ShiftStatus.ON_AIR, now=start)
        with patch(__name__ + ".STATION", schedule):
            await self.sent_fill_reminder()
        st = self.cfg_live.station
        since = self.air._host_silent_since["main"][2]
        self.store.upsert_shift(channel="evening", slot_start=handoff, slot_end=end, host="guest-c",
                                show_title="Evening", status=ShiftStatus.INVITED, now=start)
        self.assertEqual(self.air._continuous_presenters("main", since, self.now, end, st.tz()), {"host-b"})
        self.cfg.write_text(self.cfg.read_text().replace("Two signals, one engine", "Three signals"))
        self.cfg_live.reload_strict()
        self.assertNotEqual(st.revision, self.cfg_live.station.revision)
        self.store.complete_expired_shifts("cinema", handoff)
        self.store.upsert_shift(channel="evening", slot_start=handoff, slot_end=end, host="host-b",
                                show_title="Evening", status=ShiftStatus.ON_AIR, roster_managed=True, now=handoff + 5)
        self.assertEqual(self.air._continuous_presenters("main", since, handoff + 60, end, st.tz()), {"host-b"})

    async def test_enabling_a_channel_does_not_backdate_its_roster(self):
        with patch(__name__ + ".STATION", STATION.replace('id = "cinema"', 'id = "cinema"\nenabled = false')):
            since = self.now
            await self.sent_fill_reminder()
        self.cfg.write_text(self.cfg.read_text().replace("enabled = false", "enabled = true"))
        self.cfg_live.reload_strict()
        await self.air.tick()
        self.assertTrue(self.store.get_shift("cinema", int(_kst_ts(16, 0)))["roster_managed"])
        busy = self.air._continuous_presenters("main", since, self.now, int(_kst_ts(18, 0)),
                                               self.cfg_live.station.tz())
        self.assertEqual(busy, set())

    def test_accepted_invitation_is_counted_from_commitment(self):
        shift = self.store.upsert_shift(
            channel="cinema", slot_start=int(_kst_ts(16, 0)), slot_end=int(_kst_ts(18, 0)),
            show_title="Afternoon Cinema", host="guest-c", status=ShiftStatus.INVITED, now=self.now - 20,
        )
        self.store.transition_shift(shift["id"], ShiftStatus.COMMITTED, now=self.now + 5)
        row = self.store.transition_shift(shift["id"], ShiftStatus.ON_AIR, now=self.now + 10)
        self.assertFalse(self.store.held_shift_at(row, "guest-c", self.now))
        self.assertTrue(self.store.held_shift_at(row, "guest-c", self.now + 6))

    def test_on_air_invitation_keeps_its_acceptance_time_after_a_miss(self):
        start = int(_kst_ts(16, 0))
        shift = self.store.upsert_shift(
            channel="cinema", slot_start=start, slot_end=int(_kst_ts(18, 0)),
            show_title="Afternoon Cinema", host="guest-c", status=ShiftStatus.INVITED, now=self.now - 20,
        )
        self.store.transition_shift(shift["id"], ShiftStatus.ON_AIR, now=self.now)
        self.store.record_shift_programme(shift["id"], "programme", self.now)
        self.store.record_shift_miss("cinema", start, self.now + 50, after_notice=True)
        row = self.store.get_shift_by_id(shift["id"])
        self.assertGreater(row["updated_at"], self.now)
        self.assertTrue(self.store.held_shift_at(row, "guest-c", self.now + 1))
        self.assertFalse(self.store.held_shift_at(row, "guest-c", self.now - 1))

    async def test_private_news_holds_a_return_only_until_the_queue_has_programme_copy(self):
        await self.call("host-a", "radio_play", track_id=self.track["id"])
        ref = await self.first_bulletin()
        await self.review(EDITOR, **ref, decision="approve")
        queued = self.store.next_queued("main")
        self.assertIsNone(self.store.segment_news(queued["id"]))
        self.assertTrue(self.store.only_queued_bulletins("main", "host-a"))
        self.assertFalse(self.store.only_queued_bulletins("main", "writer"))
        self.store.enqueue_segment(kind=SegmentKind.VOICE, speaker="host-a", duration=4,
                                   text="노래 한 곡 듣고 왔습니다.", now=self.now)
        self.assertFalse(self.store.only_queued_bulletins("main", "host-a"))

    async def test_bulletin_reclaiming_an_auto_song_keeps_the_call_only_at_the_cut(self):
        await self.sent_fill_reminder()
        clip = self.store.current_segment("main")
        key = clip["programme_key"]
        original = self.air._current_fill_call("main", "host-a", key)
        self.assertIsNotNone(original)
        self.now = clip["ends_at"]
        self.store.finish_segment(clip["id"], now=self.now)
        song = self.store.enqueue_segment(kind=SegmentKind.TRACK, track_id=self.track["id"], speaker="station",
                                          programme_key=key, duration=181, now=self.now)
        self.store.start_segment(song["id"], self.now, fill=FillSource.STANDBY)
        self.now += 2
        await self.queue_news()
        async with self.air._host_turn("main", None) as turn:
            turn.fill_id = song["id"]
            with self.store.transaction():
                bulletin = self.air._reclaim_fill(self.cfg_live.station.channel("main"), turn.fill_id, self.now)
            await self.air._play_takeover(bulletin)
        self.assertEqual(self.store.get_segment(song["id"])["status"], "skipped")
        self.assertEqual(self.air._last_idle_call["main"].signal_id, original[1])
        await self.restart_filling(self.air.wired_outputs)
        self.assertEqual(self.air._current_fill_call("main", "host-a", key), original)
        self.store.finish_segment(song["id"], SegmentStatus.SKIPPED, self.now - 1)
        self.assertIsNone(self.air._current_fill_call("main", "host-a", key))

    async def test_pending_outcome_waits_for_a_newsroom_bulletin(self):
        result = await self.unfilled_standby_return()
        await self.queue_news()
        for _ in range(2):  # Both queued and on air.
            with patch("signal_delivery.deliver") as send:
                await deliver_signal(self.air, self.root, 8935, "radio", result)
            send.assert_not_called()
            self.assertTrue(self.store.signal_pending(result["id"]))
            await self.next_station_clip()
        await self.restart_filling(self.air.wired_outputs)
        self.assertTrue(self.air.return_ready(result, json.loads(result["payload_json"]), self.now))
        self.assertTrue(self.store.signal_pending(result["id"]))

    async def test_presenter_reading_the_news_ends_the_old_break(self):
        last = await self.remaining_standby_offer()
        await self.queue_news("host-a")
        await self.next_station_clip()
        self.assertEqual(self.store.current_segment("main")["speaker"], "host-a")
        self.assertEqual(self.store.get_standby_offer(last["id"])["state"], "cancelled")
        self.assertNotIn("main", self.air._host_silent_since)

    async def test_newsroom_bulletin_keeps_the_presenters_break_on_air(self):
        await self.check_unanswered_break_after_news(restart=False)

    async def test_newsroom_bulletin_keeps_the_presenters_break_through_restart(self):
        await self.check_unanswered_break_after_news(restart=True)

    async def check_unanswered_break_after_news(self, *, restart):
        last = await self.remaining_standby_offer()
        original = self.air._current_fill_call("main", "host-a", last["programme_key"])
        self.assertIsNotNone(original)
        await self.queue_news()
        await self.next_station_clip()
        bulletin = self.store.current_segment("main")
        self.assertEqual(self.store.segment_role(bulletin["id"]), "newsroom")
        self.assertEqual(bulletin["speaker"], "station")
        await self.air.tick()
        self.assertEqual(self.air._last_idle_call["main"].signal_id, original[1])
        await self.next_station_clip()
        if restart:
            await self.restart_filling(self.air.wired_outputs)
        self.assertEqual(self.air._current_fill_call("main", "host-a", last["programme_key"]), original)
        result = await self.unfilled_standby_return(last)
        self.assertEqual(json.loads(result["payload_json"])["fill_call_id"], original[1])

    async def test_unfilled_standby_round_returns_one_outcome_without_speaking(self):
        result = await self.unfilled_standby_return()
        clip = self.store.current_segment("main")
        self.assertEqual(result["return_binding"], "return-host-a")
        self.assertFalse(self.store.queued_segments())
        await self.restart_filling(self.air.wired_outputs)
        receipt = event_id("radio", "return-host-a", result["id"])
        send = AsyncMock(returncode=0)
        send.communicate.return_value = (json.dumps({"outcome": "arrived", "event_id": receipt}).encode(), b"")
        with patch("patchbay_signal.asyncio.create_subprocess_exec", return_value=send):
            await deliver_signal(self.air, self.root, 8935, "radio", result)
        send.communicate.assert_awaited_once()
        message = json.loads(send.communicate.call_args.args[0])
        self.assertEqual((message["binding"], message["delivery_id"]), ("return-host-a", result["id"]))
        self.assertEqual(message["kind"], SignalKind.BREAK_REMINDER)
        self.assertEqual(message["payload"], json.loads(result["payload_json"]))
        self.assertIs(message["payload"]["standby_unfilled"], True)
        self.assertFalse(self.store.signal_pending(result["id"]))
        self.assertEqual(self.store.current_segment("main")["id"], clip["id"])
        await self.restart_filling(self.air.wired_outputs)
        await self.assert_no_more_presenter_calls()

    async def test_pending_unfilled_standby_outcome_yields_to_returning_presenter(self):
        result = await self.unfilled_standby_return()
        await self.call("host-a", "radio_speak", channel="main", consent=True,
                        delivery="ad_lib", text="Back with you.")
        with patch("signal_delivery.deliver") as send:
            await deliver_signal(self.air, self.root, 8935, "radio", result)
        send.assert_not_called()
        self.assertFalse(self.store.signal_pending(result["id"]))

    async def test_unfilled_standby_requires_the_actual_roster_and_this_break(self):
        last = await self.remaining_standby_offer()
        for changed in ({"programme_key": "previous"}, {"primary_host": "someone-else"},
                        {"now": self.now - 3600}):
            args = {k: last[k] for k in ("channel", "slot_start", "programme_key", "primary_host", "relief_host")}
            stale = self.store.create_standby_offer(
                **{**args, "now": self.now, **changed}, expires_at=last["expires_at"])
            await self.call(stale["relief_host"], "radio_standby_reply", offer_id=stale["id"], decision="decline")
        self.assertEqual(await self.next_station_clip(), [])
        await self.call(last["relief_host"], "radio_standby_reply", offer_id=last["id"], decision="accept",
                        consent=True, text="A brief update from the studio.")
        self.assertEqual(await self.next_station_clip(), [])
        self.assertEqual(self.store.current_segment("main")["speaker"], last["relief_host"])

    async def test_unfilled_standby_cannot_bypass_a_rejected_reminder(self):
        self.now = _kst_ts(10, 12)
        call = await self.start_unanswered_fill(reminder=20)
        self.store.mark_signal_delivered(call["id"], "webhook:first", self.now)
        reminder, = await self.next_station_clip()
        self.store.fail_signal(reminder["id"], self.now, terminal="rejected")
        self.now += self.cfg_live.station.standby_failover_seconds
        await self.air.tick()
        for candidate in ("host-b", "guest-c"):
            offer, = self.store.open_standby_offers(channel="main")
            self.assertEqual(offer["relief_host"], candidate)
            self.now = offer["expires_at"]
            await self.air.tick()
        await self.assert_no_more_presenter_calls()

    async def test_unfilled_standby_stops_when_failover_is_disabled_before_delivery(self):
        result = await self.unfilled_standby_return()
        self.cfg.write_text(self.cfg.read_text().replace("[station]", "[station]\nstandby_failover_seconds = 0"))
        self.cfg_live.reload_strict()
        with patch("signal_delivery.deliver") as send:
            await deliver_signal(self.air, self.root, 8935, "radio", result)
        send.assert_not_called()
        self.assertFalse(self.store.signal_pending(result["id"]))

    async def test_unfilled_standby_outcome_keeps_the_original_return_wire_after_reinstall(self):
        last = await self.remaining_standby_offer()
        await self.restart_filling({"mic-host-a"})
        outcome = await self.unfilled_standby_return(last)
        self.assertEqual(outcome["return_binding"], "return-host-a")
        with patch("signal_delivery.deliver") as send:
            await pump_signals_once(self.store, self.root, 8935, "radio", air=self.air)
        self.assertNotIn(outcome["id"], [c.args[4] for c in send.call_args_list])
        self.assertTrue(self.store.signal_pending(outcome["id"]))
        await self.restart_filling({"mic-host-a", "return-host-a"})
        await self.check_boundary(outcome)

    async def test_unfilled_standby_outcome_stays_on_the_mic_if_a_return_is_added(self):
        last = await self.remaining_standby_offer(use_return=False)
        await self.restart_filling({"mic-host-a", "return-host-a"})
        outcome = await self.unfilled_standby_return(last)
        self.assertIsNone(outcome["return_binding"])
        with patch("signal_delivery.deliver", return_value=("webhook:mic", False)) as send:
            await deliver_signal(self.air, self.root, 8935, "radio", outcome)
        self.assertEqual(send.call_args.args[3], "mic-host-a")

    async def test_unfilled_standby_uses_the_expiry_before_a_late_reminder_receipt(self):
        self.now = _kst_ts(10, 12)
        call = await self.start_unanswered_fill(reminder=20)
        self.store.mark_signal_delivered(call["id"], "webhook:first", self.now)
        reminder, = await self.next_station_clip()
        self.now += self.cfg_live.station.standby_failover_seconds
        await self.air.tick()
        first, = self.store.open_standby_offers(channel="main")
        self.now = first["expires_at"]
        await self.air.tick()
        last, = self.store.open_standby_offers(channel="main")
        self.now = last["expires_at"] + 1
        self.store.mark_signal_delivered(reminder["id"], "webhook:late", self.now)
        self.now += 1
        await self.air.tick()
        await self.assert_no_more_presenter_calls()

    async def test_unfilled_standby_rechecks_new_candidates_before_delivering(self):
        result = await self.unfilled_standby_return()
        original = self.cfg.read_text()
        self.cfg.write_text(original.replace('hosts = ["host-a", "host-b"]',
                                             'hosts = ["host-a", "host-b", "host-d"]'))
        self.cfg_live.reload_strict()
        with patch("signal_delivery.deliver", return_value=("webhook:outcome", False)) as send:
            await deliver_signal(self.air, self.root, 8935, "radio", result)
            send.assert_not_called()
            self.assertTrue(self.store.signal_pending(result["id"]))
            self.now += 1
            await self.air.tick()
            added, = self.store.open_standby_offers(channel="main")
            self.assertEqual(added["relief_host"], "host-d")
            await self.call("host-d", "radio_standby_reply", offer_id=added["id"], decision="decline")
            retry, = await self.next_station_clip()
            self.assertEqual(retry["id"], result["id"])
            await deliver_signal(self.air, self.root, 8935, "radio", retry)
            send.assert_awaited_once()

    async def test_unfilled_standby_waits_for_a_boundary_after_the_decline_across_restart(self):
        last = await self.remaining_standby_offer()
        self.now += 1
        await self.call(last["relief_host"], "radio_standby_reply", offer_id=last["id"], decision="decline")
        await self.restart_filling(self.air.wired_outputs)
        self.assertNotIn(SignalKind.BREAK_REMINDER, self.main_wakes())
        result, = await self.next_station_clip()
        self.assertTrue(json.loads(result["payload_json"])["standby_unfilled"])

    async def test_unfilled_standby_keeps_declines_before_a_replaced_fill_call(self):
        self.now = _kst_ts(10, 12)
        original = await self.start_unanswered_fill(reminder=20)
        self.now += self.cfg_live.station.standby_failover_seconds
        await self.air.tick()
        first, = self.store.open_standby_offers(channel="main")
        await self.call(first["relief_host"], "radio_standby_reply", offer_id=first["id"], decision="decline")
        self.now = self.store.current_segment("main")["ends_at"]
        with patch("signal_delivery.deliver") as send:
            await deliver_signal(self.air, self.root, 8935, "radio", original)
            send.assert_not_called()
        await self.air.tick()
        replacement = self.host_call()
        self.assertNotEqual(original["id"], replacement["id"])
        self.store.mark_signal_delivered(replacement["id"], "webhook:initial", self.now)
        reminder, = await self.next_station_clip()
        self.store.mark_signal_delivered(reminder["id"], "webhook:reminder", self.now)
        last, = self.store.open_standby_offers(channel="main")
        await self.restart_filling(self.air.wired_outputs)
        result = await self.unfilled_standby_return(last)
        self.assertEqual(json.loads(result["payload_json"])["fill_call_id"], replacement["id"])

    async def restart_filling(self, outputs):
        breaks = self.air.breaks
        await self.air.shutdown()
        self.open_worker()
        self.air.breaks = breaks
        self.air.wired_outputs.update(outputs)
        self.store.configure_returns(self.cfg_live.station, outputs)
        self.air.reconcile_on_boot()
        await self.air.tick()

    async def test_a_mic_change_does_not_repeat_the_presenter_call_on_the_shared_cue(self):
        await self.sent_fill_reminder()
        await self.restart_filling({"cue"})
        await self.assert_no_more_presenter_calls()

    async def check_boundary(self, signal):
        self.now = self.store.current_segment("main")["ends_at"] + 0.03
        with patch("signal_delivery.deliver", return_value=("webhook:received", False)) as send:
            await pump_signals_once(self.store, self.root, 8935, "radio", air=self.air)
            self.assertNotIn(signal["id"], [c.args[4] for c in send.call_args_list])
            self.assertTrue(self.store.signal_pending(signal["id"]))
            await self.air.tick()
            self.now += 1.1
            await pump_signals_once(self.store, self.root, 8935, "radio", air=self.air)
        self.assertIn(signal["id"], [c.args[4] for c in send.call_args_list])
        self.assertNotIn(SignalKind.BREAK_DUE, self.main_wakes())

    async def test_station_reminder_waits_across_the_tick_between_two_clips(self):
        call = await self.start_unanswered_fill(reminder=20)
        self.store.mark_signal_delivered(call["id"], "webhook:first", self.now)
        reminder, = await self.next_station_clip()
        await self.check_boundary(reminder)
        await self.assert_no_more_presenter_calls()

    async def test_station_reminder_waits_for_the_end_of_a_scheduled_ad(self):
        from station_breaks import Rotation, StationBreaks, StationClip

        call = await self.start_unanswered_fill(reminder=20)
        self.store.mark_signal_delivered(call["id"], "webhook:first", self.now)
        ad = StationClip("Ad", "Ad", "station-ad.mp3", 10, None, Rotation("ad", minute=13))
        (self.store.audio_dir / ad.filename).write_bytes(b"ID3EXAMPLE")
        self.air.breaks = StationBreaks(self.store.audio_dir, [ad, *self.air.breaks.music])
        reminder, = await self.next_station_clip()
        self.now = self.store.current_segment("main")["ends_at"] - 2
        with patch("signal_delivery.deliver", return_value=(None, False)):
            await pump_signals_once(self.store, self.root, 8935, "radio", air=self.air)
        await self.next_station_clip()
        self.assertEqual(self.store.current_segment("main")["audio_file"], ad.filename)
        with patch("signal_delivery.deliver", return_value=("webhook:received", False)) as send:
            await pump_signals_once(self.store, self.root, 8935, "radio", air=self.air)
            self.assertNotIn(reminder["id"], [c.args[4] for c in send.call_args_list])
            self.assertTrue(self.store.signal_pending(reminder["id"]))
            await self.next_station_clip()
            await pump_signals_once(self.store, self.root, 8935, "radio", air=self.air)
        self.assertIn(reminder["id"], [c.args[4] for c in send.call_args_list])
        await self.assert_no_more_presenter_calls()

    async def test_unconfirmed_initial_call_keeps_its_wire_on_a_late_tick(self):
        call = await self.start_unanswered_fill(reminder=20)
        self.now = self.store.current_segment("main")["ends_at"] - 2
        with patch("signal_delivery.deliver", return_value=(None, False)):
            await pump_signals_once(self.store, self.root, 8935, "radio", air=self.air)
        await self.check_boundary(call)

    async def test_a_later_track_delivery_retires_a_deferred_station_reminder(self):
        call = await self.start_unanswered_fill(reminder=20)
        self.store.mark_signal_delivered(call["id"], "webhook:first", self.now)
        reminder, = await self.next_station_clip()
        # A receipt for the standby song arrives while the reminder is pending.
        cue = self.store.enqueue_signal(
            binding=call["binding"], kind=SignalKind.BREAK_DUE,
            payload={**json.loads(call["payload_json"]), "reason": "pre_break", "track_segment_id": "auto"},
            dedup_key="standby-cue", coalesce_key="break:main:host-a", now=self.now,
        )
        self.store.mark_signal_delivered(cue, "webhook:standby-song", self.now)
        with patch("signal_delivery.deliver", return_value=("webhook:received", False)) as send:
            await pump_signals_once(self.store, self.root, 8935, "radio", air=self.air)
        self.assertNotIn(reminder["id"], [c.args[4] for c in send.call_args_list])
        self.assertFalse(self.store.signal_pending(reminder["id"]))
        await self.assert_no_more_presenter_calls()

    async def test_failed_redispatch_does_not_reset_an_answered_fill_reminder(self):
        await self.sent_fill_reminder()
        retry = await self.call(None, "radio_script_redispatch", **self.fill_ref, delivery_id=self.fill_delivery)
        self.store.fail_signal(retry["delivery"]["delivery_id"], self.now, terminal="rejected_or_unconfigured")
        await self.air.tick()
        await self.assert_no_more_presenter_calls()

    async def cross_review_delivery(self, result, *, settle_first, reminder=False):
        cue = await self.start_unanswered_fill(reminder=20)
        if reminder:
            self.store.mark_signal_delivered(cue["id"], "webhook:initial", self.now)
            cue, = await self.next_station_clip()
        self.now = self.store.current_segment("main")["ends_at"] - 0.1

        async def reject_review():
            self.store.fail_signal(request["delivery"]["delivery_id"], self.now,
                                   terminal="rejected_or_unconfigured")
            await self.air.tick()

        async def receive(*args, **kwargs):
            nonlocal request
            request = await self.call(None, "radio_script_redispatch", **self.fill_ref,
                                      delivery_id=self.fill_delivery)
            await self.next_station_clip()
            if not settle_first:
                await reject_review()
            self.now += 0.1
            return result

        request = None
        with patch("signal_delivery.deliver", side_effect=receive) as send:
            await deliver_signal(self.air, self.root, 8935, "radio", cue)
        send.assert_awaited_once()
        if settle_first:
            await reject_review()
        return cue

    async def test_late_initial_receipt_settles_the_recovered_call_after_review_rejection(self):
        cue = await self.cross_review_delivery(("webhook:initial", False), settle_first=False)
        self.assertNotIn(SignalKind.BREAK_DUE, self.main_wakes())
        reminder, = await self.next_station_clip()
        self.assertEqual(json.loads(reminder["payload_json"])["fill_call_id"], cue["id"])

    async def test_success_before_review_rejection_is_not_resent(self):
        await self.cross_review_delivery(("webhook:retained", False), settle_first=True, reminder=True)
        await self.assert_no_more_presenter_calls()

    async def test_terminal_rejection_during_review_stays_terminal(self):
        await self.cross_review_delivery((None, True), settle_first=True)
        await self.assert_no_more_presenter_calls()

    async def test_unconfirmed_call_during_review_keeps_its_backoff_and_identity(self):
        cue = await self.cross_review_delivery((None, False), settle_first=True)
        self.assertNotIn(SignalKind.BREAK_DUE, self.main_wakes())
        self.now += 3
        retry = self.host_call()
        self.assertEqual((retry["id"], retry["attempts"]), (cue["id"], 1))

    async def test_a_fast_receipt_for_promoted_copy_starts_its_own_presenter_call(self):
        call = await self.start_unanswered_fill(reminder=20)
        self.store.mark_signal_delivered(call["id"], "webhook:first", self.now)
        next_copy = await self.draft(track_id=None, text="다음 소식도 들어 볼게요.")
        await self.call("host-a", "radio_script_cancel", **self.fill_ref)
        # Patchbay can retain the promoted revision before the next clock tick.
        self.retain_review(next_copy)
        await self.air.tick()
        # The clip was already on air when this copy arrived, so it covers the review.
        self.assertEqual(self.main_wakes(), [])
        self.assertEqual(await self.next_station_clip(), [])
        fresh = self.host_call()
        self.assertNotEqual(fresh["id"], call["id"])
        self.store.mark_signal_delivered(fresh["id"], "webhook:next", self.now)
        reminder, = await self.next_station_clip()
        self.assertEqual(json.loads(reminder["payload_json"])["fill_call_id"], fresh["id"])

    async def test_late_fill_receipt_cannot_send_another_reminder_on_the_next_clip(self):
        call = await self.start_unanswered_fill(reminder=20)
        self.store.mark_signal_delivered(call["id"], "webhook:first", self.now)
        reminder, = await self.next_station_clip()
        self.now = self.store.current_segment("main")["ends_at"] - 0.3
        returns = []

        async def receive(_root, _port, _installation, _binding, delivery_id, kind, **kwargs):
            if kind == SignalKind.BREAK_REMINDER:
                returns.append(delivery_id)
                if len(returns) == 1:
                    await self.next_station_clip()
                    self.now += 0.1
            return "webhook:retained", False

        with patch("signal_delivery.deliver", side_effect=receive):
            for _ in range(2):
                await pump_signals_once(self.store, self.root, 8935, "radio", air=self.air)
        self.assertEqual(returns, [reminder["id"]])
        await self.assert_no_more_presenter_calls()

    async def test_rejected_station_reminder_is_not_reissued_for_later_clips(self):
        call = await self.start_unanswered_fill(reminder=20)
        self.store.mark_signal_delivered(call["id"], "webhook:first", self.now)
        reminder, = await self.next_station_clip()
        with patch("signal_delivery.deliver", return_value=(None, True)) as rejected:
            await pump_signals_once(self.store, self.root, 8935, "radio", air=self.air)
        self.assertIn(reminder["id"], [c.args[4] for c in rejected.call_args_list])
        await self.assert_no_more_presenter_calls()

    async def test_unconfirmed_return_is_retried_under_the_same_id_on_the_next_clip(self):
        call = await self.start_unanswered_fill(reminder=20)
        self.store.mark_signal_delivered(call["id"], "webhook:first", self.now)
        reminder, = await self.next_station_clip()
        with patch("signal_delivery.deliver", return_value=(None, False)):
            await pump_signals_once(self.store, self.root, 8935, "radio", air=self.air)
        retry, = await self.next_station_clip()
        self.assertEqual(retry["id"], reminder["id"])
        self.assertEqual(retry["payload_json"], reminder["payload_json"])
        with patch("signal_delivery.deliver", return_value=("webhook:retained", False)) as send:
            await pump_signals_once(self.store, self.root, 8935, "radio", air=self.air)
        self.assertIn(("return-host-a", reminder["id"], True),
                      [(c.args[3], c.args[4], c.kwargs.get("retry")) for c in send.call_args_list])
        await self.assert_no_more_presenter_calls()

    async def test_station_reminder_follows_the_regular_microphone_without_a_return_cable(self):
        call = await self.start_unanswered_fill(reminder=20)
        self.air.wired_outputs.remove("return-host-a")
        self.store.configure_returns(self.cfg_live.station, self.air.wired_outputs)
        self.store.mark_signal_delivered(call["id"], "webhook:first", self.now)
        reminder, = await self.next_station_clip()
        with patch("signal_delivery.deliver", return_value=("webhook:retained", False)) as send:
            await pump_signals_once(self.store, self.root, 8935, "radio", air=self.air)
        self.assertIn(("mic-host-a", reminder["id"]), [c.args[3:5] for c in send.call_args_list])
        await self.assert_no_more_presenter_calls()

    async def test_disabling_reminders_leaves_the_first_station_fill_call_and_relief_intact(self):
        call = await self.start_unanswered_fill(reminder=0)
        self.store.mark_signal_delivered(call["id"], "webhook:received", self.now)
        for _ in range(5):
            self.assertEqual(await self.next_station_clip(), [])
        self.assertNotIn(SignalKind.BREAK_DUE, self.main_wakes())
        self.assertTrue(self.store.open_standby_offers(channel="main", active_at=self.now))

    async def test_station_reminder_rechecks_a_returning_presenter_before_dispatch(self):
        call = await self.start_unanswered_fill(reminder=20)
        self.store.mark_signal_delivered(call["id"], "webhook:received", self.now)
        reminder, = await self.next_station_clip()
        await self.call("host-a", "radio_speak", channel="main", text="Back with you.",
                        consent=True, delivery="ad_lib")
        with patch("signal_delivery.deliver") as send:
            await deliver_signal(self.air, self.root, 8935, "radio", reminder)
        send.assert_not_called()
        self.assertFalse(self.store.signal_pending(reminder["id"]))

    async def test_stale_station_reminder_never_follows_the_host_past_signoff(self):
        call = await self.start_unanswered_fill(reminder=20)
        self.store.mark_signal_delivered(call["id"], "webhook:received", self.now)
        reminder, = await self.next_station_clip()
        self.now = json.loads(reminder["payload_json"])["slot_end"]
        with patch("signal_delivery.deliver") as send:
            await deliver_signal(self.air, self.root, 8935, "radio", reminder)
        send.assert_not_called()
        self.assertFalse(self.store.signal_pending(reminder["id"]))

    async def test_receipt_mid_fill_recovers_one_host_call_across_restart(self):
        self.cfg.write_text(STATION.split("  [[channels.shows]]", 1)[0])
        self.cfg_live.reload_strict()
        self.now = _kst_ts(11, 59) + 55
        ref, clip = await self.pending_during_station_music()
        self.retain_review(ref)
        await self.air.tick()
        wake = self.host_call()
        payload = json.loads(wake["payload_json"])
        self.assertEqual((payload["reason"], payload["segment_id"]), ("station_fill", clip))
        self.store.mark_signal_delivered(wake["id"], "received", self.now)
        breaks = self.air.breaks
        await self.air.shutdown()
        self.now += 7  # Continuous programme, same clip, new clock hour.
        self.open_worker()
        self.air.breaks = breaks
        self.air.reconcile_on_boot()
        await self.air.tick()
        self.assertEqual(self.store.current_segment("main")["id"], clip)
        self.assertEqual(self.main_wakes(), [])

    async def test_restarting_after_a_replacement_fill_call_keeps_the_relief_deadline(self):
        self.now = _kst_ts(14, 12)  # No competing standby offer on the cinema channel.
        call = await self.start_unanswered_fill(reminder=20)
        deadline = self.now + self.cfg_live.station.standby_failover_seconds
        self.now = self.store.current_segment("main")["ends_at"]
        # The clock advances once before the outbox observes the next boundary.
        await self.air.tick()
        self.assertEqual(self.host_call()["id"], call["id"])
        self.now = self.store.current_segment("main")["ends_at"]
        with patch("signal_delivery.deliver") as send:
            await deliver_signal(self.air, self.root, 8935, "radio", call)
        send.assert_not_called()
        await self.air.tick()
        replacement = self.host_call()
        self.assertNotEqual(replacement["id"], call["id"])
        self.store.mark_signal_delivered(replacement["id"], "received", self.now)
        self.now += 1
        await self.restart_filling({"mic-host-a", "return-host-a"})
        self.now = deadline - 0.01
        await self.air.tick()
        self.assertEqual(self.store.open_standby_offers(channel="main", active_at=self.now), [])
        self.now = deadline
        await self.air.tick()
        self.assertEqual(len(self.store.open_standby_offers(channel="main", active_at=self.now)), 1)

    async def test_expired_fill_call_is_replaced_until_the_host_receives_it(self):
        ref, first = await self.pending_during_station_music()
        self.retain_review(ref)
        await self.air.tick()
        expired = self.host_call()
        self.now = self.store.current_segment("main")["ends_at"]
        with patch("signal_delivery.deliver") as send:
            await deliver_signal(self.air, self.root, 8935, "radio", expired)
        send.assert_not_called()
        await self.air.tick()
        second = self.store.current_segment("main")
        self.assertNotEqual(second["id"], first)
        replacement = self.host_call()
        self.assertEqual(json.loads(replacement["payload_json"])["segment_id"], second["id"])
        self.store.mark_signal_delivered(replacement["id"], "received", self.now)
        self.now = second["ends_at"]
        await self.air.tick()
        self.assertNotEqual(self.store.current_segment("main")["id"], second["id"])
        self.assertEqual(self.main_wakes(), [])

    async def test_transport_failure_restores_only_undelivered_host_call_during_same_fill(self):
        ref, clip = await self.pending_during_station_music()
        _, delivery = self.retain_review(ref)
        await self.air.tick()
        wake = self.host_call()
        retry = await self.call("host-a", "radio_script_redispatch", **ref, delivery_id=delivery)
        self.assertEqual(self.main_wakes(), [])
        self.store.fail_signal(retry["delivery"]["delivery_id"], self.now, terminal="rejected_or_unconfigured")
        await self.air.tick()
        self.assertEqual(self.host_call()["id"], wake["id"])
        self.store.mark_signal_delivered(wake["id"], "received", self.now)
        next_request = await self.call(None, "radio_script_redispatch", **ref,
                                       delivery_id=retry["delivery"]["delivery_id"])
        self.store.fail_signal(next_request["delivery"]["delivery_id"], self.now, terminal="unavailable")
        await self.air.tick()
        self.assertEqual(self.store.current_segment("main")["id"], clip)
        self.assertEqual(self.main_wakes(), [])

    async def test_a_retry_releases_coverage_without_reassigning_the_invitation(self):
        ref, clip = await self.pending_during_station_music()
        invitation, = [s for s in self.store.due_signals(self.now) if s["kind"] == SignalKind.SCRIPT_REVIEW]
        self.store.fail_signal(invitation["id"], self.now)
        await self.air.tick()
        self.assertEqual(json.loads(self.host_call()["payload_json"])["segment_id"], clip)
        self.assertTrue(self.store.signal_pending(invitation["id"]))
        await self.call(None, "radio_script_redispatch", **ref, delivery_id=invitation["id"], rejected=True)

    async def test_waiting_for_transport_survives_restart_and_failed_delivery_releases_host(self):
        ref = await self.draft()
        initial = self.event(ref)
        await self.air.shutdown()
        self.open_worker()
        self.air.reconcile_on_boot()
        self.now += self.cfg_live.station.pre_break_seconds
        await self.air.tick()
        self.assertEqual(self.main_wakes(), [])
        invitation, = [s for s in self.store.due_signals(self.now) if s["kind"] == SignalKind.SCRIPT_REVIEW]
        self.assertEqual(self.event(ref), initial)
        self.store.fail_signal(invitation["id"], self.now, terminal="rejected_or_unconfigured")
        await self.air.tick()
        self.assertIn(SignalKind.BREAK_DUE, self.main_wakes())
        pending = await self.call("host-a", "radio_scripts", script_id=ref["script_id"])
        self.assertEqual(pending["delivery"]["status"], "failed")
        retry = await self.call("host-a", "radio_script_redispatch", **ref, delivery_id=invitation["id"])
        self.assertEqual(retry["delivery"]["status"], "pending")
        self.assertNotEqual(self.event(ref), initial)
        self.assertEqual(self.main_wakes(), [])
