"""Follow a receipt through the public receiver to its actual public reply."""
from __future__ import annotations

import asyncio
import math
import sys
import unittest
from pathlib import Path
from unittest.mock import patch

sys.path.insert(0, str(Path(__file__).resolve().parent))

import test_radio_receiver_version as receiver
from audio_files import MAX_VOICE_BYTES
from models import NewsroomKind, NewsroomStatus, SegmentKind
from stdio_decider import ExchangeFailure, StdioLineProcess

ORIGIN = "https://radio.example"
ADDRESS = {"Host": "radio.example"}
HEADERS = {**ADDRESS, "Origin": ORIGIN}
STATUS = "/request/status"
SUBMISSION = "a" * 32
PROGRAMME = "b" * 64
SOUND = "reply_001.mp3"
RECORDING = b"ID3reply"
QUERY = "My song"


@unittest.skipIf(receiver.TestClient is None, "aiohttp required")
class FollowRequest(receiver.StationCase):
    async def asyncSetUp(self) -> None:
        await super().asyncSetUp()
        self.at = receiver.NOW
        self.air.clock = lambda: self.at
        await self.publish(receiver.RADIO)
        self.receiver = await self.listen(serve_site=True)

    async def submit(self, proof: str = SUBMISSION) -> str:
        response = await self.receiver.post("/request", headers=HEADERS, json={
            "channel": "main", "query": QUERY, "submission_id": proof,
            "listener": "Private listener", "note": "Private message",
        })
        self.assertEqual(response.status, 201)
        receipt = await response.json()
        return receipt["request_id"]

    async def read(self, *proofs: str, channel: str = "main") -> list[dict[str, object] | None]:
        response = await self.receiver.post(STATUS, headers=HEADERS, json={
            "channel": channel, "submission_ids": proofs,
        })
        self.assertEqual(response.status, 200)
        self.assertEqual(response.headers["Cache-Control"], "no-store")
        payload = await response.json()
        self.assertEqual(set(payload), {"channel", "items"})
        self.assertEqual(payload["channel"], channel)
        return payload["items"]

    def answer(self, request: str) -> str:
        (self.store.audio_dir / SOUND).write_bytes(RECORDING)
        line = self.store.enqueue_segment(
            kind=SegmentKind.VOICE, channel="main", speaker="host-a", speaker_name="Anna", duration=5,
            text="A public answer", programme_key=PROGRAMME, audio_file=SOUND, now=self.at,
        )
        self.store.attach_listener_request(request, line)
        return line["id"]

    async def completed(self) -> tuple[str, dict[str, object]]:
        created = self.at
        line = self.answer(await self.submit())
        self.at += 1
        started = self.at
        self.assertIsNotNone(self.store.start_segment(line, started))
        self.at += 5
        self.store.finish_segment(line, now=self.at)
        return line, {
            "query": QUERY, "created_at": created, "state": "finished", "kind": "voice",
            "started_at": started, "ended_at": self.at, "replay": {"programme_id": PROGRAMME, "segment_id": line},
        }

    async def test_a_full_page_preserves_duplicate_proofs_missing_entries_and_distinct_answers(self) -> None:
        _, finished = await self.completed()
        other, missing = "c" * 32, "d" * 32
        await self.submit(other)
        pending = {"query": QUERY, "created_at": self.at, "state": "received", "kind": None,
                   "started_at": None, "ended_at": None, "replay": None}
        # Same query, two submissions. Compare every public field, so a name,
        # private note, submission proof or recording filename would fail the read.
        proofs = [SUBMISSION, missing, other, SUBMISSION, other] * 20
        self.assertEqual(await self.read(*proofs), [finished, None, pending, finished, pending] * 20)
        self.assertEqual(await self.read(other, SUBMISSION), [pending, finished])

    async def test_only_a_single_regular_recording_within_the_size_limit_can_be_replayed(self) -> None:
        line, finished = await self.completed()
        hidden = {**finished, "replay": None}
        sound = self.store.audio_dir / SOUND
        other = self.store.audio_dir / "private_copy.mp3"
        url = f"/replays/voice/{line}.mp3"

        async def unavailable() -> None:
            self.assertEqual(await self.read(SUBMISSION), [hidden])
            self.assertEqual((await self.receiver.get(url, headers=ADDRESS)).status, 404)

        self.assertEqual(await self.read(SUBMISSION), [finished])
        other.hardlink_to(sound)
        await unavailable()
        sound.unlink()
        await unavailable()
        sound.symlink_to(other.name)
        await unavailable()
        sound.unlink()
        other.rename(sound)
        # Sparse files exercise the exact byte bound without allocating the recording.
        with sound.open("r+b") as stream:
            stream.truncate(MAX_VOICE_BYTES)
        self.assertEqual(await self.read(SUBMISSION), [finished])
        with sound.open("r+b") as stream:
            stream.truncate(MAX_VOICE_BYTES + 1)
        await unavailable()
        sound.write_bytes(RECORDING)
        self.assertEqual(await self.read(SUBMISSION), [finished])

    async def test_the_last_public_instant_depends_on_the_start_of_the_line(self) -> None:
        line, finished = await self.completed()
        started = finished["started_at"]
        assert isinstance(started, float)
        self.at = started + self.store.AUDIO_RETENTION_SECONDS
        self.assertEqual(await self.read(SUBMISSION), [finished])
        url = f"/replays/voice/{line}.mp3"
        self.assertEqual(await (await self.receiver.get(url, headers=ADDRESS)).read(), RECORDING)
        self.at = math.nextafter(self.at, math.inf)
        self.assertEqual(await self.read(SUBMISSION), [{**finished, "replay": None}])
        self.assertEqual((await self.receiver.get(url, headers=ADDRESS)).status, 404)

    async def test_a_foreign_recording_cannot_prove_the_reply_or_expose_its_link(self) -> None:
        line, finished = await self.completed()
        self.assertEqual(await self.read(SUBMISSION), [finished])
        self.store.db.execute("UPDATE segments SET channel='cinema' WHERE id=?", (line,))
        self.assertEqual(await self.read(SUBMISSION), [{
            "query": QUERY, "created_at": finished["created_at"], "state": "unknown", "kind": None,
            "started_at": None, "ended_at": None, "replay": None,
        }])
        self.assertEqual(await self.read(SUBMISSION, channel="cinema"), [None])

    async def test_a_bulletin_cannot_replay_even_when_only_the_host_read_remains(self) -> None:
        station = self.config.station
        show, start, end = station.channel("main").current_show(self.at, station.tz())
        assert show is not None
        shift = self.store.upsert_shift(channel="main", slot_start=start, slot_end=end, show_title=show.title,
                                        host="host-a", now=self.at)
        for proof, host_read in ((SUBMISSION, False), ("c" * 32, True)):
            line = self.answer(await self.submit(proof))
            item = self.store.create_newsroom_item(
                kind=NewsroomKind.BULLETIN, author="editor", title="Bulletin", body="Private copy",
                status=NewsroomStatus.QUEUED, aired_segment_id=line, now=self.at,
            )
            aired = self.at
            self.assertIsNotNone(self.store.start_segment(line, aired))
            if host_read:
                self.store.record_shift_break("main", start, aired, segment_id=line)
                self.store.db.execute("UPDATE newsroom_items SET aired_segment_id=NULL WHERE id=?", (item["id"],))
                recorded = self.store.db.execute(
                    "SELECT shift_id FROM newsroom_host_reads WHERE segment_id=?", (line,)).fetchone()
                self.assertEqual(recorded["shift_id"], shift["id"])
            self.at += 5
            self.store.finish_segment(line, now=self.at)
            self.assertEqual(await self.read(proof), [{
                "query": QUERY, "created_at": aired, "state": "finished", "kind": "voice",
                "started_at": aired, "ended_at": self.at, "replay": None,
            }])
            self.assertEqual((await self.receiver.get(f"/replays/voice/{line}.mp3", headers=ADDRESS)).status, 404)

    async def test_an_unavailable_archive_recovers_on_a_new_request(self) -> None:
        await self.submit()
        body = {"channel": "main", "submission_ids": [SUBMISSION]}
        # This temporary station has a private parent. A directory with a
        # group permission must be rejected even if the database is readable.
        folder = self.store.state_dir
        for _ in range(2):
            folder.chmod(0o750)
            try:
                with self.assertLogs("radio.web", level="WARNING") as logged:
                    refused = await self.receiver.post(STATUS, headers=HEADERS, json=body)
                self.assertEqual(refused.status, 503)
                self.assertEqual(await refused.json(), {"error": "Request status unavailable"})
                self.assertIn("Request status archive could not be opened",
                              [item.getMessage() for item in logged.records])
                self.assertNotIn(SUBMISSION, str(logged.output))
            finally:
                folder.chmod(0o700)
            self.assertEqual((await self.read(SUBMISSION))[0]["state"], "received")

    async def test_a_one_time_exit_before_greeting_does_not_disable_reads_or_retry_a_post(self) -> None:
        await self.submit()
        body = {"channel": "main", "submission_ids": [SUBMISSION]}
        program = self.root / "one-missed-greeting"
        fail = self.root / "fail"
        program.write_text("""#!/bin/sh
if test -e "$(dirname "$0")/fail"; then
  mv "$(dirname "$0")/fail" "$(dirname "$0")/used"
  exit 1
fi
exec masc-addon-worker "$@"
""", encoding="utf-8")
        program.chmod(0o700)
        readers = []

        def make(*args, **kwargs):
            reader = StdioLineProcess(*args, **kwargs)
            readers.append(reader)
            return reader

        with patch.object(receiver.web_module, "StdioLineProcess", make):
            app = receiver.build_app(self.store, self.config, self.worker.search, self.air,
                                     allowed_origin=ORIGIN, companion=str(program))
        client = receiver.TestClient(receiver.TestServer(app))
        self.addAsyncCleanup(client.close)
        await client.start_server()
        reader, = readers
        fail.touch()
        self.assertEqual((await client.post(STATUS, headers=HEADERS, json=body)).status, 503)
        self.assertFalse(fail.exists())
        result = await client.post(STATUS, headers=HEADERS, json=body)
        self.assertEqual(result.status, 200)
        self.assertEqual((await result.json())["items"][0]["state"], "received")
        process = reader._process
        self.assertIsNotNone(process)
        fail.touch()
        process.kill()
        await asyncio.wait_for(process.wait(), 5)
        self.assertEqual((await client.post(STATUS, headers=HEADERS, json=body)).status, 503)
        await asyncio.wait_for(reader._transition, 5)
        self.assertFalse(fail.exists())
        self.assertEqual((await client.post(STATUS, headers=HEADERS, json=body)).status, 200)
        self.assertEqual(self.store.count_pending_requests(), 1)

    async def test_a_closed_channel_withholds_a_receipt_already_read_by_the_companion(self) -> None:
        await self.submit()
        lookup = StdioLineProcess.request_until
        station = self.config.station_path
        original = station.read_text(encoding="utf-8")

        async def close_before_delivery(process, line, deadline):
            answer = await lookup(process, line, deadline)
            self.assertIsInstance(answer, bytes)
            station.write_text(original.replace('id = "main"', 'id = "main"\nenabled = false'), encoding="utf-8")
            return answer

        body = {"channel": "main", "submission_ids": [SUBMISSION]}
        try:
            with patch.object(StdioLineProcess, "request_until", close_before_delivery):
                refused = await self.receiver.post(STATUS, headers=HEADERS, json=body)
            self.assertEqual(refused.status, 400)
            self.assertEqual(set(await refused.json()), {"error"})
            self.assertFalse(self.config.station.channel("main").enabled)
        finally:
            station.write_text(original, encoding="utf-8")
        self.assertEqual((await self.read(SUBMISSION))[0]["state"], "received")

    async def test_a_failed_read_neither_replays_the_post_nor_echoes_the_private_reply(self) -> None:
        await self.submit()
        body = {"channel": "main", "submission_ids": [SUBMISSION]}
        before = self.store.db.execute("PRAGMA data_version").fetchone()[0]
        for answer in (ExchangeFailure.EXITED, b'{"unavailable":true}\n', b'{"unavailable":"private"}\n',
                       b'{"ok":{"channel":"main","items":[]}}\n',
                       b'{"ok":{"channel":"cinema","items":[null]}}\n',
                       b'{"ok":null,"ok":{"channel":"main","items":[null]}}\n'):
            with self.subTest(answer=answer), patch.object(StdioLineProcess, "request_until", return_value=answer) as read:
                failed = await self.receiver.post(STATUS, headers=HEADERS, json=body)
                read.assert_awaited_once()
                self.assertEqual(failed.status, 503)
                self.assertEqual(await failed.json(), {"error": "Request status unavailable"})
        self.assertEqual((await self.read(SUBMISSION))[0]["state"], "received")
        self.assertEqual(self.store.count_pending_requests(), 1)
        self.assertEqual(self.store.db.execute("PRAGMA data_version").fetchone()[0], before)

    async def test_only_the_original_browser_can_follow_the_receipt(self) -> None:
        missing = "e" * 32
        self.assertEqual(await self.read(missing), [None])
        self.assertEqual(self.store.count_pending_requests(), 0)
        request = await self.submit()
        self.assertEqual(await self.read(SUBMISSION, channel="cinema"), [None])
        self.assertEqual(await self.read(request[:32]), [None])
        self.assertEqual(await self.read(missing, SUBMISSION), [None, {
            "query": QUERY, "created_at": self.at, "state": "received", "kind": None,
            "started_at": None, "ended_at": None, "replay": None,
        }])
        data = {"channel": "main", "submission_ids": [SUBMISSION]}
        for headers in (ADDRESS, {**ADDRESS, "Origin": "https://elsewhere.example"}):
            response = await self.receiver.post(STATUS, headers=headers, json=data)
            self.assertEqual(response.status, 403)
        refused = await self.receiver.post(STATUS, headers=HEADERS, json={**data, "submission_ids": [request]})
        self.assertEqual(refused.status, 400)
        self.assertNotIn(request, await refused.text())
        self.assertEqual((await self.receiver.get(STATUS, headers=ADDRESS)).status, 405)
        self.assertEqual(await self.submit(), request)
        self.assertEqual(self.store.count_pending_requests(), 1)

    async def test_queued_start_and_finish_lead_to_the_exact_public_line(self) -> None:
        first = await self.submit()
        other = "f" * 32
        await self.submit(other)
        line = self.answer(first)
        pending = {"query": QUERY, "created_at": self.at, "state": "received", "kind": None,
                   "started_at": None, "ended_at": None, "replay": None}
        queued = {**pending, "state": "queued", "kind": "voice"}
        self.assertEqual(await self.read(SUBMISSION, other), [queued, pending])
        self.at += 4
        self.store.start_segment(line, self.at)
        live = {**queued, "state": "playing", "started_at": self.at}
        self.assertEqual(await self.read(other, SUBMISSION), [pending, live])
        self.at += 5
        self.store.finish_segment(line, now=self.at)
        finished = {**live, "state": "finished", "ended_at": self.at}
        link = {"programme_id": PROGRAMME, "segment_id": line}
        self.assertEqual(await self.read(SUBMISSION), [{**finished, "replay": link}])
        page = await self.receiver.get(f"/replays/{PROGRAMME}?ch=main", headers=ADDRESS)
        self.assertEqual(page.status, 200)
        item, = (await page.json())["items"]
        self.assertEqual(item["id"], line)
        self.assertEqual(await (await self.receiver.get(item["audio_url"], headers=ADDRESS)).read(), RECORDING)
        # Retraction after the lookup must also close the saved playback URL.
        self.store.db.execute("UPDATE segments SET text=NULL WHERE id=?", (line,))
        self.assertEqual(await self.read(SUBMISSION), [finished])
        self.assertEqual((await self.receiver.get(item["audio_url"], headers=ADDRESS)).status, 404)

    async def test_a_cut_short_reply_does_not_offer_a_replay(self) -> None:
        line = self.answer(await self.submit())
        start = self.at
        self.store.start_segment(line, self.at, until=self.at + 2)
        self.at += 2
        self.store.finish_segment(line, now=self.at)
        self.assertEqual(await self.read(SUBMISSION), [{
            "query": QUERY, "created_at": start, "state": "interrupted", "kind": "voice",
            "started_at": start, "ended_at": self.at, "replay": None,
        }])

    async def test_replay_needs_both_the_recording_and_the_publication_window(self) -> None:
        line = self.answer(await self.submit())
        self.store.start_segment(line, self.at)
        self.at += 5
        self.store.finish_segment(line, now=self.at)
        entry, = await self.read(SUBMISSION)
        assert entry is not None
        self.assertIsNotNone(entry["replay"])
        (self.store.audio_dir / SOUND).write_bytes(b"")
        self.assertEqual(await self.read(SUBMISSION), [{**entry, "replay": None}])
        (self.store.audio_dir / SOUND).write_bytes(RECORDING)
        self.at += self.store.AUDIO_RETENTION_SECONDS
        self.assertEqual(await self.read(SUBMISSION), [{**entry, "replay": None}])


if __name__ == "__main__":
    unittest.main()
