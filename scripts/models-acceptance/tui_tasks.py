"""The same tasks on the terminal's Models screen, as a person does them.

`measure.py` gives each task a server that is running and signed in, and judges
it as it judges the dashboard: by the settings file and by the calls that went
out. A task starts on the first screen of masc_tui, so the key that opens the
Models screen is counted. How the server answered each save is read from its
audit log.
"""

from __future__ import annotations

import json
import re
from collections.abc import Callable, Mapping
from pathlib import Path
from typing import Any

from hands import Hand, Save
from server import Server
from terminal import BOX, Person, Rows, Stuck, Terminal, choices, cursor, line
from world import World, tui_environment

START_S, SAVE_S, ANSWER_S = 45, 20, 90
RUNTIME = "5"
EFFORT = "추론 강도"
NOT_SAVED = "아직 저장하지 않았습니다"
# The end of a row that asks an account for more models. It stands there whatever is typed, and offers none.
MORE = "계정에서 더 찾기"
# A step that goes with an account, on the list in the window that asks about it.
LOST = re.compile(r"^ [ ▎]\s+「[^」]+」 (순서|작업) \d+번(  \S.*)?$")
REFUSED = "서버가 이 설정을 적용하지 못해"
UNREAD = "서버가 아직 불러오지 않아"
NOT_READ = "모델 설정을 불러오지 못했습니다"
WAITS = (REFUSED, UNREAD, NOT_READ)
# The list of what can be connected, which opens by itself while there is neither a model nor an account.
BEGINS = ("   › ",)
CONNECTED = "계정을 연결했습니다"
SIGNED_IN = "계정에 로그인했습니다"
ANSWERED = "응답했습니다"
# The letters somebody types to find a thing on a list: the part of its name that tells it from the ones around it.
SEARCHED: Mapping[str, str] = {
    "gpt-6.2-sol": "sol", "gpt-6.3-astra": "astra", "claude-opus-5-5": "opus", "claude-opus-5-6": "opus", "glm-5.4": "5.4",
    "glm-5.3-flash": "flash", "moonshotai/kimi-k3": "kimi", "planner": "plan", "writer": "writ",
    "Claude Code": "claude", "GLM Coding Plan": "glm", "Board 글 전달": "board", "attic-box": "attic-b"}

type Want = Mapping[str, Any]


def saves(world: World) -> tuple[Save, ...]:
    """Every save the server was sent, taken or refused, in the order they came."""
    rows = [json.loads(row) for log in sorted((world.base / ".masc/audit").glob("*/*.jsonl"))
            for row in log.read_text().splitlines()]

    def changes(details: Mapping[str, Any]) -> tuple[str, ...]:
        return tuple(change["change"] for change in details.get("changes", [])) or (str(details["operation"]),)

    return tuple(Save(status=200 if row["outcome"]["status"] == "success" else 400, ms=0, changes=changes(row["details"]),
                      code=row["outcome"].get("reason"))
                 for row in rows if row["action"] == "runtime_config_write")


