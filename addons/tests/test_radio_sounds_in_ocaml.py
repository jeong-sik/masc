"""The sound files of a radio station, as Python (addons/radio/audio_files.py and the
scan of search.py) and OCaml (Radio_sounds) read them."""
from __future__ import annotations

import hashlib
import os
from pathlib import Path
import random
import shutil
import sys
import tempfile
import unittest
from unittest.mock import patch

HERE = Path(__file__).resolve().parent
sys.path[:0] = [str(HERE), str(HERE.parent), str(HERE.parent / "radio")]
import audio_files  # noqa: E402
from audio_files import read_local_track_slice_safe, read_voice_safe, stat_voice_safe  # noqa: E402
from listening import LocalMaster  # noqa: E402
import search  # noqa: E402
from search import TrackSearcher  # noqa: E402
from store import RadioStore  # noqa: E402
import test_radio_store_in_ocaml as records  # noqa: E402
from test_radio_briefs_in_ocaml import Driver  # noqa: E402

TREES = 40
PARTS = 12
AT = 1_800_000_000.5
NAMES = ("산울림 - 청춘", "Bjo\u0308rk - Jóga", "Nina - Sinnerman - Live", " - 제목", "가수 - ", " - ", "  ", "제목만",
         "a-b", "One  -  Two", "점.있는.이름", ".숨김", "x" * 119 + " - y", "x" * 121 + " - y", "x" * 181,
         "가수 - " + "y" * 180, "줄\n바꿈 - 노래", "e\u200bf - g", "")
FOLDERS = ("산울림", "Nina ", "앨범 - 하나", ".cache", "묶음.mp3")
ENDINGS = (".mp3", ".MP3", ".m4a", ".flac", ".wav", ".ogg", ".opus", ".aac", ".txt", "", ".mp3.part", ".")
# What ffprobe says of a file is what the file says. No length is Python's own answer
# for a file that it cannot measure.
UNMEASURED = 180
LENGTHS = ("183.500000", "62.5", "63.5", "0.5", "0.51", "0", "-3", "1", "1e2", "14400.5", "14400.51", "99999999999999",
           "N/A", "nan", "inf", "", "fail", "  75.2  ")
FFPROBE = """#!/bin/sh
for file; do :; done
IFS= read -r said < "$file"
[ "$said" = fail ] && echo 75 && exit 1
printf '%s\\n' "$said"
"""


