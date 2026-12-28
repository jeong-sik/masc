"""Exercise the receipt -> programme -> file path during a public retraction."""
from __future__ import annotations

import sqlite3
import sys
import unittest
from contextlib import closing
from pathlib import Path
from unittest.mock import patch

sys.path.insert(0, str(Path.cwd() / "addons" / "tests"))
sys.path.insert(0, str(Path.cwd() / "addons" / "radio"))

from models import SegmentKind
from test_radio_song_notes import SongNotesPageTests


class Withdrawal(SongNotesPageTests):
    async def test_the_receipt_never_loads_a_withdrawn_line(self) -> None:
        self.keep()  # Fake metadata service and cover bytes from the fixture.
        program_id = "a" * 64
        proof = "9" * 32
        headers = {"Origin": str(self.client.make_url("/").origin())}
        payload = {"channel": "main", "submission_id": proof, "listener": "Test",
                   "query": "Short trip", "note": "Private test message"}
        response = await self.client.post("/request", headers=headers, json=payload)
        self.assertEqual(response.status, 201)
        request_id = (await response.json())["request_id"]
        target_text = "The withdrawn answer"
        filename = "answer_001.mp3"
        answer = self.store.enqueue_segment(
            channel="main", kind=SegmentKind.VOICE, duration=5.0, speaker="host-a",
            speaker_name="Host Alpha", text=target_text, audio_file=filename,
            programme_key=program_id, now=self.now,
        )
        (self.store.audio_dir / filename).write_bytes(b"ID3" + bytes(64))
        self.store.attach_listener_request(request_id, answer)
        segment = answer["id"]
        self.store.start_segment(segment, self.now)
        self.now += 5
        self.store.finish_segment(segment, now=self.now)
        self.now += 1
        song = self.aired(SegmentKind.TRACK, self.now)
        self.now += 6
        remaining = self.aired(SegmentKind.VOICE, self.now, words="Keep this public reply")
        self.now += 6

        async def receipt() -> dict[str, object]:
            result = await self.client.post("/request/status", headers=headers, json={
                "channel": "main", "submission_ids": [proof],
            })
            self.assertEqual(result.status, 200)
            row, = (await result.json())["items"]
            self.assertEqual(row["state"], "finished")
            return row

        self.assertEqual((await receipt())["replay"], {"programme_id":program_id,"segment_id":segment})
        address = f"/replays/{program_id}?ch=main"
        audio = f"/replays/voice/{segment}.mp3"
        initial = await self.client.get(address)
        self.assertEqual(initial.status, 200)
        self.assertEqual((await initial.json())["items"][0]["text"], target_text)
        self.assertEqual((await self.client.get(audio)).status, 200)
        original = self.shelf.artwork

        def retract_while_reading(which: str):
            def get_artwork(*args):
                value = original(*args)
                # A different SQLite writer commits after the initial read.
                with closing(sqlite3.connect(self.store.db_path)) as db, db:
                    db.execute("UPDATE segments SET text=NULL WHERE id=?", (which,))
                return value
            return patch.object(self.shelf, "artwork", get_artwork)

        with retract_while_reading(segment):
            during = await self.client.get(address)
        self.assertEqual(during.status, 200)
        items = (await during.json())["items"]
        original_exposed = any(item.get("text")==target_text for item in items)
        url_exposed = any(item.get("audio_url")==audio for item in items)
        self.assertIsNone((await receipt())["replay"])
        self.assertEqual((await self.client.get(audio)).status, 404)
        with retract_while_reading(remaining):
            last = await self.client.get(address)
        print(f"Receipt originally linked. Removed answer text exposed={original_exposed}, "
              f"URL exposed={url_exposed}, saved audio=404, refreshed replay=null, "
              f"last line withdrawn HTTP={last.status}", flush=True)
        self.assertFalse(original_exposed or url_exposed, "The in-flight replay kept the retracted answer")
        self.assertEqual([item["id"] for item in items], [song, remaining])
        self.assertEqual(items[1]["text"], "Keep this public reply")
        self.assertEqual(last.status, 404)
        self.assertEqual(self.store.db.execute("SELECT count(*) FROM listener_requests").fetchone()[0], 1)
        print("Only the public neighbour and its song remain. One original submission.", flush=True)


if __name__ == "__main__":
    unittest.main(verbosity=2)
