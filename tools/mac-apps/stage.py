"""What check.py works with: the worker as masc calls it, the apps that write down what reaches them, and a report."""

from __future__ import annotations

import base64
import contextlib
import ctypes
import itertools
import json
import plistlib
import re
import shutil
import struct
import subprocess
import sys
import time
import tomllib
from collections.abc import Callable, Iterator, Mapping
from dataclasses import dataclass
from pathlib import Path
from typing import NamedTuple, TypeAlias, cast

HERE = Path(__file__).parent
PACKAGE = HERE.parent.parent / "addons" / "mac-apps"

ALERTS = "UserNotificationCenter"
"""The app that asks for macOS itself."""
ASKS_FOR_PASSWORDS, OVER_ALL = "SecurityAgent", 1000
"""The one that does so for a password, and the layer of its window."""

Row: TypeAlias = Mapping[str, object]


def rows_in(value: object) -> list[Row]:
    return [cast(Row, row) for row in cast("list[object]", value)] if isinstance(value, list) else []


def row_in(value: object) -> Row:
    return cast(Row, value) if isinstance(value, dict) else {}


class Spot(NamedTuple):
    x: float
    y: float


Place: TypeAlias = "int | Spot"
"""An element by its number, or a place in the window."""


def place(at: Place) -> Row:
    return {"element": at} if isinstance(at, int) else {"x": at.x, "y": at.y}


def step(kind: str, **more: object) -> Row:
    return {"kind": kind, **more}


def click(at: Place, **more: object) -> Row:
    return step("click", **place(at), **more)


def write(text: str) -> Row:
    return step("keyboard.type", text=text)


def press(key: str, **more: object) -> Row:
    return step("keyboard.press", key=key, **more)


def choose(*path: str, **more: object) -> Row:
    return step("menu", path=list(path), **more)


# -- What a picture shows.

Colour: TypeAlias = tuple[int, int, int]
RED: Colour = (255, 0, 0)
GREEN: Colour = (0, 204, 0)
BLUE: Colour = (0, 0, 255)

ALIKE = 40
"""macOS draws a colour with slightly other numbers than the app gave."""


def lines_of(picture: Path) -> tuple[list[bytes], int]:
    """From the top, and how many bytes a dot has in them. Its blue, green and red come first."""
    bitmap = picture.with_suffix(".bmp")
    subprocess.run(["sips", "-s", "format", "bmp", picture, "--out", bitmap], check=True, stdout=subprocess.DEVNULL)
    data = bitmap.read_bytes()
    bitmap.unlink()
    start, *_ = cast("tuple[int]", struct.unpack_from("<I", data, 10))
    width, height, _, bits = cast("tuple[int, int, int, int]", struct.unpack_from("<iiHH", data, 18))
    dot, length = bits // 8, (width * bits + 31) // 32 * 4
    lines = [data[at:at + width * dot] for at in range(start, start + abs(height) * length, length)]
    return lines if height < 0 else lines[::-1], dot


