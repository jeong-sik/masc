"""Does every task on one screen, judges it, starts the server again on what it left, and prints the table."""

from __future__ import annotations

import json
import re
import time
import traceback
from collections.abc import Mapping, Sequence
from dataclasses import dataclass
from pathlib import Path
from typing import Any

import browser
import screens
import world as worlds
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
from tasks import IN_A_CROWD, PAST_EVERY_ACCOUNT, TASKS, Task, Verdict, Want, meet_the_accounts

# --- The screens of before ----------------------------------------------------------------------------------------


@dataclass(frozen=True, slots=True)
class Old:
    """What a task took before, as section 4 of the design counts it, and the least time that can have been."""

    presses: int
    boxes: int
    ops: tuple[str, ...]

    @property
    def seconds(self) -> float:
        return seconds_of(self.ops)


def clicked(presses: int, *boxes: int) -> Old:
    """On the dashboard: presses, and the letters that went into each box."""
    return Old(presses, len(boxes), ("M P BB",) * presses + tuple(f"H M K*{letters} H" for letters in boxes))


def struck(presses: int, boxes: int, *steps: int) -> Old:
    """On a terminal: how many keys were struck with each thing in mind."""
    return Old(presses, boxes, tuple(f"M K*{keys}" for keys in steps))


# Where the design counts two ways, the shorter one. The letters are those the task itself says: on the dashboard a
# window of six figures and `high` for 3, and the two keys that paste one for 2. Nobody counted the other boxes there,
# which are taken as empty.
OLD: Mapping[str, Mapping[int, Old]] = {
    "dashboard": {1: clicked(12, 0, 0), 2: clicked(11, 2, 0), 3: clicked(11, 6, 4), 4: clicked(11, 0, 0, 0, 0, 0),
                  5: clicked(6), 6: clicked(9, 0, 0), 7: clicked(7)},
    "tui": {
        # 5, K, Ctrl+U glm-coding, Tab, the key, Enter; Ctrl+G, plan, Enter, Ctrl+L, 5.4, Enter.
        2: struck(9, 4, 1, 1, 11, 1, 2, 1, 1, 4, 1, 1, 3, 1),
        # 5, ] ], n, a name, Tab Tab, the three ids by heart (88 letters), Enter; a, Ctrl+U Tab, Ctrl+U the name, Enter.
        4: struck(12, 3, 1, 2, 1, 1, 2, 88, 1, 1, 2, 2, 1),
        # Ctrl+G, writ, Enter, Ctrl+L, opus, Enter: to a model. To another order took more.
        5: struck(4, 2, 1, 4, 1, 1, 4, 1),
        # Ctrl+G, plan, Enter, ], Page Down: the codes of the server, and not which model is next.
        6: struck(4, 1, 1, 4, 1, 1, 1),
        # 5, u: the accounts. The orders and the Keepers stood in three other places.
        7: struck(2, 0, 1, 1)},
}
# What could only be done in the raw text of the settings file.
BY_HAND: Mapping[str, tuple[int, ...]] = {"dashboard": (8,), "tui": (1, 3, 8)}

# --- What came of a task ------------------------------------------------------------------------------------------


@dataclass(frozen=True, slots=True)
class Row:
    task: Task
    hand: Hand
    verdict: Verdict
    restart: Restart | None

    @property
    def done(self) -> bool:
        return self.verdict.ok and (self.restart is None or not self.restart.differs)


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


