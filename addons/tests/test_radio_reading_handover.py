"""The presenter after a reading slot hears how it ended (RFC #59600 PR 3c).

The 02:00 presenter's handover names the book the reading slot ended on and
its last song. The presenter who signed off before the reading is not named,
also when empty hours separate the reading slot from the next presenter.
"""
from __future__ import annotations

import hashlib
import json
from pathlib import Path
import sys
import unittest

TESTS_DIR = Path(__file__).resolve().parent
ADDONS_DIR = TESTS_DIR.parent
RADIO_DIR = ADDONS_DIR / "radio"
for p in (str(TESTS_DIR), str(RADIO_DIR), str(ADDONS_DIR)):
    if p not in sys.path:
        sys.path.insert(0, p)

from models import SegmentKind, SegmentStatus, SignalKind  # noqa: E402
from readings import load_readings_document  # noqa: E402
from test_radio_reading_clock import DAY, YEAR, present  # noqa: E402
from test_radio_reading_slot import HOSTED_DAY, Station, kst  # noqa: E402
from voice import _atomic_write_mp3  # noqa: E402

LATE_TALK = """
[[channels.shows]]
index = 2
start_hour = 2
end_hour = 4
title = "Late Talk"
host = "host-a"
"""
AFTER_AN_EMPTY_HOUR = LATE_TALK.replace("start_hour = 2\nend_hour = 4", "start_hour = 3\nend_hour = 5")