class Models:
    """The Models screen, and what a person does on it."""

    def __init__(self, person: Person, world: World) -> None:
        self.person = person
        self.world = world

    def open(self) -> None:
        self.person.press(RUNTIME)
        self.person.terminal.wait("the Models screen", lambda rows: any(word in row for word in ("1번부터 호출합니다", *WAITS, *BEGINS) for row in rows), START_S)
        self.person.terminal.stand_still(0.4)

    # Where things stand.

    @staticmethod
    def order(name: str):
        return line(rf"{re.escape(name)}(  |$)")

    @staticmethod
    def step(order: str, nth: int):
        return line(rf"{nth + 1}  ", after=[rf"{re.escape(order)}(  |$)"])

    @staticmethod
    def offered(model: str):
        return line(rf"{re.escape(model)}(  |$)", after=[BOX])

    @staticmethod
    def unlisted(model: str, service: str):
        return line(rf"{re.escape(model)}\s+{re.escape(service)} 제공자", after=[BOX])

    # What a person does.

    def save(self, act: Callable[[], None]) -> Save:
        """The key that saves: done once the server has answered and the screen shows it."""
        before = len(saves(self.world))
        act()
        terminal = self.person.terminal
        terminal.wait("the answer to the save", lambda _: len(saves(self.world)) > before, SAVE_S)
        terminal.stand_still(0.5)
        return saves(self.world)[-1]

    def pick(self, model: str, then: str = "enter") -> None:
        """Finds a model on the list by some letters and takes it, which saves."""
        self.person.type(SEARCHED[model])
        self.save(lambda: self.person.choose(model, self.offered(model), then))

    def find(self, what: str, letters: str) -> None:
        """Goes to a line by some letters of its name, wherever it stands."""
        self.person.press("/")
        self.person.type(letters)
        self.person.choose(what, line(rf".*{re.escape(what)}", after=[BOX]))

    def foot(self) -> list[str]:
        """What stands between the chosen line and the keys, below a list."""
        rows = self.rows()
        here = cursor(rows)
        if here is None:
            raise Stuck("no line is chosen")
        below = [row.strip() for row in rows[here + 1:]]
        keys = next((at for at, row in enumerate(below) if row.startswith("Enter ")), len(below))
        return below[:keys]

    def rows(self) -> Rows:
        return self.person.rows()


# --- The tasks ----------------------------------------------------------------------------------------------------


def everybody(at: Models, want: Want) -> None:
    at.person.press("*")
    *others, last = want["models"]
    for model in others:
        at.person.type(SEARCHED[model])
        at.person.choose(model, at.offered(model), "+")
    at.person.type(SEARCHED[last])
    at.save(lambda: at.person.choose(last, at.offered(last)))


def sized_order(at: Models, want: Want) -> None:
    model = want["model"]
    at.person.press("*")
    at.person.type(f"{SEARCHED[model]} {want['effort']} {want['window']}")
    at.person.go(model, at.offered(model))
    at.save(lambda: at.person.press("enter"))


def described_model(at: Models, want: Want) -> None:
    at.person.go(f"the order {want['order']}", at.order(want["order"]))
    at.person.press("+")
    # The order calls Codex already.
    service = "" if want["service"] == "Codex" else want["service"].split(" ")[0].lower()
    at.person.type(" ".join(word for word in (service, want["model"], want["effort"], want["window"]) if word))
    at.person.go(f"{want['model']} of {want['service']}", at.unlisted(want["model"], want["service"]))
    at.save(lambda: at.person.press("enter"))


def move_keeper(at: Models, want: Want) -> None:
    at.person.press("w")
    at.person.type(SEARCHED[want["keeper"]])
    at.person.choose(want["keeper"], line(rf"{want['keeper']}  ", after=[BOX]))
    at.save(lambda: at.person.choose(f"the order {want['to']}", line(rf"{want['to']}(  |$)", after=[BOX])))


def move_by_name(at: Models, want: Want) -> None:
    at.person.press("w")
    at.person.type(want["keeper"])
    at.person.choose(want["keeper"], line(rf"{want['keeper']}  ", after=[BOX]))
    at.person.type(want["to"])
    at.save(lambda: at.person.choose(f"the order {want['to']}", line(rf"{want['to']}(  |$)", after=[BOX])))


def tidy(at: Models, want: Want) -> Mapping[str, object]:
    """The line stands above the first line of the next part of the screen."""
    at.person.press("tab")
    at.person.press("up")
    rows = at.rows()
    here = cursor(rows)
    at.save(lambda: at.person.press("d"))
    return {"on": None if here is None else rows[here].strip(), "told": [row.strip() for row in at.rows() if "삭제했습니다" in row]}


def why(at: Models, want: Want) -> Mapping[str, object]:
    at.person.press("w")
    at.person.type(SEARCHED[want["keeper"]])
    return {"why": " ".join(at.foot())}


