"""The tasks of the design (RFC-models-are-accounts-and-orders, section 4), and what says that one is done.

Both screens do the same tasks and are judged here in the same way: by the
settings file and by the calls that reached the stand-ins. Only the two tasks
that are about reading, 6 and 7, are judged by what the screen said, and that
is held against what the stand-ins did, not against the server's own answer.
"""

from __future__ import annotations

import difflib
import json
import time
import tomllib
from collections.abc import Callable, Mapping, Sequence
from dataclasses import dataclass
from typing import Any

from hands import Hand
from rig import Running, say, settings, standing
from world import FROM_0_88, KEEPERS, ON_ORDERS, WITH_ONE_KEPT_ASIDE, Start, clock

type Want = Mapping[str, Any]
TURN_TIMEOUT_S = 120
BOTH = ("dashboard", "tui")
CHECK_TIMEOUT_S = 240


@dataclass(frozen=True, slots=True)
class Verdict:
    ok: bool
    because: str


@dataclass(frozen=True, slots=True)
class Task:
    id: str
    # The number in the design. The others are the tasks the screen was tried with while it was made.
    rfc: int | None
    title: str
    want: Want
    judge: Callable[[Running, Want, Hand], Verdict]
    # The Keepers that get a message before the task, so that the server knows who answers, who rests and who is refused.
    asked_first: tuple[str, ...] = ()
    writes: bool = True
    screens: tuple[str, ...] = BOTH
    start: Start = ON_ORDERS


# --- What is on the disk ------------------------------------------------------------------------------------------


def file(running: Running) -> dict[str, Any]:
    return tomllib.loads(running.world.settings.read_text())


def steps(stored: Mapping[str, Any], order: str) -> list[dict[str, Any]]:
    return stored["runtime"]["orders"].get(order, {}).get("steps", [])


def named(step: Mapping[str, Any]) -> str:
    return " ".join(str(step[key]) for key in ("service", "model", "effort") if key in step)


def listed(found: Sequence[Mapping[str, Any]]) -> str:
    return " -> ".join(named(step) for step in found) or "nothing"


def order_of(stored: Mapping[str, Any], keeper: str) -> str:
    runtime = stored["runtime"]
    return runtime.get("assignments", {}).get(keeper, runtime["default"])


def every_step(stored: Mapping[str, Any]) -> dict[str, dict[str, Any]]:
    """Each step that is written in the file, by where it stands."""
    runtime = stored["runtime"]
    found = {f"order {name} {at + 1}": step for name, order in runtime["orders"].items()
             for at, step in enumerate(order["steps"])}
    found |= {f"job {name} {at + 1}": step for name, job in runtime.get("exact_output_lanes", {}).items()
              for at, step in enumerate(job.get("steps", []))}
    return found


# --- What went out ------------------------------------------------------------------------------------------------


@dataclass(frozen=True, slots=True)
class Sent:
    """One call that reached a stand-in, over HTTP or as a program that was started."""

    at: float
    asked: str
    account: str
    model: str | None
    effort: str | None
    window: str | None

    def __str__(self) -> str:
        return f"{self.account} got {self.model} effort={self.effort} window={self.window}"


def sent(running: Running, asked: str, since: float) -> tuple[Sent, ...]:
    """The calls of one kind since then, in the order they came."""
    found = [Sent(at=call["at"], asked=str(call["asked"]), account=str(call.get("email")), model=text(call.get("model")),
                  effort=text(call.get("effort")), window=text(call.get("window")))
             for call in running.world.cli_calls()]
    found += [Sent(at=call.at, asked=call.asked, account=call.key, model=call.model,
                   effort=text(call.sent.get("reasoning_effort")), window=None)
              for call in running.world.provider.taken()]
    return tuple(sorted((call for call in found if call.asked == asked and call.at >= since), key=lambda call: call.at))


def text(value: object) -> str | None:
    return None if value is None else str(value)


