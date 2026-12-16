"""A chapter makes way for one song (RFC #59600 PR 3b, RFC #60115 §2.4).

Once the last piece of a chapter is read, the station introduces one song a
presenter played on the channel this week and plays it. Then the book goes on
with the next chapter's opening line.
"""
from __future__ import annotations

import asyncio
from dataclasses import replace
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
from reading_clock import ReadingEnd, ReadingPlay, ReadingRole, chapter_end  # noqa: E402
from readings import Book, Readings, load_readings_document  # noqa: E402
from station_breaks import Rotation, StationBreaks, StationClip  # noqa: E402
from test_radio_reading_clock import body, book, present, said  # noqa: E402
from test_radio_reading_slot import FakeVoice, Station, kst  # noqa: E402
from voice import _atomic_write_mp3  # noqa: E402

YEAR = 2026
DAY = 15
# The book's six pieces A-F read in two chapters, A-C and D-F.
CHAPTERS = (0, 3)
# A one-second introduction and the first chapter's four-second opening line:
# the first chapter ends 185 seconds after it opens, as five seconds of introduction did.
INTRO = 8.0
FINISHED = ReadingEnd.FINISHED


class ChapterEndTest(unittest.TestCase):
    def ends(self, b: Book, *bodies: ReadingPlay, latest: ReadingPlay | None = None) -> bool:
        """Whether these bodies, oldest first, end a chapter."""
        newest = tuple(reversed(bodies))
        return chapter_end((b,), newest, latest or (newest[0] if newest else None)) is not None

    def test_the_last_piece_of_a_chapter_ends_it(self):
        b = book("unsu", "A", "B", "C", "D", starts=(0, 2))
        self.assertFalse(self.ends(b, body(b, 0, FINISHED)))
        self.assertTrue(self.ends(b, body(b, 0, FINISHED), body(b, 1, FINISHED)))
        self.assertFalse(self.ends(b, body(b, 0, FINISHED), body(b, 1, ReadingEnd.CUT)))
        self.assertTrue(self.ends(b, body(b, 1, ReadingEnd.CUT), body(b, 1, ReadingEnd.SKIPPED)))
        # However long the chapter, its middle does not end it.
        long = book("long", "A", "B", "C", seconds=3600)
        self.assertFalse(self.ends(long, body(long, 0, FINISHED), body(long, 1, FINISHED)))

    def test_the_last_piece_of_a_book_ends_its_last_chapter(self):
        b = book("unsu", "A", "B")
        self.assertTrue(self.ends(b, body(b, 1, FINISHED)))
        self.assertFalse(self.ends(b))

    def test_a_chapters_last_piece_passed_after_failing_twice_ends_it(self):
        b = book("unsu", "A", "B", "C", starts=(0, 2))
        failed = body(b, 1, ReadingEnd.FAILED)
        self.assertFalse(self.ends(b, body(b, 0, FINISHED), failed))
        self.assertTrue(self.ends(b, failed, failed))
        # Two failures of different pieces pass neither.
        self.assertFalse(self.ends(b, body(b, 0, ReadingEnd.FAILED), failed))

    def test_a_piece_of_another_edition_does_not_end_a_chapter(self):
        b = book("unsu", "A", "B", "C", starts=(0, 2))
        self.assertFalse(self.ends(b, body(b, 1, FINISHED, ed="old")))

    def test_the_next_chapters_opening_line_closes_the_break(self):
        b = book("unsu", "A", "B", "C", starts=(0, 2))
        last, opening = body(b, 1, FINISHED), said(b, ReadingRole.CHAPTER, 2, ReadingEnd.CUT)
        self.assertNotEqual(last.segment_id, opening.segment_id)
        self.assertFalse(self.ends(b, last, latest=opening))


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