def resting(at: Models, want: Want) -> Mapping[str, object]:
    labels = {name: at.world.labels[name] for name in want["accounts"]}

    def said() -> dict[str, str]:
        found = {name: next((row.strip() for row in at.rows() if re.match(rf"^ [ ▎]\s*(\d\s+)?{re.escape(label)}\s+[○●✕]", row)), None)
                 for name, label in labels.items()}
        return {name: row for name, row in found.items() if row is not None}

    # The accounts stand below the orders. They are read as far as the screen shows them.
    if len(said()) < len(labels):
        at.person.press("tab")
    return said()


def replace(at: Models, want: Want) -> None:
    at.person.press("e")
    at.person.type(SEARCHED[want["from"]])
    at.person.choose(want["from"], at.offered(want["from"]))
    at.pick(want["to"])


def look(at: Models, want: Want) -> None:
    """What a person sees who has just opened the screen, and after each of these keys."""
    for key in want["press"]:
        at.person.press(key)


def first_model(at: Models, want: Want) -> None:
    at.person.choose("the first step", at.step(want["order"], 0))
    at.pick(want["model"])


def listed_model(at: Models, want: Want) -> None:
    at.person.go(f"the order {want['order']}", at.order(want["order"]))
    at.person.press("+")
    at.pick(want["model"])


def effort(at: Models, want: Want) -> None:
    at.person.choose("the step", at.step(want["order"], want["step"]))
    at.person.turn(EFFORT, want["effort"])
    at.save(lambda: at.person.press("enter"))


def account_order(at: Models, want: Want) -> None:
    at.person.press("tab")
    label = at.world.labels[want["account"]]
    at.person.go(label, line(rf"\d\s+{re.escape(label)}\s"))
    at.save(lambda: at.person.press("<"))


def job(at: Models, want: Want) -> None:
    at.find(want["job"], SEARCHED[want["job"]])
    at.person.press("+")
    at.pick(want["model"])


def disconnect(at: Models, want: Want) -> Mapping[str, object]:
    label = at.world.labels[want["account"]]

    def lost() -> str:
        return " ".join(row.strip(" ▎") for row in at.rows() if LOST.match(row))

    at.find(label, SEARCHED.get(label, label))
    at.person.press("d")
    shown = [lost()]
    if at.save(lambda: at.person.press("enter")).status == 400:
        shown.append(lost())
        # Steps go too, and that is agreed to with a key of its own.
        at.save(lambda: at.person.press("y"))
    return {"shown": shown}


def undo(at: Models, want: Want) -> None:
    first_model(at, want)
    at.save(lambda: at.person.press("u"))


def undo_three(at: Models, want: Want) -> Mapping[str, object]:
    """Three saves, and back to where it was one press at a time."""
    effort(at, want)
    account_order(at, want)
    at.person.press("back tab")
    first_model(at, want)
    said = []
    for _ in range(3):
        at.save(lambda: at.person.press("u"))
        said.append(next((row.strip() for row in at.rows() if "되돌렸습니다" in row), ""))
    return {"said": said}


def taken_in(at: Models) -> Mapping[str, object]:
    """One key, and the orders of the file are the ones that are used."""
    before = [row.strip() for row in at.rows() if any(word in row for word in WAITS)]
    at.person.press("r")
    at.person.terminal.wait("the settings of the corrected file", lambda rows: not any(word in row for word in WAITS for row in rows)
                            and any("1번부터 호출합니다" in row for row in rows), SAVE_S)
    return {"before": before}


def corrected_beside(at: Models, want: Want) -> Mapping[str, object]:
    # Nothing is sent for a file that is still wrong.
    sent = len(saves(at.world))
    at.person.press("r")
    at.person.terminal.stand_still(2)
    early = len(saves(at.world)) - sent
    Path(want["file"]).write_text(want["text"])
    return {"early": early, **taken_in(at)}


