"""Station originals can play only after a fresh identification, outside DJ songs."""

from contextlib import closing
import hashlib
import json
import unittest
from unittest.mock import AsyncMock,patch

from addons.tests.test_live_selection import Harness, START, HOST
from air_link import LEASE, Link, cue
from exchange import directory, packet, publish
from intervals import Intervals
from journal import Journal
from radio_plan import identity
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

    async def test_only_announced_interlude_with_lease_and_live_priority(self):
        self.open()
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
        current=cue(self.journal.mode, identity("booked"),"song", self.now, self.track.seconds, HOST,
                    self.invite,HOST,"다음 곡입니다.",self.track)
        self.link.send(self.now,current)
        self.assertEqual(self.link.public(self.now)["kind"],"song")
        self.assertIsNone(self.link.speech(music["id"],self.now))
        await self.loop.tick(self.now)
        self.assertIsNone(self.loop.item)
        self.assertIsNone(packet(self.loop.link.path)["item"])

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

    async def test_restart_after_close_does_not_reopen_this_show(self):
        from studio import Studio
        call=self.stage.open({"allow":["close"],"songs":[]},seconds=90,expected_start=START)
        self.journal.begin(call,self.office.plan.brief(START))
        self.mic.answer(HOST,call["ticket"],{"kind":"close","story":"오늘은 여기까지입니다.","consent":True},self.now)
        self.journal.submit(self.stage.receive())
        self.stage.close()
        self.journal.announce(call["ticket"],self.now,1,identity("close"),8000)
        self.advance(1)
        self.journal.finish(call["ticket"],self.now)
        studio=Studio(self.stage,self.journal,self.library,self.voice)
        studio.begin(self.now)
        studio.tick()
        self.assertIsNone(self.stage.call)
        await self.loop.tick(self.now)
        self.assertEqual(self.link.public(self.now)["interval"],"notice")
