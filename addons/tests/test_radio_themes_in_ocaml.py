"""The recordings a radio station made for itself, as Python (addons/radio/programme_music.py)
and OCaml (Radio_sounds.Themes) read the list of them, choose one and leave it for a voice."""
from __future__ import annotations

import asyncio
from collections import Counter
from collections.abc import Callable
import hashlib
from pathlib import Path
import random
import shutil
import sys
import tempfile
from types import SimpleNamespace
import unittest

HERE = Path(__file__).resolve().parent
sys.path[:0] = [str(HERE), str(HERE.parent), str(HERE.parent / "radio")]
from programme_music import Cue, Opening, ProgrammeMusic, Signal  # noqa: E402
import test_radio_station_in_ocaml as stations  # noqa: E402
import test_radio_store_in_ocaml as records  # noqa: E402
from test_radio_briefs_in_ocaml import Driver  # noqa: E402

type Json = str | int | float | bool | None | list[Json] | dict[str, Json]
type Row = dict[str, Json]
type Rows = dict[str, list[Row]]

STATIONS = 60
FRAME = bytes.fromhex("fffb9000") + bytes(413)
FRAME_SECONDS = 1152 / 44_100
CHANNELS = ("main", "cinema", "night-2")
SHOWS = ("새벽의 시네마", "Night", "아침 뉴스")
START = 1_800_000_000.25
# So near to a beat the two may take it for the one before or after.
NEAR = 1e-4
NOBODY = "theme-" + "0" * 64 + ".mp3"


def told(cue: Cue) -> Row:
    match cue.timing:
        case Opening(talk_at=mark):
            return {"kind": "opening", "talk_at": mark}
        case Signal(beat=beat):
            return {"kind": "signal", "beat_seconds": beat}
        case other:
            raise AssertionError(other)


def shown(cue: Cue | None) -> Json:
    return cue and [cue.channel, cue.title, cue.filename, cue.sha256, cue.seconds, told(cue)]


def rounded(value: Json) -> Json:
    match value:
        case float():
            return round(value, 6)
        case list():
            return [rounded(item) for item in value]
        case dict():
            return {key: rounded(item) for key, item in value.items()}
        case _:
            return value


class Home:
    """What the operator has approved, and the two stations that read it."""

    def __init__(self, folder: Path, driver: Driver) -> None:
        self.driver, self.spoiled = driver, False
        self.manifest, self.masters = folder / "programme-music.toml", folder / "programme-music"
        self.sounds = folder / "python", folder / "ocaml"
        for made in (self.masters, *self.sounds):
            made.mkdir(parents=True, mode=0o700)
        self.python = ProgrammeMusic(SimpleNamespace(data_dir=folder), SimpleNamespace(
            audio_dir=self.sounds[0], heard_song=lambda _: None, credit_signal_masters=lambda _: None))
        self.ask("themes", str(self.manifest), str(self.sounds[1]))

    def ask(self, *request: Json) -> Json:
        answer = self.driver.ask(list(request))
        if "refused" in answer:
            raise LookupError(answer["refused"])
        return answer["ok"]

    def master(self, frames: int) -> str:
        sound = FRAME * frames
        digest = hashlib.sha256(sound).hexdigest()
        (self.masters / f"{digest}.mp3").write_bytes(sound)
        return digest

    def lists(self, rows: Rows, owned: str = "station_owned = true\n") -> None:
        parts = [f"\n[[{kind}]]\n" + "".join(f"{key} = {stations.toml(value)}\n" for key, value in row.items())
                 for kind, some in rows.items() for row in some]
        self.writes(owned + "".join(parts))

    def writes(self, text: str) -> None:
        fresh = self.manifest.with_suffix(".next")
        fresh.write_text(text)
        fresh.replace(self.manifest)

    def refreshed(self) -> tuple[Json, Json]:
        asyncio.run(self.python.refresh())
        theirs = None if self.python.error else [shown(cue) for cue in self.python.library.values()]
        try:
            return rounded(theirs), rounded(self.ask("refresh themes"))
        except LookupError:
            return rounded(theirs), None

    def announced(self, channel: str, programme: tuple[int, str] | None) -> tuple[Json, Json]:
        show = programme and SimpleNamespace(start_hour=programme[0], title=programme[1])
        theirs = [shown(self.python.lookup(channel, show=show)), self.python.status(channel, show)]
        return rounded(theirs), rounded(self.ask("announcing", channel, programme and list(programme)))

    def left(self, file: str | None, stops: float, now: float) -> tuple[float, Json]:
        playing = {"id": "it", "audio_file": file, "started_at": START, "ends_at": stops}
        return self.python.next_handoff(playing, now), self.ask("leaves", file, START, stops, now)