def do(tools: Tools, screen: str, at: int, task: Task, perform: screens.Do) -> Row:
    with fresh(tools, f"{screen}-{at:02d}-{task.id}", task.start) as running:
        if task.asked_first:
            meet_the_accounts(running, task.asked_first)
        if "code" in task.want:
            worlds.next_claude_login(running.world.state, task.want["code"])
        hand = perform(running, task.id, named_as_shown(running, task.want))
        verdict = Verdict(False, hand.error) if hand.error else task.judge(running, task.want, hand)
        say(f"  {'ok  ' if verdict.ok else 'FAIL'} {task.title}: {hand.clicks} presses, {hand.fields} boxes "
            f"({hand.letters} letters), {hand.drags} drags, {hand.scrolls} scrolls, {hand.screens} screens")
        say(f"       {verdict.because[:3000]}")
        for save in hand.saves:
            say(f"       save {', '.join(save.changes)} -> {save.status} in {save.ms} ms "
                f"{save.code or ''} {list(save.refusals) or ''} {list(save.warnings) or ''}".rstrip()
                + (f" keys left: {', '.join(save.keys_left)}" if save.keys_left else ""))
        for problem in dict.fromkeys(hand.problems):
            say(f"       console: {problem}")
        say("       the screen read:")
        for line in hand.seen.splitlines()[:90]:
            say(f"         | {line}")
        if not verdict.ok:
            for key in hand.trace:
                say(f"         key {key}")
            print_calls(running)
            print_log_problems(running.server)
            for log in sorted((running.world.base / ".masc/logs").glob("masc-tui-*.log")):
                for line in log.read_text(errors="replace").splitlines()[-15:]:
                    say(f"    tui log: {line[:300]}")
        restart = restarted(running) if task.writes and not hand.error else None
        if restart is not None:
            say(f"       started again in {restart.seconds:.1f} s: {restart} {', '.join(restart.differs)}".rstrip())
            for warning in restart.warns:
                say(f"         new: {warning}")
        return Row(task, hand, verdict, restart)


def print_table(screen: str, rows: Sequence[Row]) -> None:
    say(f"\n### {screen}")
    say("| # | task | presses | boxes (letters) | drags | scrolls | screens | s, practised | s, first time | old, at least | less by | done | restart |")
    say("|---|---|---|---|---|---|---|---|---|---|---|---|---|")
    for row in rows:
        hand, old = row.hand, OLD[screen].get(row.task.rfc or 0)
        say(f"| {row.task.rfc or ''} | {row.task.title} | {hand.clicks} | {hand.fields} ({hand.letters}) | {hand.drags} | {hand.scrolls} "
            f"| {hand.screens} | {hand.practised_s:.1f} | {hand.first_time_s:.1f} | {f'{old.seconds:.1f}' if old else '-'} "
            f"| {less(old, hand.practised_s)} | {'yes' if row.verdict.ok else 'NO'} | {row.restart or '-'} |")


def less(old: Old | None, seconds: float) -> str:
    return f"{100 * (1 - seconds / old.seconds):.0f}%" if old else "-"


def keep(path: Path, rows: Sequence[Row]) -> None:
    """Written after every task, so that a run that is cut off still leaves what it measured."""
    path.write_text(json.dumps(
        [{"title": row.task.title, "presses": row.hand.clicks, "boxes": row.hand.fields, "letters": row.hand.letters,
          "drags": row.hand.drags, "scrolls": row.hand.scrolls, "seconds": row.hand.practised_s,
          "first_time_seconds": row.hand.first_time_s, "done": row.done} for row in rows], ensure_ascii=False, indent=1))


def print_beside(out: Path) -> None:
    """Before and after on both screens, in one table for the people who decide."""
    found = {screen: {row["title"]: row for row in json.loads(path.read_text())}
             for screen in OLD if (path := out / f"{screen}.json").exists()}

    def before(screen: str, task: Task) -> str:
        old = OLD[screen].get(task.rfc or 0)
        return f"{old.presses} / {old.boxes} / {old.seconds:.1f}초" if old else "파일 편집" if task.rfc in BY_HAND[screen] else "-"

    def after(screen: str, task: Task) -> tuple[str, str]:
        row = found.get(screen, {}).get(task.title)
        if row is None:
            return "-", "-"
        presses = " + ".join([str(row["presses"])] + [f"끌기 {row['drags']}"] * bool(row["drags"]))
        boxes = f"{row['boxes']} ({row['letters']}자)" if row["boxes"] else "0"
        return (f"{presses} / {boxes} / {row['seconds']:.1f}초" + ("" if row["done"] else " **안 됨**"),
                less(OLD[screen].get(task.rfc or 0), row["seconds"]))

    if not found:
        return
    say("\n### 전과 후 (누름 / 글자 칸 / 초)")
    say("| # | 과제 | 대시보드 전 | 대시보드 후 | 줄어든 시간 | TUI 전 | TUI 후 | 줄어든 시간 |")
    say("|---|---|---|---|---|---|---|---|")
    for task in TASKS:
        cells = [cell for screen in OLD for cell in (before(screen, task), *after(screen, task))]
        say(f"| {task.rfc or ''} | {task.title} | " + " | ".join(cells) + " |")