def ask_a_keeper(running: Running, keeper: str) -> tuple[Sent, ...]:
    """The calls that one message to a Keeper makes."""
    began = time.time()
    body = {"name": keeper, "message": "Say hello.", "request_id": f"kmsg-{time.monotonic_ns()}"}
    try:
        for _, data in running.server.events("/api/v1/keepers/chat/stream", body, timeout=TURN_TIMEOUT_S):
            if isinstance(data, dict) and data.get("type") == "RUN_ERROR":
                say(f"    the turn of {keeper} failed: {json.dumps(data, ensure_ascii=False)[:500]}")
    except TimeoutError as late:
        say(f"    a message to {keeper}: {late}")
    return sent(running, "turn", began)


def check(running: Running, asked: Sequence[Mapping[str, object]]) -> tuple[Sent, ...]:
    began = time.time()
    for _, data in running.server.events("/api/v1/runtime/models/check", {"steps": list(asked)}, timeout=CHECK_TIMEOUT_S):
        if isinstance(data, dict) and not data.get("answered"):
            say(f"    no answer: {json.dumps(data, ensure_ascii=False)[:400]}")
    return sent(running, "check", began)


def meet_the_accounts(running: Running, keepers: Sequence[str]) -> None:
    """Messages that go past the accounts that rest or refuse: a question on the side leaves no trace of those."""
    for keeper in keepers:
        say(f"    a message to {keeper}: " + ("; ".join(map(str, ask_a_keeper(running, keeper))) or "no call went out"))
    for service in settings(running.server)["services"]:
        for account in service["accounts"]:
            say(f"    {account['label']}: {standing(account['standing'])}")


def first_call(running: Running, keeper: str, model: str) -> Verdict:
    calls = ask_a_keeper(running, keeper)
    return Verdict(bool(calls) and calls[0].model == model,
                   f"a message to {keeper}: " + ("; ".join(map(str, calls)) or "no call went out"))


def both(first: Verdict, second: Verdict) -> Verdict:
    return Verdict(first.ok and second.ok, f"{first.because} | {second.because}")


# --- The judges ---------------------------------------------------------------------------------------------------


def connected(running: Running, want: Want, hand: Hand) -> Verdict:
    """The account is in the file, and the next turn of a Keeper goes out on it."""
    stored = file(running)
    new = [name for name in stored["providers"] if name not in running.world.labels]
    service = next((service for service in settings(running.server)["services"]
                    if any(account["name"] in new for account in service["accounts"])), None)
    in_file = Verdict(len(new) == 1 and service is not None and service["name"] == want["name"],
                      f"new accounts: {', '.join(new) or 'none'}, of {service and service['name']}")
    calls = ask_a_keeper(running, "planner")
    went = Verdict(any(call.account == want["answers"] for call in calls),
                   "a message to planner: " + ("; ".join(map(str, calls)) or "no call went out"))
    return both(both(in_file, went), Verdict(True, f"the screen said: {hand.said.get('answer')}"))


def everybody(running: Running, want: Want, hand: Hand) -> Verdict:
    del hand
    stored = file(running)
    default = stored["runtime"]["default"]
    elsewhere = [keeper for keeper in KEEPERS if order_of(stored, keeper) != default]
    kept = [step["model"] for step in steps(stored, default)]
    in_file = Verdict(kept == want["models"] and not elsewhere,
                      f"default {default}: {listed(steps(stored, default))}; Keepers elsewhere: {elsewhere or 'none'}")
    return both(in_file, first_call(running, "code-reviewer", want["models"][0]))


def sized(running: Running, want: Want, hand: Hand) -> Verdict:
    del hand
    stored = file(running)
    default = stored["runtime"]["default"]
    order = stored["runtime"]["orders"][default]
    step = order["steps"][0]
    in_file = Verdict(step["model"] == want["model"] and step.get("effort") == want["effort"]
                      and order.get("max-context") == want["tokens"],
                      f"default {default}: {listed(order['steps'])}, max-context={order.get('max-context')}")
    calls = ask_a_keeper(running, "planner")
    went = any(call.model == want["model"] and call.effort == want["effort"] and call.window == str(want["tokens"]) for call in calls)
    return both(in_file, Verdict(went, "a message to planner: " + ("; ".join(map(str, calls)) or "no call went out")))


