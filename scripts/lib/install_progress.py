#!/usr/bin/env python3
"""Show a long install as a short list of steps, and keep all it wrote in a log.

    install_progress.py COMMAND [ARG...]

The command runs with MASC_INSTALL_VIEW=events. What it prints goes to a log
file and not to a pipe: a program that the install leaves running can hold a
pipe open, and the list would then wait for it after the install has ended.
Between its lines the command writes events, one to a line:

    \\x1e<kind>\\t<text>\\n

    source     what is being installed
    step       a step begins
    done       the step that began last has ended
    warn       the step that began last left something undone
    installed  the programs are in place; the text names their folder
    next       something that is left to the operator

A later installer can write a kind that is not listed here, because --from runs
the installer of another commit under this list. Such an event stays in the log.

The exit status is the command's own, or 128 + n when signal n ended it.
"""
from __future__ import annotations

import os
import shutil
import signal
import subprocess
import sys
import tempfile
import time

EVENT = b"\x1e"
VIEW_VARIABLE = "MASC_INSTALL_VIEW"
VIEW_EVENTS = "events"
REDRAW_SECONDS = 0.1
SPINNER = "⠋⠙⠹⠸⠼⠴⠦⠧⠇⠏"
MINUTE = 60
# What a step printed last is where a failed command says why.
FAILED_STEP_LINES = 20
WARNED_STEP_LINES = 6
SIGNALLED = 128
GREEN, YELLOW, RED, DIM = "32", "33", "31", "2"


def duration(seconds: float) -> str:
    minutes, rest = divmod(int(seconds), MINUTE)
    return f"{minutes}m {rest:02d}s" if minutes else f"{rest}s"


class Step:
    def __init__(self, name: str) -> None:
        self.name = name
        self.started = time.monotonic()
        self.lines: list[str] = []
        # Each warning, after the lines that led to it.
        self.undone: list[str] = []
        self.told = 0


class Screen:
    """The terminal. It may go away while the install runs on."""

    def __init__(self, fd: int) -> None:
        self.fd = fd
        self.color = "NO_COLOR" not in os.environ
        self.live = False

    def write(self, text: str) -> None:
        data = memoryview(text.encode("utf-8"))
        try:
            while data:
                data = data[os.write(self.fd, data):]
        except OSError:
            self.fd = os.open(os.devnull, os.O_WRONLY)

    def paint(self, code: str, text: str) -> str:
        return f"\x1b[{code}m{text}\x1b[0m" if self.color else text

    def line(self, text: str = "") -> None:
        self.write(("\r\x1b[K" if self.live else "") + text + "\n")
        self.live = False

    def redraw(self, text: str) -> None:
        # A line that wraps cannot be drawn over.
        width = shutil.get_terminal_size().columns - 1
        self.write("\r\x1b[K" + text[:width])
        self.live = True


