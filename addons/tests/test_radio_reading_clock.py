"""The station reads a book in its reading programme (RFC #59600 PR 3a).

Book pieces air back to back. The bookmark comes from what actually aired:
a piece that finished or that the operator skipped is read, anything cut off
reads again, and a piece that failed twice in a row is passed.
"""
from __future__ import annotations

import hashlib
import os
from pathlib import Path
import sys
import tempfile
import unittest
from unittest.mock import patch

TESTS_DIR = Path(__file__).resolve().parent
ADDONS_DIR = TESTS_DIR.parent
RADIO_DIR = ADDONS_DIR / "radio"
for p in (str(TESTS_DIR), str(RADIO_DIR), str(ADDONS_DIR)):
    if p not in sys.path:
        sys.path.insert(0, p)

from air import AirEngine  # noqa: E402
from models import ControlCommand, FillSource, SegmentKind, SegmentStatus  # noqa: E402
from reading_clock import ReadingCue, ReadingEnd, ReadingPlay, ReadingRole, edition, next_cue, opening_at  # noqa: E402
from readings import Book, Chapter, Piece, Readings, load_readings_document  # noqa: E402
from station_breaks import Rotation, StationBreaks, StationClip  # noqa: E402
from store import RadioStore  # noqa: E402
from test_radio_reading_slot import FakeVoice, Station, kst  # noqa: E402
from voice import _atomic_write_mp3  # noqa: E402
import worker as radio_worker  # noqa: E402
import station_files  # noqa: E402
from station_files import reload_readings  # noqa: E402

YEAR = 2026
DAY = 15  # 2026-12-15, inside the 00-02 reading programme from 00:00 KST


def present[T](value: T | None) -> T:
    if value is None:
        raise AssertionError("expected a value")
    return value


def cue_of(books: tuple[Book, ...], bodies: tuple[ReadingPlay, ...], previous: ReadingPlay | None) -> ReadingCue:
    return present(next_cue(books, bodies, previous))


def piece(name: str, seconds: float = 60.0) -> Piece:
    return Piece(hashlib.sha256(name.encode()).hexdigest(), seconds, name)


def book(book_id: str, *names: str, seconds: float = 60.0, starts: tuple[int, ...] = (0,)) -> Book:
    return Book(book_id, book_id.title(), "Author", 1900, "https://example.org", None,
                piece(f"{book_id} intro", 5), piece(f"{book_id} resume", 4),
                tuple(piece(n, seconds) for n in names),
                tuple(Chapter(start, piece(f"{book_id} chapter {n}", 4)) for n, start in enumerate(starts, 1)))


def body(b: Book, position: int, end: ReadingEnd | None, *, list_position: int = 0,
         ed: str | None = None) -> ReadingPlay:
    return ReadingPlay(f"seg-{b.id}-{position}-{end}", b.id, ReadingRole.BODY, b.pieces[position].sha256,
                       ed or edition(b), position, list_position, end)


def preface(b: Book, role: ReadingRole, position: int) -> str:
    """The recording a preface of `role` before body `position` airs, as the station records it."""
    match role:
        case ReadingRole.INTRO:
            return b.intro.sha256
        case ReadingRole.RESUME:
            return b.resume.sha256
        case ReadingRole.CHAPTER:
            opening = opening_at(b, position)
            assert opening is not None, f"no chapter starts at {position}"
            return opening.sha256
        case ReadingRole.BODY:
            raise AssertionError("a body is not a preface")


def opened(b: Book, role: ReadingRole = ReadingRole.INTRO) -> ReadingPlay:
    return ReadingPlay(f"seg-{b.id}-{role}", b.id, role, preface(b, role, 0), edition(b), 0, 0, ReadingEnd.FINISHED)


def said(b: Book, role: ReadingRole, position: int, end: ReadingEnd | None) -> ReadingPlay:
    """A preface that aired before body `position`."""
    return ReadingPlay(f"seg-{b.id}-{role}-{position}-{end}", b.id, role, preface(b, role, position), edition(b),
                       position, 0, end)


