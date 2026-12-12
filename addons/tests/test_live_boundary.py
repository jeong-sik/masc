"""The last station ID can prepare a fresh opening, never a future DJ turn."""

import asyncio
from contextlib import closing
import hashlib
import json
import unittest
from unittest.mock import AsyncMock, patch

from addons.tests.test_live_selection import Harness, HOST, START
from exchange import directory
from intervals import Intervals
from journal import Journal
from radio_plan import SLOT, identity
from studio import Studio
from voice_output import Recording

CHANGE = START + SLOT


class BoundaryTests(Harness, unittest.IsolatedAsyncioTestCase):
    def setUp(self):
        super().setUp()
        self.journal = self.enterContext(closing(Journal(self.root / "records", "rehearsal")))
        local = directory(self.root / "intervals")
        song = b"track" * 128000
        key = hashlib.sha256(song).hexdigest()
        master = local / (key + ".mp3")
        master.write_bytes(song)
        master.chmod(0o600)
        (local / "catalog.json").write_text(json.dumps([
            dict(key="test", title="다리", genre="jazz", seconds=len(song) / 16000, digest=key)
        ]))
        self.enterContext(patch("intervals.time.time", side_effect=lambda: self.now))
        self.calls = []
        self.wait = asyncio.Event()
        self.delay = False
        self.voice_seconds = 1

        async def produce(speaker, words, **kwargs):
            number = len(self.calls) + 1
            self.calls.append((self.now, speaker, words))
            if self.now >= CHANGE or (self.delay and number > 1):
                await self.wait.wait()
            return Recording(bytes([number]) * 8000 * self.voice_seconds, self.voice_seconds)

        self.voice = AsyncMock()
        self.voice.produce.side_effect = produce
        self.loop = Intervals(self.journal, self.share, self.office.plan, local, self.voice)
        self.studio = Studio(self.stage, self.journal, self.library, self.voice)
        self.link = self.studio.link
        self.addCleanup(lambda: self.loop.stop(self.now))

    async def tick(self, advance=1):
        self.advance(advance)
        self.studio.tick()
        await self.loop.tick(self.now)
        await asyncio.sleep(0)

    async def last_minute(self, *, close_before=14, seconds_left=1):
        self.advance(CHANGE - close_before - self.now)
        call = self.stage.open({"allow": ["close"], "songs": []}, seconds=12, expected_start=START)
        self.journal.begin(call, self.office.plan.brief(START))
        self.mic.answer(HOST, call["ticket"], {"kind": "close", "story": "함께해 주셔서 고맙습니다.",
                                               "consent": True}, self.now)
        self.journal.submit(self.stage.receive())
        self.stage.close()
        self.journal.announce(call["ticket"], self.now, 1, identity("close"), 8000)
        self.advance(1)
        self.journal.finish(call["ticket"], self.now)
        self.studio.begin(self.now)
        await self.tick(0)
        while self.now < CHANGE - seconds_left:
            await self.tick()
        self.assertEqual(self.link.public(self.now)["interval"], "music")
        self.assertIsNone(self.stage.call)
        self.assertFalse(self.journal.archive(CHANGE)["intervals"])

    async def test_same_grant_renewed_after_sampling_keeps_music_and_opening(self):
        await self.last_minute(seconds_left=2)
        old = self.link.public(self.now)
        closing = self.link.gap(self.now)
        self.advance(.9998)
        sampled = self.now
        # The studio renews the same grant between the interval clock read and file read.
        self.advance(.0002)
        self.studio.tick()
        self.assertGreater(self.link.last["updated"], sampled)
        self.assertEqual(self.link.gap(self.now), closing)
        await self.loop.tick(sampled)
        music = self.link.public(self.now)
        await self.tick()
        opening = self.link.public(self.now)
        self.assertEqual((music.get("id"), opening.get("interval")), (old["id"], "notice"))
        self.assertEqual(self.link.speech(opening["id"], self.now), b"\x02" * 8000)

    async def test_opening_is_a_single_new_notice_even_if_the_provider_then_stalls(self):
        await self.last_minute()
        old = self.link.public(self.now)
        self.assertEqual(len(self.calls), 2)
        self.assertTrue(all(at < CHANGE and speaker == "station" for at, speaker, _ in self.calls))
        await self.tick()
        self.assertEqual(self.stage.call["issued"], CHANGE)
        self.assertIsNone(self.link.speech(old["id"], self.now))
        notice = self.link.public(self.now)
        self.assertEqual(notice["interval"], "notice")
        self.assertEqual(self.link.read(self.now)["start"], CHANGE)
        self.assertIn(self.office.plan.brief(CHANGE)["title"], notice["words"])
        self.assertIn("다리", notice["words"])
        self.assertEqual(self.link.speech(notice["id"], self.now), b"\x02"*8000)
        self.assertIsNone(self.journal.archive(CHANGE)["intervals"][0]["played"])
        await self.tick()
        song = self.link.public(self.now)
        self.assertEqual(song["interval"], "music")
        self.assertEqual(self.link.speech(song["id"], self.now), b"track" * 128000)
        self.assertEqual(len(self.calls), 2)
        self.assertEqual(self.journal.archive(START)["intervals"][-1]["ended"], CHANGE)

    async def test_interval_process_can_arrive_one_tick_before_the_studio(self):
        await self.last_minute()
        self.advance(1)
        await self.loop.tick(self.now)
        self.assertEqual(self.link.public(self.now)["kind"], "waiting")
        await self.tick(.4)
        self.assertEqual(self.link.public(self.now)["interval"], "notice")

    async def test_signed_off_tick_crossing_the_hour_preserves_the_prepared_opening(self):
        await self.last_minute()
        old = self.link.public(self.now)
        self.advance(CHANGE - .005 - self.now)
        take = self.studio.take

        def slow_take(now):
            take(now)
            self.advance(.010)

        with patch.object(self.studio, "take", slow_take):
            self.studio.tick()
        self.assertIsNone(self.link.speech(old["id"], self.now))
        await self.tick(.25)
        self.assertEqual(self.stage.call["start"], CHANGE)
        opening = self.link.public(self.now)
        self.assertEqual(opening.get("interval"), "notice", opening)
        self.assertEqual(self.link.speech(opening["id"], self.now), b"\x02" * 8000)
        self.assertEqual(len(self.calls), 2)

    async def test_an_unbooked_next_show_never_prepares_an_opening(self):
        self.office.revoke(None, self.invite, self.now)
        ticket = self.office.invite(None, HOST, [0], START, "this-only", self.now)["ticket"]
        self.office.respond(HOST, ticket, "accept", "진행합니다.", self.now)
        await self.last_minute()
        self.assertEqual(len(self.calls), 1)
        await self.tick()
        self.assertIsNone(self.stage.call)
        self.assertFalse(self.journal.archive(CHANGE)["intervals"])

    async def test_an_interrupted_studio_cannot_inherit_an_opening(self):
        await self.last_minute()
        self.assertEqual(len(self.calls), 2)
        self.studio.cut("studio_closed")
        self.studio.begin(self.now)
        await self.tick()
        await self.tick(.4)
        self.assertEqual(self.link.public(self.now)["kind"], "waiting")
        self.assertFalse(self.journal.archive(CHANGE)["intervals"])

    async def test_rebooking_the_same_dj_requires_a_new_announcement(self):
        await self.last_minute()
        self.assertEqual(len(self.calls), 2)
        self.office.revoke(None, self.invite, self.now)
        ticket = self.office.invite(None, HOST, [1], START, "replacement", self.now)["ticket"]
        self.office.respond(HOST, ticket, "accept", "진행합니다.", self.now)
        await self.tick()
        await self.tick(.4)
        self.assertEqual(self.stage.call["invitation"], ticket)
        self.assertFalse(self.journal.archive(CHANGE)["intervals"])

    async def test_a_late_opening_yields_to_the_new_microphone(self):
        self.delay = True
        await self.last_minute()
        self.assertEqual(len(self.calls), 2)
        await self.tick()
        await self.tick(.4)
        self.assertEqual(self.stage.call["start"], CHANGE)
        self.assertFalse(self.journal.archive(CHANGE)["intervals"])
        self.wait.set()
        await asyncio.sleep(0)
        await self.tick(.4)
        notice = self.link.public(self.now)
        self.assertEqual(self.link.speech(notice["id"], self.now), b"\x03"*8000)

    async def test_stalled_last_ident_keeps_the_ready_opening(self):
        # The first notice lasts one second, then the 40-second track ends at T-7.
        await self.last_minute(close_before=49, seconds_left=9)
        self.assertEqual([at - CHANGE for at, _, _ in self.calls], [-48, -15])
        opening_words = self.calls[1][2]
        self.delay = True
        while self.now < CHANGE:
            await self.tick()
        self.assertEqual(self.stage.call["issued"], CHANGE)
        self.assertEqual(sum(words == opening_words for _, _, words in self.calls), 1)
        notice = self.link.public(self.now)
        self.assertEqual(notice.get("interval"), "notice")
        self.assertEqual(self.link.speech(notice["id"], self.now), b"\x02" * 8000)

    async def test_rollback_before_the_opening_task_runs_blocks_synthesis(self):
        await self.last_minute(close_before=18, seconds_left=16)
        self.assertEqual(len(self.calls), 1)
        self.advance(1)
        self.studio.tick()
        await self.loop.tick(self.now)
        # The T-17 studio grant is still valid, but T-16 is outside the window.
        self.now -= 1
        await asyncio.sleep(0)
        self.assertEqual(len(self.calls), 1)
        self.assertIsNone(self.stage.call)
        self.assertFalse(self.journal.archive(CHANGE)["intervals"])

    async def test_unreadable_previous_clock_does_not_block_the_next_microphone(self):
        await self.last_minute()
        self.link.path.write_bytes(b"{")
        await self.tick()
        self.assertEqual(self.stage.call["issued"], CHANGE)
        self.assertIsNone(self.link.gap(self.now).opening_from)
        self.assertEqual(self.link.public(self.now)["kind"], "waiting")
        self.assertFalse(self.journal.archive(CHANGE)["intervals"])

    def second_master(self, seconds):
        audio = b"long" * (4000 * seconds)
        key = hashlib.sha256(audio).hexdigest()
        master = self.loop.audio / (key + ".mp3")
        master.write_bytes(audio)
        master.chmod(0o600)
        catalogue = self.loop.audio / "catalog.json"
        choices = json.loads(catalogue.read_bytes())
        choices.append(dict(key="second", title="종점", genre="jazz", seconds=len(audio)/16000, digest=key))
        catalogue.write_text(json.dumps(choices))

    async def test_one_disclosed_closing_track_can_cover_the_remainder(self):
        # Forty seconds of music would leave seven seconds, too little for
        # both another disclosure and the beginning of another song.
        self.second_master(60)
        with patch("intervals.secrets.choice", side_effect=lambda pool: pool[0]):
            await self.last_minute(close_before=49)
        current = self.link.public(self.now)
        self.assertEqual(current["title"], "종점")
        self.assertEqual(len(self.journal.archive(START)["intervals"]), 1)
        await self.tick()
        self.assertEqual(self.link.public(self.now)["title"], "다리")

    async def test_an_expired_prior_clock_does_not_authorize_a_new_notice(self):
        await self.last_minute(seconds_left=11)
        await self.tick(11)
        self.assertEqual(self.stage.call["issued"], CHANGE)
        self.assertIsNone(self.link.gap(self.now).opening_from)
        self.assertFalse(self.journal.archive(CHANGE)["intervals"])

    async def test_close_uses_the_longer_record_when_the_notice_can_fill_the_difference(self):
        self.second_master(46)
        self.voice_seconds = 3
        with patch("intervals.secrets.choice", side_effect=lambda pool: pool[0]):
            await self.last_minute(close_before=49)
        self.assertEqual(self.link.public(self.now)["title"], "종점")
        self.assertEqual(len(self.journal.archive(START)["intervals"]), 1)

    async def test_closing_music_is_not_restarted_by_the_opening(self):
        self.second_master(40)
        await self.last_minute(close_before=53)
        closing = self.link.public(self.now)
        self.assertEqual(len(self.journal.archive(START)["intervals"]), 2)
        await self.tick()
        notice = self.link.public(self.now)
        self.assertEqual(notice["interval"], "notice")
        self.assertNotEqual(notice["title"], closing["title"])
        self.assertEqual(len(self.calls), 3)
