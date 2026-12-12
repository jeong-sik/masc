#!/usr/bin/env python3
"""Use the authenticated MASC operator port for live radio bookings. Never speak as the host."""

import argparse
import json
import os
from pathlib import Path
import runpy

shared = runpy.run_path(str(Path(__file__).with_name("radio-station.py")))
Operator = shared["Operator"]


def perform(args):
    operator = Operator(args.base_path.resolve(strict=True), args.masc_port, installation="radio-live")
    action = args.action
    if action == "grid":
        return operator.call("live_radio_grid")
    if action == "panels":
        return operator.call("live_radio_guests", **({} if args.start is None else {"start": args.start}))
    if action == "agreement":
        return operator.call("keeper_peer_status", id=args.id)
    if action == "invite":
        extra = {"since": args.since} if args.since is not None else {}
        return operator.call("live_radio_invite", request=args.request, host=args.host,
                             indexes=args.slots if args.slots is not None else list(range(12)), **extra)
    if action == "lookup":
        return operator.call("live_radio_booking", request=args.request)
    if action == "focus":
        return operator.call("live_radio_focus", start=args.start, subject=args.subject)
    return operator.call("live_radio_" + action, ticket=args.ticket)


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--base-path", type=Path, required=True)
    parser.add_argument("--masc-port", type=int, required=True)
    commands = parser.add_subparsers(dest="action", required=True)
    commands.add_parser("grid")
    commands.add_parser("panels").add_argument("--start", type=int, help="A start from grid, defaults to now")
    commands.add_parser("agreement").add_argument("id", help="Question identifier from panels")
    commands.add_parser("lookup").add_argument("request")
    invite = commands.add_parser("invite", help="Send one explicit recurring hosting invitation")
    invite.add_argument("--host", required=True)
    invite.add_argument("--slots", type=int, nargs="+", help="Daily KST slots, midnight is 0, 22:00 is 11")
    invite.add_argument("--since", type=int, help="First eligible slot, a Unix time from grid")
    invite.add_argument("--request", required=True, help="Stable unique request id for retries")
    for name in ("booking", "revoke"):
        commands.add_parser(name).add_argument("ticket")
    note = commands.add_parser("focus")
    note.add_argument("start", type=int)
    note.add_argument("subject")
    os.umask(0o077)
    try:
        print(json.dumps(perform(parser.parse_args()), ensure_ascii=False, indent=2))
    except (OSError, ValueError, KeyError) as exc:
        parser.error(str(exc))
