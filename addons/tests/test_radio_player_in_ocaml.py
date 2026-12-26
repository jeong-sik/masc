"""Spotify's player on this computer starts and stops alike with both stations."""

from __future__ import annotations

from collections.abc import Callable, Iterator
from contextlib import contextmanager
import os
from pathlib import Path
import random
import shutil
import sys
import tempfile
import time
import unittest

HERE = Path(__file__).resolve().parent
sys.path[:0] = [str(HERE), str(HERE.parent / "radio"), str(HERE.parent)]

import test_radio_store_in_ocaml as records  # noqa: E402
from inputs import Refusal  # noqa: E402
from spotify_bridge import Soloist, SpotifySync  # noqa: E402

EVENINGS = 12
STEPS = 14
NAME = "Station 24"
# It tells who it is and what it was asked. The song says how it behaves.
PROGRAM = """#!/bin/sh
case "$*" in *deaf*) trap ': > "$0.term"' TERM ;; esac
printf '%s|%s|%s\\n' "$$" "$PWD" "$*" >> "$0.log"
: > "$0.runs"
case "$*" in
  *short*) exit 3 ;;
  *deaf*) while :; do sleep 0.05; done ;;
esac
exec sleep 60
"""


def song(name: str) -> str:
    return "spotify:track:" + name.ljust(22, "0")


SONGS = (song("one"), song("other"), song("short"))
PATIENCE = 10.0
IT_RUNS: list[object] = ["it runs", "soloist.runs"]


def paired(folder: Path, *, cache: bool = True) -> Path:
    folder.mkdir(mode=0o700)
    program = folder / "soloist"
    program.write_text(PROGRAM)
    program.chmod(0o700)
    for name in ("data", "cache")[:1 + cache]:
        (folder / name).mkdir(mode=0o700)
    return folder


def started(folder: Path) -> list[list[str]]:
    """Every program that ran: its number, its folder and its arguments."""
    log = folder / "soloist.log"
    lines = log.read_text().splitlines() if log.exists() else []
    return [line.replace(str(folder), "<folder>").split("|") for line in lines]


class Python:
    def __init__(self, folder: Path) -> None:
        self.sync, self.seen = SpotifySync(Soloist(folder, device_name=NAME)), list[str]()

    def number(self, attempt: str) -> int:
        if attempt not in self.seen:
            self.seen.append(attempt)
        return self.seen.index(attempt)

    def step(self, step: list[object]) -> object:
        match step:
            case ["play", str() as key, str() as uri, bool() as again]:
                try:
                    said = self.sync.sync(key, uri, force=again)
                except Refusal:
                    return "refused"
                return [self.number(said["attempt_id"]), said.get("unchanged", False)]
            case ["stop"]:
                self.sync.stop()
            case ["ended"]:
                return self.ended()
            case ["at the end"]:
                limit = time.monotonic() + PATIENCE
                while (attempt := self.ended()) is None and time.monotonic() < limit:
                    time.sleep(0.01)
                return attempt
            case ["rename", str() as here, str() as there]:
                os.rename(here, there)
            case ["it runs", str() as sign]:
                limit = time.monotonic() + PATIENCE
                while not os.path.exists(sign) and time.monotonic() < limit:
                    time.sleep(0.01)
                os.remove(sign)
            case _:
                raise AssertionError(step)
        return None

    def ended(self) -> int | None:
        attempt = self.sync.ended_native_attempt()
        return None if attempt is None else self.number(attempt)


def evening(rng: random.Random) -> Iterator[list[object]]:
    """What a page asks for. A program that ends by itself is awaited, so that both stations have seen it."""
    here, key, uri = True, "seg:1", SONGS[0]
    for _ in range(STEPS):
        kind = rng.random()
        if kind < 0.65:
            if rng.random() < 0.6:
                key, uri = rng.choice((("seg:2" if key == "seg:1" else "seg:1", uri), (key, rng.choice(SONGS))))
            yield ["play", key, uri, rng.random() < 0.3]
            if here and uri == SONGS[-1]:
                yield ["at the end"]
        elif kind < 0.8:
            yield ["stop"]
        elif kind < 0.9:
            here = not here
            yield ["rename", *(("soloist", "gone") if not here else ("gone", "soloist"))]
        yield ["ended"]