def moved(running: Running, want: Want, hand: Hand) -> Verdict:
    del hand
    stored = file(running)
    now = order_of(stored, want["keeper"])
    others = {keeper: order_of(stored, keeper) for keeper in KEEPERS if keeper != want["keeper"]}
    kept = others == {keeper: order or "main" for keeper, order in KEEPERS.items() if keeper != want["keeper"]}
    in_file = Verdict(now == want["to"] and kept, f"{want['keeper']} is on {now}; the others stayed: {kept}")
    return both(in_file, first_call(running, want["keeper"], steps(stored, want["to"])[0]["model"]))


def described(running: Running, want: Want, hand: Hand) -> Verdict:
    del hand
    stored = file(running)
    last = steps(stored, want["order"])[-1]
    row = stored["runtime"]["services"].get(want["name"], {}).get("models", {}).get(want["model"], {})
    in_file = Verdict(last.get("model") == want["model"] and last.get("effort") == want["effort"]
                      and row.get("max-context") == want["tokens"],
                      f"last step {named(last)}; the service says max-context={row.get('max-context')}")
    calls = check(running, [{key: last[key] for key in ("service", "model", "effort") if key in last}])
    went = [call for call in calls if call.model == want["model"] and call.effort == want["effort"]]
    shows_window = not want["sends_window"] or any(call.window == str(want["tokens"]) for call in went)
    return both(in_file, Verdict(bool(went) and shows_window, "; ".join(map(str, calls)) or "no call went out"))


def rests_of(running: Running) -> dict[str, float]:
    """When each resting account answers again, from what its stand-in said."""
    busy = [call for call in running.world.provider.taken() if call.status == 429]
    glm = {"glm-a": busy[-1].at + running.world.glm_retry_after_s} if busy else {}
    return {"claude-a": float(running.world.claude_rests_until), **glm}


def says_time(said: str, at: float | None) -> bool:
    """A minute on either side: the server rounds, and the answer took a moment. An account nobody asked has no time."""
    return at is not None and any(clock(at + minute * 60) in said for minute in (-1, 0, 1))


def why(running: Running, want: Want, hand: Hand) -> Verdict:
    said = str(hand.said.get("why", ""))
    rests = rests_of(running)
    # main: Claude rests, GLM asked to come back later, Codex A answers; Codex B is signed out, so the spare is next.
    wanted = {"the model": "gpt-6.2-sol medium" in said, "its account": "Codex A" in said,
              "Claude is passed over": "claude-opus-5-5 high" in said and says_time(said, rests.get("claude-a")),
              "GLM is passed over": "glm-5.4" in said and says_time(said, rests.get("glm-a")),
              "who is next": "last-resort" in said}
    missing = [name for name, is_said in wanted.items() if not is_said]
    del want
    return Verdict(not missing, f"missing: {', '.join(missing) or 'nothing'}; it said: {said}")


def resting(running: Running, want: Want, hand: Hand) -> Verdict:
    rests = rests_of(running)
    said = {name: str(line) for name, line in hand.said.items()}
    # A person has to help the other two, and each in its own way: a key has no login to go back to.
    asks = {"router-a": "키", "codex-b": "로그인"}
    ok = {name: asks[name] in said.get(name, "") if name in asks else says_time(said.get(name, ""), rests.get(name))
          for name in want["accounts"]}
    return Verdict(all(ok.values()), "; ".join(f"{name}: {'ok' if ok[name] else 'WRONG'} «{said.get(name)}»" for name in ok))


