"""What stops, replaces or outlives a voice that is still being made."""

from __future__ import annotations

import asyncio
from concurrent.futures import ThreadPoolExecutor
import json
from pathlib import Path
import sys
import threading
from unittest.mock import AsyncMock, Mock, patch

sys.path.insert(0, str(Path(__file__).resolve().parent))

from radio_fixture import MULTI_CHANNEL_TOML, _kst_ts
from radio_broadcast_case import BroadcastCase
from models import (
    AskState,
    ControlCommand,
    ReplyDecision,
    RequestStatus,
    SegmentKind,
)
from voice import SpeechTiming, VoiceSynthesizer
from panel_inbox import inbox_payload


class VoiceSynthesis(BroadcastCase):
    async def test_only_the_speaker_gets_their_private_dialect_and_editorial_direction(self):
        from voice import DialogueVoices

        self.air.dialogue_voice = DialogueVoices(self.config, None, audio_dir=self.store.audio_dir,
                                                 ffmpeg="test-encoder")
        self.assertIsNone(self.air.speaker_voice("guest-c", dialogue=True))
        self.cfg_path.write_text(MULTI_CHANNEL_TOML + """
[participants.speech.guest-c]
dialect = "부산"
direction = "리듬의 구체적인 차이 한 가지를 짚어주세요."
models = ["supertonic"]
supertonic_voice = "M2"
""", encoding="utf-8")
        self.config.reload_strict()
        self.assertIs(self.air.speaker_voice("guest-c"), self.air.dialogue_voice)
        self.assertIsNone(self.air.speaker_voice("host-a", dialogue=True))
        await self._question_during_music()
        guest = await self._call_keeper("guest-c", "radio_inbox", {})
        self.assertIn("backchannel", guest["structuredContent"]["questions"][0])
        profile = guest["structuredContent"]["questions"][0]["my_speech"]
        self.assertEqual(profile, {"dialect": "부산", "direction": "리듬의 구체적인 차이 한 가지를 짚어주세요."})
        for who in ("host-a", "guest-c"):
            status = (await self._call_keeper(who, "radio_status", {"channel": "main"}))["structuredContent"]
            self.assertEqual(status["my_speech"], profile if who == "guest-c" else {})
        self.assertNotIn("부산", json.dumps(self.air.public_on_air("main"), ensure_ascii=False))

    async def _profiled_guest(self):
        from voice import DialogueVoices
        self.cfg_path.write_text(MULTI_CHANNEL_TOML + """
[participants.speech.guest-c]
models = ["runtime", "eleven_flash_v2_5"]
""")
        self.config.reload_strict()
        self.air.dialogue_voice = DialogueVoices(self.config, None, audio_dir=self.store.audio_dir,
                                                 ffmpeg="test-encoder")
        turn = await self._question_during_music()
        return turn["panel_ask"]["ask_id"]

    async def test_profile_changed_during_successful_render_discards_unqueued_reply(self):
        aid = await self._profiled_guest()
        output = self.store.audio_dir / ("a" * 64 + ".mp3")

        async def switch_voice(*args, **kwargs):
            self.cfg_path.write_text(self.cfg_path.read_text().replace(
                '"runtime", "eleven_flash_v2_5"', '"supertonic"'))
            self.config.reload_strict()
            output.write_bytes(b"old voice")
            return output.name, 1.0

        with patch.object(VoiceSynthesizer, "synthesize", side_effect=switch_voice):
            with self.assertRaisesRegex(ValueError, "Speaker configuration changed"):
                await self.air.panel_reply(actor="guest-c", ask_id=aid, decision=ReplyDecision.ACCEPT,
                                           consent=True, text="베이스죠.")
        self.assertFalse(output.exists())
        self.assertIsNone(self.store.get_panel_ask(aid)["reply_segment_id"])

    async def test_language_changed_during_successful_render_discards_unqueued_reply(self):
        aid = await self._profiled_guest()

        async def switch_language(speaker, words, **options):
            self.cfg_path.write_text(self.cfg_path.read_text().replace('language = "ko"', 'language = "en"'))
            return await self.voice.synthesize(speaker, words)

        with patch.object(VoiceSynthesizer, "synthesize", side_effect=switch_language):
            with self.assertRaisesRegex(ValueError, "Speaker configuration changed"):
                await self.air.panel_reply(actor="guest-c", ask_id=aid, decision=ReplyDecision.ACCEPT,
                                           consent=True, text="베이스죠.")
        self.assertIsNone(self.store.get_panel_ask(aid)["reply_segment_id"])

    async def test_only_the_selected_voice_mapping_guards_a_delayed_fallback(self):
        from voice import DialogueVoices

        aid = await self._profiled_guest()
        self.cfg_path.write_text(self.cfg_path.read_text().replace(
            '"eleven_flash_v2_5"', '{model="eleven_flash_v2_5", voice="studio"}'))
        self.air.dialogue_voice = DialogueVoices(self.config, None, audio_dir=self.store.audio_dir,
                                                 voices_path=self.config.voices_path)
        voice_map = VoiceSynthesizer(self.store.audio_dir, voices_path=self.config.voices_path)
        for revised in (
            {"studio": "anotherVoice2"},
            {},
            {"studio": "originalVoice1", "unrelated": "anotherVoice2"},
        ):
            with self.subTest(voices=revised):
                self.config.voices_path.write_text('{"studio":"originalVoice1"}')

                def delayed(*args, **options):
                    self.config.voices_path.write_text(json.dumps(revised))
                    return False

                with (
                    patch.object(VoiceSynthesizer, "_synth_runtime_tts_sync", side_effect=delayed),
                    patch.object(VoiceSynthesizer, "_synth_elevenlabs_sync", return_value=False) as paid,
                ):
                    with self.assertRaises(ValueError):
                        await self.air.panel_reply(actor="guest-c", ask_id=aid, decision=ReplyDecision.ACCEPT,
                                                   consent=True, text="베이스죠.")
                    self.assertEqual(voice_map._load_voices(), revised)
                    if revised.get("studio") != "originalVoice1":
                        paid.assert_not_called()
                    else:
                        paid.assert_called_once()
                        self.assertEqual(paid.call_args.kwargs["selected_id"], "originalVoice1")
                self.assertIsNone(self.store.get_panel_ask(aid)["reply_segment_id"])

    async def test_voice_mapping_changed_at_the_worker_lookup_blocks_a_paid_attempt(self):
        from voice import DialogueModel, DialogueVoices

        aid = await self._profiled_guest()
        self.config.voices_path.write_text('{"guest-c":"originalVoice1"}')
        self.air.dialogue_voice = DialogueVoices(self.config, None, audio_dir=self.store.audio_dir,
                                                 voices_path=self.config.voices_path)
        attempts = VoiceSynthesizer._attempts

        def edit_at_lookup(renderer, *args, **kwargs):
            if renderer.dialogue_model == DialogueModel.FLASH:
                self.config.voices_path.write_text('{"guest-c":"anotherVoice2"}')
            yield from attempts(renderer, *args, **kwargs)

        with (
            patch.object(VoiceSynthesizer, "_attempts", edit_at_lookup),
            patch.object(VoiceSynthesizer, "_synth_runtime_tts_sync", return_value=False),
            patch.object(VoiceSynthesizer, "_synth_elevenlabs_sync", return_value=False) as paid,
        ):
            with self.assertRaises(ValueError):
                await self.air.panel_reply(actor="guest-c", ask_id=aid, decision=ReplyDecision.ACCEPT,
                                           consent=True, text="베이스죠.")
            paid.assert_not_called()

    async def _queued_flash(self, action):
        from voice import DialogueModel

        aid = await self._profiled_guest()
        loop = asyncio.get_running_loop()
        waiting, release = asyncio.Event(), threading.Event()

        class DelayedWorker(ThreadPoolExecutor):
            delay_next = False

            def submit(self, fn, /, *args, **kwargs):
                if not self.delay_next:
                    return super().submit(fn, *args, **kwargs)
                self.delay_next = False

                def after_delay():
                    # This job already owns a worker, so cancelling the asyncio
                    # task alone cannot remove it from the executor queue.
                    loop.call_soon_threadsafe(waiting.set)
                    if not release.wait(timeout=5):
                        raise AssertionError("Timed out waiting to release the queued renderer")
                    return fn(*args, **kwargs)

                return super().submit(after_delay)

        pool = DelayedWorker(max_workers=1)
        loop.set_default_executor(pool)
        synthesize = VoiceSynthesizer.synthesize

        async def observe(renderer, *args, **kwargs):
            pool.delay_next = renderer.dialogue_model == DialogueModel.FLASH
            return await synthesize(renderer, *args, **kwargs)

        with (
            patch.object(VoiceSynthesizer, "synthesize", observe),
            patch.object(VoiceSynthesizer, "_synth_runtime_tts_sync", return_value=False),
            patch.object(VoiceSynthesizer, "_synth_elevenlabs_sync", return_value=False) as flash,
        ):
            job = asyncio.create_task(self.air.panel_reply(
                actor="guest-c", ask_id=aid, decision=ReplyDecision.ACCEPT, consent=True, text="베이스죠."))
            job.add_done_callback(lambda _: waiting.set())
            try:
                await waiting.wait()
                self.assertFalse(job.done())
                if action == "withdraw":
                    await self.air.panel_withdraw(actor="guest-c", ask_id=aid)
                elif action == "stop":
                    await self.air.control(actor=None, command=ControlCommand.STOP, channel="main")
                elif action == "profile":
                    self.cfg_path.write_text(self.cfg_path.read_text().replace(
                        '"runtime", "eleven_flash_v2_5"', '"supertonic"'))
                    self.config.reload_strict()
                elif action == "cancel":
                    job.cancel()
                    with self.assertRaises(asyncio.CancelledError):
                        await job
            finally:
                release.set()
            if action != "cancel":
                with self.assertRaises(ValueError):
                    await job
            await asyncio.to_thread(lambda: None)  # The delayed worker has returned.
            if action == "allow":
                flash.assert_called_once()
            else:
                flash.assert_not_called()

    async def test_delayed_provider_runs_if_the_invitation_is_current(self):
        await self._queued_flash("allow")

    async def test_delayed_provider_rechecks_withdrawal(self):
        await self._queued_flash("withdraw")

    async def test_delayed_provider_rechecks_stop(self):
        await self._queued_flash("stop")

    async def test_delayed_provider_rechecks_the_guest_profile(self):
        await self._queued_flash("profile")

    async def test_delayed_provider_stops_on_task_cancellation(self):
        await self._queued_flash("cancel")

    async def test_cancelling_standby_during_synthesis_blocks_the_next_provider(self):
        from models import Spot

        loop = asyncio.get_running_loop()
        loop.set_default_executor(ThreadPoolExecutor(max_workers=1))
        started, release = asyncio.Event(), threading.Event()
        self.air.voice = VoiceSynthesizer(self.store.audio_dir, runtime_tts=True)
        buffer = self.air._buffer("main")

        def busy(*args, **options):
            loop.call_soon_threadsafe(started.set)
            if not release.wait(timeout=5):
                raise AssertionError("Timed out waiting to release the standby renderer")
            return False

        with (
            patch.object(self.air.voice, "_synth_elevenlabs_sync", side_effect=busy),
            patch.object(self.air.voice, "_synth_runtime_tts_sync", return_value=False) as fallback,
            patch.object(self.air.voice, "_synth_supertonic_sync", return_value=False),
            patch.object(self.air.voice, "_synth_macos_say_sync", return_value=False),
        ):
            pending = buffer.pending = asyncio.create_task(buffer._render(Spot("test", "안내", "잠시만요."), "ko"))
            pending.add_done_callback(lambda _: started.set())
            try:
                await started.wait()
                self.assertFalse(pending.done())
                await self.air.control(actor=None, command=ControlCommand.STOP, channel="main")
            finally:
                release.set()
            await asyncio.to_thread(lambda: None)
            fallback.assert_not_called()

    async def test_first_guest_profile_stops_the_default_chain_before_runtime(self):
        from voice import DialogueVoices

        turn = await self._question_during_music()
        self.air.dialogue_voice = DialogueVoices(self.config, None, audio_dir=self.store.audio_dir)
        self.air.voice = VoiceSynthesizer(self.store.audio_dir, runtime_tts=True)

        def switch_to_local(*args, **kwargs):
            self.cfg_path.write_text(MULTI_CHANNEL_TOML + """
[participants.speech.guest-c]
models = ["supertonic"]
""")
            return False

        with (
            patch.object(self.air.voice, "_synth_elevenlabs_sync", side_effect=switch_to_local) as first,
            patch.object(self.air.voice, "_synth_runtime_tts_sync", return_value=False) as runtime,
            patch.object(self.air.voice, "_synth_supertonic_sync", return_value=False),
            patch.object(self.air.voice, "_synth_macos_say_sync", return_value=False),
        ):
            with self.assertRaises(ValueError):
                await self.air.panel_reply(actor="guest-c", ask_id=turn["panel_ask"]["ask_id"],
                                           decision=ReplyDecision.ACCEPT, consent=True, text="베이스죠.")
            first.assert_called_once()
            runtime.assert_not_called()

    def _enable_speaker_fallback(self, host="host-a"):
        from voice import DialogueVoices

        self.cfg_path.write_text(MULTI_CHANNEL_TOML + f"""
[participants.speech.{host}]
models = ["runtime", "eleven_flash_v2_5"]
[participants.speech.guest-c]
models = ["runtime", "eleven_flash_v2_5"]
""")
        self.config.reload_strict()
        self.air.dialogue_voice = DialogueVoices(self.config, None, audio_dir=self.store.audio_dir)

    async def _assert_no_new_provider(self, operation, revoke):
        async def unavailable(*args, **kwargs):
            revoke()
            return None, 0

        with patch.object(VoiceSynthesizer, "synthesize", side_effect=unavailable) as synth:
            with self.assertRaises(ValueError):
                await operation
            synth.assert_awaited_once()
        self.assertFalse(self.store.queued_segments("main"))
        self.assertIsNone(self.store.current_segment("main"))

    async def test_standby_fallback_requires_a_current_offer(self):
        from models import StandbyState

        self._enable_speaker_fallback()
        for reason in ("decline", "expires", "return"):
            with self.subTest(reason=reason):
                ch = self.config.station.channel("main")
                offer = self.store.create_standby_offer(
                    channel="main", slot_start=ch.current_show(self.now, self.config.station.tz())[1],
                    primary_host="host-a", programme_key=self.air._programme_key(ch, self.now),
                    relief_host="guest-c", expires_at=self.now + 120, now=self.now,
                )

                def end_offer():
                    if reason == "decline":
                        self.store.resolve_standby_offer(offer["id"], StandbyState.DECLINED, now=self.now)
                    elif reason == "return":
                        self.store.cancel_open_standby_offers("main", now=self.now)
                    else:
                        self.now = offer["expires_at"]

                await self._assert_no_new_provider(self.air.standby_reply(
                    actor="guest-c", offer_id=offer["id"], decision=ReplyDecision.ACCEPT,
                    consent=True, text="오늘은 제가 왔습니다.",
                ), end_offer)

    async def test_named_bulletin_fallback_stops_on_dismissal(self):
        from models import NewsroomKind, NewsroomStatus

        self._enable_speaker_fallback()
        item = self.store.create_newsroom_item(kind=NewsroomKind.BULLETIN, author="host-a",
                                               title="소식", body="공연은 내일입니다.", now=self.now)

        def dismiss():
            self.store.update_newsroom_item(item["id"], status=NewsroomStatus.DISMISSED,
                                            handled_by="host-a", now=self.now)

        await self._assert_no_new_provider(
            self.air.air_newsroom_item(item=item, actor="host-a", consent=True), dismiss,
        )

    async def test_stop_discards_a_direct_bulletin_and_blocks_the_next_voice_model(self):
        from models import NewsroomKind, NewsroomStatus

        self._enable_speaker_fallback()
        item = self.store.create_newsroom_item(kind=NewsroomKind.BULLETIN, author="host-a",
                                               title="소식", body="공연은 내일입니다.", now=self.now)
        # Stop twice at the same clock value. A timestamp cannot identify this turn.
        await self.air.control(actor=None, command=ControlCommand.STOP, channel="main")
        for success in (False, True):
            with self.subTest(success=success):
                async def stopped(speaker, words, **options):
                    await self.air.control(actor=None, command=ControlCommand.STOP, channel="main")
                    return await self.voice.synthesize(speaker, words) if success else (None, 0)

                with patch.object(VoiceSynthesizer, "synthesize", side_effect=stopped) as renderer:
                    with self.assertRaises(ValueError):
                        await self.air.air_newsroom_item(item=item, actor="host-a", consent=True)
                    renderer.assert_awaited_once()
                self.assertIsNone(self.store.current_segment("main"))
                self.assertFalse(self.store.queued_segments("main"))
                self.assertEqual(self.store.get_newsroom_item(item["id"])["status"], NewsroomStatus.PENDING)
                self.assertFalse(list(self.store.audio_dir.glob("*.mp3")))

    async def test_the_voice_the_station_chose_reads_anonymous_news(self):
        from models import NewsroomKind

        self.cfg_path.write_text(MULTI_CHANNEL_TOML + """
[participants.speech.station]
models = ["supertonic"]
""", encoding="utf-8")
        self.config.reload_strict()
        self.air.dialogue_voice = Mock(synthesize=AsyncMock(side_effect=self.voice.synthesize))
        self.air.voice = Mock(synthesize=AsyncMock())
        item = self.store.create_newsroom_item(kind=NewsroomKind.BULLETIN, author="host-a",
                                               title="소식", body="공연은 내일입니다.", now=self.now)
        await self.air.air_newsroom_item(item=item, actor=None, consent=True)
        self.air.dialogue_voice.synthesize.assert_awaited_once()
        self.air.voice.synthesize.assert_not_awaited()

    async def test_stop_blocks_fallback_for_anonymous_news_and_station_spots(self):
        from models import NewsroomKind, NewsroomStatus

        self.air.voice = VoiceSynthesizer(self.store.audio_dir, runtime_tts=True)
        loop = asyncio.get_running_loop()

        def stop_during_render(*args, **options):
            stop = self.air.control(actor=None, command=ControlCommand.STOP, channel="main")
            asyncio.run_coroutine_threadsafe(stop, loop).result()
            return False

        for kind, actor in ((NewsroomKind.BULLETIN, None), (NewsroomKind.SPOT, None),
                            (NewsroomKind.SPOT, "host-a")):
            with self.subTest(kind=kind, actor=actor):
                item = self.store.create_newsroom_item(kind=kind, author="host-a", title="소식",
                                                       body="다음 방송은 내일입니다.", now=self.now)
                with (
                    patch.object(self.air.voice, "_synth_elevenlabs_sync", side_effect=stop_during_render) as first,
                    patch.object(self.air.voice, "_synth_runtime_tts_sync", return_value=False) as runtime,
                    patch.object(self.air.voice, "_synth_supertonic_sync", return_value=False),
                    patch.object(self.air.voice, "_synth_macos_say_sync", return_value=False),
                ):
                    with self.assertRaises(ValueError):
                        await self.air.air_newsroom_item(item=item, actor=actor, consent=True)
                    first.assert_called_once()
                    self.assertEqual(first.call_args.kwargs["spot_kind"],
                                     "promo" if kind == NewsroomKind.SPOT else None)
                    runtime.assert_not_called()
                self.assertEqual(self.store.get_newsroom_item(item["id"])["status"], NewsroomStatus.PENDING)
                self.assertFalse(self.store.queued_segments("main"))

    async def test_standby_cleanup_allows_other_channels_to_play_and_preserves_new_work(self):
        for command in (ControlCommand.STOP, ControlCommand.PAUSE, None):
            with self.subTest(command=command):
                started, draining, release = asyncio.Event(), asyncio.Event(), asyncio.Event()

                async def pending_spot():
                    started.set()
                    try:
                        await asyncio.Future()
                    finally:
                        draining.set()
                        await release.wait()

                old = self.air._buffer("main")
                old.pending = asyncio.create_task(pending_spot())
                await started.wait()
                stopping = asyncio.create_task(
                    self.air.close_channel_runtime("main") if command is None
                    else self.air.control(actor=None, command=command, channel="main")
                )
                await draining.wait()
                try:
                    self.assertFalse(self.air._tick_lock.locked())
                    self.assertNotIn("main", self.air._standby)
                    if command == ControlCommand.PAUSE:
                        await self.air.control(actor=None, command=ControlCommand.RESUME, channel="main")
                    await self.air.control(actor=None, command=ControlCommand.STOP, channel="cinema")
                    await self.air.speak(actor="host-b", channel="cinema", text="영화 이야기입니다.", consent=True)
                    self.assertEqual(self.store.current_segment("cinema")["speaker"], "host-b")
                    new = self.air._buffer("main")
                    self.assertIsNot(new, old)
                finally:
                    release.set()
                    await stopping
                self.assertIs(self.air._standby["main"], new)

    async def test_stopping_revokes_the_invitation_before_waiting_for_background_audio(self):
        aid = await self._profiled_guest()
        started, resume = asyncio.Event(), asyncio.Event()

        async def first_provider(*args, **kwargs):
            started.set()
            await resume.wait()
            return None, 0

        async def drain(channels):
            resume.set()
            with self.assertRaises(ValueError):
                await reply

        with (
            patch.object(VoiceSynthesizer, "synthesize", side_effect=first_provider) as renderer,
            patch.object(self.air, "_discard_standby", side_effect=drain),
        ):
            reply = asyncio.create_task(self.air.panel_reply(
                actor="guest-c", ask_id=aid, decision=ReplyDecision.ACCEPT, consent=True, text="베이스요.",
            ))
            reply.add_done_callback(lambda _: started.set())
            await started.wait()
            await self.air.control(actor=None, command=ControlCommand.STOP, channel="main")
            renderer.assert_awaited_once()

    async def test_stop_on_another_channel_does_not_cancel_the_presenters_news(self):
        from models import NewsroomKind

        self._enable_speaker_fallback()
        item = self.store.create_newsroom_item(kind=NewsroomKind.BULLETIN, author="host-a",
                                               title="소식", body="공연은 내일입니다.", now=self.now)

        async def stop_elsewhere(speaker, words, **options):
            await self.air.control(actor=None, command=ControlCommand.STOP, channel="cinema")
            return await self.voice.synthesize(speaker, words)

        with patch.object(VoiceSynthesizer, "synthesize", side_effect=stop_elsewhere):
            result = await self.air.air_newsroom_item(item=item, actor="host-a", consent=True)
        self.assertEqual(self.store.current_segment("main")["id"], result["segment"]["id"])

    async def test_host_fallback_cannot_cross_a_programme_change(self):
        self._enable_speaker_fallback()

        def next_show():
            self.now += 86400

        await self._assert_no_new_provider(
            self.air.speak(actor="host-a", consent=True, text="다음 곡입니다."), next_show,
        )

    async def test_fallback_honors_the_presenters_queue_revision(self):
        self._enable_speaker_fallback()
        revision = self.air.queue_revision("host-a", "main", self.now)

        async def another_recording(*args, **kwargs):
            self.store.enqueue_segment(channel="main", kind=SegmentKind.SPOT, title="Station", duration=12, now=self.now)
            return None, 0

        with patch.object(VoiceSynthesizer, "synthesize", side_effect=another_recording) as synth:
            result = await self._call_keeper("host-a", "radio_speak", {
                "channel": "main", "text": "이어서 신청곡입니다.", "consent": True, "queue_revision": revision,
            })
            synth.assert_awaited_once()
        self.assertEqual(result["structuredContent"]["code"], "queue_changed")
        self.assertEqual([seg["kind"] for seg in self.store.queued_segments("main")], [SegmentKind.SPOT])

    async def _presenter_fallback_across_fill(self, seconds_left, *, revision=False, **options):
        self._enable_speaker_fallback("host-b")
        self._add_breaks()
        self.now = _kst_ts(18, 0) - seconds_left
        await self.air.tick(self.now)
        if revision:
            options["queue_revision"] = self.air.queue_revision("host-b", "cinema", self.now)

        async def unavailable(*args, **kwargs):
            self.now = self.store.current_segment("cinema")["ends_at"]
            await self.air.tick(self.now)
            return None, 0

        with patch.object(VoiceSynthesizer, "synthesize", side_effect=unavailable) as synth:
            result = await self._call_keeper("host-b", "radio_speak", {
                "channel": "cinema", "text": "One more note.", "consent": True, **options,
            })
            synth.assert_awaited_once()
        self.assertFalse(self.store.queued_segments("cinema"))
        return result["structuredContent"]["code"]

    async def test_fallback_skips_a_request_that_no_longer_fits_after_the_station_recording(self):
        request = self.store.add_listener_request(
            channel="cinema", listener_name="L", query_text="OST", track_id=self.track["id"], now=self.now,
        )
        code = await self._presenter_fallback_across_fill(
            210, revision=True, track_id=self.track["id"], request_id=request["id"],
        )
        self.assertEqual(code, "no_airtime")
        self.assertEqual(_kst_ts(18, 0) - self.store.current_segment("cinema")["ends_at"], 165)
        pending = self.store.get_listener_request(request["id"])
        self.assertEqual(pending["status"], "pending")
        self.assertIsNone(pending["reply_segment_id"])

    async def test_fallback_without_revision_stops_at_a_final_notice(self):
        self.assertEqual(await self._presenter_fallback_across_fill(13), "no_airtime")

    async def test_fallback_reports_the_changed_revision_before_the_final_notice(self):
        self.assertEqual(await self._presenter_fallback_across_fill(13, revision=True), "queue_changed")

    async def test_fallback_needs_time_after_the_question_for_its_guest(self):
        # The 8-second ID and 37-second recording leave one second for the host alone.
        self.assertEqual(await self._presenter_fallback_across_fill(46, ask_guest="guest-c"), "no_airtime")
        self.assertFalse(self.store.count_open_panel_asks("cinema"))

    async def test_fallback_stops_if_a_listener_request_was_handled(self):
        self._enable_speaker_fallback()
        req = self.store.add_listener_request(channel="main", listener_name="청취자", query_text="편지를 읽어주세요.")

        def dismiss():
            self.store.update_listener_request(req["id"], status=RequestStatus.DISMISSED)

        await self._assert_no_new_provider(
            self.air.speak(actor="host-a", consent=True, text="잘 들었습니다.", request_id=req["id"]), dismiss,
        )

    async def test_fallback_stops_when_the_requested_co_panelist_takes_another_channel(self):
        self.now = _kst_ts(15, 59)
        aid = await self._profiled_guest()

        async def handover(*args, **kwargs):
            self.now = _kst_ts(16, 0)
            return None, 0

        with patch.object(VoiceSynthesizer, "synthesize", side_effect=handover) as synth:
            with self.assertRaises(ValueError):
                await self.air.panel_reply(actor="guest-c", ask_id=aid, decision=ReplyDecision.ACCEPT,
                                           consent=True, text="건반은 어때요?", callout_guest="host-b")
            synth.assert_awaited_once()
        self.assertEqual(self.store.get_panel_ask(aid)["state"], AskState.OPEN)

    async def test_withdrawal_stops_a_new_paid_reply_after_an_unavailable_runtime(self):
        aid = await self._profiled_guest()

        async def withdraw(*args, **options):
            await self.air.panel_withdraw(actor="guest-c", ask_id=aid)
            return None, 0

        with patch.object(VoiceSynthesizer, "synthesize", side_effect=withdraw) as synth:
            result = await self._call_keeper("guest-c", "radio_panel_reply", {
                "ask_id": aid, "decision": "accept", "consent": True, "text": "드럼이요."})
            self.assertTrue(result["isError"])
            synth.assert_awaited_once()
        self.assertEqual(self.store.get_panel_ask(aid)["state"], "withdrawn")

    async def test_withdrawal_stops_a_new_paid_backchannel_after_an_unavailable_runtime(self):
        aid = await self._profiled_guest()

        async def render(speaker, words, **options):
            if options["timing"] == SpeechTiming.BACKCHANNEL:
                await self.air.panel_withdraw(actor="guest-c", ask_id=aid)
                return None, 0
            options.pop("eligible")
            return await self.voice.synthesize(speaker, words, **options)

        with patch.object(VoiceSynthesizer, "synthesize", side_effect=render) as synth:
            await self.air.panel_reply(actor="guest-c", ask_id=aid, decision=ReplyDecision.ACCEPT,
                                       consent=True, text="베이스요.", backchannel={"text": "어.", "at_ms": 1700})
            await asyncio.gather(*self.air.panel_mix.jobs)
            self.assertEqual(synth.await_count, 2)
        self.assertFalse(self.air.panel_mix.clips)
        self.assertEqual(self.store.get_panel_ask(aid)["state"], "withdrawn")

    async def test_host_can_pick_up_an_accepted_turn_without_the_music_lead(self):
        self.air.dialogue_voice = self.voice
        turn = await self._question_during_music()
        await self.answer_panel(turn)
        await self.air.speak(actor="host-a", text="그럼 베이스부터 들어볼까요?", consent=True,
                             thread_id=turn["panel_ask"]["thread_id"])
        self.assertEqual(self.voice.timings, [SpeechTiming.QUESTION, SpeechTiming.PICKUP, SpeechTiming.CLOSING])
        self.assertEqual(self.store.current_segment("main")["kind"], "track")
        self.assertEqual([(await self.finish_current())["speaker"] for _ in range(3)],
                         ["host-a", "guest-c", "host-a"])

    async def test_offered_backchannel_never_supplies_or_synthesizes_a_reaction(self):
        self.air.dialogue_voice = self.voice
        turn = await self._question_during_music()
        entry = await self._panel_inbox_entry(turn)
        self.assertIn("backchannel", entry)
        words = "악기가 아니라 숨을 들이마시는 소리였는데요."
        rendered = list(self.voice.calls)
        reply = await self._call_keeper("guest-c", "radio_panel_reply", {
            "ask_id": entry["ask_id"], "decision": "accept", "consent": True, "text": words,
        })
        self.assertFalse(reply["isError"], reply)
        self.assertNotIn("backchannel", reply["structuredContent"])
        await asyncio.gather(*self.air.panel_mix.jobs)
        self.assertEqual(self.voice.calls, [*rendered, ("guest-c", words)])
        self.assertFalse(self.air.panel_mix.clips)
        self.assertEqual(reply["structuredContent"]["segment"]["text"], words)

    async def test_only_the_invited_keeper_can_consent_to_a_backchannel(self):
        self.air.dialogue_voice = self.voice
        turn = await self._question_during_music()
        aid = turn["panel_ask"]["ask_id"]
        early, = inbox_payload(self.worker.air, "guest-c", "main", False)["questions"]
        self.assertEqual(early["backchannel"]["question_ms"], 6000)
        args = {"decision": "accept", "ask_id": aid, "text": "베이스죠.", "consent": True,
                "backchannel": {"text": "아, 맞다.", "at_ms": 1200}}
        for who, changes in [
            ("host-b", {}), ("guest-c", {"consent": False}),
            ("guest-c", {"backchannel": {"text": "응", "at_ms": True}}),
            ("guest-c", {"backchannel": {"text": "[laughs]", "at_ms": 1200}}),
            ("guest-c", {"backchannel": {"text": "응", "at_ms": 1200, "guest": "host-b"}}),
            ("guest-c", {"backchannel": {"text": "응", "at_ms": -1}}),
        ]:
            result = await self._call_keeper(who, "radio_panel_reply", {**args, **changes})
            self.assertTrue(result["isError"])
        self.assertEqual(len(self.voice.calls), 1)
        result = await self._call_keeper("guest-c", "radio_panel_reply", args)
        self.assertFalse(result["isError"], result)
        await asyncio.gather(*self.air.panel_mix.jobs)
        self.assertEqual(self.voice.timings[-1], SpeechTiming.BACKCHANNEL)
        # A six-second reaction cannot fit in what is left of the six-second question.
        self.assertFalse(self.air.panel_mix.clips)
        self.assertEqual(len(self.store.queued_segments("main")), 2)

    async def test_no_backchannel_purchase_without_gain_control_but_the_guest_can_still_answer(self):
        self.air.dialogue_voice = self.voice
        self.voice.ffmpeg = None
        turn = await self._question_during_music()
        invitation, = inbox_payload(self.worker.air, "guest-c", "main", False)["questions"]
        self.assertNotIn("backchannel", invitation)
        result = await self._call_keeper("guest-c", "radio_panel_reply", {
            "ask_id": invitation["ask_id"], "decision": "accept", "consent": True, "text": "베이스죠.",
            "backchannel": {"text": "오.", "at_ms": 1200},
        })
        self.assertTrue(result["isError"])
        self.assertEqual(len(self.voice.calls), 1)
        await self.answer_panel(turn)
        self.assertEqual(len(self.voice.calls), 2)

    async def test_local_backchannel_playback_uses_a_second_monitor_and_stops_on_withdrawal(self):
        self.air.prepare_panel = True
        self.air.dialogue_voice = self.voice
        turn = await self.ask_before_music()
        qid = turn["voice_segment"]["id"]
        aid = turn["panel_ask"]["ask_id"]
        render = self.voice.synthesize

        async def short(speaker, words, **options):
            name, duration = await render(speaker, words, **options)
            return name, 0.5 if options["timing"] == SpeechTiming.BACKCHANNEL else duration

        with patch.object(self.voice, "synthesize", side_effect=short):
            await self.air.panel_reply(actor="guest-c", ask_id=aid, decision=ReplyDecision.ACCEPT,
                                       consent=True, text="베이스.", backchannel={"text": "어.", "at_ms": 1700})
            await asyncio.gather(*self.air.panel_mix.jobs)
        monitor = self.air.panel_mix.monitor
        monitor.enabled = True
        self.air.local._bump_gen("main")
        with patch.object(monitor, "play_segment_async") as play, patch.object(monitor, "stop_async") as stop:
            await self.air.tick()
            play.assert_not_awaited()
            self.now += 1.7
            await self.air.tick()
            await self.air.tick()
            play.assert_awaited_once()
            self.assertEqual(play.await_args.args[0]["audio_file"], self.air.panel_mix.clips[qid].filename)
            may_start = play.await_args.kwargs["may_start"]
            self.assertTrue(may_start())
            self.now += 0.51
            self.assertFalse(may_start())
            await self.air.tick()
            stop.assert_not_awaited()
            play.assert_awaited_once()
            self.now = self.store.current_segment("main")["ends_at"] - 0.1
            self.assertFalse(may_start())
            await self.air.panel_withdraw(actor="guest-c", ask_id=aid)
            stop.assert_awaited_once()
            self.assertEqual(self.store.current_segment("main")["id"], qid)

    async def test_shutdown_cancels_standby_before_a_slow_panel_monitor_can_release_a_fallback(self):
        from models import Spot
        from panel_mix import Backchannel, Clip

        loop = asyncio.get_running_loop()
        loop.set_default_executor(ThreadPoolExecutor(max_workers=1))
        started, release = asyncio.Event(), threading.Event()
        stopping, silence = asyncio.Event(), asyncio.Event()
        self.air.voice = VoiceSynthesizer(self.store.audio_dir, runtime_tts=True)
        buffer = self.air._buffer("main")
        mix = self.air.panel_mix
        mix.monitored = "playing"
        mix.clips["playing"] = Clip("playing", "reply", Backchannel("네.", 1200), "monitor.mp3", 0.4, "Guest")

        def busy(*args, **options):
            loop.call_soon_threadsafe(started.set)
            if not release.wait(timeout=5):
                raise AssertionError("Standby provider was never released")
            return False

        async def slow_stop():
            stopping.set()
            await silence.wait()

        with (
            patch.object(mix.monitor, "stop_async", side_effect=slow_stop),
            patch.object(self.air.voice, "_synth_elevenlabs_sync", side_effect=busy),
            patch.object(self.air.voice, "_synth_runtime_tts_sync", return_value=False) as fallback,
            patch.object(self.air.voice, "_synth_supertonic_sync", return_value=False),
            patch.object(self.air.voice, "_synth_macos_say_sync", return_value=False),
        ):
            pending = buffer.pending = asyncio.create_task(buffer._render(Spot("test", "안내", "잠시만요."), "ko"))
            closing = None
            try:
                await asyncio.wait_for(started.wait(), 2)
                closing = asyncio.create_task(self.air.shutdown())
                await asyncio.wait_for(stopping.wait(), 2)
                self.assertFalse(self.air._tick_lock.locked())
                release.set()
                await asyncio.wait_for(asyncio.gather(pending, return_exceptions=True), 2)
                await asyncio.wait_for(asyncio.to_thread(lambda: None), 2)
                self.assertFalse(closing.done())
                fallback.assert_not_called()
                self.assertTrue(pending.cancelled())
            finally:
                release.set()
                silence.set()
                if closing is not None:
                    await asyncio.wait_for(closing, 2)

    async def test_shutdown_silences_the_guest_before_draining_other_renders(self):
        from panel_mix import Backchannel, Clip

        mix = self.air.panel_mix
        hold = asyncio.Event()
        rendering = asyncio.create_task(hold.wait())
        mix.jobs.add(rendering)
        mix.monitored = "playing"
        mix.clips["playing"] = Clip("playing", "reply", Backchannel("아.", 1200), "shutdown-test.mp3", 0.4, "Guest")
        stopped = asyncio.Event()

        async def silence():
            stopped.set()
            await hold.wait()

        with patch.object(mix.monitor, "stop_async", side_effect=silence):
            closing = asyncio.create_task(self.air.shutdown())
            try:
                await asyncio.wait_for(stopped.wait(), 2)
                self.assertTrue(mix.closed)
                self.assertFalse(self.air._tick_lock.locked())
                self.assertFalse(rendering.done())
            finally:
                hold.set()
                await closing
                mix.jobs.clear()

    async def test_backchannel_cannot_delay_the_reply_or_survive_a_late_render(self):
        self.air.prepare_panel = True
        self.air.dialogue_voice = self.voice
        turn = await self.ask_before_music()
        render = self.voice.synthesize
        started = asyncio.Event()
        release = asyncio.Event()

        async def hold(speaker, words, **options):
            if options["timing"] == SpeechTiming.BACKCHANNEL:
                started.set()
                await release.wait()
            name, duration = await render(speaker, words, **options)
            return name, 0.4 if options["timing"] == SpeechTiming.BACKCHANNEL else duration

        with patch.object(self.voice, "synthesize", side_effect=hold):
            result = await self.air.panel_reply(actor="guest-c", ask_id=turn["panel_ask"]["ask_id"],
                                                decision=ReplyDecision.ACCEPT, consent=True, text="저음이요.",
                                                backchannel={"text": "어.", "at_ms": 1800})
            try:
                self.assertEqual(result["backchannel"], "rendering")
                await asyncio.wait_for(started.wait(), 2)
                self.assertEqual((await self.finish_current())["id"], result["segment"]["id"])
                files = set(self.store.audio_dir.iterdir())
            finally:
                release.set()
                await asyncio.gather(*self.air.panel_mix.jobs)
            self.assertFalse(self.air.panel_mix.clips)
            self.assertEqual(set(self.store.audio_dir.iterdir()), files)
            self.assertEqual((await self.finish_current())["id"], turn["track_segment"]["id"])
