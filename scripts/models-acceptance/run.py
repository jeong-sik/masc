#!/usr/bin/env python3
"""Measure the Models screens against a real masc server.

Every task gets a fresh made-up workspace, a server of its own and stand-ins
for the model services, so nothing leaves this machine and no task sees what
another one did. A task counts as done by the settings file on disk and by the
calls the stand-ins received, not by what the screen says.

Everything a reader needs is printed: this is run in CI, and nobody downloads
its files.
"""

from __future__ import annotations

import argparse
import json
import re
import subprocess
import sys
import time
import traceback
from collections.abc import Callable, Iterator, Mapping
from contextlib import contextmanager
from dataclasses import dataclass
from pathlib import Path
from typing import Any

sys.path.insert(0, str(Path(__file__).resolve().parent))

import world as worlds  # noqa: E402
from provider import Provider  # noqa: E402
from server import Refused, Server  # noqa: E402

REPO = Path(__file__).resolve().parents[2]
SCREEN_QUERY = REPO / "dashboard/src/__generated__/modelsScreenQuery.graphql.ts"
CHANNELS = re.compile(r"\[(Discord|Slack|Telegram)[^\]]*\]")
LEVEL = re.compile(r"\[(WARN(?:ING)?|ERROR|FATAL)\]", re.IGNORECASE)


@dataclass(frozen=True, slots=True)
class Tools:
    server: Path
    assets: Path
    out: Path
    provider: Provider
    tui: Path | None = None


@dataclass(frozen=True, slots=True)
class Running:
    world: worlds.World
    server: Server


def say(text: str = "") -> None:
    print(text, flush=True)


def heading(text: str) -> None:
    say(f"\n===== {text}")


def screen_query() -> str:
    """The very text the dashboard was built from."""
    source = SCREEN_QUERY.read_text()
    found = re.search(r'"text": ("(?:[^"\\]|\\.)*")', source)
    if found is None:
        raise RuntimeError(f"{SCREEN_QUERY.name} holds no query text")
    return json.loads(found.group(1))


def run_program(tools: Tools, world_env: Mapping[str, str], *args: str) -> str:
    done = subprocess.run([str(tools.server), *args], env=dict(world_env), capture_output=True,
                          text=True, timeout=180, check=False)
    if done.returncode != 0:
        raise RuntimeError(f"{args[0]} ended with {done.returncode}:\n{done.stdout[-1500:]}\n{done.stderr[-1500:]}")
    return done.stdout


@contextmanager
def fresh(tools: Tools, name: str) -> Iterator[Running]:
    """A new workspace with a signed-in server on it."""
    root = tools.out / name
    base = root / "workspace"
    base.mkdir(parents=True)
    seed_env = {"PATH": "/usr/bin:/bin", "HOME": str(root / "home"),
                "XDG_CONFIG_HOME": str(root / "xdg")}
    run_program(tools, seed_env, "init", "--base-path", str(base))
    made = worlds.make(root, REPO, tools.provider)
    server = Server(binary=tools.server, base=base, log=root / "server.log",
                    env=worlds.server_environment(made, tools.assets.parent))
    try:
        seconds = server.start()
        account = server.sign_in()
        say(f"[{name}] ready in {seconds:.1f} s, signed in (admin={account.get('role')})")
        yield Running(made, server)
    except BaseException:
        say(f"--- last lines of the server log ({name})")
        for line in server.log_lines()[-60:] if server.log.exists() else []:
            say(f"    {line[:400]}")
        raise
    finally:
        server.stop()


def settings(server: Server) -> dict[str, Any]:
    found = server.graphql(screen_query())["modelSettings"]
    assert isinstance(found, dict)
    return found


def standing(value: Mapping[str, object] | None) -> str:
    if value is None:
        return "-"
    until = value.get("until")
    when = ""
    if isinstance(until, dict):
        when = " until " + time.strftime("%H:%M:%S", time.localtime(float(until["at"]))) + f" by {until['by']}"
    return f"{value['state']}{'/' + str(value['cause']) if value.get('cause') else ''}{when}"