class NextCueTest(unittest.TestCase):
    def test_a_fresh_channel_opens_the_first_book_with_its_introduction(self):
        first = book("unsu", "A", "B")
        cue = cue_of((first, book("other", "X")), (), None)
        self.assertEqual((cue.book.id, cue.role, cue.piece, cue.position), ("unsu", ReadingRole.INTRO, first.intro, 0))
        opening = first.chapters[0].opening
        self.assertEqual(cue.unit, (first.intro, opening, first.pieces[0]))
        self.assertEqual(cue.unit_seconds, first.intro.seconds + opening.seconds + first.pieces[0].seconds)
        after = cue_of((first,), (), opened(first))
        self.assertEqual((after.role, after.unit), (ReadingRole.CHAPTER, (opening, first.pieces[0])))
        heard = cue_of((first,), (), opened(first, ReadingRole.CHAPTER))
        self.assertEqual((heard.role, heard.unit), (ReadingRole.BODY, (first.pieces[0],)))

    def test_only_a_finished_or_skipped_piece_counts_as_read(self):
        b = book("unsu", "A", "B", "C")
        for end, position in ((ReadingEnd.FINISHED, 2), (ReadingEnd.SKIPPED, 2), (ReadingEnd.CUT, 1),
                              (ReadingEnd.INTERRUPTED, 1), (ReadingEnd.WITHDRAWN, 1), (ReadingEnd.FAILED, 1)):
            with self.subTest(end=end):
                last = body(b, 1, end)
                cue = cue_of((b,), (last,), last)
                self.assertEqual((cue.role, cue.position), (ReadingRole.BODY, position))

    def test_a_piece_that_failed_twice_in_a_row_is_passed(self):
        b = book("unsu", "A", "B", "C")
        twice = (body(b, 1, ReadingEnd.FAILED), body(b, 1, ReadingEnd.FAILED))
        self.assertEqual(cue_of((b,), twice, twice[0]).position, 2)
        apart = (body(b, 1, ReadingEnd.FAILED), body(b, 0, ReadingEnd.FAILED))
        self.assertEqual(cue_of((b,), apart, apart[0]).position, 1)

    def test_the_edition_decides_where_the_book_resumes(self):
        same = book("unsu", "A", "C", "B")
        read_a = body(same, 0, ReadingEnd.FINISHED)
        self.assertEqual(cue_of((same,), (read_a,), read_a).piece.text, "C")
        reordered = book("unsu", "A", "B", "C")
        stale = body(reordered, 0, ReadingEnd.FINISHED, ed=edition(same))
        cue = cue_of((reordered,), (stale,), stale)
        self.assertEqual((cue.role, cue.position, reordered.pieces[cue.position].text), (ReadingRole.INTRO, 0, "A"))
        repeated = book("unsu", "A", "B", "A", "C")
        second_a = body(repeated, 2, ReadingEnd.FINISHED)
        self.assertEqual(cue_of((repeated,), (second_a,), second_a).piece.text, "C")

    def test_the_end_of_a_book_opens_the_next_and_the_last_returns_to_the_first(self):
        first, second = book("first", "A", "B"), book("second", "X")
        end_first = body(first, 1, ReadingEnd.FINISHED)
        cue = cue_of((first, second), (end_first,), end_first)
        self.assertEqual((cue.book.id, cue.role), ("second", ReadingRole.INTRO))
        end_second = body(second, 0, ReadingEnd.FINISHED, list_position=1)
        self.assertEqual(cue_of((first, second), (end_second,), end_second).book.id, "first")

    def test_a_book_taken_off_the_list_hands_its_place_to_the_next(self):
        gone, kept = book("gone", "A", "B"), book("kept", "X")
        last = body(gone, 0, ReadingEnd.WITHDRAWN, list_position=1)
        cue = cue_of((book("head", "H"), kept), (last,), None)
        self.assertEqual((cue.book.id, cue.position), ("kept", 0))
        beyond = body(gone, 0, ReadingEnd.FINISHED, list_position=5)
        self.assertEqual(cue_of((kept,), (beyond,), None).book.id, "kept")

    def test_a_book_of_one_piece_opens_with_its_introduction_every_time(self):
        poem = book("poem", "Only")
        read = body(poem, 0, ReadingEnd.FINISHED)
        cue = cue_of((poem,), (read,), read)
        self.assertEqual((cue.role, cue.position), (ReadingRole.INTRO, 0))
        again = body(poem, 0, ReadingEnd.CUT)
        self.assertEqual(cue_of((poem,), (again,), again).role, ReadingRole.BODY)

    def test_a_preface_cut_off_is_said_again(self):
        b = book("unsu", "A", "B")
        read_a = body(b, 0, ReadingEnd.FINISHED)
        for end, role in ((ReadingEnd.CUT, ReadingRole.RESUME), (ReadingEnd.INTERRUPTED, ReadingRole.RESUME),
                          (ReadingEnd.FINISHED, ReadingRole.BODY), (ReadingEnd.FAILED, ReadingRole.BODY)):
            with self.subTest(end=end):
                resume = ReadingPlay("seg-resume", "unsu", ReadingRole.RESUME, b.resume.sha256, edition(b), 1, 0, end)
                cue = cue_of((b,), (read_a,), resume)
                self.assertEqual((cue.role, cue.position), (role, 1))

    def test_a_new_unit_opens_with_resume_and_a_single_book_wraps_with_its_introduction(self):
        b = book("unsu", "A", "B")
        read_a = body(b, 0, ReadingEnd.FINISHED)
        cue = cue_of((b,), (read_a,), None)
        self.assertEqual((cue.role, cue.piece, cue.position), (ReadingRole.RESUME, b.resume, 1))
        read_b = body(b, 1, ReadingEnd.FINISHED)
        wrap = cue_of((b,), (read_b,), read_b)
        self.assertEqual((wrap.role, wrap.position), (ReadingRole.INTRO, 0))


