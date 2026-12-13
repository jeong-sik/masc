"""Real station and MASC desk, controlled time and a fake one-shot voice encoder."""

import asyncio
from contextlib import closing
from pathlib import Path
import sys
import unittest
from unittest.mock import patch

from addons.tests.test_live_selection import Harness, HOST, START
from air_link import LEASE
from exchange import packet
from journal import Journal
from radio_plan import SLOT, identity
from speech_service import Voices
from studio import Studio
from voice_output import Recording


class StudioTests(Harness, unittest.IsolatedAsyncioTestCase):
    def setUp(self):
        super().setUp()
        self.produced = []
        self.voices = Voices(self.root, Path("ffmpeg"))

        async def produce(actor, words, *, panel=False):
            self.produced.append((actor, words))
            self.voices.provider = "local"
            return Recording(b"x" * 32000, 4)
        self.voices.produce = produce
        self.room = Studio(self.stage, self.journal, self.library, self.voices)
        self.link = self.room.link
        self.room.begin(self.now)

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
        self.assertEqual(self.link.speech(item["id"], self.now), b"x" * 32000)
        return call, item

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
        self.room.tick()
        self.assertEqual(self.link.public(self.now)["kind"], "waiting")
        self.assertIsNone(self.stage.call)
        self.assertEqual(self.journal.archive(START)["breaks"][0]["status"], "cancelled")
        self.assertFalse((self.journal.audio / (call["ticket"] + ".mp3")).exists())

    async def test_expired_lease_damaged_voice_and_revocation_fail_closed(self):
        call, item = await self.first_voice()
        (self.journal.audio / (call["ticket"] + ".mp3")).write_bytes(b"y" * 32000)
        self.assertIsNone(self.link.speech(item["id"], self.now))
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

    async def test_elevenlabs_unavailable_uses_only_the_same_current_words(self):
        voices = Voices(self.root, Path("ffmpeg"), key="not-a-key")
        voices.profiles[HOST] = "profile"
        recording = Recording(b"audio", 2)
        with patch.object(voices, "eleven", side_effect=TimeoutError) as provider, \
             patch.object(voices.local["F2"], "produce", return_value=recording) as local:
            self.assertIs(await voices.produce(HOST, "방금 신청한 노래입니다."), recording)
            local.assert_awaited_once_with("방금 신청한 노래입니다.")
            self.assertIs(await voices.produce(HOST, "새로운 이야기입니다."), recording)
            local.assert_awaited_with("새로운 이야기입니다.")
            provider.assert_called_once()
            self.assertEqual(voices.provider, "local")
