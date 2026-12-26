"""A call reaches one guest over one output: retries, lost receipts, a receipt for another call."""

from __future__ import annotations

import asyncio
import json
from unittest.mock import patch

from radio_broadcast_case import BroadcastCase
from models import (
    AskState,
    PlaybackMode,
    RequestStatus,
    SegmentKind,
    SignalKind,
)
from store import MAX_SIGNAL_ATTEMPTS
from panel_inbox import inbox_payload


class WakeDelivery(BroadcastCase):
    async def test_prepared_panel_wake_bypasses_a_busy_desk_without_duplicating_a_delivery(self):
        from signal_delivery import _SignalDeliveries, pump_signals_once

        deliveries = _SignalDeliveries(asyncio.Event())
        release, invited = asyncio.Event(), asyncio.Event()
        calls = []

        async def deliver(_ws, _port, _inst, binding, signal_id, kind, **options):
            calls.append((binding, kind))
            if kind == SignalKind.PANEL_ASK:
                invited.set()
            await release.wait()
            return signal_id, False

        async def pump():
            return await pump_signals_once(self.store, self.root, 8935, "radio", air=self.air,
                                           deliveries=deliveries)

        with patch("signal_delivery.deliver", deliver):
            try:
                self.store.enqueue_signal(binding="desk-editor", kind=SignalKind.SCRIPT_CHANGES,
                                          payload={"channel": "main"}, dedup_key="desk", now=self.now)
                self.assertEqual(await pump(), 1)
                await self._question_during_music()
                await pump()
                await asyncio.wait_for(invited.wait(), 3)
                self.assertEqual(self.store.current_segment("main")["kind"], "track")
                self.assertEqual(await pump(), 0)
                self.assertEqual(calls.count(("desk-editor", SignalKind.SCRIPT_CHANGES)), 1)
                self.assertEqual([b for b, k in calls if k == SignalKind.PANEL_ASK], ["panel-guest-c"])
            finally:
                release.set()
                await deliveries.close()

    async def _prepared_wake_outage(self, song_seconds, online_at):
        from signal_delivery import pump_signals_once

        self.store.db.execute("UPDATE tracks SET seconds=? WHERE id=?", (song_seconds, self.track["id"]))
        turn = await self._question_during_music()
        start = self.now
        attempts, received = [], []

        async def receive(_ws, _port, _inst, binding, sid, kind, **options):
            if kind == SignalKind.PANEL_ASK:
                attempts.append((self.now - start, binding, sid, options))
                if self.now < start + online_at:
                    return None, False
                received.append(self.now - start)
            return sid, False

        with patch("signal_delivery.deliver", receive):
            airtime = start + song_seconds
            deadline = airtime + self.config.station.panel_ask_timeout_seconds
            while self.now < deadline:
                if self.now == airtime:
                    self.assertEqual((await self.finish_current())["id"], turn["voice_segment"]["id"])
                await pump_signals_once(self.store, self.root, 8935, "radio", air=self.air)
                # Jump to the next attempt or playout, including when the
                # pre-air failures have already exhausted the outbox.
                pending = self.store.db.execute(
                    """SELECT next_attempt_at FROM signals WHERE kind=?
                       AND delivered_at IS NULL AND terminal_error IS NULL""", (SignalKind.PANEL_ASK,),
                ).fetchone()
                due = pending[0] if pending else deadline
                self.assertGreater(due, self.now)
                self.now = min(due, airtime) if self.now < airtime else due
        self.assertEqual(len(received), 1)
        self.assertEqual(len({(binding, sid) for _, binding, sid, _ in attempts}), 1)
        self.assertEqual(attempts[0][3], {"context": {"channel": "main"}})
        for _, _, _, options in attempts[1:]:
            self.assertEqual(options, {"context": {"channel": "main"}, "retry": True})
        return received[0]

    async def test_prepared_wake_recovers_on_air_after_a_music_outage(self):
        self.assertEqual(await self._prepared_wake_outage(185, 130), 185)

    async def test_prepared_wake_retries_inside_the_live_window_when_recovery_is_late(self):
        self.assertGreaterEqual(await self._prepared_wake_outage(260, 270), 270)

    async def test_prepared_wake_can_retry_when_first_live_failure_reaches_the_old_limit(self):
        # The nineteenth failure is at +3070s. The next send is at playout.
        self.assertGreaterEqual(await self._prepared_wake_outage(3200, 3210), 3210)

    async def test_prepared_wake_recovers_at_playout_after_transient_attempts_exhausted(self):
        # The twentieth failure is at +3326s, still during the song.
        self.assertEqual(await self._prepared_wake_outage(3600, 3450), 3600)

    async def test_prepared_wake_cannot_rearm_twice_after_exhausting_live_retries(self):
        turn = await self._question_during_music()
        first, = [s for s in self.store.due_signals(self.now, prepare_panel=True)
                  if s["kind"] == SignalKind.PANEL_ASK]
        self.store.fail_signal(first["id"], self.now)
        await self.finish_current()
        # Drive the failure counter directly so the invitation stays live.
        for _ in range(MAX_SIGNAL_ATTEMPTS - 1):
            self.store.fail_signal(first["id"], self.now)
        self.assertTrue(self.store.signal_pending(first["id"]))
        self.store.fail_signal(first["id"], self.now)
        self.assertFalse(self.store.signal_pending(first["id"]))
        ask = self.store.get_panel_ask(turn["panel_ask"]["ask_id"])
        self.air._invite_panel(ask, self.now)
        rows = self.store.db.execute("SELECT id, terminal_error FROM signals WHERE kind=?", (SignalKind.PANEL_ASK,))
        self.assertEqual([tuple(row) for row in rows], [(first["id"], "max_attempts")])

    async def test_prepared_wake_does_not_repeat_an_acknowledged_invitation_after_rewiring(self):
        from signal_delivery import pump_signals_once

        await self._question_during_music()
        with patch("signal_delivery.deliver", return_value=("retained", False)) as send:
            await pump_signals_once(self.store, self.root, 8935, "radio", air=self.air)
            self.air.wired_outputs.discard("panel-guest-c")
            await self.finish_current()
            await pump_signals_once(self.store, self.root, 8935, "radio", air=self.air)
        self.assertEqual([c.args[3] for c in send.await_args_list if c.args[5] == SignalKind.PANEL_ASK],
                         ["panel-guest-c"])

    async def test_unlinked_panel_question_cannot_wake_or_accept_a_reply(self):
        turn = await self.ask_before_music()
        aid = turn["panel_ask"]["ask_id"]
        self.store.db.execute("UPDATE panel_asks SET ask_segment_id=NULL WHERE id=?", (aid,))
        self.assertEqual(await self._pump_invitations(), [])
        inbox = await self._call_keeper("guest-c", "radio_inbox", {"channel": "main"})
        self.assertEqual(inbox["structuredContent"]["questions"], [])
        calls = len(self.voice.calls)
        reply = await self._call_keeper("guest-c", "radio_panel_reply", {
            "ask_id": aid, "decision": "accept", "consent": True, "text": "들렸어요."})
        self.assertTrue(reply["isError"])
        self.assertEqual(len(self.voice.calls), calls)
        await self.air.tick()
        self.assertEqual(self.store.get_panel_ask(aid)["state"], AskState.WITHDRAWN)

    async def test_unlinked_panel_answer_never_plays_or_appears_in_preview(self):
        turn = await self.ask_before_music()
        reply = await self.answer_panel(turn)
        self.store.db.execute("UPDATE panel_asks SET ask_segment_id=NULL WHERE id=?",
                              (turn["panel_ask"]["ask_id"],))
        self.assertNotIn(reply["id"], [s["id"] for s in self.air.public_on_air("main")["up_next"]])
        self.assertEqual((await self.finish_current())["id"], turn["track_segment"]["id"])
        self.assertIsNone(self.store.get_segment(reply["id"])["started_at"])

    async def test_changing_question_during_render_does_not_commit_the_wrong_answer(self):
        first = await self.ask_before_music()
        other = await self._question_during_music()
        aid = first["panel_ask"]["ask_id"]
        self.voice.on_before_finish = lambda: self.store.db.execute(
            "UPDATE panel_asks SET ask_segment_id=? WHERE id=?", (other["voice_segment"]["id"], aid))
        result = await self._call_keeper("guest-c", "radio_panel_reply", {
            "ask_id": aid, "decision": "accept", "consent": True, "text": "첫 질문에 대한 답이에요."})
        self.assertTrue(result["isError"])
        self.assertIsNone(self.store.get_panel_ask(aid)["reply_segment_id"])
        self.assertFalse(any(s["is_panel"] for s in self.store.queued_segments("main")))

    async def test_question_attached_to_another_thread_cannot_be_read_or_answered(self):
        first = await self.ask_before_music()
        second = await self._question_during_music()
        aid = second["panel_ask"]["ask_id"]
        self.store.db.execute("UPDATE panel_asks SET ask_segment_id=? WHERE id=?",
                              (first["voice_segment"]["id"], aid))
        inbox = await self._call_keeper("guest-c", "radio_inbox", {"channel": "main"})
        self.assertEqual([q["ask_id"] for q in inbox["structuredContent"]["questions"]],
                         [first["panel_ask"]["ask_id"]])
        reply = await self._call_keeper("guest-c", "radio_panel_reply", {
            "ask_id": aid, "decision": "accept", "consent": True, "text": "다른 질문이에요."})
        self.assertTrue(reply["isError"])

    async def _live_panel_during_backoff(self, first_error):
        await self.air.speak(actor="host-a", text="첫 음이 뭔가요?", consent=True, ask_guest="guest-c")
        start = self.now
        for elapsed in (0, 2, 6, 14, 30, 62):
            self.now = start + elapsed
            sid = await self._attempt_panel_wake(first_error if elapsed == 0 else 7)
        self.now = start + 63
        return sid

    async def test_live_invitation_can_change_output_before_private_backoff_expires(self):
        sid = await self._live_panel_during_backoff(7)
        # The next attempt on the private output is due at 126s. The question
        # closes at 120s. Reopening with the same output must keep its backoff.
        await self._restart_for_panel(connected=True)
        self.assertEqual(await self._pump_invitations(), [])
        await self._restart_for_panel(connected=False)
        self.assertEqual(await self._pump_invitations(), [])
        shared, = await self._pump_invitations()
        self.assertEqual(shared.args[3], "cue")
        self.assertNotEqual(shared.args[4], sid)
        self.assertEqual(await self._pump_invitations(), [])

    async def test_live_invitation_backoff_survives_reinstall_after_timeout(self):
        sid = await self._live_panel_during_backoff(28)
        await self._restart_for_panel(connected=False)
        self.assertEqual(await self._pump_invitations(), [])
        self.assertEqual(await self._pump_invitations(), [])
        self.assertTrue(self.store.signal_pending(sid))
        await self._restart_for_panel(connected=True)
        self.assertEqual(await self._pump_invitations(), [])

    async def test_first_private_output_does_not_wait_past_the_reply_deadline(self):
        self.air.wired_outputs.clear()
        await self.air.speak(actor="host-a", text="첫 음이 뭔가요?", consent=True, ask_guest="guest-c")
        self.now += self.config.station.panel_ask_timeout_seconds - 0.75
        self.assertEqual(await self._pump_invitations(), [])
        self.now += 0.25
        await self._restart_for_panel(connected=True)
        notice, = await self._pump_invitations()
        self.assertEqual(notice.args[3], "panel-guest-c")
        self.assertEqual(await self._pump_invitations(), [])

    async def test_unwired_live_invitation_can_use_the_first_panel_output(self):
        self.air.wired_outputs.clear()
        await self.air.speak(actor="host-a", text="첫 음이 뭔가요?", consent=True, ask_guest="guest-c")
        self.assertEqual(await self._pump_invitations(), [])
        self.now += 1
        self.air.wired_outputs.add("panel-guest-c")
        notice, = await self._pump_invitations()
        self.assertEqual(notice.args[3], "panel-guest-c")
        self.assertEqual(await self._pump_invitations(), [])

    async def test_live_invitation_does_not_send_without_declared_outputs(self):
        self.air.wired_outputs.clear()
        await self.air.speak(actor="host-a", text="어떤 소리가 먼저 들려요?", consent=True, ask_guest="guest-c")
        self.assertEqual(await self._pump_invitations(), [])
        self.now += 1
        self.air.wired_outputs.add("cue")
        self.assertEqual(await self._pump_invitations(), [])
        notice, = await self._pump_invitations()
        self.assertEqual(notice.args[3], "cue")
        self.assertEqual(notice.kwargs["context"], {"channel": "main"})
        self.assertEqual(await self._pump_invitations(), [])

    async def test_live_invitation_empty_outputs_hold_a_retry_on_its_original_route(self):
        await self.air.speak(actor="host-a", text="어떤 소리가 먼저 들려요?", consent=True, ask_guest="guest-c")
        first, = await self._pump_invitations(receipt=None)
        self.now += 2
        self.air.wired_outputs.clear()
        self.assertEqual(await self._pump_invitations(), [])
        self.assertTrue(self.store.signal_pending(first.args[4]))
        self.now += 1
        self.air.wired_outputs.add("cue")
        self.assertEqual(await self._pump_invitations(), [])
        self.now += 1
        self.air.wired_outputs.add("panel-guest-c")
        retry, = await self._pump_invitations()
        self.assertEqual(retry.args, first.args)
        self.assertEqual(await self._pump_invitations(), [])

    async def test_live_invitation_waits_for_its_original_output_after_a_lost_receipt(self):
        await self.air.speak(actor="host-a", text="Your thoughts?", consent=True, ask_guest="guest-c")
        first, = await self._pump_invitations(receipt=None)
        self.now += 2
        self.air.wired_outputs.remove("panel-guest-c")
        self.assertEqual(await self._pump_invitations(), [])
        self.assertTrue(self.store.signal_pending(first.args[4]))
        self.now += 1
        self.air.wired_outputs.add("panel-guest-c")
        retry, = await self._pump_invitations()
        self.assertEqual(retry.args, first.args)
        self.assertEqual(await self._pump_invitations(), [])

    async def test_live_invitation_not_dispatched_before_reinstall_uses_cue_once(self):
        await self.air.speak(actor="host-a", text="Your thoughts?", consent=True, ask_guest="guest-c")
        await self._restart_for_panel(connected=False)
        self.assertEqual(await self._pump_invitations(), [])
        await self._restart_for_panel(connected=True)
        sent = await self._pump_invitations()
        self.assertEqual([call.args[3] for call in sent], ["cue"])
        self.assertEqual(sent[0].kwargs["context"], {"channel": "main"})
        self.assertEqual(await self._pump_invitations(), [])

    async def test_live_invitation_local_refusal_before_reinstall_uses_cue_once(self):
        import patchbay_signal
        from signal_delivery import deliver_signal

        await self.air.speak(actor="host-a", text="Your thoughts?", consent=True, ask_guest="guest-c")
        sig, = [s for s in self.store.due_signals(self.now) if s["kind"] == SignalKind.PANEL_ASK]
        with patch("signal_delivery.deliver", side_effect=patchbay_signal.NotSent()):
            await deliver_signal(self.air, self.root, 8935, "radio", sig)
        self.now += 2
        await self._restart_for_panel(connected=False)
        self.assertEqual(await self._pump_invitations(), [])
        self.assertEqual([call.args[3] for call in await self._pump_invitations()], ["cue"])
        self.assertEqual(await self._pump_invitations(), [])

    async def test_live_invitation_local_refusal_after_lost_receipt_keeps_original_route(self):
        import patchbay_signal
        from signal_delivery import deliver_signal

        await self.air.speak(actor="host-a", text="Your thoughts?", consent=True, ask_guest="guest-c")
        first, = await self._pump_invitations(receipt=None)
        self.now += 2
        sig, = [s for s in self.store.due_signals(self.now) if s["kind"] == SignalKind.PANEL_ASK]
        with patch("signal_delivery.deliver", side_effect=patchbay_signal.NotSent()):
            await deliver_signal(self.air, self.root, 8935, "radio", sig)
        self.now += 4
        await self._restart_for_panel(connected=False)
        self.assertEqual(await self._pump_invitations(), [])
        self.now += 1
        self.assertEqual(await self._pump_invitations(), [])
        self.now += 1
        await self._restart_for_panel(connected=True)
        retry, = await self._pump_invitations()
        self.assertEqual(retry.args[3:5], first.args[3:5])

    async def test_live_invitation_keeps_its_assigned_return_after_panel_removal(self):
        self.air.wired_outputs.add("return-guest-c")
        self.store.configure_returns(self.config.station, self.air.wired_outputs)
        await self.air.speak(actor="host-a", text="Your thoughts?", consent=True, ask_guest="guest-c")
        self.air.wired_outputs.remove("panel-guest-c")
        self.store.configure_returns(self.config.station, self.air.wired_outputs)
        sent, = await self._pump_invitations()
        self.assertEqual(sent.args[3], "return-guest-c")
        self.assertEqual(await self._pump_invitations(), [])

    async def test_live_invitation_cannot_resume_after_the_reply_deadline(self):
        await self.air.speak(actor="host-a", text="Your thoughts?", consent=True, ask_guest="guest-c")
        first, = await self._pump_invitations(receipt=None)
        self.air.wired_outputs.remove("panel-guest-c")
        self.now += 2
        self.assertEqual(await self._pump_invitations(), [])
        self.assertTrue(self.store.signal_pending(first.args[4]))
        self.air.wired_outputs.add("panel-guest-c")
        self.now += self.config.station.panel_ask_timeout_seconds
        self.assertEqual(await self._pump_invitations(), [])
        self.assertFalse(self.store.signal_pending(first.args[4]))

    async def test_prepared_wake_unattempted_at_restart_can_use_the_live_cue(self):
        from signal_delivery import deliver_signal

        question = await self._question_during_music()
        stale, = [s for s in self.store.due_signals(self.now, prepare_panel=True)
                  if s["kind"] == SignalKind.PANEL_ASK]
        await self._restart_for_panel(connected=False)
        self.assertEqual(await self._pump_invitations(), [])
        self.assertEqual((await self.finish_current())["id"], question["voice_segment"]["id"])
        self.assertFalse(self.store.signal_pending(stale["id"]))
        # A reader can have selected the original row before the handoff.
        await self._restart_for_panel(connected=True)
        with patch("signal_delivery.deliver") as send:
            await deliver_signal(self.air, self.root, 8935, "radio", stale)
            send.assert_not_awaited()
        shared, = await self._pump_invitations()
        self.assertEqual(shared.args[3], "cue")
        self.assertNotEqual(shared.args[4], stale["id"])
        self.assertEqual(shared.kwargs["context"], {"channel": "main"})
        self.assertEqual(await self._pump_invitations(), [])
        inbox, = inbox_payload(self.worker.air, "guest-c", "main", True)["questions"]
        self.assertEqual((inbox["ask_id"], inbox["phase"]), (question["panel_ask"]["ask_id"], "live"))
        self.assertFalse(inbox_payload(self.worker.air, "host-b", "main", True)["questions"])

    async def test_prepared_wake_unattempted_at_playout_can_switch_after_restart(self):
        await self._question_during_music()
        await self.finish_current()
        await self._restart_for_panel(connected=False)
        # The live loop selects the replacement on the next pump. The old
        # job cannot deliver under a destination it did not reserve.
        self.assertEqual(await self._pump_invitations(), [])
        shared, = await self._pump_invitations()
        self.assertEqual(shared.args[3], "cue")
        self.assertEqual(await self._pump_invitations(), [])

    async def test_prepared_wake_rechecks_withdrawal_before_the_new_cue(self):
        turn = await self._question_during_music()
        self.air.wired_outputs.remove("panel-guest-c")
        await self.finish_current()
        self.air.wired_outputs.remove("cue")
        self.assertEqual(await self._pump_invitations(), [])
        await self.air.panel_withdraw(actor="guest-c", ask_id=turn["panel_ask"]["ask_id"])
        self.air.wired_outputs.add("cue")
        self.now += 1
        self.assertEqual(await self._pump_invitations(), [])

    async def test_prepared_wake_without_either_private_output_can_use_the_live_cue(self):
        self.air.wired_outputs.add("return-guest-c")
        self.store.configure_returns(self.config.station, self.air.wired_outputs)
        await self._question_during_music()
        await self._restart_for_panel(connected=False)
        self.assertEqual(await self._pump_invitations(), [])
        await self.finish_current()
        shared, = await self._pump_invitations()
        self.assertEqual(shared.args[3], "cue")
        self.assertEqual(shared.kwargs["context"], {"channel": "main"})

    async def test_prepared_wake_without_either_private_output_after_playout(self):
        self.air.wired_outputs.add("return-guest-c")
        self.store.configure_returns(self.config.station, self.air.wired_outputs)
        await self._question_during_music()
        await self.finish_current()
        await self._restart_for_panel(connected=False)
        self.assertEqual(await self._pump_invitations(), [])
        shared, = await self._pump_invitations()
        self.assertEqual(shared.args[3], "cue")

    async def test_prepared_wake_lost_return_receipt_never_switches_to_cue(self):
        self.air.wired_outputs.add("return-guest-c")
        self.store.configure_returns(self.config.station, self.air.wired_outputs)
        await self._question_during_music()
        first, = await self._pump_invitations(receipt=None)
        await self._restart_for_panel(connected=False)
        await self.finish_current()
        self.assertEqual(await self._pump_invitations(), [])
        self.now += 1
        self.assertEqual(await self._pump_invitations(), [])
        self.air.wired_outputs.add("return-guest-c")
        self.now += 1
        retry, = await self._pump_invitations()
        self.assertEqual(first.args[3], "return-guest-c")
        self.assertEqual(retry.args, first.args)

    async def test_prepared_wake_cancelled_during_send_cannot_move_to_a_new_wire(self):
        from signal_delivery import deliver_signal

        await self._question_during_music()
        original, = [s for s in self.store.due_signals(self.now, prepare_panel=True)
                     if s["kind"] == SignalKind.PANEL_ASK]
        # The receiver may retain the event before the worker gets a receipt.
        with patch("signal_delivery.deliver", side_effect=asyncio.CancelledError):
            with self.assertRaises(asyncio.CancelledError):
                await deliver_signal(self.air, self.root, 8935, "radio", original)
        await self._restart_for_panel(connected=False)
        await self.finish_current()
        self.assertEqual(await self._pump_invitations(), [])
        self.now += 1
        await self._restart_for_panel(connected=True)
        retry, = await self._pump_invitations()
        self.assertEqual(retry.args[3:5], (original["binding"], original["id"]))

    async def test_prepared_wake_cannot_fall_back_while_delivery_is_in_flight(self):
        from signal_delivery import deliver_signal

        await self._question_during_music()
        original, = [s for s in self.store.due_signals(self.now, prepare_panel=True)
                     if s["kind"] == SignalKind.PANEL_ASK]

        async def handoff(*args, **options):
            self.air.wired_outputs.remove("panel-guest-c")
            await self.finish_current()
            self.assertTrue(self.store.signal_pending(original["id"]))
            return "retained", False

        with patch("signal_delivery.deliver", handoff):
            await deliver_signal(self.air, self.root, 8935, "radio", original)
        self.assertFalse(self.store.signal_pending(original["id"]))
        self.assertEqual(await self._pump_invitations(), [])

    async def _start_question_during_attempt(self, failure):
        from signal_delivery import pump_signals_once

        await self._question_during_music()

        async def send(*args, **options):
            # A reinstall removed the panel output and the question airs mid-send.
            self.air.wired_outputs.remove("panel-guest-c")
            await self.finish_current()
            if failure is not None:
                raise failure
            return None, False

        with patch("signal_delivery.deliver", send):
            await pump_signals_once(self.store, self.root, 8935, "radio", air=self.air)
        self.now += 3
        sent = await self._pump_invitations()
        self.now += 3
        return [call.args[3] for call in sent + await self._pump_invitations()]

    async def test_prepared_wake_refused_as_its_question_starts_moves_to_the_cue_once(self):
        import patchbay_signal

        self.assertEqual(await self._start_question_during_attempt(patchbay_signal.NotSent()), ["cue"])

    async def test_prepared_wake_lost_receipt_as_its_question_starts_keeps_its_wire(self):
        self.assertEqual(await self._start_question_during_attempt(None), [])

    async def test_prepared_wake_held_off_air_keeps_its_reservation(self):
        from signal_delivery import _deliver_one_signal

        await self._question_during_music()
        pending, = [s for s in self.store.due_signals(self.now, prepare_panel=True)
                    if s["kind"] == SignalKind.PANEL_ASK]
        # The station leaves live mode between selection and delivery.
        with (patch.object(self.store, "mode", return_value=PlaybackMode.OFF),
              patch("signal_delivery.deliver") as send):
            await _deliver_one_signal(self.store, self.root, 8935, "radio", pending)
        send.assert_not_awaited()
        await self._restart_for_panel(connected=False)
        await self.finish_current()
        shared, = await self._pump_invitations()
        self.assertEqual(shared.args[3], "cue")

    async def _attempt_panel_wake(self, exit_code, *, response=b"\n000", spawn_error=None):
        import patchbay_signal
        from signal_delivery import deliver_signal

        pending, = [s for s in self.store.due_signals(self.now, prepare_panel=True)
                    if s["kind"] == SignalKind.PANEL_ASK]

        class NoResponse:
            returncode = exit_code

            async def communicate(self, _config):
                if isinstance(response, OSError):
                    raise response
                return response, b""

        with (patch.object(patchbay_signal, "signing_key", return_value=b"k" * 32),
              patch.object(patchbay_signal.shutil, "which", return_value="curl"),
              patch.object(patchbay_signal.asyncio, "create_subprocess_exec",
                           side_effect=spawn_error, return_value=NoResponse())):
            await deliver_signal(self.air, self.root, 8935, "radio", pending)
        return pending["id"]

    async def test_prepared_wake_can_switch_if_curl_cannot_start(self):
        await self._question_during_music()
        await self._attempt_panel_wake(None, spawn_error=FileNotFoundError())
        await self._restart_for_panel(connected=False)
        self.assertEqual(await self._pump_invitations(), [])
        await self.finish_current()
        shared, = await self._pump_invitations()
        self.assertEqual(shared.args[3], "cue")
        self.assertEqual(await self._pump_invitations(), [])

    async def test_prepared_wake_cannot_switch_after_a_pipe_error(self):
        await self._question_during_music()
        original = await self._attempt_panel_wake(1, response=BrokenPipeError())
        await self._restart_for_panel(connected=False)
        await self.finish_current()
        self.assertEqual(await self._pump_invitations(), [])
        self.now += 1
        await self._restart_for_panel(connected=True)
        retry, = await self._pump_invitations()
        self.assertEqual(retry.args[3:5], ("panel-guest-c", original))

    async def test_prepared_wake_can_switch_after_connection_refused(self):
        await self._question_during_music()
        await self._attempt_panel_wake(7)
        self.now += 2
        await self._attempt_panel_wake(7)
        await self._restart_for_panel(connected=False)
        self.assertEqual(await self._pump_invitations(), [])
        await self.finish_current()
        shared, = await self._pump_invitations()
        self.assertEqual(shared.args[3], "cue")
        self.assertEqual(shared.kwargs["context"], {"channel": "main"})

    async def _try_local_panel_attempts(self, count=MAX_SIGNAL_ATTEMPTS):
        self.store.db.execute("UPDATE tracks SET seconds=3600 WHERE id=?", (self.track["id"],))
        turn = await self._question_during_music()
        for _ in range(count):
            sid = await self._attempt_panel_wake(7)
            self.now = self.store.db.execute("SELECT next_attempt_at FROM signals WHERE id=?", (sid,)).fetchone()[0]
        self.assertLess(self.now, self.store.current_segment("main")["ends_at"])
        return turn["panel_ask"]["ask_id"], sid

    async def test_prepared_wake_withdrawal_during_the_last_connection_attempt(self):
        import patchbay_signal
        from signal_delivery import deliver_signal

        aid, sid = await self._try_local_panel_attempts(MAX_SIGNAL_ATTEMPTS - 1)
        last, = [s for s in self.store.due_signals(self.now, prepare_panel=True)
                 if s["kind"] == SignalKind.PANEL_ASK]

        async def refuse(*args, **options):
            await self.air.panel_withdraw(actor="guest-c", ask_id=aid)
            raise patchbay_signal.NotSent()

        with patch("signal_delivery.deliver", refuse):
            await deliver_signal(self.air, self.root, 8935, "radio", last)
        self.assertFalse(self.store.signal_pending(sid))
        await self._restart_for_panel(connected=False)
        await self.finish_current()
        self.assertEqual(await self._pump_invitations(), [])

    async def test_prepared_wake_withdrawal_closes_an_exhausted_local_reservation(self):
        aid, sid = await self._try_local_panel_attempts()
        self.assertFalse(self.store.signal_pending(sid))
        await self.air.panel_withdraw(actor="guest-c", ask_id=aid)
        await self._restart_for_panel(connected=False)
        await self.finish_current()
        self.assertEqual(await self._pump_invitations(), [])

    async def test_prepared_wake_repeated_local_failures_can_still_switch_at_airtime(self):
        await self._try_local_panel_attempts()
        await self._restart_for_panel(connected=False)
        self.assertEqual(await self._pump_invitations(), [])
        await self.finish_current()
        shared, = await self._pump_invitations()
        self.assertEqual(shared.args[3], "cue")
        self.assertEqual(await self._pump_invitations(), [])

    async def test_prepared_wake_partial_http_receipt_never_reopens_routing(self):
        original_turn = await self._question_during_music()
        original = await self._attempt_panel_wake(0, response=b'{"state":\n202')
        await self._restart_for_panel(connected=False)
        await self.finish_current()
        self.assertEqual(await self._pump_invitations(), [])
        self.assertTrue(self.store.signal_pending(original))
        await self.air.panel_withdraw(actor="guest-c", ask_id=original_turn["panel_ask"]["ask_id"])
        await self._restart_for_panel(connected=True)
        self.now += 1
        self.assertEqual(await self._pump_invitations(), [])

    async def test_prepared_wake_connection_refused_cannot_erase_an_earlier_timeout(self):
        await self._question_during_music()
        original = await self._attempt_panel_wake(28)
        self.now += 2
        self.assertEqual(await self._attempt_panel_wake(7), original)
        await self._restart_for_panel(connected=False)
        await self.finish_current()
        self.assertEqual(await self._pump_invitations(), [])
        self.now += 1
        await self._restart_for_panel(connected=True)
        retry, = await self._pump_invitations()
        self.assertEqual(retry.args[3:5], ("panel-guest-c", original))

    async def test_prepared_wake_missing_local_key_does_not_pin_an_unsent_invitation(self):
        import patchbay_signal
        from signal_delivery import pump_signals_once

        await self._question_during_music()
        with patch.object(patchbay_signal, "signing_key", side_effect=FileNotFoundError):
            await pump_signals_once(self.store, self.root, 8935, "radio", air=self.air)
        await self._restart_for_panel(connected=False)
        await self.finish_current()
        shared, = await self._pump_invitations()
        self.assertEqual(shared.args[3], "cue")

    async def test_prepared_wake_handoff_rolls_back_with_playout(self):
        await self._question_during_music()
        self.air.wired_outputs.remove("panel-guest-c")
        with self.assertRaisesRegex(RuntimeError, "rollback"):
            with self.store.transaction():
                await self.finish_current()
                raise RuntimeError("rollback")
        self.assertEqual(self.store.current_segment("main")["kind"], SegmentKind.TRACK)
        self.assertEqual(await self._pump_invitations(), [])
        await self.finish_current()
        shared, = await self._pump_invitations()
        self.assertEqual(shared.args[3], "cue")

    async def test_prepared_wake_waits_for_the_same_wire_after_a_lost_receipt(self):
        await self._question_during_music()
        first, = await self._pump_invitations(receipt=None)
        self.air.wired_outputs.remove("panel-guest-c")
        self.now += 3
        self.assertEqual(await self._pump_invitations(), [])
        await self.finish_current()
        self.assertEqual(await self._pump_invitations(), [])
        self.now += 1
        self.assertEqual(await self._pump_invitations(), [])
        self.air.wired_outputs.add("panel-guest-c")
        self.now += 1
        pending, = [s for s in self.store.due_signals(self.now) if s["kind"] == SignalKind.PANEL_ASK]
        self.assertEqual(pending["attempts"], 1)
        retried, = await self._pump_invitations()
        self.assertEqual(retried.args, first.args)
        self.assertEqual(retried.kwargs["context"], {"channel": "main"})
        self.assertEqual(await self._pump_invitations(), [])

    async def test_prepared_wake_wire_recovery_respects_the_live_deadline(self):
        await self._question_during_music()
        first, = await self._pump_invitations(receipt=None)
        self.air.wired_outputs.remove("panel-guest-c")
        await self.finish_current()
        self.assertEqual(await self._pump_invitations(), [])
        self.assertTrue(self.store.signal_pending(first.args[4]))
        self.air.wired_outputs.add("panel-guest-c")
        self.now += self.config.station.panel_ask_timeout_seconds
        self.assertEqual(await self._pump_invitations(), [])
        self.assertFalse(self.store.signal_pending(first.args[4]))

    async def test_withdrawal_cancels_a_prepared_wake_waiting_for_its_wire(self):
        turn = await self._question_during_music()
        first, = await self._pump_invitations(receipt=None)
        self.air.wired_outputs.remove("panel-guest-c")
        await self.finish_current()
        self.assertEqual(await self._pump_invitations(), [])
        self.assertTrue(self.store.signal_pending(first.args[4]))
        await self.air.panel_withdraw(actor="guest-c", ask_id=turn["panel_ask"]["ask_id"])
        self.air.wired_outputs.add("panel-guest-c")
        self.now += 1
        self.assertEqual(await self._pump_invitations(), [])
        self.assertFalse(self.store.signal_pending(first.args[4]))

    async def test_prepared_wake_keeps_the_named_return_when_only_the_panel_output_is_removed(self):
        self.air.wired_outputs.add("return-guest-c")
        self.store.configure_returns(self.config.station, self.air.wired_outputs)
        await self._question_during_music()
        self.air.wired_outputs.remove("panel-guest-c")
        self.store.configure_returns(self.config.station, self.air.wired_outputs)
        self.assertEqual(await self._pump_invitations(), [])
        self.assertFalse(inbox_payload(self.worker.air, "guest-c", "main", True)["questions"])
        await self.finish_current()
        call, = await self._pump_invitations()
        self.assertEqual(call.args[3], "return-guest-c")
        self.assertEqual(call.kwargs["context"], {"channel": "main"})
        self.assertEqual(await self._pump_invitations(), [])

    async def test_prepared_wake_resumes_a_superseded_invitation_on_its_original_wire(self):
        from signal_delivery import pump_signals_once

        self.air.wired_outputs.add("return-guest-c")
        self.store.configure_returns(self.config.station, self.air.wired_outputs)
        await self._question_during_music()
        before, = [s for s in self.store.due_signals(self.now, prepare_panel=True)
                   if s["kind"] == SignalKind.PANEL_ASK]
        self.store.fail_signal(before["id"], self.now, terminal="superseded")
        self.store.configure_returns(self.config.station, set())
        self.air.wired_outputs.discard("return-guest-c")
        await self.finish_current()
        after, = [s for s in self.store.due_signals(self.now) if s["kind"] == SignalKind.PANEL_ASK]
        for field in ("id", "binding", "return_binding", "payload_json", "created_at"):
            self.assertEqual(after[field], before[field])
        with patch("signal_delivery.deliver", return_value=("retained", False)) as send:
            await pump_signals_once(self.store, self.root, 8935, "radio", air=self.air)
            self.assertFalse(any(c.args[5] == SignalKind.PANEL_ASK for c in send.await_args_list))
            self.air.wired_outputs.add("return-guest-c")
            self.now += 1
            await pump_signals_once(self.store, self.root, 8935, "radio", air=self.air)
        self.assertEqual([c.args[3] for c in send.await_args_list if c.args[5] == SignalKind.PANEL_ASK],
                         ["return-guest-c"])

    async def test_prepared_wake_does_not_revive_a_withdrawn_question(self):
        turn = await self._question_during_music()
        before, = [s for s in self.store.due_signals(self.now, prepare_panel=True)
                   if s["kind"] == SignalKind.PANEL_ASK]
        self.store.fail_signal(before["id"], self.now, terminal="superseded")
        await self.air.panel_withdraw(actor="guest-c", ask_id=turn["panel_ask"]["ask_id"])
        await self.finish_current()
        self.assertFalse(self.store.signal_pending(before["id"]))
        self.assertIsNone(self.store.get_segment(turn["voice_segment"]["id"])["started_at"])

    async def test_receipt_mismatch_pins_the_return_and_recovers_on_the_same_wake(self):
        import patchbay_signal
        from signal_delivery import deliver_signal

        self.air.wired_outputs.add("return-guest-c")
        self.store.configure_returns(self.config.station, self.air.wired_outputs)
        await self._question_during_music()

        def pending():
            sig, = [s for s in self.store.due_signals(self.now, prepare_panel=True)
                    if s["kind"] == SignalKind.PANEL_ASK]
            return sig

        async def reporting():
            result = await self._call_op("radio_status", {"channel": "main"})
            return result["structuredContent"]["result"]["station"]["realtime"]["receipt_mismatches_pending"]

        first = pending()
        self.assertEqual(first["return_binding"], "return-guest-c")
        expected = patchbay_signal.event_id("radio", first["return_binding"], first["id"])
        wrong = patchbay_signal.event_id("radio", first["binding"], first["id"])
        replies = iter([
            ("retained", wrong), ("already_retained", wrong), ("already_retained", expected),
        ])
        sent = []

        class Receiver:
            returncode = 0

            async def communicate(self, data):
                sent.append(data)
                state, event = next(replies)
                return json.dumps({"state": state, "event_id": event}).encode() + b"\n202", b""

        with (patch.object(patchbay_signal, "signing_key", return_value=b"k" * 32),
              patch.object(patchbay_signal.shutil, "which", return_value="curl"),
              patch.object(patchbay_signal.asyncio, "create_subprocess_exec", return_value=Receiver()),
              self.assertLogs("radio", level="INFO") as logs):
            for attempt in (1, 2):
                await deliver_signal(self.air, self.root, 8935, "radio", pending())
                self.assertEqual(await reporting(), 1)
                row = self.store.db.execute("SELECT * FROM signals WHERE id=?", (first["id"],)).fetchone()
                self.assertIsNone(row["receipt_id"])
                self.assertIsNone(row["terminal_error"])
                self.assertIsNone(row["delivered_at"])
                self.assertEqual(row["attempts"], attempt)
                self.assertEqual((row["reserved"], row["return_binding"]), (0, "return-guest-c"))
                self.assertGreater(row["next_attempt_at"], self.now)
                self.now = row["next_attempt_at"]
            await deliver_signal(self.air, self.root, 8935, "radio", pending())
            self.assertEqual(await reporting(), 0)
        self.assertEqual(len(sent), 3)
        self.assertEqual(len(set(sent)), 1)
        self.assertEqual(self.store.db.execute(
            "SELECT receipt_id FROM signals WHERE id=?", (first["id"],)
        ).fetchone()[0], expected)
        self.assertEqual([r.levelname for r in logs.records], ["WARNING", "INFO"])
        for private in (first["id"], "guest-c", "어느 악기", "X-MASC-Signature", wrong, expected):
            self.assertNotIn(private, str(logs.output))

    async def test_superseded_receipt_mismatch_leaves_no_pending_alarm_or_recovery(self):
        import patchbay_signal
        from signal_delivery import deliver_signal

        turn = await self._question_during_music()
        first, = [s for s in self.store.due_signals(self.now, prepare_panel=True)
                  if s["kind"] == SignalKind.PANEL_ASK]
        with (patch("signal_delivery.deliver", side_effect=patchbay_signal.ReceiptMismatch()),
              self.assertLogs("radio", level="INFO") as logs):
            await deliver_signal(self.air, self.root, 8935, "radio", first)
            self.assertEqual(self.store.receipt_mismatches_pending(), 1)
            await self.air.panel_withdraw(actor="guest-c", ask_id=turn["panel_ask"]["ask_id"])
            self.now += 3
            retry, = [s for s in self.store.due_signals(self.now, prepare_panel=True)
                      if s["kind"] == SignalKind.PANEL_ASK]
            await deliver_signal(self.air, self.root, 8935, "radio", retry)
            self.assertFalse(self.store.signal_pending(first["id"]))
            self.store.mark_signal_delivered(first["id"], "late", self.now)
            self.assertEqual(self.store.receipt_mismatches_pending(), 0)
        self.assertEqual([r.levelname for r in logs.records], ["WARNING"])

    async def test_receipt_mismatch_survives_the_gap_between_private_and_live_attempts(self):
        import patchbay_signal
        from signal_delivery import deliver_signal

        self.store.db.execute("UPDATE tracks SET seconds=3600 WHERE id=?", (self.track["id"],))
        await self._question_during_music()

        def invitation():
            wake, = [s for s in self.store.due_signals(self.now, prepare_panel=True)
                     if s["kind"] == SignalKind.PANEL_ASK]
            return wake

        first = invitation()
        with (patch("signal_delivery.deliver", side_effect=patchbay_signal.ReceiptMismatch()),
              self.assertLogs("radio.store", level="WARNING") as logs):
            for _ in range(MAX_SIGNAL_ATTEMPTS):
                await deliver_signal(self.air, self.root, 8935, "radio", invitation())
                self.now = self.store.db.execute(
                    "SELECT next_attempt_at FROM signals WHERE id=?", (first["id"],)
                ).fetchone()[0]
            self.assertFalse(self.store.signal_pending(first["id"]))
            self.assertEqual(self.store.receipt_mismatches_pending(), 0)
            self.store.controller_attached()
            await self.finish_current()
            self.assertEqual(invitation()["id"], first["id"])
            self.assertEqual(self.store.receipt_mismatches_pending(), 1)
            await deliver_signal(self.air, self.root, 8935, "radio", invitation())
        self.assertEqual(len(logs.records), 1)

    def test_receipt_mismatch_keeps_paused_calls_when_another_wire_reports_a_problem(self):
        def news(key):
            return self.store.enqueue_signal(
                binding="news", kind=SignalKind.NEWSROOM_BRIEF, payload={"channel": "main"},
                dedup_key=key, coalesce_key="desk", restore_superseded=True, now=self.now,
            )

        def host_call():
            return self.store.enqueue_signal(
                binding="mic-host-a", kind=SignalKind.BREAK_DUE,
                payload={"channel": "main", "host": "host-a", "reason": "station_fill"},
                dedup_key="fill", now=self.now,
            )

        with self.assertLogs("radio.store", level="INFO") as logs:
            host, earlier = host_call(), news("A")
            self.store.note_receipt_mismatch(host)
            self.store.note_receipt_mismatch(earlier)
            self.store.retire_host_calls("main", "host-a", self.now)
            latest = news("B")
            self.assertEqual(self.store.receipt_mismatches_pending(), 0)
            self.store.note_receipt_mismatch(latest)
            self.assertEqual(self.store.receipt_mismatches_pending(), 1)
            self.assertEqual((host_call(), news("A")), (host, earlier))
            self.assertEqual(self.store.receipt_mismatches_pending(), 2)
            for sig in (host, earlier):
                self.store.note_receipt_mismatch(sig)
                self.store.mark_signal_delivered(sig, "accepted", self.now)
            self.assertEqual(self.store.receipt_mismatches_pending(), 0)
        self.assertEqual([r.levelname for r in logs.records], ["WARNING"] * 3 + ["INFO"] * 2)

    def test_receipt_mismatch_follows_a_reinstated_incoming_presenter(self):
        def prepare(name):
            self.store.prepare_incoming_shift(
                {"host": name, "channel": "main", "slot_start": int(self.now) + 90,
                 "slot_end": int(self.now) + 7290}, self.now,
            )
            sig, = [s for s in self.store.due_signals(self.now) if s["kind"] == SignalKind.SHIFT_PREPARE]
            return sig["id"]

        with self.assertLogs("radio.store", level="INFO") as logs:
            original = prepare("host-b")
            self.store.note_receipt_mismatch(original)
            replacement = prepare("host-a")
            self.assertEqual(self.store.receipt_mismatches_pending(), 0)
            self.store.note_receipt_mismatch(replacement)
            self.assertEqual(prepare("host-b"), original)
            self.assertEqual(self.store.receipt_mismatches_pending(), 1)
            self.store.mark_signal_delivered(original, "accepted", self.now)
            self.assertEqual(self.store.receipt_mismatches_pending(), 0)
        self.assertEqual([r.levelname for r in logs.records], ["WARNING", "WARNING", "INFO"])

    async def _withdraw_while_waiting_for_receipt(self, *, matches, reply=False, stop=False, decline=False):
        import patchbay_signal
        from signal_delivery import deliver_signal

        if reply:
            self.air.wired_outputs.add("return-host-a")
            self.store.configure_returns(self.config.station, self.air.wired_outputs)
        turn = await self._question_during_music()
        if decline:
            response = await self._call_keeper("guest-c", "radio_panel_reply", {
                "ask_id": turn["panel_ask"]["ask_id"], "decision": "decline",
            })
            self.assertFalse(response["isError"], response)
        elif reply:
            await self.answer_panel(turn)
        kind = SignalKind.PANEL_REPLY if reply else SignalKind.PANEL_ASK

        def invitation():
            wake, = [s for s in self.store.due_signals(self.now, prepare_panel=True)
                     if s["kind"] == kind]
            return wake

        async def delayed(_base, _port, station, wire, delivery, *_args, **_options):
            if stop:
                result = await self._call_keeper("host-a", "radio_control", {"channel": "main", "command": "stop"})
                self.assertFalse(result["isError"], result)
            else:
                await self.air.panel_withdraw(actor="guest-c", ask_id=turn["panel_ask"]["ask_id"])
            if not matches:
                raise patchbay_signal.ReceiptMismatch
            return patchbay_signal.event_id(station, wire, delivery), False

        with self.assertLogs("radio.store", level="INFO") as logs:
            with patch("signal_delivery.deliver", side_effect=patchbay_signal.ReceiptMismatch()):
                await deliver_signal(self.air, self.root, 8935, "radio", invitation())
            self.assertEqual(self.store.receipt_mismatches_pending(), 1)
            self.now += 3
            with patch("signal_delivery.deliver", delayed):
                await deliver_signal(self.air, self.root, 8935, "radio", invitation())
            self.assertEqual(self.store.receipt_mismatches_pending(), 0)
        self.assertEqual([r.levelname for r in logs.records], ["WARNING"])

    async def test_late_correct_receipt_after_withdrawal_does_not_announce_recovery(self):
        await self._withdraw_while_waiting_for_receipt(matches=True)

    async def test_late_receipt_mismatch_after_withdrawal_is_not_pending(self):
        await self._withdraw_while_waiting_for_receipt(matches=False)

    async def test_late_correct_receipt_for_a_retracted_reply_does_not_announce_recovery(self):
        await self._withdraw_while_waiting_for_receipt(matches=True, reply=True)

    async def test_late_receipt_mismatch_for_a_retracted_reply_is_not_pending(self):
        await self._withdraw_while_waiting_for_receipt(matches=False, reply=True)

    async def test_late_correct_receipt_after_a_stopped_reply_does_not_announce_recovery(self):
        await self._withdraw_while_waiting_for_receipt(matches=True, reply=True, stop=True)

    async def test_late_receipt_mismatch_after_a_stopped_decline_is_not_pending(self):
        await self._withdraw_while_waiting_for_receipt(matches=False, reply=True, stop=True, decline=True)

    async def test_only_a_retained_foreign_id_is_a_receipt_mismatch(self):
        import patchbay_signal

        class Receiver:
            returncode = 0

            async def communicate(self, _):
                return response, b""

        with (patch.object(patchbay_signal, "signing_key", return_value=b"k" * 32),
              patch.object(patchbay_signal.shutil, "which", return_value="curl"),
              patch.object(patchbay_signal.asyncio, "create_subprocess_exec", return_value=Receiver())):
            for response, terminal in [
                (b'incomplete\n202', False), (b'{"state":"retained"}\n202', False),
                (b'{"state":"retained","event_id":42}\n202', False),
                (b'{"state":"retained","event_id":""}\n202', False),
                (b'{"state":"accepted","event_id":"other"}\n202', False),
                (b'{"state":"retained","event_id":"other"}\n503', False),
                (b'{"state":"retained","event_id":"other"}\n409', True),
            ]:
                self.assertEqual(await patchbay_signal.deliver(
                    self.root, 8935, "radio", "mic-host-a", "d1", "radio_break_due",
                ), (None, terminal))
            response = b'{"state":"already_retained","event_id":"other"}\n202'
            with self.assertRaises(patchbay_signal.ReceiptMismatch):
                await patchbay_signal.deliver(
                    self.root, 8935, "radio", "mic-host-a", "d1", "radio_break_due",
                )

    async def test_prepared_wake_retries_the_same_signed_bytes_when_the_receipt_is_lost(self):
        import patchbay_signal
        from signal_delivery import deliver_signal

        await self._question_during_music()
        first, = [s for s in self.store.due_signals(self.now, prepare_panel=True)
                  if s["kind"] == SignalKind.PANEL_ASK]
        expected = patchbay_signal.event_id("radio", first["binding"], first["id"])
        sends = []

        class Receiver:
            def __init__(self, *args, **kwargs):
                self.timeout = args[args.index("--max-time") + 1]

            async def communicate(self, body):
                sends.append((self.timeout, body))
                self.returncode = 28 if len(sends) == 1 else 0
                return json.dumps({"state": "already_retained", "event_id": expected}).encode() + b"\n202", b""

        with (patch.object(patchbay_signal, "signing_key", return_value=b"k" * 32),
              patch.object(patchbay_signal.shutil, "which", return_value="curl"),
              patch.object(patchbay_signal.asyncio, "create_subprocess_exec", side_effect=Receiver)):
            await deliver_signal(self.air, self.root, 8935, "radio", first)
            await self.finish_current()
            retry, = [s for s in self.store.due_signals(self.now) if s["kind"] == SignalKind.PANEL_ASK]
            await deliver_signal(self.air, self.root, 8935, "radio", retry)
        self.assertEqual([t for t, _ in sends], ["5", "20"])
        self.assertEqual(sends[0][1], sends[1][1])
        self.assertFalse(self.store.signal_pending(first["id"]))

    async def test_prepared_wake_does_not_revive_a_permanent_rejection(self):
        await self._question_during_music()
        before, = [s for s in self.store.due_signals(self.now, prepare_panel=True)
                   if s["kind"] == SignalKind.PANEL_ASK]
        self.store.fail_signal(before["id"], self.now, terminal="rejected_or_unconfigured")
        await self.finish_current()
        rows = self.store.db.execute("SELECT id, terminal_error FROM signals WHERE kind=?", (SignalKind.PANEL_ASK,))
        self.assertEqual([tuple(row) for row in rows], [(before["id"], "rejected_or_unconfigured")])

    async def test_prepared_wake_late_failure_uses_the_live_retry_delay(self):
        from signal_delivery import deliver_signal

        await self._question_during_music()
        first, = [s for s in self.store.due_signals(self.now, prepare_panel=True)
                  if s["kind"] == SignalKind.PANEL_ASK]
        for _ in range(6):
            self.store.fail_signal(first["id"], self.now)
            self.now = self.store.db.execute("SELECT next_attempt_at FROM signals WHERE id=?",
                                             (first["id"],)).fetchone()[0]
        self.now = self.store.current_segment("main")["ends_at"] - 1
        pending, = [s for s in self.store.due_signals(self.now, prepare_panel=True)
                    if s["kind"] == SignalKind.PANEL_ASK]

        async def fail_after_playout(*args, **options):
            await self.finish_current()
            return None, False

        with patch("signal_delivery.deliver", fail_after_playout):
            await deliver_signal(self.air, self.root, 8935, "radio", pending)
        retried, = [s for s in self.store.due_signals(self.now + 2) if s["kind"] == SignalKind.PANEL_ASK]
        self.assertEqual((retried["id"], retried["attempts"]), (first["id"], pending["attempts"] + 1))
        self.assertEqual(retried["next_attempt_at"], self.now + 2)

    async def test_receipt_mismatch_stays_with_the_channel_until_the_last_request_is_closed(self):
        import patchbay_signal
        from signal_delivery import deliver_signal

        await self.air.tick(self.now)
        requests = []
        for name in ("A", "B"):
            item = self.store.add_listener_request(channel="main", listener_name=name, query_text=name)
            requests.append(item)
            self.air.notify_listener_request("main", item, self.now)

        async def pending():
            result = await self._call_op("radio_status", {"channel": "main"})
            return result["structuredContent"]["result"]["station"]["realtime"]["receipt_mismatches_pending"]

        def signal():
            wake, = [s for s in self.store.due_signals(self.now) if s["kind"] == SignalKind.LISTENER_REQUEST]
            return wake

        observations = []

        async def reply(_base, _port, station, wire, delivery, *_args, **_options):
            self.store.update_listener_request(requests[0]["id"], status=RequestStatus.DISMISSED)
            observations.append(await pending())
            return patchbay_signal.event_id(station, wire, delivery), False

        with self.assertLogs("radio.store", level="INFO") as logs:
            with patch("signal_delivery.deliver", side_effect=patchbay_signal.ReceiptMismatch()):
                await deliver_signal(self.air, self.root, 8935, "radio", signal())
            self.store.update_listener_request(requests[1]["id"], status=RequestStatus.DISMISSED)
            self.assertEqual(await pending(), 1)
            self.now += 3
            with patch("signal_delivery.deliver", reply):
                await deliver_signal(self.air, self.root, 8935, "radio", signal())
            self.assertEqual(observations, [0])
            self.assertEqual(await pending(), 0)
        self.assertEqual([r.levelname for r in logs.records], ["WARNING"])

    async def test_pausing_cannot_revive_a_mismatch_for_a_handled_listener_request(self):
        import patchbay_signal
        from signal_delivery import deliver_signal

        await self.air.tick(self.now)
        request = self.store.add_listener_request(channel="main", listener_name="A", query_text="One song")
        self.air.notify_listener_request("main", request, self.now)
        alert, = [s for s in self.store.due_signals(self.now) if s["kind"] == SignalKind.LISTENER_REQUEST]

        async def pending():
            result = await self._call_op("radio_status", {"channel": "main"})
            return result["structuredContent"]["result"]["station"]["realtime"]["receipt_mismatches_pending"]

        with patch("signal_delivery.deliver", side_effect=patchbay_signal.ReceiptMismatch()):
            await deliver_signal(self.air, self.root, 8935, "radio", alert)
        self.assertEqual(await pending(), 1)
        response = await self._call_keeper("host-a", "radio_request_reply", {
            "request_id": request["id"], "status": "dismissed",
        })
        self.assertFalse(response["isError"], response)
        self.assertEqual(await pending(), 0)
        await self._call_op("radio_control", {"channel": "main", "command": "pause"})
        self.assertEqual(self.store.mode(), PlaybackMode.OFF)
        self.assertEqual(await pending(), 0)

    async def test_paused_news_mismatch_ends_when_the_item_is_dismissed(self):
        import patchbay_signal
        from models import NewsroomKind, NewsroomStatus
        from signal_delivery import deliver_signal

        item = self.store.create_newsroom_item(channel="main", kind=NewsroomKind.PITCH, author="writer",
                                               title="Evening", body="An idea for tonight", now=self.now)
        self.store.enqueue_signal(
            binding="mic-host-a", kind=SignalKind.NEWSROOM_BRIEF,
            payload={"channel": "main", "recipient": "host-a", "item_id": item["id"]},
            dedup_key=item["id"], now=self.now,
        )
        alert, = [s for s in self.store.due_signals(self.now) if s["kind"] == SignalKind.NEWSROOM_BRIEF]
        with patch("signal_delivery.deliver", side_effect=patchbay_signal.ReceiptMismatch()):
            await deliver_signal(self.air, self.root, 8935, "radio", alert)
        await self._call_op("radio_control", {"channel": "main", "command": "pause"})
        self.assertEqual(self.store.receipt_mismatches_pending(self.air.receipt_current), 1)
        self.store.update_newsroom_item(item["id"], status=NewsroomStatus.DISMISSED, handled_by="host-a", now=self.now)
        self.assertEqual(self.store.receipt_mismatches_pending(self.air.receipt_current), 0)

    async def test_receipt_mismatch_check_cannot_block_a_verified_receipt(self):
        import patchbay_signal
        from signal_delivery import deliver_signal

        await self._question_during_music()
        wake, = [s for s in self.store.due_signals(self.now, prepare_panel=True)
                 if s["kind"] == SignalKind.PANEL_ASK]
        with (patch("signal_delivery.deliver", side_effect=patchbay_signal.ReceiptMismatch()),
              self.assertLogs("radio.store", level="WARNING")):
            await deliver_signal(self.air, self.root, 8935, "radio", wake)
        self.now += 3
        retry, = [s for s in self.store.due_signals(self.now, prepare_panel=True)
                  if s["kind"] == SignalKind.PANEL_ASK]
        expected = patchbay_signal.event_id("radio", retry["binding"], retry["id"])

        async def reply(*_args, **_kwargs):
            current.side_effect = ValueError("show has changed")
            return expected, False

        with (patch.object(self.air, "signal_current", wraps=self.air.signal_current) as current,
              patch("signal_delivery.deliver", reply)):
            await deliver_signal(self.air, self.root, 8935, "radio", retry)
        self.assertEqual(self.store.db.execute(
            "SELECT receipt_id FROM signals WHERE id=?", (wake["id"],)
        ).fetchone()[0], expected)

    async def test_pause_and_request_coalescing_do_not_drop_an_earlier_unanswered_song(self):
        import signal_delivery
        await self.air.tick(self.now)
        for name in ("A", "B"):
            request = self.store.add_listener_request(channel="main", listener_name=name, query_text=name)
            self.air.notify_listener_request("main", request, self.now)
        self.store.update_listener_request(request["id"], status=RequestStatus.DISMISSED)
        sig, = [s for s in self.store.due_signals(self.now) if s["kind"] == SignalKind.LISTENER_REQUEST]
        self.store.set_mode(PlaybackMode.OFF)
        with patch("signal_delivery.deliver", return_value=("webhook:example", False)) as delivery:
            await signal_delivery.deliver_signal(self.air, self.root, 8080, "radio", sig)
            delivery.assert_not_awaited()
            self.assertTrue(self.store.signal_pending(sig["id"]))
            self.store.set_mode(PlaybackMode.LIVE)
            await signal_delivery.deliver_signal(self.air, self.root, 8080, "radio", sig)
            delivery.assert_awaited_once()
            self.assertFalse(self.store.signal_pending(sig["id"]))