def replaced(running: Running, want: Want, hand: Hand) -> Verdict:
    stored = every_step(file(running))
    left = [at for at, step in stored.items() if step["model"] == want["from"]]
    now = {at: named(step) for at, step in stored.items() if step["model"] == want["to"]}
    in_file = Verdict(not left and len(now) == want["places"] and len(hand.saves) == 1,
                      f"{len(left)} steps still call {want['from']}; {now}; saves: {len(hand.saves)}")
    first = steps(file(running), "main")[0]
    calls = check(running, [{key: first[key] for key in ("service", "model", "effort") if key in first}])
    return both(in_file, Verdict(any(call.model == want["to"] for call in calls),
                                 "; ".join(map(str, calls)) or "no call went out"))


def first_model(running: Running, want: Want, hand: Hand) -> Verdict:
    del hand
    now = steps(file(running), want["order"])
    return both(Verdict(now[0]["model"] == want["model"] and len(now) == 3, listed(now)),
                first_call(running, "planner", want["model"]))


def listed_model(running: Running, want: Want, hand: Hand) -> Verdict:
    del hand
    now = steps(file(running), want["order"])
    return Verdict(now[-1]["model"] == want["model"] and len(now) == 3, listed(now))


def effort(running: Running, want: Want, hand: Hand) -> Verdict:
    del hand
    now = steps(file(running), want["order"])
    return Verdict(now[want["step"]].get("effort") == want["effort"], listed(now))


def account_order(running: Running, want: Want, hand: Hand) -> Verdict:
    del hand
    now = file(running)["runtime"]["services"][want["service"]]["accounts"]
    return Verdict(now == want["after"], f"{want['service']}: {', '.join(now)}")


def job(running: Running, want: Want, hand: Hand) -> Verdict:
    del hand
    stored = file(running)
    own = stored["runtime"].get("exact_output_lanes", {}).get(want["id"], {}).get("steps", [])
    main = [step["model"] for step in steps(stored, "main")]
    return Verdict(bool(own) and own[0]["model"] == want["model"] and main[0] == "claude-opus-5-5",
                   f"{want['id']}: {listed(own)}; main stayed: {', '.join(main)}")


def window(running: Running, want: Want, hand: Hand) -> Verdict:
    del running
    said = f"{hand.said.get('size')} {hand.said.get('note')}"
    return Verdict(all(part in said for part in want["says"]), f"it said: {said}")


def disconnected(running: Running, want: Want, hand: Hand) -> Verdict:
    """The account and the steps nobody else answers are out of the file, and nothing else of it has changed."""
    left = tomllib.loads(running.untouched.decode())
    del left["providers"][want["account"]]
    left["runtime"]["services"].pop(want["service"], None)
    for order, number in want["lost"].items():
        del left["runtime"]["orders"][order]["steps"][number - 1]
    stored = file(running)
    in_file = Verdict(stored == left, "; ".join(f"{order}: {listed(steps(stored, order))}" for order in want["lost"])
                      + ("" if stored == left else f"; the file differs:\n{difference(running)}"))
    shown = hand.said.get("shown")
    last = str(shown[-1]) if isinstance(shown, list) and shown else ""
    unsaid = [place for order, number in want["lost"].items() if (place := f"「{order}」 순서 {number}번") not in last]
    answers = [save.status for save in hand.saves]
    agreed = Verdict(not unsaid and answers in want["saves"],
                     f"not said before the last press: {', '.join(unsaid) or 'nothing'}; it said: {shown}; saves: {answers}")
    return both(in_file, agreed)


def taken_back(running: Running, want: Want, hand: Hand) -> Verdict:
    """Two saves were taken, and the file is the one it was, to the last comment."""
    del want
    same = running.world.settings.read_bytes() == running.untouched
    answers = [save.status for save in hand.saves]
    return Verdict(same and answers == [200, 200],
                   f"the file is {'the same' if same else 'another:'}{'' if same else chr(10) + difference(running)}; "
                   f"saves: {answers}; it said: {dict(hand.said)}")


def answered_by(running: Running, wanted: Mapping[str, Sequence[str]]) -> Verdict:
    """Each of these Keepers gets a message, and the last call that goes out for it is on this account and this model."""
    went = {keeper: ask_a_keeper(running, keeper) for keeper in wanted}
    ok = all(calls and [calls[-1].account, calls[-1].model] == list(wanted[keeper]) for keeper, calls in went.items())
    return Verdict(ok, "; ".join(f"a message to {keeper}: " + ("; ".join(map(str, calls)) or "no call went out")
                                 for keeper, calls in went.items()))