def opening(sha256: str, channel: str = "main", hour: int = 9, talk_at: Json = 2.5) -> Row:
    return {"channel": channel, "title": "문이 열리면", "sha256": sha256, "start_hour": hour, "programme": SHOWS[0],
            "talk_at": talk_at}


def signal(sha256: str, channel: str = "main", bpm: Json = 86) -> Row:
    return {"channel": channel, "title": "주파수 24", "sha256": sha256, "bpm": bpm}


def some_list(rng: random.Random, home: Home) -> Rows:
    masters = [home.master(rng.randint(60, 400)) for _ in range(4)]
    openings = [
        opening(rng.choice(masters), channel, hour, rng.choice((1, 0.75, 1.5)))
        | {"programme": rng.choice(SHOWS), "title": rng.choice(("문이 열리면", " Cafe\u0301 ", "doors"))}
        for channel in CHANNELS for hour in rng.sample((0, 6, 9, 23), rng.randint(0, 2))]
    signals = [signal(master, channel, rng.choice((86, 68, 120.5, 61)))
               for channel in CHANNELS for master in rng.sample(sorted(set(masters)), rng.randint(0, 2))]
    return {"signal": signals, "opening": openings} if rng.random() < 0.5 else {"opening": openings, "signal": signals}


def without(row: Row, key: str) -> Row:
    return {name: value for name, value in row.items() if name != key}


