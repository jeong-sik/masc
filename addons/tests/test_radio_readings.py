"""Readings library: the copyright guard, recording checks and text pieces."""

from __future__ import annotations

import contextlib
import hashlib
import importlib.util
import io
import json
from pathlib import Path
import sys
import tempfile
import unittest
from unittest.mock import patch

TESTS_DIR = Path(__file__).resolve().parent
ADDONS = TESTS_DIR.parent
RADIO_DIR = ADDONS / "radio"
for p in (TESTS_DIR, ADDONS, RADIO_DIR):
    if str(p) not in sys.path:
        sys.path.insert(0, str(p))

from readings import (  # noqa: E402
    PIECE_TEXT_HIGH_CHARS,
    RefusalReason,
    Translation,
    copyright_ended,
    load_readings,
    load_readings_document,
    split_pieces,
)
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
        }
        row.update(overrides)
        return row

    def load(self, *books: dict):
        return load_readings_document({"version": 1, "books": list(books)}, self.data_dir, self.audio_dir,
                                      year=YEAR, measurements=self.measurements)

    def test_a_public_domain_book_loads_and_installs_its_playback_copies(self):
        result = self.load(self.book())
        self.assertEqual(result.refused, ())
        (book,) = result.books
        self.assertEqual([p.text for p in book.pieces], [f"unsu-joeun-nal 조각 {i}" for i in range(3)])
        self.assertEqual(len(result.library), 5)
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
                row = self.book(pieces=[self.recording(text)])
                self.assertEqual([r.reason for r in self.load(row).refused], [RefusalReason.INVALID_ENTRY])

    def test_a_piece_longer_than_the_prefetch_window_refuses_the_book(self):
        long_piece = self.recording("너무 긴 조각", seconds=121.0)
        result = self.load(self.book(pieces=[long_piece]))
        self.assertEqual([r.reason for r in result.refused], [RefusalReason.PIECE_TOO_LONG])

    def test_a_master_that_differs_from_its_approval_refuses_the_book(self):
        row = self.book()
        piece = row["pieces"][0]
        (self.data_dir / "readings" / f"{piece['sha256']}.mp3").write_bytes(b"ID3changed")
        self.assertEqual([r.reason for r in self.load(row).refused], [RefusalReason.AUDIO_MISMATCH])

    def test_a_measured_length_that_differs_from_the_approval_refuses_the_book(self):
        row = self.book()
        self.measurements.clear()
        with patch("readings.probe_audio_duration", return_value=95.0):
            result = self.load(row)
        self.assertEqual([r.reason for r in result.refused], [RefusalReason.AUDIO_MISMATCH])

    def test_a_repeated_book_id_is_refused_once(self):
        result = self.load(self.book("same"), self.book("same"))
        self.assertEqual([b.id for b in result.books], ["same"])
        self.assertEqual([r.reason for r in result.refused], [RefusalReason.DUPLICATE_BOOK])

    def test_a_malformed_index_is_a_load_error(self):
        for doc in ({"version": 2, "books": []}, {"version": True, "books": []}, {"version": 1}, []):
            with self.subTest(doc=doc), self.assertRaises(ValueError):
                load_readings_document(doc, self.data_dir, self.audio_dir, year=YEAR)

    def test_no_index_means_no_library(self):
        self.assertIsNone(load_readings(self.data_dir, self.audio_dir, year=YEAR))
        index = self.data_dir / "readings.json"
        index.write_text(json.dumps({"version": 1, "books": [self.book()]}))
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

    def test_a_short_tail_joins_the_piece_before_it(self):
        self.assertEqual(split_pieces("첫 문장이다. 끝.", low=10, high=20), ("첫 문장이다. 끝.",))


