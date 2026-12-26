"""What a presenter is told during music, and when."""

from __future__ import annotations

import json
from unittest.mock import patch

from radio_fixture import MULTI_CHANNEL_TOML, _kst_ts
from radio_broadcast_case import BroadcastCase
from models import (
    PlaybackMode,
    ReplyDecision,
    SignalKind,
    TrackSource,
)


class PresenterCues(BroadcastCase):
    async def test_queued_audio_and_next_cue_are_separate_from_pending_copy(self):
        async def status():
            return (await self._call_keeper("host-a", "radio_status", {}))["structuredContent"]
        await self.air.speak(actor="host-a", text="First track", consent=True, track_id=self.track["id"])
        self.assertIsNone((await status())["channel"]["next_break"]["next_cue_at"])
        self.now += 6
        await self.air.tick(self.now)
        self.assertEqual((await status())["channel"]["next_break"]["state"], "uncovered")
        playing = self.store.current_segment("main")
        await self.air.tick(self.now + 1)
        wake, = [s for s in self.store.due_signals(self.now + 2)
                 if json.loads(s["payload_json"]).get("reason") == "prepare_script"]
        words = "A thought about the strings in that last verse."
        line = await self.air.speak(actor="host-a", text=words, consent=True)
        data = await status()
        ready = data["channel"]["next_break"]
        self.assertEqual(data["my_active_shift"]["next_break"], ready)
        self.assertEqual(line["next_break"], ready)
        self.assertEqual(ready["voice_segment_id"], line["voice_segment"]["id"])
        self.assertTrue(ready["script_ready"])
        self.assertEqual(ready["next_cue_at"], playing["ends_at"])
        self.assertNotIn(words, str(ready))
        self.assertFalse(self.air.signal_current(wake, json.loads(wake["payload_json"]), self.now))
        self.now = playing["ends_at"]
        self.assertIsNone((await status())["channel"]["next_break"]["next_cue_at"])
        await self.air.tick(self.now)
        self.assertEqual(self.store.current_segment("main")["text"], words)
        self.assertFalse((await status())["channel"]["next_break"]["script_ready"])

    async def test_listener_request_changes_the_cue_without_removing_queued_audio(self):
        await self.air.play_track(actor="host-b", track_id=self.track["id"])
        await self.air.speak(actor="host-b", text="Looking at that scene", consent=True)
        ch = self.config.station.channel("cinema")
        self.assertIsNotNone(self.air.next_break(ch, self.now)["next_cue_at"])
        req = self.store.add_listener_request(
            channel="cinema", listener_name="L", query_text="Private listener message", now=self.now,
        )
        self.air.notify_listener_request("cinema", req, self.now)
        sig, = [s for s in self.store.due_signals(self.now) if s["kind"] == SignalKind.LISTENER_REQUEST]
        self.assertEqual(sig["binding"], "mic-host-b")
        state = self.air.next_break(ch, self.now)
        self.assertEqual(state["state"], "listener_request")
        self.assertTrue(state["request_holds_fill"])
        self.assertTrue(state["script_ready"])
        self.assertIsNone(state["next_cue_at"])

    async def test_music_alone_or_missing_audio_does_not_count_as_another_script(self):
        await self.air.play_track(actor="host-a", track_id=self.track["id"])
        ch = self.config.station.channel("main")
        await self.air.play_track(actor="host-a", track_id=self.track["id"])
        self.assertFalse(self.air.next_break(ch, self.now)["script_ready"])
        self.store.cancel_queued("main")
        await self.air.speak(actor="host-a", text="My next line", consent=True)
        line, = self.store.queued_segments("main")
        (self.store.audio_dir / line["audio_file"]).unlink()
        self.assertIsNone(self.air.next_break(ch, self.now)["next_cue_at"])

    async def test_deferred_cues_cannot_awaken_a_former_presenter_or_spent_invitation(self):
        import signal_delivery
        self._add_substitute()
        await self.air.tick(self.now)
        pending = [s for s in self.store.due_signals(self.now) if s["binding"] == "mic-host-b"]
        self.assertTrue(pending)
        await self._call_op("radio_shifts", {
            "action": "book", "channel": "cinema", "host": "guest-c", "slot_index": 0,
        })
        with patch("signal_delivery.deliver") as deliver:
            for s in pending:
                await signal_delivery.deliver_signal(self.air, self.root, 8935, "radio", s)
            deliver.assert_not_awaited()
        for s in pending:
            row = self.store.db.execute(
                "SELECT terminal_error, delivered_at, receipt_id FROM signals WHERE id=?", (s["id"],)
            ).fetchone()
            self.assertEqual(tuple(row), ("superseded", None, None))

    async def test_signed_wake_exposes_only_clock_and_preparation_intent(self):
        import patchbay_signal
        class FakeCurl:
            returncode = 0
            async def communicate(_, data):
                line = data.decode().splitlines()[1]
                sent = json.loads(json.loads(line.split(" = ", 1)[1]))
                self.assertEqual(sent["payload"], {
                    "kind": "radio_break_due", "channel": "cinema", "slot_start": 42,
                    "slot_end": 99, "reason": "prepare_script", **expected,
                })
                return b"body\\n403", b""
        with patch.object(patchbay_signal, "signing_key", return_value=b"k" * 32), \
             patch.object(patchbay_signal.shutil, "which", return_value="/usr/bin/curl"), \
             patch.object(patchbay_signal.asyncio, "create_subprocess_exec", return_value=FakeCurl()):
            for context, expected in [
                ({}, {}),
                ({"voice_segment_id": "private", "text": "private", "speaker": "private"}, {}),
                ({"prepare_panel": "private", "check_requests": 1}, {}),
                ({"prepare_panel": True}, {"prepare_panel": True}),
                ({"prepare_story": True, "story_after_songs": 2, "body": "private"}, {"prepare_story": True}),
                ({"prepare_story": 1, "body": "private"}, {}),
                ({"check_requests": True, "request_id": "private"}, {"check_requests": True}),
                ({"check_requests": True, "prepare_panel": True, "query_text": "private"},
                 {"prepare_panel": True, "check_requests": True}),
            ]:
                await patchbay_signal.deliver(self.root, 8080, "radio", "mic-host-b", "d3", "radio_break_due",
                    context={"channel":"cinema", "slot_start":42, "slot_end":99, "reason":"prepare_script",
                             "previous_show_handover":{"text":"private"}, "host":"host-b", "guest":"guest-c",
                             "note":"private", **context})

    async def test_a_continuous_show_has_no_synthetic_handover_or_duplicate_music_cue(self):
        self.now = _kst_ts(14, 59) + 55
        self.cfg_path.write_text(MULTI_CHANNEL_TOML.split("  [[channels.shows]]", 1)[0])
        self.config.reload_strict()
        await self.air.play_track(actor="host-a", track_id=self.track["id"])
        self.now += 6
        # A delivery can run before the first tick of the new hour.
        before, = [s for s in self.store.due_signals(self.now) if s["kind"] == SignalKind.BREAK_DUE]
        payload = json.loads(before["payload_json"])
        self.assertTrue(self.air.signal_current(before, payload, self.now))
        self.assertFalse({"slot_start", "slot_end", "shift_id"}.intersection(payload))
        self.assertFalse(self.air.signal_current(before, {**payload, "programme_key": "old"}, self.now))
        await self.air.tick(self.now)
        signals = self.store.due_signals(self.now)
        self.assertFalse(any(s["kind"] in (SignalKind.SHIFT_START, SignalKind.SHIFT_CLOSING) for s in signals))
        wake, = [s for s in signals if s["kind"] == SignalKind.BREAK_DUE]
        self.assertTrue(self.air.signal_current(wake, json.loads(wake["payload_json"]), self.now))

    def _music_wakes(self, channel):
        payloads = [json.loads(s["payload_json"]) for s in self.store.due_signals(self.now)
                    if s["kind"] == SignalKind.BREAK_DUE]
        return [p["reason"] for p in payloads if p["channel"] == channel
                and p["reason"] in ("prepare_script", "pre_break")]

    async def _panel_over_music(self, host, channel):
        line = await self.air.speak(actor=host, channel=channel, text="Your thoughts?", consent=True,
                                    track_id=self.track["id"], ask_guest="guest-c")
        self.now = self.store.current_segment(channel)["ends_at"]
        await self.air.tick(self.now)
        await self.air.panel_reply(actor="guest-c", ask_id=line["panel_ask"]["ask_id"],
                                   decision=ReplyDecision.ACCEPT, text="My thoughts", consent=True)

    async def test_a_panel_reply_can_precede_the_next_ready_host_script(self):
        ch = self.config.station.channel("main")
        await self._panel_over_music("host-a", ch.id)
        self.assertFalse(self.air.next_break(ch, self.now)["script_ready"])
        await self.air.tick(self.now)
        cue, = [s for s in self.store.due_signals(self.now)
                if json.loads(s["payload_json"]).get("reason") == "prepare_script"]
        line = await self.air.speak(actor="host-a", text="Our next theme", consent=True)
        ready = self.air.next_break(ch, self.now)
        self.assertEqual(ready["voice_segment_id"], line["voice_segment"]["id"])
        self.assertTrue(ready["script_ready"])
        self.assertEqual(ready["next_cue_at"], self.store.current_segment("main")["ends_at"])
        self.assertFalse(self.air.signal_current(cue, json.loads(cue["payload_json"]), self.now))
        self.now += 70
        await self.air.tick(self.now)
        self.assertNotIn("pre_break", self._music_wakes(ch.id))

    async def test_panel_and_host_must_both_fit_before_the_programme_ends(self):
        self.now = _kst_ts(18, 0) - 6 - self.track["seconds"] - 10
        await self._panel_over_music("host-b", "cinema")
        line = await self.air.speak(actor="host-b", text="Closing", consent=True)
        self.assertFalse(line["next_break"]["script_ready"])

    async def test_a_recorded_panel_decision_survives_the_guests_next_show(self):
        self.now = _kst_ts(16, 0) - 0.2
        line = await self.air.speak(actor="host-a", text="Your thoughts?", consent=True, ask_guest="host-b")
        await self.air.panel_reply(actor="host-b", ask_id=line["panel_ask"]["ask_id"],
                                   decision=ReplyDecision.DECLINE)
        self.now += 0.4
        reply, = [s for s in self.store.due_signals(self.now) if s["kind"] == SignalKind.PANEL_REPLY]
        payload = json.loads(reply["payload_json"])
        self.assertTrue(self.air.signal_current(reply, payload, self.now))
        self.assertFalse(self.air.signal_current(reply, payload, self.now + 86400))

    async def test_answer_notice_survives_removing_the_guest_from_the_panel(self):
        await self._panel_over_music("host-a", "main")
        self.cfg_path.write_text(MULTI_CHANNEL_TOML.replace(
            'panelists = ["host-b", "guest-c"]', 'panelists = ["host-b"]',
        ).replace('panelists = ["guest-c"]', 'panelists = []'))
        self.config.reload_strict()
        reply, = [s for s in self.store.due_signals(self.now) if s["kind"] == SignalKind.PANEL_REPLY]
        payload = json.loads(reply["payload_json"])
        self.assertTrue(self.air.signal_current(reply, payload, self.now))
        self.assertFalse(self.air.signal_current({**reply, "binding": "mic-host-b"}, payload, self.now))

    async def test_non_live_batches_skip_deferred_wakes_before_the_limit(self):
        deferred = (SignalKind.PANEL_ASK, SignalKind.STANDBY_OFFER,
                    SignalKind.BREAK_REMINDER, SignalKind.NEWSROOM_BRIEF)
        for i in range(25):
            self.store.enqueue_signal(binding="panel-guest-c", kind=deferred[i % len(deferred)], payload={},
                                      dedup_key=f"panel-{i}", now=self.now)
        allowed = {SignalKind.SHIFT_INVITE, SignalKind.SCRIPT_CHANGES, SignalKind.SCRIPT_QUEUED}
        for kind in allowed:
            self.store.enqueue_signal(binding="cue", kind=kind, payload={}, dedup_key=kind.value, now=self.now + 1)
        for mode in (PlaybackMode.OFF, PlaybackMode.REHEARSAL):
            self.store.set_mode(mode)
            self.assertEqual({s["kind"] for s in self.store.due_signals(self.now + 1)}, allowed)
        self.store.set_mode(PlaybackMode.LIVE)
        self.assertEqual(len(self.store.due_signals(self.now + 1, limit=50)), 28)

    async def test_signal_batch_and_retry_share_the_station_clock(self):
        import signal_delivery
        self.store.enqueue_signal(binding="cue", kind=SignalKind.SCRIPT_CHANGES, payload={"channel": "main"},
                                  dedup_key="retry", now=self.now)
        with patch("signal_delivery.time") as wall, patch("signal_delivery.deliver", side_effect=OSError("retry")):
            wall.time.return_value = self.now + 300
            sent = await signal_delivery.pump_signals_once(self.store, self.root, 8935, "radio", air=self.air)
            self.assertEqual(sent, 1)
            self.assertEqual(await signal_delivery.pump_signals_once(self.store, self.root, 8935, "radio", air=self.air), 0)
        retry, = self.store.due_signals(self.now + 2)
        self.assertEqual((retry["attempts"], retry["next_attempt_at"]), (1, self.now + 2))

    async def test_unplayed_question_with_missing_audio_does_not_suppress_a_script_reminder(self):
        await self.air.play_track(actor="host-a", track_id=self.track["id"])
        await self.air.speak(actor="host-a", text="Any thoughts?", consent=True, ask_guest="guest-c")
        line, = self.store.queued_segments("main")
        (self.store.audio_dir / line["audio_file"]).unlink()
        self.now += 70
        await self.air.tick(self.now)
        self.assertEqual(self.air.next_break(self.config.station.channel("main"), self.now)["state"], "uncovered")
        self.assertIn("pre_break", self._music_wakes("main"))

    async def test_a_track_clipped_at_handover_does_not_request_an_impossible_script(self):
        self.now = _kst_ts(17, 54)
        track = self.store.upsert_track(track_id="longSong123", source=TrackSource.YOUTUBE,
                                        artist="Composer", title="Long song", seconds=420)
        await self.air.play_track(actor="host-b", track_id=track["id"])
        self.assertEqual(self.store.current_segment("cinema")["ends_at"], _kst_ts(18, 0))
        self.assertEqual(self.air.next_break(self.config.station.channel("cinema"), self.now)["state"], "handover")
        self.assertEqual(self._music_wakes("cinema"), [])
        self.now += 250
        await self.air.tick(self.now)
        self.assertEqual(self._music_wakes("cinema"), [])

    async def test_solo_music_wake_keeps_unanswered_mail_visible_after_the_hold(self):
        self.cfg_path.write_text(MULTI_CHANNEL_TOML.replace(
            'panelists = ["host-b", "guest-c"]', 'panelists = []',
        ).replace("[station]", "[station]\nrequest_hold_seconds = 180"))
        self.config.reload_strict()
        self.air.prepare_panel = True
        ch = self.config.station.channel("main")
        old = self.store.add_listener_request(
            channel="main", listener_name="Listener", query_text="Private mail", now=self.now - 180,
        )
        await self.air.play_track(actor="host-a", track_id=self.track["id"])
        await self.air.tick(self.now)
        wake, = (json.loads(s["payload_json"]) for s in self.store.due_signals(self.now)
                 if s["kind"] == SignalKind.BREAK_DUE and s["binding"] == "mic-host-a")
        self.assertIs(wake.get("check_requests"), True)
        self.assertIn("radio_requests", wake["tools"])
        self.assertNotIn("prepare_panel", wake)
        self.assertNotIn(old["id"], json.dumps(wake))
        self.assertNotIn(old["query_text"], json.dumps(wake))
        self.assertFalse(self.air.listener_has_priority(ch, self.now, for_fill=True))
        self.assertEqual(self.store.get_listener_request(old["id"]), old)

    async def test_request_hint_does_not_depend_on_panel_preparation_or_cross_channels(self):
        self.air.prepare_panel = False
        self.store.add_listener_request(channel="cinema", listener_name="L", query_text="Private", now=self.now)
        await self.air.play_track(actor="host-a", channel="main", track_id=self.track["id"])
        await self.air.play_track(actor="host-b", channel="cinema", track_id=self.track["id"])
        await self.air.tick(self.now)
        wakes = {s["binding"]: json.loads(s["payload_json"]) for s in self.store.due_signals(self.now)
                 if s["kind"] == SignalKind.BREAK_DUE}
        self.assertNotIn("check_requests", wakes["mic-host-a"])
        self.assertIs(wakes["mic-host-b"].get("check_requests"), True)
        self.assertNotIn("prepare_panel", wakes["mic-host-b"])

    async def test_music_wake_keeps_old_requests_visible_without_silencing_the_next_show(self):
        self.air.prepare_panel = True
        ch = self.config.station.channel("main")
        _, start, _ = ch.current_show(self.now, self.config.station.tz())
        old = self.store.add_listener_request(
            channel="main", listener_name="L", query_text="Private listener message", now=start - 1,
        )
        self.store.add_listener_request(
            channel="cinema", listener_name="L2", query_text="Other channel", now=start,
        )

        def wake():
            payloads = [json.loads(s["payload_json"]) for s in self.store.due_signals(self.now)
                        if s["kind"] == SignalKind.BREAK_DUE]
            return next(p for p in payloads if p["channel"] == "main" and p.get("track_segment_id"))

        await self.air.play_track(actor="host-a", track_id=self.track["id"])
        await self.air.tick(self.now)
        cue = wake()
        self.assertTrue(cue.get("prepare_panel"))
        self.assertIs(cue.get("check_requests"), True)
        self.assertNotIn(old["id"], json.dumps(cue))
        self.assertIn("radio_requests", cue["tools"])
        snapshot = self.air.next_break(ch, self.now)
        self.assertEqual(snapshot["state"], "uncovered")
        self.assertFalse(snapshot["request_holds_fill"])
        self.assertEqual(self.store.get_listener_request(old["id"]), old)

        # A new request in this programme keeps the panel waiting.
        self.now = self.store.current_segment("main")["ends_at"] - 1
        self.store.add_listener_request(
            channel="main", listener_name="L3", query_text="New request", now=self.now,
        )
        await self.air.tick(self.now)
        cue = wake()
        self.assertEqual(cue["reason"], "pre_break")
        self.assertIs(cue.get("check_requests"), True)
        self.assertNotIn("prepare_panel", cue)
        self.assertEqual(self.store.count_pending_requests("main"), 2)
        self.assertEqual(self.store.open_panel_asks(), [])

    async def test_pending_panel_page_keeps_the_current_show_ahead_of_older_requests(self):
        ch = self.config.station.channel("cinema")
        _, start, _ = ch.current_show(self.now, self.config.station.tz())

        def request(when):
            return self.store.add_listener_request(
                channel=ch.id, listener_name="L", query_text="Soundtrack", now=when,
            )["id"]

        async def page(**opts):
            res = await self._call_keeper("host-b", "radio_requests", {"channel": ch.id, **opts})
            return [row["request_id"] for row in res["structuredContent"]["requests"]]

        backlog = [request(start - i) for i in range(51, 0, -1)]
        reserved = request(start)
        fresh = [request(start), request(start + 1)]
        await self.air.speak(actor="host-b", text="One question", consent=True)
        await self.air.play_track(actor="host-b", track_id=self.track["id"], request_id=reserved)
        self.assertEqual(await page(limit=2), backlog[:2])
        self.air.prepare_panel = True
        self.assertEqual(await page(), fresh + backlog[:18])
        self.assertEqual(await page(limit=50), fresh + backlog[:48])
        self.assertEqual(await page(status="all", limit=2), backlog[:2])
        self.assertEqual(self.store.count_pending_requests(ch.id, since=start), len(fresh))

    async def test_music_wake_offers_preparation_only_with_an_available_private_guest(self):
        self.air.prepare_panel = True
        await self.air.play_track(actor="host-a", track_id=self.track["id"])
        await self.air.tick(self.now)

        def wake():
            payloads = [json.loads(s["payload_json"]) for s in self.store.due_signals(self.now)
                        if s["kind"] == SignalKind.BREAK_DUE]
            return next(p for p in payloads if p["channel"] == "main" and p.get("track_segment_id"))

        self.assertTrue(wake()["prepare_panel"])
        # The other panelist hosts the cinema channel and cannot take this call.
        self.air.wired_outputs.remove("panel-guest-c")
        self.now = self.store.current_segment("main")["ends_at"] - 1
        await self.air.tick(self.now)
        self.assertEqual(wake()["reason"], "pre_break")
        self.assertNotIn("prepare_panel", wake())
        self.assertEqual(self.store.open_panel_asks(), [])
