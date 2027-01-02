"""Readings library: the copyright guard, recording checks and text pieces."""

from __future__ import annotations

import contextlib
import hashlib
import importlib.util
import io
import itertools
import json
from pathlib import Path
import sys
import tempfile
import textwrap
from types import SimpleNamespace
import unicodedata
import unittest
from unittest.mock import patch

TESTS_DIR = Path(__file__).resolve().parent
ADDONS = TESTS_DIR.parent
RADIO_DIR = ADDONS / "radio"
for p in (TESTS_DIR, ADDONS, RADIO_DIR):
    if str(p) not in sys.path:
        sys.path.insert(0, str(p))

from readings import (  # noqa: E402
    CHAPTER_ORDINALS,
    MAX_CHAPTERS,
    PIECE_TEXT_HIGH_CHARS,
    RefusalReason,
    Translation,
    copyright_ended,
    load_readings,
    load_readings_document,
    paragraph_ends,
    split_chapters,
    split_pieces,
)
from spot_mix import Measured  # noqa: E402
from voice import _atomic_write_mp3  # noqa: E402

YEAR = 2026
SCRIPT = ADDONS.parent / "scripts" / "prepare-radio-readings.py"


class ReadingsLibraryTest(unittest.TestCase):
    def setUp(self):
        self._tmp = tempfile.TemporaryDirectory()
        root = Path(self._tmp.name)
        root.chmod(0o700)
        self.data_dir = root / "data"
        self.audio_dir = root / "audio"
        for d in (self.data_dir, self.audio_dir, self.data_dir / "readings"):
            d.mkdir(mode=0o700)
        self.measurements: dict[str, float] = {}

    def tearDown(self):
        self._tmp.cleanup()

    def recording(self, text: str, seconds: float = 90.0) -> dict:
        data = b"ID3" + text.encode()
        digest = hashlib.sha256(data).hexdigest()
        _atomic_write_mp3(self.data_dir / "readings" / f"{digest}.mp3", data)
        self.measurements[f"reading-{digest}.mp3"] = seconds
        return {"sha256": digest, "seconds": seconds, "text": text}

    def book(self, book_id: str = "unsu-joeun-nal", **overrides) -> dict:
        row = {
            "id": book_id,
            "title": "운수 좋은 날",
            "author": "현진건",
            "author_died": 1943,
            "source_url": "https://ko.wikisource.org/wiki/example",
            "translation": None,
            "intro": self.recording(f"{book_id} 소개"),
            "resume": self.recording(f"{book_id} 이어서"),
            "pieces": [self.recording(f"{book_id} 조각 {i}") for i in range(3)],
            "chapters": [{"start": 0, "opening": self.recording(f"{book_id} 첫째 장", 4.0)}],
        }
        row.update(overrides)
        return row

    def chapters(self, *starts: int) -> list[dict]:
        return [{"start": s, "opening": self.recording(f"장 {i} ({s})", 4.0)} for i, s in enumerate(starts)]

    def load(self, *books: dict):
        return load_readings_document({"version": 2, "books": list(books)}, self.data_dir, self.audio_dir,
                                      year=YEAR, measurements=self.measurements)

    def reasons(self, *books: dict) -> list[RefusalReason]:
        return [r.reason for r in self.load(*books).refused]

    def test_a_public_domain_book_loads_and_installs_its_playback_copies(self):
        result = self.load(self.book())
        self.assertEqual(result.refused, ())
        (book,) = result.books
        self.assertEqual([p.text for p in book.pieces], [f"unsu-joeun-nal 조각 {i}" for i in range(3)])
        self.assertEqual(len(result.library), 6)
        for name in result.library:
            self.assertTrue(name.startswith("reading-"))
            self.assertTrue((self.audio_dir / name).is_file())

    def test_each_rights_rule_refuses_only_its_own_book(self):
        cases = {
            RefusalReason.MISSING_DEATH_YEAR: {"author_died": None},
            RefusalReason.STILL_PROTECTED: {"author": "Joan Didion", "author_died": 2021},
            RefusalReason.THIRD_PARTY_TRANSLATION: {"translation": "a-publisher"},
            RefusalReason.MISSING_SOURCE: {"source_url": "http://example.org/text"},
        }
        for reason, overrides in cases.items():
            with self.subTest(reason=reason):
                result = self.load(self.book("refused", **overrides), self.book("kept"))
                self.assertEqual([b.id for b in result.books], ["kept"])
                self.assertEqual([(r.book_id, r.reason) for r in result.refused], [("refused", reason)])

    def test_a_death_year_must_be_a_whole_year(self):
        # True would otherwise compare as 1, a year long out of copyright.
        for died in (True, 1943.0, "1943"):
            with self.subTest(died=died):
                self.assertEqual(self.reasons(self.book(author_died=died)), [RefusalReason.MISSING_DEATH_YEAR])

    def test_a_book_must_state_every_field(self):
        row = self.book()
        del row["translation"]
        self.assertEqual(self.reasons(row), [RefusalReason.INVALID_ENTRY])
        self.assertEqual(self.reasons(self.book(narrator="someone")), [RefusalReason.INVALID_ENTRY])

    def test_the_station_may_read_its_own_translation_of_an_old_original(self):
        result = self.load(self.book("the-last-leaf", author="O. Henry", author_died=1910,
                                     translation=Translation.STATION.value))
        self.assertEqual(result.books[0].translation, Translation.STATION)

    def test_the_cutoff_follows_the_year(self):
        self.assertTrue(copyright_ended(1962, 2026))
        self.assertTrue(copyright_ended(1962, 2013))
        self.assertFalse(copyright_ended(1963, 2033))
        self.assertTrue(copyright_ended(1963, 2034))

    def test_a_text_the_voice_rules_refuse_refuses_the_book(self):
        for text in ("자세한 내용은 https://example.org 에서", "가" * 951, "**강조**"):
            with self.subTest(text=text[:20]):
                self.assertEqual(self.reasons(self.book(pieces=[self.recording(text)])),
                                 [RefusalReason.INVALID_ENTRY])
        self.assertEqual(self.reasons(self.book(intro=self.recording("가" * 481))), [RefusalReason.INVALID_ENTRY])

    def test_only_a_piece_longer_than_the_prefetch_window_refuses_the_book(self):
        self.assertEqual(self.reasons(self.book(pieces=[self.recording("딱 맞는 조각", seconds=120.0)])), [])
        self.assertEqual(self.reasons(self.book(pieces=[self.recording("너무 긴 조각", seconds=120.5)])),
                         [RefusalReason.PIECE_TOO_LONG])

    def test_actual_length_cannot_exceed_the_piece_limit_within_rounding_tolerance(self):
        book = self.book("over", pieces=[self.recording("A short line.", seconds=120.0)])
        name = f"reading-{book['pieces'][0]['sha256']}.mp3"
        with patch("readings.probe_audio", return_value=Measured(120.021)):
            for cached in (True, False):
                if cached:
                    self.measurements[name] = 120.021
                else:
                    self.measurements.pop(name)
                with self.subTest(cached=cached):
                    result = self.load(book, self.book("kept"))
                    self.assertEqual([b.id for b in result.books], ["kept"])
                    self.assertEqual([r.reason for r in result.refused], [RefusalReason.PIECE_TOO_LONG])

    def test_out_of_range_seconds_and_a_failed_copy_do_not_hide_other_books(self):
        huge, broken = self.book("huge"), self.book("broken")
        huge["pieces"][0]["seconds"] = 10**321
        (self.audio_dir / f"reading-{broken['pieces'][0]['sha256']}.mp3").mkdir()
        result = self.load(huge, broken, self.book("kept"))
        self.assertEqual([b.id for b in result.books], ["kept"])
        self.assertEqual([r.reason for r in result.refused],
                         [RefusalReason.PIECE_TOO_LONG, RefusalReason.AUDIO_MISMATCH])

    def test_a_missing_or_changed_master_refuses_only_its_book(self):
        changed, missing = self.book("changed"), self.book("missing")
        (self.data_dir / "readings" / f"{changed['pieces'][0]['sha256']}.mp3").write_bytes(b"ID3changed")
        (self.data_dir / "readings" / f"{missing['pieces'][1]['sha256']}.mp3").unlink()
        result = self.load(changed, missing, self.book("kept"))
        self.assertEqual([b.id for b in result.books], ["kept"])
        self.assertEqual([r.reason for r in result.refused], [RefusalReason.AUDIO_MISMATCH] * 2)

    def test_a_damaged_playback_copy_is_replaced_from_its_master(self):
        row = self.book()
        self.load(row)
        piece = row["pieces"][0]
        copy = self.audio_dir / f"reading-{piece['sha256']}.mp3"
        master = (self.data_dir / "readings" / f"{piece['sha256']}.mp3").read_bytes()
        for damage in ("bytes", "mode"):
            with self.subTest(damage=damage):
                if damage == "bytes":
                    copy.write_bytes(b"ID3corrupted")
                else:
                    copy.chmod(0o664)
                self.assertEqual(self.load(row).refused, ())
                self.assertEqual(copy.read_bytes(), master)

    def test_a_measured_length_that_differs_from_the_approval_refuses_the_book(self):
        row = self.book()
        self.measurements.clear()
        with patch("readings.probe_audio", return_value=Measured(95.0)):
            self.assertEqual(self.reasons(row), [RefusalReason.AUDIO_MISMATCH])

    def test_a_repeated_book_id_is_refused_once(self):
        result = self.load(self.book("same"), self.book("same"))
        self.assertEqual([b.id for b in result.books], ["same"])
        self.assertEqual([r.reason for r in result.refused], [RefusalReason.DUPLICATE_BOOK])

    def test_a_chapter_opening_is_one_of_the_books_recordings(self):
        (book,) = self.load(self.book(chapters=self.chapters(0, 2))).books
        self.assertEqual([c.start for c in book.chapters], [0, 2])
        self.assertEqual([c.opening.text for c in book.chapters], ["장 0 (0)", "장 1 (2)"])
        self.assertLessEqual({c.opening.filename for c in book.chapters}, {p.filename for p in book.recordings()})

    def test_chapters_start_at_the_first_piece_and_move_forward_within_the_book(self):
        cases = {
            "no chapter": [],
            "a later first chapter": self.chapters(1),
            "a repeated start": self.chapters(0, 0),
            "a start that goes back": self.chapters(0, 2, 1),
            "a start past the last piece": self.chapters(0, 3),
            "a start that is not a whole number": [{"start": False, "opening": self.recording("장")}],
            "no opening": [{"start": 0}],
            "more chapters than ordinals": self.chapters(*range(MAX_CHAPTERS + 1)),
        }
        many = [self.recording(f"bad 조각 {i}") for i in range(MAX_CHAPTERS + 1)]
        for case, chapters in cases.items():
            with self.subTest(case=case):
                pieces = many if case == "more chapters than ordinals" else many[:3]
                result = self.load(self.book("bad", pieces=pieces, chapters=chapters), self.book("good"))
                self.assertEqual([b.id for b in result.books], ["good"])
                self.assertEqual([r.reason for r in result.refused], [RefusalReason.INVALID_ENTRY])

    def test_a_missing_opening_master_refuses_its_book(self):
        row = self.book()
        (self.data_dir / "readings" / f"{row['chapters'][0]['opening']['sha256']}.mp3").unlink()
        self.assertEqual(self.reasons(row), [RefusalReason.AUDIO_MISMATCH])

    def test_a_malformed_index_is_a_load_error(self):
        for doc in ({"version": 1, "books": []}, {"version": True, "books": []}, {"version": 2}, []):
            with self.subTest(doc=doc), self.assertRaises(ValueError):
                load_readings_document(doc, self.data_dir, self.audio_dir, year=YEAR)

    def test_no_index_means_no_library(self):
        self.assertIsNone(load_readings(self.data_dir, self.audio_dir, year=YEAR))
        index = self.data_dir / "readings.json"
        index.write_text(json.dumps({"version": 2, "books": [self.book()]}))
        index.chmod(0o600)
        loaded = load_readings(self.data_dir, self.audio_dir, year=YEAR, measurements=self.measurements)
        assert loaded is not None
        self.assertEqual(len(loaded.books), 1)


