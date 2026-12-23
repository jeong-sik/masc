"""A person at masc_tui: what stands on the screen, and the keys that are pressed.

The program runs in a pseudo-terminal of 120x40 and pyte keeps the screen it
paints, so a task reads what a person reads. Keys are counted as they were
counted for the old screens: a key that goes somewhere or chooses is a press,
letters that go into a box are counted apart. Going to a line with the arrows
and taking it is one step, as pointing at it and clicking is on the dashboard.
"""

from __future__ import annotations

import fcntl
import os
import pty
import re
import select
import struct
import subprocess
import termios
import time
from collections.abc import Callable, Mapping, Sequence
from dataclasses import dataclass, field
from pathlib import Path

import pyte

COLUMNS, ROWS = 120, 40
KEYS: Mapping[str, bytes] = {
    "enter": b"\r", "esc": b"\x1b", "tab": b"\t", "back tab": b"\x1b[Z",
    "up": b"\x1b[A", "down": b"\x1b[B", "right": b"\x1b[C", "left": b"\x1b[D"}
# A key shows within the first time or does nothing; then the screen has to stand still for the second.
SHOWS_S, STILL_S, SETTLES_S = 0.8, 0.12, 6.0
MOST_MOVES = 60
STOP_TIMEOUT_S = 10

# One whole sequence: a control sequence, a string to the terminal, or a short escape.
SEQUENCE = re.compile(rb"\x1b(?:\[[0-?]*[ -/]*[@-~]|[\]_P^X].*?(?:\x07|\x1b\\)|(?![\[\]_P^X])[ -/]*[0-~])", re.DOTALL)
# What pyte would write out as letters: strings to the terminal, keyboard modes and cursor shapes.
SKIPPED = re.compile(rb"\x1b[\]_P^X].*?(?:\x07|\x1b\\)|\x1b\[[<=>][0-?]*[ -/]*[@-~]|\x1b\[[0-?]*[ -/]+[@-~]", re.DOTALL)

type Rows = tuple[str, ...]
# Where a line stands on the screen, or `None` while it is not there.
type Find = Callable[[Rows], int | None]


class Stuck(RuntimeError):
    """The screen does not show what the next key needs."""


def whole(data: bytes) -> int:
    """How far `data` goes before a sequence that has not ended yet."""
    at = 0
    while (start := data.find(b"\x1b", at)) >= 0:
        found = SEQUENCE.match(data, start)
        if found is None:
            return start
        at = found.end()
    return len(data)


class Terminal:
    def __init__(self, program: Sequence[str], env: Mapping[str, str], folder: Path) -> None:
        self._end, inner = pty.openpty()
        fcntl.ioctl(inner, termios.TIOCSWINSZ, struct.pack("HHHH", ROWS, COLUMNS, 0, 0))
        self._program = subprocess.Popen(list(program), stdin=inner, stdout=inner, stderr=inner, env=dict(env), cwd=folder,
                                         start_new_session=True)
        os.close(inner)
        self._screen = pyte.Screen(COLUMNS, ROWS)
        self._stream = pyte.ByteStream(self._screen)
        self._held = b""

    def rows(self) -> Rows:
        """The screen, line by line. The second cell of a wide letter holds nothing."""
        cells = self._screen.buffer
        return tuple("".join(cells[y][x].data for x in range(COLUMNS)).rstrip() for y in range(ROWS))

    def read(self, seconds: float) -> None:
        """Takes in what the program paints for so long."""
        until = time.monotonic() + seconds
        while (left := until - time.monotonic()) > 0:
            if not select.select([self._end], [], [], left)[0]:
                return
            try:
                painted = os.read(self._end, 65536)
            except OSError:  # The end of the program closes the other side.
                painted = b""
            if not painted:
                raise Stuck(f"masc_tui ended with {self._program.wait(STOP_TIMEOUT_S)}")
            data = self._held + painted
            end = whole(data)
            self._held = data[end:]
            self._stream.feed(SKIPPED.sub(b"", data[:end]))

    def write(self, keys: bytes) -> None:
        os.write(self._end, keys)

    def stand_still(self, still_s: float = STILL_S, shows_s: float = SHOWS_S) -> None:
        """Reads until the screen has changed and stands still, or has not changed at all. The first line has a clock."""
        before = last = self.rows()[1:]
        began = changed = time.monotonic()
        while (now := time.monotonic()) - began < SETTLES_S:
            self.read(0.03)
            rows = self.rows()[1:]
            if rows != last:
                last, changed = rows, now
            elif now - changed >= (still_s if last != before else shows_s):
                return

    def wait(self, what: str, is_there: Callable[[Rows], bool], seconds: float) -> None:
        until = time.monotonic() + seconds
        while not is_there(self.rows()):
            if time.monotonic() > until:
                raise Stuck(f"{what} did not come within {seconds:.0f} s")
            self.read(0.05)

    def close(self) -> None:
        self._program.terminate()
        try:
            self._program.wait(STOP_TIMEOUT_S)
        except subprocess.TimeoutExpired:
            self._program.kill()
            self._program.wait()
        os.close(self._end)