def middle_of(picture: Path, colour: Colour) -> Spot | None:
    """The middle of all that has this colour."""
    lines, dot = lines_of(picture)
    red, green, blue = colour
    found = [
        (at // dot, y)
        for y, line in enumerate(lines)
        for at in range(0, len(line), dot)
        if abs(line[at] - blue) < ALIKE and abs(line[at + 1] - green) < ALIKE and abs(line[at + 2] - red) < ALIKE
    ]
    if len(found) < 10:
        return None
    return Spot(sum(x for x, _ in found) / len(found) + 0.5, sum(y for _, y in found) / len(found) + 0.5)


def is_plain(picture: Path) -> bool:
    """Whether all of it has one colour."""
    lines, dot = lines_of(picture)
    shades = [b"".join(line[part::dot] for line in lines) for part in range(3)]
    return all(max(shade) - min(shade) < ALIKE for shade in shades)


# -- The worker.


class Missing(Exception):
    """An answer has not told of what a scenario goes on with."""


@dataclass(frozen=True, slots=True)
class Answer:
    words: str
    pictures: tuple[Path, ...]
    record: Row
    refused: bool
    seconds: float

    def tells(self, called: str) -> bool:
        return f"] {called}" in self.words

    def number(self, called: str) -> int:
        found = re.search(rf"\[(\d+)\] {re.escape(called)}", self.words)
        if found is None:
            raise Missing(f"no list has {called} in:\n{self.words}")
        return int(found[1])

    def named(self, name: str) -> int:
        """Whatever kind of element it is."""
        found = re.search(rf'\[(\d+)\] [a-z ]+ "{re.escape(name)}"', self.words)
        if found is None:
            raise Missing(f"no list has anything called {name} in:\n{self.words}")
        return int(found[1])

    def place(self, name: str) -> Spot:
        """Where the first element with this name is."""
        found = re.search(rf'\[\d+\] [a-z ]+ "{re.escape(name)}"[^\n]*? at (\d+),(\d+)', self.words)
        if found is None:
            raise Missing(f"no list says where {name} is in:\n{self.words}")
        return Spot(int(found[1]), int(found[2]))

    def holding(self, value: str) -> int:
        """One without a name."""
        found = re.search(rf'\[(\d+)\] [^\n]* = "{re.escape(value)}"', self.words)
        if found is None:
            raise Missing(f"nothing holds {value} in:\n{self.words}")
        return int(found[1])

    @property
    def window(self) -> int:
        """Where a run has ended, or what a look is of."""
        found = re.search(r"Now window (\d+)", self.words) or re.search(r"[Ww]indow (\d+)", self.words)
        if found is None:
            raise Missing(f"no window in:\n{self.words}")
        return int(found[1])

    @property
    def failure(self) -> str | None:
        failure = row_in(self.record.get("failure"))
        return self.words if self.refused else cast("str | None", failure.get("message"))

    @property
    def doubts(self) -> list[object]:
        return [row["doubt"] for row in rows_in(self.record.get("completed")) if "doubt" in row]

    @property
    def done(self) -> list[str]:
        """What each step that is done says of itself."""
        return re.findall(r"^\d+ .+", self.words, re.MULTILINE)


@dataclass(frozen=True, slots=True)
class Pending:
    tool: str
    result: Row
    began: float


def ticket_of(result: Row) -> object | None:
    """To wait with, for a call that goes on."""
    return row_in(result.get("_meta")).get("io.github.jeong-sik/masc.unfinished-call")


class Worker:
    """masc-addon-worker mac-apps, asked as masc asks it."""

    def __init__(self, program: Path, out: Path, *, numbers: Iterator[int], errors: int | None = None) -> None:
        """What it says of errors goes into a file, unless somebody wants it."""
        self.program, self.out = program, out
        command = cast("list[str]", tomllib.loads((PACKAGE / "lane.toml").read_text())["command"])
        self.process = subprocess.Popen(
            [program, *command[1:]], stdin=subprocess.PIPE, stdout=subprocess.PIPE,
            stderr=(out / "worker.stderr").open("ab") if errors is None else errors,
        )
        self.ids = itertools.count(1)
        self.answers = numbers
        self.ask("initialize", {
            "protocolVersion": "2025-06-18", "capabilities": {}, "clientInfo": {"name": "check", "version": "1"},
        })
        self.tell({"method": "notifications/initialized"})

    def successor(self, *, errors: int | None = None) -> Worker:
        """Request ids belong to one process. Answer files belong to the entire check."""
        return Worker(self.program, self.out, numbers=self.answers, errors=errors)

    def tell(self, message: Row) -> None:
        assert self.process.stdin
        self.process.stdin.write(json.dumps({"jsonrpc": "2.0", **message}).encode() + b"\n")
        self.process.stdin.flush()

    def ask(self, method: str, params: Row) -> Row:
        assert self.process.stdout
        number = next(self.ids)
        self.tell({"id": number, "method": method, "params": params})
        for line in self.process.stdout:
            message = row_in(json.loads(line))
            if message.get("id") == number:
                if "error" in message:
                    raise RuntimeError(f"{method}: {message['error']}")
                return row_in(message["result"])
        raise RuntimeError(f"the worker ended with {self.process.wait()}: {(self.out / 'worker.stderr').read_text()}")

    def tool(self, name: str, arguments: Row) -> Row:
        return self.ask("tools/call", {"name": name, "arguments": arguments})

    def begin(self, tool: str, arguments: Row, keeper: str) -> Pending:
        began = time.monotonic()
        caller = {"kind": "keeper", "name": keeper}
        return Pending(tool, self.tool("lane_call", {"tool": tool, "arguments": arguments, "caller": caller}), began)

    def explain(self, tool: str, arguments: Row) -> Row:
        """What whoever approves this call reads of it."""
        caller = {"kind": "keeper", "name": "ada"}
        told = self.tool("lane_explain", {"tool": tool, "arguments": arguments, "caller": caller})
        if "structuredContent" not in told or told.get("isError") is True:
            raise Missing(f"nothing explains {arguments}: {told}")
        return row_in(told["structuredContent"])

    def finish(self, call: Pending) -> Answer:
        result = call.result
        while (ticket := ticket_of(result)) is not None:
            result = self.tool("lane_wait", {"ticket": ticket})
        seconds = time.monotonic() - call.began
        content, name = rows_in(result.get("content")), f"{next(self.answers):03d}"
        words = "\n".join(str(block["text"]) for block in content if block["type"] == "text")
        pictures: list[Path] = []
        for block in content:
            if block["type"] == "image":
                pictures.append(self.out / f"{name}-{len(pictures) + 1}.png")
                with pictures[-1].open("xb") as image:
                    image.write(base64.b64decode(str(block["data"])))
        record = row_in(result.get("structuredContent"))
        with (self.out / f"{name}.txt").open("x") as answer:
            answer.write(f"{words}\n\n{json.dumps(record, ensure_ascii=False, indent=1)}\n")
        print(f"  {name} {call.tool} {seconds:.2f}s", flush=True)
        return Answer(words, tuple(pictures), record, result.get("isError") is True, seconds)

    def call(self, tool: str, arguments: Row, keeper: str = "ada") -> Answer:
        return self.finish(self.begin(tool, arguments, keeper))

    def look(self, window: int, **more: object) -> Answer:
        return self.call("mac_look", {"window": window, **more})

    def run(self, window: int | None, *steps: Row, front: bool = False) -> Answer:
        where: Row = {} if window is None else {"window": window}
        return self.call("mac_run", {**where, **({"front": True} if front else {}), "steps": steps})

    def end(self) -> None:
        assert self.process.stdin
        self.process.stdin.close()
        self.process.wait(timeout=20)


# -- The apps.


def runs(name: str) -> bool:
    """Whether macOS has a program of this name at work."""
    return subprocess.run(["pgrep", "-x", name], stdout=subprocess.DEVNULL, check=False).returncode == 0


def wait_for(holds: Callable[[], bool], seconds: float = 10) -> bool:
    until = time.monotonic() + seconds
    while not (held := holds()) and time.monotonic() < until:
        time.sleep(0.05)
    return held


class Diary:
    """What an app has written down since it was last forgotten."""

    def __init__(self, path: Path) -> None:
        self.path = path
        self.known = 0

    def lines(self) -> list[Row]:
        text = self.path.read_text() if self.path.exists() else ""
        # The app can be in the middle of the last line.
        return [row_in(json.loads(line)) for line in text.split("\n")[:-1]]

    def rows(self, *what: str) -> list[Row]:
        return [row for row in self.lines()[self.known:] if not what or row["what"] in what]

    def names(self, what: str) -> list[object]:
        return [row.get("name") for row in self.rows(what)]

    def forget(self) -> None:
        self.known = len(self.lines())

    def shows(self) -> bool:
        """Whether its window is in the space that shows."""
        told = [row["now"] for row in self.lines() if row["what"] == "its space shows"]
        return told[-1:] == [True]

    def lies_under(self, app: str) -> list[Row]:
        """The windows of that app that lie over it now."""
        last = {row["window"]: row for row in self.lines() if row["what"] in ("covered", "uncovered")}
        return [row for row in last.values() if row["what"] == "covered" and row["by"] == app]

    def is_in_front(self) -> bool:
        moves = [row["what"] for row in self.lines() if row["what"] in ("came to the front", "went to the back")]
        return moves[-1:] == ["came to the front"]


def build_apps(folder: Path) -> None:
    """Target.app, Cover.app and Movie.app. A program tells by the name of its app which one it is."""
    folder.mkdir(parents=True)
    program = folder / "program"
    subprocess.run(["xcrun", "swiftc", "-parse-as-library", "-swift-version", "5", HERE / "Target.swift", "-o", program],
                   check=True)
    for name in ("Target", "Cover", "Movie"):
        contents = folder / f"{name}.app" / "Contents"
        (contents / "MacOS").mkdir(parents=True)
        shutil.copy2(program, contents / "MacOS" / name)
        (contents / "Info.plist").write_bytes(plistlib.dumps({
            "CFBundleIdentifier": f"io.github.jeong-sik.masc.mac-apps.{name.lower()}", "CFBundleName": name,
            "CFBundleExecutable": name, "CFBundlePackageType": "APPL", "NSPrincipalClass": "NSApplication",
            "NSHighResolutionCapable": True,
        }))
        subprocess.run(["codesign", "--force", "--sign", "-", contents.parent], check=True)


class _Point(ctypes.Structure):
    _fields_ = [("x", ctypes.c_double), ("y", ctypes.c_double)]


_graphics = ctypes.CDLL("/System/Library/Frameworks/CoreGraphics.framework/CoreGraphics")
_graphics.CGEventCreate.restype = ctypes.c_void_p
_graphics.CGEventCreate.argtypes = [ctypes.c_void_p]
_graphics.CGEventGetLocation.restype = _Point
_graphics.CGEventGetLocation.argtypes = [ctypes.c_void_p]
_graphics.CGWarpMouseCursorPosition.argtypes = [_Point]
_graphics.CGEventSourceCreate.restype = ctypes.c_void_p
_graphics.CGEventSourceCreate.argtypes = [ctypes.c_int32]
_graphics.CGEventSourceSecondsSinceLastEventType.restype = ctypes.c_double
_graphics.CGEventSourceSecondsSinceLastEventType.argtypes = [ctypes.c_int32, ctypes.c_uint32]
_graphics.CGEventCreateKeyboardEvent.restype = ctypes.c_void_p
_graphics.CGEventCreateKeyboardEvent.argtypes = [ctypes.c_void_p, ctypes.c_uint16, ctypes.c_bool]
_graphics.CGEventSetFlags.argtypes = [ctypes.c_void_p, ctypes.c_uint64]
_graphics.CGEventCreateMouseEvent.restype = ctypes.c_void_p
_graphics.CGEventCreateMouseEvent.argtypes = [ctypes.c_void_p, ctypes.c_uint32, _Point, ctypes.c_uint32]
_graphics.CGEventPost.argtypes = [ctypes.c_uint32, ctypes.c_void_p]
_carbon = ctypes.CDLL("/System/Library/Frameworks/Carbon.framework/Carbon")
_carbon.IsSecureEventInputEnabled.restype = ctypes.c_bool


@contextlib.contextmanager
def hiding_what_is_typed() -> Iterator[bool]:
    """As a password manager in the back can. This tells whether macOS does so."""
    _carbon.EnableSecureEventInput()
    try:
        yield _carbon.IsSecureEventInputEnabled()
    finally:
        _carbon.DisableSecureEventInput()


def pointer() -> Spot:
    at = _graphics.CGEventGetLocation(_graphics.CGEventCreate(None))
    return Spot(round(at.x), round(at.y))


def put_pointer(at: Spot) -> None:
    _graphics.CGWarpMouseCursorPosition(_Point(at.x, at.y))


KEY_X, TAB, COMMAND, OPTION, CONTROL, ARROW_RIGHT = 7, 48, 55, 58, 59, 124
COMMAND_HELD, OPTION_HELD, CONTROL_HELD, OF_AN_ARROW = 0x100000, 0x80000, 0x40000, 0x800000 | 0x200000
"""Of CGEventFlags. An arrow key has the last two by itself."""
_FROM_A_HAND, _HARDWARE, _LEFT_DOWN, _LEFT_UP, _KEY_DOWN = 0, 1, 1, 2, 10
_HAND = _graphics.CGEventSourceCreate(_HARDWARE)
_INTO_THE_SESSION, _OF_ITS_OWN = 1, -1
_FAR_AWAY = _graphics.CGEventSourceCreate(_OF_ITS_OWN)


def _type(key: int, source: int, where: int) -> None:
    for pressed in (True, False):
        _graphics.CGEventPost(where, _graphics.CGEventCreateKeyboardEvent(source, key, pressed))
        time.sleep(0.01)


def type_by_hand(key: int) -> None:
    """As if somebody at the Mac pressed it: macOS decides which app it goes to, and counts it as a key of the hardware."""
    _type(key, _HAND, _FROM_A_HAND)


def type_from_afar(key: int) -> None:
    """As Screen Sharing sends what somebody types on another computer. To macOS it is no key of the hardware."""
    _type(key, _FAR_AWAY, _INTO_THE_SESSION)


def _press_while(holder: int, held: int, key: int, flags: int) -> None:
    """macOS takes the first one for held until it has come up again."""
    for which, pressed, now in ((holder, True, held), (key, True, flags), (key, False, flags), (holder, False, 0)):
        event = _graphics.CGEventCreateKeyboardEvent(_HAND, which, pressed)
        _graphics.CGEventSetFlags(event, now)
        _graphics.CGEventPost(_FROM_A_HAND, event)
        time.sleep(0.06)  # The Dock has to see each of them.


def switch_by_hand() -> None:
    """To the app that was in front before this one."""
    _press_while(COMMAND, COMMAND_HELD, TAB, COMMAND_HELD)


def open_by_hand(app: Path) -> None:
    """As with a launcher, which comes up by a shortcut."""
    _press_while(OPTION, OPTION_HELD, KEY_X, OPTION_HELD)
    subprocess.run(["open", app], check=True)


def slide_by_hand() -> None:
    """To the space on the right of this one."""
    _press_while(CONTROL, CONTROL_HELD, ARROW_RIGHT, CONTROL_HELD | OF_AN_ARROW)


class Shown(NamedTuple):
    """A window on the screen, and whose it is."""

    app: str
    left: float
    top: float
    wide: float
    high: float

    def holds(self, spot: Spot) -> bool:
        return 0 <= spot.x - self.left < self.wide and 0 <= spot.y - self.top < self.high


def on_the_screen(layer: int = 0) -> list[Shown]:
    """The windows of this layer, from the front to the back. Those of documents are in the first one."""
    ask = """ObjC.import('CoreGraphics');
        function run([layer]) {
            const all = $.CGWindowListCopyWindowInfo($.kCGWindowListOptionOnScreenOnly, $.kCGNullWindowID);
            const asked = ObjC.deepUnwrap(ObjC.castRefToObject(all)).filter(it => it.kCGWindowLayer === Number(layer));
            return JSON.stringify(asked.map(({kCGWindowOwnerName: app, kCGWindowBounds: {X, Y, Width, Height}}) =>
                [app, X, Y, Width, Height]));
        }"""
    command = ["osascript", "-l", "JavaScript", "-e", ask, str(layer)]
    told = subprocess.run(command, capture_output=True, text=True, check=True, timeout=30).stdout
    return [Shown(*window) for window in json.loads(told)]


def hide(app: str) -> None:
    ask = f'tell application "System Events" to set visible of process "{app}" to false'
    subprocess.run(["osascript", "-e", ask], capture_output=True, check=True, timeout=30)


def in_the_dock(app: str) -> Spot:
    """The middle of its picture there."""
    ask = ('tell application "System Events" to tell process "Dock" to get {position, size} of '
           f'(first UI element of list 1 whose name is "{app}")')
    told = subprocess.run(["osascript", "-e", ask], capture_output=True, text=True, check=True, timeout=30).stdout
    left, top, wide, high = (float(part) for part in told.split(","))
    return Spot(left + wide / 2, top + high / 2)


def click_by_hand(at: Spot) -> None:
    """The pointer goes there, too."""
    for kind in (_LEFT_DOWN, _LEFT_UP):
        _graphics.CGEventPost(_FROM_A_HAND, _graphics.CGEventCreateMouseEvent(_HAND, kind, _Point(at.x, at.y), 0))
        time.sleep(0.01)


def seconds_since_a_hand() -> float:
    """What macOS says to whoever asks when somebody at the Mac last used the button of the mouse or the keyboard."""
    return min(float(_graphics.CGEventSourceSecondsSinceLastEventType(_HARDWARE, kind)) for kind in (_LEFT_DOWN, _KEY_DOWN))


# -- The report.


class Report:
    """What was expected and was not so fails the check. A fact is what nobody knew before."""

    def __init__(self, out: Path) -> None:
        self.out = out
        self.failed: list[str] = []
        self.facts: dict[str, object] = {}
        self.scenario = ""

    def expect(self, holds: bool, what: str, saw: object = None) -> None:
        print(f"  {'ok ' if holds else 'NOT'} {what}" + ("" if holds else f"\n      saw: {saw}"), flush=True)
        if not holds:
            self.failed.append(f"{self.scenario}: {what}")

    def fact(self, name: str, saw: object) -> None:
        print(f"  --  {name}: {saw}", flush=True)
        self.facts[f"{self.scenario}: {name}"] = saw

    def write(self) -> None:
        found = {"failed": self.failed, "facts": self.facts}
        (self.out / "report.json").write_text(json.dumps(found, ensure_ascii=False, indent=1, default=str))


@dataclass(slots=True)
class Stage:
    """Target has a new window for each scenario. It lies behind Cover, which somebody works in."""

    worker: Worker
    report: Report
    target: Diary
    cover: Diary
    window: int = 0
    mark: Spot | None = None
    """Where the red mark of the canvas is in the window."""

    @property
    def app(self) -> Path:
        return self.target.path.with_suffix(".app")

    def expect(self, holds: bool, what: str, saw: object = None) -> None:
        self.report.expect(holds, what, saw)

    def fact(self, name: str, saw: object) -> None:
        self.report.fact(name, saw)

    def look(self, **more: object) -> Answer:
        return self.worker.look(self.window, **more)

    def run(self, *steps: Row, front: bool = False) -> Answer:
        return self.worker.run(self.window, *steps, front=front)

    def went_well(self, answer: Answer) -> None:
        self.expect(answer.failure is None, "every step is done", answer.words)
        if answer.doubts:
            print(f"  ??  {answer.doubts}", flush=True)

    def texts(self) -> dict[str, object]:
        """What each field of Target holds, of those that have changed."""
        return {str(row["name"]): row["holds"] for row in self.target.rows("text")}

    def covers(self) -> list[tuple[object, object, float | None]]:
        """What has come over Cover: whose window, on which layer, and for how many seconds if it is gone."""
        came: list[Row] = []
        still: dict[object, int] = {}
        lasted: dict[int, float] = {}
        for row in self.cover.rows("covered", "uncovered"):
            if row["what"] == "covered":
                still[row["window"]] = len(came)
                came.append(row)
            # One that lay there before the diary was forgotten can go a moment later, and has no beginning here.
            elif (nth := still.pop(row["window"], None)) is not None:
                lasted[nth] = round(float(str(row["after"])), 2)
        return [(row["by"], row["layer"], lasted.get(nth)) for nth, row in enumerate(came)]

    def tell_all(self) -> None:
        """The end of both diaries, for a scenario that did not go as it was expected."""
        for app, rows in (("Target", self.target.lines()), ("Cover", self.cover.rows())):
            print(f"  -- what {app} wrote down last:")
            for row in rows[-60:]:
                print(f"     {json.dumps(row, ensure_ascii=False)}")

    def spot(self, x: float, y: float) -> Spot:
        """In coordinates of the window: a place of the canvas, whose red mark is around 55,75."""
        if self.mark is None:
            self.mark = middle_of(self.look().pictures[0], RED)
        if self.mark is None:
            raise Missing("the picture has no red mark")
        return Spot(self.mark.x - 55 + x, self.mark.y - 75 + y)

    def put_away_alerts(self) -> bool:
        """Whether there was one. macOS can ask something at any time, and its alert lies over every app until somebody
        has answered."""
        alert = self.worker.call("mac_look", {"app": ALERTS})
        if not alert.refused:
            self.fact("macOS asks", alert.words)
            subprocess.run(["pkill", "-x", ALERTS], check=False)
        return not alert.refused

    def begin(self) -> None:
        self.put_away_alerts()
        subprocess.run(["pkill", "-x", "Target"], check=False)
        wait_for(lambda: not runs("Target"))
        self.target.path.unlink(missing_ok=True)
        self.target.known, self.mark = 0, None
        self.cover.forget()
        opened = self.worker.run(None, step("open", app=str(self.app)))
        self.window = opened.window
        self.went_well(opened)


def put_up_cover(diary: Diary) -> None:
    """Over the windows of all others, whether or not it is in front already."""
    before = len(diary.rows("put up"))
    subprocess.run(["open", diary.path.with_suffix(".app")], check=True)
    if not wait_for(lambda: len(diary.rows("put up")) > before and diary.is_in_front(), 20):
        sys.exit("Cover did not come to the front")
