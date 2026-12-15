"""A reading block makes way for one song (RFC #59600 PR 3b).

Once the finished pieces of a block reach `reading_block_seconds`, or a book
ends, the station introduces one song a presenter played on the channel this
week and plays it. Then the book goes on with its resume line.
"""
from __future__ import annotations

import asyncio
from collections.abc import Callable
import hashlib
from pathlib import Path
import sys
import unittest
from unittest.mock import patch

TESTS_DIR = Path(__file__).resolve().parent
ADDONS_DIR = TESTS_DIR.parent
RADIO_DIR = ADDONS_DIR / "radio"
for p in (str(TESTS_DIR), str(RADIO_DIR), str(ADDONS_DIR)):
    if p not in sys.path:
        sys.path.insert(0, p)

from models import ControlCommand, FillSource, SegmentKind, SegmentStatus, TrackSource  # noqa: E402
from reading_clock import BlockBody, ReadingEnd, block_closed  # noqa: E402
from readings import Readings, load_readings_document  # noqa: E402
from station_breaks import Rotation, StationBreaks, StationClip  # noqa: E402
from test_radio_reading_clock import body, book, present  # noqa: E402
from test_radio_reading_slot import FakeVoice, Station, kst  # noqa: E402
from voice import _atomic_write_mp3  # noqa: E402

YEAR = 2026
DAY = 15
BLOCK = 180
INTRO = 8.0
FINISHED = ReadingEnd.FINISHED


def plays(*played) -> tuple[BlockBody, ...]:
    return tuple(BlockBody(p, 60.0) for p in played)


class BlockClosedTest(unittest.TestCase):
    def test_finished_pieces_close_the_block_at_its_length(self):
        b = book("unsu", "A", "B", "C", "D")
        # A cut piece counts once, when it finishes.
        self.assertFalse(block_closed((b,), plays(body(b, 0, FINISHED), body(b, 1, ReadingEnd.CUT),
                                                  body(b, 1, FINISHED)), BLOCK))
        self.assertTrue(block_closed((b,), plays(body(b, 0, FINISHED), body(b, 1, FINISHED),
                                                 body(b, 2, FINISHED)), BLOCK))

    def test_the_last_piece_of_a_book_closes_the_block(self):
        b = book("unsu", "A", "B")
        self.assertTrue(block_closed((b,), plays(body(b, 1, FINISHED)), 900))
        self.assertFalse(block_closed((b,), plays(body(b, 1, ReadingEnd.CUT)), 900))
        self.assertFalse(block_closed((b,), (), 900))


class SongVoice:
    ffmpeg = None

    def __init__(self, audio_dir: Path):
        self.voice = FakeVoice(audio_dir)
        self.fail = False
        self.calls: list[str] = []

    async def synthesize(self, speaker: str, text: str, *, key: str, language: str = "ko",
                         eligible: Callable[[], bool] | None = None) -> tuple[str | None, float]:
        self.calls.append(text)
        if self.fail or (eligible is not None and not eligible()):
            return None, 0.0
        name, _ = await self.voice.synthesize(speaker, text, key=key, language=language)
        return name, INTRO