class ReadingSongCase(unittest.IsolatedAsyncioTestCase):
    """A reading programme with one book in two chapters. Shared with the chapter-break tests."""

    async def asyncSetUp(self):
        await self.open(kst(DAY, 0))

    async def open(self, now: float, night_format: str | None = "reading"):
        self.station = Station(self, night_format, now)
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
            "intro": self.recording(f"{book_id} intro", 1), "resume": self.recording(f"{book_id} resume", 4),
            "pieces": [self.recording(text, seconds) for text, seconds in pieces],
            "chapters": [{"start": start, "opening": self.recording(f"{book_id} chapter {n}", 4)}
                         for n, start in enumerate((s for s in CHAPTERS if s < len(pieces)), 1)],
        } for book_id, pieces in books]
        return load_readings_document({"version": 2, "books": rows}, self.station.data_dir,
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
        """The first chapter: the book's introduction, the chapter's opening line and pieces A, B and C."""
        aired = [present(await self.at(start))["text"]]
        for _ in range(4):
            aired.append((await self.next())["text"])
        return aired

    async def reboot(self, when: float):
        from air import AirEngine
        from models import LiveConfig
        from store import RadioStore

        station = self.station
        await station.air.shutdown()
        station.store.close()
        station.store = RadioStore(station.state_dir)
        self.addCleanup(station.store.close)
        station.config = LiveConfig(station.data_dir)
        station.clock.now = when
        air = AirEngine(station.store, station.config, self.voice, clock=station.clock)
        air.readings, air.breaks = station.air.readings, station.air.breaks
        station.air = air
        # As the worker boots: the signal is known before what was playing is judged.
        await air.music.refresh()
        air.reconcile_on_boot()
        return await self.at(when)

    def exclude_reading_video(self, video: str):
        settings = self.station.data_dir / "station.toml"
        settings.write_text(settings.read_text().replace(
            "[station]", f'[station]\nunavailable_youtube_embeds = ["{video}"]', 1,
        ))
        self.station.config.reload_strict()


class ReadingSongAirTest(ReadingSongCase):
    async def test_after_a_block_the_station_introduces_a_presenters_song_and_reads_on(self):
        self.aired("songaaaaaa1", kst(DAY - 1, 19), title="Night Song")
        self.assertEqual(await self.read_block(kst(DAY, 0)), ["unsu intro", "unsu chapter 1", "A", "B", "C"])
        intro = await self.next()
        self.assertEqual((intro["kind"], intro["speaker"], self.fills(intro)), (SegmentKind.SPOT, "station", (1, 0)))
        self.assertEqual(intro["text"], "책을 잠시 덮고 노래 한 곡 듣겠습니다. Kim의 Night Song.")
        self.assertEqual(intro["duration"], INTRO)
        song = await self.next()
        self.assertEqual((song["kind"], song["track_id"], song["speaker"], self.fills(song)),
                         (SegmentKind.TRACK, "songaaaaaa1", "station", (0, 1)))
        self.assertEqual(len(self.voice.calls), 1)
        self.assertEqual([(await self.next())["text"] for _ in range(2)], ["unsu chapter 2", "D"])

    def move_chapter(self, start: int):
        air = self.station.air
        readings = present(air.readings)
        book, = readings.books
        first, second = book.chapters
        changed = replace(book, chapters=(first, replace(second, start=start)))
        air.readings = replace(readings, books=(changed,))

    async def test_a_piece_becoming_the_last_one_while_on_air_gets_its_song(self):
        self.aired("songaaaaaa1", kst(DAY - 1, 19))
        await self.at(kst(DAY, 0))
        self.assertEqual([(await self.next())["text"] for _ in range(3)], ["unsu chapter 1", "A", "B"])
        self.move_chapter(2)
        await self.at(self.station.clock.now + 2)
        self.assertEqual(await self.song_break(), "songaaaaaa1")
        self.assertEqual([(await self.next())["text"] for _ in range(2)], ["unsu chapter 2", "C"])

    async def test_extending_a_chapter_replaces_the_intro_hint_with_the_next_body(self):
        self.aired("songaaaaaa1", kst(DAY - 1, 19))
        await self.read_block(kst(DAY, 0))
        air, st = self.station.air, self.station.config.station
        last = present(self.station.store.current_segment("main"))
        current = present(await self.at(last["ends_at"] - 5))
        self.assertIsNotNone(air.next_station_voice(st.channel("main"), st, self.station.clock.now, current))
        self.move_chapter(4)
        self.assertIsNone(air.next_station_voice(st.channel("main"), st, self.station.clock.now, current))
        current = present(await self.at(last["ends_at"] - 4))
        hint = air.next_station_voice(st.channel("main"), st, self.station.clock.now, current)
        body = await self.next()
        self.assertEqual(body["text"], "D")
        self.assertEqual(hint, (body["id"], body["audio_file"]))
        self.assertEqual(await self.song_break(), "songaaaaaa1")
        self.assertEqual([(await self.next())["text"] for _ in range(2)], ["unsu chapter 2", "E"])

    async def test_only_a_song_a_presenter_finished_here_this_week_is_chosen(self):
        self.aired("songaaaaaa1", kst(DAY - 1, 19), speaker="station", fill=FillSource.STANDBY)  # Auto DJ
        self.aired("songaaaaaa2", kst(DAY - 8, 19))  # older than a week
        self.aired("songaaaaaa3", kst(DAY - 1, 19), channel="lounge", speaker="host-b")
        self.aired("songaaaaaa4", kst(DAY - 1, 20), status=SegmentStatus.SKIPPED)
        await self.read_block(kst(DAY, 0))
        self.assertEqual((await self.next())["text"], "unsu chapter 2")
        self.assertEqual(self.voice.calls, [])

    async def test_a_presenter_track_cut_short_by_a_shift_is_not_a_finished_song(self):
        started = kst(DAY - 1, 19)
        store = self.station.store
        store.upsert_track(track_id="songaaaaaa1", source=TrackSource.YOUTUBE, artist="Kim",
                           title="Cut short", seconds=225, now=started)
        segment = store.enqueue_segment(channel="main", kind=SegmentKind.TRACK, duration=225,
                                        speaker="host-a", speaker_name="Host A", track_id="songaaaaaa1",
                                        programme_key="earlier", now=started)
        # The ordinary end-of-slot tick finishes a segment clamped to the cut.
        store.start_segment(segment["id"], started, until=started + 15)
        store.finish_segment(segment["id"], SegmentStatus.FINISHED, started + 15)
        self.aired("songaaaaaa2", kst(DAY - 1, 20))
        await self.read_block(kst(DAY, 0))
        self.assertEqual(await self.song_break(), "songaaaaaa2")

    async def test_a_song_expiring_while_the_closing_piece_airs_yields_to_a_current_song(self):
        # C airs from +135 through +185. The old performance is already
        # outside the week when its proposed introduction would air.
        self.aired("songaaaaaa1", kst(DAY - 7, 0) + 136, seconds=20)
        self.aired("songaaaaaa2", kst(DAY - 1, 19))
        await self.read_block(kst(DAY, 0))
        self.assertEqual(await self.song_break(), "songaaaaaa2")

    async def test_a_late_tick_does_not_admit_an_intro_whose_song_has_aged_out(self):
        self.aired("songaaaaaa1", kst(DAY - 7, 0) + 186, seconds=20)
        await self.read_block(kst(DAY, 0))
        self.assertEqual(len(self.voice.calls), 1)
        self.assertEqual(present(await self.at(kst(DAY, 0) + 210))["text"], "unsu chapter 2")

    async def test_a_catalog_change_before_the_introduction_does_not_air_stale_credits(self):
        self.aired("songaaaaaa1", kst(DAY - 1, 19), title="Old title")
        await self.read_block(kst(DAY, 0))
        self.station.store.upsert_track(track_id="songaaaaaa1", source=TrackSource.YOUTUBE,
                                        artist="Park", title="New title", seconds=200, now=kst(DAY, 0) + 140)
        self.assertEqual((await self.next())["text"], "unsu chapter 2")

    async def test_a_long_stall_after_the_intro_does_not_reduce_a_song_to_seven_seconds(self):
        cut = kst(DAY, 2)
        self.aired("songaaaaaa1", kst(DAY - 1, 19), seconds=177)
        await self.read_block(cut - 370)
        intro = await self.next()
        self.assertEqual(intro["ends_at"] + 177, cut)
        following = await self.at(cut - 7)
        self.assertTrue(following is None or following["kind"] != SegmentKind.TRACK)

    async def test_a_song_delayed_after_its_intro_cannot_overrun_an_hourly_spot(self):
        clips = [StationClip("Station ID", "Station ID", "station-id.mp3", 9, None),
                 StationClip("Our music", "Station original", "station-music.mp3", 34, 5, Rotation("original")),
                 StationClip("Sponsor", "Sponsor message", "station-ad.mp3", 12, None,
                             Rotation("campaign", start=kst(DAY, 0), end=kst(DAY, 23), minute=6))]
        for clip in clips:
            (self.station.store.audio_dir / clip.filename).write_bytes(b"ID3" + clip.filename.encode())
        self.station.air.breaks = StationBreaks(self.station.store.audio_dir, clips)
        self.aired("songaaaaaa1", kst(DAY - 1, 19), seconds=167)
        await self.read_block(kst(DAY, 0))
        intro = await self.next()
        self.assertEqual(intro["ends_at"] + 167, kst(DAY, 0, 6))
        following = present(await self.at(intro["ends_at"] + 7))
        self.assertNotEqual(following["kind"], SegmentKind.TRACK)
        self.assertLessEqual(following["ends_at"], kst(DAY, 0, 6))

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
        self.assertEqual(late["text"], "unsu chapter 2")

    async def test_a_late_tick_after_the_introduction_still_plays_its_song(self):
        _, song = await self.near_the_end(177, late=0.5)
        self.assertEqual((song["kind"], song["ends_at"]), (SegmentKind.TRACK, kst(DAY, 2)))

    async def test_a_whole_second_short_of_the_song_returns_to_the_book(self):
        _, following = await self.near_the_end(177, late=1)
        self.assertEqual(following["text"], "unsu chapter 2")

    async def test_a_late_tick_after_the_introduction_still_plays_a_song_that_fits(self):
        _, song = await self.near_the_end(176, late=0.5)
        self.assertEqual((song["kind"], song["ends_at"]), (SegmentKind.TRACK, kst(DAY, 2) - 0.5))

    async def test_a_song_that_leaves_no_room_for_its_introduction_is_passed(self):
        following, _ = await self.near_the_end(183)
        self.assertEqual(following["text"], "unsu chapter 2")

    async def test_a_failed_introduction_reads_on_and_the_next_block_tries_again(self):
        self.aired("songaaaaaa1", kst(DAY - 1, 19))
        self.voice.fail = True
        await self.read_block(kst(DAY, 0))
        self.voice.fail = False
        # The next block is the second chapter, D to F.
        self.assertEqual([(await self.next())["text"] for _ in range(4)], ["unsu chapter 2", "D", "E", "F"])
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
        self.assertEqual([(await self.next())["text"] for _ in range(5)], ["unsu chapter 2", "D", "E", "F", "unsu intro"])

    async def test_a_song_a_script_reserves_after_it_was_chosen_is_not_introduced(self):
        self.aired("songaaaaaa1", kst(DAY - 1, 19))
        await self.read_block(kst(DAY, 0))
        self.assertEqual(len(self.voice.calls), 1)
        with patch.object(self.station.air.scripts, "reserved_tracks", return_value={"songaaaaaa1"}):
            self.assertEqual((await self.next())["text"], "unsu chapter 2")

    async def test_regrouped_credits_with_the_same_display_label_withdraw_the_introduction(self):
        self.aired("songaaaaaa1", kst(DAY - 1, 19), title="Cho - Summer")
        await self.read_block(kst(DAY, 0))
        self.station.store.upsert_track(track_id="songaaaaaa1", source=TrackSource.YOUTUBE,
                                        artist="Kim - Cho", title="Summer", seconds=200, now=kst(DAY, 0) + 140)
        self.assertEqual((await self.next())["text"], "unsu chapter 2")

    async def test_a_restart_checks_the_spoken_credit_when_the_display_label_is_unchanged(self):
        self.aired("songaaaaaa1", kst(DAY - 1, 19), title="Cho - Summer")
        await self.read_block(kst(DAY, 0))
        intro = await self.next()
        self.assertIn("Kim의 Cho - Summer", intro["text"])
        self.station.store.upsert_track(track_id="songaaaaaa1", source=TrackSource.YOUTUBE, artist="Kim - Cho",
                                        title="Summer", seconds=200, now=intro["started_at"] + 1)
        await self.reboot(intro["started_at"] + 2)
        self.assertEqual((await self.next())["text"], "unsu chapter 2")

    async def test_an_edit_while_the_intro_airs_does_not_play_a_different_credit(self):
        self.aired("songaaaaaa1", kst(DAY - 1, 19), title="Night Song")
        await self.read_block(kst(DAY, 0))
        intro = await self.next()
        self.station.store.upsert_track(track_id="songaaaaaa1", source=TrackSource.YOUTUBE, artist="New",
                                        title="Another song", seconds=180, now=intro["started_at"] + 1)
        self.assertEqual((await self.next())["text"], "unsu chapter 2")

    def enable_song_cooldown(self):
        path = self.station.data_dir / "station.toml"
        path.write_text(path.read_text().replace("[station]\n", "[station]\nsong_cooldown_hours = 48\n", 1))
        self.station.config.reload_strict()

    async def test_reading_hands_over_a_song_heard_before_a_clock_change_restart_and_skip(self):
        self.enable_song_cooldown()
        self.aired("songaaaaaa1", kst(DAY - 3, 19), title="Night Song")
        await self.read_block(kst(DAY, 0))
        await self.next()  # station introduction
        song = await self.next()
        self.assertEqual(song["kind"], SegmentKind.TRACK)
        start = song["started_at"]
        await self.at(start + 7)
        await self.reboot(start - 15)
        air = self.station.air
        await air.control(actor=None, command=ControlCommand.SKIP, channel="main")
        handover = present(self.station.store.reading_handover("main", kst(DAY, 0), kst(DAY, 2)))
        self.assertEqual(handover["last_track"], "Kim - Night Song")
        self.assertTrue(air.scripts.played_recently("main", song["track_id"], start - 15))
        self.assertTrue(air.scripts.played_recently("main", song["track_id"], start + 48 * 3600 - 0.1))
        self.assertFalse(air.scripts.played_recently("main", song["track_id"], start + 48 * 3600))

    async def test_new_song_cooldown_during_a_reading_intro_resumes_the_book(self):
        self.aired("songaaaaaa1", kst(DAY - 1, 19))
        await self.read_block(kst(DAY, 0))
        intro = await self.next()
        self.assertTrue(present(intro["text"]).startswith("책을 잠시 덮고"))
        self.enable_song_cooldown()
        self.assertEqual((await self.next())["text"], "unsu chapter 2")
        self.assertEqual((await self.next())["text"], "D")

    async def test_restarted_reading_intro_observes_the_new_song_cooldown(self):
        self.aired("songaaaaaa1", kst(DAY - 1, 19))
        await self.read_block(kst(DAY, 0))
        intro = await self.next()
        self.enable_song_cooldown()
        self.assertEqual(present(await self.reboot(intro["started_at"] + 2))["id"], intro["id"])
        self.assertEqual((await self.next())["text"], "unsu chapter 2")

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

    async def test_a_recording_completed_after_the_boundary_cannot_overtake_a_late_tick(self):
        self.aired("songaaaaaa1", kst(DAY - 1, 19))
        release = asyncio.Event()
        record = self.voice.synthesize

        async def delayed(*args, **kwargs):
            result = await record(*args, **kwargs)
            await release.wait()
            return result

        with patch.object(self.voice, "synthesize", delayed):
            await self.read_block(kst(DAY, 0))
            closing = present(self.station.store.current_segment("main"))
            late = closing["ends_at"] + 0.1
            self.station.clock.now = late
            release.set()
            await asyncio.sleep(0)
            following = present(await self.at(late))
        self.assertEqual(following["text"], "unsu chapter 2")

    async def test_a_new_hourly_ad_between_the_introduction_and_song_withdraws_the_hint(self):
        self.aired("songaaaaaa1", kst(DAY - 1, 19))
        await self.read_block(kst(DAY, 0))
        air, st = self.station.air, self.station.config.station
        closing = present(await self.at(kst(DAY, 0) + 180))
        prior = present(air.next_station_voice(st.channel("main"), st, self.station.clock.now, closing))
        # C ends at +185. The new stop at +300 admits the opening line and D, but not the 8+200 second pair.
        clips = [StationClip("Station ID", "Station ID", "station-id.mp3", 9, None),
                 StationClip("Our music", "Station original", "station-music.mp3", 34, 5, Rotation("original")),
                 StationClip("Sponsor", "Sponsor message", "station-ad.mp3", 12, None,
                             Rotation("campaign", start=kst(DAY, 0), end=kst(DAY, 23), minute=5))]
        for clip in clips:
            (self.station.store.audio_dir / clip.filename).write_bytes(b"ID3" + clip.filename.encode())
        air.breaks = StationBreaks(self.station.store.audio_dir, clips)
        closing = present(await self.at(kst(DAY, 0) + 181))
        hint = air.next_station_voice(st.channel("main"), st, self.station.clock.now, closing)
        following = await self.next()
        self.assertEqual(following["text"], "unsu chapter 2")
        self.assertNotEqual(hint, prior)
        self.assertEqual(hint, (following["id"], following["audio_file"]))

    async def test_a_new_reservation_withdraws_the_song_hint_in_favour_of_the_next_reading(self):
        self.aired("songaaaaaa1", kst(DAY - 1, 19))
        await self.read_block(kst(DAY, 0))
        air, st = self.station.air, self.station.config.station
        with patch.object(air.scripts, "reserved_tracks", return_value={"songaaaaaa1"}):
            closing = present(await self.at(kst(DAY, 0) + 180))
            hint = air.next_station_voice(st.channel("main"), st, self.station.clock.now, closing)
            following = await self.next()
        self.assertEqual(following["text"], "unsu chapter 2")
        self.assertEqual(hint, (following["id"], following["audio_file"]))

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

    async def test_reading_skips_a_rejected_embed_and_introduces_another_recording(self):
        self.aired("songaaaaaa1", kst(DAY - 3, 19))
        self.aired("songaaaaaa2", kst(DAY - 1, 19))
        self.exclude_reading_video("songaaaaaa1")
        await self.read_block(kst(DAY, 0))
        self.assertEqual(await self.song_break(), "songaaaaaa2")
        self.assertEqual(len(self.voice.calls), 1)

    async def test_reading_withdraws_a_rejected_embed_before_introduction_and_buffers_the_next_body(self):
        self.aired("songaaaaaa1", kst(DAY - 1, 19))
        await self.read_block(kst(DAY, 0))
        air, st = self.station.air, self.station.config.station
        closing = present(await self.at(kst(DAY, 0) + 180))
        self.assertIsNotNone(air.next_station_voice(st.channel("main"), st, self.station.clock.now, closing))
        self.exclude_reading_video("songaaaaaa1")
        st = self.station.config.station
        self.assertIsNone(air.next_station_voice(st.channel("main"), st, self.station.clock.now, closing))
        closing = present(await self.at(kst(DAY, 0) + 181))
        hint = air.next_station_voice(st.channel("main"), st, self.station.clock.now, closing)
        following = await self.next()
        self.assertEqual(following["text"], "unsu chapter 2")
        self.assertEqual(hint, (following["id"], following["audio_file"]))

    async def test_reading_does_not_swap_or_start_an_embed_rejected_during_the_intro(self):
        self.aired("songaaaaaa1", kst(DAY - 3, 19))
        self.aired("songaaaaaa2", kst(DAY - 1, 19))
        await self.read_block(kst(DAY, 0))
        intro = await self.next()
        self.assertIn("Song 1", intro["text"])
        self.exclude_reading_video("songaaaaaa1")
        self.assertEqual([(await self.next())["text"] for _ in range(2)], ["unsu chapter 2", "D"])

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

    async def test_restarting_during_the_intro_keeps_only_the_announced_recording(self):
        # Two recordings share the same credits. The older one was reserved.
        self.aired("songaaaaaa1", kst(DAY - 2, 19), title="Same")
        self.aired("songaaaaaa2", kst(DAY - 1, 19), title="Same")
        with patch.object(self.station.air.scripts, "reserved_tracks", return_value={"songaaaaaa1"}):
            await self.read_block(kst(DAY, 0))
            intro = await self.next()
        self.assertEqual(intro["text"], "책을 잠시 덮고 노래 한 곡 듣겠습니다. Kim의 Same.")
        live = present(await self.reboot(intro["started_at"] + 1))
        self.assertEqual(live["id"], intro["id"])
        self.assertIsNone(live["track"])
        with patch.object(self.station.air.scripts, "reserved_tracks", return_value={"songaaaaaa2"}):
            song = await self.next()
        self.assertEqual(song["track_id"], "songaaaaaa2")
        self.assertEqual(self.fills(song), (0, 1))
        self.assertEqual(present(await self.reboot(song["started_at"] + 1))["id"], song["id"])
        from airplay import selections
        key = song["track_id"]
        context = selections(self.station.store, self.station.config.station, "main",
                             self.station.clock.now, [{"id": key}], review=True)[key]
        self.assertEqual(context["last_play"]["spoken_intro"], intro["text"])
        self.assertEqual(context["last_play"]["track_id"], key)
        self.assertEqual([(await self.next())["text"] for _ in range(2)], ["unsu chapter 2", "D"])
        self.assertEqual(len(self.voice.calls), 1)

    async def check_restart_after_passed_body(self, intro: dict):
        self.assertTrue(intro["text"].startswith("책을 잠시 덮고"))
        self.assertEqual(present(await self.reboot(intro["started_at"] + 1))["id"], intro["id"])
        self.assertEqual((await self.next())["track_id"], "songaaaaaa1")
        self.assertEqual([(await self.next())["text"] for _ in range(2)], ["unsu chapter 2", "D"])

    async def test_restart_during_an_intro_after_the_operator_passed_the_last_piece(self):
        self.aired("songaaaaaa1", kst(DAY - 1, 19))
        await self.read_block(kst(DAY, 0))
        self.station.clock.now += 7
        await self.station.air.control(actor=None, command=ControlCommand.SKIP, channel="main")
        await self.check_restart_after_passed_body(present(self.station.store.current_segment("main")))

    async def test_restart_during_an_intro_after_the_last_piece_failed_twice(self):
        self.aired("songaaaaaa1", kst(DAY - 1, 19))
        await self.read_block(kst(DAY, 0))
        current = present(self.station.store.current_segment("main"))
        copy = self.station.store.audio_dir / current["audio_file"]
        audio = copy.read_bytes()
        for _ in range(2):
            self.assertEqual(current["text"], "C")
            copy.unlink()
            after = await self.at(current["started_at"] + 3)
            _atomic_write_mp3(copy, audio)
            current = after or present(await self.at(current["started_at"] + 4))
        await self.check_restart_after_passed_body(current)

    async def test_the_last_piece_failed_once_each_night_still_closes_its_chapter(self):
        self.aired("songaaaaaa1", kst(DAY - 1, 19))
        # C fits once tonight, with no time for a second attempt.
        await self.read_block(kst(DAY, 2) - 185)
        first = present(self.station.store.current_segment("main"))
        copy = self.station.store.audio_dir / first["audio_file"]
        audio = copy.read_bytes()
        copy.unlink()
        await self.at(first["started_at"] + 10)
        _atomic_write_mp3(copy, audio)
        self.assertEqual(present(await self.at(kst(DAY + 1, 0)))["text"], "unsu resume")
        second = await self.next()
        self.assertEqual((first["text"], second["text"]), ("C", "C"))
        self.assertNotEqual(first["programme_key"], second["programme_key"])
        copy.unlink()
        intro = present(await self.at(second["started_at"] + 10))
        _atomic_write_mp3(copy, audio)
        self.assertEqual([p.end for p in self.station.store.recent_reading_bodies("main")],
                         [ReadingEnd.FAILED, ReadingEnd.FAILED])
        await self.check_restart_after_passed_body(intro)

    async def test_restarting_after_the_intro_deadline_does_not_guess_that_it_was_heard(self):
        self.aired("songaaaaaa1", kst(DAY - 1, 19))
        await self.read_block(kst(DAY, 0))
        intro = await self.next()
        after = present(await self.reboot(intro["ends_at"] + 1))
        self.assertNotEqual(after["kind"], SegmentKind.TRACK)
        self.assertIsNone(self.station.store.db.execute(
            "SELECT 1 FROM track_intros WHERE intro_segment_id=?", (intro["id"],),
        ).fetchone())

    async def test_a_paused_introduction_does_not_lead_into_its_song(self):
        self.aired("songaaaaaa1", kst(DAY - 1, 19))
        await self.read_block(kst(DAY, 0))
        intro = await self.next()
        air = self.station.air
        await air.control(actor=None, command=ControlCommand.PAUSE, channel="main", now=intro["started_at"] + 2)
        await air.control(actor=None, command=ControlCommand.RESUME, channel="main", now=intro["started_at"] + 4)
        self.assertEqual(present(self.station.store.current_segment("main"))["text"], "unsu chapter 2")
        # The second chapter reads on; only F, its last piece, closes the block.
        self.assertEqual([(await self.next())["text"] for _ in range(2)], ["D", "E"])


if __name__ == "__main__":
    unittest.main()