class SplitPiecesTest(unittest.TestCase):
    def test_pieces_stay_within_bounds_and_rejoin_to_the_text(self):
        text = " ".join(f"{i}번째 문장은 비가 오는 날의 이야기다." for i in range(200))
        pieces = split_pieces(text)
        self.assertGreater(len(pieces), 1)
        self.assertLessEqual(max(map(len, pieces)), PIECE_TEXT_HIGH_CHARS)
        self.assertEqual(" ".join(pieces), text)
        self.assertTrue(all(p.endswith(".") for p in pieces))

    def test_a_closing_quote_stays_with_its_sentence(self):
        self.assertEqual(split_pieces('"가자." 그가 말했다.', low=1, high=8), ('"가자."', "그가 말했다."))

    def test_a_long_sentence_is_cut_at_clause_marks_then_spaces(self):
        sentence = ", ".join(["아주 길게 이어지는 말"] * 120) + "."
        pieces = split_pieces(sentence)
        self.assertLessEqual(max(map(len, pieces)), PIECE_TEXT_HIGH_CHARS)
        self.assertEqual(" ".join(pieces), sentence)

    def test_a_short_tail_joins_the_piece_before_it_only_within_the_packing_size(self):
        self.assertEqual(split_pieces("첫 문장이다. 끝.", low=8, high=10), ("첫 문장이다. 끝.",))
        body, tail = "가" * (PIECE_TEXT_HIGH_CHARS - 10) + ".", "끝이다."
        self.assertEqual(split_pieces(f"{body} {tail}"), (f"{body} {tail}",))
        long_body = "가" * (PIECE_TEXT_HIGH_CHARS - 1) + "."
        self.assertEqual(split_pieces(f"{long_body} {tail}"), (long_body, tail))