class ChapterPrefaceTest(unittest.TestCase):
    """RFC #60115 §2.2: which prefaces open the next body."""

    def setUp(self):
        # Two chapters: A-B and C-D.
        self.b = book("unsu", "A", "B", "C", "D", starts=(0, 2))
        self.second = self.b.chapters[1].opening

    def next(self, last_body: ReadingPlay, previous: ReadingPlay | None) -> ReadingCue:
        return cue_of((self.b,), (last_body,), previous)

    def test_a_chapter_opens_with_its_opening_line_after_the_piece_before_it(self):
        read_b = body(self.b, 1, ReadingEnd.FINISHED)
        cue = self.next(read_b, read_b)
        self.assertEqual((cue.role, cue.position, cue.unit), (ReadingRole.CHAPTER, 2, (self.second, self.b.pieces[2])))

    def test_a_chapter_opens_with_its_opening_line_after_anything_else_not_the_resume_line(self):
        cue = self.next(body(self.b, 1, ReadingEnd.FINISHED), None)
        self.assertEqual((cue.role, cue.piece), (ReadingRole.CHAPTER, self.second))

    def test_a_new_chapter_start_during_the_resume_line_still_gets_its_opening(self):
        earlier = book("unsu", "A", "B", "C", "D", starts=(0, 3))
        read_b = body(earlier, 1, ReadingEnd.FINISHED)
        for end in (None, ReadingEnd.FINISHED):
            cue = self.next(read_b, said(earlier, ReadingRole.RESUME, 2, end))
            self.assertEqual((cue.role, cue.piece), (ReadingRole.CHAPTER, self.second))

    def test_a_heard_opening_line_leads_into_its_first_piece(self):
        read_b = body(self.b, 1, ReadingEnd.FINISHED)
        for end in (None, ReadingEnd.FINISHED, ReadingEnd.SKIPPED, ReadingEnd.FAILED):
            with self.subTest(end=end):
                cue = self.next(read_b, said(self.b, ReadingRole.CHAPTER, 2, end))
                self.assertEqual((cue.role, cue.unit), (ReadingRole.BODY, (self.b.pieces[2],)))

    def test_a_chapter_start_moved_after_an_opening_aired_says_the_new_chapters_opening(self):
        # "Chapter 2" aired before C. Read again, the list starts a third chapter at C.
        heard = said(self.b, ReadingRole.CHAPTER, 2, ReadingEnd.FINISHED)
        split = book("unsu", "A", "B", "C", "D", starts=(0, 1, 2))
        third = split.chapters[2].opening
        self.assertNotEqual(third.sha256, heard.sha256)
        cue = cue_of((split,), (body(split, 1, ReadingEnd.FINISHED),), heard)
        self.assertEqual((cue.role, cue.unit), (ReadingRole.CHAPTER, (third, split.pieces[2])))

    def test_a_cut_opening_line_is_said_again_alone(self):
        read_b = body(self.b, 1, ReadingEnd.FINISHED)
        for end in (ReadingEnd.CUT, ReadingEnd.INTERRUPTED, ReadingEnd.WITHDRAWN):
            with self.subTest(end=end):
                cue = self.next(read_b, said(self.b, ReadingRole.CHAPTER, 2, end))
                self.assertEqual((cue.role, cue.unit), (ReadingRole.CHAPTER, (self.second, self.b.pieces[2])))

    def test_after_the_introduction_a_cut_first_opening_line_is_said_again_without_the_introduction(self):
        first = self.b.chapters[0].opening
        cue = cue_of((self.b,), (), said(self.b, ReadingRole.CHAPTER, 0, ReadingEnd.CUT))
        self.assertEqual((cue.role, cue.unit), (ReadingRole.CHAPTER, (first, self.b.pieces[0])))
        cut_intro = cue_of((self.b,), (), said(self.b, ReadingRole.INTRO, 0, ReadingEnd.CUT))
        self.assertEqual((cut_intro.role, cut_intro.unit), (ReadingRole.INTRO, (self.b.intro, first, self.b.pieces[0])))

    def test_a_chapters_first_piece_cut_off_is_read_again_without_a_preface(self):
        cut_c = body(self.b, 2, ReadingEnd.CUT)
        cue = self.next(cut_c, cut_c)
        self.assertEqual((cue.role, cue.unit), (ReadingRole.BODY, (self.b.pieces[2],)))

    def test_inside_a_chapter_a_piece_follows_the_one_before_or_the_resume_line(self):
        read_c = body(self.b, 2, ReadingEnd.FINISHED)
        self.assertEqual(self.next(read_c, read_c).unit, (self.b.pieces[3],))
        resumed = self.next(read_c, None)
        self.assertEqual((resumed.role, resumed.unit), (ReadingRole.RESUME, (self.b.resume, self.b.pieces[3])))