def let_in(running: Running, want: Want, hand: Hand) -> Verdict:
    """The account stands where it stood, the screen says that it answers, and a Keeper is answered by it.

    A login leaves the settings as they were. A new key is another file, so the place of that is all that changes.
    """
    stored, before = file(running), tomllib.loads(running.untouched.decode())
    if "key" in want:
        for each in (stored, before):
            del each["providers"][want["account"]]["credentials"]
    in_file = Verdict(stored == before, "the settings are the same" if stored == before else
                      f"the file differs:\n{difference(running)}")
    said = {name: str(words) for name, words in hand.said.items()}
    unsaid = [name for name, words in said.items() if "초 만에 답했습니다" not in words]
    told = Verdict(bool(said) and not unsaid, f"no answer in: {', '.join(unsaid) or 'nothing'}; it said: {said}")
    return both(both(in_file, told), answered_by(running, {want["keeper"]: want["answers"]}))


NOT_ON_ONE = "순서를 쓰지 않아"
GOES_ON = "Keeper는 지금 쓰는 모델을 그대로 씁니다"


def on_no_order(running: Running, want: Want, hand: Hand) -> Verdict:
    """The screen says of each Keeper that it is on no order and who answered it last, and calls nothing an order that is none.

    Where the dashboard has the orders of the workspace or of one Keeper, it also says that the Keepers go on as before.
    """
    said = {name: str(words) for name, words in hand.said.items()}
    runtime = file(running)["runtime"]
    wrong = [f"the list has no {part}" for part in ("순서를 쓰지 않는 Keeper", *want["keepers"]) if part not in said.get("list", "")]
    for keeper, (_, model) in want["keepers"].items():
        for place in (keeper, f"the head of {keeper}", f"the settings of {keeper}"):
            if place == keeper or place in said:
                wrong += [f"{place}: no «{part}»" for part in (NOT_ON_ONE, model) if part not in said.get(place, "")]
    for place, words in said.items():
        if (place == "the orders" or place.startswith("the settings of ")) and GOES_ON not in words:
            wrong.append(f"{place}: no «{GOES_ON}»")
        wrong += [f"{place}: calls {name} an order" for name in (runtime["default"], *runtime["lanes"]) if f"「{name}」 순서" in words]
    return Verdict(not wrong, f"wrong: {'; '.join(wrong) or 'nothing'}; it said: {json.dumps(said, ensure_ascii=False)}")


def nobody_on_it(running: Running, want: Want, hand: Hand) -> Verdict:
    """The new order is there and nobody is on it: every old line stands, and the Keepers are answered as they were."""
    stored = file(running)
    orders = stored["runtime"].pop("orders", {})
    changed = difference(running)
    gone = [row for row in changed.splitlines()[2:] if row.startswith("-")]
    answers = [save.status for save in hand.saves]
    in_file = Verdict(stored == tomllib.loads(running.untouched.decode()) and not gone
                      and [step["model"] for order in orders.values() for step in order["steps"]] == [want["model"]]
                      and answers == want["saves"], f"saves: {answers}; the file has changed by:\n{changed}")
    return both(in_file, answered_by(running, want["keepers"]))


def all_on_it(running: Running, want: Want, hand: Hand) -> Verdict:
    """The new order is the default and nobody is set apart. The lane, the runtimes and the jobs of the old file stand."""
    stored, before = file(running), tomllib.loads(running.untouched.decode())
    orders, apart = stored["runtime"].pop("orders", {}), stored["runtime"].pop("assignments", {})
    default = stored["runtime"].pop("default")
    del before["runtime"]["assignments"], before["runtime"]["default"]
    answers = [save.status for save in hand.saves]
    in_file = Verdict(stored == before and list(orders) == [default] and not apart
                      and [step["model"] for step in orders[default]["steps"]] == [want["model"]]
                      and answers == want["saves"], f"saves: {answers}; the file has changed by:\n{difference(running)}")
    return both(in_file, answered_by(running, want["keepers"]))


