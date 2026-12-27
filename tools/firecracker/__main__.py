# pyright: strict
"""Linux host entry point for the masc-firecracker zipapp."""
from __future__ import annotations

import argparse
from collections.abc import Sequence
import http.client
import json
import os
from pathlib import Path
import sys

from boot_plan import Volume, validate_plan
from fc_process import check_host
from fc_runtime import delete_volume, ensure, inspect_guests, logs, stop
from fc_store import decode, image_at, images, import_image, open_store


class Options(argparse.Namespace):
    action: str
    image_action: str
    reference: str
    kernel: Path
    rootfs: Path
    workspace: str | None
    keeper: str
    name: str
    generation: str | None
    owner_pid: int | None
    tail: int


def arguments(argv: Sequence[str]) -> Options:
    parser = argparse.ArgumentParser(prog="masc-firecracker", allow_abbrev=False)
    commands = parser.add_subparsers(dest="action", required=True)
    image = commands.add_parser("image").add_subparsers(dest="image_action", required=True)
    put = image.add_parser("import", allow_abbrev=False)
    put.add_argument("reference")
    put.add_argument("--kernel", type=Path, required=True)
    put.add_argument("--rootfs", type=Path, required=True)
    image.add_parser("inspect").add_argument("reference")
    image.add_parser("list")
    volume = commands.add_parser("volume").add_subparsers(dest="volume_action", required=True)
    remove = volume.add_parser("delete", allow_abbrev=False)
    remove.add_argument("--workspace", required=True)
    remove.add_argument("--keeper", required=True)
    commands.add_parser("check")
    commands.add_parser("ensure", help="consume one Keeper boot request on stdin")
    for action in ("list", "inspect", "logs", "stop", "delete"):
        command = commands.add_parser(action, allow_abbrev=False)
        command.add_argument("--workspace", help="full MASC workspace hash")
        if action != "list":
            command.add_argument("name")
        if action == "logs":
            command.add_argument("--tail", required=True, type=int, help="host lifecycle events")
        if action in ("stop", "delete"):
            command.add_argument("--generation", help="refuse if this guest has been replaced")
            command.add_argument("--owner-pid", type=int, help="require this server or a dead owner")
        if action == "delete":
            command.add_argument("--force", action="store_true", required=True)
    return parser.parse_args(argv, namespace=Options())


def dispatch(args: Options) -> int:
    if args.action == "check":
        check_host()
        print(json.dumps({"ready": True}))
        return 0
    store = open_store()
    match args.action:
        case "image":
            if args.image_action == "list":
                print(json.dumps([{"reference": image.reference} for image in images(store)]))
                return 0
            image = (import_image(store, args.reference, args.kernel, args.rootfs)
                     if args.image_action == "import" else image_at(store, args.reference))
            if image is None:
                return 1
            print(json.dumps({"reference": image.reference}))
        case "ensure":
            command = check_host()
            plan = validate_plan(decode(sys.stdin.read()), store)
            print(json.dumps([ensure(store, plan, command)]))
        case "list" | "inspect":
            name = args.name if args.action == "inspect" else None
            rows = inspect_guests(store, args.workspace, name)
            if name is not None and not rows:
                return 1
            print(json.dumps(rows))
        case "stop" | "delete":
            if args.owner_pid is not None and args.owner_pid <= 0:
                raise ValueError("owner PID must be positive")
            stop(store, args.workspace, args.name, args.generation, owner_pid=args.owner_pid,
                 delete=args.action == "delete")
        case "volume":
            if args.workspace is None:
                raise ValueError("volume deletion requires a workspace")
            delete_volume(store, Volume(args.workspace, args.keeper))
        case "logs":
            sys.stdout.write(logs(store, args.workspace, args.name, args.tail))
        case _:
            raise ValueError("unsupported operation")
    return 0


def main() -> int:
    os.umask(0o077)
    try:
        return dispatch(arguments(sys.argv[1:]))
    except (ValueError, OSError, http.client.HTTPException, OverflowError) as error:
        print(f"masc-firecracker: {error}", file=sys.stderr)
        return 2


if __name__ == "__main__":
    sys.exit(main())