class ReadingClockAirTest(unittest.IsolatedAsyncioTestCase):
    async def asyncSetUp(self):
        self.station = Station(self, "reading", kst(DAY, 0))
        self.measurements: dict[str, float] = {}
        (self.station.data_dir / "readings").mkdir(mode=0o700)
        self.use(self.library(("unsu", [("A", 60), ("B", 70), ("C", 50)])))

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
            # A one-second introduction and a four-second opening line: a book opens in five seconds.
            "intro": self.recording(f"{book_id} intro", 1), "resume": self.recording(f"{book_id} resume", 4),
            "pieces": [self.recording(text, seconds) for text, seconds in pieces],
            "chapters": [{"start": 0, "opening": self.recording(f"{book_id} chapter 1", 4)}],
        } for book_id, pieces in books]
        return load_readings_document({"version": 2, "books": rows}, self.station.data_dir,
                                      self.station.store.audio_dir, year=YEAR, measurements=self.measurements)

    async def first_piece(self) -> dict:
        """Open the book at midnight: its introduction, the first chapter's opening line, then A."""
        await self.at(kst(DAY, 0))
        await self.next()
        return await self.next()

    def use(self, readings: Readings | None):
        self.readings = readings
        self.station.air.readings = readings

    async def at(self, ts: float) -> dict | None:
        self.station.clock.now = ts
        await self.station.air.tick()
        return self.playing()

    def playing(self) -> dict | None:
        return self.station.store.current_segment("main")

    async def finish(self) -> dict | None:
        return await self.at(present(self.playing())["ends_at"])

    def text(self, seg: dict | None) -> str | None:
        return seg["text"] if seg else None

    def reading(self, seg: dict | None) -> ReadingPlay:
        return present(self.station.store.reading_play(present(seg)["id"]))

    def approved(self) -> Readings:
        return present(self.readings)

    async def on(self, ts: float) -> dict:
        return present(await self.at(ts))

    async def next(self) -> dict:
        return present(await self.finish())

    def breaks(self, *, ad_minute: int | None = None) -> StationBreaks:
        clips = [
            StationClip("Station ID", "Station ID", "station-id.mp3", 9, None),
            StationClip("Our music", "Station original", "station-music.mp3", 34, 5, Rotation("original")),
        ]
        if ad_minute is not None:
            clips.append(StationClip("Sponsor", "Sponsor message", "station-ad.mp3", 12, None,
                                     Rotation("ad", start=kst(DAY, 0), end=kst(DAY, 23), minute=ad_minute)))
        for clip in clips:
            (self.station.store.audio_dir / clip.filename).write_bytes(b"ID3" + clip.filename.encode())
        reel = StationBreaks(self.station.store.audio_dir, clips)
        self.station.air.breaks = reel
        return reel

    async def test_the_programme_reads_the_introduction_then_the_pieces_in_order(self):
        intro = await self.on(kst(DAY, 0))
        self.assertEqual((intro["text"], intro["title"], intro["speaker_name"]),
                         ("unsu intro", "Unsu — Hyeon Jin-geon", "Night Station"))
        self.assertEqual(self.reading(intro).role, ReadingRole.INTRO)
        opening = await self.next()
        self.assertEqual((opening["text"], self.reading(opening).role), ("unsu chapter 1", ReadingRole.CHAPTER))
        aired = [self.text(await self.finish()) for _ in range(3)]
        self.assertEqual(aired, ["A", "B", "C"])
        self.assertEqual(self.reading(self.playing()).position, 2)

    async def test_an_operator_skip_passes_a_piece_and_a_pause_reads_it_again(self):
        a = await self.first_piece()
        await self.station.air.control(actor=None, command=ControlCommand.SKIP, channel="main")
        self.assertEqual(self.reading(a).end, ReadingEnd.SKIPPED)
        b = present(self.playing())
        self.assertEqual(b["text"], "B")
        await self.station.air.control(actor=None, command=ControlCommand.PAUSE, channel="main",
                                       now=b["started_at"] + 20)
        self.assertEqual(self.reading(b).end, ReadingEnd.CUT)
        await self.station.air.control(actor=None, command=ControlCommand.RESUME, channel="main",
                                       now=b["started_at"] + 30)
        self.assertEqual(self.text(self.playing()), "B")

    async def test_a_restart_reads_the_cut_piece_again_even_after_its_end(self):
        a = await self.first_piece()
        restarted = await self.restart(a["started_at"] + 130)
        self.assertEqual(self.reading(a).end, ReadingEnd.INTERRUPTED)
        self.assertEqual(present(self.station.store.get_segment(a["id"]))["status"], SegmentStatus.SKIPPED)
        self.assertEqual(self.text(restarted), "A")

    async def test_a_restart_after_a_finished_piece_moves_on(self):
        a = await self.first_piece()
        b = await self.next()
        self.assertEqual(self.reading(a).end, ReadingEnd.FINISHED)
        self.assertEqual(self.text(await self.restart(b["started_at"] + 1)), "B")
        self.assertEqual(self.reading(b).end, ReadingEnd.INTERRUPTED)

    async def restart(self, ts: float) -> dict | None:
        st = self.station
        st.clock.now = ts
        st.air = AirEngine(st.store, st.config, FakeVoice(st.store.audio_dir), clock=st.clock)
        st.air.readings = self.approved()
        st.air.reconcile_on_boot()
        await st.air.tick()
        return self.playing()

    async def test_a_piece_that_fails_twice_in_a_row_is_passed(self):
        a = await self.first_piece()
        copy = self.station.store.audio_dir / self.approved().books[0].pieces[1].filename
        audio = copy.read_bytes()
        tries = []
        cur = await self.finish()
        for _ in range(4):
            if cur is None or cur["text"] != "B":
                break
            tries.append(cur)
            copy.unlink()
            await self.at(cur["started_at"] + 1)
            # The worker reinstalls the copy from its master before the retry.
            _atomic_write_mp3(copy, audio)
            cur = await self.at(cur["started_at"] + 2)
        self.assertEqual(self.reading(a).end, ReadingEnd.FINISHED)
        self.assertEqual([self.reading(t).end for t in tries], [ReadingEnd.FAILED, ReadingEnd.FAILED])
        self.assertEqual(self.text(cur), "C")

    async def test_a_unit_that_cannot_finish_before_the_programme_ends_does_not_start(self):
        self.assertIsNone(await self.at(kst(DAY, 1, 59) + 10))
        self.assertEqual(self.station.store.recent_reading_bodies("main"), ())

    async def test_a_queued_item_waits_for_the_piece_boundary_then_the_book_resumes(self):
        a = await self.first_piece()
        (self.station.store.audio_dir / "station-news.mp3").write_bytes(b"ID3news")
        self.station.store.enqueue_segment(channel="main", kind=SegmentKind.VOICE, duration=10, speaker="station",
                                           text="News", audio_file="station-news.mp3", now=a["started_at"] + 5,
                                           programme_key=a["programme_key"])
        self.assertEqual(self.text(await self.at(a["started_at"] + 6)), "A")
        self.assertEqual(self.text(await self.at(a["ends_at"])), "News")
        self.assertEqual(self.reading(a).end, ReadingEnd.FINISHED)
        self.assertEqual(self.text(await self.finish()), "unsu resume")
        self.assertEqual(self.text(await self.finish()), "B")

    async def test_the_next_night_opens_with_the_resume_line(self):
        a = await self.first_piece()
        self.assertEqual(self.text(await self.at(kst(DAY + 1, 0))), "unsu resume")
        self.assertEqual(self.reading(a).end, ReadingEnd.FINISHED)
        self.assertEqual(self.text(await self.finish()), "B")

    async def test_a_delayed_preface_tick_cannot_mark_a_partial_body_as_read(self):
        boundary = kst(DAY, 2)
        intro = await self.on(boundary - 65)
        self.assertIsNone(await self.at(intro["ends_at"] + 30))
        self.assertEqual(self.text(await self.at(kst(DAY + 1, 0))), "unsu intro")
        self.assertEqual(self.text(await self.finish()), "unsu chapter 1")

    async def test_an_ad_resting_from_its_last_airing_does_not_hold_the_reading_back(self):
        self.breaks(ad_minute=30)
        ad = await self.on(kst(DAY, 0, 30))
        self.assertEqual(ad["title"], "Sponsor")
        # One hour later the same ad rests (four hours between airings), so 01:30 is free.
        intro = await self.on(kst(DAY, 1, 30) - 30)
        self.assertEqual(intro["text"], "unsu intro")

    async def test_a_preface_does_not_start_without_its_body_copy(self):
        (self.station.store.audio_dir / self.approved().books[0].pieces[0].filename).unlink()
        self.assertIsNone(await self.at(kst(DAY, 0)))
        self.assertTrue(self.station.air.readings_stale)

    async def test_a_list_that_is_gone_stops_the_piece_on_air(self):
        a = await self.first_piece()
        self.use(None)
        self.assertIsNone(await self.at(a["started_at"] + 10))
        self.assertEqual(self.reading(a).end, ReadingEnd.WITHDRAWN)

    async def test_an_hourly_ad_airs_first_and_no_unit_crosses_it(self):
        self.breaks(ad_minute=1)
        # The introduction, the opening line and A need 65 seconds; only 60 remain before 00:01.
        first = await self.on(kst(DAY, 0))
        self.assertEqual(first["title"], "Station ID")
        self.assertIsNone(self.station.store.reading_play(first["id"]))
        ad = await self.on(kst(DAY, 0, 1))
        self.assertEqual(ad["title"], "Sponsor")
        self.assertEqual(self.text(await self.finish()), "unsu intro")

    async def test_between_readings_the_station_airs_no_music(self):
        self.breaks()
        self.use(self.library(("unsu", [("Long", 110)])))
        # The introduction, the opening line and the piece need 115 seconds; 90 remain.
        cur = await self.on(kst(DAY, 1, 58) + 30)
        self.assertEqual(cur["title"], "Station ID")
        for _ in range(5):
            cur = await self.finish()
            if cur is None:
                break
            self.assertNotEqual(cur["title"], "Our music")

    async def test_a_book_taken_off_the_list_stops_mid_piece(self):
        a = await self.first_piece()
        self.use(self.library(("other", [("X", 60)])))
        cur = await self.at(a["started_at"] + 10)
        self.assertEqual(self.reading(a).end, ReadingEnd.WITHDRAWN)
        self.assertEqual(self.text(cur), "other intro")

    async def test_an_opening_line_on_air_survives_reading_the_same_list_again(self):
        await self.at(kst(DAY, 0))
        opening = await self.next()
        self.assertEqual(self.reading(opening).role, ReadingRole.CHAPTER)
        self.use(self.library(("unsu", [("A", 60), ("B", 70), ("C", 50)])))
        self.assertEqual(present(await self.at(opening["started_at"] + 2))["id"], opening["id"])
        self.assertIsNone(self.reading(opening).end)
        self.assertEqual(self.text(await self.finish()), "A")

    async def test_an_opening_line_does_not_start_without_its_copy(self):
        await self.at(kst(DAY, 0))
        (self.station.store.audio_dir / self.approved().books[0].chapters[0].opening.filename).unlink()
        intro = present(self.playing())
        self.assertIsNone(await self.at(intro["ends_at"]))
        self.assertTrue(self.station.air.readings_stale)

    async def test_the_introduction_does_not_start_without_the_opening_lines_copy(self):
        (self.station.store.audio_dir / self.approved().books[0].chapters[0].opening.filename).unlink()
        self.assertIsNone(await self.at(kst(DAY, 0)))
        self.assertTrue(self.station.air.readings_stale)

    async def test_receivers_buffer_the_next_piece_and_the_boundary_airs_that_id(self):
        a = await self.first_piece()
        st = self.station.config.station
        ch = st.channel("main")
        await self.at(a["ends_at"] - 10)
        hint = present(self.station.air.next_station_voice(ch, st, self.station.clock.now, a))
        self.assertEqual(hint[1], self.approved().books[0].pieces[1].filename)
        b = await self.on(a["ends_at"])
        self.assertEqual((b["id"], b["text"]), (hint[0], "B"))
        # A list change withdraws the hint.
        await self.at(b["ends_at"] - 10)
        self.assertIsNotNone(self.station.air.next_station_voice(ch, st, self.station.clock.now, b))
        self.use(self.library(("other", [("X", 60)])))
        self.assertIsNone(self.station.air.next_station_voice(ch, st, self.station.clock.now, b))

    async def test_without_a_list_the_programme_airs_station_clips(self):
        self.breaks()
        self.use(None)
        cur = await self.on(kst(DAY, 0))
        self.assertIn(cur["title"], {"Station ID", "Our music"})
        self.assertIsNone(self.station.store.reading_play(cur["id"]))

    async def test_a_hosted_programme_never_reads(self):
        self.station.clock.now = kst(DAY, 18)
        await self.station.air.tick()
        self.assertEqual(self.station.store.recent_reading_bodies("main"), ())
        self.assertIsNone(self.station.store.last_aired("main", self.station.clock.now))

    async def test_the_weekly_cleanup_keeps_the_reading_library(self):
        later = kst(DAY, 0) + 9 * 24 * 3600
        names = sorted(self.approved().library)
        self.assertIn(self.approved().books[0].chapters[0].opening.filename, names)
        for name in names:
            os.utime(self.station.store.audio_dir / name, (kst(DAY, 0), kst(DAY, 0)))
        stale = self.station.store.audio_dir / "voice_old.mp3"
        stale.write_bytes(b"ID3")
        os.utime(stale, (kst(DAY, 0), kst(DAY, 0)))
        self.station.clock.now = later
        await self.station.air.tick()
        self.assertFalse(stale.exists())
        self.assertTrue(all((self.station.store.audio_dir / n).exists() for n in names))


