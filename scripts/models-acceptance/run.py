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
import sys
import time
import traceback
from collections.abc import Callable, Mapping
from pathlib import Path

sys.path.insert(0, str(Path(__file__).resolve().parent))

import faults
import measure
import newcomer
import refused
from provider import Provider
from rig import (
    Running,
    Tools,
    fresh,
    heading,
    print_calls,
    print_log_problems,
    print_settings,
    refusals_of,
    say,
    settings,
    step_of,
)
from server import Refused
from tasks import TURN_TIMEOUT_S, ask_a_keeper, sent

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


def efforts(tools: Tools) -> None:
    """Where a service does not say which efforts a model takes, a screen offers them all. Does a save take one?"""
    with fresh(tools, "efforts") as running:
        offers = [(service["name"], offer["model"], offer["efforts"])
                  for service in settings(running.server)["services"] for offer in service["offers"]]
        unsaid = [{"service": service, "model": model, "effort": "high"} for service, model, named in offers if named is None]
        # A step that cannot be asked is refused in the same way when it is saved.
        answers = {data["step"]: data for _, data in
                   running.server.events("/api/v1/runtime/models/check", {"steps": unsaid}, timeout=180) if isinstance(data, dict)}
        refused = {index: answer["refusals"] for index, answer in answers.items() if answer.get("refusals")}
        for service in dict.fromkeys(name for name, _, _ in offers):
            named = [taken for name, _, taken in offers if name == service]
            silent = [index for index, step in enumerate(unsaid) if step["service"] == service]
            say(f"  {service}: {len(named)} models; efforts named for {sum(bool(taken) for taken in named)}, "
                f"none taken by {named.count([])}, not said for {len(silent)}, "
                f"and {sum(index in refused for index in silent)} of those refuse \"high\"")
        for index, refusals in list(refused.items())[:3]:
            say(f"    {unsaid[index]['model']}: {json.dumps(refusals, ensure_ascii=False)[:420]}")
        say("  claude-opus-5-5 becomes glm-5.4 in every step, and each step keeps its effort")
        places = refusals_of(running, [{"change": "replace_model", "service": "claude-code", "model": "claude-opus-5-5",
                                        "with": {"service": "glm-coding", "model": "glm-5.4"}}])
        say(f"    refused at {[(place.get('order') or place.get('job'), place.get('step'), place['code']) for place in places]}")


def turn(tools: Tools) -> None:
    """A message to a Keeper goes out as real calls, past the accounts that rest or refuse."""
    with fresh(tools, "turn") as running:
        for keeper in ("planner", "discord-host"):
            say(f"  a message to {keeper}")
            began = time.monotonic()
            body = {"name": keeper, "message": "Say hello.", "request_id": f"kmsg-{time.monotonic_ns()}"}
            for _, data in running.server.events("/api/v1/keepers/chat/stream", body, timeout=TURN_TIMEOUT_S):
                kind = data.get("type") if isinstance(data, dict) else None
                if kind not in ("TEXT_MESSAGE_CONTENT", None):
                    say(f"  {time.monotonic() - began:6.1f} s {json.dumps(data, ensure_ascii=False)[:420]}")
            for call in sent(running, "turn", 0):
                say(f"    so far: {call}")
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


def connect(tools: Tools) -> None:
    """The two ways an account is connected, by the requests a screen sends, up to a call on the new account."""
    with fresh(tools, "connect-login") as running:
        server = running.server
        login = ""
        for name, data in server.events("/api/v1/setup/host-accounts/login?auth_hints=1", {"service": "claude-code"}, timeout=120):
            say(f"  {name}: {json.dumps(data, ensure_ascii=False)[:260]}")
            if isinstance(data, dict) and data.get("login_id"):
                login = str(data["login_id"])
        connected(running, {"service": "claude-code", "with": {"login": login}}, "planner")
    with fresh(tools, "connect-key") as running:
        connected(running, {"service": "kimi_coding", "with": {"key": "stand-in-key-kimi-new"}, "label": "Kimi",
                            "call": {"order": "review", "model": "k3.1-pro", "effort": "high"}}, "code-reviewer")


def connected(running: Running, asked: Mapping[str, object], keeper: str) -> None:
    server = running.server
    body = {"expected_revision": settings(server)["revision"], **asked}
    try:
        answer = server.post("/api/v1/runtime/models/accounts", body, timeout=120)
    except Refused as refused:
        say(f"  connecting was refused: {refused}")
        raise
    say(f"  connected: {json.dumps(answer, ensure_ascii=False)[:600]}")
    account, orders = str(answer["account"]), answer["orders"]
    view = settings(server)
    assert isinstance(orders, list) and orders, "no order calls the new account"
    order = next(row for row in view["orders"] if row["name"] == orders[0])
    at = next(index for index, step in enumerate(order["steps"]) if any(call["account"] == account for call in step["calls"]))
    asked_step = {**step_of(view, order["name"], at), "accounts": [account]}
    for name, data in server.events("/api/v1/runtime/models/check", {"steps": [asked_step]}, timeout=180):
        say(f"  {name}: {json.dumps(data, ensure_ascii=False)[:300]}")
    say(f"  a message to {keeper}: " + ("; ".join(map(str, ask_a_keeper(running, keeper))) or "no call went out"))
    print_calls(running)
    print_settings(settings(server))
    print_log_problems(server)


PARTS: Mapping[str, Callable[[Tools], None]] = {
    "boot": boot, "connections": connections, "check": check, "efforts": efforts, "turn": turn, "restart": restart, "connect": connect,
    "dashboard": measure.dashboard, "tui": measure.tui, "faults": faults.planted, "refused": refused.one_press, "picture": measure.picture, "crowd": measure.crowd, "newcomer": newcomer.first_screens,
    "first-server": newcomer.check_own_server,
}


def main() -> int:
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--server", type=Path, required=True)
    parser.add_argument("--dashboard", type=Path, required=True, help="the built assets/dashboard")
    parser.add_argument("--tui", type=Path, help="masc_tui, when it was built")
    parser.add_argument("--fonts", type=Path, help="a folder whose fonts/ holds the font the dashboard names, for the picture")
    parser.add_argument("--out", type=Path, required=True, help="a folder that does not exist yet")
    parser.add_argument("--parts", default="all")
    parser.add_argument("--certificate", type=Path, help="certificate chain for the real host names, with its key beside it as .key")
    args = parser.parse_args()
    args.out.mkdir(parents=True)
    provider = Provider()
    provider.serve((args.certificate, args.certificate.with_suffix(".key")) if args.certificate else None)
    tools = Tools(server=args.server.resolve(), assets=args.dashboard.resolve(), out=args.out.resolve(),
                  provider=provider, tui=args.tui.resolve() if args.tui else None,
                  fonts=args.fonts.resolve() if args.fonts else None)
    names = list(PARTS) if args.parts == "all" else args.parts.split(",")
    failed: list[str] = []
    for name in names:
        heading(name)
        began = time.monotonic()
        try:
            PARTS[name](tools)
            say(f"----- {name}: done in {time.monotonic() - began:.1f} s")
        except Exception:  # noqa: BLE001 - a broken part must not hide the parts after it
            failed.append(name)
            say(traceback.format_exc())
            say(f"----- {name}: FAILED after {time.monotonic() - began:.1f} s")
    heading("summary")
    measure.print_beside(args.out)
    say(f"parts: {', '.join(names)}; failed: {', '.join(failed) or 'none'}")
    return 1 if failed else 0


if __name__ == "__main__":
    sys.exit(main())
