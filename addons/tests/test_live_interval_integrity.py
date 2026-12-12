"""Only introduce a station original that can still play under its advertised title."""

import hashlib
import json
import unittest
from contextlib import closing
from unittest.mock import AsyncMock, patch

from addons.tests.test_live_selection import Harness, HOST, START
from air_link import Link, cue
from exchange import directory
from intervals import Intervals
from journal import Journal
from radio_plan import identity
from voice_output import Recording


class IntervalIntegrityTests(Harness, unittest.IsolatedAsyncioTestCase):
    def setUp(self):
        super().setUp()
        self.audio = directory(self.root / "intervals")
        self.journal = self.enterContext(closing(Journal(self.root / "records", "rehearsal")))
        self.link = Link(self.journal, self.office.plan, self.share, self.library)
        self.voice = AsyncMock()
        self.voice.produce.return_value = Recording(b"n" * 8000, 1)
        self.loop = Intervals(self.journal, self.share, self.office.plan, self.audio, self.voice)
        self.first = self.track_file("달빛", b"a")
        self.other = self.track_file("별빛", b"b")
        self.catalog(self.first, self.other)
        self.open()
        self.link.send(self.now, None)
        self.enterContext(patch("intervals.secrets.choice", side_effect=lambda rows: rows[0]))
        self.enterContext(patch("intervals.time.time", side_effect=lambda: self.now))

    def track_file(self, title, sample):
        body = sample * 480000
        digest = hashlib.sha256(body).hexdigest()
        path = self.audio / (digest + ".mp3")
        path.write_bytes(body)
        path.chmod(0o600)
        return {"key": title, "title": title, "genre": "jazz", "seconds": 30, "digest": digest}

    def catalog(self, *tracks):
        (self.audio / "catalog.json").write_text(json.dumps(tracks))

    def damage(self):
        (self.audio / (self.first["digest"] + ".mp3")).write_bytes(b"z" * 480000)

    def assert_unannounced(self):
        self.assertEqual(self.link.public(self.now)["kind"], "waiting")
        self.assertEqual(self.journal.archive(START)["intervals"], [])
        self.assertFalse(list(self.journal.audio.iterdir()))

    async def test_bad_master_is_skipped_before_synthesis_even_if_the_alternative_just_played(self):
        self.damage()
        await self.loop.tick(self.now)
        self.voice.produce.assert_awaited_once()
        self.assertIn("별빛", self.voice.produce.await_args.args[1])
        self.advance(1)
        await self.loop.tick(self.now)
        music = self.link.public(self.now)
        self.assertEqual(self.link.speech(music["id"], self.now), b"b" * 480000)
        self.loop.stop(self.now)
        await self.loop.tick(self.now)
        self.assertIn("별빛", self.link.public(self.now)["words"])

    async def test_rejected_bytes_are_not_rehashed_until_the_master_changes(self):
        self.catalog(self.first)
        self.damage()
        with self.assertRaises(ValueError):
            await self.loop.tick(self.now)
        with patch("intervals.hashlib.file_digest", side_effect=AssertionError("unchanged corrupt track")):
            with self.assertRaises(ValueError):
                await self.loop.tick(self.now)
        self.voice.produce.assert_not_awaited()
        self.assert_unannounced()
        self.track_file("달빛", b"a")
        await self.loop.tick(self.now)
        self.assertIn("달빛", self.link.public(self.now)["words"])

    async def test_changed_master_after_synthesis_cannot_publish_or_leave_a_false_record(self):
        async def render(*args):
            self.damage()
            return Recording(b"n" * 8000, 1)

        self.voice.produce.side_effect = render
        await self.loop.tick(self.now)
        self.assert_unannounced()
        self.voice.produce.side_effect = None
        await self.loop.tick(self.now)
        self.assertIn("별빛", self.link.public(self.now)["words"])

    async def test_replacement_while_registering_notice_rolls_back_before_publication(self):
        def replace(query):
            if query.strip().startswith("INSERT INTO intervals"):
                self.damage()

        self.journal.db.set_trace_callback(replace)
        await self.loop.tick(self.now)
        self.assert_unannounced()

    async def test_catalogue_change_discards_prepared_notice_before_handoff(self):
        song = cue(self.journal.mode, identity("song"), "song", self.now, 4, HOST, self.invite, HOST,
                   "지금 듣는 곡입니다.", self.track)
        self.link.send(self.now, song, prepare=True)
        await self.loop.tick(self.now)
        await self.loop.upcoming
        self.catalog(self.other)
        self.advance(4)
        self.link.send(self.now, None)
        await self.loop.tick(self.now)
        self.assert_unannounced()
        await self.loop.tick(self.now)
        self.assertIn("별빛", self.link.public(self.now)["words"])

    async def test_audio_is_still_checked_immediately_before_play(self):
        await self.loop.tick(self.now)
        self.damage()
        self.advance(1)
        with self.assertRaises(ValueError):
            await self.loop.tick(self.now)
        self.assertIsNone(self.journal.archive(START)["intervals"][0]["played"])
        self.assertEqual(self.link.public(self.now)["kind"], "waiting")