class ReadingReloadTest(unittest.IsolatedAsyncioTestCase):
    async def asyncSetUp(self):
        self.station = Station(self, "reading", kst(DAY, 0))
        (self.station.data_dir / "readings").mkdir(mode=0o700)

    def write(self, payload: str):
        index = self.station.data_dir / "readings.json"
        index.write_text(payload, encoding="utf-8")
        index.chmod(0o600)

    def entry(self, book_id: str) -> str:
        rows = []
        for text in (f"{book_id} intro", f"{book_id} resume", f"{book_id} A", f"{book_id} chapter"):
            data = b"ID3" + text.encode()
            digest = hashlib.sha256(data).hexdigest()
            _atomic_write_mp3(self.station.data_dir / "readings" / f"{digest}.mp3", data)
            rows.append(f'{{"sha256": "{digest}", "seconds": 30, "text": "{text}"}}')
        self.station.store.save_reading_measurements(
            {**self.station.store.reading_measurements(),
             **{f"reading-{r.split(chr(34))[3]}.mp3": 30.0 for r in rows}})
        return (f'{{"id": "{book_id}", "title": "T", "author": "Hyeon Jin-geon", "author_died": 1943, '
                f'"source_url": "https://ko.wikisource.org/wiki/x", "translation": null, '
                f'"intro": {rows[0]}, "resume": {rows[1]}, "pieces": [{rows[2]}], '
                f'"chapters": [{{"start": 0, "opening": {rows[3]}}}]}}')

    async def test_an_uncached_book_uses_the_probe_beside_the_configured_encoder(self):
        air = self.station.air
        self.write(f'{{"version": 2, "books": [{self.entry("unsu")}]}}')
        self.station.store.save_reading_measurements({})
        tools = self.station.data_dir / "media"
        tools.mkdir()
        air.voice.ffmpeg = str(tools / "ffmpeg")
        probe = tools / "ffprobe"
        probe.touch(mode=0o700)
        with patch("readings.shutil.which", return_value=None), patch("spot_mix.subprocess.run") as run:
            run.return_value.returncode = 0
            run.return_value.stdout = "30.00"
            await reload_readings(air, self.station.data_dir, None)
        self.assertEqual([b.id for b in present(air.readings).books], ["unsu"])
        # The intro, the resume line, the piece and the chapter opening.
        self.assertEqual([call.args[0][0] for call in run.call_args_list], [str(probe.resolve())] * 4)
        self.assertEqual(len(self.station.store.reading_measurements()), 4)

    async def test_the_worker_loads_replaces_and_drops_the_list(self):
        air = self.station.air
        self.assertIsNone(await reload_readings(air, self.station.data_dir, None))
        self.write(f'{{"version": 2, "books": [{self.entry("unsu")}]}}')
        first = await reload_readings(air, self.station.data_dir, None)
        self.assertEqual([b.id for b in present(air.readings).books], ["unsu"])
        loaded = air.readings
        # An unchanged file is not checked again, so refusals are not logged every three seconds.
        self.assertEqual(await reload_readings(air, self.station.data_dir, first), first)
        self.assertIs(air.readings, loaded)
        self.write(f'{{"version": 2, "books": [{self.entry("unsu")}, {self.entry("other")}]}}')
        second = await reload_readings(air, self.station.data_dir, first)
        self.assertEqual([b.id for b in present(air.readings).books], ["unsu", "other"])
        self.write("{broken")
        await reload_readings(air, self.station.data_dir, second)
        self.assertIsNone(air.readings)

    async def test_a_missing_playback_copy_is_reinstalled_instead_of_failing(self):
        air = self.station.air
        self.write(f'{{"version": 2, "books": [{self.entry("unsu")}]}}')
        revision = await reload_readings(air, self.station.data_dir, None)
        self.station.clock.now = kst(DAY, 0)
        await air.tick()
        intro = present(self.station.store.current_segment("main"))
        piece = present(air.readings).books[0].pieces[0]
        (self.station.store.audio_dir / piece.filename).unlink()
        self.station.clock.now = intro["ends_at"]
        await air.tick()
        # Nothing airs that receivers cannot fetch, and no failure is recorded.
        self.assertIsNone(self.station.store.current_segment("main"))
        self.assertEqual(self.station.store.recent_reading_bodies("main"), ())
        self.assertTrue(air.readings_stale)
        self.assertEqual(await reload_readings(air, self.station.data_dir, revision), revision)
        self.assertFalse(air.readings_stale)
        self.station.clock.now += 1
        await air.tick()
        opening = present(self.station.store.current_segment("main"))
        self.assertEqual(opening["text"], "unsu chapter")
        self.station.clock.now = opening["ends_at"]
        await air.tick()
        self.assertEqual(present(self.station.store.current_segment("main"))["text"], "unsu A")

    async def test_retrying_one_book_does_not_delay_withdrawal_of_another(self):
        from spot_mix import ProbeUnavailable

        air = self.station.air
        first = self.entry("unsu")
        cached = self.station.store.reading_measurements()
        other = self.entry("other")
        self.station.store.save_reading_measurements(cached)
        self.write(f'{{"version": 2, "books": [{first}, {other}]}}')
        with patch("readings.probe_audio", return_value=ProbeUnavailable()):
            revision = await reload_readings(air, self.station.data_dir, None)
        self.assertTrue(air.readings_error)
        await air.tick()
        # The introduction, then the opening line, then A.
        for _ in range(2):
            self.station.clock.now = present(self.station.store.current_segment("main"))["ends_at"]
            await air.tick()
        body = present(self.station.store.current_segment("main"))
        self.assertEqual(body["text"], "unsu A")
        (self.station.data_dir / "readings.json").unlink()
        with patch("worker.asyncio.sleep", side_effect=[None, StopAsyncIteration]) as sleep, \
                self.assertRaises(StopAsyncIteration):
            await station_files.reading_loop(air, self.station.data_dir, revision)
        self.assertEqual(sleep.call_args_list[0].args, (3,))
        self.assertIsNone(air.readings)
        self.station.clock.now += 3
        await air.tick()
        self.assertEqual(present(self.station.store.reading_play(body["id"])).end, ReadingEnd.WITHDRAWN)

    async def test_an_unmodified_book_retries_measurement_only_after_thirty_seconds(self):
        from spot_mix import Measured, ProbeUnavailable

        air = self.station.air
        self.write(f'{{"version": 2, "books": [{self.entry("unsu")}]}}')
        self.station.store.save_reading_measurements({})
        with patch("readings.probe_audio", return_value=ProbeUnavailable()):
            revision = await reload_readings(air, self.station.data_dir, None)
        elapsed = 0

        async def step(seconds):
            nonlocal elapsed
            if elapsed >= 30:
                raise StopAsyncIteration
            elapsed += seconds

        def measured(*_args):
            self.assertEqual(elapsed, 30)
            return Measured(30.0)

        with patch("worker.asyncio.sleep", side_effect=step), patch("readings.probe_audio", side_effect=measured), \
                self.assertRaises(StopAsyncIteration):
            await station_files.reading_loop(air, self.station.data_dir, revision)
        self.assertFalse(air.readings_error)
        self.assertEqual([b.id for b in present(air.readings).books], ["unsu"])

    async def test_restoring_a_playback_copy_resets_the_probe_retry_interval(self):
        from spot_mix import ProbeUnavailable

        air = self.station.air
        first = self.entry("unsu")
        cached = self.station.store.reading_measurements()
        second = self.entry("other")
        self.station.store.save_reading_measurements(cached)
        self.write(f'{{"version": 2, "books": [{first}, {second}]}}')
        elapsed = 0
        probes: list[int] = []

        async def step(seconds):
            nonlocal elapsed
            if elapsed >= 60:
                raise StopAsyncIteration
            elapsed += seconds
            if elapsed == 27:
                intro = present(air.readings).books[0].intro
                (self.station.store.audio_dir / intro.filename).unlink()
                await air.tick()
                self.assertTrue(air.readings_stale)

        def unavailable(*_args):
            probes.append(elapsed)
            return ProbeUnavailable()

        with patch("readings.probe_audio", side_effect=unavailable):
            revision = await reload_readings(air, self.station.data_dir, None)
            with patch("worker.asyncio.sleep", side_effect=step), self.assertRaises(StopAsyncIteration):
                await station_files.reading_loop(air, self.station.data_dir, revision)
        self.assertEqual(probes, [0, 27, 57])

    async def test_a_failed_load_is_retried_without_a_file_change(self):
        air = self.station.air
        self.write(f'{{"version": 2, "books": [{self.entry("unsu")}]}}')
        with patch("station_files.load_readings", side_effect=OSError("disk")):
            revision = await reload_readings(air, self.station.data_dir, None)
        self.assertIsNone(air.readings)
        self.assertTrue(air.readings_error)
        await reload_readings(air, self.station.data_dir, revision)
        self.assertEqual([b.id for b in present(air.readings).books], ["unsu"])
        self.assertFalse(air.readings_error)


