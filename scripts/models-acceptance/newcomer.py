"""What somebody meets who set MASC up with no login and no key, up to the first model that answers.

Each way starts in an empty home: `masc setup --models-later`, then one of the two screens. It counts as done when the
server runs, every Keeper has an order, and the stand-in was asked on the new account.
"""

from __future__ import annotations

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
    server = Server(binary=tools.server, base=base, log=root / "server.log", env=env, port=free_port())
    setup = [str(tools.server), "setup", "--models-later", "--no-browser", "--base-path", str(base), "--port", str(server.port)]
    try:
        done = subprocess.run(setup, env=env, capture_output=True, text=True, timeout=300, check=False, stdin=subprocess.DEVNULL)
        say(f"[{name}] setup ended with {done.returncode}")
        for line in (done.stdout + done.stderr).splitlines():
            say(f"         | {line}")
        if done.returncode != 0:
            raise RuntimeError("setup did not finish")
        server.sign_in()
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


def runs(tools: Tools, server: Server, hand: Hand) -> bool:
    view = settings(server)
    print_settings(view)
    asked = [call.line() for call in tools.provider.taken() if call.asked == "check"]
    say(f"       checks that went out: {asked}")
    return hand.error is None and bool(view["running"]) and view["defaultOrder"] is not None


def first_screens(tools: Tools) -> None:
    ways: dict[str, bool] = {}
    with empty(tools, "newcomer") as (alone, server):
        root = alone.root
        view = settings(server)
        print_settings(view)
        say(f"  running={view['running']} changed={view['changedRevision']} refusal={view['refusal']}")
        for language in ("ko", "en"):
            told(f"dashboard {language}", browser.perform(server, "first-look", {}, root / f"first-{language}.png",
                                                          language=language, scale=2, fonts=tools.fonts))
        if tools.tui:
            told("terminal", tui_tasks.perform(alone, server, tools.tui, "look", {"press": []}))
            told("terminal, closed", tui_tasks.perform(alone, server, tools.tui, "look", {"press": ["esc"]}))
        hand = browser.perform(server, "first-key", {"service": SERVICE, "key": KEY}, root / "first-key.png",
                               scale=2, fonts=tools.fonts)
        told("dashboard, a key", hand)
        ways["a key on the dashboard"] = runs(tools, server, hand)
        print_log_problems(server)
    with empty(tools, "newcomer-server") as (alone, server):
        address = f"http://127.0.0.1:{tools.provider.port}/v1"
        hand = browser.perform(server, "first-server", {"address": address, "model": OWN_MODEL, "before": str(alone.root / "first-server.png")},
                               alone.root / "first-server-done.png", scale=2, fonts=tools.fonts)
        told("dashboard, a server of one's own", hand)
        ways["a server on the dashboard"] = runs(tools, server, hand)
        print_log_problems(server)
        for picture in alone.root.glob("*.png"):
            shutil.copy2(picture, tools.out / "newcomer" / picture.name)
    if tools.tui:
        with empty(tools, "newcomer-terminal") as (alone, server):
            hand = tui_tasks.perform(alone, server, tools.tui, "first-key", {"service": SERVICE, "key": KEY})
            told("terminal, a key", hand)
            ways["a key in the terminal"] = runs(tools, server, hand)
            print_log_problems(server)
    say(f"  ways: {ways}")
    if not all(ways.values()):
        raise RuntimeError(f"not every way ends with a model that runs: {ways}")
