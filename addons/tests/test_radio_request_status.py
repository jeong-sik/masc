"""Follow a receipt through the public receiver to its actual public reply."""
from __future__ import annotations

from pathlib import Path
import sys
import unittest

sys.path.insert(0, str(Path(__file__).resolve().parent))

import test_radio_receiver_version as receiver
from models import SegmentKind, SegmentStatus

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
