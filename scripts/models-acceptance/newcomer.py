"""What somebody meets who set MASC up with no login and no key, up to the first model that answers.

Each way starts in an empty home: `masc setup --models-later`, then one of the two screens. It counts as done when the
server runs, every Keeper has an order, and the stand-in was asked on the new account.
"""

from __future__ import annotations

import json
import shutil
import subprocess
from collections.abc import Iterator
from contextlib import contextmanager

import browser
import tui_tasks
import world as worlds
from hands import Hand
from provider import Key
from rig import Tools, print_log_problems, print_settings, say, settings
from server import Server, free_port

SERVICE, KEY = "GLM Coding Plan", "stand-in-key-glm-new"
OWN_MODEL = "Inkling-2-Mini"
OWN_WINDOW = 128_000


@contextmanager
def empty(tools: Tools, name: str) -> Iterator[tuple[worlds.World, Server]]:
    """A workspace as setup leaves it on a computer without a login, a key or a model program."""
    root = tools.out / name
    base, home, state, programs = root / "workspace", root / "home", root / "state", root / "bin"
    for folder in (base, home, state, programs):
        folder.mkdir(parents=True)
    tools.provider.set_keys({KEY: Key("glm-new", "glm"), "": Key("own", "own")})
    alone = worlds.World(root=root, base=base, state=state, bin=programs, home=home, claude_rests_until=0,
                         provider=tools.provider, labels={})
    env = worlds.server_environment(alone, tools.assets.parent)
    # setup owns the listener and writes its output under the workspace.
    port = free_port()
    log = base / ".masc" / "logs" / f"masc-server-{port}.log"
    server = Server(binary=tools.server, base=base, log=log, env=env, port=port)
    setup = [str(tools.server), "setup", "--models-later", "--no-browser", "--base-path", str(base), "--port", str(server.port)]
    try:
        done = subprocess.run(setup, env=env, capture_output=True, text=True, timeout=300, check=False, stdin=subprocess.DEVNULL)
        say(f"[{name}] setup ended with {done.returncode}")
        for line in (done.stdout + done.stderr).splitlines():
            say(f"         | {line}")
        if done.returncode != 0:
            raise RuntimeError("setup did not finish")
        server.sign_in()
        startup = json.loads(server.get("/health?full=1"))["startup"]
        readiness = startup["model_runtime"]
        if not (startup["state_ready"] and readiness["status"] == "setup_required"
                and readiness["reason"] == "no_model"):
            raise RuntimeError("fresh server did not come up waiting for its first model")
        say(f"[{name}] server ready, no model yet")
        yield alone, server
    finally:
        subprocess.run([str(tools.server), "stop", "--base-path", str(base)], env=env, capture_output=True, timeout=120, check=False)


def told(what: str, hand: Hand) -> None:
    say(f"  {what}: {hand.error or 'ended'}; presses={hand.clicks} fields={hand.fields} letters={hand.letters} said={dict(hand.said)}")
    for save in hand.saves:
        say(f"       save {save.status} {save.changes} {save.code or ''} {save.refusals or ''}")
    for problem in hand.problems:
        say(f"       browser: {problem}")
    for line in hand.seen.splitlines():
        say(f"         | {line}")


def runs(tools: Tools, server: Server, hand: Hand, *, account: str) -> bool:
    view = settings(server)
    print_settings(view)
    asked = [call.line() for call in tools.provider.taken() if call.asked == "check"]
    say(f"       checks that went out: {asked}")
    reached = any(call.key == account and call.status == 200 and call.asked in ("models", "check")
                  for call in tools.provider.taken())
    return (hand.error is None and reached and bool(view["running"])
            and any(order["name"] == view["defaultOrder"] for order in view["orders"]))


def first_screens(tools: Tools) -> None:
    ways: dict[str, bool] = {}
    with empty(tools, "newcomer") as (alone, server):
        root = alone.root
        view = settings(server)
        print_settings(view)
        say(f"  running={view['running']} changed={view['changedRevision']} refusal={view['refusal']}")
        if view["running"] or view["defaultOrder"] is not None or view["orders"] or view["refusal"] is not None:
            raise RuntimeError("expected an empty, valid initial configuration")
        for language in ("ko", "en"):
            picture = root / f"first-{language}.png"
            first = browser.perform(server, "first-look", {}, picture, language=language, scale=2, fonts=tools.fonts)
            told(f"dashboard {language}", first)
            ways[f"initial {language}"] = (first.error is None and first.said.get("orders") == 0
                                            and not first.problems and picture.is_file())
        if tools.tui:
            opened = tui_tasks.perform(alone, server, tools.tui, "look", {"press": []})
            closed = tui_tasks.perform(alone, server, tools.tui, "look", {"press": ["esc"]})
            told("terminal", opened)
            told("terminal, closed", closed)
            ways["connection list opens and closes"] = (
                opened.error is None and closed.error is None and SERVICE in opened.seen
                and SERVICE not in closed.seen and bool(closed.seen.strip()))
        hand = browser.perform(server, "first-key", {"service": SERVICE, "key": KEY}, root / "first-key.png",
                               scale=2, fonts=tools.fonts)
        told("dashboard, a key", hand)
        ways["a key on the dashboard"] = runs(tools, server, hand, account="glm-new")
        print_log_problems(server)
    ways.update(own_server(tools))
    if tools.tui:
        with empty(tools, "newcomer-terminal") as (alone, server):
            hand = tui_tasks.perform(alone, server, tools.tui, "first-key", {"service": SERVICE, "key": KEY})
            told("terminal, a key", hand)
            ways["a key in the terminal"] = runs(tools, server, hand, account="glm-new")
            print_log_problems(server)
    say(f"  ways: {ways}")
    if not all(ways.values()):
        raise RuntimeError(f"not every way ends with a model that runs: {ways}")


def own_server(tools: Tools) -> dict[str, bool]:
    ways: dict[str, bool] = {}
    with empty(tools, "newcomer-server") as (alone, server):
        address = f"http://127.0.0.1:{tools.provider.port}/v1"
        hand = browser.perform(server, "first-server", {"address": address, "model": OWN_MODEL, "window": str(OWN_WINDOW),
                                                       "before": str(alone.root / "first-server.png")},
                               alone.root / "first-server-done.png", scale=2, fonts=tools.fonts)
        told("dashboard, a server of one's own", hand)
        ways["a server on the dashboard"] = runs(tools, server, hand, account="own")
        stored = settings(server)
        ways["save selected model"] = any(
            order["name"] == stored["defaultOrder"] and bool(order["steps"])
            and order["steps"][0]["model"] == OWN_MODEL and order["steps"][0]["window"] == OWN_WINDOW
            for order in stored["orders"])
        print_log_problems(server)
        (tools.out / "newcomer").mkdir(exist_ok=True)
        for picture in alone.root.glob("*.png"):
            shutil.copy2(picture, tools.out / "newcomer" / picture.name)
    return ways


def check_own_server(tools: Tools) -> None:
    ways = own_server(tools)
    say(f"  ways: {ways}")
    if not all(ways.values()):
        raise RuntimeError(f"not every way ends with a model that runs: {ways}")
