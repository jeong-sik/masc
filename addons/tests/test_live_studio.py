"""Real station and MASC desk, controlled time and a fake one-shot voice encoder."""

import asyncio
from contextlib import closing
import os
from pathlib import Path
import stat
import sys
from threading import Event
import unittest
from unittest.mock import Mock, patch

from addons.tests.test_live_selection import Harness, HOST, START
from air_link import LEASE
from exchange import APPROVAL, BOOKINGS, packet, publish, response_path
from journal import Journal
from radio_plan import SLOT, identity
from speech_service import Voices
from studio import Studio
from voice_output import Recording


class StudioTests(Harness, unittest.IsolatedAsyncioTestCase):
    def setUp(self):
        super().setUp()
        self.produced = []
        self.voice_seconds = 4
        self.voices = Voices(self.root, Path("ffmpeg"))

        async def produce(actor, words, *, panel=False):
            self.produced.append((actor, words))
            self.voices.provider = "local"
            return Recording(b"x" * (8000 * self.voice_seconds), self.voice_seconds)
        self.voices.produce = produce
        self.room = Studio(self.stage, self.journal, self.library, self.voices)
        self.link = self.room.link
        self.room.begin(self.now)

    async def test_abandon_impossible_playlist_in_time_for_a_live_signoff(self):
        self.advance(START + SLOT - 245 - self.now)
        self.room.tick()
        play = self.stage.call
        self.assertEqual(play["context"]["allow"], ["play"])
        shortest = min(row["seconds"] for row in play["context"]["songs"])
        self.advance(START + SLOT - shortest - self.now)
        self.room.tick()
        self.assertEqual(self.stage.call["context"]["allow"], ["close"])
        self.assertNotEqual(self.stage.call["ticket"], play["ticket"])
        self.assertFalse(self.journal.archive(START)["songs"])
        self.assertEqual(self.journal.archive(START)["breaks"][0]["status"], "cancelled")
        with self.assertRaises(ValueError):
            self.reply(play)

    async def test_last_turn_announces_only_a_confirmed_next_show(self):
        self.advance(START + SLOT - 180 - self.now)
        self.room.tick()
        context = self.stage.call["context"]
        following = self.office.plan.brief(START + SLOT)
        self.assertEqual(context["allow"], ["close"])
        self.assertEqual(context["next_show"], {"title": following["title"], "start": START + SLOT, "kst": "02시"})
        self.assertFalse(context["songs"])
        self.room.cut("closed")
        self.office.revoke(None, self.invite, self.now)
        ticket = self.office.invite(None, HOST, [0], START, "this-show-only", self.now)["ticket"]
        self.office.respond(HOST, ticket, "accept", "진행합니다.", self.now)
        self.room.tick()
        self.assertNotIn("next_show", self.stage.call["context"])

    def book(self, index, request):
        ticket = self.office.invite(None, HOST, [index], START, request, self.now)["ticket"]
        self.office.respond(HOST, ticket, "accept", "진행합니다.", self.now)
        return ticket

    def closing_question(self):
        self.office.revoke(None, self.invite, self.now)
        self.invite = self.book(0, "this")
        following = self.book(1, "next")
        self.advance(START + SLOT - 180 - self.now)
        self.room.tick()
        call = self.stage.call
        self.assertEqual(call["context"]["next_invitation"], following)
        return following, call

    def queue_close(self):
        following, call = self.closing_question()
        words = "잠시 뒤 " + call["context"]["next_show"]["title"] + "에서 만나요."
        self.mic.answer(HOST, call["ticket"], {"kind": "close", "story": words, "consent": True}, self.now)
        self.room.tick()
        return following, call["ticket"], words

    async def test_withdrawn_next_show_requires_new_words_before_synthesis(self):
        following, ticket, words = self.queue_close()
        self.office.revoke(None, following, self.now)
        await self.room.render
        self.room.tick()
        self.assertFalse(self.produced)
        original = next(b for b in self.journal.archive(START)["breaks"] if b["ticket"] == ticket)
        self.assertEqual((original["words"], original["status"]), (words, "cancelled"))
        fresh = self.stage.call
        self.assertNotEqual(fresh["ticket"], ticket)
        self.assertEqual(fresh["context"]["allow"], ["close"])
        self.assertNotIn("next_show", fresh["context"])
        new_words = "오늘은 여기서 인사드릴게요."
        self.mic.answer(HOST, fresh["ticket"], {"kind": "close", "story": new_words, "consent": True}, self.now)
        self.room.tick()
        await self.room.render
        self.room.tick()
        self.assertEqual(self.link.public(self.now)["words"], new_words)
        self.advance(self.voice_seconds)
        self.room.tick()
        self.assertTrue(self.journal.closed_show(START))

    async def test_rebooking_same_next_host_does_not_authorize_a_saved_close(self):
        following, ticket, _ = self.queue_close()
        await self.room.render
        self.office.revoke(None, following, self.now)
        replacement = self.book(1, "replacement")
        self.room.tick()
        self.assertEqual(self.link.public(self.now)["kind"], "waiting")
        self.assertNotEqual(self.stage.call["ticket"], ticket)
        self.assertEqual(self.stage.call["context"]["next_invitation"], replacement)
        self.assertFalse((self.journal.audio / (ticket + ".mp3")).exists())

    async def test_next_booking_withdrawal_cuts_a_live_signoff_before_the_next_tick(self):
        following, ticket, words = self.queue_close()
        await self.room.render
        self.room.tick()
        item = self.link.public(self.now)
        self.assertEqual(item["words"], words)
        self.assertNotIn("next_invitation", item)
        self.advance(1)
        self.office.revoke(None, following, self.now)
        self.assertEqual(self.link.public(self.now)["kind"], "waiting")
        self.assertIsNone(self.link.speech(item["id"], self.now))
        self.room.tick()
        self.assertFalse(self.journal.closed_show(START))
        self.assertNotEqual(self.stage.call["ticket"], ticket)
        self.assertNotIn("next_show", self.stage.call["context"])

    async def test_withdrawal_after_complete_signoff_does_not_reopen_the_show(self):
        following, ticket, words = self.queue_close()
        await self.room.render
        self.room.tick()
        self.advance(self.voice_seconds + .1)
        self.office.revoke(None, following, self.now)
        self.room.tick()
        self.assertIsNone(self.stage.call)
        self.assertTrue(self.room.signed_off)
        archive = self.journal.archive(START)
        turn, = archive["breaks"]
        self.assertEqual((turn["ticket"], turn["status"]), (ticket, "finished"))
        self.assertEqual(archive["closing_words"], words)

    async def test_late_withdrawal_does_not_complete_an_interrupted_signoff(self):
        self.voice_seconds = 2 * LEASE
        following, ticket, _ = self.queue_close()
        await self.room.render
        self.room.tick()
        self.advance(self.voice_seconds + .1)
        self.office.revoke(None, following, self.now)
        self.room.tick()
        self.assertIsNone(self.journal.archive(START)["closing_words"])
        self.assertNotEqual(self.stage.call["ticket"], ticket)
        self.assertNotIn("next_show", self.stage.call["context"])

    def test_failed_close_publication_retries_before_replacing_the_question(self):
        following, call = self.closing_question()
        self.office.revoke(None, following, self.now)
        attempts = []

        def transient(path, data):
            if data is None:
                attempts.append(path)
                if len(attempts) == 1:
                    raise OSError("temporary write failure")
            publish(path, data)

        with patch("stage.publish", transient):
            self.room.tick()
        self.assertEqual(attempts, [self.stage.mic, self.stage.mic])
        self.assertEqual(packet(self.stage.mic), self.stage.call)
        self.assertNotEqual(self.stage.call["ticket"], call["ticket"])
        self.assertNotIn("next_show", self.stage.call["context"])

    def test_uncleared_withdrawn_question_is_unavailable_even_to_the_desk(self):
        following, call = self.closing_question()
        self.assertIsNotNone(self.mic.desk(HOST, self.now)["microphone"])
        self.office.revoke(None, following, self.now)
        with (patch("stage.publish", side_effect=OSError("offline")),
              patch.object(Path, "unlink", side_effect=OSError("offline")), self.assertRaises(OSError)):
            self.room.tick()
        self.assertEqual(packet(self.stage.mic), call)
        self.assertIsNone(self.mic.peek(self.now))
        self.assertIsNone(self.mic.desk(HOST, self.now)["microphone"])
        self.assertFalse(list(self.mic.pages(self.now)))
        with self.assertRaises(ValueError):
            self.mic.answer(HOST, call["ticket"], {"kind": "close", "story": "다음에 또 만나요.",
                                                   "consent": True}, self.now)
        self.assertIsNone(self.mic.answered(call["ticket"]))
        self.room.tick()
        self.assertNotEqual(self.stage.call["ticket"], call["ticket"])

    def test_retry_does_not_forward_saved_words_for_a_withdrawn_next_show(self):
        following, call = self.closing_question()
        form = {"kind": "close", "story": "다음 방송에서 만나요.", "consent": True}
        self.assertEqual(self.mic.answer(HOST, call["ticket"], form, self.now)["state"], "submitted")
        path = response_path(self.share, call["ticket"])
        path.unlink()
        self.office.revoke(None, following, self.now)
        self.assertEqual(self.mic.answer(HOST, call["ticket"], form, self.now)["state"], "recorded")
        self.assertFalse(path.exists())

    def test_old_booking_snapshot_cannot_restore_a_withdrawn_closing_question(self):
        following, call = self.closing_question()
        prior = {name: packet(self.share / name) for name in (BOOKINGS, APPROVAL)}
        self.office.revoke(None, following, self.now)
        for name, value in prior.items():
            publish(self.share / name, value)
        self.assertIsNone(self.mic.active(self.now))
        self.assertIsNone(self.mic.desk(HOST, self.now)["microphone"])
        self.assertEqual(packet(self.stage.mic), call)

    def test_persistent_publish_failure_removes_the_old_microphone(self):
        self.closing_question()
        with patch("stage.publish", side_effect=OSError("full disk")):
            self.stage.close()
        self.assertIsNone(packet(self.stage.mic))
        self.assertIsNone(self.mic.peek(self.now))

    def late_selection(self, *, longer, queued=False):
        self.advance(START + SLOT - 245 - self.now)
        self.room.tick()
        call = self.stage.call
        tracks = sorted(call["context"]["songs"], key=lambda row: row["seconds"])
        self.assertLess(tracks[0]["seconds"], 173)
        self.assertGreater(tracks[-1]["seconds"], 173)
        song = self.library.songs[tracks[-1 if longer else 0]["id"]]
        if not queued:
            self.advance(72)
        self.reply(call, song)
        self.room.tick()
        return call, song

    async def test_impossible_requested_record_is_replaced_by_a_closing_question(self):
        call, song = self.late_selection(longer=True)
        await asyncio.sleep(0)
        self.assertFalse(self.produced)
        self.assertNotEqual(call["ticket"], self.stage.call["ticket"])
        self.assertEqual(self.stage.call["context"]["allow"], ["close"])
        original = self.journal.archive(START)["breaks"][0]
        self.assertEqual((original["next_song"], original["status"]), (song.video, "cancelled"))

    async def test_time_can_run_out_before_a_queued_introduction_starts(self):
        self.late_selection(longer=True, queued=True)
        self.advance(72)
        await self.room.render
        self.assertFalse(self.produced)
        self.room.tick()
        self.assertEqual(self.stage.call["context"]["allow"], ["close"])

    async def test_shorter_selected_record_still_fits(self):
        _, song = self.late_selection(longer=False)
        await self.room.render
        self.room.tick()
        self.advance(self.voice_seconds)
        self.room.tick()
        self.assertEqual(self.link.public(self.now)["song"]["video"], song.video)

    def answer(self):
        self.journal.request(self.now, identity("listener"), self.track.video)
        self.room.tick()
        call = self.stage.call
        self.assertEqual(call["context"]["songs"][0]["id"], self.track.video)
        self.reply(call)
        self.advance(2)
        self.room.tick()
        return call

    async def first_voice(self):
        call = self.answer()
        await asyncio.sleep(0)
        self.room.tick()
        self.assertIsNone(self.stage.call)
        item = self.link.public(self.now)
        self.assertEqual(item["kind"], "voice")
        self.assertNotIn("invitation", item)
        self.assertNotIn("ticket", item)
        self.assertNotIn("song", item)
        self.assertEqual(self.link.speech(item["id"], self.now), b"x" * (8000 * self.voice_seconds))
        return call, item

    async def play_records(self, count):
        self.room.tick()
        for idx in range(count):
            call = self.stage.call
            song = self.library.songs[call["context"]["songs"][0]["id"]]
            self.reply(call, song)
            self.room.tick()
            await self.room.render
            self.room.tick()
            self.advance(self.voice_seconds)
            self.room.tick()
            self.assertEqual(self.link.public(self.now)["song"]["video"], song.video)
            self.advance(song.seconds)
            self.room.tick()

    async def test_host_can_debate_once_and_then_returns_to_a_fresh_record(self):
        await self.play_records(3)
        first, second, third = self.journal.archive(START)["breaks"][:3]
        turn = self.stage.call
        context = turn["context"]
        self.assertEqual(context["earlier_openings"], [first["words"][:70]])
        self.assertEqual([x["words"] for x in context["recent"]], [third["words"], second["words"]])
        self.assertIn("talk", context["allow"])
        self.mic.desk(HOST, self.now)
        story = "저는 첫차를 한 대 늘리는 편이에요. 그 시간에 일을 마치는 사람도 버스를 탈 수 있게요."
        self.mic.answer(HOST, turn["ticket"], {"kind":"talk", "story":story, "consent":True}, self.now)
        self.room.tick()
        await self.room.render
        self.room.tick()
        self.assertEqual(self.link.public(self.now)["words"], story)
        self.advance(self.voice_seconds)
        self.room.tick()
        self.assertEqual(self.stage.call["context"]["allow"], ["play"])
        self.assertEqual(self.stage.call["context"]["recent"][0]["words"], story)
        self.assertEqual(len(self.journal.archive(START)["songs"]), 3)

    async def test_discussion_yields_to_the_listener_and_isolated_from_another_shift(self):
        await self.play_records(3)
        self.journal.vote(self.now, identity("feedback"), "music")
        self.assertNotIn("talk", self.room.question(self.now, START)["allow"])
        song = self.stage.call["context"]["songs"][0]["id"]
        self.journal.vote(self.now, identity("second"), "talk")
        self.journal.request(self.now, identity("request"), song)
        fresh = self.room.question(self.now, START)
        self.assertEqual(fresh["allow"], ["play"])
        self.assertEqual(fresh["songs"][0]["id"], song)
        played = self.journal.recent(self.now)
        self.room.cut("end_of_test")
        self.advance(START + SLOT - self.now)
        next_show = self.room.question(self.now, START + SLOT)
        self.assertTrue(next_show["opening"])
        self.assertFalse(next_show["earlier_openings"])
        self.assertFalse(next_show["recent"])
        self.assertEqual(played, self.journal.previous_programme(self.now))
        self.assertFalse(set(played).intersection(s["id"] for s in next_show["songs"]))
        self.journal.request(self.now, identity("encore"), played[0])
        self.assertEqual(self.room.question(self.now, START + SLOT)["songs"][0]["id"], played[0])

    async def test_discussion_vote_can_open_the_floor_sooner_without_repeating_records(self):
        await self.play_records(2)
        self.assertNotIn("talk", self.stage.call["context"]["allow"])
        self.journal.vote(self.now, identity("more-opinions"), "talk")
        fresh = self.room.question(self.now, START)
        self.assertIn("talk", fresh["allow"])
        self.assertFalse(set(self.journal.recent(self.now)).intersection(s["id"] for s in fresh["songs"]))

    async def test_clock_does_not_depend_on_listener_presence(self):
        self.assertEqual(self.link.public(self.now)["kind"], "waiting")
        call, voice = await self.first_voice()
        self.assertEqual(self.produced, [(HOST, voice["words"])])
        self.assertFalse(self.journal.playlist()["tracks"])
        self.advance(4)
        self.room.tick()
        music = self.link.public(self.now)
        self.assertEqual(music["song"]["video"], self.track.video)
        self.assertIsNone(self.link.speech(voice["id"], self.now))
        self.assertNotEqual(music["id"], voice["id"])
        receipt = identity("session")
        self.assertFalse(self.link.report(voice["id"], "started", self.now, receipt))
        for _ in range(2):
            self.assertTrue(self.link.report(music["id"], "started", self.now, receipt))
        self.assertEqual(self.journal.archive(START)["songs"][0]["starts"], 1)
        with self.assertRaises(ValueError):
            self.link.report(music["id"], "unavailable", self.now, receipt)
        self.assertEqual(self.journal.recent(self.now), [self.track.video])
        self.journal.request(self.now, identity("later"), self.other.video)
        self.advance(self.track.seconds - 60)
        self.room.tick()
        next_call = self.stage.call
        self.assertNotEqual(next_call["ticket"], call["ticket"])
        self.assertEqual(next_call["context"]["songs"][0]["id"], self.other.video)
        self.assertEqual(next_call["context"]["recent"][0]["words"], voice["words"])
        self.assertNotIn(self.track.video, [t["id"] for t in next_call["context"]["songs"]])
        self.reply(next_call, self.other)
        self.room.tick()
        self.assertEqual(len(self.produced), 1)
        self.advance(54)
        self.room.tick()
        await asyncio.sleep(0)
        self.assertEqual(len(self.produced), 2)
        self.advance(6)
        self.room.tick()
        self.assertEqual(self.link.public(self.now)["kind"], "voice")
        self.advance(4)
        self.room.tick()
        self.assertEqual(self.link.public(self.now)["song"]["video"], self.other.video)
        self.room.cut("stop")
        self.assertEqual(self.link.public(self.now)["kind"], "waiting")
        self.assertIsNone(packet(self.stage.mic))

    async def test_failed_booking_or_late_response_never_announces(self):
        call = self.answer()
        self.office.revoke(HOST, self.invite, self.now)
        await asyncio.sleep(0)
        self.assertFalse(self.produced)
        self.room.tick()
        self.assertEqual(self.link.public(self.now)["kind"], "waiting")
        self.assertIsNone(self.stage.call)
        self.assertEqual(self.journal.archive(START)["breaks"][0]["status"], "cancelled")
        self.assertFalse((self.journal.audio / (call["ticket"] + ".mp3")).exists())

    def assert_interrupted(self, call):
        archive = self.journal.archive(START)
        row = next(item for item in archive["breaks"] if item["ticket"] == call["ticket"])
        self.assertEqual(row["status"], "cut")
        self.assertFalse(archive["songs"])
        self.assertIsNone(archive["requests"][0]["taken_by"])
        self.assertEqual(self.link.public(self.now)["kind"], "waiting")

    def delay_voice_publication(self, seconds):
        send = self.link.send

        def delayed(now, item, **kwargs):
            if item and item["kind"] == "voice":
                self.advance(seconds)
            send(now, item, **kwargs)

        return patch.object(self.link, "send", delayed)

    async def test_first_publication_after_intro_end_cannot_handoff_to_music(self):
        call = self.answer()
        await self.room.render
        with self.delay_voice_publication(self.voice_seconds + 1):
            self.room.tick()
        self.room.tick()
        self.assert_interrupted(call)

    async def test_failed_first_publication_cannot_handoff_to_music(self):
        call = self.answer()
        await self.room.render
        with patch.object(self.link, "send", side_effect=OSError("offline")), self.assertRaises(OSError):
            self.room.tick()
        self.advance(self.voice_seconds)
        self.room.tick()
        self.assert_interrupted(call)

    async def test_mid_voice_lease_gap_cannot_be_repaired_after_the_fact(self):
        self.voice_seconds = 2 * LEASE
        call, _ = await self.first_voice()
        self.advance(LEASE + 1)
        self.room.tick()
        self.advance(LEASE - 1)
        self.room.tick()
        self.assert_interrupted(call)

    async def test_renewal_write_must_finish_before_previous_lease_expires(self):
        self.voice_seconds = 2 * LEASE
        call, _ = await self.first_voice()
        self.advance(4)
        with self.delay_voice_publication(LEASE - 2):
            self.room.tick()
        self.advance(LEASE - 2)
        self.room.tick()
        self.assert_interrupted(call)

    async def test_audible_intro_and_continuous_renewals_allow_listener_free_handoff(self):
        self.voice_seconds = 2 * LEASE
        self.answer()
        await self.room.render
        with self.delay_voice_publication(2):
            self.room.tick()
        until = self.room.on["until"]
        while self.now < until:
            self.advance(min(4, until - self.now))
            self.room.tick()
        self.assertEqual(self.link.public(self.now)["kind"], "song")
        self.assertEqual(self.journal.archive(START)["breaks"][0]["status"], "finished")

    async def test_damaged_intro_cannot_release_the_song(self):
        call, item = await self.first_voice()
        (self.journal.audio / (call["ticket"] + ".mp3")).write_bytes(b"y" * 32000)
        self.assertIsNone(self.link.speech(item["id"], self.now))
        self.advance(4)
        self.room.tick()
        self.assert_interrupted(call)

    async def test_replaced_public_announcement_cannot_release_the_song(self):
        call, _ = await self.first_voice()
        publish(self.link.path, None)
        self.advance(4)
        self.room.tick()
        self.assert_interrupted(call)

    async def test_expired_lease_and_revocation_fail_closed(self):
        await self.first_voice()
        self.advance(4)
        self.room.tick()
        self.assertEqual(self.link.public(self.now)["kind"], "song")
        self.assertEqual(self.link.public(self.now+LEASE)["kind"], "waiting")
        self.office.revoke(None, self.invite, self.now)
        self.assertEqual(self.link.public(self.now)["kind"], "waiting")
        self.room.tick()
        self.assertIsNone(self.room.on)

    async def test_old_question_cleared_and_no_cross_shift(self):
        self.room.tick()
        old = self.stage.call
        self.room.begin(self.now)
        self.assertIsNone(packet(self.stage.mic))
        self.advance(SLOT)
        self.room.tick()
        self.assertEqual(self.stage.call["start"], START + SLOT)
        self.assertNotEqual(old["ticket"], self.stage.call["ticket"])
        self.assertFalse(self.journal.playlist()["tracks"])
        with closing(Journal(self.root, "live")) as public, self.assertRaises(ValueError):
            Studio(self.stage, public, self.library, self.voices)

    async def test_replaced_answer_never_starts_the_queued_voice(self):
        call = self.answer()
        path = response_path(self.share, call["ticket"])
        publish(path, dict(packet(path), ticket=identity("replacement")))
        await self.room.render
        self.assertFalse(self.produced)
        self.room.tick()
        self.assertIsNone(self.room.on)

    async def test_changed_mode_never_starts_the_queued_voice(self):
        self.answer()
        self.stage.mode = "live"
        await self.room.render
        self.assertFalse(self.produced)
        self.room.cut("stop")

    async def test_elapsed_deadline_never_starts_the_queued_voice(self):
        call = self.answer()
        self.elapsed += call["deadline"] - self.now
        await self.room.render
        self.assertFalse(self.produced)
        self.room.tick()
        self.assertIsNone(self.room.on)

    async def test_private_recording_even_with_a_normal_umask(self):
        previous = os.umask(0o022)
        try:
            call, _ = await self.first_voice()
        finally:
            os.umask(previous)
        path = self.journal.audio / (call["ticket"] + ".mp3")
        self.assertEqual(stat.S_IMODE(path.stat().st_mode), 0o600)

    async def test_cancel_after_saving_discards_unannounced_audio(self):
        call = self.answer()
        await self.room.render
        save = Recording.save

        def withdraw(recording, folder, key):
            save(recording, folder, key)
            self.office.revoke(HOST, self.invite, self.now)

        with patch.object(Recording, "save", withdraw):
            self.room.tick()
        self.assertFalse((self.journal.audio / (call["ticket"] + ".mp3")).exists())
        self.assertEqual(self.journal.archive(START)["breaks"][0]["status"], "cancelled")

    async def test_failed_stop_notification_cannot_leave_an_open_turn(self):
        self.answer()
        with patch.object(self.link, "send", side_effect=OSError("offline")), self.assertRaises(OSError):
            self.room.cut("stop")
        await asyncio.sleep(0)
        self.assertFalse(self.produced)
        self.assertIsNone(self.stage.call)
        self.assertIsNone(packet(self.stage.mic))
        self.assertIsNone(self.room.pending)
        self.assertIsNone(self.room.render)

    async def test_studio_shutdown_waits_for_cancelled_encoder_cleanup(self):
        started, stopped = asyncio.Event(), asyncio.Event()

        async def speaking(*args):
            try:
                started.set()
                await asyncio.Event().wait()
            finally:
                await asyncio.sleep(0)
                stopped.set()

        with patch.object(self.voices, "produce", speaking):
            self.answer()
            await started.wait()
            with patch.object(self.link, "send", side_effect=OSError("offline")), self.assertRaises(OSError):
                await self.room.run()
        self.assertTrue(stopped.is_set())
        self.assertIsNone(self.stage.call)

    async def test_rehearsal_with_a_provider_profile_stays_local(self):
        voices = self.room.voices = Voices(self.root, Path("ffmpeg"), key="unused")
        voices.profiles[HOST] = "profile"
        with (patch.object(voices, "eleven") as remote,
              patch.object(voices.local["F2"], "produce", return_value=Recording(b"x" * 32000, 4)) as local):
            self.answer()
            await self.room.render
            remote.assert_not_called()
            local.assert_awaited_once()
        self.room.cut("stop")

    async def test_withdrawal_during_https_setup_stops_the_request_and_the_fallback(self):
        voices = Voices(self.root, Path("ffmpeg"), key="unused")
        voices.profiles[HOST] = "profile"
        self.stage.mode = "live"
        self.journal = self.enterContext(closing(Journal(self.root, "live")))
        self.room = Studio(self.stage, self.journal, self.library, voices)
        self.room.begin(self.now)
        entered, resume = asyncio.Event(), Event()
        loop = asyncio.get_running_loop()

        def connect():
            loop.call_soon_threadsafe(entered.set)
            resume.wait(5)

        connection = Mock()
        connection.connect.side_effect = connect
        with (patch("speech_service.http.client.HTTPSConnection", return_value=connection),
              patch.object(voices.local["F2"], "produce") as local):
            self.answer()
            try:
                await asyncio.wait_for(entered.wait(), 3)
                self.office.revoke(HOST, self.invite, self.now)
            finally:
                resume.set()
            self.assertIsNone(await self.room.render)
            connection.request.assert_not_called()
            local.assert_not_awaited()
        self.room.tick()
        self.assertIsNone(self.room.on)

    async def test_cancelled_queued_request_cannot_start_in_an_executor(self):
        voices = Voices(self.root, Path("ffmpeg"), key="unused")
        voices.profiles[HOST] = "profile"
        queued = asyncio.Future()

        async def enqueue(function, *args):
            queued.set_result((function, args))
            await asyncio.Event().wait()

        with patch("speech_service.asyncio.to_thread", enqueue):
            job = asyncio.create_task(voices.produce(HOST, "신청곡입니다.", live=lambda: True))
            function, args = await asyncio.wait_for(queued, 3)
            job.cancel()
            with self.assertRaises(asyncio.CancelledError):
                await job
        with patch("speech_service.http.client.HTTPSConnection") as connection:
            self.assertIsNone(function(*args))
            connection.assert_not_called()

    async def test_elevenlabs_unavailable_uses_only_the_same_current_words(self):
        voices = Voices(self.root, Path("ffmpeg"), key="not-a-key")
        voices.profiles[HOST] = "profile"
        recording = Recording(b"audio", 2)
        with patch.object(voices, "eleven", side_effect=TimeoutError) as provider, \
             patch.object(voices.local["F2"], "produce", return_value=recording) as local:
            self.assertIs(await voices.produce(HOST, "방금 신청한 노래입니다.", live=lambda: True), recording)
            local.assert_awaited_once_with("방금 신청한 노래입니다.")
            self.assertIs(await voices.produce(HOST, "새로운 이야기입니다.", live=lambda: True), recording)
            local.assert_awaited_with("새로운 이야기입니다.")
            provider.assert_called_once()
            self.assertEqual(voices.provider, "local")
