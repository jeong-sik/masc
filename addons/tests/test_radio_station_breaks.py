"""Notices, station music and campaigns between programmes."""

from __future__ import annotations

import asyncio
from datetime import datetime
import json
from unittest.mock import patch
from zoneinfo import ZoneInfo

from radio_fixture import MULTI_CHANNEL_TOML, _kst_ts
from radio_broadcast_case import BroadcastCase
from air import AirEngine, LocalPlayback
from models import (
    TIMED_WINDOW_SECONDS,
    AskState,
    ControlCommand,
    LiveConfig,
    SegmentKind,
    SegmentStatus,
    SignalKind,
)
from station_breaks import Rotation, StationBreaks, StationClip, load_breaks
from store import RadioStore


class BreaksOnAir(BroadcastCase):
    def _rest_notices(self, seconds=90):
        self.cfg_path.write_text(MULTI_CHANNEL_TOML.replace(
            "[station]", f"[station]\nnotice_repeat_seconds = {seconds}\nrepeat_break_music = false",
        ))
        self.config.reload_strict()
        self._add_breaks()

    async def test_notice_rest_releases_a_prepared_pair_instead_of_repeating_the_notice(self):
        self._rest_notices()
        self.air.prepare_panel = True
        self.cfg_path.write_text(self.cfg_path.read_text().replace(
            "[station]", "[station]\npanel_buffer_seconds = 180", 1))
        self.config.reload_strict()
        self.assertEqual(self.air.breaks.notice_order, {})
        turn = await self.ask_without_track()
        self.assertEqual(self.store.current_segment()["audio_file"], "station-notice.mp3")
        self.assertEqual(list(self.air.breaks.notice_order["main"]), ["station-notice.mp3"])
        self.assertEqual((await self._panel_inbox_entry(turn))["phase"], "preparing")
        reply = await self.answer_panel(turn)
        self.assertEqual((await self.finish_current())["id"], turn["voice_segment"]["id"])
        self.assertEqual((await self.finish_current())["id"], reply["id"])
        self.assertIsNone(await self.finish_current())

    async def test_notice_rest_during_a_question_leaves_room_for_the_real_answer(self):
        self._rest_notices()
        turn = await self.ask_without_track()
        notice = await self.finish_current()
        self.assertEqual(notice["title"], "Station notice")
        self.assertIsNone(await self.finish_current())
        self.now += 20
        await self.air.tick()
        self.assertIsNone(self.store.current_segment())
        answer = await self.answer_panel(turn)
        self.assertEqual(self.store.current_segment()["id"], answer["id"])
        self.assertIsNone(await self.finish_current())  # No theme during the handback.
        close = await self.air.speak(actor="host-a", text="That explains it.", consent=True,
                                     thread_id=turn["panel_ask"]["thread_id"])
        self.assertEqual(self.store.current_segment()["id"], close["voice_segment"]["id"])

    async def test_notice_rest_skips_the_old_file_not_the_next_available_voice(self):
        self._rest_notices()
        second = StationClip("Another notice", "Next", "station-next.mp3", 10, None, Rotation("promo"))
        (self.store.audio_dir / second.filename).write_bytes(b"ID3EXAMPLE")
        self.air.breaks = StationBreaks(self.store.audio_dir, [*self.air.breaks.short, second, *self.air.breaks.music])
        await self.ask_without_track()
        first = await self.finish_current()
        other = await self.finish_current()
        self.assertEqual({first["audio_file"], other["audio_file"]}, {"station-notice.mp3", "station-next.mp3"})
        self.assertIsNone(await self.finish_current())
        self.now = first["started_at"] + 89.9
        await self.air.tick()
        self.assertIsNone(self.store.current_segment())
        self.now = first["started_at"] + 90
        await self.air.tick()
        self.assertEqual(self.store.current_segment()["audio_file"], first["audio_file"])

    async def test_notice_rest_survives_restart_and_never_supplies_unplanned_music(self):
        self._rest_notices()
        await self.air.tick()
        start = self.now
        self.assertEqual(self.store.current_segment()["title"], "Station notice")
        self.assertEqual((await self._next_break())["title"], "Our instrumental")
        self.assertIsNone(await self._next_break())
        await self._restart_for_panel(connected=True)
        self._add_breaks()
        self.now = start + 89
        await self.air.tick()
        self.assertIsNone(self.store.current_segment())
        self.now += 1
        await self.air.tick()
        self.assertEqual(self.store.current_segment()["title"], "Station notice")

    async def test_notice_rest_does_not_reserve_another_channel_or_a_timed_campaign(self):
        self._rest_notices()
        ad = StationClip("Ad", "Sponsor", "station-ad.mp3", 9, None,
                         Rotation("ad", start=self.now, end=self.now + 120, minute=16))
        (self.store.audio_dir / ad.filename).write_bytes(b"ID3EXAMPLE")
        self.air.breaks = StationBreaks(self.store.audio_dir, [*self.air.breaks.short, *self.air.breaks.music, ad])
        await self.air.tick()
        for channel in ("main", "cinema"):
            self.assertEqual(self.store.current_segment(channel)["title"], "Station notice")
        self.assertEqual((await self._next_break())["title"], "Our instrumental")
        self.assertIsNone(await self._next_break())
        self.now = _kst_ts(16, 16)
        await self.air.tick()
        self.assertEqual(self.store.current_segment()["title"], "Ad")
        self.assertIsNone(await self._next_break())

    async def test_notice_rest_invalidates_the_buffer_at_reload(self):
        self._rest_notices(0)
        await self.air.tick()
        theme = await self._next_break()
        self.now = theme["ends_at"] - 2
        await self.air.tick()
        ch = self.config.station.channel("main")
        self.assertIsNotNone(self.air.next_station_voice(ch, self.config.station, self.now, theme))
        self.cfg_path.write_text(self.cfg_path.read_text().replace("notice_repeat_seconds = 0",
                                                                   "notice_repeat_seconds = 90"))
        self.config.reload_strict()
        self.assertIsNone(self.air.next_station_voice(ch, self.config.station, self.now, theme))
        await self.air.tick()
        self.assertNotIn("main", self.air.breaks.upcoming)
        self.assertIsNone(await self._next_break())

    async def _waiting_for_host_after_notice(self, reminder):
        self._rest_notices(300)
        self.cfg_path.write_text(self.cfg_path.read_text().replace(
            "[station]", f"[station]\nbreak_reminder_seconds = {reminder}", 1))
        self.config.reload_strict()
        await self.air.tick()
        call, = [s for s in self.store.due_signals(self.now, limit=50)
                 if s["kind"] == SignalKind.BREAK_DUE and json.loads(s["payload_json"])["channel"] == "main"]
        self.store.mark_signal_delivered(call["id"], "received", self.now)
        self.assertEqual((await self._next_break())["title"], "Our instrumental")
        self.assertIsNone(await self._next_break())
        return call

    async def test_notice_rest_tracks_silence_without_recalling_a_presenter_after_restart(self):
        original = await self._waiting_for_host_after_notice(0)
        await self._restart_for_panel(connected=True)
        self._add_breaks()
        await self.air.tick()
        self.now += 65
        await self.air.tick()
        await self.air.tick()
        self.assertEqual(self.air.realtime_status()["channels"]["main"]["idle_seconds"], 65)
        self.assertEqual(self.air._last_idle_call["main"].signal_id, original["id"])
        self.assertFalse([s for s in self.store.due_signals(self.now, limit=50)
                          if s["kind"] in (SignalKind.BREAK_DUE, SignalKind.BREAK_REMINDER)
                          and json.loads(s["payload_json"])["channel"] == "main"])
        _, row, _, _ = self.air.effective_host(self.config.station.channel("main"), self.now, self.config.station.tz())
        self.assertEqual(row["missed_breaks"], 1)
        self.assertTrue(self.store.open_standby_offers(channel="main", active_at=self.now))

    async def test_notice_rest_counts_the_same_gap_once_across_restarts(self):
        original = await self._waiting_for_host_after_notice(0)
        delay = self.config.station.idle_spot_delay_seconds

        def missed():
            ch = self.config.station.channel("main")
            return self.air.effective_host(ch, self.now, self.config.station.tz())[1]["missed_breaks"]

        self.now += delay
        await self.air.tick()
        self.assertEqual(missed(), 1)
        await self._restart_for_panel(connected=True)
        self._add_breaks()
        await self.air.tick()
        self.now += delay
        await self.air.tick()
        self.assertEqual(self.air._last_idle_call["main"].signal_id, original["id"])
        self.assertEqual(missed(), 1)

        # A new start separates this gap from the next one.
        self.now = original["created_at"] + 300
        await self.air.tick()
        self.assertEqual(self.store.current_segment()["title"], "Station notice")
        self.assertIsNone(await self._next_break())
        self.now += delay
        await self.air.tick()
        self.assertEqual(missed(), 2)

    async def test_notice_rest_keeps_one_deliverable_reminder_for_the_original_call(self):
        original = await self._waiting_for_host_after_notice(60)
        self.now += 20
        await self.air.tick()
        await self.air.tick()
        reminder, = [s for s in self.store.due_signals(self.now, limit=50)
                     if s["kind"] in (SignalKind.BREAK_DUE, SignalKind.BREAK_REMINDER)
                     and json.loads(s["payload_json"])["channel"] == "main"]
        self.assertEqual(reminder["kind"], SignalKind.BREAK_REMINDER)
        payload = json.loads(reminder["payload_json"])
        self.assertEqual(payload["fill_call_id"], original["id"])
        self.assertTrue(self.air.signal_current(reminder, payload, self.now))
        self.store.mark_signal_delivered(reminder["id"], "received", self.now)
        self.now += 60
        await self.air.tick()
        self.assertFalse([s for s in self.store.due_signals(self.now, limit=50)
                          if s["kind"] in (SignalKind.BREAK_DUE, SignalKind.BREAK_REMINDER)
                          and json.loads(s["payload_json"])["channel"] == "main"])

    async def test_notice_rest_keeps_the_pending_reminder_if_the_outbox_runs_before_the_clock(self):
        import signal_delivery
        original = await self._waiting_for_host_after_notice(60)
        self.now += 20
        await self.air.tick()
        reminder, = [s for s in self.store.due_signals(self.now, limit=50)
                     if s["kind"] == SignalKind.BREAK_REMINDER
                     and json.loads(s["payload_json"])["channel"] == "main"]
        self.now = original["created_at"] + self.config.station.notice_repeat_seconds
        self.assertIsNone(self.store.current_segment("main"))
        with patch("signal_delivery.deliver", return_value=("webhook:received", False)) as send:
            await signal_delivery.deliver_signal(self.air, self.root, 8935, "radio", reminder)
            send.assert_not_called()
            self.assertTrue(self.store.signal_pending(reminder["id"]))
            await self.air.tick()
            self.assertTrue(self.store.current_segment("main")["is_fill"])
            self.now += 1
            retry, = [s for s in self.store.due_signals(self.now) if s["id"] == reminder["id"]]
            self.assertEqual(retry["attempts"], reminder["attempts"])
            await signal_delivery.deliver_signal(self.air, self.root, 8935, "radio", retry)
        self.assertEqual([c.args[4] for c in send.call_args_list], [reminder["id"]])

    async def test_notice_rest_is_optional_and_validated(self):
        self.assertEqual(self.config.station.notice_repeat_seconds, 0)
        for invalid in ("true", "0.1", "-1", "3601"):
            with self.subTest(invalid=invalid), self.assertRaisesRegex(ValueError, "notice_repeat_seconds"):
                self._rest_notices(invalid)
        self._rest_notices(0)
        await self.ask_without_track()
        for _ in range(3):
            self.assertEqual((await self.finish_current())["title"], "Station notice")

    def _single_theme(self):
        self.cfg_path.write_text(MULTI_CHANNEL_TOML.replace("[station]", "[station]\nrepeat_break_music = false"))
        self.config.reload_strict()
        self._add_breaks()

    async def _next_break(self):
        self.now = self.store.current_segment("main")["ends_at"]
        await self.air.tick(self.now)
        return self.store.current_segment("main")

    async def test_single_theme_survives_restart_and_resets_only_on_its_own_channel(self):
        self._single_theme()
        await self.air.tick(self.now)
        self.assertEqual((await self._next_break())["title"], "Our instrumental")
        self.assertEqual((await self._next_break())["title"], "Station notice")
        await self.air.shutdown()
        self.store.close()
        self.store = RadioStore(self.root / "state")
        self.config = LiveConfig(self.data_dir, dynamic_provider=self.store.list_dynamic_channels)
        self.air = AirEngine(self.store, self.config, self.voice, clock=lambda: self.now,
                             local_playback=LocalPlayback(enabled=False))
        self.air.reconcile_on_boot(self.now)
        self._add_breaks()
        for _ in range(3):
            self.assertEqual((await self._next_break())["title"], "Station notice")
        await self.air.speak(actor="host-a", text="Back in the room", consent=True)
        self.assertEqual((await self._next_break())["speaker"], "host-a")
        self.assertEqual((await self._next_break())["title"], "Station notice")
        self.assertEqual((await self._next_break())["title"], "Our instrumental")
        self.assertEqual(self.store.current_segment("cinema")["title"], "Station notice")

    async def test_single_theme_counts_music_only_after_the_first_note(self):
        self._single_theme()
        await self.air.tick(self.now)
        interrupted = await self._next_break()
        self.assertEqual(interrupted["title"], "Our instrumental")
        self.now += 2
        self.store.finish_segment(interrupted["id"], SegmentStatus.SKIPPED, self.now)
        await self.air.tick(self.now)
        self.assertEqual((await self._next_break())["title"], "Our instrumental")
        self.now += 7
        self.store.finish_segment(self.store.current_segment("main")["id"], SegmentStatus.SKIPPED, self.now)
        await self.air.tick(self.now)
        self.assertEqual((await self._next_break())["title"], "Station notice")

    async def test_single_theme_does_not_reset_for_skipped_speech_of_zero_length(self):
        self._single_theme()
        await self.air.tick(self.now)
        self.assertEqual((await self._next_break())["title"], "Our instrumental")
        self.assertEqual((await self._next_break())["title"], "Station notice")
        for heard in [0, 1]:
            await self.air.speak(actor="host-a", text="Back on air", consent=True)
            voice = await self._next_break()
            self.assertEqual(voice["speaker"], "host-a")
            self.now += heard
            self.store.finish_segment(voice["id"], SegmentStatus.SKIPPED, self.now)
            await self.air.tick(self.now)
            self.assertEqual(self.store.current_segment("main")["title"], "Station notice")
            self.assertEqual((await self._next_break())["title"], "Our instrumental" if heard else "Station notice")

    async def test_single_theme_keeps_the_clock_running_after_a_missing_start(self):
        self._single_theme()
        await self.air.tick(self.now)
        self.assertEqual((await self._next_break())["title"], "Our instrumental")
        await self.air.speak(actor="host-a", text="Back on air", consent=True)
        voice = await self._next_break()
        self.assertEqual(voice["speaker"], "host-a")
        self.store.db.execute("UPDATE segments SET started_at=NULL WHERE id=?", (voice["id"],))
        self.now += 1
        await self.air.tick(self.now)
        self.assertEqual(self.store.get_segment(voice["id"])["status"], "failed")
        self.assertEqual(self.store.current_segment("main")["title"], "Station notice")
        self.assertEqual((await self._next_break())["title"], "Station notice")

    async def test_single_theme_reconciles_an_unstarted_transition_on_boot(self):
        self._single_theme()
        await self.air.tick(self.now)
        theme = await self._next_break()
        self.assertEqual(theme["title"], "Our instrumental")
        self.store.db.execute("UPDATE segments SET started_at=NULL WHERE id=?", (theme["id"],))
        self.now += 1
        self.air.reconcile_on_boot(self.now)
        self.assertEqual(self.store.get_segment(theme["id"])["status"], "failed")
        await self.air.tick(self.now)
        self.assertEqual(self.store.current_segment("main")["title"], "Station notice")
        self.assertEqual((await self._next_break())["title"], "Our instrumental")

    async def test_single_theme_still_covers_a_missing_announcement(self):
        self._single_theme()
        await self.air.tick(self.now)
        self.assertEqual((await self._next_break())["title"], "Our instrumental")
        (self.store.audio_dir / "station-notice.mp3").unlink()
        self.assertEqual((await self._next_break())["title"], "Our instrumental")

    async def test_single_theme_follows_playout_order_when_time_moves_back_past_the_previous_song(self):
        self._single_theme()
        await self.air.tick(self.now)
        self.assertEqual((await self._next_break())["title"], "Our instrumental")
        self.assertEqual((await self._next_break())["title"], "Station notice")
        await self.air.speak(actor="host-a", text="Return to the studio", consent=True)
        self.now -= 60
        await self.air.control(actor=None, command=ControlCommand.SKIP, channel="main")
        self.assertEqual(self.store.current_segment("main")["speaker"], "host-a")
        self.assertEqual((await self._next_break())["title"], "Station notice")
        self.store.db.execute("DELETE FROM meta WHERE key='break_music:main'")
        self.assertEqual((await self._next_break())["title"], "Our instrumental")
        for _ in range(4):
            self.assertEqual((await self._next_break())["title"], "Station notice")

    async def test_single_theme_does_not_block_a_scheduled_ad_or_reset_after_it(self):
        self._single_theme()
        ad = StationClip("Ad", "Sponsor", "station-ad.mp3", 9, None,
                         Rotation("ad", start=self.now, end=self.now + 120, minute=16))
        (self.store.audio_dir / ad.filename).write_bytes(b"ID3EXAMPLE")
        self.air.breaks = StationBreaks(self.store.audio_dir, [*self.air.breaks.short, *self.air.breaks.music, ad])
        await self.air.tick(self.now)
        self.assertEqual([(await self._next_break())["title"] for _ in range(5)],
                         ["Our instrumental", "Station notice", "Station notice", "Ad", "Station notice"])

    async def test_single_theme_belongs_to_one_occurrence_even_with_the_same_title(self):
        self._single_theme()
        self.now = _kst_ts(23, 59)
        await self.air.tick(self.now)
        self.assertEqual((await self._next_break())["title"], "Our instrumental")
        self.now = _kst_ts(0, 0) + 86400
        await self.air.tick(self.now)
        self.assertEqual(self.store.current_segment("main")["title"], "Station notice")
        self.assertEqual((await self._next_break())["title"], "Our instrumental")

    async def test_single_theme_recovers_an_existing_unmarked_gap_before_a_rolled_back_start(self):
        self._single_theme()
        await self.air.tick(self.now)
        await self._next_break()
        notice = await self._next_break()
        self.assertEqual(notice["title"], "Station notice")
        self.store.db.execute("DELETE FROM meta WHERE key IN ('break_music:main', 'playout_tail:main')")
        with self.assertRaisesRegex(RuntimeError, "abandon"):
            with self.store.transaction():
                self.store.finish_segment(notice["id"], now=notice["ends_at"])
                voice = self.store.enqueue_segment(channel="main", kind=SegmentKind.VOICE, speaker="host-a",
                                                   duration=5, programme_key=notice["programme_key"], now=self.now)
                self.assertIsNotNone(self.store.start_segment(voice["id"], notice["ends_at"]))
                raise RuntimeError("abandon")
        self.assertEqual(self.store.current_segment("main")["id"], notice["id"])
        self.assertEqual((await self._next_break())["title"], "Station notice")
        self.assertEqual((await self._next_break())["title"], "Station notice")

    async def test_single_theme_upgrade_prefers_the_recorded_handoffs_after_a_clock_correction(self):
        self._single_theme()
        await self.air.tick(self.now)
        await self.air.speak(actor="host-a", text="First item", consent=True)
        self.assertEqual((await self._next_break())["speaker"], "host-a")
        self.assertEqual((await self._next_break())["title"], "Station notice")
        self.now += 2
        await self.air.control(actor=None, command=ControlCommand.PAUSE)
        self.now -= 62
        await self.air.control(actor=None, command=ControlCommand.RESUME)
        self.assertEqual((await self._next_break())["title"], "Our instrumental")
        self.assertEqual((await self._next_break())["title"], "Station notice")
        # Earlier clocks saved the last three starts but no theme decision.
        self.store.db.execute("DELETE FROM meta WHERE key='break_music:main'")
        self.assertEqual((await self._next_break())["title"], "Station notice")
        self.assertEqual((await self._next_break())["title"], "Station notice")

    async def test_single_theme_upgrade_after_three_notices_survives_clock_rollback(self):
        self._add_breaks()
        await self.air.speak(actor="host-a", text="First item", consent=True)
        await self.air.tick(self.now)
        self.assertEqual((await self._next_break())["title"], "Station notice")
        self.now += 2
        await self.air.control(actor=None, command=ControlCommand.PAUSE)
        self.now -= 152
        await self.air.control(actor=None, command=ControlCommand.RESUME)
        self.assertEqual((await self._next_break())["title"], "Our instrumental")
        self.assertEqual((await self._next_break())["title"], "Station notice")
        (self.store.audio_dir / "station-original.mp3").unlink()
        for _ in range(2):
            self.assertEqual((await self._next_break())["title"], "Station notice")
        # The old three-start history now contains notices only.
        self.store.db.execute("DELETE FROM meta WHERE key='break_music:main'")
        self._single_theme()
        self.assertEqual((await self._next_break())["title"], "Station notice")

    async def test_empty_opening_survives_automatic_recordings_until_one_dj_submission(self):
        self._add_breaks()
        await self.air.tick(self.now)
        before = await self._call_keeper("host-a", "radio_status", {"channel": "main"})
        revision = before["structuredContent"]["queue_revision"]
        for _ in range(4):
            current = self.store.current_segment("main")
            self.now = current["ends_at"]
            boundary = await self._call_keeper("host-a", "radio_status", {"channel": "main"})
            self.assertIsNone(boundary["structuredContent"]["channel"]["now_playing"])
            self.assertEqual(boundary["structuredContent"]["queue_revision"], revision)
            await self.air.tick(self.now)
            self.assertNotEqual(self.store.current_segment("main")["id"], current["id"])
            self.assertEqual(self.air.queue_revision("host-a", "main", self.now), revision)

        args = {"channel": "main", "text": "Let's listen to {song}", "consent": True,
                "track_id": self.track["id"], "queue_revision": revision}
        search = await self._call_keeper("host-a", "radio_search", {
            "channel": "main", "query": "Morricone", "source": "catalog", "queue_revision": revision,
        })
        self.assertFalse(search["isError"], search)
        synthesize = self.voice.synthesize

        async def across_boundary(*args, **kwargs):
            current = self.store.current_segment("main")
            self.now = current["ends_at"]
            await self.air.tick(self.now)
            self.assertNotEqual(self.store.current_segment("main")["id"], current["id"])
            return await synthesize(*args, **kwargs)

        with patch.object(self.voice, "synthesize", across_boundary):
            sent = await self._call_keeper("host-a", "radio_speak", args)
        self.assertFalse(sent["isError"], sent)
        stale = await self._call_keeper("host-a", "radio_speak", args)
        self.assertEqual(stale["structuredContent"]["code"], "queue_changed")
        self.assertEqual(len(self.voice.calls), 1)
        self.now = self.store.current_segment("main")["ends_at"]
        await self.air.tick(self.now)
        self.assertEqual(self.store.current_segment("main")["id"], sent["structuredContent"]["voice_segment"]["id"])
        self.assertEqual([s["track_id"] for s in self.store.queued_segments("main")], [self.track["id"]])

    async def test_empty_opening_cannot_hide_a_cancelled_queue_entry_or_skip(self):
        self._add_breaks()
        await self.air.tick(self.now)
        first = self.air.queue_revision("host-a", "main", self.now)
        self.now = self.store.current_segment("main")["ends_at"]
        await self.air.tick(self.now)
        self.assertEqual(first, self.air.queue_revision("host-a", "main", self.now))
        late = self.store.enqueue_segment(channel="main", kind=SegmentKind.SPOT, speaker="station",
                                          duration=10, title="Manual", now=self.now)
        self.store.finish_segment(late["id"], SegmentStatus.CANCELLED, self.now)
        self.assertNotEqual(first, self.air.queue_revision("host-a", "main", self.now))
        self.now = self.store.current_segment("main")["ends_at"]
        await self.air.tick(self.now)
        second = self.air.queue_revision("host-a", "main", self.now)
        self.assertNotEqual(first, second)
        self.store.finish_segment(self.store.current_segment("main")["id"], SegmentStatus.SKIPPED, self.now)
        await self.air.tick(self.now)
        self.assertIsNotNone(self.store.current_segment("main"))
        self.assertNotEqual(second, self.air.queue_revision("host-a", "main", self.now))

    async def test_empty_opening_ends_at_a_scheduled_campaign(self):
        self.now = _kst_ts(16, 30) - 8
        self._with_campaign()
        await self.air.tick(self.now)
        revision = self.air.queue_revision("host-a", "main", self.now)
        self.now = self.store.current_segment("main")["ends_at"]
        await self.air.tick(self.now)
        self.assertEqual(self.store.current_segment("main")["title"], "Campaign")
        campaign = self.air.queue_revision("host-a", "main", self.now)
        self.assertNotEqual(campaign, revision)
        self.now = self.store.current_segment("main")["ends_at"]
        await self.air.tick(self.now)
        self.assertNotIn(self.air.queue_revision("host-a", "main", self.now), (revision, campaign))

    async def test_empty_opening_ends_when_a_final_notice_fills_the_slot(self):
        self.now = _kst_ts(18, 0) - 13
        self._add_breaks()
        await self.air.tick(self.now)
        revision = self.air.queue_revision("host-b", "cinema", self.now)
        synthesize = self.voice.synthesize

        async def across_final_notice(*args, **kwargs):
            self.now = self.store.current_segment("cinema")["ends_at"]
            await self.air.tick(self.now)
            self.assertEqual(self.store.current_segment("cinema")["ends_at"], _kst_ts(18, 0))
            return await synthesize(*args, **kwargs)

        with patch.object(self.voice, "synthesize", across_final_notice):
            sent = await self._call_keeper("host-b", "radio_speak", {
                "channel": "cinema", "text": "Final line", "consent": True, "queue_revision": revision,
            })
        self.assertEqual(sent["structuredContent"]["code"], "queue_changed")
        self.assertFalse(self.store.queued_segments("cinema"))

    def test_calendar_fences_month_campaign_and_channel_until_the_last_sample(self):
        tz = ZoneInfo("Asia/Seoul")
        at = datetime(2027, 1, 1, tzinfo=tz).timestamp()
        winter = Rotation.parse({"kind": "original", "months": [12], "channels": ["cinema"]})
        self.assertTrue(winter.eligible("cinema", at - 31, tz, 31))
        self.assertFalse(winter.eligible("cinema", at - 30, tz, 31))
        self.assertFalse(winter.eligible("main", at - 31, tz, 31))
        self.assertFalse(winter.eligible("cinema", at, tz, 31))
        payload = {"kind": "campaign", "minute": 0,
                   "starts_at": "2026-12-31T15:00:00+00:00", "ends_at": "2027-01-01T00:01:00+09:00"}
        jan = Rotation.parse(payload)
        self.assertTrue(jan.eligible("main", at, tz, 60))
        self.assertFalse(jan.eligible("main", at - 1, tz, 60))
        self.assertFalse(jan.eligible("main", at + .01, tz, 60))
        self.assertEqual(jan.due_at(at + 479.99, tz, TIMED_WINDOW_SECONDS), at)
        self.assertIsNone(jan.due_at(at + 480, tz, TIMED_WINDOW_SECONDS))
        for row in ({"kind": "ad"}, {"kind": "ad", "minute": 30}, {"kind": "news"},
                    {**payload, "ends_at": "2027-01-01T00:00:00"}, {**payload, "minute": False},
                    {**payload, "months": [0]}, {**payload, "months": []},
                    {**payload, "channels": []}, {**payload, "channels": ["a/b"]}, {**payload, "channel": "main"}):
            with self.assertRaises(ValueError):
                Rotation.parse(row)

    async def test_valid_calendar_reload_keeps_current_campaign_on_air_during_validation(self):
        from station_files import reload_station_breaks
        self.now = _kst_ts(16, 30)
        self._with_campaign()
        current = self.air.breaks
        await self.air.tick(self.now)
        segment = self.store.current_segment("main")
        self.assertEqual(segment["title"], "Campaign")
        replacement = StationBreaks(self.store.audio_dir, current.short + current.music)
        (self.data_dir / "station-breaks.json").write_text("new revision")
        observations = []

        async def validate(*args, **kwargs):
            self.now += 1
            observations.append(current.suspended)
            await self.air.tick(self.now)
            return replacement

        with patch("worker.asyncio.to_thread", side_effect=validate):
            await reload_station_breaks(self.air, self.data_dir, None)
        self.assertEqual(observations, [False])
        self.assertIs(self.air.breaks, replacement)
        self.assertEqual(self.store.current_segment("main")["id"], segment["id"])
        self.assertEqual(self.store.get_segment(segment["id"])["status"], "playing")

    def test_campaign_slot_must_belong_to_its_start_and_month(self):
        tz = ZoneInfo("Asia/Seoul")
        now = _kst_ts(16, 37)
        fresh = Rotation("campaign", (), (), now - 60, now + 7200, 30)
        self.assertIsNone(fresh.due_at(now, tz, TIMED_WINDOW_SECONDS))
        self.assertEqual(fresh.due_at(now + 53 * 60, tz, TIMED_WINDOW_SECONDS), now + 53 * 60)
        midnight = datetime(2027, 1, 1, tzinfo=tz).timestamp()
        january = Rotation("ad", (1,), (), midnight - 86400, midnight + 86400, 59)
        self.assertIsNone(january.due_at(midnight, tz, TIMED_WINDOW_SECONDS))

    def test_rounded_microsecond_does_not_change_the_campaign_slot(self):
        import math
        tz = ZoneInfo("Asia/Seoul")
        slot = _kst_ts(16, 30)
        ad = Rotation("ad", (), (), slot - 3600, slot + 3600, 30)
        self.assertEqual(ad.due_at(math.nextafter(slot + 60, -math.inf), tz, TIMED_WINDOW_SECONDS), slot)
        self.assertEqual(ad.due_at(slot + 60, tz, TIMED_WINDOW_SECONDS), slot)

    def test_a_legacy_header_cannot_turn_an_expired_ad_into_an_evergreen_notice(self):
        index = self.data_dir / "station-breaks.json"
        ad = dict(title="Old ad", notice="Ad", seconds=9, sha256="a"*64, music_after=None,
                  kind="ad", channels=["cinema"], months=[1], minute=30,
                  starts_at="2000-01-01T00:00:00Z", ends_at="2001-01-01T00:00:00Z")
        index.write_text(json.dumps({"version": 1, "clips": [ad]}))
        index.chmod(0o600)
        with self.assertRaisesRegex(ValueError, "version 2"):
            load_breaks(self.data_dir, self.store.audio_dir, timed_minutes=())

    async def test_notices_try_the_whole_available_reel_before_repeating_even_after_restart(self):
        from station_files import reload_station_breaks
        self._add_breaks()
        clips = [StationClip(str(i), "Notice", f"station-promo-{i}.mp3", 8, None, Rotation("promo"))
                 for i in range(12)]
        for clip in clips:
            (self.store.audio_dir / clip.filename).write_bytes(b"ID3NOTICE")
        library = clips + self.air.breaks.music
        self.air.breaks = reel = StationBreaks(self.store.audio_dir, library)

        def choose(channel="main", **kw):
            return reel.select(channel, music=False, remaining=9, now=self.now, tz=self.config.station.tz(), **kw)

        with patch("station_breaks.secrets.choice", side_effect=lambda items: items[0]) as pick:
            self.assertEqual(choose(), choose())  # a preload is not a start
            for clip in clips[:-1]:
                self.assertEqual(choose(), clip)
                seg = self.store.enqueue_segment(channel="main", speaker="station", kind=SegmentKind.SPOT,
                                                 programme_key="show", audio_file=clip.filename,
                                                 duration=clip.duration, now=self.now)
                playing = self.store.start_segment(seg["id"], self.now)
                self.store.record_station_play(playing, "promo", None, None)
                self.store.finish_segment(seg["id"], now=self.now + clip.duration)
                reel.started("main", clip)
                self.now += clip.duration
            self.assertEqual(choose("cinema"), clips[0])
            self.assertEqual(choose(preferred=clips[1]), clips[-1])
            self.air.breaks = None
            replacement = StationBreaks(self.store.audio_dir, library)
            (self.data_dir / "station-breaks.json").touch(mode=0o600)
            with patch("station_files.load_breaks", return_value=replacement):
                await reload_station_breaks(self.air, self.data_dir, None)
            self.assertIs(self.air.breaks, replacement)
            reel = replacement
            self.assertEqual(choose(), clips[-1])
            reel.started("main", clips[-1])
            choose()
            self.assertEqual(set(pick.call_args.args[0]), set(clips[:2]))
            resting = {c.filename for c in clips}
            self.assertIsNone(choose(recent_notices=resting))
            self.assertEqual(choose(recent_notices=resting - {clips[-1].filename}), clips[-1])

    async def test_notice_preload_read_failure_rechecks_order_at_playout(self):
        import sqlite3
        from dataclasses import replace
        from station_files import reload_station_breaks

        self._add_breaks()
        first = self.air.breaks.short[0]
        other = replace(first, filename="other-notice.mp3")
        (self.store.audio_dir / other.filename).write_bytes(b"ID3OTHER")
        song = replace(self.air.breaks.music[0], rotation=Rotation("original", channels=("cinema",)))
        fresh = StationBreaks(self.store.audio_dir, [first, other, song])
        await self.air.tick()
        current = self.store.current_segment("main")
        self.assertEqual(current["audio_file"], first.filename)
        self.air.breaks = None
        (self.data_dir / "station-breaks.json").touch(mode=0o600)
        with patch("station_files.load_breaks", return_value=fresh):
            await reload_station_breaks(self.air, self.data_dir, None)
        st = self.config.station
        ch = st.channel("main")
        end = ch.current_show(self.now, st.tz())[2]
        key = current["programme_key"]
        with patch.object(self.store, "notice_order", side_effect=sqlite3.OperationalError("temporary")), \
             patch("station_breaks.secrets.choice", side_effect=lambda items: items[0]):
            self.air._prepare_station_break(ch, st, current, self.now, key, end)
        self.assertEqual(fresh.upcoming["main"].clip, first)
        self.now = current["ends_at"]
        self.store.finish_segment(current["id"], now=self.now)
        with patch.object(self.store, "notice_order", wraps=self.store.notice_order) as restore:
            actual = self.air._start_station_break(ch, st, self.now, key, end, ended=current)
            self.assertEqual(actual["audio_file"], other.filename)
            restore.assert_called_once()

    async def test_pop_up_reopens_after_a_reel_change_with_its_own_notice_history(self):
        from dataclasses import replace
        from station_files import reload_station_breaks
        self._add_breaks()
        first = self.air.breaks.short[0]
        other = replace(first, filename="another-notice.mp3")
        (self.store.audio_dir / other.filename).write_bytes(b"ID3ANOTHER")
        clips = [first, other] + self.air.breaks.music
        self.air.breaks = StationBreaks(self.store.audio_dir, clips)
        opening = dict(action="open_channel", channel_id="jazz-pop", name="Late Jazz Pop-up",
                       frequency="FM 104.3", host="guest-c", title="Pop-up Jazz", start_hour=15, end_hour=20)
        await self._call_op("radio_configure", opening)
        channel = self.config.station.channel("jazz-pop")
        with patch("station_breaks.secrets.choice", side_effect=lambda items: items[0]):
            await self.air.tick()
        self.assertEqual(self.store.current_segment(channel.id)["audio_file"], first.filename)
        closed = await self._call_op("radio_configure", dict(action="close_channel", channel_id=channel.id))
        self.assertEqual(closed["structuredContent"]["status"], "confirmed")
        fresh = StationBreaks(self.store.audio_dir, clips)
        (self.data_dir / "station-breaks.json").touch(mode=0o600)
        with patch("station_files.load_breaks", return_value=fresh):
            await reload_station_breaks(self.air, self.data_dir, None)
        self.assertIs(self.air.breaks, fresh)
        opened = await self._call_op("radio_configure", opening)
        self.assertEqual(opened["structuredContent"]["status"], "confirmed")
        args = dict(music=False, remaining=10, now=self.now, tz=self.config.station.tz(), preferred=first)
        with patch.object(self.store, "notice_order", wraps=self.store.notice_order) as recover:
            for _ in range(2):
                self.assertEqual(fresh.select(channel.id, **args), other)
                self.assertEqual(fresh.select("other", **args), first)
            self.assertEqual(recover.call_count, 2)

    def test_notice_history_retries_a_failed_read_on_a_real_start_only(self):
        from dataclasses import replace
        from unittest.mock import Mock
        self._add_breaks()
        a = self.air.breaks.short[0]
        b = replace(a, filename="another-notice.mp3")
        c = replace(a, filename="third-notice.mp3")
        for clip in (b, c):
            (self.store.audio_dir / clip.filename).write_bytes(b"ID3NOTICE")
        reel = StationBreaks(self.store.audio_dir, [a, b, c] + self.air.breaks.music)
        restore = Mock(side_effect=[({}, False), ({}, False), ({a.filename: None, b.filename: None}, True)])
        reel.restore_notices = restore
        args = dict(music=False, remaining=10, now=self.now, tz=self.config.station.tz(), preferred=a)
        for _ in range(3):
            self.assertEqual(reel.select("main", **args), a)
        restore.assert_called_once_with("main")
        reel.started("main", a)
        self.assertNotEqual(reel.select("main", **args), a)
        reel.started("main", b)
        self.assertEqual(reel.select("main", **args), c)
        reel.started("main", c)
        self.assertEqual(restore.call_count, 3)
        self.assertEqual(list(reel.notice_order["main"]), [a.filename, b.filename, c.filename])

    def test_monthly_transition_music_keeps_choices_without_immediate_repeats(self):
        self._add_breaks()
        clips = [StationClip(str(i), "Our music", f"station-{i}.mp3", 37, 6,
                             Rotation("original", months=(6,))) for i in range(4)]
        for clip in clips:
            (self.store.audio_dir / clip.filename).write_bytes(b"ID3MUSIC")
        reel = StationBreaks(self.store.audio_dir, self.air.breaks.short + clips)
        for clip in clips[:3]:
            reel.started("main", clip)
        with patch("station_breaks.secrets.choice", side_effect=lambda choices: choices[0]) as pick:
            reel.select("main", music=True, remaining=None, now=self.now, tz=self.config.station.tz())
        self.assertEqual(set(pick.call_args.args[0]), {clips[0], clips[3]})

    def test_broken_calendar_link_is_a_load_error(self):
        self.assertIsNone(load_breaks(self.data_dir, self.store.audio_dir, timed_minutes=()))
        (self.data_dir / "station-breaks.json").symlink_to("removed-calendar")
        with self.assertRaises((OSError, ValueError)):
            load_breaks(self.data_dir, self.store.audio_dir, timed_minutes=())

    async def test_campaign_waits_for_song_and_gives_the_mic_back_without_splitting_the_pair(self):
        self.now = _kst_ts(16, 27)
        self._with_campaign()
        await self.air.speak(actor="host-a", text="A song for the afternoon", track_id=self.track["id"],
                             consent=True)
        self.now += 6
        await self.air.tick(self.now)
        self.assertEqual(self.store.current_segment("main")["kind"], "track")
        await self.air.speak(actor="host-a", text="Returning after the song", track_id=self.track["id"],
                             consent=True)
        self.now = _kst_ts(16, 30)
        await self.air.tick(self.now)
        self.assertEqual(self.store.current_segment("main")["kind"], "track")
        self.now = self.store.current_segment("main")["ends_at"]
        await self.air.tick(self.now)
        self.assertEqual(self.store.current_segment("main")["title"], "Campaign")
        self.assertFalse(self.air.breaks.notice_order.get("main"))
        self.assertIsNone(self.store.last_station_slot("cinema"))
        self.assertEqual(self.store.last_station_slot("main"), _kst_ts(16, 30))
        self._with_campaign()  # worker replacement must not reset slot deduplication
        self.now += 9
        await self.air.tick(self.now)
        self.assertEqual(self.store.current_segment("main")["text"], "Returning after the song")
        self.now += 6
        await self.air.tick(self.now)
        self.assertEqual(self.store.current_segment("main")["kind"], "track")
        self.now = self.store.current_segment("main")["ends_at"]
        await self.air.tick(self.now)
        self.assertNotEqual(self.store.current_segment("main")["title"], "Campaign")
        self.assertEqual(len(self.store.playlist("main", now=self.now)), 2)
        self.assertEqual(set(self.store.recent_timed_starts("main", self.now - 3600)), {"station-campaign.mp3"})

    async def test_timed_insert_does_not_delay_a_verified_bulletin_past_expiry(self):
        (self.data_dir / "news-feeds.json").write_text('{"version":1,"channels":{"main":["seoul"]}}')
        self.now = _kst_ts(16, 27)
        self._with_campaign()
        await self.air.speak(actor="host-a", text="This song", track_id=self.track["id"], consent=True)
        self.now += 6
        await self.air.tick(self.now)
        cut = self.store.current_segment("main")["ends_at"]
        item_id = self.store.accept_lead("main", {
            "title": "News", "source_id": "seoul", "publisher": "Seoul", "published_at": self.now-1,
            "expires_at": cut+7, "url": "https://mediahub.seoul.go.kr/archives/42",
        }, self.now)
        await self.air.air_newsroom_item(actor="host-a", item=self.store.get_newsroom_item(item_id),
                                          verified_source=True, consent=True, spoken_text="The city reports.")
        self.assertTrue(self.air.next_break(self.config.station.channel("main"), self.now)["script_ready"])
        self.now = cut
        await self.air.tick(self.now)
        self.assertEqual(self.store.current_segment("main")["text"], "The city reports.")
        self.assertEqual(self.store.get_newsroom_item(item_id)["status"], "aired")

    async def test_timed_insert_leaves_room_for_the_complete_requested_track(self):
        self.now = _kst_ts(17, 53) + 38
        self._add_breaks()
        spot = StationClip("Ad", "Ad", "station-ad.mp3", 9, None,
                           Rotation("ad", (6,), ("cinema",), self.now, self.now + 86400, 55))
        (self.store.audio_dir / spot.filename).write_bytes(b"ID3AD")
        self.air.breaks = StationBreaks(self.store.audio_dir, self.air.breaks.short + self.air.breaks.music + [spot])
        await self.air.speak(actor="host-b", text="A theme", track_id=self.track["id"], consent=True)
        self.now += 6
        await self.air.tick(self.now)
        req = self.store.add_listener_request(
            channel="cinema", listener_name="L", query_text="OST", track_id=self.track["id"], now=self.now,
        )
        await self.air.speak(actor="host-b", text="One last request", consent=True,
                             track_id=self.track["id"], request_id=req["id"])
        self.now += 185
        await self.air.tick(self.now)
        self.assertEqual(self.store.current_segment("cinema")["text"], "One last request")
        self.now += 6
        await self.air.tick(self.now)
        self.assertEqual(self.store.current_segment("cinema")["duration"], 185)
        self.assertIsNone(self.store.last_station_slot("cinema"))

    async def test_replaced_calendar_revokes_a_playing_campaign_on_both_public_paths(self):
        self.now = _kst_ts(16, 30)
        self._with_campaign()
        await self.air.tick(self.now)
        playing = self.store.current_segment("main")
        self.assertEqual(playing["title"], "Campaign")
        self.now += 2
        self._add_breaks()
        self.assertFalse(self.air.public_on_air("main")["playing"])
        self.assertNotIn(playing["id"], [s["id"] for s in self.air.playing_now()])
        await self.air.tick(self.now)
        self.assertEqual(self.store.get_segment(playing["id"])["ends_at"], self.now)
        self.assertEqual(self.store.current_segment("main")["speaker"], "station")
        self.assertNotEqual(self.store.current_segment("main")["title"], "Campaign")

    async def test_repeat_limit_begins_at_actual_onset_even_for_a_late_campaign(self):
        self.now = _kst_ts(16, 37)
        self._with_campaign()
        await self.air.tick(self.now)
        self.assertEqual(self.store.current_segment("main")["title"], "Campaign")
        self.now = _kst_ts(20, 30)
        await self.air.tick(self.now)
        self.assertNotEqual(self.store.current_segment("main")["title"], "Campaign")

    async def test_restart_and_stop_before_first_note_does_not_repeat_last_heard_song(self):
        from station_files import reload_station_breaks

        self._add_breaks()
        first = self.air.breaks.music[0]
        from dataclasses import replace
        first = replace(first, rotation=Rotation("original"))
        second = replace(first, filename="station-second.mp3", title="Another original")
        (self.store.audio_dir / second.filename).write_bytes(b"ID3SECOND")
        clips = self.air.breaks.short + [first, second]
        self.air.breaks = StationBreaks(self.store.audio_dir, clips)
        await self.air.tick(self.now)
        self.now += 8
        await self.air.tick(self.now)
        played = self.store.current_segment("main")
        self.now += 37
        await self.air.tick(self.now)
        self.now += 8
        await self.air.tick(self.now)
        intro = self.store.current_segment("main")
        self.assertNotEqual(played["audio_file"], intro["audio_file"])
        self.now += 2
        await self.air.shutdown()
        self.air = AirEngine(self.store, self.config, self.voice, clock=lambda: self.now,
                             local_playback=LocalPlayback(enabled=False))
        self.air.reconcile_on_boot(self.now)
        with patch("station_files.load_breaks", return_value=StationBreaks(self.store.audio_dir, clips)), \
             patch("station_files._break_revision", return_value="reopen"):
            await reload_station_breaks(self.air, self.data_dir, None)
        await self.air.tick(self.now)
        self.assertEqual(self.store.current_segment("main")["id"], intro["id"])
        self.now += 1
        await self.air.control(actor=None, command=ControlCommand.PAUSE)
        self.assertEqual(self.store.recent_station_starts("main", music=True), [played["audio_file"]])
        self.assertEqual([s["title"] for s in self.store.playlist("main", now=self.now)], [played["title"]])
        self.now += 1
        await self.air.control(actor=None, command=ControlCommand.RESUME)
        self.assertEqual(self.store.current_segment("main")["title"], "Station notice")
        self.now += 8
        await self.air.tick(self.now)
        self.assertEqual(self.store.current_segment("main")["audio_file"], intro["audio_file"])

    async def test_restart_recovers_recent_clips_and_only_reuses_measured_audio(self):
        import hashlib
        from station_files import reload_station_breaks

        folder = self.data_dir / "station-breaks"
        folder.mkdir(mode=0o700)
        entries = []
        for title, offset in (("Notice", None), ("Song one", 5), ("Song two", 4)):
            raw = b"ID3" + title.encode()
            digest = hashlib.sha256(raw).hexdigest()
            (folder / f"{digest}.mp3").write_bytes(raw)
            entries.append(dict(sha256=digest, seconds=15, title=title, notice="Station ID", music_after=offset))
        manifest = self.data_dir / "station-breaks.json"
        manifest.write_text(json.dumps(dict(version=1, clips=entries)))
        with patch("station_breaks.probe_audio_duration", return_value=15) as probe:
            await reload_station_breaks(self.air, self.data_dir, None)
            self.assertEqual(probe.call_count, 3)
            await self.air.tick(self.now)
            notice = self.store.current_segment("main")
            self.assertEqual(notice["title"], "Notice")
            self.air = AirEngine(self.store, self.config, self.voice, clock=lambda: self.now)
            cached = self.store.station_measurements()
            cached[notice["audio_file"]] += 1
            self.store.save_station_measurements(cached)
            probe.reset_mock()
            self.now += 3
            await reload_station_breaks(self.air, self.data_dir, None)
            self.assertFalse(self.air.breaks_error)
            probe.assert_called_once()
            await self.air.tick(self.now)
            self.assertEqual(self.store.current_segment("main")["id"], notice["id"])
            self.now += 12
            await self.air.tick(self.now)
            first = self.store.current_segment("main")
            self.assertIn(first["title"], ("Song one", "Song two"))
            first_id = first["audio_file"]
            self.assertEqual(self.store.recent_station_starts("main", music=True), [first_id])
            self.air.breaks = None
            probe.reset_mock()
            await reload_station_breaks(self.air, self.data_dir, None)
            probe.assert_not_called()
            self.assertEqual(self.air.breaks.recent["main", True], [first_id])
            for _ in range(2):
                self.now += 15
                await self.air.tick(self.now)
            self.assertNotEqual(self.store.current_segment("main")["audio_file"], first_id)
            entries[0]["seconds"] = 30
            manifest.write_text(json.dumps(dict(version=1, clips=entries)))
            await reload_station_breaks(self.air, self.data_dir, None)
            self.assertTrue(self.air.breaks_error)
            probe.assert_called_once()
            probe.reset_mock()
            entries[0]["seconds"] = 15
            raw = b"ID3Replacement"
            entries[0]["sha256"] = hashlib.sha256(raw).hexdigest()
            target = folder / (entries[0]["sha256"] + ".mp3")
            target.write_bytes(raw)
            manifest.write_text(json.dumps(dict(version=1, clips=entries)))
            await reload_station_breaks(self.air, self.data_dir, None)
            self.assertFalse(self.air.breaks_error)
            probe.assert_called_once()
            import sqlite3
            self.air.breaks = None
            probe.reset_mock()
            with patch.object(self.store, "station_measurements", side_effect=sqlite3.OperationalError()), \
                 patch.object(self.store, "recent_station_starts", side_effect=sqlite3.OperationalError()), \
                 patch.object(self.store, "save_station_measurements", side_effect=sqlite3.OperationalError()):
                await reload_station_breaks(self.air, self.data_dir, None)
                self.assertFalse(self.air.breaks_error)
                self.assertTrue(self.air.breaks.ready())
                self.assertEqual(probe.call_count, 3)
            target.write_bytes(b"Changed")
            await reload_station_breaks(self.air, self.data_dir, None)
            self.assertTrue(self.air.breaks_error)

    async def test_calendar_reload_holds_timed_media_on_error_and_restores_on_valid_publication(self):
        from station_files import reload_station_breaks
        self._with_campaign()
        first = self.air.breaks
        index = self.data_dir / "station-breaks.json"
        index.write_text("{")
        rev = await reload_station_breaks(self.air, self.data_dir, None)
        self.assertIsNone(rev)
        self.assertTrue(first.suspended)
        self.now = _kst_ts(16, 30)
        await self.air.tick(self.now)
        self.assertEqual(self.store.current_segment("main")["title"], "Station notice")
        status = await self._call_keeper("host-a", "radio_status", {"channel": "main"})
        self.assertFalse(status["structuredContent"]["channel"]["station_breaks_ready"])
        index.write_text("updated")
        self._with_campaign()
        second, self.air.breaks = self.air.breaks, first
        with patch("station_files.load_breaks", return_value=second) as load:
            rev = await reload_station_breaks(self.air, self.data_dir, rev)
            self.assertIsNotNone(rev)
            self.assertIs(self.air.breaks, second)
            self.assertFalse(self.air.breaks_error)
            status = await self._call_keeper("host-a", "radio_status", {"channel": "main"})
            calendar = status["structuredContent"]["channel"]["station_calendar"]
            self.assertEqual(calendar["eligible"]["campaign"], 1)
            await reload_station_breaks(self.air, self.data_dir, rev)
            load.assert_called_once()

    def daily_breaks(self):
        self.cfg_path.write_text(self.cfg_path.read_text().replace(
            "[station]", "[station]\none_play_per_day = true", 1))
        self.config.reload_strict()
        self._add_breaks()
        source = "a" * 64
        variants = [StationClip("Theme", "Intro", name, 37, 6, Rotation("original"), source)
                    for name in ("station-original.mp3", "station-edit.mp3")]
        (self.store.audio_dir / variants[1].filename).write_bytes(b"ID3EDIT")
        self.air.breaks = StationBreaks(self.store.audio_dir, self.air.breaks.short + variants)
        return source

    async def test_one_play_per_day_follows_the_original_across_edits_shows_and_restarts(self):
        self.now = _kst_ts(9, 10)
        source = self.daily_breaks()
        await self.air.tick()
        music = await self.finish_current()
        self.assertEqual(self.store.music_offset(music), 6)
        self.assertEqual(self.store.station_music_since("main", self.now, music["ends_at"], self.now + 5), [])
        heard = [(music["audio_file"], source)]
        self.assertEqual(self.store.station_music_since("main", self.now, music["ends_at"], self.now + 6), heard)
        self.assertEqual(self.store.station_music_since("cinema", self.now, music["ends_at"], self.now + 6), [])
        reopened = RadioStore(self.store.state_dir)
        try:
            self.assertEqual(reopened.station_music_since("main", self.now, music["ends_at"], music["ends_at"]), heard)
        finally:
            reopened.close()
        self.air.breaks.recent.clear()
        self.now = _kst_ts(20)
        await self.air.tick()
        self.assertIsNone(self.store.music_offset(self.store.current_segment("main")))
        self.assertIsNone(self.store.music_offset(await self.finish_current()))
        self.now = _kst_ts(23, 59) + 60
        await self.air.tick()
        first = self.store.current_segment("main")
        if self.store.music_offset(first) is None:
            first = await self.finish_current()
        self.assertEqual(self.store.music_offset(first), 6)

    async def test_interrupting_the_station_intro_leaves_the_music_eligible(self):
        self.daily_breaks()
        await self.air.tick()
        music = await self.finish_current()
        self.now += 2
        self.store.finish_segment(music["id"], SegmentStatus.SKIPPED, self.now)
        await self.air.tick()
        self.assertIsNone(self.store.music_offset(self.store.current_segment("main")))
        self.assertEqual(self.store.music_offset(await self.finish_current()), 6)

    async def test_same_original_cannot_return_via_vault_or_pinned_local_recording(self):
        source = self.daily_breaks()
        local_id = "local:" + "c" * 64
        self.cfg_path.write_text(self.cfg_path.read_text() + (
            f'\n[[recordings]]\ntracks = ["{local_id}", "{self.track["id"]}"]\n'
            f'local_sha256 = {{ "{local_id}" = "{source}" }}\n'
        ))
        self.config.reload_strict()
        await self.air.tick()
        music = await self.finish_current()
        self.now = music["ends_at"]
        await self.air.tick()
        for track in ("vault:" + source, local_id, self.track["id"]):
            self.assertTrue(self.air.scripts.played_recently("main", track, self.now))
        self.now = music["started_at"] - 1
        self.assertTrue(self.air.scripts.played_recently("main", "vault:" + source, self.now))

    async def test_station_notice_and_announced_original_cover_even_an_unassigned_show(self):
        self._add_breaks()
        await self.air.tick(self.now)
        booked = self.air.active_shift("host-b", self.now)
        await self._call_op("radio_shifts", {"action": "release", "shift_id": booked["id"]})
        await self.air.tick(self.now)
        for _ in range(2):
            short = self.store.current_segment("cinema")
            self.assertEqual(short["text"], "Station notice begins")
            self.now = short["ends_at"]
            await self.air.tick(self.now)
            fill = self.store.current_segment("cinema")
            self.assertEqual(fill["started_at"], self.now)
            self.assertEqual(fill["speaker"], "station")
            self.assertEqual(fill["text"], "Station original begins")
            before = self.store.playlist("cinema", now=self.now + 5)
            played = self.store.playlist("cinema", now=self.now + 6)
            self.assertEqual(len(played), len(before) + 1)
            self.assertEqual(played[0]["started_at"], self.now + 6)
            self.assertEqual(played[0]["duration"], 31)
            self.now = fill["ends_at"]
            await self.air.tick(self.now)
        self.assertIsNone(self.air.active_shift("host-b", self.now))
        self.assertEqual(self.store.get_shift_by_id(booked["id"])["breaks_delivered"], 0)
        self.assertFalse(self.voice.calls)

    async def test_ready_host_takes_the_next_break_and_the_other_channel_keeps_playing(self):
        self._add_breaks()
        await self.air.tick(self.now)
        first = self.store.current_segment("main")
        self.assertEqual(first["kind"], "spot")
        with self.assertRaisesRegex(ValueError, "introduction"):
            await self.air.play_track(actor="host-a", track_id=self.track["id"])
        await self.air.speak(actor="host-a", text="Back at the microphone", consent=True,
                             track_id=self.track["id"])
        self.now = first["ends_at"]
        await self.air.tick(self.now)
        self.assertEqual(self.store.current_segment("main")["speaker"], "host-a")
        self.assertEqual(self.store.current_segment("cinema")["text"], "Station original begins")
        self.assertEqual(self.air.active_shift("host-a", self.now)["breaks_delivered"], 1)
        self.assertEqual(self.air.active_shift("host-b", self.now)["breaks_delivered"], 0)
        self.now = _kst_ts(18, 0)
        await self.air.tick(self.now)
        self.assertIsNone(self.store.current_segment("cinema"))

    async def test_host_search_and_live_intro_survive_automatic_station_fill(self):
        self._add_breaks()
        await self.air.tick(self.now)
        info = await self._call_keeper("host-a", "radio_status", {"channel": "main"})
        revision = info["structuredContent"]["queue_revision"]
        first = self.store.current_segment("main")
        self.now = first["ends_at"]
        await self.air.tick(self.now)
        current = self.store.current_segment("main")
        self.assertNotEqual(first["id"], current["id"])
        query = {"channel": "main", "query": "Cinema", "source": "catalog", "queue_revision": revision}
        found = await self._call_keeper("host-a", "radio_search", query)
        self.assertFalse(found["isError"], found)
        self.assertGreater(found["structuredContent"]["count"], 0)
        self.now = current["ends_at"]
        await self.air.tick(self.now)
        before = self.store.current_segment("main")
        args = {"channel": "main", "text": "Listen to the piano.", "consent": True,
                "track_id": self.track["id"], "queue_revision": revision}
        intro = await self._call_keeper("host-a", "radio_speak", args)
        self.assertFalse(intro["isError"], intro)
        self.assertEqual(self.store.current_segment("main")["id"], before["id"])
        self.assertEqual([r["kind"] for r in self.store.queued_segments("main")], ["voice", "track"])
        duplicate = await self._call_keeper("host-a", "radio_speak", args)
        self.assertEqual(duplicate["structuredContent"]["code"], "queue_changed")
        self.now = before["ends_at"]
        await self.air.tick(self.now)
        self.assertEqual(self.store.current_segment("main")["speaker"], "host-a")
        self.assertEqual(self.store.next_queued("main")["track_id"], self.track["id"])

    async def test_final_station_id_closes_the_presenter_opening_before_the_hour(self):
        signoff = _kst_ts(18, 0)
        self.now = signoff - 13
        self._add_breaks()
        await self.air.tick(self.now)
        info = await self._call_keeper("host-b", "radio_status", {"channel": "cinema"})
        previous = info["structuredContent"]["queue_revision"]
        self.now = self.store.current_segment("cinema")["ends_at"]
        await self.air.tick(self.now)
        last = self.store.current_segment("cinema")
        self.assertEqual(last["ends_at"], signoff)
        answer = await self._call_keeper("host-b", "radio_speak", {
            "channel": "cinema", "queue_revision": previous, "consent": True, "text": "One more thing.",
        })
        self.assertTrue(answer["isError"])
        self.assertEqual(answer["structuredContent"]["code"], "queue_changed")
        latest = self.air.queue_revision("host-b", "cinema", self.now)
        self.assertNotEqual(latest, previous)
        retry = await self._call_keeper("host-b", "radio_speak", {
            "channel": "cinema", "queue_revision": latest, "consent": True, "text": "One more thing.",
        })
        self.assertTrue(retry["isError"])
        self.assertEqual(retry["structuredContent"]["code"], "no_airtime")
        self.assertFalse(self.voice.calls)
        self.assertFalse(self.store.queued_segments("cinema"))

    async def test_signoff_during_synthesis_cannot_reserve_a_song_without_an_opening(self):
        self.now = _kst_ts(18, 0) - 13
        self._add_breaks()
        await self.air.tick(self.now)
        synthesize = self.voice.synthesize

        async def synthesize_during_signoff(*args, **kwargs):
            self.now = self.store.current_segment("cinema")["ends_at"]
            await self.air.tick(self.now)
            return await synthesize(*args, **kwargs)

        with patch.object(self.voice, "synthesize", synthesize_during_signoff):
            message = await self._call_keeper("host-b", "radio_speak", {
                "channel": "cinema", "text": "One last song.", "track_id": self.track["id"], "consent": True,
            })
        self.assertTrue(message["isError"])
        self.assertEqual(message["structuredContent"]["code"], "no_airtime")
        self.assertEqual(len(self.voice.calls), 1)
        self.assertFalse(self.store.queued_segments("cinema"))

    async def test_station_fill_reserves_the_full_line_and_any_promised_handoff(self):
        signoff = _kst_ts(18, 0)
        self.now = signoff - 51  # Eight-second ID, 37 seconds of music, six seconds left.
        self._add_breaks()
        await self.air.tick(self.now)
        revision = self.air.queue_revision("host-b", "cinema", self.now)
        self.now = self.store.current_segment("cinema")["ends_at"]
        await self.air.tick(self.now)
        current = self.store.current_segment("cinema")
        self.assertEqual(current["ends_at"], signoff - 6)
        request = self.store.add_listener_request(channel="cinema", listener_name="L", query_text="OST", now=self.now)
        line = {"channel": "cinema", "text": "One last thing.", "consent": True, "queue_revision": revision}
        for followup in ({"track_id": self.track["id"], "request_id": request["id"]},
                         {"ask_guest": "guest-c"}):
            result = await self._call_keeper("host-b", "radio_speak", {**line, **followup})
            self.assertTrue(result["isError"])
            self.assertEqual(result["structuredContent"]["code"], "no_airtime")
            self.assertFalse(self.store.queued_segments("cinema"))
            self.assertFalse(self.store.count_open_panel_asks("cinema"))
            self.assertEqual(self.store.get_listener_request(request["id"])["status"], "pending")
        closing = await self._call_keeper("host-b", "radio_speak", line)
        self.assertFalse(closing["isError"], closing)
        self.now = current["ends_at"]
        await self.air.tick(self.now)
        aired = self.store.current_segment("cinema")
        self.assertEqual((aired["speaker"], aired["ends_at"]), ("host-b", signoff))

    async def test_station_fill_cannot_leave_only_the_first_second_of_a_closing_line(self):
        self.now = _kst_ts(18, 0) - 46
        self._add_breaks()
        await self.air.tick(self.now)
        self.now = self.store.current_segment("cinema")["ends_at"]
        await self.air.tick(self.now)
        result = await self._call_keeper("host-b", "radio_speak", {
            "channel": "cinema", "text": "Thanks for listening.", "consent": True,
        })
        self.assertTrue(result["isError"])
        self.assertEqual(result["structuredContent"]["code"], "no_airtime")
        self.assertFalse(self.store.queued_segments("cinema"))

    async def test_station_fill_checks_the_clock_after_the_recording_ends_before_the_next_tick(self):
        signoff = _kst_ts(18, 0)
        # The line fits before synthesis. The break then ends before the clock retires it.
        self.now = signoff - 15
        self._add_breaks()
        await self.air.tick(self.now)
        revision = self.air.queue_revision("host-b", "cinema", self.now)
        self.now = signoff - 8
        self.voice.on_before_finish = lambda: setattr(self, "now", signoff - 0.97)
        result = await self._call_keeper("host-b", "radio_speak", {
            "channel": "cinema", "queue_revision": revision, "text": "A listener picked this.",
            "track_id": self.track["id"], "consent": True,
        })
        self.assertTrue(result["isError"])
        self.assertEqual(result["structuredContent"]["code"], "no_airtime")
        self.assertEqual(len(self.voice.calls), 1)
        self.assertFalse(self.store.queued_segments("cinema"))

    async def _request_after_break(self, remaining, **extra):
        self.now = _kst_ts(18, 0) - remaining - 8
        self._add_breaks()
        await self.air.tick(self.now)
        request = self.store.add_listener_request(
            channel="cinema", listener_name="L", query_text="OST", track_id=self.track["id"], now=self.now,
        )
        result = await self._call_keeper("host-b", "radio_speak", {
            "channel": "cinema", "text": "A listener picked this.", "consent": True,
            "track_id": self.track["id"], "request_id": request["id"], **extra,
        })
        return request["id"], result

    async def _answer_before_request(self, slack):
        rid, result = await self._request_after_break(6 + self.track["seconds"] + slack, ask_guest="guest-c")
        self.assertFalse(result["isError"], result)
        aid = result["structuredContent"]["panel_ask"]["ask_id"]
        self.now = self.store.current_segment("cinema")["ends_at"]
        await self.air.tick(self.now)
        self.now += 1
        answer = await self._call_keeper("guest-c", "radio_panel_reply", {
            "ask_id": aid, "decision": "accept", "consent": True, "text": "Listen to the strings.",
        })
        self.assertEqual(self.store.get_listener_request(rid)["status"], "pending")
        return aid, answer, self.store.queued_segments("cinema")

    async def test_station_fill_guest_cannot_clip_a_reserved_listener_request(self):
        aid, answer, queue = await self._answer_before_request(0)
        self.assertTrue(answer["isError"])
        self.assertEqual(self.store.get_panel_ask(aid)["state"], "open")
        self.assertEqual([r["kind"] for r in queue], ["track"])

    async def test_station_fill_guest_can_take_the_last_free_seconds_before_a_request(self):
        _, answer, queue = await self._answer_before_request(6)
        self.assertFalse(answer["isError"], answer)
        self.assertEqual([r["kind"] for r in queue], ["voice", "track"])

    async def test_station_fill_keeps_a_request_pending_when_only_one_second_would_play(self):
        rid, result = await self._request_after_break(7)
        self.assertTrue(result["isError"])
        self.assertEqual(result["structuredContent"]["code"], "no_airtime")
        self.assertFalse(self.voice.calls)
        self.assertFalse(self.store.queued_segments("cinema"))
        self.assertEqual(self.store.get_listener_request(rid)["status"], "pending")
        self.assertIsNone(self.store.get_listener_request(rid)["reply_segment_id"])

    async def test_delayed_live_intro_does_not_announce_a_song_too_long_for_the_slot(self):
        rid, result = await self._request_after_break(6 + self.track["seconds"])
        self.assertFalse(result["isError"], result)
        intro, song = self.store.queued_segments("cinema")
        self.now = self.store.current_segment("cinema")["ends_at"] + 0.2
        await self.air.tick(self.now)
        for segment in (intro, song):
            saved = self.store.get_segment(segment["id"])
            self.assertEqual(saved["status"], "cancelled")
            self.assertIsNone(saved["started_at"])
        self.assertEqual(self.store.check_listener_request(rid, "cinema", self.track["id"])["status"], "pending")

    async def test_station_fill_allows_a_requested_song_ending_at_signoff(self):
        rid, result = await self._request_after_break(6 + self.track["seconds"])
        self.assertFalse(result["isError"], result)
        for _ in range(2):
            self.now = self.store.current_segment("cinema")["ends_at"]
            await self.air.tick(self.now)
        song = self.store.current_segment("cinema")
        self.assertEqual(song["track_id"], self.track["id"])
        self.assertEqual(song["ends_at"], _kst_ts(18, 0))
        self.assertEqual(song["duration"], self.track["seconds"])
        self.assertEqual(self.store.get_listener_request(rid)["status"], "played")

    async def test_station_fill_does_not_hide_a_cancelled_insert_or_a_timed_notice(self):
        self._add_breaks()
        await self.air.tick(self.now)
        def revision():
            return self.air.queue_revision("host-a", "main", self.now)

        initial = revision()
        row = self.store.enqueue_segment(channel="main", kind=SegmentKind.SPOT, speaker="station",
                                         duration=8, title="Not automatic", now=self.now)
        self.store.finish_segment(row["id"], SegmentStatus.CANCELLED, self.now)
        cancelled = revision()
        self.assertNotEqual(cancelled, initial)
        self.now = self.store.current_segment("main")["ends_at"]
        await self.air.tick(self.now)
        self.assertEqual(revision(), cancelled)
        current = self.store.current_segment("main")
        self.now = current["ends_at"]
        self.store.finish_segment(current["id"], now=self.now)
        timed = self.store.enqueue_segment(channel="main", kind=SegmentKind.SPOT, speaker="station",
                                           duration=8, title="Timed campaign", now=self.now)
        self.store.start_segment(timed["id"], self.now)
        self.store.record_station_play(timed, "campaign", self.now, self.now + 300)
        self.assertNotEqual(revision(), cancelled)
        self.now += 8
        await self.air.tick(self.now)
        self.assertNotEqual(revision(), cancelled)

    async def test_station_breaks_fallback_respects_delay_panel_cooldown_and_clock(self):
        self._add_substitute()
        self.air.breaks = None
        self.air.breaks_error = True
        st = self.air.config.station
        # Initial idle tick before idle_spot_delay_seconds must not spawn station-id.
        await self.air.tick(self.now)
        await asyncio.sleep(0)
        self.assertIsNone(self.store.current_segment("main"))
        self.assertIsNone(self.air._standby["main"].pending)

        # Even past idle_spot_delay_seconds, an open panel ask blocks fallback station-id.
        self.now += st.idle_spot_delay_seconds + 5
        line = self.store.enqueue_segment(kind=SegmentKind.VOICE, duration=1, speaker="host-a",
                                          thread_id="ready", now=self.now - 1)
        self.store.start_segment(line["id"], self.now - 1)
        self.store.finish_segment(line["id"], now=self.now)
        ask = self.store.create_panel_ask(
            ask_segment_id=line["id"],
            guest="guest-c",
            prompt="Ready?",
            now=self.now,
        )
        await self.air.tick(self.now)
        await asyncio.sleep(0)
        self.assertIsNone(self.store.current_segment("main"))
        self.assertIsNone(self.air._standby["main"].pending)

        # A panel's turn is not idle time. Wait for the new delay after it closes.
        self.store.resolve_panel_ask(ask["id"], AskState.DECLINED, now=self.now)
        await self.air.tick(self.now)
        self.assertIsNone(self.air._standby["main"].pending)
        self.now += st.idle_spot_delay_seconds
        await self.air.tick(self.now)
        task = self.air._standby["main"].pending
        self.assertIsNotNone(task)
        await task
        await self.air.tick(self.now)
        cur = self.store.current_segment("main")
        self.assertIsNotNone(cur)
        self.assertEqual(cur["kind"], "spot")
        self.assertEqual(cur["text"], st.name)
        self.assertEqual(cur["started_at"], self.now)
        self.now = cur["ends_at"] + 0.5
        await self.air.tick(self.now)
        self.now = cur["ends_at"] + 59
        await self.air.tick(self.now)
        self.assertIsNone(self.air._standby["main"].pending)
        self.assertIsNone(self.store.current_segment("main"))

    async def test_station_break_leaves_vault_video_audible_but_can_back_a_still_image(self):
        self._add_breaks()
        hub = self.worker.hub
        self.air.stage_active_fn = hub.stage.has_audio

        def show(kind, mime, extension):
            asset, filename, size = hub.vault._store_bytes(kind.encode(), extension)
            hub.vault._record(
                asset_id=asset, kind=kind, origin="fixture", title=kind, artist=None,
                channel_id="main", creator="operator", mime=mime, filename=filename,
                external_ref=None, size=size, duration=None, prompt=None, tags=[],
            )
            hub.stage.cue("operator", {
                "channel": "main", "mode": "video" if kind == "video" else "image_audio",
                "title": kind, "visual_asset": asset,
            }, vault=hub.vault)

        show("video", "video/mp4", ".mp4")
        await self.air.tick(self.now)
        self.assertIsNone(self.store.current_segment("main"))
        self.now += 1
        show("image", "image/png", ".png")
        await self.air.tick(self.now)
        self.assertEqual(self.store.current_segment("main")["speaker"], "station")

    async def test_station_video_needs_an_introduction_but_the_cover_image_can_stay(self):
        self._add_breaks()
        hub = self.worker.hub
        def add_asset(kind, mime, extension):
            asset, filename, size = hub.vault._store_bytes(kind.encode(), extension)
            hub.vault._record(
                asset_id=asset, kind=kind, origin="fixture", title=kind, artist=None,
                channel_id="main", creator="operator", mime=mime, filename=filename,
                external_ref=None, size=size, duration=None, prompt=None, tags=[],
            )
            return asset

        image = add_asset("image", "image/png", ".png")
        video = add_asset("video", "video/mp4", ".mp4")
        args = {"channel": "main", "mode": "image_audio", "title": "Cover", "visual_asset": image}
        cover = await self._call_keeper("host-a", "radio_cue", args)
        self.assertFalse(cover["isError"], cover)
        for mode in ("video", "image_audio"):
            result = await self._call_keeper("host-a", "radio_cue", {**args, "mode": mode, "visual_asset": video})
            self.assertTrue(result["isError"], result)
            self.assertIn("introduction_required", str(result))
            self.assertEqual(hub.stage.active_cue("main", self.now)["visual_asset"], image)

    async def test_stage_titles_leave_room_for_audio_and_video_cannot_bypass_introduction(self):
        self._add_breaks()
        self.air.stage_active_fn = self.worker.hub.stage.has_audio
        args = {"channel": "main", "mode": "talk_show", "title": "On the phone"}
        result = await self._call_keeper("host-a", "radio_cue", args)
        self.assertFalse(result["isError"], result)
        await self.air.tick(self.now)
        self.assertEqual(self.store.current_segment("main")["speaker"], "station")
        result = await self._call_keeper("host-a", "radio_cue", {**args, "video_url": self.track["id"]})
        self.assertTrue(result["isError"])
        self.assertFalse(self.air.stage_active_fn("main", self.now))
        self.worker.hub.stage.cue("operator", {**args, "video_url": self.track["id"], "show_video": False})
        self.assertFalse(self.air.stage_active_fn("main", self.now))
