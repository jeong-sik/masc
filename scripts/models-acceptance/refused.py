"""A settings file that the server does not take, corrected by hand, and one press.

A server that refused its file at the start waits, and one press has to start every Keeper. A server that runs goes on
with what it has: the same press only reads, and the screen asks before the changed file is taken in.
"""

from __future__ import annotations

import time
from collections.abc import Callable, Mapping
from dataclasses import dataclass

import screens
from hands import Hand
from measure import shape
from rig import Running, Tools, fresh, print_log_problems, say, settings
from tasks import BOTH
from world import KEEPERS, ON_ORDERS, REFUSED_AT_A_KEY, WRITTEN_BEFORE, Start, corrected, half_edited

KEEPERS_START_WITHIN_S = 90
STARTED = "started keepalive for"


@dataclass(frozen=True, slots=True)
class Case:
    task: str
    title: str
    start: Start
    # The text the person writes over the file by hand.
    text: Callable[[Running], str]
    runs_at_first: bool
    screens: tuple[str, ...] = BOTH


def by_hand(running: Running) -> str:
    return corrected(running.world)


def halfway(running: Running) -> str:
    return half_edited(running.world)


CASES: tuple[Case, ...] = (
    Case("corrected-beside", "옛 형식 파일로 거절된 서버: 열어 둔 화면에서 한 번 누르기", WRITTEN_BEFORE, by_hand, runs_at_first=False),
    Case("corrected-beside", "모르는 글쇠로 거절된 서버: 열어 둔 화면에서 한 번 누르기", REFUSED_AT_A_KEY, by_hand, runs_at_first=False),
    Case("corrected-before", "모르는 글쇠로 거절된 서버: 고친 뒤 새로 연 화면에서 한 번 누르기", REFUSED_AT_A_KEY, by_hand, runs_at_first=False),
    # A terminal's reads cannot be cut off from here.
    Case("half-edited", "도는 서버: 상태를 못 읽은 화면의 「다시 불러오기」는 읽기만 하기", ON_ORDERS, halfway, runs_at_first=True,
         screens=("dashboard",)),
)


def started(running: Running) -> int:
    return sum(STARTED in line for line in running.server.log_lines())


def up_after(running: Running) -> int:
    """How many Keepers the server has started, once all of them are or the time is over."""
    until = time.monotonic() + KEEPERS_START_WITHIN_S
    while started(running) < len(KEEPERS) and time.monotonic() < until:
        time.sleep(0.5)
    return started(running)


def judged(running: Running, case: Case, hand: Hand, at_first: int, before: Mapping[str, object] | None) -> list[str]:
    """What is wrong, or nothing."""
    wrong = [hand.error] if hand.error else []
    try:
        now = settings(running.server)
    except RuntimeError as unread:
        return [*wrong, f"{started(running)} Keepers started, and the settings cannot be read: {str(unread)[:200]}"]
    if case.runs_at_first:
        assert before is not None
        if hand.said.get("unasked") != 0:
            wrong.append(f"the press sent {hand.said.get('unasked')} saves that nobody asked for")
        if now["changedRevision"] is None or shape(now)["orders"] != shape(before)["orders"]:
            wrong.append("the server that runs took the changed file in")
        return wrong
    if at_first != 0:
        wrong.append(f"{at_first} Keepers had started on a refused file")
    if hand.said.get("early") not in (0, None):
        wrong.append(f"a press before the correction sent {hand.said['early']} saves")
    up = up_after(running)
    if up != len(KEEPERS):
        wrong.append(f"{up} of {len(KEEPERS)} Keepers started")
    if not now["running"] or now["refusal"] is not None or now["changedRevision"] is not None:
        wrong.append(f"running={now['running']} refusal={now['refusal']} changed={now['changedRevision']}")
    return wrong


def one_press(tools: Tools) -> None:
    failed: list[str] = []
    for screen, perform in screens.built(tools).items():
        for at, case in enumerate(case for case in CASES if screen in case.screens):
            with fresh(tools, f"refused-{screen}-{at}-{case.task}", case.start) as running:
                text = case.text(running)
                file = running.world.settings
                for line in running.server.log_lines():
                    if "Model setup required" in line:
                        say(f"    log: {line[:420]}")
                before = settings(running.server) if case.runs_at_first else None
                at_first = started(running)
                if case.task == "corrected-before":
                    file.write_text(text)
                hand = perform(running, case.task, {"file": str(file), "text": text})
                wrong = judged(running, case, hand, at_first, before)
                say(f"  {'FAIL' if wrong else 'ok  '} {screen}: {case.title}: {'; '.join(wrong) or 'as it should be'}")
                say(f"       {started(running)} Keepers started; the screen said {dict(hand.said)}")
                for save in hand.saves:
                    say(f"       save [{', '.join(save.changes)}] -> {save.status} {save.code or ''} {list(save.refusals) or ''}".rstrip())
                for line in hand.seen.splitlines()[:40]:
                    say(f"         | {line}")
                if wrong:
                    failed.append(f"{screen}: {case.title}")
                    print_log_problems(running.server)
    if failed:
        raise RuntimeError(f"not as it should be: {failed}")
