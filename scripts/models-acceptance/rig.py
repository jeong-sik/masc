"""What every part of the measurement stands on: a fresh server, and how its state is read and printed."""

from __future__ import annotations

import json
import re
import subprocess
from collections.abc import Iterator, Mapping, Sequence
from contextlib import contextmanager
from dataclasses import dataclass
from pathlib import Path
from typing import Any

import world as worlds
from provider import Provider
from server import Refused, Server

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
    fonts: Path | None = None


@dataclass(frozen=True, slots=True)
class Running:
    world: worlds.World
    server: Server
    # What the server complained of when it started on the untouched files.
    at_first: frozenset[str] = frozenset()
    # The settings file as the first hand finds it.
    untouched: bytes = b""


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
def fresh(tools: Tools, name: str, start: worlds.Start = worlds.ON_ORDERS) -> Iterator[Running]:
    """A new workspace with a signed-in server on it."""
    root = tools.out / name
    base = root / "workspace"
    base.mkdir(parents=True)
    seed_env = {"PATH": "/usr/bin:/bin", "HOME": str(root / "home"),
                "XDG_CONFIG_HOME": str(root / "xdg")}
    run_program(tools, seed_env, "init", "--base-path", str(base))
    made = worlds.make(root, REPO, tools.provider, start)
    server = Server(binary=tools.server, base=base, log=root / "server.log",
                    env=worlds.server_environment(made, tools.assets.parent))
    try:
        seconds = server.start()
        account = server.sign_in()
        say(f"[{name}] ready in {seconds:.1f} s, signed in (admin={account.get('role')})")
        yield Running(made, server, frozenset(complaints(server)), made.settings.read_bytes())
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


def refusals_of(running: Running, changes: Sequence[Mapping[str, object]]) -> list[dict[str, Any]]:
    """Sends a save past the screen. What it was refused for, or nothing when the server took it."""
    body = {"expected_revision": settings(running.server)["revision"], "changes": [dict(change) for change in changes]}
    try:
        answer = running.server.post("/api/v1/runtime/models", body)
    except Refused as refused:
        say(f"       the save was answered {refused.status}: {refused.body[:500]}")
        return json.loads(refused.body).get("refusals", []) if refused.status == 400 else []
    say(f"       the save was TAKEN: {json.dumps(answer)[:300]}")
    return []


def standing(value: Mapping[str, object] | None) -> str:
    if value is None:
        return "-"
    until = value.get("until")
    when = ""
    if isinstance(until, dict):
        when = " until " + worlds.clock(float(until["at"])) + f" by {until['by']}"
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
            say(f"account {service['name']}/{account['name']} «{service['label']}» «{account['label']}» place={account['place']} login={account['login']} "
                f"{standing(account['standing'])} usage=[{usage}]")
        efforts = {offer["model"]: offer["efforts"] for offer in service["offers"]}
        say(f"   offers {len(efforts)}: {efforts if len(efforts) < 16 else ', '.join(efforts)}")
    for keeper in view["keepers"]:
        skipped = "; ".join(f"{skip['order']}.{skip['step']} {skip['account']} {standing(skip['standing'])}"
                            for skip in keeper["skipped"])
        say(f"keeper {keeper['name']} order={keeper['order']} default={keeper['followsDefault']} next={keeper['next']} skipped=[{skipped}]")
    for job in view["jobs"]:
        say(f"job {job['name']} enabled={job['enabled']} followsDefault={job['followsDefault']} lacks={job['lacks']} answersNow={job['answersNow']}")


def complaints(server: Server, since: int = 0) -> dict[str, int]:
    """Warnings and errors of the server log, each kind once with how often it came."""
    seen: dict[str, int] = {}
    for line in server.log_lines()[since:]:
        if LEVEL.search(line):
            kind = re.sub(r"\d+", "#", line)[:300]
            seen[kind] = seen.get(kind, 0) + 1
    return seen


def print_log_problems(server: Server, since: int = 0) -> None:
    for kind, count in complaints(server, since).items():
        say(f"    log x{count}: {kind}")
    channels = [line for line in server.log_lines()[since:] if CHANNELS.search(line)]
    say(f"    log lines of chat channels: {len(channels)}")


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