def difference(running: Running) -> str:
    before, now = running.untouched.decode().splitlines(), running.world.settings.read_text().splitlines()
    return "\n".join(difflib.unified_diff(before, now, "before", "now", n=1, lineterm=""))


# --- The tasks ----------------------------------------------------------------------------------------------------

# Between them, these two go past every account that rests or refuses.
PAST_EVERY_ACCOUNT = ("planner", "discord-host")
# Who answers the two Keepers of the 0.88.0 file: the one model of its default, and the end of its lane, whose first rests.
AS_IN_0_88 = {"planner": ["codex-a@example.com", "gpt-6.2-sol"], "writer": ["studio-box", "Inkling-2-Base"]}
ON_THE_NEW_ONE = {keeper: ["codex-a@example.com", "gpt-6.3-astra"] for keeper in AS_IN_0_88}

TASKS: tuple[Task, ...] = (
    # Every account the default order has before the last step rests, so a new one is called first.
    Task("connect-login", 1, "두 번째 Claude Code 구독을 연결해 Keeper 가 쓰게",
         {"service": "Claude Code", "name": "claude-code", "answers": "claude-new@example.com"}, connected),
    Task("connect-key", 2, "GLM 키를 넣고 그 모델을 쓰게",
         {"service": "GLM Coding Plan", "name": "glm-coding", "key": "stand-in-key-glm-new", "answers": "glm-new"},
         connected),
    Task("sized-order", 3, "창 크기와 추론 강도를 정해 모델 하나 더하기 (목록에 있는 모델)",
         {"model": "gpt-6.2-sol", "effort": "xhigh", "window": "180k", "tokens": 180_000}, sized),
    Task("described-model", 3, "창 크기와 추론 강도를 정해 모델 하나 더하기 (목록에 없는 모델, Codex)",
         {"order": "review", "service": "Codex", "name": "codex", "model": "gpt-nova-7", "window": "300k",
          "tokens": 300_000, "effort": "high", "sends_window": True}, described),
    Task("described-model", 3, "창 크기와 추론 강도를 정해 모델 하나 더하기 (목록에 없는 모델, 내 서버)",
         {"order": "review", "service": "Studio box", "name": "studio-box", "model": "Inkling-3-Preview",
          # Nobody said which efforts this model takes, and the server then sends none to an API.
          "window": "300k", "tokens": 300_000, "effort": None, "sends_window": False}, described),
    Task("everybody", 4, "A, B, C 를 모두의 기본으로",
         {"models": ["gpt-6.2-sol", "claude-opus-5-5", "glm-5.4"]}, everybody),
    Task("move-keeper", 5, "Keeper 하나를 다른 순서로 (누르기)",
         {"keeper": "writer", "from": "main", "to": "review"}, moved),
    # A terminal has no pointer that drags.
    Task("drag-keeper", 5, "Keeper 하나를 다른 순서로 (끌기)",
         {"keeper": "writer", "from": "main", "to": "review"}, moved, screens=("dashboard",)),
    Task("why", 6, "왜 지금 그 모델로 답하는지", {"keeper": "planner"}, why, asked_first=PAST_EVERY_ACCOUNT, writes=False),
    Task("resting", 7, "쉬거나 막힌 계정과 돌아오는 때",
         {"accounts": ["claude-a", "glm-a", "router-a", "codex-b"]}, resting, asked_first=PAST_EVERY_ACCOUNT, writes=False),
    Task("replace", 8, "새 모델로 쓰던 곳 모두 바꾸기",
         {"from": "claude-opus-5-5", "to": "claude-opus-5-6", "places": 4}, replaced),
    Task("first-model", None, "기본 순서의 1번 모델 바꾸기", {"order": "main", "model": "gpt-6.3-astra"}, first_model),
    Task("listed-model", None, "목록에 있는 모델을 순서에 넣기",
         {"order": "review", "model": "moonshotai/kimi-k3"}, listed_model),
    Task("effort", None, "추론 강도 바꾸기", {"order": "main", "step": 0, "effort": "max"}, effort),
    Task("account-order", None, "계정 순서 바꾸기 (메뉴)",
         {"service": "codex", "account": "codex-b", "after": ["codex-b", "codex-a"]}, account_order),
    Task("drag-account", None, "계정 순서 바꾸기 (끌기)",
         {"service": "codex", "account": "codex-b", "before": "codex-a", "after": ["codex-b", "codex-a"]}, account_order,
         screens=("dashboard",)),
    Task("job", None, "내부 작업 하나의 모델 따로 정하기",
         {"id": "board_attention_exact", "job": "게시판 글 전하기", "model": "glm-5.3-flash"}, job),
    Task("paste-code", None, "다른 컴퓨터의 브라우저에서 로그인하고 받은 코드 붙여 넣기",
         {"service": "Claude Code", "name": "claude-code", "code": "stand-in-code#stand-in-state",
          "answers": "claude-new@example.com"}, connected),
    # Both are let in where they stand, in the order of this Keeper: the key comes first there, and the login after it.
    Task("sign-in-again", None, "로그인이 풀린 계정에 다시 로그인",
         {"account": "codex-b", "keeper": "discord-host", "answers": ["codex-b@example.com", "gpt-6.2-sol"]}, let_in,
         asked_first=("discord-host",), writes=False),
    Task("replace-key", None, "거절된 키를 바꾸고 불러 보기",
         {"account": "router-a", "key": "stand-in-key-router-new", "keeper": "discord-host",
          "answers": ["router-new", "deepseek/deepseek-v4-flash"]}, let_in,
         asked_first=("discord-host",), screens=("dashboard",)),
    # The dashboard counts the step before the press. The terminal asks the server, whose refusal names it.
    Task("disconnect", None, "계정 연결 끊기 (그 계정만 답하던 칸 하나)",
         {"account": "router-a", "service": "openrouter", "lost": {"quick": 1}, "saves": [[200], [400, 200]]}, disconnected),
    Task("disconnect", None, "계정 연결 끊기 (설정만 봐서는 모르는 칸이 하나 더)",
         {"account": "attic-box", "service": "attic-box", "lost": {"attic": 2, "drafts": 1}, "saves": [[400, 200]]},
         disconnected, start=WITH_ONE_KEPT_ASIDE),
    Task("undo", None, "기본 순서의 1번 모델을 바꾸고 되돌리기", {"order": "main", "model": "gpt-6.3-astra"}, taken_back),
    Task("window", None, "상한이 모델보다 넓은 순서의 실제 창 크기와 그것을 정한 모델",
         {"order": "quick", "says": ["131k", "4번 Inkling-2-Mini"]}, window, writes=False),
    # What somebody sees first who comes from 0.88.0 with the settings file they had.
    Task("on-no-order", None, "0.88 설정 파일: 순서 없는 Keeper 의 까닭 읽기", {"keepers": AS_IN_0_88}, on_no_order,
         asked_first=tuple(AS_IN_0_88), writes=False, start=FROM_0_88),
    Task("first-order", None, "0.88 설정 파일: 첫 순서를 만들기만 하기",
         {"model": "gpt-6.3-astra", "keepers": AS_IN_0_88, "saves": [200]}, nobody_on_it, start=FROM_0_88),
    Task("everybody-over", None, "0.88 설정 파일: 첫 순서로 모두 옮기기",
         {"model": "gpt-6.3-astra", "keepers": ON_THE_NEW_ONE, "saves": [200, 200]}, all_on_it, start=FROM_0_88),
    Task("everybody-back", None, "0.88 설정 파일: 모두 옮긴 것을 되돌리기",
         {"model": "gpt-6.3-astra", "keepers": AS_IN_0_88, "saves": [200, 200, 200]}, nobody_on_it, start=FROM_0_88),
)
