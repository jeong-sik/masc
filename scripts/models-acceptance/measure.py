"""Does every task on one screen, judges it, starts the server again on what it left, and prints the table."""

from __future__ import annotations

import re
import traceback
from collections.abc import Callable, Mapping, Sequence
from dataclasses import dataclass
from pathlib import Path
from typing import Any

import browser
import tui_tasks
from hands import Hand, seconds_of
from rig import (
    Running,
    Tools,
    complaints,
    fresh,
    print_calls,
    print_log_problems,
    say,
    settings,
)
from tasks import TASKS, Task, Verdict, Want, meet_the_accounts

type Perform = Callable[[Running, Task, Want], Hand]

# Presses on the old dashboard and the letters that went into each box, from section 4 of the design; the shorter way
# where there are two. The task itself says what goes into the boxes of 3: a window of six figures and `high`. The way
# of 5 with four presses needs the names of the Keeper and of the order typed, so the one with six is shorter. Nobody
# counted the letters of the other boxes, which are taken as empty: the seconds are the least it can have taken.
OLD_DASHBOARD: Mapping[int, tuple[int, tuple[int, ...]]] = {
    3: (11, (6, 4)), 4: (11, (0, 0, 0, 0, 0)), 5: (6, ()), 6: (9, (0, 0)), 7: (7, ())}


def old_seconds(clicks: int, boxes: Sequence[int]) -> float:
    return seconds_of(["M P BB"] * clicks + [f"H M K*{letters} H" for letters in boxes])


@dataclass(frozen=True, slots=True)
class Row:
    task: Task
    hand: Hand
    verdict: Verdict
    restart: Restart | None


@dataclass(frozen=True, slots=True)
class Restart:
    seconds: float
    # The parts of the settings that came back different.
    differs: tuple[str, ...]
    # What the server says of models now and did not say when it started on the untouched files.
    warns: tuple[str, ...]

    def __str__(self) -> str:
        return "DIFFERS" if self.differs else "new warning" if self.warns else "same"


def shape(view: Mapping[str, Any]) -> dict[str, object]:
    """What the settings say, without who rests at the moment."""
    def step(found: Mapping[str, Any] | None) -> object:
        return found and {key: found[key] for key in ("service", "model", "effort", "thinking", "ownAccounts", "window", "refusal")}

    return {
        "revision": view["revision"], "default": view["defaultOrder"], "spare": view["spareOrder"], "cap": view["contextCap"],
        "orders": [(order["name"], order["contextLimit"], [step(found) for found in order["steps"]]) for order in view["orders"]],
        "services": [(service["name"], service["start"], [(account["name"], account["place"], account["enabled"])
                                                          for account in service["accounts"]]) for service in view["services"]],
        "keepers": [(keeper["name"], keeper["order"], keeper["followsDefault"]) for keeper in view["keepers"]],
        "jobs": [(job["name"], job["enabled"], job["followsDefault"], [step(found) for found in job["steps"]]) for job in view["jobs"]],
        "media": [(seat["seat"], step(seat["step"])) for seat in view["media"]],
    }


def restarted(running: Running) -> Restart:
    """The files a task left start the same server again, and it has nothing to complain about."""
    server = running.server
    before = shape(settings(server))
    server.stop()
    lines = len(server.log_lines())
    seconds = server.start()
    server.sign_in()
    after = shape(settings(server))
    warns = tuple(kind for kind in complaints(server, lines)
                  if kind not in running.at_first and re.search(r"runtime|model|order|service|account|lane", kind, re.IGNORECASE))
    return Restart(seconds, tuple(part for part in before if before[part] != after[part]), warns)


def named_as_shown(running: Running, want: Want) -> Want:
    """A person reads the name of a service off the screen, so a task gets the one the server gives it."""
    if "name" not in want:
        return want
    label = next(service["label"] for service in settings(running.server)["services"] if service["name"] == want["name"])
    return {**want, "service": label}