# --- Lines of the screen ------------------------------------------------------------------------------------------

LIST_STARTS_AT = 2
CURSOR = re.compile(r"^ ▎")
# The box of the window that is open. The line at the bottom of every screen starts further left.
BOX = r"^   › "


def cursor(rows: Rows) -> int | None:
    return next((at for at, row in enumerate(rows) if at >= LIST_STARTS_AT and CURSOR.match(row)), None)


def line(pattern: str, after: Sequence[str] = ()) -> Find:
    """The first line that starts with this, below the first ones that start with each of `after`."""
    def starts(row: str, words: str) -> bool:
        return re.match(words if words.startswith("^") else rf"^ [ ▎]\s*{words}", row) is not None

    def find(rows: Rows) -> int | None:
        at = LIST_STARTS_AT
        for words in (*after, pattern):
            found = next((index for index in range(at, ROWS) if starts(rows[index], words)), None)
            if found is None:
                return None
            at = found + 1
        return at - 1

    return find


# --- A person -----------------------------------------------------------------------------------------------------


@dataclass(slots=True)
class Person:
    terminal: Terminal
    clicks: int = 0
    fields: int = 0
    letters: int = 0
    ops: list[str] = field(default_factory=list)
    trace: list[str] = field(default_factory=list)

    def rows(self) -> Rows:
        return self.terminal.rows()

    def _send(self, name: str, keys: bytes) -> None:
        self.terminal.write(keys)
        self.terminal.stand_still()
        rows = self.rows()
        here = cursor(rows)
        self.trace.append(f"{name:12} {' '.join(rows[here].split()) if here is not None else '(no line is chosen)'}")

    def _strike(self, key: str) -> None:
        self._send(key, KEYS.get(key, key.encode()))

    def _step(self, presses: int) -> None:
        self.clicks += presses
        self.ops.append(f"M K*{presses}")

    def press(self, *keys: str) -> None:
        """Keys that are pressed with one thing in mind."""
        for key in keys:
            self._strike(key)
        self._step(len(keys))

    def type(self, text: str) -> None:
        self._send(f"«{text}»", text.encode())
        self.fields += 1
        self.letters += len(text)
        self.ops.append(f"M K*{len(text)}")

    def paste(self, text: str) -> None:
        """Nobody types a key letter by letter: two keys are held down, and the terminal marks what it puts in."""
        self._send("(pasted)", b"\x1b[200~" + text.encode() + b"\x1b[201~")
        self.fields += 1
        self.ops.append("M K*2")

    def _reach(self, what: str, find: Find, unseen: str = "down") -> int:
        """How many arrows it took to stand on the line. `unseen` is the way to it while it is not on the screen."""
        for moves in range(MOST_MOVES):
            rows = self.rows()
            here, there = cursor(rows), find(rows)
            if here is None:
                raise Stuck(f"no line is chosen, looking for {what}")
            if there == here:
                return moves
            self._strike(unseen if there is None else "up" if there < here else "down")
            now = self.rows()
            if cursor(now) == here and now[here] == rows[here]:
                raise Stuck(f"{what} is not on the list")
        raise Stuck(f"{what} was not reached with {MOST_MOVES} arrows")

    def go(self, what: str, find: Find) -> None:
        if moves := self._reach(what, find):
            self._step(moves)

    def choose(self, what: str, find: Find, then: str = "enter", unseen: str = "down") -> None:
        moves = self._reach(what, find, unseen)
        self._strike(then)
        self._step(moves + 1)

    def turn(self, label: str, wanted: str) -> None:
        """Turns a row of choices, such as `추론 강도  [low]  medium  high`, until this one is in the brackets."""
        moves = 0
        while True:
            chosen, every = choices(self.rows(), label)
            if chosen == wanted:
                break
            if moves == MOST_MOVES or (len(every) > 1 and wanted not in every):
                raise Stuck(f"{label} does not offer {wanted}: {every}")
            back = wanted in every and every.index(wanted) < every.index(chosen)
            self._strike("left" if back else "right")
            moves += 1
        if moves:
            self._step(moves)


def choices(rows: Rows, label: str) -> tuple[str, tuple[str, ...]]:
    """The one in the brackets, and all that are shown. A narrow window shows only the first and a count."""
    row = next((row for row in rows if re.match(rf"^   {label}\s", row)), None)
    if row is None:
        raise Stuck(f"there is no row «{label}»")
    every = tuple(part.strip("[]") for part in re.split(r"\s{2,}", row.strip().removeprefix(label).strip())
                  if not re.fullmatch(r"\d+/\d+", part))
    found = re.search(r"\[(.+?)\]", row)
    if found is None:
        raise Stuck(f"nothing is chosen in «{row.strip()}»")
    return found[1], every
