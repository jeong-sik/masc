"""An interval is audible only once the matching music placement commits."""

from contextlib import closing
import hashlib
import json
from pathlib import Path
import runpy
import sqlite3
import unittest
from unittest.mock import AsyncMock, patch

from addons.tests.test_live_selection import Harness, START
from air_link import Link
from exchange import directory, packet, publish
from intervals import Intervals
from journal import Journal, has_table
from radio_plan import identity
from voice_output import Recording


class IntervalLedgerTests(Harness, unittest.IsolatedAsyncioTestCase):
    def setUp(self):
        super().setUp()
        records = self.root / "records"
        writer = self.enterContext(closing(Journal(records, "rehearsal")))
        reader = self.enterContext(closing(Journal(records, "rehearsal")))
        self.db, self.reader = writer.db, reader
        self.link = Link(writer, self.office.plan, self.share, self.library)
        self.listener = Link(reader, self.office.plan, self.share, self.library)
        audio = directory(self.root / "intervals")
        self.song = b"x" * (16000 * 30)
        digest = hashlib.sha256(self.song).hexdigest()
        path = audio / (digest + ".mp3")
        path.write_bytes(self.song)
        path.chmod(0o600)
        (audio / "catalog.json").write_text(json.dumps([{
            "key": "test", "digest": digest, "title": "별빛", "seconds": 30, "genre": "jazz"}]))
        voice = AsyncMock()
        voice.produce.return_value = Recording(b"v" * 8000, 1)
        self.engine = Intervals(writer, self.share, self.office.plan, audio, voice)
        self.enterContext(patch("intervals.time.time", side_effect=lambda: self.now))

    async def notice(self):
        self.open()
        self.link.send(self.now, None)
        await self.engine.tick(self.now)
        self.assertEqual(self.listener.public(self.now)["interval"], "notice")
        self.music = identity("air", "rehearsal", self.engine.item["ticket"], "interval")
        self.advance(1)

    def silent(self):
        for link in (self.link, self.listener):
            self.assertEqual(link.public(self.now), {"kind": "waiting"})
            self.assertIsNone(link.speech(self.music, self.now))
        self.assertFalse(self.reader.interludes()["tracks"])

    async def test_locked_writer_does_not_leak_music_and_can_recover(self):
        await self.notice()
        self.db.execute("PRAGMA busy_timeout=0")
        with closing(sqlite3.connect(self.reader.root / "programmes.db")) as blocker:
            blocker.execute("BEGIN IMMEDIATE")
            with self.assertRaises(sqlite3.OperationalError):
                await self.engine.tick(self.now)
            self.silent()
            self.assertIsNone(self.engine.item)
            self.engine.stop(self.now)
            blocker.rollback()
        await self.engine.tick(self.now)
        self.assertEqual(self.listener.public(self.now)["interval"], "notice")
        self.advance(1)
        await self.engine.tick(self.now)
        music = self.listener.public(self.now)
        self.assertEqual(self.listener.speech(music["id"], self.now), self.song)
        self.assertNotEqual(music["id"], self.music)
        self.assertEqual(len(self.reader.interludes()["tracks"]), 1)

    async def test_uncommitted_placement_cannot_be_heard_on_either_connection(self):
        await self.notice()
        send = self.engine.link.send

        def observe(now, item):
            send(now, item)
            self.assertTrue(self.db.in_transaction)
            self.assertEqual(self.db.execute("SELECT played FROM intervals").fetchone()[0], now)
            self.assertEqual(packet(self.engine.link.path)["item"]["id"], self.music)
            self.silent()

        with patch.object(self.engine.link, "send", observe):
            await self.engine.tick(self.now)
        self.assertEqual(self.reader.interludes()["tracks"][0]["placed"], self.now)
        for link in (self.link, self.listener):
            self.assertEqual(link.speech(self.music, self.now), self.song)

    async def test_failed_commit_rejects_even_a_surviving_marker(self):
        await self.notice()
        send = self.engine.link.send

        def fail_clear(now, item):
            if item is None:
                raise OSError("cannot clear interval marker")
            send(now, item)

        def authorize(action, operation, *unused):
            if action == sqlite3.SQLITE_TRANSACTION and operation == "COMMIT":
                return sqlite3.SQLITE_DENY
            return sqlite3.SQLITE_OK

        self.db.set_authorizer(authorize)
        try:
            with patch.object(self.engine.link, "send", fail_clear), self.assertRaises(OSError):
                await self.engine.tick(self.now)
        finally:
            self.db.set_authorizer(None)
        self.assertEqual(packet(self.engine.link.path)["item"]["id"], self.music)
        self.assertFalse(self.db.in_transaction)
        self.silent()
        self.assertIsNone(self.engine.item)

    async def test_lost_authorization_during_publish_rolls_back_placement(self):
        await self.notice()
        send = self.engine.link.send

        def interrupt(now, item):
            send(now, item)
            if item:
                self.stage.close()

        with patch.object(self.engine.link, "send", interrupt):
            await self.engine.tick(self.now)
        self.silent()
        self.assertIsNone(self.engine.item)

    async def test_closed_notice_is_never_reclaimed_or_rewritten(self):
        await self.notice()
        ended = self.now - .25
        with self.db:
            self.db.execute("UPDATE intervals SET ended=?", (ended,))
        await self.engine.tick(self.now)
        self.silent()
        self.assertEqual(self.reader.archive(START)["intervals"][0]["ended"], ended)

    async def test_only_the_matching_active_record_authorizes_an_interval(self):
        await self.notice()
        await self.engine.tick(self.now)
        original = packet(self.engine.link.path)
        item = original["item"]
        self.assertIsNotNone(self.listener.read(self.now))
        key = identity("other")
        for change in ({"digest": key}, {"started": self.now - 1},
                       {"ticket": key, "id": identity("air", "rehearsal", key, "interval")}):
            publish(self.engine.link.path, dict(original, item=dict(item, **change)))
            self.assertIsNone(self.listener.read(self.now))
        publish(self.engine.link.path, original)
        self.engine.stop(self.now)
        publish(self.engine.link.path, original)
        self.assertIsNone(self.listener.read(self.now))
        self.assertEqual(len(self.reader.interludes()["tracks"]), 1)

    def test_pre_catalogue_archive_is_readable_without_creating_request_tables(self):
        read = runpy.run_path(str(Path(__file__).resolve().parents[2] / "scripts/live-radio-records.py"))["read"]
        self.reader.vote(self.now, identity("vote"), "music")
        self.db.execute("DROP TABLE requests_to_verify")
        show = read(self.root, "rehearsal", START)
        self.assertEqual(show["votes"], {"music": 1})
        self.assertEqual(show["catalogue_requests"], [])
        self.assertEqual(read(self.root, "rehearsal", START, pending=True), {"mode": "rehearsal", "pending": []})
        self.assertFalse(has_table(self.db, "requests_to_verify"))
