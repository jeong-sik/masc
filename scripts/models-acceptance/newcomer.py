"""What somebody sees who set MASC up with no login and no key: the end of `masc setup --models-later`, then both screens."""

from __future__ import annotations

import subprocess

import browser
import tui_tasks
import world as worlds
from rig import Tools, print_settings, say, settings
from server import Server, free_port


def first_screens(tools: Tools) -> None:
    root = tools.out / "newcomer"
    base, home, state, programs = root / "workspace", root / "home", root / "state", root / "bin"
    for folder in (base, home, state, programs):
        folder.mkdir(parents=True)
    alone = worlds.World(root=root, base=base, state=state, bin=programs, home=home, claude_rests_until=0,
                         provider=tools.provider, labels={})
    env = worlds.server_environment(alone, tools.assets.parent)
    server = Server(binary=tools.server, base=base, log=root / "server.log", env=env, port=free_port())
    setup = [str(tools.server), "setup", "--models-later", "--no-browser", "--base-path", str(base), "--port", str(server.port)]
    try:
        done = subprocess.run(setup, env=env, capture_output=True, text=True, timeout=300, check=False, stdin=subprocess.DEVNULL)
        say(f"  setup ended with {done.returncode}")
        for line in (done.stdout + done.stderr).splitlines():
            say(f"         | {line}")
        if done.returncode != 0:
            raise RuntimeError("setup did not finish")
        server.sign_in()
        print_settings(settings(server))
        for language in ("ko", "en"):
            hand = browser.perform(server, "picture", {}, root / f"first-{language}.png", language=language, scale=2, fonts=tools.fonts)
            say(f"  dashboard {language}: {hand.error or 'drawn'}")
            for line in hand.seen.splitlines():
                say(f"         | {line}")
        if tools.tui:
            hand = tui_tasks.perform(alone, server, tools.tui, "look", {"press": []})
            say(f"  terminal: {hand.error or 'drawn'}")
            for line in hand.seen.splitlines():
                say(f"         | {line}")
    finally:
        subprocess.run([str(tools.server), "stop", "--base-path", str(base)], env=env, capture_output=True, timeout=120, check=False)