def do(tools: Tools, screen: str, at: int, task: Task, perform: Perform) -> Row:
    with fresh(tools, f"{screen}-{at:02d}-{task.id}") as running:
        if task.asked_first:
            meet_the_accounts(running)
        hand = perform(running, task, named_as_shown(running, task.want))
        verdict = Verdict(False, hand.error) if hand.error else task.judge(running, task.want, hand)
        say(f"  {'ok  ' if verdict.ok else 'FAIL'} {task.title}: {hand.clicks} presses, {hand.fields} boxes "
            f"({hand.letters} letters), {hand.drags} drags, {hand.scrolls} scrolls, {hand.screens} screens")
        say(f"       {verdict.because[:1500]}")
        for save in hand.saves:
            say(f"       save {', '.join(save.changes)} -> {save.status} in {save.ms} ms "
                f"{save.code or ''} {list(save.refusals) or ''} {list(save.warnings) or ''}".rstrip())
        for problem in dict.fromkeys(hand.problems):
            say(f"       console: {problem}")
        if not verdict.ok:
            say("       the screen read:")
            for line in hand.seen.splitlines()[:90]:
                say(f"         | {line}")
            print_calls(running)
            print_log_problems(running.server)
        restart = restarted(running) if task.writes and not hand.error else None
        if restart is not None:
            say(f"       started again in {restart.seconds:.1f} s: {restart} {', '.join(restart.differs)}".rstrip())
            for warning in restart.warns:
                say(f"         new: {warning}")
        return Row(task, hand, verdict, restart)


def print_table(screen: str, rows: list[Row]) -> None:
    say(f"\n### {screen}")
    say("| # | task | presses | boxes (letters) | drags | scrolls | screens | s, practised | s, first time | old, at least | less by | done | restart |")
    say("|---|---|---|---|---|---|---|---|---|---|---|---|---|")
    for row in rows:
        hand, old = row.hand, OLD_DASHBOARD.get(row.task.rfc or 0) if screen == "dashboard" else None
        old_s = old and old_seconds(*old)
        say(f"| {row.task.rfc or ''} | {row.task.title} | {hand.clicks} | {hand.fields} ({hand.letters}) | {hand.drags} | {hand.scrolls} "
            f"| {hand.screens} | {hand.practised_s:.1f} | {hand.first_time_s:.1f} | {f'{old_s:.1f}' if old_s else '-'} "
            f"| {f'{100 * (1 - hand.practised_s / old_s):.0f}%' if old_s else '-'} | {'yes' if row.verdict.ok else 'NO'} | {row.restart or '-'} |")


def every_task(tools: Tools, screen: str, tasks: Sequence[Task], perform: Perform) -> None:
    rows: list[Row] = []
    broken: list[str] = []
    for at, task in enumerate(tasks):
        try:
            rows.append(do(tools, screen, at, task, perform))
        except Exception:  # noqa: BLE001 - one task that breaks the tool must not hide the others
            say(f"  BROKEN {task.title}\n{traceback.format_exc()}")
            broken.append(task.title)
    print_table(screen, rows)
    failed = [row.task.title for row in rows if not row.verdict.ok or (row.restart is not None and row.restart.differs)]
    if failed or broken:
        raise RuntimeError(f"not done: {failed}; the tool broke at: {broken}")


def dashboard(tools: Tools) -> None:
    def perform(running: Running, task: Task, want: Want) -> Hand:
        return browser.perform(running.server, task.id, want, running.world.root / "screen.png")

    every_task(tools, "dashboard", TASKS, perform)


def tui(tools: Tools) -> None:
    if tools.tui is None:
        say("  masc_tui was not built")
        return
    binary: Path = tools.tui
    written = [task for task in TASKS if task.id in tui_tasks.TASKS]
    say(f"  not written yet: {', '.join(task.id for task in TASKS if task not in written) or 'none'}")

    def perform(running: Running, task: Task, want: Want) -> Hand:
        return tui_tasks.TASKS[task.id](running.world, running.server, binary, want)

    if written:
        every_task(tools, "tui", written, perform)