def corrected_before(at: Models, want: Want) -> Mapping[str, object]:
    return taken_in(at)


def window(at: Models, want: Want) -> Mapping[str, object]:
    order = at.order(want["order"])
    at.find(want["order"], want["order"])
    rows = at.rows()
    here = order(rows)
    keys = next((row for row in range(len(rows) - 1, 0, -1) if rows[row].strip().startswith("Enter ")), None)
    if here is None or keys is None:
        raise Stuck("the order or its keys are not on the screen")
    return {"size": rows[here].strip(), "note": " ".join(row.strip() for row in rows[keys - 3:keys])}


def answered(at: Models, done: str = CONNECTED) -> Mapping[str, object]:
    """The account is asked by itself, and the task ends with its answer on the screen."""
    at.person.terminal.wait("the answer of the account",
                            lambda rows: any(done in row for row in rows) and any(ANSWERED in row for row in rows), ANSWER_S)
    return {"answer": " ".join(at.foot() + [row.strip() for row in at.rows() if done in row or ANSWERED in row])}


def sign_in(at: Models, want: Want) -> None:
    at.person.press("a")
    at.person.terminal.wait("what can be connected", lambda rows: any(row.startswith("   › ") for row in rows), START_S)
    at.person.type(SEARCHED[want["service"]])
    at.person.choose(want["service"], line(rf"{re.escape(want['service'])}\s+브라우저로 로그인", after=[BOX]))


def connect_login(at: Models, want: Want) -> Mapping[str, object]:
    sign_in(at, want)
    # The page of the provider is left out: signing in there is the same work on every screen.
    return answered(at)


def paste_code(at: Models, want: Want) -> Mapping[str, object]:
    sign_in(at, want)
    at.person.terminal.wait("that the program takes a code", lambda rows: any("Paste code here" in row for row in rows), ANSWER_S)
    at.person.paste(want["code"])
    at.person.press("enter")
    return answered(at)


def sign_in_again(at: Models, want: Want) -> Mapping[str, object]:
    at.person.press("f")
    label = at.world.labels[want["account"]]
    at.person.go(label, line(rf"\d\s+{re.escape(label)}\s"))
    at.person.press("l")
    return answered(at, SIGNED_IN)


def connect_key(at: Models, want: Want) -> Mapping[str, object]:
    at.person.press("a")
    at.person.terminal.wait("what can be connected", lambda rows: any(row.startswith("   › ") for row in rows), START_S)
    at.person.type(SEARCHED[want["service"]])
    at.person.choose(want["service"], line(rf"{re.escape(want['service'])}\s+API 키 입력", after=[BOX]))
    at.person.paste(want["key"])
    at.person.press("enter")
    return answered(at)


def first_key(at: Models, want: Want) -> Mapping[str, object]:
    """The list is open already."""
    at.person.type(SEARCHED[want["service"]])
    at.person.choose(want["service"], line(rf"{re.escape(want['service'])}\s+API 키 입력", after=[BOX]))
    at.person.paste(want["key"])
    at.person.press("enter")
    return answered(at)


# --- The four planted faults, as far as the screen lets a person go ------------------------------------------------


def fault_service(at: Models, want: Want) -> Mapping[str, object]:
    at.person.go(f"the order {want['order']}", at.order(want["order"]))
    at.person.press("+")
    at.person.type(f"{want['service']} {want['model']}")
    rows = at.rows()
    box = line(BOX)(rows)
    if box is None:
        raise Stuck("the box is not on the screen")
    below = [row.strip() for row in rows[box + 1:]]
    none = [row for row in below if "일치하는 모델이 없습니다" in row]
    offered = below[:below.index(none[0])] if none else below
    return {"options": [row for row in offered if MORE not in row], "none": none}