def _fake_take(_self, _speaker: str, words: str, dest: Path, _language: str) -> bool:
    """Write a take whose bytes carry its text, as the voice service would write audio."""
    _atomic_write_mp3(dest, b"ID3" + words.encode())
    return True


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
        (self.root / "book.txt").write_text("첫 문장이다. 둘째 문장이다.", encoding="utf-8")
        spec = importlib.util.spec_from_file_location("prepare_radio_readings", SCRIPT)
        assert spec is not None and spec.loader is not None
        self.script = importlib.util.module_from_spec(spec)
        spec.loader.exec_module(self.script)

    def tearDown(self):
        self._tmp.cleanup()

    def run_plan(self, row: dict, *extra: str, take=_fake_take) -> tuple[str, int]:
        plan = self.root / "plan.json"
        plan.write_text(json.dumps([row], ensure_ascii=False))
        plan.chmod(0o600)
        argv = ["prepare", "--data-dir", str(self.root), "--plan", str(plan), *extra]
        out = io.StringIO()
        synth = self.script.VoiceSynthesizer
        with patch.object(sys, "argv", argv), patch.object(self.script.shutil, "which", return_value="/bin/true"), \
                patch.object(synth, "_synth_elevenlabs_sync", autospec=True, side_effect=take) as voice, \
                patch.object(synth, "_elevenlabs_key", return_value="***"), \
                patch.object(self.script, "probe_audio_duration", side_effect=_fake_length), \
                patch("readings.probe_audio_duration", side_effect=_fake_length), \
                contextlib.redirect_stdout(out):
            try:
                self.script.main()
            except SystemExit as exc:
                out.write(f"\nexit: {exc}")
        return out.getvalue(), voice.call_count

    def row(self, **overrides) -> dict:
        row = {"id": "book", "title": "책", "author": "현진건", "author_died": 1943,
               "source_url": "https://ko.wikisource.org/wiki/example", "translation": None,
               "text_file": "book.txt", "intro": "오늘의 책입니다.", "resume": "이어서 읽습니다."}
        row.update(overrides)
        return row

    def characters(self, row: dict) -> int:
        return len(row["intro"]) + len(row["resume"]) + len((self.root / "book.txt").read_text(encoding="utf-8"))

    def test_a_protected_author_stops_the_run_before_any_recording(self):
        output, takes = self.run_plan(self.row(author="Marguerite Duras", author_died=1996), "--max-characters", "100000")
        self.assertIn("still_protected", output)
        self.assertEqual(takes, 0)

    def test_a_plan_over_the_character_limit_stops_before_any_recording(self):
        output, takes = self.run_plan(self.row(), "--max-characters", "10")
        self.assertIn("Raise --max-characters", output)
        self.assertEqual(takes, 0)

    def test_a_dry_run_counts_characters_without_recording(self):
        row = self.row()
        output, takes = self.run_plan(row, "--max-characters", "100000", "--dry-run")
        self.assertIn(f"Total new characters: {self.characters(row)} ", output)
        self.assertNotIn("exit:", output)
        self.assertEqual(takes, 0)

    def test_a_recording_run_stages_a_library_the_loader_accepts(self):
        output, takes = self.run_plan(self.row(), "--max-characters", "100000")
        self.assertNotIn("exit:", output)
        self.assertEqual(takes, 3)
        staged = json.loads((self.root / "readings.next.json").read_text())
        self.assertFalse((self.root / "readings.json").exists())
        with patch("readings.probe_audio_duration", side_effect=_fake_length):
            result = load_readings_document(staged, self.root, self.root / "audio", year=YEAR)
        self.assertEqual(result.refused, ())
        self.assertEqual([p.text for p in result.books[0].pieces], ["첫 문장이다. 둘째 문장이다."])

    def test_a_voice_service_failure_stops_the_run_without_another_engine(self):
        output, takes = self.run_plan(self.row(), "--max-characters", "100000", take=lambda *_: False)
        self.assertIn("readings use no other voice", output)
        self.assertEqual(takes, 1)
        self.assertFalse((self.root / "readings.next.json").exists())

    def test_a_re_record_stops_before_the_request_that_would_pass_the_limit(self):
        row = self.row()
        piece = ("가나다" + " 가나다" * 174) + "."
        (self.root / "book.txt").write_text(piece, encoding="utf-8")
        limit = len(row["intro"]) + len(row["resume"]) + len(piece) + 100
        # The 700-character take reads 87.5 seconds; its 350-character halves need more than the 100 left.
        with patch.object(self.script, "PIECE_MAX_SECONDS", 60):
            output, takes = self.run_plan(row, "--max-characters", str(limit))
        self.assertIn("would pass --max-characters", output)
        self.assertEqual(takes, 3)
        self.assertFalse((self.root / "readings.next.json").exists())

    def test_a_long_take_without_a_space_stops_the_run(self):
        (self.root / "book.txt").write_text("가" * 699 + ".", encoding="utf-8")
        with patch.object(self.script, "PIECE_MAX_SECONDS", 60):
            output, takes = self.run_plan(self.row(), "--max-characters", "100000")
        self.assertIn("cannot be cut at a sentence or a space", output)
        self.assertEqual(takes, 3)

    def test_a_text_the_loader_would_refuse_stops_the_run_before_any_recording(self):
        (self.root / "book.txt").write_text("자세한 내용은 https://example.org 에서 읽는다.", encoding="utf-8")
        output, takes = self.run_plan(self.row(), "--max-characters", "100000")
        self.assertIn("book: Use natural spoken words", output)
        self.assertEqual(takes, 0)

    def test_a_rerun_bills_nothing_it_already_recorded(self):
        row = self.row()
        self.run_plan(row, "--max-characters", "100000")
        output, takes = self.run_plan(row, "--max-characters", "0")
        self.assertIn("Total new characters: 0 ", output)
        self.assertNotIn("exit:", output)
        self.assertEqual(takes, 0)

    def test_a_take_too_long_to_prefetch_is_recorded_again_in_halves(self):
        first, second = "가" * 299 + ".", "나" * 299 + "."
        (self.root / "book.txt").write_text(f"{first} {second}", encoding="utf-8")
        # One 601-character piece reads for 75 seconds, past a 60-second window.
        with patch.object(self.script, "PIECE_MAX_SECONDS", 60):
            output, takes = self.run_plan(self.row(), "--max-characters", "100000")
        self.assertNotIn("exit:", output)
        staged = json.loads((self.root / "readings.next.json").read_text())
        self.assertEqual([p["text"] for p in staged["books"][0]["pieces"]], [first, second])
        self.assertEqual(takes, 5)
        # The long take is kept for reruns but never becomes a master.
        self.assertEqual(len(list((self.root / "readings").glob("*.mp3"))), 4)


if __name__ == "__main__":
    unittest.main()