@unittest.skipUnless(shutil.which(records.PROGRAM), f"{records.PROGRAM} is not built")
class SoundsInOcaml(unittest.TestCase):
    def setUp(self) -> None:
        folder = tempfile.TemporaryDirectory()
        self.addCleanup(folder.cleanup)
        self.folder = Path(folder.name).resolve()
        self.driver = Driver(self.folder / "ocaml")
        self.addCleanup(self.driver.close)

    def said(self, *request: object) -> object:
        """What OCaml says, or None when it refuses."""
        return self.driver.ask(list(request)).get("ok")

    # -- Voices. --

    def test_the_same_voices_are_read(self) -> None:
        voices, name = self.folder / "voices", "abcd_EFG-1.mp3"
        voices.mkdir(mode=0o700)
        file, other = voices / name, self.folder / "other.mp3"
        other.write_text("a voice")
        file.write_text("a voice")
        for wrong in ("abcdefg.mp3", "a" * 80 + ".mp3", "a" * 81 + ".mp3", "abcdefgh.wav", "abcdefgh", "../other.mp3",
                      "abcd efgh.mp3", "가나다라마바사아.mp3", "abcdefgh.mp3.mp3", "abcdefgh.mp3\n", ""):
            if len(wrong.encode()) < 200 and "/" not in wrong and wrong:
                (voices / wrong).write_text("another voice")
            self.same_voice(voices, wrong, most=100)
        for most in (6, 7, 8):
            self.same_voice(voices, name, most=most)
        self.same_voice(self.folder / "nowhere", name, most=100)
        for change in (lambda: file.write_text(""), file.unlink, lambda: file.symlink_to(other),
                       lambda: (file.unlink(), os.link(other, file))):
            change()
            self.same_voice(voices, name, most=100, look=not file.is_file() or file.is_symlink())
        file.unlink()
        file.mkdir()
        self.assertIsNone(self.said("voice", str(voices), name, 100))

    def same_voice(self, folder: Path, name: str, *, most: int, look: bool = True) -> None:
        """[look]: not when the file has a second name, which OCaml sees only when it reads."""
        with self.subTest(folder=folder.name, name=name, most=most):
            read = read_voice_safe(folder, name, max_bytes=most)
            self.assertEqual(self.said("voice", str(folder), name, most), read and read[1].decode())
            if look:
                seen = stat_voice_safe(folder, name)
                self.assertEqual(self.said("look at voice", str(folder), name), seen and seen[3])

    def test_a_voice_that_changed_is_another_one(self) -> None:
        voices, name = self.folder / "voices", "abcdefgh.mp3"
        voices.mkdir(mode=0o700)
        file = voices / name
        new = self.folder / "new.mp3"

        def replaced() -> None:
            new.write_text("a voice")
            new.replace(file)

        for change, same in ((lambda: None, True), (lambda: file.write_text("a voicE"), False), (replaced, False),
                             (lambda: os.link(file, self.folder / "second"), False), (file.unlink, False)):
            file.unlink(missing_ok=True)
            file.write_text("a voice")
            read = read_voice_safe(voices, name)
            self.assertEqual(self.said("voice", str(voices), name, 100), "a voice")
            change()
            assert read
            self.assertEqual(stat_voice_safe(voices, name) == read[0], same)
            self.assertEqual(self.said("same voice", str(voices), name), same)

    # -- Songs. --

    def test_the_same_parts_of_a_song_are_read(self) -> None:
        rng = random.Random(62_960)
        music, away = self.folder / "music", self.folder / "away"
        for folder in (music, music / "sub", away):
            folder.mkdir()
        (self.folder / "link").symlink_to(music)
        words = "".join(rng.choices("abcdef", k=5000))
        pin = hashlib.sha256(words.encode()).hexdigest()
        for path in (music / "a.mp3", music / "sub" / "b.OGG", music / "c.txt", music / "d", away / "e.mp3"):
            path.write_text(words)
        (music / "empty.mp3").write_text("")
        (music / "f.mp3").symlink_to(music / "a.mp3")
        (music / "g.mp3").symlink_to(away / "e.mp3")
        (music / "h.mp3").mkdir()
        (music / "outside").symlink_to(away)
        with (music / "large.mp3").open("wb") as large:
            large.truncate(audio_files.MAX_LOCAL_TRACK_BYTES)
        with (music / "larger.mp3").open("wb") as larger:
            larger.truncate(audio_files.MAX_LOCAL_TRACK_BYTES + 1)
        taken = 0
        for path in (*sorted(music.iterdir()), music / "sub" / "b.OGG", away / "e.mp3", music / "missing.mp3",
                     music / "outside" / "e.mp3"):
            for folder in (music, self.folder / "link", self.folder / "nowhere"):
                for digest in (None, pin, pin[::-1]):
                    with self.subTest(path=path.name, folder=folder.name, digest=digest):
                        if digest and path.name.startswith("large"):
                            continue
                        master = LocalMaster(digest) if digest else None
                        found = read_local_track_slice_safe(folder, str(path), master=master)
                        self.assertEqual(self.said("song", str(folder), str(path), digest), found and list(found[:2]))
                        taken += found is not None
        self.assertEqual(taken, 10)
        self.said("song", str(music), str(music / "a.mp3"), pin)
        ends = (0, 1, 2, 4998, 4999, 5000, 5001, -1)
        for first, past in [(a, b) for a in ends for b in ends] + [
                (rng.randrange(5000), rng.randrange(5000)) for _ in range(PARTS)]:
            part = read_local_track_slice_safe(music, str(music / "a.mp3"), first, past - 1)
            with self.subTest(first=first, past=past):
                self.assertEqual(self.said("part", str(music / "a.mp3"), first, past),
                                 part and part[2] and part[2].decode())

    def test_a_song_that_changed_is_not_read_on(self) -> None:
        music = self.folder / "music"
        music.mkdir()
        file = music / "a.mp3"
        pin = hashlib.sha256(b"one song").hexdigest()
        for digest in (pin, None):
            for change, still in ((lambda: None, True), (lambda: file.write_text("one more song"), False),
                                  (lambda: file.write_text("two song"), False), (file.unlink, False)):
                file.unlink(missing_ok=True)
                file.write_text("one song")
                master = LocalMaster(digest) if digest else None
                self.assertEqual(self.said("song", str(music), str(file), digest), [8, "audio/mpeg"])
                read_local_track_slice_safe(music, str(file), master=master)
                change()
                with self.subTest(digest=digest, still=still):
                    self.assertEqual(self.said("part", str(file), 0, 3), "one" if still else None)
                    if digest:
                        part = read_local_track_slice_safe(music, str(file), 0, 2, expected_total=8, master=master)
                        self.assertEqual(part is not None, still)

    # -- The folder. --

    def test_the_same_folder_has_the_same_songs(self) -> None:
        rng = random.Random(62_961)
        ffprobe = self.folder / "ffprobe"
        ffprobe.write_text(FFPROBE)
        ffprobe.chmod(0o700)
        store = RadioStore(self.folder / "python")
        self.addCleanup(store.close)
        self.driver.close()
        found = left = 0
        for number in range(TREES):
            music = self.folder / f"music-{number}"
            music.mkdir()
            self.planted(rng, music)
            songs = TrackSearcher(store, music_dir=music, ffprobe=str(ffprobe), allow_youtube=False)
            # OCaml leaves out a song whose length nobody can say.
            entries = [entry for entry in songs._scan_local_files_sync() if entry["seconds"] != UNMEASURED]
            with patch.object(search.LOG, "debug"), patch("time.time", return_value=AT):
                found += songs._commit_local_entries(entries)
            with self.subTest(number=number):
                said = records.ask(self.folder / "ocaml", [["scan", str(music), str(ffprobe), AT]])[0].get("ok")
                assert isinstance(said, list), said
                left += len(said)
        ours, theirs = (records.rows(self.folder / side / "radio.sqlite3")["tracks"] for side in ("ocaml", "python"))
        self.assertEqual(ours, theirs)
        self.assertGreater(min(found, left), TREES)

    def planted(self, rng: random.Random, folder: Path, depth: int = 0) -> None:
        for _ in range(rng.randint(1, 6)):
            path = folder / (rng.choice(NAMES) + rng.choice(ENDINGS + ENDINGS[:4] * 3))
            if path.name in (".", "..") or len(path.name.encode()) > 250 or os.path.lexists(path):
                continue
            match rng.randrange(12):
                case 0:
                    path.symlink_to(rng.choice(list(folder.iterdir()) or [folder]))
                case 1:
                    path.mkdir()
                case _:
                    path.write_text(rng.choice(LENGTHS) + rng.choice(("\n", "")))
        for name in rng.sample(FOLDERS, rng.randint(0, 2) if depth < 2 else 0):
            if not os.path.lexists(folder / name):
                (folder / name).mkdir()
                self.planted(rng, folder / name, depth + 1)


if __name__ == "__main__":
    unittest.main()