def in_folder(step: list[object], folder: Path) -> list[object]:
    return [step[0], *(str(folder / str(name)) for name in step[1:])] if step[0] in ("rename", "it runs") else step


@unittest.skipUnless(shutil.which(records.PROGRAM), "radio-store-driver is not on PATH")
class PlayerInOcaml(unittest.TestCase):
    def setUp(self) -> None:
        home = tempfile.TemporaryDirectory()
        self.addCleanup(home.cleanup)
        self.home = Path(home.name).resolve()

    def by_ocaml(self, folder: Path, steps: list[list[object]]) -> dict[str, object]:
        [said] = records.ask(self.home / "state", [["player", str(folder), NAME, steps]])
        return said

    @contextmanager
    def by_python(self, folder: Path) -> Iterator[Python]:
        python = Python(folder)
        try:
            yield python
        finally:
            python.sync.stop()

    def nothing_plays(self, folder: Path) -> None:
        for number, *_ in started(folder):
            with self.assertRaises(ProcessLookupError):
                os.kill(int(number), 0)

    def alike(self, name: str, steps: list[list[object]]) -> None:
        """What both stations did, and that they started the same programs."""
        one, other = (paired(self.home / f"{name}-{side}") for side in ("python", "ocaml"))
        done: list[tuple[list[object], object]] = []
        with self.by_python(one) as python:
            for step in steps:
                answer = python.step(in_folder(step, one))
                done.append((step, answer))
                if isinstance(answer, list) and not answer[1]:
                    # A program that is stopped earlier would not have told of itself.
                    done.append((IT_RUNS, python.step(in_folder(IT_RUNS, one))))
        said = self.by_ocaml(other, [in_folder(step, other) for step, _ in done])
        self.assertEqual(said, {"ok": [answer for _, answer in done]})
        self.assertEqual([told[1:] for told in started(other)], [told[1:] for told in started(one)])
        self.nothing_plays(other)

    def test_the_same_evening_plays_the_same(self) -> None:
        for number in range(EVENINGS):
            with self.subTest(evening=number):
                self.alike(str(number), list(evening(random.Random(70_100 + number))))

    def test_only_a_successful_replacement_supersedes_the_attempt(self) -> None:
        folder = paired(self.home / "attempts")
        play = ["play", "seg:1", SONGS[0], False]
        retry = ["play", "seg:1", SONGS[0], True]
        steps = [
            play, IT_RUNS, play, ["play", "seg:1", "apple:12345", False], play,
            retry, IT_RUNS, ["rename", "soloist", "gone"], retry, ["ended"],
            ["rename", "gone", "soloist"], play, IT_RUNS, ["stop"], ["ended"],
        ]
        result = self.by_ocaml(folder, [in_folder(step, folder) for step in steps])
        self.assertEqual(result, {"ok": [
            [0, False], None, [0, True], "refused", [0, True],
            [1, False], None, None, "refused", 1,
            None, [2, False], None, None, None,
        ]})
        self.nothing_plays(folder)

    def test_a_changed_entry_is_checked_at_launch(self) -> None:
        folder = paired(self.home / "changed")
        (folder / "untrusted").symlink_to(folder / "old")
        steps = [["rename", "soloist", "old"], ["rename", "untrusted", "soloist"],
                 ["play", "seg:1", SONGS[0], False]]
        result = self.by_ocaml(folder, [in_folder(step, folder) for step in steps])
        self.assertEqual(result, {"ok": [None, None, "refused"]})
        self.assertEqual(started(folder), [])

    def test_a_program_that_does_not_listen_is_killed(self) -> None:
        self.alike("deaf", [["play", "seg:1", song("deaf"), False], ["play", "seg:2", SONGS[0], False], ["ended"]])

    def test_cancelled_replacement_still_reaps_the_previous_player(self) -> None:
        folder = paired(self.home / "cancelled-replacement")
        steps = [
            ["play", "seg:1", song("deaf"), False], IT_RUNS,
            ["cancel replacement", "seg:2", SONGS[0], str(folder / "soloist.term")], ["at the end"],
        ]
        self.assertEqual(
            self.by_ocaml(folder, [in_folder(step, folder) for step in steps]),
            {"ok": [[0, False], None, "cancelled", 0]},
        )
        self.assertEqual(len(started(folder)), 1)
        self.nothing_plays(folder)

    def test_cancelled_stop_cannot_resume_the_same_attempt(self) -> None:
        folder = paired(self.home / "cancelled-stop")
        play = ["play", "seg:1", song("deaf"), False]
        steps = [
            play, IT_RUNS, ["cancel stop", str(folder / "soloist.term")],
            ["ended"], play, IT_RUNS, ["ended"],
        ]
        self.assertEqual(
            self.by_ocaml(folder, [in_folder(step, folder) for step in steps]),
            {"ok": [[0, False], None, "cancelled", None, [1, False], None, None]},
        )
        self.nothing_plays(folder)

    def test_nobody_hears_of_the_last_song_while_the_next_one_starts(self) -> None:
        folder = paired(self.home / "looks")
        steps: list[list[object]] = [
            ["play", "seg:1", SONGS[-1], False], ["at the end"], ["play and look", "seg:2", SONGS[0]], ["ended"]]
        self.assertEqual(self.by_ocaml(folder, steps), {"ok": [[0, False], 0, [[1, False], None], None]})

    def test_a_folder_of_somebody_else_is_refused(self) -> None:
        def becomes_a_link(name: str) -> Callable[[Path], object]:
            def change(folder: Path) -> None:
                (folder / name).rename(folder / "moved")
                (folder / name).symlink_to(folder / "moved")
            return change

        def becomes_a_file(name: str) -> Callable[[Path], object]:
            def change(folder: Path) -> None:
                (folder / name).rmdir()
                (folder / name).write_text("")
            return change

        changes: dict[str, Callable[[Path], object]] = {
            "others can look into it": lambda folder: folder.chmod(0o750),
            "it is not there": lambda folder: folder.rename(folder.with_suffix(".old")),
            "no program": lambda folder: (folder / "soloist").unlink(),
            "a program that cannot run": lambda folder: (folder / "soloist").chmod(0o600),
            "a program that others can write": lambda folder: (folder / "soloist").chmod(0o720),
            "no data": lambda folder: (folder / "data").rmdir(),
            **{f"{name} is a link": becomes_a_link(name) for name in ("soloist", "data", "cache")},
            **{f"{name} is a file": becomes_a_file(name) for name in ("data", "cache")},
            **{f"others can write {name}": lambda folder, name=name: (folder / name).chmod(0o702)
               for name in ("data", "cache")},
        }
        for name, change in changes.items():
            with self.subTest(name):
                folder = paired(self.home / name)
                self.assertEqual(self.by_ocaml(folder, []), {"ok": []})
                change(folder)
                with self.assertRaises(Refusal):
                    Soloist(folder)
                self.assertEqual(list(self.by_ocaml(folder, [])), ["refused"])
        folder = paired(self.home / "new", cache=False)
        Soloist(folder)
        self.assertEqual(self.by_ocaml(folder, []), {"ok": []})
        self.assertEqual(self.by_ocaml(folder, [["play", "seg:1", "dQw4w9WgXcQ", False]]), {"ok": ["refused"]})


if __name__ == "__main__":
    unittest.main()