def print_settings(view: Mapping[str, Any]) -> None:
    say(f"revision {str(view['revision'])[:16]} default={view['defaultOrder']} spare={view['spareOrder']} cap={view['contextCap']}")
    for order in view["orders"]:
        say(f"order {order['name']}: window={order['window']} limit={order['contextLimit']} "
            f"answersNow={order['answersNow']} resumesAt={order['resumesAt']}")
        for index, step in enumerate(order["steps"]):
            calls = ", ".join(f"{call['account']}[{standing(call['standing'])}]" for call in step["calls"])
            say(f"   {index}. {step['service']} {step['model']} effort={step['effort']} window={step['window']} "
                f"calls: {calls or 'none'}{' REFUSED ' + step['refusal'] if step['refusal'] else ''}")
    for service in view["services"]:
        for account in service["accounts"]:
            usage = ", ".join(f"{row['window']}:{row['usedFraction'] if row['usedFraction'] is not None else row['remaining']}"
                              for row in account["usage"])
            say(f"account {service['name']}/{account['name']} place={account['place']} login={account['login']} "
                f"{standing(account['standing'])} usage=[{usage}]")
    for keeper in view["keepers"]:
        skipped = "; ".join(f"{skip['order']}.{skip['step']} {skip['account']} {standing(skip['standing'])}"
                            for skip in keeper["skipped"])
        say(f"keeper {keeper['name']} order={keeper['order']} default={keeper['followsDefault']} next={keeper['next']} skipped=[{skipped}]")
    for job in view["jobs"]:
        say(f"job {job['name']} enabled={job['enabled']} followsDefault={job['followsDefault']} lacks={job['lacks']} answersNow={job['answersNow']}")


def print_log_problems(server: Server, since: int = 0) -> list[str]:
    """Warnings and errors of the server log, each kind once."""
    seen: dict[str, int] = {}
    for line in server.log_lines()[since:]:
        if LEVEL.search(line):
            kind = re.sub(r"\d+", "#", line)[:300]
            seen[kind] = seen.get(kind, 0) + 1
    for kind, count in seen.items():
        say(f"    log x{count}: {kind}")
    channels = [line for line in server.log_lines()[since:] if CHANNELS.search(line)]
    say(f"    log lines of chat channels: {len(channels)}")
    return list(seen)


def step_of(view: Mapping[str, Any], order: str, index: int) -> dict[str, object]:
    step = next(row for row in view["orders"] if row["name"] == order)["steps"][index]
    asked: dict[str, object] = {"service": step["service"], "model": step["model"]}
    if step["effort"] is not None:
        asked["effort"] = step["effort"]
    if step["ownAccounts"] is not None:
        asked["accounts"] = step["ownAccounts"]
    return asked


def print_calls(running: Running) -> None:
    for call in running.world.cli_calls():
        shown = {key: value for key, value in call.items() if key not in ("at", "home") and value is not None}
        say(f"    cli  {shown} home={Path(str(call.get('home'))).name}")
    for call in running.world.provider.taken():
        say(f"    http {call.line()}")


# --- The parts ---------------------------------------------------------------


def boot(tools: Tools) -> None:
    """The server starts on the made-up settings, a person signs in, and the screen's own query answers."""
    with fresh(tools, "boot") as running:
        view = settings(running.server)
        print_settings(view)
        print_log_problems(running.server)


def connections(tools: Tools) -> None:
    with fresh(tools, "connections") as running:
        found = running.server.graphql("""{ modelConnections {
          found { service label source keptLogin variable login sameLoginAs }
          services { service label billing by command installed page connected takesAnother
                     suggested { model effort } } } }""")["modelConnections"]
        assert isinstance(found, dict)
        for row in found["found"]:
            say(f"found {row}")
        for row in found["services"]:
            say(f"service {row['service']} by={row['by']} installed={row['installed']} connected={row['connected']} "
                f"another={row['takesAnother']} suggested={row['suggested']}")


