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
from hands import SECONDS, Hand
from rig import Running, Tools, fresh, print_calls, print_log_problems, say, settings
from tasks import TASKS, Task, Verdict, Want, ask_everybody

type Perform = Callable[[Running, Task, Want], Hand]

# Presses and boxes of the old dashboard, the smaller number where section 4 of the design gives two. How many
# letters went into the boxes was not counted, so the seconds below are the least it can have taken.
OLD_DASHBOARD: Mapping[int, tuple[int, int]] = {3: (11, 2), 4: (11, 5), 5: (4, 0), 6: (9, 2), 7: (7, 0)}
CLICK_S = SECONDS["M"] + SECONDS["P"] + SECONDS["BB"]
EMPTY_FIELD_S = SECONDS["H"] + SECONDS["M"] + SECONDS["H"]


@dataclass(frozen=True, slots=True)
class Row:
    task: Task
    hand: Hand
    verdict: Verdict
    restart: Verdict | None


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


def restarted(running: Running) -> Verdict:
    """The files a task left start the same server again, and it has nothing to complain about."""
    server = running.server
    before = shape(settings(server))
    server.stop()
    lines = len(server.log_lines())
    seconds = server.start()
    server.sign_in()
    after = shape(settings(server))
    differs = [part for part in before if before[part] != after[part]]
    complaints = [line for line in server.log_lines()[lines:]
                  if re.search(r"\[(WARN(?:ING)?|ERROR|FATAL)\]", line, re.IGNORECASE)]
    models = [line for line in complaints if re.search(r"runtime|model|order|service|account", line, re.IGNORECASE)]
    for line in models[:6]:
        say(f"    after the restart: {line[:300]}")
    return Verdict(not differs and not models,
                   f"up again in {seconds:.1f} s; differs: {', '.join(differs) or 'nothing'}; "
                   f"complaints: {len(complaints)}, of models: {len(models)}")


def named_as_shown(running: Running, want: Want) -> Want:
    """A person reads the name of a service off the screen, so a task gets the one the server gives it."""
    if "name" not in want:
        return want
    label = next(service["label"] for service in settings(running.server)["services"] if service["name"] == want["name"])
    return {**want, "service": label}


def do(tools: Tools, screen: str, at: int, task: Task, perform: Perform) -> Row:
    with fresh(tools, f"{screen}-{at:02d}-{task.id}") as running:
        if task.asked_first:
            ask_everybody(running)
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
            say(f"       restart {'ok' if restart.ok else 'FAIL'}: {restart.because}")
        return Row(task, hand, verdict, restart)


def print_table(screen: str, rows: list[Row]) -> None:
    say(f"\n### {screen}")
    say("| # | task | presses | boxes (letters) | drags | scrolls | screens | s, practised | s, first time | old, at least | less by | done | restart |")
    say("|---|---|---|---|---|---|---|---|---|---|---|---|---|")
    for row in rows:
        hand, old = row.hand, OLD_DASHBOARD.get(row.task.rfc or 0) if screen == "dashboard" else None
        old_s = old and old[0] * CLICK_S + old[1] * EMPTY_FIELD_S
        restart = "-" if row.restart is None else "same" if row.restart.ok else "DIFFERS"
        say(f"| {row.task.rfc or ''} | {row.task.title} | {hand.clicks} | {hand.fields} ({hand.letters}) | {hand.drags} | {hand.scrolls} "
            f"| {hand.screens} | {hand.practised_s:.1f} | {hand.first_time_s:.1f} | {f'{old_s:.1f}' if old_s else '-'} "
            f"| {f'{100 * (1 - hand.practised_s / old_s):.0f}%' if old_s else '-'} | {'yes' if row.verdict.ok else 'NO'} | {restart} |")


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
    failed = [row.task.title for row in rows if not row.verdict.ok or (row.restart is not None and not row.restart.ok)]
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
