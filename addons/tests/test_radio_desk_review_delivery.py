"""A review request reaches its editor once, and its receipt its author."""

import asyncio
import json
import math
import sqlite3
import subprocess
from unittest.mock import patch

from radio_fixture import _kst_ts
from air_signals import RecoveryExit, RecoveryFailure
from radio_script_desk_case import EDITOR, NOTE, REVISION, STATION, ScriptDeskCase
from models import ControlCommand, PlaybackMode, SegmentKind, SignalKind
from patchbay_signal import event_id
from protocol import stable_id
import radio_mcp
from signal_delivery import deliver_signal, pump_signals_once


class ReviewDelivery(ScriptDeskCase):
    async def _before_inbox_reset(self):
        ref = await self.draft()
        invitation, = self.store.due_signals(self.now)
        delivery = invitation["id"]
        earlier = "webhook:" + stable_id("lane-webhook-event-v1", "radio", "script_review", delivery)
        self.store.db.execute(
            "UPDATE radio_script_versions SET review_event_id=? WHERE script_id=? AND revision=?",
            (earlier, ref["script_id"], ref["revision"]),
        )
        return ref, delivery, earlier

    async def test_pending_review_keeps_its_delivery_across_the_inbox_reset(self):
        ref, delivery, earlier = await self._before_inbox_reset()
        self.store.fail_signal(delivery, self.now)
        self.now += self.cfg_live.station.pre_break_seconds
        await self.air.shutdown()
        self.open_worker()
        self.air.reconcile_on_boot()
        current = "webhook:" + stable_id("lane-webhook-named-v1", "radio", "script_review", delivery)
        self.assertEqual(self.event(ref), current)
        # The recipient may read the draft before the worker records the response.
        await self.call(EDITOR, "radio_scripts", grant=earlier, rejected=True)
        item = await self.call(EDITOR, "radio_scripts", grant=current)
        self.assertEqual(item["delivery"]["delivery_id"], delivery)
        self.assertEqual(item["delivery"]["attempts"], 1)
        with patch("signal_delivery.deliver", return_value=(current, False)):
            await pump_signals_once(self.store, self.root, 8935, "radio", air=self.air)
        outcome = await self.call(EDITOR, "radio_script_review", **ref, grant=current, decision="approve")
        self.assertEqual(outcome["state"], "queued")

    async def test_recovery_refuses_an_absent_station_and_invalid_station_inputs(self):
        from fed_program import run_fed

        empty = self.root / "new"
        empty.mkdir(mode=0o700)
        frame = {"at": self.now, "installation": "radio", "station_outputs": ["cue"]}

        async def recover(folder, request):
            return await asyncio.to_thread(
                run_fed, [self.air.companion, "radio-patchbay", "--recover", "--state", str(folder)],
                json.dumps(request).encode(), timeout=10,
            )

        missing = await recover(empty, frame)
        self.assertNotEqual(missing.returncode, 0)
        self.assertEqual(json.loads(missing.stdout), {"failed_at": "open_station"})
        self.assertEqual(list(empty.iterdir()), [])
        ref, _, earlier = await self._before_inbox_reset()
        for changes in ({"station_outputs": ["cue", "cue"]}, {"at": True}, {"installation": "../other"},
                        {"caller": "listener"}):
            with self.subTest(changes=changes):
                result = await recover(self.store.state_dir, {**frame, **changes})
                self.assertNotEqual(result.returncode, 0)
                self.assertEqual(json.loads(result.stdout), {"failed_at": "request"})
                stored = self.store.db.execute(
                    "SELECT review_event_id FROM radio_script_versions WHERE script_id=? AND revision=?",
                    (ref["script_id"], ref["revision"])).fetchone()[0]
                self.assertEqual(stored, earlier)

    async def test_only_an_expired_cancelled_voice_requires_the_script_copy(self):
        ref = await self.draft(track_id=None, text="오늘의 첫 소식입니다.")
        queued = await self.review(EDITOR, **ref, decision="approve")
        key = ref["script_id"]
        row = self.store.db.execute("SELECT copy_json FROM radio_script_versions WHERE script_id=?", (key,))
        previous, = row.fetchone()

        def state():
            return tuple(self.store.db.execute(
                "SELECT state, cancellation_reason FROM radio_scripts WHERE script_id=?", (key,),
            ).fetchone())

        # A station from before the joint transaction cancelled only the voice.
        cutoff = self.now - 7 * 86400
        self.store.db.execute(
            "UPDATE segments SET status='cancelled', started_at=NULL, created_at=? WHERE id=?",
            (cutoff, queued["voice_segment_id"]),
        )
        self.store.db.execute("UPDATE radio_script_versions SET copy_json='private broken copy' WHERE script_id=?", (key,))
        self.air.reconcile_on_boot(self.now)
        self.assertEqual(state(), ("queued", None))
        later = math.nextafter(self.now, math.inf)
        with self.assertRaises(RecoveryFailure) as failed:
            self.air.reconcile_on_boot(later)
        self.assertEqual(failed.exception.stage, "transaction")
        self.assertEqual(state(), ("queued", None))
        self.store.db.execute("UPDATE radio_script_versions SET copy_json=? WHERE script_id=?", (previous, key))
        self.air.reconcile_on_boot(later)
        self.assertEqual(state(), ("cancelled", "queue_expired"))

    async def test_an_unrecognised_or_contradictory_receipt_cannot_name_a_failure_stage(self):
        for status, frame in ((0, {"failed_at": "request"}), (1, {"recovered": True}),
                              (-9, {"recovered": True}), (-15, {"failed_at": "transaction"}),
                              (1, {"failed_at": "private content"}),
                              (1, {"failed_at": "open_station", "detail": "private content"})):
            reply = subprocess.CompletedProcess([], status, json.dumps(frame).encode(), b"private content")
            with self.subTest(status=status, frame=frame), patch("air_signals.run_fed", return_value=reply):
                with self.assertRaises(RecoveryExit) as failed:
                    self.air.reconcile_on_boot()
                self.assertEqual(failed.exception.returncode, status)
                self.assertNotIn("private content", str(failed.exception))

    async def test_recovery_exit_and_timeout_do_not_replay_or_report_a_stage(self):
        for status in (-9, 1, 2, 124):
            reply = subprocess.CompletedProcess([], status, b"", b"private content")
            with self.subTest(status=status), patch("air_signals.run_fed", return_value=reply) as run:
                with self.assertRaises(RecoveryExit) as failed:
                    self.air.reconcile_on_boot()
                run.assert_called_once()
                self.assertEqual(failed.exception.returncode, status)
                self.assertNotIn("private content", str(failed.exception))
        expired = subprocess.TimeoutExpired("private content", 10, output=b"private content")
        with patch("air_signals.run_fed", side_effect=expired) as run:
            with self.assertRaises(TimeoutError) as failure:
                self.air.reconcile_on_boot()
            run.assert_called_once()
            self.assertNotIn("private content", str(failure.exception))

    async def test_a_lost_boot_receipt_does_not_run_recovery_again_or_send_the_invitation(self):
        from fed_program import run_fed

        ref, delivery, earlier = await self._before_inbox_reset()
        current = event_id("radio", "script_review", delivery)

        def lose_receipt(command, data, **options):
            result = run_fed(command, data, **options)
            self.assertEqual(json.loads(result.stdout), {"recovered": True})
            return subprocess.CompletedProcess(command, 0, b'{"recovered":1}', b'')

        with patch("air_signals.run_fed", side_effect=lose_receipt) as repair:
            with self.assertRaises(RuntimeError):
                self.air.reconcile_on_boot()
            repair.assert_called_once()
        stored = self.store.db.execute(
            "SELECT review_event_id FROM radio_script_versions WHERE script_id=? AND revision=?",
            (ref["script_id"], ref["revision"])).fetchone()[0]
        self.assertNotEqual(current, earlier)
        self.assertEqual(stored, current)
        pending, = self.store.due_signals(self.now)
        self.assertEqual((pending["id"], pending["attempts"]), (delivery, 0))

    async def test_boot_rolls_back_the_queue_and_invitations_if_the_review_event_cannot_be_restored(self):
        ref, delivery, earlier = await self._before_inbox_reset()
        self.store.fail_signal(delivery, self.now)
        cutoff = self.now - self.store.AUDIO_RETENTION_SECONDS

        def question(thread, at):
            line = self.store.enqueue_segment(channel="cinema", kind=SegmentKind.VOICE, speaker="host-b",
                                              thread_id=thread, text="What did you hear?", duration=3, now=at)
            return self.store.create_panel_ask(ask_segment_id=line["id"], guest="guest-c", prompt=line["text"], now=at)

        def invite(ask, at, *, prepare=False):
            self.air._invite_panel(ask, at, prepare=prepare)
            row, = self.store.db.execute(
                "SELECT id FROM signals WHERE kind=? AND json_extract(payload_json, '$.ask_id')=?",
                (SignalKind.PANEL_ASK, ask["id"]))
            return row["id"]

        # The station lost the question before it could withdraw its invitation.
        lost = question("lost", cutoff - 1)
        withdrawn = invite(lost, cutoff - 1, prepare=True)
        self.store.db.execute("UPDATE segments SET status='cancelled' WHERE id=?", (lost["ask_segment_id"],))
        heard = question("heard", self.now - 3)
        self.store.start_segment(heard["ask_segment_id"], self.now - 3)
        self.store.finish_segment(heard["ask_segment_id"], now=self.now)
        pending = invite(heard, self.now)
        deferred = self.now + 1
        self.store.defer_signal(pending, deferred)

        # Both songs are exactly on the retention boundary. Only one needs the expired introduction.
        intro = self.store.enqueue_segment(channel="cinema", kind=SegmentKind.VOICE, speaker="host-b",
                                           text="Up next.", duration=2, now=cutoff - 1)
        song, standalone = [self.store.enqueue_segment(channel="cinema", kind=SegmentKind.TRACK,
                                                        track_id=self.track["id"], duration=self.track["seconds"],
                                                        now=cutoff) for _ in range(2)]
        self.store.attach_intro(song["id"], intro["id"])

        def notices():
            return {row["id"]: tuple(row)[1:] for row in self.store.db.execute(
                """SELECT id, attempts, next_attempt_at, delivered_at, terminal_error FROM signals
                   WHERE kind IN (?, ?)""", (SignalKind.PANEL_ASK, SignalKind.SCRIPT_REVIEW))}

        before = notices()
        self.assertEqual(before[pending], (0, deferred, None, None))
        self.assertEqual(before[withdrawn], (0, cutoff - 1, None, None))
        self.assertEqual(before[delivery][0], 1)
        self.assertGreater(before[delivery][1], self.now)

        def check(pair, lost_state, expected, event):
            for seg in (intro, song):
                saved = self.store.get_segment(seg["id"])
                self.assertEqual((saved["status"], saved["started_at"], saved["ends_at"]), (pair, None, None))
            self.assertEqual(self.store.get_segment(standalone["id"])["status"], "queued")
            ask = self.store.get_panel_ask(lost["id"])
            self.assertEqual((ask["state"], ask["decline_reason"]), lost_state)
            self.assertEqual(self.store.get_panel_ask(heard["id"])["state"], "open")
            self.assertEqual(notices(), expected)
            row = self.store.db.execute(
                "SELECT review_event_id FROM radio_script_versions WHERE script_id=? AND revision=?",
                (ref["script_id"], ref["revision"])).fetchone()
            self.assertEqual(row["review_event_id"], event)

        # The recovery writer uses a separate connection. Reject its last update
        # only once all three preceding changes are visible inside the transaction.
        self.store.db.execute("""
            CREATE TRIGGER reject_restored_review AFTER UPDATE OF review_event_id ON radio_script_versions
            WHEN OLD.review_event_id IS NOT NEW.review_event_id
              AND EXISTS (SELECT 1 FROM track_intros JOIN segments ON id=track_segment_id WHERE status='cancelled')
              AND EXISTS (SELECT 1 FROM panel_asks WHERE state='withdrawn' AND decline_reason='queue_expired')
              AND EXISTS (SELECT 1 FROM signals WHERE kind='radio_panel_ask' AND terminal_error IS NULL
                          AND live_retry_base IS NOT NULL AND next_attempt_at=created_at)
            BEGIN SELECT RAISE(ABORT, 'cannot restore review'); END
        """)
        try:
            with self.assertRaises(RecoveryFailure) as failed:
                self.air.reconcile_on_boot()
            self.assertEqual(failed.exception.stage, "transaction")
            check("queued", ("open", None), before, earlier)
        finally:
            self.store.db.execute("DROP TRIGGER reject_restored_review")

        await self.air.shutdown()
        self.open_worker()
        expected = {delivery: before[delivery], pending: (0, self.now, None, None),
                    withdrawn: (0, cutoff - 1, None, "panel_withdrawn")}
        current = event_id("radio", "script_review", delivery)
        for _ in range(2):
            self.air.reconcile_on_boot(self.now)
            check("cancelled", ("withdrawn", "queue_expired"), expected, current)

    async def test_retained_review_after_inbox_reset_waits_for_explicit_redispatch(self):
        ref, delivery, earlier = await self._before_inbox_reset()
        self.store.mark_signal_delivered(delivery, earlier, self.now)
        await self.air.shutdown()
        self.open_worker()
        self.air.reconcile_on_boot()
        self.assertIsNone(self.event(ref))
        replaced = await self.call("host-a", "radio_script_redispatch", **ref, delivery_id=delivery)
        new_id = replaced["delivery"]["delivery_id"]
        self.assertNotEqual(new_id, delivery)
        self.assertEqual(self.event(ref), "webhook:" + stable_id("lane-webhook-named-v1", "radio", "script_review", new_id))
        self.assertEqual(self.store.db.execute("SELECT receipt_id FROM signals WHERE id=?", (delivery,)).fetchone()[0],
                         earlier)
        await self.call(EDITOR, "radio_scripts", grant=earlier, rejected=True)

    def recover_reviews(self):
        self.cfg.write_text(self.cfg.read_text().replace("[station]", "[station]\nrecover_unread_reviews = true"))
        self.cfg_live.reload_strict()
        self.air.controller_attached()

    async def test_unread_review_handoff_uses_controller_order_after_clock_correction(self):
        self.recover_reviews()
        ref = await self.draft()
        original = self.event(ref)
        request, = [s for s in self.store.due_signals(self.now) if s["kind"] == SignalKind.SCRIPT_REVIEW]
        self.now -= 1
        self.store.mark_signal_delivered(request["id"], original, self.now)
        self.now -= 1
        self.air.controller_attached()
        await self.air.tick()
        self.assertIsNotNone(self.event(ref))
        again, _ = self.retain_review(ref)
        self.assertNotEqual(again, original)
        self.now += 3
        self.air.controller_attached()
        await self.air.tick()
        self.assertIsNone(self.event(ref))
        await self.call(EDITOR, "radio_script_review", grant=again, **ref, decision="approve")

    async def test_unread_review_survives_failed_pause_and_outer_channel_stop(self):
        self.recover_reviews()
        ref = await self.draft()
        original, _ = self.retain_review(ref)
        db = self.store.db
        db.executescript("""
            CREATE TEMP TABLE parent(id INTEGER PRIMARY KEY);
            CREATE TEMP TABLE child(id INTEGER REFERENCES parent(id) DEFERRABLE INITIALLY DEFERRED);
            CREATE TEMP TRIGGER reject_pause AFTER UPDATE OF value ON meta WHEN NEW.key='mode'
              BEGIN INSERT INTO child VALUES(1); END;
            CREATE TEMP TRIGGER reject_cancel AFTER UPDATE OF state ON radio_scripts WHEN NEW.state='cancelled'
              BEGIN INSERT INTO child VALUES(2); END;
        """)
        for command in (ControlCommand.PAUSE, ControlCommand.STOP):
            with self.assertRaises(sqlite3.IntegrityError):
                await self.air.control(command=command, actor=None, channel="main")
            self.assertFalse(db.in_transaction)
            self.assertEqual(self.store.mode(), PlaybackMode.LIVE)
            self.assertEqual(self.air.scripts._get(ref["script_id"])["review_event_id"], original)
        self.air.controller_attached()
        await self.air.tick()
        self.assertIsNotNone(self.event(ref))
        again, _ = self.retain_review(ref)
        self.assertNotEqual(again, original)
        await self.call(EDITOR, "radio_script_review", grant=again, **ref, decision="approve")

    async def test_unread_review_ignores_rolled_back_nested_receipt(self):
        self.recover_reviews()
        ref = await self.draft()
        with self.store.transaction():
            with self.assertRaises(sqlite3.IntegrityError):
                with self.store.transaction():
                    original, _ = self.retain_review(ref)
                    raise sqlite3.IntegrityError
        self.air.controller_attached()
        await self.air.tick()
        self.assertEqual(self.event(ref), original)
        self.retain_review(ref)
        self.air.controller_attached()
        await self.air.tick()
        self.assertIsNotNone(self.event(ref))
        again, _ = self.retain_review(ref)
        self.assertNotEqual(again, original)

    async def test_unread_review_retry_after_commit_failure(self):

        self.recover_reviews()
        ref = await self.draft()
        original, _ = self.retain_review(ref)
        db = self.store.db
        db.execute("CREATE TEMP TABLE parent(id INTEGER PRIMARY KEY)")
        db.execute("CREATE TEMP TABLE child(id INTEGER REFERENCES parent(id) DEFERRABLE INITIALLY DEFERRED)")
        retire = self.air.scripts._retire_calls

        def before_commit(row, now):
            result = retire(row, now)
            db.execute("INSERT INTO child VALUES(1)")
            self.assertIsNotNone(self.event(ref))
            return result

        self.air.controller_attached()
        with patch.object(self.air.scripts, "_retire_calls", side_effect=before_commit), \
             patch.object(self.air, "_clear_host_deadlines", wraps=self.air._clear_host_deadlines) as cleared:
            with self.assertRaises(sqlite3.IntegrityError):
                self.air.scripts.reconcile("main", self.now)
            cleared.assert_not_called()
        self.assertFalse(db.in_transaction)
        self.assertIsNone(self.event(ref))
        self.assertEqual(self.air.scripts._get(ref["script_id"])["review_event_id"], original)
        await self.air.tick()
        self.assertIsNotNone(self.event(ref))
        again, _ = self.retain_review(ref)
        self.assertNotEqual(again, original)
        self.air.controller_attached()
        await self.air.tick()
        self.assertIsNone(self.event(ref))
        await self.call(EDITOR, "radio_script_review", grant=original, **ref, decision="approve", rejected=True)
        await self.call(EDITOR, "radio_script_review", grant=again, **ref, decision="approve")

    async def test_recover_unread_review_after_controller_replacement_once(self):
        self.recover_reviews()
        ref = await self.draft()
        original, delivery = self.retain_review(ref)
        await self.call("host-a", "radio_scripts", script_id=ref["script_id"])
        await self.call(None, "radio_scripts", script_id=ref["script_id"])
        await self.call(EDITOR, "radio_scripts", grant=original, before_revision=1)
        self.now += 10
        await self.air.tick()
        self.assertIsNone(self.event(ref))
        self.air.controller_attached()
        await self.air.tick()
        again, second = self.retain_review(ref)
        self.assertNotEqual(original, again)
        self.assertNotEqual(delivery, second)
        self.assertEqual(self.store.db.execute("SELECT receipt_id FROM signals WHERE id=?", (delivery,)).fetchone()[0],
                         original)
        self.air.controller_attached()
        await self.air.tick()
        self.assertIsNone(self.event(ref))
        await self.call(EDITOR, "radio_scripts", grant=original, rejected=True)
        await self.call(EDITOR, "radio_script_review", grant=original, **ref, decision="approve", rejected=True)
        approved = await self.call(EDITOR, "radio_script_review", grant=again, **ref, decision="approve")
        self.assertEqual(approved["state"], "queued")
        await self.call(EDITOR, "radio_script_review", grant=again, **ref, decision="approve", rejected=True)

    async def test_recover_unread_review_preserves_panel_pair_and_consent(self):
        question = await self.review_invitation()
        self.recover_reviews()
        ref = await self.answer_draft(question, text="같은 박자도 다르게 들리죠.")
        original, _ = self.retain_review(ref)
        self.now += 27
        self.air.controller_attached()
        await self.air.tick()
        revised, _ = self.retain_review(ref)
        self.assertNotEqual(revised, original)
        await self.call(EDITOR, "radio_scripts", grant=original, rejected=True)
        view = await self.call(EDITOR, "radio_scripts", grant=revised)
        self.assertEqual(view["panel_ask_id"], question["ask_id"])
        self.assertEqual(view["history"][0]["copy"]["text"], "같은 박자도 다르게 들리죠.")
        self.assertEqual(self.store.current_segment()["kind"], "track")
        approved = await self.call(EDITOR, "radio_script_review", grant=revised, **ref,
                                   feedback="앞선 질문의 박자에 답합니다.", decision="approve")
        saved = self.store.get_panel_ask(question["ask_id"])
        self.assertEqual(saved["reply_segment_id"], approved["voice_segment_id"])
        self.assertEqual(self.store.get_segment(saved["reply_segment_id"])["thread_id"], question["thread_id"])
        self.assertEqual(self.store.current_segment()["kind"], "track")

    async def test_recover_unread_review_leaves_opened_copy_with_editor(self):
        self.recover_reviews()
        ref = await self.draft()
        grant, _ = self.retain_review(ref)
        await self.call(EDITOR, "radio_scripts", grant=grant)
        self.air.controller_attached()
        await self.air.tick()
        self.assertIsNone(self.event(ref))
        await self.call(EDITOR, "radio_script_review", grant=grant, **ref, decision="revise", feedback=NOTE)
        self.air.controller_attached()
        await self.air.tick()
        self.assertIsNone(self.event(ref))

    async def test_recover_unread_review_leaves_inflight_approval_alone(self):
        self.recover_reviews()
        ref = await self.draft()
        grant, _ = self.retain_review(ref)

        def during_render():
            self.air.controller_attached()
            self.air.scripts.reconcile("main", self.now)

        self.voice.on_before_finish = during_render
        approved = await self.call(EDITOR, "radio_script_review", grant=grant, **ref, decision="approve")
        self.assertEqual(approved["state"], "queued")
        self.assertIsNone(self.event(ref))

    async def test_recover_unread_review_requires_retention_before_reconnect(self):
        self.recover_reviews()
        ref = await self.draft()
        first = self.event(ref)
        self.air.controller_attached()
        # The new controller received the acknowledgment. Clocks may tie.
        grant, _ = self.retain_review(ref)
        self.assertEqual(grant, first)
        await self.air.tick()
        self.assertIsNone(self.event(ref))
        await self.call(EDITOR, "radio_scripts", grant=grant)

    async def test_recover_unread_review_opt_in_and_restart_boundaries(self):
        self.air.controller_attached()
        ref = await self.draft()
        grant, _ = self.retain_review(ref)
        self.air.controller_attached()
        await self.air.tick()
        self.assertIsNone(self.event(ref))
        self.recover_reviews()
        await self.air.tick()
        self.assertIsNone(self.event(ref))
        await self.air.shutdown()
        self.open_worker()
        self.air.controller_attached()
        self.air.controller_attached()
        await self.air.tick()
        self.assertIsNone(self.event(ref))
        await self.call(EDITOR, "radio_scripts", grant=grant)

    async def test_recover_unread_review_respects_explicit_dispatch_and_withdrawal(self):
        self.recover_reviews()
        ref = await self.draft()
        _, delivery = self.retain_review(ref)
        await self.call("host-a", "radio_script_redispatch", **ref, delivery_id=delivery)
        second, _ = self.retain_review(ref)
        self.air.controller_attached()
        await self.air.tick()
        self.assertIsNone(self.event(ref))
        await self.call(EDITOR, "radio_scripts", grant=second)
        await self.call("host-a", "radio_script_cancel", **ref)
        next_ref = await self.draft(track_id=None, text="아직 소개하지 않은 노래가 있어요.")
        recalled, _ = self.retain_review(next_ref)
        await self.call("host-a", "radio_script_cancel", **next_ref)
        self.air.controller_attached()
        await self.air.tick()
        self.assertIsNone(self.event(next_ref))
        await self.call(EDITOR, "radio_scripts", grant=recalled, rejected=True)

    async def test_recover_unread_review_skips_receipt_settled_by_new_controller_on_same_tick(self):
        self.recover_reviews()
        ref = await self.draft()
        original = self.event(ref)
        self.air.controller_attached()
        self.assertEqual(self.retain_review(ref)[0], original)
        await self.air.tick()
        self.assertIsNone(self.event(ref))
        self.air.controller_attached()
        await self.air.tick()
        replacement = self.event(ref)
        self.assertIsNotNone(replacement)
        self.assertNotEqual(replacement, original)

    async def test_recover_unread_review_skips_an_expired_programme(self):
        self.recover_reviews()
        ref = await self.draft()
        grant, _ = self.retain_review(ref)
        self.now += 86400
        self.air.controller_attached()
        await self.air.tick()
        self.assertIsNone(self.event(ref))
        await self.call(EDITOR, "radio_scripts", grant=grant, rejected=True)
        view = await self.call("host-a", "radio_scripts", script_id=ref["script_id"])
        self.assertEqual(view["state"], "cancelled")

    async def test_recover_unread_review_does_not_carry_across_a_pause(self):
        self.recover_reviews()
        ref = await self.draft()
        grant, _ = self.retain_review(ref)
        self.store.set_mode(PlaybackMode.REHEARSAL, now=self.now)
        self.air.controller_attached()
        await self.air.tick()
        self.store.set_mode(PlaybackMode.LIVE, now=self.now)
        await self.air.tick()
        self.assertIsNone(self.event(ref))
        await self.call(EDITOR, "radio_scripts", grant=grant)

    async def test_recover_unread_review_respects_disconnected_route(self):
        self.recover_reviews()
        ref = await self.draft()
        grant, _ = self.retain_review(ref)
        self.air.wired_outputs.remove("script_review")
        self.air.controller_attached()
        await self.air.tick()
        self.air.wired_outputs.add("script_review")
        await self.air.tick()
        self.assertIsNone(self.event(ref))
        await self.call(EDITOR, "radio_scripts", grant=grant, rejected=True)
        detail = await self.call("host-a", "radio_scripts", script_id=ref["script_id"])
        self.assertEqual(detail["state"], "cancelled")

    async def test_recover_unread_review_does_not_replace_a_mismatched_receipt(self):
        self.recover_reviews()
        ref = await self.draft()
        grant = self.event(ref)
        request, = [s for s in self.store.due_signals(self.now) if s["kind"] == SignalKind.SCRIPT_REVIEW]
        self.store.mark_signal_delivered(request["id"], "different", self.now)
        self.air.controller_attached()
        await self.air.tick()
        self.assertIsNone(self.event(ref))
        detail = await self.call("host-a", "radio_scripts", script_id=ref["script_id"])
        self.assertEqual(detail["delivery"]["delivery_id"], request["id"])
        self.assertEqual(grant, event_id("radio", "script_review", request["id"]))

    async def test_recover_unread_review_stops_when_switched_off(self):
        self.recover_reviews()
        ref = await self.draft()
        grant, _ = self.retain_review(ref)
        self.cfg.write_text(STATION)
        self.cfg_live.reload_strict()
        self.air.controller_attached()
        await self.air.tick()
        self.recover_reviews()
        await self.air.tick()
        self.assertIsNone(self.event(ref))
        await self.call(EDITOR, "radio_scripts", grant=grant)

    async def test_recover_unread_review_releases_withdrawn_guest_without_transport_receipt(self):
        ask = await self.review_invitation()
        self.recover_reviews()
        ref = await self.answer_draft(ask)
        self.assertIsNotNone(self.event(ref))
        await self.call("guest-c", "radio_panel_withdraw", ask_id=ask["ask_id"])
        self.air.scripts.reconcile("main", self.now)
        self.assertNotIn(ref["script_id"], self.store.unread_reviews)
        self.air.controller_attached()
        await self.air.tick()
        self.assertIsNone(self.event(ref))

    async def test_recover_unread_review_separates_simultaneous_panel_and_host_queues(self):
        ask = await self.review_invitation()
        self.recover_reviews()
        guest = await self.answer_draft(ask)
        old_guest, _ = self.retain_review(guest)
        host = await self.draft(track_id=None, text="다음 방송 소식입니다.")
        old_host, _ = self.retain_review(host)
        await self.call(EDITOR, "radio_scripts", grant=old_host)
        self.air.controller_attached()
        self.air.scripts.reconcile("main", self.now)
        self.assertIsNone(self.event(host))
        new_guest, _ = self.retain_review(guest)
        self.assertNotEqual(old_guest, new_guest)
        await self.call(EDITOR, "radio_scripts", grant=old_guest, rejected=True)
        await self.call(EDITOR, "radio_scripts", grant=old_host)
        await self.call(EDITOR, "radio_scripts", grant=new_guest)

    async def test_recover_unread_review_does_not_count_the_bulletin_source_as_editor(self):
        self.enable_newsroom()
        self.recover_reviews()
        item = await self.call("writer", "radio_newsroom", action="submit", kind="bulletin", channel="main",
                               title="주말 공지", body="내일 공연은 한 시간 늦게 시작합니다.")
        draft = await self.call("producer", "radio_newsroom", action="resolve", item_id=item["item"]["id"],
                                air_now=True, consent=True)
        ref = {"script_id": draft["script_id"], "revision": 1}
        original, _ = self.retain_review(ref)
        await self.call("writer", "radio_scripts", grant=original)
        await self.call("writer", "radio_script_review", grant=original, **ref, decision="approve", rejected=True)
        self.air.controller_attached()
        await self.air.tick()
        replacement, _ = self.retain_review(ref)
        self.assertNotEqual(original, replacement)

    async def send_review_frame(self, grant, send, *, limit=524288):
        args = {"tool": "radio_scripts", "arguments": {"webhook_event_id": grant}, "webhook_event_id": grant,
                "caller": {"kind": "keeper", "name": EDITOR}}
        request = {"jsonrpc": "2.0", "id": 1, "method": "tools/call",
                   "params": {"name": "lane_call", "arguments": args}}
        reader = asyncio.StreamReader()
        reader.feed_data(radio_mcp.frame_bytes(request))
        reader.feed_eof()
        await radio_mcp.serve_frames(reader, send, self.worker, limit, "radio", "test")

    async def test_recover_unread_review_after_broken_output(self):
        self.recover_reviews()
        ref = await self.draft()
        grant, _ = self.retain_review(ref)
        frames = []

        async def interrupted(frame):
            frames.append(json.loads(frame))
            raise BrokenPipeError

        await self.send_review_frame(grant, interrupted)
        self.assertEqual(frames[0]["result"]["structuredContent"]["script_id"], ref["script_id"])
        self.air.controller_attached()
        await self.air.tick()
        self.assertNotEqual(self.retain_review(ref)[0], grant)

    async def test_recover_unread_review_after_oversized_frame(self):
        self.recover_reviews()
        ref = await self.draft()
        grant, _ = self.retain_review(ref)
        frames = []

        async def send(frame):
            frames.append(json.loads(frame))

        await self.send_review_frame(grant, send, limit=256)
        self.assertEqual(frames[0]["error"]["code"], -32603)
        self.air.controller_attached()
        await self.air.tick()
        self.assertNotEqual(self.retain_review(ref)[0], grant)

    async def test_recover_unread_review_counts_successful_frame(self):
        self.recover_reviews()
        ref = await self.draft()
        grant, _ = self.retain_review(ref)
        frames = []

        async def send(frame):
            frames.append(json.loads(frame))

        await self.send_review_frame(grant, send)
        self.assertEqual(frames[0]["result"]["structuredContent"]["history"][0]["revision"], ref["revision"])
        self.air.controller_attached()
        await self.air.tick()
        self.assertIsNone(self.event(ref))
        await self.call(EDITOR, "radio_scripts", grant=grant)

    async def test_recover_unread_review_when_the_old_frame_finishes_after_a_controller_change(self):
        self.recover_reviews()
        ref = await self.draft()
        grant, _ = self.retain_review(ref)

        async def send(frame):
            self.assertEqual(json.loads(frame)["result"]["structuredContent"]["script_id"], ref["script_id"])
            self.air.controller_attached()

        await self.send_review_frame(grant, send)
        await self.air.tick()
        self.assertNotEqual(self.retain_review(ref)[0], grant)

    async def test_recover_unread_review_after_probe_fails_during_the_first_read(self):
        self.recover_reviews()
        ref = await self.draft()
        grant, _ = self.retain_review(ref)
        from search import AutomaticFiles

        init = AutomaticFiles.__init__

        def require_probe(files, *args, **kwargs):
            init(files, *args, **kwargs)
            files.pending[("track", None, None)] = None

        with patch.object(AutomaticFiles, "__init__", require_probe), \
                patch.object(AutomaticFiles, "verify", side_effect=OSError) as verify:
            await self.call(EDITOR, "radio_scripts", grant=grant, rejected=True)
            verify.assert_awaited_once()
        self.air.controller_attached()
        await self.air.tick()
        self.assertNotEqual(self.retain_review(ref)[0], grant)

    async def test_only_an_explicit_current_redispatch_replaces_the_review_grant(self):
        ref = await self.draft()
        pending = await self.call("host-a", "radio_scripts", script_id=ref["script_id"])
        key = pending["delivery"]["delivery_id"]
        await self.call("host-a", "radio_script_redispatch", **ref, delivery_id=key, rejected=True)
        first, delivery = self.retain_review(ref)
        self.assertEqual(key, delivery)
        self.now += self.cfg_live.station.pre_break_seconds + self.cfg_live.station.standby_failover_seconds
        await self.air.tick()
        self.assertIsNone(self.event(ref))
        await self.call(EDITOR, "radio_scripts", grant=first)
        await self.call("host-b", "radio_script_redispatch", **ref, delivery_id=key, rejected=True)
        await self.call("host-a", "radio_script_redispatch", **ref, delivery_id="wrong", rejected=True)
        replaced = await self.call("host-a", "radio_script_redispatch", **ref, delivery_id=key)
        self.assertNotEqual(replaced["delivery"]["delivery_id"], key)
        await self.call(None, "radio_script_redispatch", **ref, delivery_id=key, rejected=True)
        second, next_key = self.retain_review(ref)
        self.assertNotEqual(first, second)
        # A withdrawal further back in the programme must not revive the initial grant.
        behind = await self.draft(track_id=None, text="More.")
        await self.call("host-a", "radio_script_cancel", **behind)
        await self.air.shutdown()
        self.open_worker()
        self.air.reconcile_on_boot()
        await self.call(EDITOR, "radio_scripts", grant=first, rejected=True)
        await self.call(EDITOR, "radio_script_review", **ref, grant=first, decision="approve", rejected=True)
        await self.call("host-a", "radio_script_review", **ref, grant=second, decision="approve", rejected=True)
        current = await self.call("night-editor", "radio_scripts", grant=second)
        self.assertEqual(current["history"], pending["history"])
        approved = await self.call("night-editor", "radio_script_review", **ref, grant=second, decision="approve")
        self.assertEqual(approved["state"], "queued")
        await self.call(None, "radio_script_redispatch", **ref, delivery_id=next_key, rejected=True)
        self.assertEqual(len(self.voice.calls), 1)
        self.assertEqual(self.store.next_queued()["track_id"], self.track["id"])

    async def test_redispatch_while_rendering_revokes_only_the_uncommitted_decision(self):
        ref = await self.draft()
        original, delivery = self.retain_review(ref)
        self.voice.on_before_finish = lambda: self.air.scripts.redispatch(
            None, ref["script_id"], ref["revision"], delivery,
        )
        await self.call(EDITOR, "radio_script_review", **ref, grant=original, decision="approve", rejected=True)
        self.assertFalse(self.store.queued_segments())
        self.assertIsNone(self.store.current_segment())
        self.assertFalse(list(self.store.audio_dir.iterdir()))
        self.voice.on_before_finish = None
        await self.review("night-editor", **ref, decision="revise", feedback=NOTE)
        await self.call("host-a", "radio_script_redispatch", **ref, delivery_id=delivery, rejected=True)

    async def test_redispatch_waits_for_live_and_transport_retry_keeps_its_identity(self):
        ref = await self.draft()
        original, delivery = self.retain_review(ref)
        self.store.set_mode(PlaybackMode.OFF)
        await self.call(None, "radio_script_redispatch", **ref, delivery_id=delivery, rejected=True)
        self.store.set_mode(PlaybackMode.LIVE)
        await self.call(None, "radio_script_redispatch", **ref, delivery_id=delivery)
        invitation, = self.store.due_signals(self.now)
        replacement = self.event(ref)
        self.assertNotEqual(original, replacement)
        with patch("signal_delivery.deliver", return_value=(None, False)) as send:
            await pump_signals_once(self.store, self.root, 8935, "radio", air=self.air)
        self.assertEqual(send.call_args.kwargs["script_ref"], {**ref, "channel": "main"})
        self.now += self.cfg_live.station.pre_break_seconds
        retry, = self.store.due_signals(self.now)
        self.store.set_mode(PlaybackMode.REHEARSAL)
        self.assertFalse(self.store.due_signals(self.now))
        with patch("signal_delivery.deliver") as send:
            await deliver_signal(self.air, self.root, 8935, "radio", retry)
        send.assert_not_called()
        self.store.set_mode(PlaybackMode.LIVE)
        self.assertEqual(self.event(ref), replacement)
        with patch("signal_delivery.deliver", return_value=(replacement, False)) as send:
            await pump_signals_once(self.store, self.root, 8935, "radio", air=self.air)
        self.assertEqual(send.call_args.args[4], invitation["id"])
        self.assertTrue(send.call_args.kwargs["retry"])

    async def test_restart_retires_previously_issued_calls_during_review(self):
        await self.advance_failover()
        offer, = self.store.open_standby_offers(channel="main", active_at=self.now)
        # A previous worker persisted the script but left its calls active.
        with patch.object(self.store, "retire_host_calls"):
            await self.draft(text="The presenter is here.", track_id=None)
        self.assertTrue(self.main_wakes())
        await self.air.shutdown()
        self.open_worker()
        self.air.reconcile_on_boot()
        self.assertEqual(self.store.get_standby_offer(offer["id"])["state"], "cancelled")
        self.assertEqual(self.main_wakes(), [])

    async def test_changes_requested_at_the_front_requires_the_presenter(self):
        first = await self.draft(text="First.", track_id=None)
        await self.draft()
        await self.review(EDITOR, **first, decision="revise", feedback=NOTE)
        await self.advance_failover()
        self.assertTrue(self.store.open_standby_offers(channel="main", active_at=self.now))

    async def test_revision_retires_only_calls_for_this_host_and_channel(self):
        ref = await self.draft()
        await self.review(EDITOR, **ref, decision="revise", feedback=NOTE)
        await self.advance_failover()
        offer, = self.store.open_standby_offers(channel="main", active_at=self.now)
        unrelated = set()
        for channel, host, reason in (("main", "host-a", "panel_timeout"),
                                      ("main", "host-b", "idle"), ("other", "host-a", "idle")):
            unrelated.add(self.store.enqueue_signal(
                binding=host, kind=SignalKind.BREAK_DUE,
                payload={"channel": channel, "host": host, "reason": reason},
                dedup_key=f"{channel}:{host}:{reason}", now=self.now,
            ))
        await self.call("host-a", "radio_script_revise", **ref, text=REVISION, consent=True)
        await self.advance_failover()
        self.assertEqual(self.store.get_standby_offer(offer["id"])["state"], "cancelled")
        self.assertFalse(self.store.open_standby_offers(channel="main", active_at=self.now))
        kinds = {SignalKind.BREAK_DUE, SignalKind.BREAK_REMINDER, SignalKind.STANDBY_OFFER}
        pending = {row["id"] for row in self.store.due_signals(self.now, limit=50)
                   if row["kind"] in kinds and json.loads(row["payload_json"]).get("channel") in ("main", "other")}
        self.assertEqual(pending, unrelated)

    async def test_submission_retires_an_existing_relief_offer(self):
        await self.advance_failover()
        offer, = self.store.open_standby_offers(channel="main", active_at=self.now)
        await self.draft(text="The presenter is here.", track_id=None)
        self.assertEqual(self.store.get_standby_offer(offer["id"])["state"], "cancelled")
        await self.advance_failover()
        self.assertFalse(self.store.open_standby_offers(channel="main", active_at=self.now))
        self.assertEqual(self.main_wakes(), [])

    async def test_edit_loop_persists_revisions_consent_original_song_and_queue_receipt(self):
        ref = await self.draft(listen_for="후렴에서 피아노가 잠시 쉬어요.")
        self.assertEqual(self.voice.calls, [])
        self.assertFalse(self.store.queued_segments())
        self.assertFalse(self.store.current_segment())
        self.assertNotIn("주파수", json.dumps(self.air.public_on_air("main"), ensure_ascii=False))
        todo = await self.call("host-a", "radio_scripts")
        self.assertTrue(todo["scripts"][0]["next_for_review"])
        first_event = self.event(ref)
        script = await self.call(EDITOR, "radio_scripts", grant=first_event)
        self.assertIn("하늘 - 먼 바다", script["history"][0]["copy"]["text"])
        self.assertEqual(script["programme"]["language"], "ko")
        self.assertEqual(script["history"][0]["copy"]["recording"]["id"], self.track["id"])
        returned = await self.review(EDITOR, **ref, decision="revise",
                                   feedback=NOTE, suggestion=REVISION)
        self.assertEqual(returned["state"], "changes_requested")
        self.assertFalse(self.voice.calls)
        self.open_worker()
        history = await self.call("host-a", "radio_scripts", script_id=ref["script_id"])
        self.assertEqual(history["history"][0]["feedback"], NOTE)
        self.assertEqual(history["history"][0]["suggestion"], REVISION)
        await self.call("host-a", "radio_script_revise", **ref, text=REVISION, consent=False, rejected=True)
        updated = await self.call("host-a", "radio_script_revise", **ref, text=REVISION, consent=True)
        self.assertEqual(updated["revision"], 2)
        await self.review(EDITOR, **ref, decision="approve", rejected=True)
        ref["revision"] = 2
        await self.call(EDITOR, "radio_scripts", grant=first_event, rejected=True)
        await self.call(EDITOR, "radio_script_review", grant=first_event, **ref, decision="approve", rejected=True)
        approved = await self.review("night-editor", **ref, decision="approve")
        self.assertEqual(self.voice.calls, [("host-a", REVISION)])
        self.assertEqual(approved["state"], "queued")
        self.assertEqual((approved["voice_status"], approved["track_status"]), ("playing", "queued"))
        self.assertEqual(self.air.public_on_air("main")["playing"]["text"], REVISION)
        self.assertEqual(self.store.next_queued()["track_id"], self.track["id"])
        self.assertEqual(self.store.next_queued()["id"], approved["track_segment_id"])
        await self.review(EDITOR, **ref, decision="approve", rejected=True)
        self.assertEqual(len(self.voice.calls), 1)
        self.now += 6
        await self.air.tick()
        result = await self.call(None, "radio_scripts", script_id=ref["script_id"])
        self.assertEqual((await self.call("host-a", "radio_scripts", include_closed=True))["scripts"][0]["script_id"],
                         ref["script_id"])
        # A script that is named is the answer. The list options change nothing about it.
        self.assertEqual(await self.call(None, "radio_scripts", script_id=ref["script_id"], include_closed=True,
                                         before=ref["script_id"]), result)
        await self.call("host-b", "radio_scripts", script_id=ref["script_id"], include_closed=True, rejected=True)
        await self.call("host-a", "radio_scripts", script_id=ref["script_id"], channel="cinema",
                        include_closed=True, rejected=True)
        self.assertEqual([r["reviewer"] for r in result["history"]], ["night-editor", EDITOR])
        self.assertEqual([r["decision"] for r in result["history"]], ["approve", "revise"])
        self.assertEqual((result["voice_status"], result["track_status"]), ("finished", "playing"))
        signals = [r for r in self.store.due_signals(self.now) if r["kind"] in (
            SignalKind.SCRIPT_REVIEW, SignalKind.SCRIPT_CHANGES, SignalKind.SCRIPT_QUEUED)]
        self.assertCountEqual([(r["binding"], r["kind"], json.loads(r["payload_json"])["revision"])
                              for r in signals], [
            ("script-host-a", SignalKind.SCRIPT_QUEUED, 2),
        ])

    async def test_grant_cannot_read_withdrawn_or_superseded_work_and_outbox_stops(self):
        ref = await self.draft()
        event = self.event(ref)
        await self.call("host-a", "radio_script_cancel", **ref)
        self.assertFalse(self.store.due_signals(self.now))
        await self.call(EDITOR, "radio_scripts", grant=event, rejected=True)
        await self.call(EDITOR, "radio_script_review", **ref, grant=event, decision="approve", rejected=True)
        fresh = await self.draft()
        event = self.event(fresh)
        await self.review(EDITOR, **fresh, decision="revise", feedback=NOTE)
        await self.call(EDITOR, "radio_scripts", grant=event, rejected=True)
        await self.call("host-a", "radio_control", command="stop", channel="main")
        self.assertFalse([s for s in self.store.due_signals(self.now) if s["kind"] == SignalKind.SCRIPT_CHANGES])

    async def test_late_delivery_receipt_cannot_restore_a_withdrawn_review(self):
        ref = await self.draft()

        async def arrive(*args, **kwargs):
            self.air.scripts.cancel("host-a", ref["script_id"], ref["revision"])
            return "retained-before-withdrawal", False

        with patch("signal_delivery.deliver", side_effect=arrive):
            await pump_signals_once(self.store, self.root, 8935, "radio", now=self.now)
        current = await self.call("host-a", "radio_scripts", script_id=ref["script_id"])
        self.assertEqual(current["delivery"]["status"], "withdrawn")
        self.assertEqual(current["state"], "cancelled")

    async def test_sending_a_batch_rechecks_cancellation_after_network_wait(self):
        first = await self.draft()
        other = await self.call("host-b", "radio_speak", text=REVISION, channel="cinema", consent=True)
        by_id = {r["id"]:json.loads(r["payload_json"])["script_id"] for r in self.store.due_signals(self.now)}
        sent = []
        async def deliver(_workspace, _port, _installation, _binding, signal_id, _kind, **_):
            sent.append(by_id[signal_id])
            if len(sent) == 1:
                victim = next(x for x in (first, other) if x["script_id"] != sent[0])
                self.air.scripts.cancel(None, victim["script_id"], 1)
            return "receipt", False
        with patch("signal_delivery.deliver", side_effect=deliver):
            await pump_signals_once(self.store, self.root, 8935, "radio", now=self.now)
        self.assertEqual(len(sent), 1)
        result = await self.call(None, "radio_scripts", script_id=sent[0])
        self.assertEqual(result["delivery"]["status"], "retained")
        self.assertEqual(result["state"], "in_review")

    async def test_delayed_script_notices_expire_before_the_next_air_tick(self):
        first = await self.draft()
        await self.review(EDITOR, **first, decision="revise", feedback=NOTE)
        other = await self.call("host-b", "radio_speak", text=REVISION, channel="cinema", consent=True)
        self.now += 86400
        with patch("signal_delivery.deliver", return_value=("late", False)) as send:
            await pump_signals_once(self.store, self.root, 8935, "radio", air=self.air)
        send.assert_not_called()
        for ref in (first, other):
            result = await self.call(None, "radio_scripts", script_id=ref["script_id"])
            self.assertEqual(result["state"], "cancelled")
            self.assertEqual(result["delivery"]["status"], "withdrawn")

    async def test_live_return_can_outlast_another_channels_review_window(self):
        self.air.wired_outputs.update({"panel-guest-c", "return-guest-c"})
        self.store.configure_returns(self.cfg_live.station, self.air.wired_outputs)
        await self.call("host-a", "radio_speak", channel="main", text="Thoughts?", consent=True,
                        ask_guest="guest-c", delivery="ad_lib")
        self.now += 1
        ref = await self.call("host-b", "radio_speak", text=REVISION, channel="cinema", consent=True)
        sent = []

        async def send(_workspace, _port, _installation, binding, _signal_id, kind, **_):
            sent.append((binding, kind))
            if kind == SignalKind.PANEL_ASK:
                self.now = _kst_ts(18, 0)
            return "receipt", False

        with patch("signal_delivery.deliver", side_effect=send):
            await pump_signals_once(self.store, self.root, 8935, "radio", air=self.air, max_concurrency=1)
        self.assertIn(("return-guest-c", SignalKind.PANEL_ASK), sent)
        self.assertNotIn(("script_review", SignalKind.SCRIPT_REVIEW), sent)
        self.assertIsNone(self.event(ref))

    async def test_terminal_outbox_failure_and_duplicate_play_are_actionable(self):
        ref = await self.draft()
        signal, = self.store.due_signals(self.now)
        self.store.fail_signal(signal["id"], self.now, terminal="rejected_or_unconfigured")
        item, = (await self.call("host-a", "radio_scripts"))["scripts"]
        self.assertEqual(item["delivery"]["status"], "failed")
        self.assertEqual(item["delivery"]["reason"], "rejected_or_unconfigured")
        self.assertEqual(item["track_id"], self.track["id"])
        await self.call("host-a", "radio_play", track_id=self.track["id"], rejected=True)
        await self.call("host-a", "radio_speak", delivery="ad_lib", **self.speech, rejected=True)
        await self.call("host-a", "radio_script_cancel", **ref)
        await self.call("host-a", "radio_play", track_id=self.track["id"])
        self.assertEqual(self.store.current_segment()["track_id"], self.track["id"])

    def author_signal(self, ref, kind):
        signal, = [s for s in self.store.due_signals(self.now, limit=50)
                   if s["kind"] == kind and json.loads(s["payload_json"])["script_id"] == ref["script_id"]]
        return signal["id"], event_id("radio", signal["binding"], signal["id"])

    async def test_author_receipt_for_changes_can_race_the_response_and_be_reopened(self):
        ref = await self.draft()
        review = self.event(ref)
        await self.review(EDITOR, **ref, decision="revise", feedback=NOTE, suggestion=REVISION)
        signal, receipt = self.author_signal(ref, SignalKind.SCRIPT_CHANGES)
        # The verified notification may reach the host before the sender gets its HTTP response.
        item = await self.call("host-a", "radio_scripts", grant=receipt)
        self.assertEqual((item["script_id"], item["revision"]), (ref["script_id"], 1))
        self.assertEqual((item["history"][0]["feedback"], item["history"][0]["suggestion"]), (NOTE, REVISION))
        await self.call(EDITOR, "radio_scripts", grant=review, rejected=True)
        self.store.mark_signal_delivered(signal, receipt, self.now)
        self.open_worker()
        item = await self.call("host-a", "radio_scripts", grant=receipt, channel="main", script_id=ref["script_id"])
        self.assertEqual(item["state"], "changes_requested")
        new = await self.call("host-a", "radio_script_revise", **ref, text=REVISION, consent=True)
        self.assertEqual(new["revision"], 2)
        await self.call("host-a", "radio_scripts", grant=receipt, rejected=True)
        await self.call(EDITOR, "radio_script_review", script_id=ref["script_id"], revision=2,
                        decision="approve", grant=receipt, rejected=True)
        await self.review(EDITOR, script_id=ref["script_id"], revision=2, decision="approve")
        self.assertEqual(len(self.voice.calls), 1)

    async def test_author_receipt_for_the_queue_does_not_grant_editor_access(self):
        ref = await self.draft()
        await self.review(EDITOR, **ref, decision="approve")
        signal, receipt = self.author_signal(ref, SignalKind.SCRIPT_QUEUED)
        self.store.mark_signal_delivered(signal, receipt, self.now)
        item = await self.call("host-a", "radio_scripts", grant=receipt)
        self.assertEqual(item["state"], "queued")
        self.assertEqual(item["script_id"], ref["script_id"])
        other = await self.draft(track_id=None, text="창문으로 늦은 햇살이 들어오네요.")
        for actor in ("host-b", EDITOR, "guest-c"):
            await self.call(actor, "radio_scripts", grant=receipt, rejected=True)
        await self.call("host-a", "radio_scripts", grant=receipt, script_id=other["script_id"], rejected=True)
        await self.call("host-a", "radio_scripts", grant=receipt, channel="cinema", rejected=True)
        await self.call("host-a", "radio_scripts", webhook_event_id=receipt, rejected=True)
        await self.call(EDITOR, "radio_script_review", **other, grant=receipt, decision="approve", rejected=True)
        detail = await self.call("host-a", "radio_scripts", script_id=ref["script_id"])
        self.assertEqual(item, detail)
        self.assertEqual(len(self.voice.calls), 1)

    async def test_author_receipt_does_not_reopen_a_cancelled_or_replaced_copy(self):
        ref = await self.draft()
        await self.review(EDITOR, **ref, decision="revise", feedback=NOTE)
        signal, receipt = self.author_signal(ref, SignalKind.SCRIPT_CHANGES)
        self.store.mark_signal_delivered(signal, receipt, self.now)
        await self.call("host-a", "radio_script_cancel", **ref)
        await self.call("host-a", "radio_scripts", grant=receipt, rejected=True)
        archived = await self.call("host-a", "radio_scripts", script_id=ref["script_id"])
        self.assertEqual(archived["state"], "cancelled")

    async def test_author_receipt_must_be_from_this_station_for_a_current_participant(self):
        ref = await self.draft()
        await self.review(EDITOR, **ref, decision="revise", feedback=NOTE)
        signal, receipt = self.author_signal(ref, SignalKind.SCRIPT_CHANGES)
        for installation, output in [("other", "script-host-a"), ("radio", "mic-host-a")]:
            other = event_id(installation, output, signal)
            await self.call("host-a", "radio_scripts", grant=other, rejected=True)
        with patch.object(type(self.cfg_live.station), "is_participant", return_value=False):
            await self.call("host-a", "radio_scripts", grant=receipt, rejected=True)
        self.store.fail_signal(signal, self.now, terminal="withdrawn")
        await self.call("host-a", "radio_scripts", grant=receipt, rejected=True)
        own = await self.call("host-a", "radio_scripts", script_id=ref["script_id"])
        self.assertEqual(own["history"][0]["feedback"], NOTE)

    async def test_author_receipt_expires_during_a_pause_without_writing_a_decision(self):
        self.now = _kst_ts(23, 59) + 59
        ref = await self.draft(text="마지막 편지는 내일 만나요.", track_id=None)
        await self.review(EDITOR, **ref, decision="revise", feedback=NOTE)
        signal, receipt = self.author_signal(ref, SignalKind.SCRIPT_CHANGES)
        self.store.mark_signal_delivered(signal, receipt, self.now)
        await self.call("host-a", "radio_scripts", grant=receipt)
        await self.call(None, "radio_control", command="pause")
        self.now += 300
        await self.air.tick()
        before = self.store.db.total_changes
        await self.call("host-a", "radio_scripts", grant=receipt, rejected=True)
        self.assertEqual(self.store.db.total_changes, before)
        by_id = await self.call("host-a", "radio_scripts", script_id=ref["script_id"])
        self.assertEqual(by_id["history"][0]["feedback"], NOTE)

    async def test_author_receipt_cannot_announce_a_pair_after_a_schedule_change(self):
        await self.call("host-a", "radio_speak", delivery="ad_lib", channel="main",
                        text="지금 듣고 계신 건 오후 방송입니다.", consent=True)
        ref = await self.draft()
        await self.review(EDITOR, **ref, decision="approve")
        signal, receipt = self.author_signal(ref, SignalKind.SCRIPT_QUEUED)
        self.store.mark_signal_delivered(signal, receipt, self.now)
        scheduled = await self.call("host-a", "radio_scripts", grant=receipt)
        self.assertEqual(scheduled["voice_status"], "queued")
        self.cfg.write_text(STATION.replace("All-Day Main", "Replacement show"))
        self.cfg_live.reload_strict()
        before = self.store.db.total_changes
        await self.call("host-a", "radio_scripts", grant=receipt, rejected=True)
        self.assertEqual(self.store.db.total_changes, before)
        await self.air.tick()
        archived = await self.call("host-a", "radio_scripts", script_id=ref["script_id"])
        self.assertEqual(archived["state"], "cancelled")

    async def test_author_receipt_keeps_proof_of_a_real_start_after_handover(self):
        ref = await self.draft()
        await self.review(EDITOR, **ref, decision="approve")
        signal, receipt = self.author_signal(ref, SignalKind.SCRIPT_QUEUED)
        self.store.mark_signal_delivered(signal, receipt, self.now)
        await self.air.tick()
        self.now += 24 * 3600
        await self.air.tick()
        self.open_worker()
        item = await self.call("host-a", "radio_scripts", grant=receipt)
        self.assertEqual(item["voice_status"], "finished")

    async def test_authored_list_is_not_a_review_inbox(self):
        self.cfg.write_text(STATION.replace("[participants]", '[participants]\nnewsroom = ["copy-editor"]'))
        self.cfg_live.reload_strict()
        empty = await self.call(EDITOR, "radio_scripts", channel="main")
        ref = await self.draft()
        receipt = self.event(ref)
        before = self.store.db.total_changes
        listing = await self.call(EDITOR, "radio_scripts", channel="main")
        self.assertEqual(listing, empty)
        self.assertEqual((listing["scope"], listing["scripts"], listing["count"]), ("authored", [], 0))
        self.assertIn("webhook_event_id", listing["guidance"])
        self.assertIn("radio_script_review", listing["guidance"])
        self.assertEqual(self.store.db.total_changes, before)
        await self.call(EDITOR, "radio_scripts", script_id=ref["script_id"], rejected=True)
        detail = await self.call(EDITOR, "radio_scripts", grant=receipt)
        self.assertEqual((detail["script_id"], detail["revision"]), (ref["script_id"], ref["revision"]))
        self.assertNotIn("scope", detail)
        approved = await self.review(EDITOR, **ref, decision="approve")
        self.assertEqual(approved["state"], "queued")

    async def test_authored_scope_covers_nonempty_history_but_not_the_operator(self):
        ref = await self.draft()
        await self.call("host-a", "radio_script_cancel", **ref)
        own = await self.call("host-a", "radio_scripts", include_closed=True)
        self.assertEqual((own["scope"], own["count"]), ("authored", 1))
        self.assertEqual(own["scripts"][0]["script_id"], ref["script_id"])
        self.assertEqual((await self.call("host-b", "radio_scripts", include_closed=True))["count"], 0)
        operator = await self.call(None, "radio_scripts", include_closed=True)
        self.assertEqual(set(operator), {"scripts", "count", "next_before"})
        self.assertEqual(operator["scripts"], own["scripts"])

    async def test_authority_cancellation_and_incomplete_decisions(self):
        ref = await self.draft()
        for who in ("guest-c", "host-a", None):
            await self.call(who, "radio_script_review", **ref, webhook_event_id=self.event(ref),
                            decision="approve", rejected=True)
        await self.review("host-a", **ref, decision="approve", rejected=True)
        other = "webhook:" + "a" * 64
        await self.call(EDITOR, "radio_scripts", grant=other, rejected=True)
        await self.call(EDITOR, "radio_script_review", **ref, grant=other, decision="approve", rejected=True)
        await self.call(EDITOR, "radio_script_review", **ref, webhook_event_id=other, grant=self.event(ref),
                        decision="approve", rejected=True)
        await self.call("host-b", "radio_scripts", script_id=ref["script_id"], rejected=True)
        await self.call(EDITOR, "radio_play", track_id=self.track["id"], rejected=True)
        await self.review(EDITOR, **ref, decision="revise", rejected=True)
        await self.review(EDITOR, **ref, decision="approve", suggestion=REVISION, rejected=True)
        await self.review(EDITOR, **ref, decision="revise", feedback=NOTE)
        await self.call("host-b", "radio_script_revise", **ref, text=REVISION, consent=True, rejected=True)
        await self.call("host-b", "radio_script_cancel", **ref, rejected=True)
        await self.call("host-a", "radio_script_cancel", **ref)
        await self.call("host-a", "radio_script_revise", **ref, text=REVISION, consent=True, rejected=True)
        self.assertEqual((await self.call("host-a", "radio_scripts"))["count"], 0)
        self.assertFalse(self.voice.calls)