class ReadingSongAirTest(unittest.IsolatedAsyncioTestCase):
    async def asyncSetUp(self):
        await self.open(kst(DAY, 0))

    async def open(self, now: float):
        self.station = Station(self, "reading", now)
        path = self.station.data_dir / "station.toml"
        path.write_text(path.read_text().replace("[station]\n", f"[station]\nreading_block_seconds = {BLOCK}\n", 1))
        self.assertEqual(self.station.config.station.reading_block_seconds, BLOCK)
        self.voice = SongVoice(self.station.store.audio_dir)
        self.station.air.voice = self.voice
        self.measurements: dict[str, float] = {}
        (self.station.data_dir / "readings").mkdir(mode=0o700)
        self.station.air.readings = self.library(
            ("unsu", [("A", 60), ("B", 70), ("C", 50), ("D", 60), ("E", 60), ("F", 60)]))

    def recording(self, text: str, seconds: float) -> dict:
        data = b"ID3" + text.encode()
        digest = hashlib.sha256(data).hexdigest()
        _atomic_write_mp3(self.station.data_dir / "readings" / f"{digest}.mp3", data)
        self.measurements[f"reading-{digest}.mp3"] = float(seconds)
        return {"sha256": digest, "seconds": seconds, "text": text}

    def library(self, *books: tuple[str, list[tuple[str, float]]]) -> Readings:
        rows = [{
            "id": book_id, "title": book_id.title(), "author": "Hyeon Jin-geon", "author_died": 1943,
            "source_url": "https://ko.wikisource.org/wiki/example", "translation": None,
            "intro": self.recording(f"{book_id} intro", 5), "resume": self.recording(f"{book_id} resume", 4),
            "pieces": [self.recording(text, seconds) for text, seconds in pieces],
        } for book_id, pieces in books]
        return load_readings_document({"version": 1, "books": rows}, self.station.data_dir,
                                      self.station.store.audio_dir, year=YEAR, measurements=self.measurements)

    def aired(self, track_id: str, at: float, *, seconds: int = 200, speaker: str = "host-a",
              fill: FillSource | None = None, channel: str = "main",
              status: SegmentStatus = SegmentStatus.FINISHED, title: str | None = None):
        """A song that aired before the reading: by a presenter unless `speaker` says otherwise."""
        store = self.station.store
        if store.get_track(track_id) is None:
            store.upsert_track(track_id=track_id, source=TrackSource.YOUTUBE, artist="Kim",
                               title=title or f"Song {track_id[-1]}", seconds=seconds, now=at)
        seg = store.enqueue_segment(channel=channel, kind=SegmentKind.TRACK, duration=float(seconds),
                                    speaker=speaker, speaker_name=speaker, title=track_id, track_id=track_id,
                                    programme_key="earlier", now=at)
        present(store.start_segment(seg["id"], at, fill=fill))
        store.finish_segment(seg["id"], status, at + seconds)

    def fills(self, seg: dict) -> tuple[int, int]:
        row = self.station.store.db.execute("SELECT station_fill, standby_fill FROM segments WHERE id = ?",
                                            (seg["id"],)).fetchone()
        return row["station_fill"], row["standby_fill"]

    async def at(self, ts: float) -> dict | None:
        self.station.clock.now = ts
        await self.station.air.tick()
        # Let the introduction record off air, as it does between ticks.
        for _ in range(10):
            await asyncio.sleep(0)
        return self.station.store.current_segment("main")

    async def next(self) -> dict:
        return present(await self.at(present(self.station.store.current_segment("main"))["ends_at"]))

    async def song_break(self) -> str:
        """The next two segments are a song's introduction and that song. Returns the song."""
        intro, song = await self.next(), await self.next()
        self.assertTrue(present(intro["text"]).startswith("책을 잠시 덮고"), intro["text"])
        self.assertEqual(song["kind"], SegmentKind.TRACK)
        return present(song["track_id"])

    async def read_block(self, start: float) -> list[str]:
        """The block's opening and pieces A, B and C: 180 seconds of finished pieces."""
        aired = [present(await self.at(start))["text"]]
        for _ in range(3):
            aired.append((await self.next())["text"])
        return aired

    async def test_after_a_block_the_station_introduces_a_presenters_song_and_reads_on(self):
        self.aired("songaaaaaa1", kst(DAY - 1, 19), title="Night Song")
        self.assertEqual(await self.read_block(kst(DAY, 0)), ["unsu intro", "A", "B", "C"])
        intro = await self.next()
        self.assertEqual((intro["kind"], intro["speaker"], self.fills(intro)), (SegmentKind.SPOT, "station", (1, 0)))
        self.assertEqual(intro["text"], "책을 잠시 덮고 노래 한 곡 듣겠습니다. Kim의 Night Song.")
        self.assertEqual(intro["duration"], INTRO)
        song = await self.next()
        self.assertEqual((song["kind"], song["track_id"], song["speaker"], self.fills(song)),
                         (SegmentKind.TRACK, "songaaaaaa1", "station", (0, 1)))
        self.assertEqual(len(self.voice.calls), 1)
        self.assertEqual([(await self.next())["text"] for _ in range(2)], ["unsu resume", "D"])

    async def test_only_a_song_a_presenter_finished_here_this_week_is_chosen(self):
        self.aired("songaaaaaa1", kst(DAY - 1, 19), speaker="station", fill=FillSource.STANDBY)  # Auto DJ
        self.aired("songaaaaaa2", kst(DAY - 8, 19))  # older than a week
        self.aired("songaaaaaa3", kst(DAY - 1, 19), channel="lounge", speaker="host-b")
        self.aired("songaaaaaa4", kst(DAY - 1, 20), status=SegmentStatus.SKIPPED)
        await self.read_block(kst(DAY, 0))
        self.assertEqual((await self.next())["text"], "D")
        self.assertEqual(self.voice.calls, [])

    async def test_the_song_aired_least_recently_comes_first(self):
        self.aired("songaaaaaa1", kst(DAY - 3, 19))
        self.aired("songaaaaaa2", kst(DAY - 2, 19))
        # Song 1 aired again yesterday, so song 2 waits less long.
        self.aired("songaaaaaa1", kst(DAY - 1, 19), speaker="station", fill=FillSource.STANDBY)
        await self.read_block(kst(DAY, 0))
        await self.next()
        self.assertEqual((await self.next())["track_id"], "songaaaaaa2")

    async def near_the_end(self, seconds: int, *, late: float = 0.0, longer: int | None = None) -> list[dict]:
        # The block's last piece ends 185 seconds before the programme does.
        await self.open(kst(DAY, 2) - 370)
        if longer is not None:
            self.aired("songaaaaaa0", kst(DAY - 3, 19), seconds=longer)
        self.aired("songaaaaaa1", kst(DAY - 1, 19), seconds=seconds)
        await self.read_block(kst(DAY, 2) - 370)
        intro = await self.next()
        return [intro, present(await self.at(intro["ends_at"] + late))]

    async def test_a_song_airs_only_if_it_and_its_introduction_fit_before_the_programme_ends(self):
        intro, song = await self.near_the_end(177)
        self.assertEqual((intro["kind"], song["kind"]), (SegmentKind.SPOT, SegmentKind.TRACK))
        self.assertEqual(song["ends_at"], kst(DAY, 2))

    async def test_a_song_too_long_for_the_time_left_gives_way_to_one_that_fits(self):
        # Song 0 has waited longer, but 300 seconds do not fit before the programme ends.
        _, song = await self.near_the_end(177, longer=300)
        self.assertEqual(song["track_id"], "songaaaaaa1")
        self.assertEqual(len(self.voice.calls), 1)

    async def test_a_song_its_measured_introduction_leaves_no_room_for_gives_way(self):
        # 183 seconds fit alone; with the 8-second introduction they do not, and 170 do.
        intro, song = await self.near_the_end(170, longer=183)
        self.assertEqual((intro["kind"], song["track_id"]), (SegmentKind.SPOT, "songaaaaaa1"))
        self.assertEqual(len(self.voice.calls), 2)

    async def test_a_boundary_reached_too_late_for_the_introduction_and_song_reads_on(self):
        await self.open(kst(DAY, 2) - 370)
        self.aired("songaaaaaa1", kst(DAY - 1, 19), seconds=177)
        await self.read_block(kst(DAY, 2) - 370)
        air, st = self.station.air, self.station.config.station
        c = present(self.station.store.current_segment("main"))
        # The introduction was ready: receivers were told it comes at C's end.
        self.assertIsNotNone(air.next_station_voice(st.channel("main"), st, c["ends_at"] - 5, present(
            await self.at(c["ends_at"] - 5))))
        # Five seconds late, 8 + 177 seconds no longer fit before the programme ends.
        late = present(await self.at(c["ends_at"] + 5))
        self.assertEqual(late["text"], "D")

    async def test_a_late_tick_after_the_introduction_still_plays_its_song(self):
        _, song = await self.near_the_end(177, late=0.5)
        self.assertEqual((song["kind"], song["ends_at"]), (SegmentKind.TRACK, kst(DAY, 2)))

    async def test_a_song_that_leaves_no_room_for_its_introduction_is_passed(self):
        following, _ = await self.near_the_end(183)
        self.assertEqual(following["text"], "D")

    async def test_a_failed_introduction_reads_on_and_the_next_block_tries_again(self):
        self.aired("songaaaaaa1", kst(DAY - 1, 19))
        self.voice.fail = True
        await self.read_block(kst(DAY, 0))
        self.voice.fail = False
        # The next block counts from D: D, E and F make 180 seconds.
        self.assertEqual([(await self.next())["text"] for _ in range(3)], ["D", "E", "F"])
        self.assertEqual(await self.song_break(), "songaaaaaa1")
        self.assertEqual(len(self.voice.calls), 2)

    async def test_one_play_per_day_keeps_the_next_block_from_repeating_the_song(self):
        path = self.station.data_dir / "station.toml"
        path.write_text(path.read_text().replace("[station]\n", "[station]\none_play_per_day = true\n", 1))
        self.assertTrue(self.station.config.station.one_play_per_day)
        self.aired("songaaaaaa1", kst(DAY - 1, 19))
        await self.read_block(kst(DAY, 0))
        self.assertEqual([(await self.next())["kind"] for _ in range(2)], [SegmentKind.SPOT, SegmentKind.TRACK])
        # D, E and F close the second block, and the only song has aired today.
        self.assertEqual([(await self.next())["text"] for _ in range(5)], ["unsu resume", "D", "E", "F", "unsu intro"])

    async def test_a_song_a_script_reserves_after_it_was_chosen_is_not_introduced(self):
        self.aired("songaaaaaa1", kst(DAY - 1, 19))
        await self.read_block(kst(DAY, 0))
        self.assertEqual(len(self.voice.calls), 1)
        with patch.object(self.station.air.scripts, "reserved_tracks", return_value={"songaaaaaa1"}):
            self.assertEqual((await self.next())["text"], "D")

    async def test_a_reservation_made_during_the_introduction_does_not_take_its_song_back(self):
        self.aired("songaaaaaa1", kst(DAY - 1, 19))
        await self.read_block(kst(DAY, 0))
        intro = await self.next()
        self.assertTrue(present(intro["text"]).startswith("책을 잠시 덮고"))
        with patch.object(self.station.air.scripts, "reserved_tracks", return_value={"songaaaaaa1"}):
            self.assertEqual((await self.next())["track_id"], "songaaaaaa1")

    async def test_a_closing_piece_read_again_chooses_its_song_afresh(self):
        self.aired("songaaaaaa1", kst(DAY - 1, 19))
        self.voice.fail = True
        c = (await self.read_block(kst(DAY, 0)), present(self.station.store.current_segment("main")))[1]
        air = self.station.air
        await air.control(actor=None, command=ControlCommand.PAUSE, channel="main", now=c["started_at"] + 10)
        self.voice.fail = False
        await air.control(actor=None, command=ControlCommand.RESUME, channel="main", now=c["started_at"] + 20)
        again = present(await self.at(c["started_at"] + 20))
        self.assertEqual((again["text"], again["id"] != c["id"]), ("C", True))
        self.assertEqual(await self.song_break(), "songaaaaaa1")

    async def test_receivers_buffer_the_introduction_under_the_id_it_airs_with(self):
        self.aired("songaaaaaa1", kst(DAY - 1, 19))
        await self.read_block(kst(DAY, 0))
        air, st = self.station.air, self.station.config.station
        c = present(self.station.store.current_segment("main"))
        # Receivers are told only within the lookahead window, as for a reading piece.
        self.assertIsNone(air.next_station_voice(st.channel("main"), st, c["ends_at"] - 30,
                                                 present(await self.at(c["ends_at"] - 30))))
        closing = present(await self.at(c["ends_at"] - 5))
        hint = present(air.next_station_voice(st.channel("main"), st, self.station.clock.now, closing))
        intro = await self.next()
        self.assertEqual(hint, (intro["id"], intro["audio_file"]))

    async def test_an_hourly_ad_due_at_the_boundary_airs_first_and_takes_the_hint(self):
        clips = [StationClip("Station ID", "Station ID", "station-id.mp3", 9, None),
                 StationClip("Our music", "Station original", "station-music.mp3", 34, 5, Rotation("original")),
                 StationClip("Sponsor", "Sponsor message", "station-ad.mp3", 12, None,
                             Rotation("ad", start=kst(DAY, 0), end=kst(DAY, 23), minute=4))]
        for clip in clips:
            (self.station.store.audio_dir / clip.filename).write_bytes(b"ID3" + clip.filename.encode())
        self.station.air.breaks = StationBreaks(self.station.store.audio_dir, clips)
        self.aired("songaaaaaa1", kst(DAY - 1, 19))
        # From 00:00:55 the block's last piece, C, ends at 00:04:00: the ad's minute.
        await self.read_block(kst(DAY, 0) + 55)
        air, st = self.station.air, self.station.config.station
        closing = present(await self.at(kst(DAY, 0, 4) - 5))
        hint = present(air.next_station_voice(st.channel("main"), st, self.station.clock.now, closing))
        spot = await self.next()
        self.assertEqual((spot["title"], hint), ("Sponsor", (spot["id"], spot["audio_file"])))
        self.assertEqual(await self.song_break(), "songaaaaaa1")

    async def test_a_paused_introduction_does_not_lead_into_its_song(self):
        self.aired("songaaaaaa1", kst(DAY - 1, 19))
        await self.read_block(kst(DAY, 0))
        intro = await self.next()
        air = self.station.air
        await air.control(actor=None, command=ControlCommand.PAUSE, channel="main", now=intro["started_at"] + 2)
        await air.control(actor=None, command=ControlCommand.RESUME, channel="main", now=intro["started_at"] + 4)
        self.assertEqual(present(self.station.store.current_segment("main"))["text"], "unsu resume")
        # The next block counts from the introduction, so D does not close it.
        self.assertEqual([(await self.next())["text"] for _ in range(2)], ["D", "E"])


if __name__ == "__main__":
    unittest.main()