def every_task(tools: Tools, screen: str) -> None:
    perform = screens.built(tools).get(screen)
    if perform is None:
        raise RuntimeError(f"the {screen} was not built")
    say(f"  not on this screen: {', '.join(task.title for task in TASKS if screen not in task.screens) or 'none'}")
    rows: list[Row] = []
    broken: list[str] = []
    for at, task in enumerate(task for task in TASKS if screen in task.screens):
        try:
            rows.append(do(tools, screen, at, task, perform))
        except Exception:  # noqa: BLE001 - one task that breaks the tool must not hide the others
            say(f"  BROKEN {task.title}\n{traceback.format_exc()}")
            broken.append(task.title)
        keep(tools.out / f"{screen}.json", rows)
    print_table(screen, rows)
    failed = [row.task.title for row in rows if not row.done]
    if failed or broken:
        raise RuntimeError(f"not done: {failed}; the tool broke at: {broken}")


def picture(tools: Tools) -> None:
    """The Models screen for the README, in both languages, once every account has answered, rested or been refused."""
    if tools.fonts is None:
        raise RuntimeError("the picture is drawn in the font of the dashboard: --fonts")
    with fresh(tools, "picture", worlds.IN_THE_PICTURE) as running:
        meet_the_accounts(running, PAST_EVERY_ACCOUNT)
        until = time.monotonic() + 60
        while not any(account["name"] == "claude-a" and account["usage"] for service in settings(running.server)["services"]
                      for account in service["accounts"]):
            if time.monotonic() > until:
                raise RuntimeError("nobody has read how much of Claude A is used")
            time.sleep(0.5)
        for language in ("en", "ko"):
            hand = browser.perform(running.server, "picture", {}, running.world.root / f"models-{language}.png",
                                   language=language, scale=2, fonts=tools.fonts)
            if hand.error:
                raise RuntimeError(hand.error)
            say(f"  {language}: {hand.said}")
            for line in hand.seen.splitlines():
                say(f"         | {line}")
        three = ["sol high 200k", "opus-5-5 max", "glm-5.4"]
        for name, want in (("new", {"picks": [], "typed": ""}), ("new-typed", {"picks": [], "typed": "sol high 200k"}), ("new-refused", {"picks": [], "typed": "glm-5.4 xhigh"}),
                           ("new-three", {"picks": three, "typed": ""}), ("new-phone", {"picks": [], "typed": "sol high 200k", "phone": True}),
                           ("new-three-phone", {"picks": three, "typed": "", "phone": True})):
            hand = browser.perform(running.server, "picture-new", want, running.world.root / f"models-{name}.png", language="ko", scale=2, fonts=tools.fonts)
            say(f"  {name}: {hand.error or hand.said or 'drawn'}")
            for line in hand.seen.splitlines():
                say(f"         | {line}")
        for task, want in (("edit", {"order": "main"}), ("why", {"order": "main", "keeper": "planner"}), ("replace", {"from": "claude-opus-5-5", "to": "glm-5.3"}), ("phone", {}), ("phone-en", {})):
            hand = browser.perform(running.server, f"picture-{task.removesuffix('-en')}", want, running.world.root / f"models-{task}.png",
                                   language="en" if task.endswith("-en") else "ko", scale=2, fonts=tools.fonts)
            say(f"  {task}: {hand.error or hand.said or 'drawn'}")
            for line in hand.seen.splitlines():
                say(f"         | {line}")


def crowd(tools: Tools) -> None:
    """The same kind of work where there is much more to look through."""
    for screen, perform in screens.built(tools).items():
        rows = [do(tools, screen, 90 + at, task, perform) for at, task in enumerate(IN_A_CROWD) if screen in task.screens]
        keep(tools.out / f"{screen}-crowd.json", rows)
        for row in rows:
            say(f"  {row.task.title}: {dict(row.hand.said)}")
        print_table(screen, rows)
        if not all(row.done for row in rows):
            raise RuntimeError(f"not done: {[row.task.title for row in rows if not row.done]}")


def dashboard(tools: Tools) -> None:
    every_task(tools, "dashboard")


def tui(tools: Tools) -> None:
    every_task(tools, "tui")