class ReadingHandoverTest(unittest.IsolatedAsyncioTestCase):
    async def asyncSetUp(self):
        self.station = Station(self, "reading", kst(DAY, 0))
        self.schedule(LATE_TALK)
        (self.station.data_dir / "readings").mkdir(mode=0o700)
        self.measurements: dict[str, float] = {}
        self.station.air.readings = load_readings_document({"version": 2, "books": [{
            "id": book_id, "title": book_id.title(), "author": "Hyeon Jin-geon", "author_died": 1943,
            "source_url": "https://ko.wikisource.org/wiki/example", "translation": None,
            # A one-second introduction and a four-second opening line: a book opens in five seconds.
            "intro": self.recording(f"{book_id} intro", 1), "resume": self.recording(f"{book_id} resume", 4),
            "pieces": [self.recording(piece, seconds)],
            "chapters": [{"start": 0, "opening": self.recording(f"{book_id} chapter", 4)}],
        } for book_id, piece, seconds in (("unsu", "A", 60), ("kaeul", "B", 70))]},
            self.station.data_dir, self.station.store.audio_dir, year=YEAR, measurements=self.measurements)

    def schedule(self, late_talk: str):
        path = self.station.data_dir / "station.toml"
        path.write_text(path.read_text().replace(HOSTED_DAY, late_talk + HOSTED_DAY, 1))
        self.assertEqual([s.title for s in self.station.main().shows if s.start_hour in (2, 3)], ["Late Talk"])

    def recording(self, text: str, seconds: float) -> dict:
        data = b"ID3" + text.encode()
        digest = hashlib.sha256(data).hexdigest()
        _atomic_write_mp3(self.station.data_dir / "readings" / f"{digest}.mp3", data)
        self.measurements[f"reading-{digest}.mp3"] = float(seconds)
        return {"sha256": digest, "seconds": seconds, "text": text}

    async def at(self, ts: float) -> dict | None:
        self.station.clock.now = ts
        await self.station.air.tick()
        return self.station.store.current_segment("main")

    def aired(self, kind: SegmentKind, at: float, *, speaker: str, title: str | None = None,
              text: str | None = None):
        store = self.station.store
        seg = store.enqueue_segment(kind=kind, duration=30.0, speaker=speaker, speaker_name=speaker,
                                    text=text, title=title, audio_file=f"{speaker}-{at}.mp3", now=at)
        store.start_segment(seg["id"], at)
        store.finish_segment(seg["id"], now=at + 30)

    def evening(self):
        """The presenter before midnight signs off and plays a song."""
        self.aired(SegmentKind.VOICE, kst(DAY - 1, 19, 50), speaker="host-b", text="Good night from the evening")
        self.aired(SegmentKind.TRACK, kst(DAY - 1, 19, 55), speaker="host-b", title="Old Band - Dusk")
        evening = self.station.store.previous_show_handover("main", kst(DAY, 0))
        self.assertEqual((present(evening)["previous_host"], present(evening)["last_track"]),
                         ("host-b", "Old Band - Dusk"))

    async def status_handover(self) -> dict | None:
        status = await self.station.keeper("host-a", "radio_status", {"channel": "main"})
        return status["structuredContent"]["channel"]["active_shift"]["previous_show_handover"]

    async def shift_start(self, hour: int = 2) -> dict | None:
        await self.at(kst(DAY, hour, 1))
        starts = self.station.signals(SignalKind.SHIFT_START)
        self.assertEqual(len(starts), 1)
        handover = json.loads(starts[0]["payload_json"])["previous_show_handover"]
        self.assertEqual(await self.status_handover(),
                         handover if handover is None else {**handover, "panel_recap": None})
        return handover

    async def read_two_books(self):
        aired = [await self.at(kst(DAY, 0) + offset) for offset in (0, 1, 5, 65, 66, 70)]
        self.assertEqual([seg and seg["text"] for seg in aired],
                         ["unsu intro", "unsu chapter", "A", "kaeul intro", "kaeul chapter", "B"])
        self.station.air.readings = None
        self.assertIsNone(await self.at(kst(DAY, 0, 30)))

    async def test_the_presenter_after_a_reading_slot_hears_its_last_book_and_song(self):
        self.evening()
        # The list is taken off air after B; the slot's last song airs at 01:00.
        await self.read_two_books()
        self.aired(SegmentKind.TRACK, kst(DAY, 1), speaker="station", title="Kim - Night Song")
        handover = await self.shift_start()
        self.assertEqual(handover, {
            "previous_host": None, "previous_host_name": None, "closing_words": None,
            "last_reading": "Kaeul — Hyeon Jin-geon", "last_track": "Kim - Night Song",
        })
        # The presenter's own first song does not rewrite what the reading slot handed over.
        self.aired(SegmentKind.TRACK, kst(DAY, 2, 5), speaker="host-a", title="Lee - First Light")
        self.station.clock.now = kst(DAY, 2, 40)
        self.assertEqual(await self.status_handover(), {**present(handover), "panel_recap": None})

    async def test_an_empty_hour_after_the_reading_slot_still_hands_over_the_reading(self):
        path = self.station.data_dir / "station.toml"
        path.write_text(path.read_text().replace(LATE_TALK, AFTER_AN_EMPTY_HOUR, 1))
        self.assertEqual([s.start_hour for s in self.station.main().shows if s.title == "Late Talk"], [3])
        self.evening()
        await self.read_two_books()
        self.aired(SegmentKind.TRACK, kst(DAY, 2, 30), speaker="station", title="Park - Empty Hour")
        self.assertEqual(await self.shift_start(3), {
            "previous_host": None, "previous_host_name": None, "closing_words": None,
            "last_reading": "Kaeul — Hyeon Jin-geon", "last_track": "Park - Empty Hour",
        })

    async def test_handover_counts_a_song_heard_before_skip_but_not_an_immediate_skip(self):
        store = self.station.store
        for at, title, played in ((kst(DAY, 1), "Heard", 20), (kst(DAY, 1, 30), "Not heard", 0)):
            seg = store.enqueue_segment(kind=SegmentKind.TRACK, duration=30, speaker="station", title=title, now=at)
            store.start_segment(seg["id"], at)
            store.finish_segment(seg["id"], SegmentStatus.SKIPPED, at + played)
        self.assertEqual(present(await self.shift_start())["last_track"], "Heard")

    async def test_a_clock_rollback_keeps_the_station_excerpt_that_followed_a_song(self):
        store = self.station.store
        at = kst(DAY, 1, 37)
        self.aired(SegmentKind.TRACK, at, speaker="station", title="First song")
        earlier = kst(DAY, 1, 25)
        spot = store.enqueue_segment(kind=SegmentKind.SPOT, duration=30, speaker="station",
                                     title="Final excerpt", now=earlier)
        store.start_segment(spot["id"], earlier)
        store.record_interlude(spot["id"], earlier + 5)
        store.finish_segment(spot["id"], now=earlier + 30)
        self.assertEqual(present(await self.shift_start())["last_track"], "Final excerpt")

    async def test_a_reading_slot_that_read_nothing_tonight_hands_over_nothing(self):
        self.assertEqual([(await self.at(kst(DAY - 1, 0) + offset) or {}).get("text") for offset in (0, 1, 5)],
                         ["unsu intro", "unsu chapter", "A"])
        self.station.air.readings = None
        self.assertIsNone(await self.at(kst(DAY - 1, 0, 30)))
        self.evening()
        self.station.air.readings = None
        self.assertIsNone(await self.at(kst(DAY, 0)))
        self.assertIsNone(await self.shift_start())


if __name__ == "__main__":
    unittest.main()
