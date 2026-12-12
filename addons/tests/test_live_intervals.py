"""Station originals can play only after a fresh identification, outside DJ songs."""

import asyncio
from contextlib import closing
import hashlib
import json
from pathlib import Path
import runpy
import unittest
from unittest.mock import AsyncMock,patch

from addons.tests.test_live_selection import Harness, START, HOST
from air_link import LEASE, MUSIC_OPENING, Link, cue
from exchange import directory, packet, publish
from intervals import Intervals
from journal import Journal
from radio_plan import SLOT, identity
from studio import Studio
from voice_output import Recording


class IntervalTests(Harness,unittest.IsolatedAsyncioTestCase):
    def setUp(self):
        super().setUp()
        self.journal = self.enterContext(closing(Journal(self.root / "records", "rehearsal")))
        self.local = directory(self.root / "intervals")
        self.song = b"track" * 64000
        key = hashlib.sha256(self.song).hexdigest()
        item = {"key":"demo", "title":"태양", "genre":"jazz", "seconds":len(self.song)/16000, "digest":key}
        (self.local / "catalog.json").write_text(json.dumps([item]))
        path=self.local / (key+".mp3")
        path.write_bytes(self.song)
        path.chmod(0o600)
        self.link=Link(self.journal,self.office.plan,self.share,self.library)
        self.voice=AsyncMock()
        self.voice.produce.return_value=Recording(b"x"*8000,1)
        self.loop=Intervals(self.journal,self.share,self.office.plan,self.local,self.voice)
        self.enterContext(patch("intervals.time.time",side_effect=lambda:self.now))

    def place_song(self, call):
        key = call["ticket"]
        self.journal.begin(call, self.office.plan.brief(START))
        self.reply(call)
        reply = self.stage.receive()
        self.stage.close()
        self.journal.submit(reply)
        self.journal.announce(key, self.now, 1, identity("intro"), 8000)
        self.advance(1)
        self.journal.finish(key, self.now, self.track)
        return cue(self.journal.mode, key, "song", self.now, self.track.seconds, HOST,
                   self.invite, HOST, reply["words"], self.track)

    async def test_only_announced_interlude_with_lease_and_live_priority(self):
        call = self.open()
        await self.loop.tick(self.now)
        self.assertIsNone(self.loop.item)
        self.link.send(self.now,None)
        await self.loop.tick(self.now)
        notice=self.link.public(self.now)
        self.assertEqual(notice["interval"],"notice")
        self.assertEqual(self.link.speech(notice["id"],self.now),b"x"*8000)
        self.advance(1)
        await self.loop.tick(self.now)
        music=self.link.public(self.now)
        self.assertEqual(music["interval"],"music")
        self.assertIsNone(self.link.speech(notice["id"],self.now))
        self.assertEqual(self.link.speech(music["id"],self.now),self.song)
        self.assertEqual(music["valid_until"],self.now-1+LEASE)
        self.assertEqual(self.link.public(self.now+LEASE)["kind"],"waiting")
        self.assertFalse(self.journal.playlist()["tracks"])
        self.assertEqual(self.journal.interludes()["tracks"], [
            {"start": START, "placed": self.now, "title": "태양"}])
        self.assertFalse(self.journal.interludes(self.now)["tracks"])
        self.assertEqual(self.journal.archive(START)["intervals"][0]["played"], self.now)
        current = self.place_song(call)
        self.link.send(self.now,current)
        self.assertEqual(self.link.public(self.now)["kind"],"song")
        self.assertIsNone(self.link.speech(music["id"],self.now))
        await self.loop.tick(self.now)
        self.assertIsNone(self.loop.item)
        self.assertIsNone(packet(self.loop.link.path)["item"])

    async def test_private_read_does_not_promote_notice_only_or_create_missing_archive(self):
        self.open()
        self.link.send(self.now, None)
        await self.loop.tick(self.now)
        self.assertEqual(self.journal.interludes(), {"tracks": [], "before": None})
        read = runpy.run_path(str(Path(__file__).parents[2] / "scripts/live-radio-records.py"))["read"]
        archive = read(self.root, "rehearsal", START)
        self.assertIsNone(archive["closing_words"])
        self.assertIsNone(archive["intervals"][0]["played"])
        self.assertIsNone(archive["intervals"][0]["music_seconds"])
        self.assertIn("태양", archive["intervals"][0]["words"])
        with self.assertRaises(ValueError):
            read(self.root, "live", START)
        self.assertFalse((self.root / "records/live").exists())
        with self.assertRaises(ValueError):
            read(self.root, "rehearsal", START + 1)

    async def test_hold_revocation_and_incomplete_id_never_enable_music(self):
        self.link.send(self.now,None)
        await self.loop.tick(self.now)
        self.voice.produce.assert_not_called()
        self.open()
        self.voice.produce.return_value=None
        await self.loop.tick(self.now)
        self.assertIsNone(self.loop.item)
        self.office.revoke(None,self.invite,self.now)
        await self.loop.tick(self.now)
        self.assertEqual(self.link.public(self.now)["kind"],"waiting")

    async def test_closing_announcement_cannot_promise_an_unbooked_show(self):
        self.office.revoke(None, self.invite, self.now)
        ticket = self.office.invite(None, HOST, [0], START, "this-only", self.now)["ticket"]
        self.office.respond(HOST, ticket, "accept", "진행합니다.", self.now)
        with patch.object(self.journal, "closed_show", return_value=True):
            self.link.send(self.now, None, closing=True)
            await self.loop.tick(self.now)
            first = self.link.public(self.now)
            title = self.office.plan.brief(START+SLOT)["title"]
            self.assertNotIn(title, first["words"])
            self.assertIn("태양", first["words"])
            ticket = self.office.invite(None, HOST, [1], START, "following", self.now)["ticket"]
            self.office.respond(HOST, ticket, "accept", "다음 시간도 진행합니다.", self.now)
            self.assertIsNone(self.link.speech(first["id"], self.now))
            self.link.send(self.now, None, closing=True)
            await self.loop.tick(self.now)
            await self.loop.tick(self.now)
            self.assertIn(title, self.link.public(self.now)["words"])

    async def test_restart_after_close_does_not_reopen_this_show(self):
        call=self.stage.open({"allow":["close"],"songs":[]},seconds=90,expected_start=START)
        self.journal.begin(call,self.office.plan.brief(START))
        self.mic.answer(HOST,call["ticket"],{"kind":"close","story":"오늘은 여기까지입니다.","consent":True},self.now)
        self.journal.submit(self.stage.receive())
        self.stage.close()
        self.journal.announce(call["ticket"],self.now,1,identity("close"),8000)
        self.advance(1)
        self.assertIsNone(self.journal.archive(START)["closing_words"])
        self.journal.finish(call["ticket"],self.now)
        self.assertEqual(self.journal.archive(START)["closing_words"], "오늘은 여기까지입니다.")
        studio=Studio(self.stage,self.journal,self.library,self.voice)
        studio.begin(self.now)
        studio.tick()
        self.assertIsNone(self.stage.call)
        await self.loop.tick(self.now)
        self.assertEqual(self.link.public(self.now)["interval"],"notice")
        self.advance(1)
        studio.tick()
        await self.loop.tick(self.now)
        music = self.link.public(self.now)
        self.assertEqual(music["interval"], "music")
        studio.cut("studio_closed")
        self.assertEqual(self.link.public(self.now)["kind"], "waiting")
        self.assertIsNone(self.link.speech(music["id"], self.now))
        self.assertIsNone(self.loop.gap(self.now))
        studio.begin(self.now)
        studio.tick()
        self.assertEqual(self.link.public(self.now)["kind"], "waiting")
        await self.loop.tick(self.now)
        self.assertIsNone(self.loop.item)
        await self.loop.tick(self.now)
        self.assertEqual(self.link.public(self.now)["interval"], "notice")

    async def launch_notice(self):
        self.open()
        self.link.send(self.now, None)
        await self.loop.tick(self.now)
        notice = self.link.public(self.now)
        self.assertEqual(notice["interval"], "notice")
        return notice

    async def test_recording_save_precedes_start_of_the_full_notice(self):
        save = Recording.save

        def slow_save(*args):
            save(*args)
            self.advance(2)

        with patch.object(Recording, "save", slow_save):
            notice = await self.launch_notice()
        self.assertEqual((notice["started"], notice["until"]), (self.now, self.now + 1))
        self.assertEqual(self.journal.db.execute("SELECT announced FROM intervals").fetchone()[0], self.now)
        await self.loop.tick(self.now)
        self.assertEqual(self.link.public(self.now)["interval"], "notice")
        self.advance(1)
        await self.loop.tick(self.now)
        self.assertEqual(self.link.public(self.now)["interval"], "music")

    async def test_stall_during_save_cannot_consume_the_notice(self):
        self.open()
        self.link.send(self.now, None)
        save = Recording.save

        def stall(*args):
            save(*args)
            self.advance(21)
            self.link.send(self.now, None)

        with patch.object(Recording, "save", stall):
            await self.loop.tick(self.now)
        self.assertFalse(list(self.journal.audio.iterdir()))
        self.assertIsNone(self.loop.item)
        await self.loop.tick(self.now)
        self.assertEqual(self.link.public(self.now)["interval"], "notice")

    async def test_expired_notice_lease_cannot_be_refreshed_into_music(self):
        self.voice.produce.return_value = Recording(b"n" * 160000, 20)
        notice = await self.launch_notice()
        for _ in range(3):
            self.advance(7)
            self.link.send(self.now, None)
        await self.loop.tick(self.now)
        self.assertEqual(self.link.public(self.now)["kind"], "waiting")
        self.assertIsNone(self.journal.db.execute("SELECT played FROM intervals").fetchone()[0])
        await self.loop.tick(self.now)
        current = self.link.public(self.now)
        self.assertEqual(current["interval"], "notice")
        self.assertNotEqual(current["id"], notice["id"])

    async def test_mic_close_and_renewal_require_new_identification(self):
        await self.launch_notice()
        self.advance(1)
        await self.loop.tick(self.now)
        music = self.link.public(self.now)
        self.stage.close()
        self.assertEqual(self.link.public(self.now)["kind"], "waiting")
        self.assertIsNone(self.link.speech(music["id"], self.now))
        self.open()
        self.link.send(self.now, None)
        self.assertEqual(self.link.public(self.now)["kind"], "waiting")
        await self.loop.tick(self.now)
        await self.loop.tick(self.now)
        self.assertEqual(self.link.public(self.now)["interval"], "notice")

    async def test_interrupted_notice_and_old_studio_cannot_grant_music(self):
        await self.launch_notice()
        publish(self.loop.link.path, None)
        self.advance(1)
        await self.loop.tick(self.now)
        self.assertIsNone(self.loop.item)
        self.assertIsNone(self.journal.db.execute("SELECT played FROM intervals").fetchone()[0])
        await self.loop.tick(self.now)
        publish(self.link.path, {"updated": self.now, "format": self.office.plan.revision, "item": None})
        self.assertEqual(self.link.public(self.now)["kind"], "waiting")
        self.assertIsNone(self.loop.gap(self.now))

    def ending_song(self):
        song = self.place_song(self.open())
        self.advance(self.track.seconds - 7)
        self.open()
        self.link.send(self.now, song, prepare=True)
        return song

    async def test_transition_prepares_one_notice_but_only_plays_after_yield(self):
        current = self.ending_song()
        await self.loop.tick(self.now)
        self.assertIsNone(self.loop.upcoming)
        self.advance(3)
        self.link.send(self.now, current, prepare=True)
        await self.loop.tick(self.now)
        await self.loop.upcoming
        self.assertIsNone(self.link.gap(self.now))
        self.assertEqual(self.link.public(self.now)["id"], current["id"])
        self.assertEqual(self.journal.archive(START)["intervals"], [])
        self.assertFalse(list(self.journal.audio.iterdir()))
        await self.loop.tick(self.now)
        self.advance(4)
        self.link.send(self.now, None)
        await self.loop.tick(self.now)
        self.assertEqual(self.link.public(self.now)["interval"], "notice")
        self.assertEqual(self.voice.produce.await_count, 1)
        self.advance(1)
        await self.loop.tick(self.now)
        self.assertEqual(self.link.public(self.now)["interval"], "music")

    async def test_unfinished_standby_does_not_block_a_replacement_microphone(self):
        current = self.ending_song()
        self.advance(3)
        self.link.send(self.now, current, prepare=True)
        started, stopped = asyncio.Event(), asyncio.Event()

        async def slow(*args):
            try:
                started.set()
                await asyncio.Event().wait()
            finally:
                stopped.set()

        self.voice.produce.side_effect = slow
        await self.loop.tick(self.now)
        await asyncio.wait_for(started.wait(), 1)
        previous = self.loop.upcoming
        self.advance(4)
        self.link.send(self.now, None)
        await asyncio.wait_for(self.loop.tick(self.now), 1)
        self.assertIs(self.loop.upcoming, previous)
        self.assertEqual(self.loop.expected, self.link.gap(self.now))
        self.stage.close()
        self.open()
        self.link.send(self.now, None)
        await self.loop.tick(self.now)
        await asyncio.wait_for(stopped.wait(), 1)
        self.assertTrue(previous.cancelled())
        self.assertEqual(self.journal.archive(START)["intervals"], [])
        self.voice.produce.side_effect = None
        await self.loop.tick(self.now)
        self.assertEqual(self.link.public(self.now)["interval"], "notice")

    async def test_slow_live_notice_yields_and_revokes_its_provider_callback(self):
        self.stage.mode = "live"
        journal = self.enterContext(closing(Journal(self.root / "records", "live")))
        primary = Link(journal, self.office.plan, self.share, self.library)
        intervals = Intervals(journal, self.share, self.office.plan, self.local, self.voice)
        self.open()
        primary.send(self.now, None)
        checks = []

        async def slow(*args, live):
            checks.append(live)
            await asyncio.Event().wait()

        self.voice.produce.side_effect = slow
        await asyncio.wait_for(intervals.tick(self.now), 1)
        previous = intervals.upcoming
        self.assertTrue(await asyncio.to_thread(checks[0]))
        self.stage.close()
        await intervals.tick(self.now)
        await asyncio.sleep(0)
        self.assertTrue(previous.cancelled())
        self.assertFalse(await asyncio.to_thread(checks[0]))
        self.assertEqual(journal.archive(START)["intervals"], [])

    async def test_stalled_studio_cannot_start_a_notice_after_the_song(self):
        current = self.ending_song()
        self.advance(3)
        self.link.send(self.now, current, prepare=True)
        self.assertIsNotNone(self.link.gap(self.now, worker=True, preparing=True))
        self.advance(6)
        self.assertIsNone(self.link.gap(self.now, worker=True, preparing=True))
        await self.loop.tick(self.now)
        await asyncio.sleep(0)
        self.assertIsNone(self.loop.upcoming)
        self.voice.produce.assert_not_awaited()

    async def test_finished_standby_waits_one_studio_tick_for_the_actual_yield(self):
        current = self.ending_song()
        self.advance(3)
        self.link.send(self.now, current, prepare=True)
        await self.loop.tick(self.now)
        ready = self.loop.upcoming
        await ready
        self.advance(4.25)
        self.assertIsNone(self.link.gap(self.now, preparing=True))
        await self.loop.tick(self.now)
        self.assertIs(self.loop.upcoming, ready)
        self.assertEqual(self.link.public(self.now)["kind"], "waiting")
        self.assertEqual(self.journal.archive(START)["intervals"], [])
        self.link.send(self.now, None)
        await self.loop.tick(self.now)
        self.assertEqual(self.link.public(self.now)["interval"], "notice")
        self.voice.produce.assert_awaited_once()

    async def test_dj_reply_cancels_standby_even_if_the_same_song_is_still_playing(self):
        current = self.ending_song()
        self.advance(3)
        self.link.send(self.now, current, prepare=True)
        await self.loop.tick(self.now)
        await self.loop.upcoming
        self.link.send(self.now, current)
        await self.loop.tick(self.now)
        self.assertIsNone(self.loop.upcoming)
        self.assertIsNone(self.loop.item)
        self.assertEqual(self.link.public(self.now)["id"], current["id"])
        self.assertEqual(self.journal.archive(START)["intervals"], [])

    async def test_changed_microphone_must_discard_synthesized_identification(self):
        current = self.ending_song()
        self.advance(3)
        self.link.send(self.now, current, prepare=True)
        await self.loop.tick(self.now)
        await self.loop.upcoming
        self.advance(4)
        self.stage.close()
        self.open()
        self.link.send(self.now, None)
        await self.loop.tick(self.now)
        self.assertIsNone(self.loop.item)
        self.assertIsNone(self.loop.upcoming)
        await self.loop.tick(self.now)
        self.assertEqual(self.voice.produce.await_count, 2)

    async def test_prepare_one_next_announcement_before_music_ends(self):
        await self.launch_notice()
        started, resume = asyncio.Event(), asyncio.Event()

        async def slow(*args):
            started.set()
            await resume.wait()
            return Recording(b"n" * 8000, 1)

        self.voice.produce.side_effect = slow
        self.advance(1)
        await self.loop.tick(self.now)
        await asyncio.wait_for(started.wait(), 1)
        for i in range(5):
            self.assertEqual(self.link.public(self.now)["interval"], "music")
            self.advance(4)
            self.link.send(self.now, None)
            if i == 1:
                resume.set()
                await self.loop.upcoming
            await self.loop.tick(self.now)
        notice = self.link.public(self.now)
        self.assertEqual(notice["interval"], "notice")
        self.assertEqual(self.link.speech(notice["id"], self.now), b"n" * 8000)
        self.assertEqual(self.voice.produce.await_count, 2)

    async def test_public_files_are_rejected_at_selection_and_handover(self):
        path, = self.local.glob("*.mp3")
        path.chmod(0o644)
        with self.assertRaises(ValueError):
            self.loop.pick()
        path.chmod(0o600)
        await self.launch_notice()
        path.chmod(0o644)
        self.advance(1)
        with self.assertRaises(ValueError):
            await self.loop.tick(self.now)
        self.assertIsNone(self.journal.db.execute("SELECT played FROM intervals").fetchone()[0])
        self.assertEqual(self.link.public(self.now)["kind"], "waiting")

    async def test_eleven_seconds_after_close_includes_next_show_then_disclosed_original(self):
        self.advance(START + SLOT - 15 - self.now)
        self.voice.provider = "local"
        self.voice.produce.return_value = Recording(b"n" * 32000, 4)
        studio = Studio(self.stage, self.journal, self.library, self.voice)
        studio.begin(self.now)
        studio.tick()
        call = self.stage.call
        self.mic.answer(HOST, call["ticket"], {"kind": "close", "story": "다음에 또 만나요.",
                                               "consent": True}, self.now)
        studio.tick()
        await studio.render
        studio.tick()
        await self.loop.tick(self.now)
        await self.loop.upcoming
        self.assertFalse(self.journal.closed_show(START))
        self.assertIsNone(self.link.gap(self.now))
        self.assertEqual(self.link.public(self.now)["host"], HOST)
        self.assertFalse(self.journal.archive(START)["intervals"])
        self.advance(4)
        studio.tick()
        self.assertTrue(self.journal.closed_show(START))
        await self.loop.tick(self.now)
        notice = self.link.public(self.now)
        self.assertEqual(notice["interval"], "notice")
        self.assertIn(self.office.plan.brief(START + SLOT)["title"], notice["words"])
        self.assertIn("태양", notice["words"])
        self.assertIn("자작곡", notice["words"])
        self.assertFalse(self.journal.interludes()["tracks"])
        self.advance(4)
        studio.tick()
        await self.loop.tick(self.now)
        music = self.link.public(self.now)
        self.assertEqual(music["interval"], "music")
        self.assertEqual(music["valid_until"], min(START + SLOT, self.now + LEASE))
        self.assertIsNone(self.link.speech(music["id"], START + SLOT))

    async def returning_dj(self):
        self.voice.provider = "local"
        self.voice.produce.return_value = Recording(b"n" * 32000, 4)
        studio = Studio(self.stage, self.journal, self.library, self.voice)
        studio.begin(self.now)
        studio.tick()
        call = self.stage.call
        self.reply(call, self.library.songs[call["context"]["songs"][0]["id"]])
        studio.tick()
        await studio.render
        return studio

    async def test_announcement_does_not_start_after_the_dj_claims_the_microphone(self):
        studio = await self.returning_dj()
        studio.tick()
        await self.loop.tick(self.now)
        self.assertEqual(self.link.public(self.now)["host"], HOST)
        self.assertFalse(self.journal.archive(START)["intervals"])
        self.assertEqual(self.voice.produce.await_count, 1)

    async def test_return_at_end_of_notice_keeps_the_announced_music_until_its_first_bars(self):
        studio = await self.returning_dj()
        await self.loop.tick(self.now)
        self.assertEqual(self.link.public(self.now)["interval"], "notice")
        self.advance(4)
        studio.tick()  # DJ and announcement finish on the same tick. DJ checks first.
        await self.loop.tick(self.now)
        self.assertEqual(self.link.public(self.now)["interval"], "music")
        self.advance(.25)
        studio.tick()
        self.assertEqual(self.link.public(self.now)["interval"], "music")
        self.advance(MUSIC_OPENING - .25)
        studio.tick()
        await self.loop.tick(self.now)
        resumed = self.link.public(self.now)
        self.assertNotIn("interval", resumed)
        self.assertEqual(resumed["host"], HOST)
        row, = self.journal.archive(START)["intervals"]
        self.assertEqual(row["ended"] - row["played"], MUSIC_OPENING)
        self.assertEqual(row["music_seconds"], MUSIC_OPENING)
        self.assertEqual(self.voice.produce.await_count, 2)

    async def test_withdrawal_during_a_protected_opening_still_stops_playout(self):
        studio = await self.returning_dj()
        await self.loop.tick(self.now)
        self.advance(4)
        await self.loop.tick(self.now)
        self.advance(.25)
        studio.tick()
        self.assertEqual(self.link.public(self.now)["interval"], "music")
        self.office.revoke(None, self.invite, int(self.now))
        studio.tick()
        await self.loop.tick(self.now)
        self.assertEqual(self.link.public(self.now)["kind"], "waiting")
        self.assertFalse(studio.pending)

    async def test_unheard_announcement_cannot_delay_a_fresh_dj_forever(self):
        studio = await self.returning_dj()
        await self.loop.tick(self.now)
        self.advance(5)
        studio.tick()  # The interval worker did not replace the expired notice.
        self.assertEqual(self.link.public(self.now)["host"], HOST)
        self.assertFalse(self.journal.interludes()["tracks"])

    async def test_late_stop_counts_only_time_covered_by_the_last_music_lease(self):
        await self.launch_notice()
        self.advance(1)
        await self.loop.tick(self.now)
        self.assertIsNone(self.journal.archive(START)["intervals"][0]["music_seconds"])
        self.advance(LEASE + 8)
        await self.loop.tick(self.now)
        row, = self.journal.archive(START)["intervals"]
        self.assertEqual(row["music_seconds"], LEASE)

    async def test_no_song_announcement_when_only_the_intro_would_fit(self):
        self.advance(START + SLOT - 6 - self.now)
        with patch.object(self.journal, "closed_show", return_value=True):
            self.link.send(self.now, None, closing=True)
            self.voice.produce.return_value = Recording(b"n" * 47200, 5.9)
            await self.loop.tick(self.now)
            self.assertIsNone(self.link.read(self.now))
            self.assertFalse(self.journal.archive(START)["intervals"])
            self.advance(6)
            await self.loop.tick(self.now)
            self.assertFalse(self.journal.interludes()["tracks"])

    async def test_short_gap_does_not_rebill_or_cut_a_notice_that_cannot_fit(self):
        self.open(seconds=10)
        self.link.send(self.now, None)
        self.voice.produce.return_value = Recording(b"n" * 88000, 11)
        for _ in range(3):
            await self.loop.tick(self.now)
            self.advance(1)
        self.assertEqual(self.voice.produce.await_count, 1)
        self.assertFalse(self.journal.interludes()["tracks"])
        self.assertFalse(self.journal.archive(START)["intervals"])
        self.assertIsNone(self.loop.item)

    async def test_interrupted_farewell_allows_replacement_call(self):
        self.advance(START + SLOT - 70 - self.now)
        self.voice.provider = "local"
        self.voice.produce.return_value = Recording(b"n" * 32000, 4)
        studio = Studio(self.stage, self.journal, self.library, self.voice)
        studio.begin(self.now)
        studio.tick()
        first = self.stage.call
        self.assertEqual(first["context"]["allow"], ["close"])
        self.mic.answer(HOST, first["ticket"], {"kind": "close", "story": "오늘은 여기까지입니다.",
                                                "consent": True}, self.now)
        studio.tick()
        await studio.render
        studio.tick()
        self.assertEqual(self.link.public(self.now)["kind"], "voice")
        self.advance(1)
        self.office.revoke(None, self.invite, self.now)
        studio.tick()
        self.assertFalse(self.journal.closed_show(START))
        ticket = self.office.invite(None, HOST, [0], START, "again", self.now)["ticket"]
        self.office.respond(HOST, ticket, "accept", "마무리하겠습니다.", self.now)
        studio.tick()
        self.assertIsNotNone(self.stage.call)
        self.assertNotEqual(first["ticket"], self.stage.call["ticket"])
        self.assertEqual(self.stage.call["invitation"], ticket)

    async def test_real_studio_renewal_never_reuses_the_expired_tickets_music(self):
        studio = Studio(self.stage, self.journal, self.library, self.voice)
        studio.begin(self.now)
        studio.tick()
        first = self.stage.call
        self.assertEqual(first["deadline"], self.now + 300)
        self.advance(282)
        studio.tick()
        await self.loop.tick(self.now)
        for seconds in (1, 4, 4, 4, 4):
            self.advance(seconds)
            studio.tick()
            await self.loop.tick(self.now)
        current = self.link.public(self.now)
        self.assertEqual(current["interval"], "music")
        self.assertEqual(current["valid_until"], first["deadline"])
        self.advance(1)
        studio.tick()
        self.assertNotEqual(first["ticket"], self.stage.call["ticket"])
        self.assertIsNone(self.link.speech(current["id"], self.now))
        await self.loop.tick(self.now)
        await self.loop.tick(self.now)
        self.assertEqual(self.link.public(self.now)["interval"], "notice")

    async def test_no_announcement_from_an_abandoned_prefetch(self):
        await self.launch_notice()
        started, stopped = asyncio.Event(), asyncio.Event()

        async def pending(*args):
            try:
                started.set()
                await asyncio.Event().wait()
            finally:
                stopped.set()

        self.voice.produce.side_effect = pending
        self.advance(1)
        await self.loop.tick(self.now)
        await asyncio.wait_for(started.wait(), 1)
        self.stage.close()
        await self.loop.tick(self.now)
        await asyncio.wait_for(stopped.wait(), 1)
        self.assertIsNone(self.loop.upcoming)
        self.assertEqual(self.link.public(self.now)["kind"], "waiting")
        self.assertEqual(self.journal.db.execute("SELECT COUNT(*) FROM intervals").fetchone()[0], 1)

    async def test_db_delay_before_publication_does_not_shorten_notice(self):
        def delay(query):
            if query.strip().startswith("INSERT INTO intervals"):
                self.advance(2)

        self.journal.db.set_trace_callback(delay)
        notice = await self.launch_notice()
        self.assertEqual((notice["started"], notice["until"]), (self.now, self.now + 1))
        await self.loop.tick(self.now)
        self.assertEqual(self.link.public(self.now)["interval"], "notice")