def fault_account(at: Models, want: Want) -> Mapping[str, object]:
    label = at.world.labels[want["account"]]
    at.person.press("tab")
    at.person.choose(label, line(rf"{re.escape(label)}\s"))
    off = at.save(lambda: at.person.choose("끄기", line("끄기")))
    if off.status != 200:
        raise Stuck(f"the account could not be turned off: {off}")
    at.person.press("back tab")
    at.person.go(f"the order {want['order']}", at.order(want["order"]))
    at.person.press("+")
    at.person.type(SEARCHED[want["model"]])
    refused = at.save(lambda: at.person.choose(want["model"], at.offered(want["model"])))
    rows = at.rows()
    here, note = cursor(rows), line(NOT_SAVED)(rows)
    if here is None or note is None:
        raise Stuck(f"no refusal beside a chosen model, though the save was answered {refused.status}")
    # The window is about the model that is chosen, so the reason under the note names none.
    model = rows[here].split()[1]
    return {"notes": [f"{model}: {rows[note + 1].strip()}"], "status": refused.status}


def fault_window(at: Models, want: Want) -> Mapping[str, object]:
    at.person.go(f"the order {want['order']}", at.order(want["order"]))
    at.person.press("+")
    at.person.type(want["model"])
    at.person.choose(want["model"], at.unlisted(want["model"], want["service"]))
    before = len(saves(at.world))
    at.person.press("enter")
    asks = [row.strip() for row in at.rows() if "컨텍스트 크기" in row or "처럼 입력해 주세요" in row]
    return {"asks": asks, "disabled": len(saves(at.world)) == before}


def fault_effort(at: Models, want: Want) -> Mapping[str, object]:
    at.person.go("the first step of main", at.step("main", 0))
    at.person.press("e")
    at.pick(want["to"])
    rows = at.rows()
    return {"marked": [row.strip() for row in rows if "지원하는 추론 강도는" in row],
            "disabled": saves(at.world)[-1].status == 400, "offers": choices(rows, EFFORT)[1]}


TASKS: Mapping[str, Callable[[Models, Want], Mapping[str, object] | None]] = {
    "connect-login": connect_login, "connect-key": connect_key, "paste-code": paste_code, "sign-in-again": sign_in_again,
    "sized-order": sized_order, "described-model": described_model,
    "everybody": everybody, "move-keeper": move_keeper, "move-by-name": move_by_name, "why": why, "resting": resting, "replace": replace,
    "first-model": first_model, "listed-model": listed_model, "effort": effort, "account-order": account_order, "job": job,
    "look": look, "first-key": first_key, "tidy": tidy, "disconnect": disconnect, "undo": undo, "undo-three": undo_three, "window": window,
    "corrected-beside": corrected_beside, "corrected-before": corrected_before,
    "fault-service": fault_service, "fault-account": fault_account, "fault-window": fault_window, "fault-effort": fault_effort,
}


def perform(world: World, server: Server, binary: Path, task: str, want: Want) -> Hand:
    program = [str(binary), "--host", "127.0.0.1", "--port", str(server.port), "--base-path", str(world.base), "--lang", "ko",
               "--no-auto-start"]
    terminal = Terminal(program, tui_environment(world), world.base)
    person = Person(terminal)
    at = Models(person, world)
    sent = len(saves(world))
    said: Mapping[str, object] = {}
    error = None
    try:
        terminal.wait("the first screen", lambda rows: "ADMIN" in rows[0], START_S)
        terminal.stand_still(0.5)
        at.open()
        said = TASKS[task](at, want) or {}
    except Stuck as stuck:
        error = str(stuck)
    except Exception as broken:
        broken.add_note("\n".join(("the keys:", *person.trace, "the screen read:", *terminal.rows())))
        raise
    finally:
        terminal.close()
    return Hand(clicks=person.clicks, fields=person.fields, letters=person.letters, ops=tuple(person.ops), said=said,
                saves=saves(world)[sent:], error=error, trace=tuple(person.trace), seen="\n".join(terminal.rows()))