# The recordings of 2026-12-16: each piece's length, and whether it ends a paragraph.
RECORDED = {
    "unsu": ((113.09, 114.9, 114.97, 114.2, 119.03, 114.66, 108.79, 112.67, 107.38, 112.04, 110.86, 113.78, 117.75,
              28.04), "10000000000001"),
    "nalgae": ((113.85, 111.39, 116.08, 116.38, 114.69, 112.41, 110.86, 114.69, 114.06, 114.48, 115.04, 114.69,
                114.55, 115.2, 116.29, 115.18, 114.92, 106.7, 113.0, 104.08, 111.9, 115.53, 114.97, 113.92, 114.62,
                116.57, 115.11, 111.28, 85.95), "00010010100010000000100010001"),
    "bombom": ((111.14, 115.27, 116.92, 114.55, 115.25, 114.83, 116.15, 116.22, 117.57, 116.73, 115.78, 115.94,
                114.69, 59.8, 61.73, 40.88), "1011011000010011"),
    "memil": ((115.9, 118.17, 108.21, 118.89, 115.11, 111.62, 116.85, 117.71, 110.93, 114.41, 69.56), "10000110001"),
}


class ChapterSplitTest(unittest.TestCase):
    def split(self, seconds, flags: str, target: float = 480.0) -> tuple[int, ...]:
        return split_chapters(seconds, [f == "1" for f in flags], target)

    def test_the_recordings_of_2026_12_16_split_as_the_rfc_table_shows(self):
        # RFC: reading in chapters, 2.1. Minutes per chapter, and boundaries that end a paragraph.
        expected = {
            "unsu": ([7.6, 7.6, 9.8], 0),
            "nalgae": ([7.6, 9.4, 7.6, 7.7, 7.3, 7.7, 7.1], 5),
            "bombom": ([7.6, 5.8, 9.7, 4.6], 3),
            "memil": ([7.7, 5.7, 6.9], 1),
        }
        for book, (seconds, flags) in RECORDED.items():
            with self.subTest(book=book):
                starts = self.split(seconds, flags)
                minutes = [round(sum(seconds[a:z]) / 60, 1) for a, z in zip(starts, (*starts[1:], len(seconds)))]
                self.assertEqual((minutes, sum(flags[s - 1] == "1" for s in starts[1:])), expected[book])

    def test_off_a_paragraph_end_the_boundary_moves_one_piece_to_the_closer_paragraph_end(self):
        # After the third piece is closest. The second and fourth end paragraphs; the second is closer.
        self.assertEqual(self.split((100, 100, 100, 120, 100, 100), "010101", 300), (0, 2, 4))
        # Equally close: the later one.
        self.assertEqual(self.split((100,) * 6, "010101", 300), (0, 4))
        # No paragraph end a piece away: the closest boundary stays.
        self.assertEqual(self.split((100,) * 7, "0000001", 300), (0, 3))

    def test_decimal_paragraph_tie_does_not_create_an_eleventh_chapter(self):
        # The fifth cut is in a paragraph. The fourth and sixth cuts are
        # at 399.36 and 560.64 seconds, exactly 80.64 seconds from 480.
        seconds = [99.84] * 4 + [94.72, 66.56] + [119.04] * 38
        starts = self.split(seconds, "111101" + "1" * 38)
        self.assertEqual(starts, (0, 6, 10, 14, 18, 22, 26, 30, 34, 38))

    def test_a_short_remainder_stays_with_the_chapter_before_it(self):
        self.assertEqual(self.split((100, 100, 100, 100), "1111", 300), (0,))
        self.assertEqual(self.split((100, 100, 100, 100, 100), "11111", 300), (0, 3))

    def test_a_book_shorter_than_a_chapter_is_one_chapter(self):
        self.assertEqual(self.split((60,), "1", 480), (0,))

    def test_every_piece_needs_a_length_and_a_paragraph_flag(self):
        for seconds, flags, target in (((), "", 480), ((60, 60), "1", 480), ((60,), "1", 0)):
            with self.subTest(seconds=seconds, flags=flags, target=target), self.assertRaises(ValueError):
                self.split(seconds, flags, target)

    def test_a_piece_ends_a_paragraph_only_where_a_blank_line_follows(self):
        text = "첫 문장. 둘째 문장.\n\n  셋째\n문장.\n \n넷째 문장."
        pieces = split_pieces(text, low=1, high=6)
        self.assertEqual(pieces, ("첫 문장.", "둘째 문장.", "셋째 문장.", "넷째 문장."))
        self.assertEqual(paragraph_ends(text, pieces), (False, True, True, True))
        with self.assertRaises(ValueError):
            paragraph_ends(text, pieces[1:])


def _fake_take(_self, _speaker: str, words: str, dest: Path, _language: str) -> bool:
    """Write a take whose bytes carry its text, as the voice service would write audio."""
    _atomic_write_mp3(dest, b"ID3" + words.encode())
    return True