class Install:
    def __init__(self, screen: Screen) -> None:
        self.screen = screen
        self.started = time.monotonic()
        # What it prints before its first step can be the reason it stopped.
        self.step: Step | None = Step("getting ready")
        self.warned: list[Step] = []
        self.installed: str | None = None
        self.next: list[str] = []
        self.rest = b""

    def read(self, data: bytes) -> None:
        *lines, self.rest = (self.rest + data).split(b"\n")
        for line in lines:
            # A program may leave its last line open before an event.
            printed, mark, event = line.partition(EVENT)
            if self.step is not None and printed.strip():
                self.step.lines.append(printed.decode("utf-8", "replace"))
            if mark:
                kind, _, text = event.decode("utf-8", "replace").partition("\t")
                self.on_event(kind, text)

    def on_warning(self, text: str) -> None:
        if self.step is None:
            self.step = Step("install")
        step = self.step
        if not step.undone:
            self.warned.append(step)
        step.undone += [*step.lines[step.told:][-WARNED_STEP_LINES:], text]
        step.lines.append(text)
        step.told = len(step.lines)

    def on_event(self, kind: str, text: str) -> None:
        if kind == "source":
            self.screen.line(f"Installing {text}")
        elif kind == "step":
            self.end_step()
            self.step = Step(text)
        elif kind == "done":
            self.end_step()
        elif kind == "warn":
            self.on_warning(text)
        elif kind == "installed":
            self.installed = text
        elif kind == "next":
            self.next.append(text)

    def end_step(self) -> None:
        if self.step is None:
            return
        mark = self.screen.paint(YELLOW, "!") if self.step.undone else self.screen.paint(GREEN, "✓")
        took = self.screen.paint(DIM, duration(time.monotonic() - self.step.started))
        self.screen.line(f"  {mark} {self.step.name}  {took}")
        self.step = None

    def draw(self) -> None:
        if self.step is None:
            return
        now = time.monotonic()
        turn = SPINNER[int(now / REDRAW_SECONDS) % len(SPINNER)]
        self.screen.redraw(f"  {turn} {self.step.name}  {duration(now - self.step.started)}")

    def quote(self, lines: list[str]) -> None:
        for line in lines:
            self.screen.line("      " + line)

    def finish(self, status: int, log: str) -> None:
        screen, took = self.screen, duration(time.monotonic() - self.started)
        stopped = self.step if status != 0 else None
        if stopped is None:
            self.end_step()
        else:
            screen.line(f"  {screen.paint(RED, '✗')} {stopped.name}")
            self.quote(stopped.lines[-FAILED_STEP_LINES:])
        screen.line()
        where = f" in {self.installed}" if self.installed is not None else ""
        if status == 0:
            said = screen.paint(GREEN, f"MASC is installed{where}")
        elif stopped is None:
            said = screen.paint(RED, f"MASC is installed{where}, but not all of it is set up")
        elif self.installed is not None:
            said = screen.paint(RED, f"The programs are{where}, but the install stopped at: {stopped.name}")
        else:
            said = screen.paint(RED, f"The install stopped at: {stopped.name}")
        screen.line(f"{said}  {took}")
        left = [step for step in self.warned if step is not stopped]
        if left:
            screen.line()
            screen.line(screen.paint(YELLOW, "Left undone:"))
            for step in left:
                screen.line(f"  ! {step.name}")
                self.quote(step.undone)
        if self.installed is not None and self.next:
            screen.line()
            screen.line("Next:")
            for text in self.next:
                screen.line(f"  {text}")
        screen.line()
        screen.line(screen.paint(DIM, f"Everything it printed: {log}"))


def main(command: list[str]) -> int:
    if not command:
        print("usage: install_progress.py COMMAND [ARG...]", file=sys.stderr)
        return 2
    fd, log = tempfile.mkstemp(prefix="masc-install-", suffix=".log")
    install = Install(Screen(sys.stdout.fileno()))
    # Ctrl-C reaches the install by itself, which puts back what it was
    # replacing. The list stays until that is over.
    signal.signal(signal.SIGINT, lambda _signal, _frame: None)
    with os.fdopen(fd, "wb") as out, open(log, "rb") as printed:
        # Nothing the install runs asks a question. One that did would wait
        # behind the list unseen, so it finds no input instead.
        child = subprocess.Popen(
            command, stdin=subprocess.DEVNULL, stdout=out, stderr=subprocess.STDOUT,
            env={**os.environ, VIEW_VARIABLE: VIEW_EVENTS},
        )
        for forwarded in (signal.SIGTERM, signal.SIGHUP):
            signal.signal(forwarded, lambda number, _frame: child.send_signal(number))
        while True:
            try:
                status = child.wait(REDRAW_SECONDS)
            except subprocess.TimeoutExpired:
                status = None
            install.read(printed.read())
            if status is not None:
                break
            install.draw()
    if status < 0:
        status = SIGNALLED - status
    install.read(b"\n")
    install.finish(status, log)
    return status


if __name__ == "__main__":
    sys.exit(main(sys.argv[1:]))