@unittest.skipUnless(shutil.which(records.PROGRAM), f"{records.PROGRAM} is not built")
class ThemesInOcaml(unittest.TestCase):
    def setUp(self) -> None:
        folder = tempfile.TemporaryDirectory()
        self.addCleanup(folder.cleanup)
        self.folder = Path(folder.name).resolve()
        self.driver = Driver(self.folder / "records")
        self.addCleanup(self.driver.close)

    def home(self, name: str) -> Home:
        return Home(self.folder / name, self.driver)

    def test_the_same_recordings_are_announced(self) -> None:
        rng, seen = random.Random(26_120), Counter[str]()
        for number in range(STATIONS):
            home = self.home(f"station{number}")
            with self.subTest(station=number):
                for _ in range(3):
                    self.changes(rng, home, seen)
                    self.looks(rng, home, seen)
        for what in ("listed", "nothing listed", "opening", "signal", "not read yet", "another copy", "no copy",
                     "at a beat", "at the end", "from its point", "no recording"):
            self.assertGreater(seen[what], 8, (what, seen))

    def changes(self, rng: random.Random, home: Home, seen: Counter[str]) -> None:
        if home.spoiled:
            # The same list again brings the copies back.
            home.writes(home.manifest.read_text())
            home.spoiled = False
        elif rng.random() < 0.8:
            home.lists(some_list(rng, home))
        elif home.manifest.exists():
            home.manifest.unlink()
        if home.python.library and rng.random() < 0.2:
            # Nobody gives a list that was not read yet.
            seen["not read yet"] += 1
            self.looks(rng, home, seen)
        theirs, mine = home.refreshed()
        self.assertEqual(mine, theirs)
        seen["listed" if theirs else "nothing listed"] += 1
        self.assertEqual(*({file.name: file.read_bytes() for file in folder.iterdir()} for folder in home.sounds))
        if home.python.library and rng.random() < 0.3:
            file = rng.choice(sorted(home.python.library))
            home.spoiled = True
            for copy in (folder / file for folder in home.sounds):
                if seen["another copy"] < seen["no copy"]:
                    copy.write_bytes(copy.read_bytes()[::-1])
                else:
                    copy.unlink()
            seen["another copy" if seen["another copy"] < seen["no copy"] else "no copy"] += 1

    def looks(self, rng: random.Random, home: Home, seen: Counter[str]) -> None:
        for channel in CHANNELS:
            for programme in (None, *((hour, rng.choice(SHOWS)) for hour in (0, 6, 9, 23))):
                theirs, mine = home.announced(channel, programme)
                self.assertEqual(mine, theirs)
                assert isinstance(theirs, list)
                if theirs[0]:
                    seen["opening" if programme else "signal"] += 1
        for file in (*home.python.library, NOBODY, None):
            self.leaves(rng, home, file, seen)

    def leaves(self, rng: random.Random, home: Home, file: str | None, seen: Counter[str]) -> None:
        cue = home.python.library.get(file) if file else None
        lasts = cue.seconds if cue else 9.0
        for _ in range(4):
            stops, now = START + rng.choice((lasts, rng.uniform(0, lasts))), START + rng.uniform(0, lasts + 1)
            if cue and isinstance(cue.timing, Signal):
                into_beat = (now - START) % cue.timing.beat
                if min(into_beat, cue.timing.beat - into_beat) < NEAR:
                    continue
            theirs, mine = home.left(file, stops, now)
            assert isinstance(mine, float)
            self.assertAlmostEqual(mine, theirs, delta=1e-6)
            self.assertGreaterEqual(mine, now)
            if cue is None:
                seen["no recording"] += 1
            elif theirs == max(now, stops):
                self.assertEqual(mine, theirs)
                seen["at the end"] += 1
            elif theirs > now:
                seen["at a beat" if isinstance(cue.timing, Signal) else "from its point"] += 1

    def test_the_same_mistakes_refuse_the_whole_list(self) -> None:
        home = self.home("station")
        one, other = home.master(300), home.master(301)
        good, sign = opening(one), signal(other)
        lists: list[tuple[str, Rows]] = [
            (f"{key} is missing", {kind: [without(row, key)]})
            for kind, row in (("opening", good), ("signal", sign)) for key in row]
        lists += [(f"{key} = {value!r}", {kind: [row | {key: value}]}) for kind, row, wrong in (
            ("opening", good, {
                "start_hour": (-1, 24, 9.0, "9", True), "talk_at": (0, -1.0, 7.9, 900, "2.5", True, float("nan")),
                "programme": ("", " ", "줄\n바꿈", "가" * 161, 5), "title": ("가" * 161, 3), "bpm": (86,),
                "channel": ("Main", "", 3, "two words"), "sha256": (one[:-1], one.upper(), "0" * 64, 7),
                "ends": (9,)}),
            ("signal", sign, {
                "bpm": (0, -86, 7.0, float("inf"), float("nan"), "86", False), "talk_at": (2.5,),
                "sha256": (other[1:], "f" * 64)}),
        ) for key, values in wrong.items() for value in values]
        lists += [
            ("two openings at one hour", {"opening": [good, opening(other)]}),
            ("one signal twice", {"signal": [sign, sign | {"title": "again"}]}),
            ("another kind", {"closing": [good]}),
            ("a mistake after a good one", {"opening": [good], "signal": [sign, signal(one, bpm=0)]})]
        for name, rows in lists:
            with self.subTest(name):
                self.refuses(home, lambda: home.lists(rows), good, sign)
        texts = ("station_owned = false\n", "", "station_owned = 1\n", "station_owned = true\nopening = 3\n",
                 "station_owned = true\nsignal = [3]\n", "station_owned = true\n[opening]\nchannel = 'main'\n",
                 "station_owned = \n", "station_owned = true\n#" + "x" * 512 * 1024)
        for text in texts:
            with self.subTest(text[:40]):
                self.refuses(home, lambda: home.writes(text), good, sign)

    def refuses(self, home: Home, spoil: Callable[[], None], *good: Row) -> None:
        """A list with a mistake leaves nothing of the good one before it."""
        home.lists({"opening": [good[0]], "signal": [good[1]]})
        theirs, mine = home.refreshed()
        self.assertEqual(mine, theirs)
        assert isinstance(theirs, list)
        self.assertEqual(len(theirs), 2)
        files = [str(cue[2]) for cue in theirs if isinstance(cue, list)]
        spoil()
        self.assertEqual(home.refreshed(), (None, None))
        for file in files:
            self.assertEqual(home.left(file, START + 5, START + 1), (START + 5, START + 5))
        theirs, mine = home.announced("main", None)
        self.assertEqual(mine, theirs)
        self.assertEqual(theirs, [None, {"error": True}])

    def test_the_same_files_are_not_trusted(self) -> None:
        home = self.home("station")
        one, other = home.master(300), home.master(301)
        master = home.masters / f"{one}.mp3"
        sound = master.read_bytes()

        def linked() -> None:
            master.unlink()
            master.symlink_to(home.masters / f"{other}.mp3")

        def not_a_sound() -> None:
            text = b"not a sound"
            digest = hashlib.sha256(text).hexdigest()
            (home.masters / f"{digest}.mp3").write_bytes(text)
            home.lists({"signal": [signal(digest)]})

        def linked_list() -> None:
            home.manifest.rename(home.manifest.with_suffix(".old"))
            home.manifest.symlink_to(home.manifest.with_suffix(".old"))

        for name, spoil in (
                ("other contents", lambda: master.write_bytes(sound[:-1] + b"x")), ("a link", linked),
                ("others can write it", lambda: master.chmod(0o666)), ("not a sound", not_a_sound),
                ("others can write the folder", lambda: home.masters.chmod(0o777)), ("a linked list", linked_list),
                ("others can write the list", lambda: home.manifest.chmod(0o666))):
            with self.subTest(name):
                def spoiled(spoil: Callable[[], object] = spoil) -> None:
                    home.lists({"opening": [opening(one)]})
                    spoil()

                self.refuses(home, spoiled, opening(one), signal(other))
                home.masters.chmod(0o700)
                home.manifest.unlink()
                master.unlink()
                master.write_bytes(sound)

    def test_backgrounds_take_turns(self) -> None:
        # The Python station has none before stage 2 of its clock, so this has no comparison.
        home = self.home("station")
        masters = [home.master(frames) for frames in (100, 200, 300)]
        rows = [{"channel": "main", "title": f"{number}", "sha256": master} for number, master in enumerate(masters)]
        sign = signal(masters[0], "cinema")
        home.lists({"ambience": rows, "signal": [sign, signal(masters[0])]})
        listed = home.ask("refresh themes")
        assert isinstance(listed, list)
        cues = {str(cue[1]): cue for cue in listed if isinstance(cue, list) and cue[5] == {"kind": "ambience"}}
        files = [str(cues[title][2]) for title in "012"]

        def after(last: str | None, channel: str = "main") -> Json:
            found = home.ask("background", channel, last)
            return found[2] if isinstance(found, list) else found

        self.assertEqual([after(last) for last in (None, *files, NOBODY)], [files[0], *files[1:], files[0], files[0]])
        self.assertIsNone(after(None, "cinema"))
        for left, wanted in ((1, [files[0], files[2], files[2], files[0]]), (2, [files[0]] * 4), (0, [None] * 4)):
            (home.sounds[1] / files[left]).unlink()
            self.assertEqual([after(last) for last in (None, *files)], wanted)
        found = home.ask("announcing", "main", None)
        assert isinstance(found, list) and isinstance(found[1], dict)
        self.assertEqual(rounded(found[1]["ambience"]), [
            {"title": str(number), "seconds": round(frames * FRAME_SECONDS, 6)}
            for number, frames in enumerate((100, 200, 300))])
        # A voice does not wait for its end.
        self.assertEqual(home.ask("leaves", files[0], START, START + 3, START + 1.5), START + 1.5)
        home.lists({"ambience": rows[:1]})
        self.assertIsNone(after(None))
        home.ask("refresh themes")
        self.assertEqual([after(last) for last in (None, *files)], [files[0]] * 4)
        for wrong in ({"bpm": 86}, {"title": ""}, {"sha256": "0" * 64}):
            home.lists({"ambience": [rows[0], rows[1] | wrong]})
            with self.assertRaises(LookupError):
                home.ask("refresh themes")
            self.assertIsNone(after(None))


if __name__ == "__main__":
    unittest.main()