def _fake_local_take(_self, _speaker: str, words: str, dest: Path, _language: str, **_options) -> bool:
    return _fake_take(_self, _speaker, words, dest, _language)


def _fake_length(_ffmpeg, path: Path, **_options) -> float:
    """Eight characters a second, read back from the fake take."""
    return len(path.read_bytes()[3:].decode()) / 8


class PrepareScriptTest(unittest.TestCase):
    def setUp(self):
        self._tmp = tempfile.TemporaryDirectory()
        self.root = Path(self._tmp.name)
        self.root.chmod(0o700)
        for name, body in (("station.toml", '[station]\nlanguage = "ko"\ntimezone = "Asia/Seoul"\n'),
                           ("voices.json", '{"station": "StationVoice0001"}')):
            (self.root / name).write_text(body)
            (self.root / name).chmod(0o600)
        self.write_text("book.txt", "첫 문장이다. 둘째 문장이다.")
        spec = importlib.util.spec_from_file_location("prepare_radio_readings", SCRIPT)
        assert spec is not None and spec.loader is not None
        self.script = importlib.util.module_from_spec(spec)
        spec.loader.exec_module(self.script)

    def tearDown(self):
        self._tmp.cleanup()

    def write_text(self, name: str, text: str, encoding: str = "utf-8"):
        (self.root / name).write_text(text, encoding=encoding)

    def run_plan(self, rows: dict | list[dict], *extra: str, take=_fake_take, local_take=_fake_local_take,
                 loader_length=_fake_length, refused: tuple[str, ...] = (), key: str | None = "***",
                 engines=None) -> tuple[str, int]:
        plan = self.root / "plan.json"
        plan.write_text(json.dumps(rows if isinstance(rows, list) else [rows], ensure_ascii=False))
        plan.chmod(0o600)
        argv = ["prepare", "--data-dir", str(self.root), "--plan", str(plan), *extra]
        out = io.StringIO()
        synth = self.script.VoiceSynthesizer
        versions = iter(engines or itertools.repeat("supertonic 1.3.1"))

        def checked(_voice, _texts):
            return self.script.EngineCheck(tuple(refused), next(versions))
        with patch.object(sys, "argv", argv), patch.object(self.script, "shutil", autospec=True) as tools, \
                patch.object(synth, "_synth_elevenlabs_sync", autospec=True, side_effect=take) as voice, \
                patch.object(synth, "_synth_supertonic_sync", autospec=True, side_effect=local_take) as local, \
                patch.object(synth, "_elevenlabs_key", return_value=key), \
                patch.object(self.script, "check_texts", side_effect=checked) as check, \
                patch.object(self.script, "probe_audio_duration", side_effect=_fake_length), \
                patch("readings.probe_audio", side_effect=lambda *a, **k: Measured(loader_length(*a, **k))), \
                contextlib.redirect_stdout(out):
            # Only the preparation script looks up the stubbed audio tools.
            tools.which.return_value = "/bin/true"
            try:
                self.script.main()
            except SystemExit as exc:
                out.write(f"\nexit: {exc}")
        self.local, self.check = local, check
        return out.getvalue(), voice.call_count

    def local_voice(self, preset: str = "M1") -> tuple[str, ...]:
        styles = self.root / "model" / "voice_styles"
        styles.mkdir(parents=True, exist_ok=True)
        (styles / "M1.json").write_text("{}")
        return ("--supertonic-voice", preset, "--voice-python", "/bin/true", "--voice-model-dir", str(self.root / "model"))

    def row(self, **overrides) -> dict:
        row = {"id": "book", "title": "책", "author": "현진건", "author_died": 1943,
               "source_url": "https://ko.wikisource.org/wiki/example", "translation": None,
               "text_file": "book.txt", "intro": "오늘의 책입니다.", "resume": "이어서 읽습니다."}
        row.update(overrides)
        return row

    def opening(self, row: dict, number: int = 1) -> str:
        return f"{row['author']}의 「{row['title']}」, {CHAPTER_ORDINALS[number - 1]} 장입니다."

    def openings(self, row: dict) -> int:
        """Before the pieces are measured, a run counts every chapter opening it may record."""
        return sum(len(self.opening(row, n)) for n in range(1, MAX_CHAPTERS + 1))

    def characters(self, row: dict) -> int:
        return (len(row["intro"]) + len(row["resume"]) + len((self.root / row["text_file"]).read_text(encoding="utf-8"))
                + self.openings(row))

    def staged(self) -> dict:
        return json.loads((self.root / "readings.next.json").read_text())

    def approve(self):
        (self.root / "readings.next.json").replace(self.root / "readings.json")

    def test_a_plan_the_loader_would_refuse_stops_before_any_recording(self):
        self.write_text("empty.txt", "")
        self.write_text("url.txt", "자세한 내용은 https://example.org 에서 읽는다.")
        cases = {
            "still_protected": self.row(author="Marguerite Duras", author_died=1996),
            "an id, a title and an author": self.row(id="Not A Slug"),
            "Use natural spoken words": self.row(text_file="url.txt"),
            "the text file is empty": self.row(text_file="empty.txt"),
            "appears twice": [self.row(), self.row()],
            "Each plan entry needs exactly": self.row(narrator="someone"),
        }
        for message, plan in cases.items():
            with self.subTest(message=message):
                output, takes = self.run_plan(plan, "--max-characters", "100000")
                self.assertIn(message, output)
                self.assertEqual(takes, 0)

    def test_a_plan_over_the_character_limit_stops_before_any_recording(self):
        output, takes = self.run_plan(self.row(), "--max-characters", "10")
        self.assertIn("Raise --max-characters", output)
        self.assertEqual(takes, 0)

    def test_shared_lines_use_one_take_and_one_character_charge_across_books(self):
        self.write_text("other.txt", "다음 이야기.")
        rows = [self.row(id="first"), self.row(id="second", text_file="other.txt")]
        needed = self.characters(rows[0]) + len("다음 이야기.")
        output, takes = self.run_plan(rows, "--max-characters", str(needed), "--dry-run")
        self.assertIn(f"Total new characters: {needed} ", output)
        self.assertEqual(takes, 0)
        output, takes = self.run_plan(rows, "--max-characters", str(needed))
        self.assertNotIn("exit:", output)
        # Both books are 현진건's 「책」: their first chapters open with the same take.
        self.assertEqual(takes, 5)
        first, second = self.staged()["books"]
        self.assertEqual(first["resume"], second["resume"])
        self.assertEqual(first["chapters"], second["chapters"])

    def test_resume_counts_only_missing_parts_of_a_cached_long_take(self):
        row = self.row()
        self.write_text("book.txt", "가나다" + " 가나다" * 174 + ".")
        with patch.object(self.script, "PIECE_MAX_SECONDS", 60):
            partial, _ = self.run_plan(row, "--max-characters", str(self.characters(row)))
            self.assertIn("would pass --max-characters", partial)
            # The two identical sections share one take. The tail needs its own. Until the
            # pieces are recorded, the chapters are not known: every opening is counted.
            needed = 347 + 4 + self.openings(row)
            dry, calls = self.run_plan(row, "--max-characters", str(needed), "--dry-run")
            self.assertIn(f"Total new characters: {needed} ", dry)
            self.assertEqual(calls, 0)
            complete, calls = self.run_plan(row, "--max-characters", str(needed))
            self.assertNotIn("exit:", complete)
            self.assertEqual(calls, 3)
            self.assertEqual(len(self.staged()["books"][0]["pieces"]), 3)

    def test_a_dry_run_counts_characters_without_recording(self):
        row = self.row()
        output, takes = self.run_plan(row, "--max-characters", "100000", "--dry-run")
        self.assertIn(f"Total new characters: {self.characters(row)} ", output)
        self.assertNotIn("exit:", output)
        self.assertEqual(takes, 0)

    def test_a_recording_run_stages_a_library_the_loader_accepts(self):
        row = self.row()
        output, takes = self.run_plan(row, "--max-characters", str(self.characters(row)))
        self.assertNotIn("exit:", output)
        self.assertEqual(takes, 4)
        self.assertFalse((self.root / "readings.json").exists())
        with patch("readings.probe_audio", side_effect=lambda *a, **k: Measured(_fake_length(*a, **k))):
            result = load_readings_document(self.staged(), self.root, self.root / "audio", year=YEAR)
        self.assertEqual(result.refused, ())
        (book,) = result.books
        self.assertEqual([p.text for p in book.pieces], ["첫 문장이다. 둘째 문장이다."])
        self.assertEqual([(c.start, c.opening.text) for c in book.chapters], [(0, "현진건의 「책」, 첫째 장입니다.")])

    def test_a_bom_or_decomposed_text_is_read_as_the_words_it_shows(self):
        # 601 composed characters make one piece; decomposed, each syllable counts twice.
        text = f"{'가' * 299}. {'나' * 299}."
        self.write_text("book.txt", unicodedata.normalize("NFD", text), encoding="utf-8-sig")
        self.run_plan(self.row(), "--max-characters", "100000")
        self.assertEqual([p["text"] for p in self.staged()["books"][0]["pieces"]], [text])

    def test_a_voice_service_failure_stops_the_run_without_another_engine(self):
        output, takes = self.run_plan(self.row(), "--max-characters", "100000", take=lambda *_: False)
        self.assertIn("readings use no other voice", output)
        self.assertEqual(takes, 1)
        self.assertFalse((self.root / "readings.next.json").exists())

    def test_a_re_record_stops_before_the_request_that_would_pass_the_limit(self):
        row = self.row()
        piece = ("가나다" + " 가나다" * 174) + "."
        self.write_text("book.txt", piece)
        limit = len(row["intro"]) + len(row["resume"]) + len(piece) + self.openings(row) + 100
        # The 700-character take reads 87.5 seconds; its 350-character halves need more than is left.
        with patch.object(self.script, "PIECE_MAX_SECONDS", 60):
            output, takes = self.run_plan(row, "--max-characters", str(limit))
        self.assertIn("would pass --max-characters", output)
        self.assertEqual(takes, 3)
        self.assertFalse((self.root / "readings.next.json").exists())

    def test_a_long_take_without_a_space_stops_the_run(self):
        self.write_text("book.txt", "가" * 699 + ".")
        with patch.object(self.script, "PIECE_MAX_SECONDS", 60):
            output, takes = self.run_plan(self.row(), "--max-characters", "100000")
        self.assertIn("cannot be cut at a sentence or a space", output)
        self.assertEqual(takes, 3)

    def test_a_local_preset_reads_every_text_without_the_station_voice(self):
        (self.root / "voices.json").unlink()
        row = self.row()
        output, billed = self.run_plan(row, "--max-characters", str(self.characters(row)), *self.local_voice())
        self.assertNotIn("exit:", output)
        self.assertEqual((billed, self.local.call_count), (0, 4))
        self.assertEqual({(c.kwargs["timeout_seconds"], c.kwargs["encode_timeout_seconds"])
                          for c in self.local.call_args_list},
                         {(self.script.SUPERTONIC_TAKE_TIMEOUT_SECONDS,
                           self.script.SUPERTONIC_TAKE_ENCODE_TIMEOUT_SECONDS)})
        # Once before the first take, once more before publishing.
        self.assertEqual(self.check.call_count, 2)
        with patch("readings.probe_audio", side_effect=lambda *a, **k: Measured(_fake_length(*a, **k))):
            result = load_readings_document(self.staged(), self.root, self.root / "audio", year=YEAR)
        self.assertEqual(result.refused, ())

    def test_a_local_preset_never_reuses_a_station_voice_take(self):
        row = self.row()
        self.run_plan(row, "--max-characters", "100000")
        output, _ = self.run_plan(row, "--max-characters", "100000", "--dry-run", *self.local_voice())
        self.assertIn(f"Total new characters: {self.characters(row)} ", output)

    def test_a_local_failure_stops_the_run_without_another_engine(self):
        output, billed = self.run_plan(self.row(), "--max-characters", "100000", *self.local_voice(),
                                       local_take=lambda *_, **__: False)
        self.assertIn("readings use no other voice", output)
        self.assertIn("the piece starting '오늘의 책입니다.'", output)
        self.assertEqual((billed, self.local.call_count), (0, 1))
        self.assertFalse((self.root / "readings.next.json").exists())

    def test_text_the_model_cannot_read_stops_before_any_recording(self):
        self.write_text("book.txt", "첫 문장이다. □ 둘째 문장이다.")
        for mode in ((), ("--dry-run",)):
            with self.subTest(mode=mode):
                output, billed = self.run_plan(self.row(), "--max-characters", "100000", *mode,
                                               *self.local_voice(), refused=("□",))
                self.assertIn("Supertonic cannot read □ in book (book.txt).", output)
                self.assertEqual((billed, self.local.call_count), (0, 0))

    def test_the_check_reads_every_intro_resume_piece_and_possible_chapter_opening(self):
        row = self.row()
        self.run_plan(row, "--max-characters", "100000", "--dry-run", *self.local_voice())
        texts = self.check.call_args.args[1]
        self.assertEqual(texts[:2], [row["intro"], row["resume"]])
        self.assertEqual(texts[-MAX_CHAPTERS:], [self.opening(row, n) for n in range(1, MAX_CHAPTERS + 1)])
        self.assertEqual("".join(texts[2:-MAX_CHAPTERS]).replace(" ", ""), "첫문장이다.둘째문장이다.")

    def test_a_refused_character_in_the_title_names_the_chapter_openings(self):
        output, billed = self.run_plan(self.row(title="책 □"), "--max-characters", "100000",
                                       *self.local_voice(), refused=("□",))
        self.assertIn("Supertonic cannot read □ in book (chapter openings).", output)
        self.assertEqual((billed, self.local.call_count), (0, 0))

    def write_paragraphs(self, count: int):
        """`count` paragraphs of 500 characters: one piece each, read for 62.5 seconds."""
        self.write_text("book.txt", "\n\n".join(self.sentence(i) for i in range(count)))

    @staticmethod
    def sentence(i: int, length: int = 500) -> str:
        return f"{'가' * (length - 3)}{i:02d}."

    def chapter_starts(self) -> list[int]:
        return [c["start"] for c in self.staged()["books"][0]["chapters"]]

    def test_a_chapter_is_about_eight_minutes_unless_told_otherwise(self):
        self.write_paragraphs(16)
        output, _ = self.run_plan(self.row(), "--max-characters", "100000")
        self.assertIn("book: recorded 16 pieces in 2 chapters", output)
        self.assertEqual(self.chapter_starts(), [0, 8])

    def test_a_chapter_end_moves_to_a_paragraph_end_one_piece_away(self):
        # Five pieces of 62.5 seconds; the second ends inside a paragraph.
        s = [self.sentence(i) for i in range(5)]
        self.write_text("book.txt", f"{s[0]}\n\n{s[1]} {s[2]}\n\n{s[3]}\n\n{s[4]}")
        self.run_plan(self.row(), "--max-characters", "100000", "--chapter-seconds", "125")
        self.assertEqual(self.chapter_starts(), [0, 3])

    def test_each_half_of_a_cut_take_ends_a_paragraph_where_its_text_does(self):
        # Two written pieces of two sentences each, both too long to prefetch. The first is cut
        # at a paragraph end; the second sentence shares its paragraph with the third.
        s = [self.sentence(i, 300) for i in range(4)]
        self.write_text("book.txt", f"{s[0]}\n\n{s[1]} {s[2]}\n\n{s[3]}")
        row = self.row()
        with patch.object(self.script, "PIECE_MAX_SECONDS", 60):
            self.run_plan(row, "--max-characters", "100000", "--chapter-seconds", "75")
            self.assertEqual([p["text"] for p in self.staged()["books"][0]["pieces"]], s)
            self.assertEqual(self.chapter_starts(), [0, 3])
            output, takes = self.run_plan(row, "--max-characters", "0", "--chapter-seconds", "75", "--dry-run")
        self.assertIn("book: 2 pieces in 2 chapters, 0 new characters", output)
        self.assertEqual(takes, 0)

    def test_chapters_follow_the_recorded_lengths_and_each_opens_with_its_ordinal(self):
        self.write_paragraphs(4)
        output, _ = self.run_plan(self.row(), "--max-characters", "100000", "--chapter-seconds", "125")
        self.assertIn("book: recorded 4 pieces in 2 chapters", output)
        (book,) = self.staged()["books"]
        self.assertEqual([(c["start"], c["opening"]["text"]) for c in book["chapters"]],
                         [(0, "현진건의 「책」, 첫째 장입니다."), (2, "현진건의 「책」, 둘째 장입니다.")])
        with patch("readings.probe_audio", side_effect=lambda *a, **k: Measured(_fake_length(*a, **k))):
            self.assertEqual(load_readings_document(self.staged(), self.root, self.root / "audio", year=YEAR).refused,
                             ())

    def test_once_every_piece_is_recorded_only_the_openings_it_needs_are_counted(self):
        self.write_paragraphs(4)
        row = self.row()
        self.run_plan(row, "--max-characters", "100000", "--chapter-seconds", "125")
        output, takes = self.run_plan(row, "--max-characters", "100000", "--chapter-seconds", "62.5", "--dry-run")
        new = len(self.opening(row, 3)) + len(self.opening(row, 4))
        self.assertIn(f"book: 4 pieces in 4 chapters, {new} new characters", output)
        self.assertEqual(takes, 0)

    def test_more_chapters_than_ordinals_stops_before_staging_and_before_billing_a_rerun(self):
        self.write_paragraphs(MAX_CHAPTERS + 1)
        args = ("--max-characters", "100000", "--chapter-seconds", "62.5")
        output, takes = self.run_plan(self.row(), *args)
        self.assertIn(f"book: {MAX_CHAPTERS + 1} chapters; a book has at most {MAX_CHAPTERS}.", output)
        self.assertEqual(takes, MAX_CHAPTERS + 3)
        self.assertFalse((self.root / "readings.next.json").exists())
        output, takes = self.run_plan(self.row(), *args)
        self.assertIn("Run again with a longer --chapter-seconds", output)
        self.assertNotIn("Total new characters", output)
        self.assertEqual(takes, 0)

    def test_a_chapter_needs_a_positive_length(self):
        for value in ("0", "-1", "inf", "nan"):
            with self.subTest(value=value), contextlib.redirect_stderr(io.StringIO()):
                output, takes = self.run_plan(self.row(), "--max-characters", "100000", "--chapter-seconds", value)
                self.assertIn("exit: 2", output)
                self.assertEqual(takes, 0)

    def test_a_refused_character_in_the_intro_names_the_intro(self):
        output, billed = self.run_plan(self.row(intro="오늘의 책 □입니다."), "--max-characters", "100000",
                                       *self.local_voice(), refused=("□",))
        self.assertIn("Supertonic cannot read □ in book (intro).", output)
        self.assertEqual((billed, self.local.call_count), (0, 0))

    def test_a_changed_model_never_reuses_an_older_take(self):
        row = self.row()
        self.run_plan(row, "--max-characters", "100000", *self.local_voice())
        onnx = self.root / "model" / "onnx"
        onnx.mkdir()
        for hidden in (".DS_Store", "._tts.json"):
            (onnx / hidden).write_text("Finder")
        output, _ = self.run_plan(row, "--max-characters", "100000", "--dry-run", *self.local_voice())
        self.assertIn("Total new characters: 0 ", output)
        (onnx / "tts.json").write_text('{"version": 2}')
        output, _ = self.run_plan(row, "--max-characters", "100000", "--dry-run", *self.local_voice())
        self.assertIn(f"Total new characters: {self.characters(row)} ", output)

    def test_another_supertonic_version_never_reuses_an_older_take(self):
        row = self.row()
        self.run_plan(row, "--max-characters", "100000", *self.local_voice())
        output, _ = self.run_plan(row, "--max-characters", "100000", "--dry-run", *self.local_voice(),
                                  engines=itertools.repeat("supertonic 1.4.0"))
        self.assertIn(f"Total new characters: {self.characters(row)} ", output)

    def test_a_change_during_the_run_publishes_nothing(self):
        output, _ = self.run_plan(self.row(), "--max-characters", "100000", *self.local_voice(),
                                  engines=iter(("supertonic 1.3.1", "supertonic 1.4.0")))
        self.assertIn("changed during this run. Nothing was published.", output)
        self.assertEqual(self.local.call_count, 4)
        self.assertFalse((self.root / "readings.next.json").exists())

    def test_reverting_a_model_after_a_failed_run_does_not_publish_mixed_voices(self):
        args = ("--max-characters", "100000", *self.local_voice())
        row = self.row()
        model = self.root / "model" / "onnx" / "tts.json"
        model.parent.mkdir()
        model.write_text("original")

        def switched(synth, speaker, words, dest, language, **_options):
            if words == row["resume"]:
                model.write_text("changed")
            return _fake_take(synth, speaker, model.read_text() + words, dest, language)

        output, _ = self.run_plan(row, *args, local_take=switched)
        self.assertIn("changed during this run", output)
        self.assertFalse((self.root / "readings.next.json").exists())
        model.write_text("original")
        output, _ = self.run_plan(row, *args)
        self.assertNotIn("exit:", output)
        resumed = self.staged()["books"][0]["resume"]
        self.assertEqual(resumed["sha256"], hashlib.sha256(b"ID3" + row["resume"].encode()).hexdigest())

    def test_a_preset_replaced_then_restored_during_recording_stops_publication(self):
        args = ("--max-characters", "100000", *self.local_voice())
        preset = self.root / "model" / "voice_styles" / "M1.json"
        row = self.row()

        def switched(synth, speaker, words, dest, language, **_options):
            if words == row["resume"]:
                backup = preset.with_suffix(".old")
                preset.rename(backup)
                preset.write_text('{"version": 2}')
                result = _fake_take(synth, speaker, "replacement " + words, dest, language)
                preset.write_bytes(backup.read_bytes())
                return result
            return _fake_take(synth, speaker, words, dest, language)

        output, _ = self.run_plan(row, *args, local_take=switched)
        self.assertIn("changed during this run", output)
        self.assertFalse((self.root / "readings.next.json").exists())

    def test_a_model_change_during_candidate_validation_stops_publication(self):
        args = ("--max-characters", "100000", *self.local_voice())

        def changing(*a, **k):
            (self.root / "model" / "voice_styles" / "M1.json").write_text('{"version": 2}')
            return _fake_length(*a, **k)

        output, _ = self.run_plan(self.row(), *args, loader_length=changing)
        self.assertIn("changed during this run", output)
        self.assertFalse((self.root / "readings.next.json").exists())

    def test_a_local_failure_keeps_completed_takes_when_the_engine_stays_the_same(self):
        args = ("--max-characters", "100000", *self.local_voice())
        row = self.row()

        def interrupted(synth, speaker, words, dest, language, **_options):
            return words != row["resume"] and _fake_take(synth, speaker, words, dest, language)

        output, _ = self.run_plan(row, *args, local_take=interrupted)
        self.assertIn("exit:", output)
        output, _ = self.run_plan(row, *args)
        self.assertNotIn("exit:", output)
        # The resume line, the piece and the chapter opening; the intro was kept.
        self.assertEqual(self.local.call_count, 3)
        self.assertEqual(self.run_plan(row, "--max-characters", "0", *args[2:])[1], 0)
        self.assertEqual(self.local.call_count, 0)

    def fake_check(self, body: str):
        say_live = self.root / "say_live.py"
        say_live.write_text(textwrap.dedent(body))
        voice = SimpleNamespace(voice_python=Path(sys.executable), say_live_script=say_live,
                                voice_model_dir=self.root / "model")
        return lambda: self.script.check_texts(voice, ["첫째 □", "둘째"])

    def test_the_check_asks_say_live_and_reads_its_answer(self):
        check = self.fake_check("""
            import json, sys
            assert sys.argv[1:] == ["--model", sys.argv[2], "--check"], sys.argv
            words = sys.stdin.read()
            print(json.dumps({"refused": sorted({c for c in words if c in "□\\n"}), "supertonic": "1.3.1"}))
        """)
        self.assertEqual(check(), self.script.EngineCheck(("\n", "□"), "supertonic 1.3.1"))

    def test_a_check_without_an_answer_stops_with_a_message(self):
        for name, body, message in (
                ("failed", "import sys; sys.stderr.write('no model here'); sys.exit(1)", "no model here"),
                ("silent", "pass", "Supertonic gave no check result: ''"),
                ("old", "print('[]')", "Supertonic gave no check result: '[]"),
                ("odd", "print('{\"refused\": [1], \"supertonic\": \"1\"}')", "gave no check result")):
            with self.subTest(name=name):
                with self.assertRaises(SystemExit) as stop:
                    self.fake_check(body)()
                self.assertIn(message, str(stop.exception))

    def test_a_local_run_needs_no_elevenlabs_key(self):
        output, billed = self.run_plan(self.row(), "--max-characters", "100000", *self.local_voice(), key=None)
        self.assertNotIn("exit:", output)
        self.assertEqual((billed, self.local.call_count), (0, 4))

    def test_a_preset_the_model_lacks_stops_before_any_recording(self):
        output, billed = self.run_plan(self.row(), "--max-characters", "100000", *self.local_voice("M9"))
        self.assertIn("has no Supertonic preset M9", output)
        self.assertEqual((billed, self.local.call_count), (0, 0))

    def test_local_voice_options_come_together(self):
        local = self.local_voice()
        key = self.root / "elevenlabs.key"
        for extra in (local[2:], local[:4], (*local, "--elevenlabs-key-file", str(key))):
            with contextlib.redirect_stderr(io.StringIO()):
                output, billed = self.run_plan(self.row(), "--max-characters", "100000", *extra)
            self.assertIn("exit: 2", output)
            self.assertEqual((billed, self.local.call_count), (0, 0))

    def test_a_rerun_bills_nothing_it_already_recorded(self):
        row = self.row()
        self.run_plan(row, "--max-characters", "100000")
        output, takes = self.run_plan(row, "--max-characters", "0")
        self.assertIn("Total new characters: 0 ", output)
        self.assertNotIn("exit:", output)
        self.assertEqual(takes, 0)

    def test_a_new_station_voice_records_the_book_again(self):
        row = self.row()
        self.run_plan(row, "--max-characters", "100000")
        (self.root / "voices.json").write_text('{"station": "OtherVoice00002"}')
        output, _ = self.run_plan(row, "--max-characters", "100000", "--dry-run")
        self.assertIn(f"Total new characters: {self.characters(row)} ", output)

    def test_a_take_too_long_to_prefetch_is_recorded_again_in_halves(self):
        first, second = "가" * 299 + ".", "나" * 299 + "."
        self.write_text("book.txt", f"{first} {second}")
        # One 601-character piece reads for 75 seconds, past a 60-second window.
        with patch.object(self.script, "PIECE_MAX_SECONDS", 60):
            output, takes = self.run_plan(self.row(), "--max-characters", "100000")
        self.assertNotIn("exit:", output)
        self.assertEqual([p["text"] for p in self.staged()["books"][0]["pieces"]], [first, second])
        self.assertEqual(takes, 6)
        # The long take is kept for reruns but never becomes a master.
        self.assertEqual(len(list((self.root / "readings").glob("*.mp3"))), 5)

    def test_a_take_exactly_as_long_as_the_window_is_kept_whole(self):
        self.write_text("book.txt", "가나다 " * 119 + "가나다.")
        # 480 characters read for exactly 60 seconds.
        with patch.object(self.script, "PIECE_MAX_SECONDS", 60):
            output, takes = self.run_plan(self.row(), "--max-characters", "100000")
        self.assertNotIn("exit:", output)
        self.assertEqual(takes, 4)

    def test_a_recording_the_loader_refuses_is_not_staged(self):
        output, _ = self.run_plan(self.row(), "--max-characters", "100000", loader_length=lambda *_: 1.0)
        self.assertIn("Refused after recording", output)
        self.assertFalse((self.root / "readings.next.json").exists())

    def test_approved_books_stay_in_place_when_another_book_is_added_or_replaced(self):
        self.write_text("second.txt", "두 번째 책이다.")
        self.run_plan([self.row(id="first"), self.row(id="second", text_file="second.txt")], "--max-characters", "100000")
        self.approve()
        self.write_text("third.txt", "세 번째 책이다.")
        self.write_text("first.txt", "고친 첫 책이다.")
        output, _ = self.run_plan([self.row(id="third", text_file="third.txt"),
                                   self.row(id="first", text_file="first.txt")], "--max-characters", "100000")
        self.assertIn("Keeping 1 approved books; replacing ['first']; adding ['third']", output)
        books = self.staged()["books"]
        self.assertEqual([b["id"] for b in books], ["first", "second", "third"])
        self.assertEqual(books[0]["pieces"][0]["text"], "고친 첫 책이다.")

    def test_an_approved_list_of_another_version_stops_the_run_with_what_to_do(self):
        (self.root / "readings.json").write_text('{"version": 1, "books": []}')
        (self.root / "readings.json").chmod(0o600)
        output, takes = self.run_plan(self.row(), "--max-characters", "100000")
        self.assertIn("readings.json is not a version 2 list. Move it aside", output)
        self.assertEqual(takes, 0)

    def test_a_refused_approved_book_stops_the_run_before_any_recording(self):
        self.run_plan(self.row(), "--max-characters", "100000")
        self.approve()
        for master in (self.root / "readings").glob("*.mp3"):
            master.unlink()
        output, takes = self.run_plan(self.row(id="other"), "--max-characters", "100000")
        self.assertIn("Fix readings.json first", output)
        self.assertEqual(takes, 0)

    def test_a_candidate_that_changes_during_the_run_is_not_replaced(self):
        def take_then_stage_elsewhere(*args) -> bool:
            (self.root / "readings.next.json").write_text('{"version": 1, "books": []}')
            (self.root / "readings.next.json").chmod(0o600)
            return _fake_take(*args)

        output, _ = self.run_plan(self.row(), "--max-characters", "100000", take=take_then_stage_elsewhere)
        self.assertIn("A different candidate is ready", output)
        self.assertEqual(self.staged(), {"version": 1, "books": []})

    def test_a_library_approved_during_the_run_is_not_overwritten_by_an_older_candidate(self):
        def take_then_approve_elsewhere(*args) -> bool:
            (self.root / "readings.json").write_text('{"version": 1, "books": []}')
            (self.root / "readings.json").chmod(0o600)
            return _fake_take(*args)

        output, _ = self.run_plan(self.row(), "--max-characters", "100000", take=take_then_approve_elsewhere)
        self.assertIn("readings.json changed during preparation", output)
        self.assertFalse((self.root / "readings.next.json").exists())

    def test_replacing_an_unapproved_candidate_names_the_books_it_drops(self):
        self.run_plan(self.row(id="unheard"), "--max-characters", "100000")
        output, _ = self.run_plan(self.row(id="other"), "--max-characters", "100000")
        self.assertIn("drops these unapproved books: ['unheard']", output)


if __name__ == "__main__":
    unittest.main()