def check(tools: Tools) -> None:
    """Every step is asked one question; afterwards the read says who rests and who is blocked."""
    with fresh(tools, "check") as running:
        view = settings(running.server)
        steps = [step_of(view, order["name"], index)
                 for order in view["orders"] for index in range(len(order["steps"]))]
        steps.append({"service": "codex", "model": "gpt-6.2-sol", "effort": "medium", "accounts": ["codex-b"]})
        for name, data in running.server.events("/api/v1/runtime/models/check", {"steps": steps}, timeout=180):
            say(f"  {name}: {json.dumps(data, ensure_ascii=False)[:300]}")
        print_calls(running)
        print_settings(settings(running.server))
        print_log_problems(running.server)


def turn(tools: Tools) -> None:
    """One message to a Keeper goes out as a real call."""
    with fresh(tools, "turn") as running:
        body = {"name": "planner", "message": "Say hello.", "request_id": f"kmsg-{time.monotonic_ns()}"}
        try:
            for name, data in running.server.events("/api/v1/keepers/chat/stream", body, timeout=180):
                kind = data.get("type") if isinstance(data, dict) else None
                if kind not in ("TEXT_MESSAGE_CONTENT", None):
                    say(f"  {name}: {json.dumps(data, ensure_ascii=False)[:420]}")
        except Refused as refusal:
            say(f"  the message was refused: {refusal}")
        print_calls(running)
        print_settings(settings(running.server))
        print_log_problems(running.server)


def restart(tools: Tools) -> None:
    """The same files start the same server again."""
    with fresh(tools, "restart") as running:
        before = settings(running.server)
        running.server.stop()
        lines = len(running.server.log_lines())
        say(f"  started again in {running.server.start():.1f} s")
        running.server.sign_in()
        after = settings(running.server)
        same = {key: before[key] == after[key] for key in ("revision", "orders", "keepers", "jobs", "media")}
        say(f"  the same after the restart: {same}")
        print_log_problems(running.server, lines)


PARTS: Mapping[str, Callable[[Tools], None]] = {
    "boot": boot, "connections": connections, "check": check, "turn": turn, "restart": restart,
}


def main() -> int:
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--server", type=Path, required=True)
    parser.add_argument("--dashboard", type=Path, required=True, help="the built assets/dashboard")
    parser.add_argument("--tui", type=Path, help="masc_tui, when it was built")
    parser.add_argument("--out", type=Path, required=True, help="a folder that does not exist yet")
    parser.add_argument("--parts", default="all")
    parser.add_argument("--certificate", type=Path, help="certificate chain for the real host names, with its key beside it as .key")
    args = parser.parse_args()
    args.out.mkdir(parents=True)
    provider = Provider()
    provider.serve((args.certificate, args.certificate.with_suffix(".key")) if args.certificate else None)
    tools = Tools(server=args.server.resolve(), assets=args.dashboard.resolve(), out=args.out.resolve(),
                  provider=provider, tui=args.tui.resolve() if args.tui else None)
    names = list(PARTS) if args.parts == "all" else args.parts.split(",")
    failed: list[str] = []
    for name in names:
        heading(name)
        began = time.monotonic()
        try:
            PARTS[name](tools)
            say(f"----- {name}: done in {time.monotonic() - began:.1f} s")
        except Exception:  # a broken part must not hide the parts after it
            failed.append(name)
            say(traceback.format_exc())
            say(f"----- {name}: FAILED after {time.monotonic() - began:.1f} s")
    heading("summary")
    say(f"parts: {', '.join(names)}; failed: {', '.join(failed) or 'none'}")
    return 1 if failed else 0


if __name__ == "__main__":
    sys.exit(main())
