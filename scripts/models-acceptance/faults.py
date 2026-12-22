"""The four planted faults of the design: each must be caught when it is saved, and point at the step to correct.

What the screen lets a person do is done on the screen. Where the screen
stops the person before the save, that is written down, and the same mistake
is sent as a save of its own.
"""

from __future__ import annotations

import json
from collections.abc import Callable, Mapping
from dataclasses import dataclass
from typing import Any

import browser
from hands import Hand
from rig import Running, Tools, fresh, say, settings, step_of
from server import Refused
from tasks import Verdict

ORDER = "review"
SAVE = "/api/v1/runtime/models"


@dataclass(frozen=True, slots=True)
class Fault:
    title: str
    task: str
    want: Mapping[str, object]
    # What the screen has to show or do.
    shown: Callable[[Hand], Verdict]
    # The step that is sent past the screen, and the refusal it must get. `None` when the screen sent it.
    step: Mapping[str, object] | None
    refusal: Mapping[str, object]


def said(hand: Hand, name: str) -> list[str]:
    found = hand.said.get(name)
    return [str(line) for line in found] if isinstance(found, list) else []


def no_such_service(hand: Hand) -> Verdict:
    return Verdict(not said(hand, "options") and bool(said(hand, "none")),
                   f"offers {said(hand, 'options') or 'nothing'} and says {said(hand, 'none')}")


def no_account(hand: Hand) -> Verdict:
    marked = said(hand, "steps")
    return Verdict(len(marked) == 1 and "켜진 계정이 없습니다" in marked[0], f"marks {marked}; note {said(hand, 'notes')}")


def no_window(hand: Hand) -> Verdict:
    asks = said(hand, "asks")
    return Verdict(hand.said.get("disabled") is True and any("컨텍스트 크기" in line for line in asks),
                   f"cannot be saved: {hand.said.get('disabled')}; asks {asks}")


def no_such_effort(hand: Hand) -> Verdict:
    marked = said(hand, "marked")
    return Verdict(hand.said.get("disabled") is True and bool(marked), f"cannot be saved: {hand.said.get('disabled')}; marks {marked}")


FAULTS: tuple[Fault, ...] = (
    Fault("없는 서비스", "fault-service", {"order": ORDER, "service": "no-such-service", "model": "gpt-9"}, no_such_service,
          {"service": "no-such-service", "model": "gpt-9"},
          {"code": "unknown_service", "order": ORDER, "step": 2, "service": "no-such-service"}),
    Fault("켜진 계정이 없는 새 칸", "fault-account", {"order": ORDER, "account": "router-a", "model": "moonshotai/kimi-k3"},
          no_account, None, {"code": "nobody_answers", "order": ORDER, "step": 2}),
    Fault("창 크기를 아무도 모르는 모델", "fault-window", {"order": ORDER, "model": "nova-9-preview", "service": "OpenRouter"},
          no_window, {"service": "openrouter", "model": "nova-9-preview"},
          {"code": "unknown_window", "order": ORDER, "step": 2, "service": "openrouter", "model": "nova-9-preview"}),
    Fault("모델이 받지 않는 강도", "fault-effort", {"from": "claude-opus-5-5", "to": "gpt-6.3-astra"}, no_such_effort,
          {"service": "codex", "model": "gpt-6.3-astra", "effort": "max"},
          {"code": "effort_not_taken", "order": ORDER, "step": 2, "takes": ["low", "medium", "high"]}),
)


def refusal_of(running: Running, step: Mapping[str, object]) -> list[dict[str, Any]]:
    """Adds the step to the end of the order, past the screen."""
    view = settings(running.server)
    order = next(row for row in view["orders"] if row["name"] == ORDER)
    steps = [step_of(view, ORDER, at) for at in range(len(order["steps"]))]
    body = {"expected_revision": view["revision"], "changes": [
        {"change": "set_order", "order": ORDER, "max_context": order["contextLimit"], "steps": [*steps, dict(step)]}]}
    try:
        answer = running.server.post(SAVE, body)
    except Refused as refused:
        say(f"       the save was answered {refused.status}: {refused.body[:500]}")
        return json.loads(refused.body).get("refusals", []) if refused.status == 400 else []
    say(f"       the save was TAKEN: {json.dumps(answer)[:300]}")
    return []


def caught(tools: Tools, at: int, fault: Fault) -> bool:
    with fresh(tools, f"fault-{at}") as running:
        kept = running.world.settings.read_bytes()
        hand = browser.perform(running.server, fault.task, fault.want, running.world.root / "screen.png")
        shown = Verdict(False, hand.error) if hand.error else fault.shown(hand)
        say(f"  {'ok  ' if shown.ok else 'FAIL'} {fault.title}, on the screen: {shown.because}")
        if fault.step is None:
            refusals = [dict(refusal) for save in hand.saves if save.status == 400 for refusal in save.refusals]
        else:
            refusals = refusal_of(running, fault.step)
            if running.world.settings.read_bytes() != kept:
                say("       FAIL the settings file changed")
                return False
        points = any(all(refusal.get(key) == value for key, value in fault.refusal.items()) for refusal in refusals)
        say(f"  {'ok  ' if points else 'FAIL'} {fault.title}, as a save: {refusals or 'no refusal'}")
        if not shown.ok:
            for line in hand.seen.splitlines()[:60]:
                say(f"         | {line}")
        return shown.ok and points


def planted(tools: Tools) -> None:
    missed = [fault.title for at, fault in enumerate(FAULTS) if not caught(tools, at, fault)]
    if missed:
        raise RuntimeError(f"not caught, or not pointed at: {missed}")