class BootTest(unittest.IsolatedAsyncioTestCase):
    async def test_a_boot_mode_keeps_a_cut_reading_interrupted(self):
        with tempfile.TemporaryDirectory() as tmp:
            state_dir = Path(tmp) / "state"
            store = RadioStore(state_dir)
            b = book("unsu", "A")
            seg = store.enqueue_segment(channel="main", kind=SegmentKind.SPOT, duration=60, speaker="station",
                                        text="A", audio_file=b.pieces[0].filename, now=1000.0)
            started = present(store.start_segment(seg["id"], 1000.0, fill=FillSource.STATION))
            store.record_reading_play(started, ReadingCue(b, 0, ReadingRole.BODY, edition(b), 0, (b.pieces[0],)))
            store.close()
            args = radio_worker.build_parser().parse_args([
                "--state-dir", str(state_dir), "--no-youtube", "--web-port", "19999", "--mode", "off",
            ])
            fake_web = type("FakeWeb", (), {
                "start_web_servers": staticmethod(lambda *a, **kw: (_ for _ in ()).throw(OSError("stop here"))),
            })()
            with patch.dict(sys.modules, {"web": fake_web}), self.assertRaises(OSError):
                await radio_worker.serve(args)
            store = RadioStore(state_dir)
            try:
                self.assertEqual(present(store.reading_play(seg["id"])).end, ReadingEnd.INTERRUPTED)
            finally:
                store.close()


if __name__ == "__main__":
    unittest.main()
