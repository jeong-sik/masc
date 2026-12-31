# pyright: strict
"""Linux host entry point for the masc-firecracker zipapp."""
from __future__ import annotations

import argparse
from collections.abc import Sequence
import http.client
import json
import math
import os
from pathlib import Path
import signal
import sys
from types import FrameType
from typing import NoReturn

from boot_plan import Refusal, Volume, validate_plan, workspace_hash
from fc_guest import orphan_candidates
from fc_process import check_host
from fc_runtime import delete_volume, ensure, inspect_guests, logs, stop
from fc_store import decode, image_at, images, import_image, open_store


class Parser(argparse.ArgumentParser):
    def error(self, message: str) -> NoReturn:
        # argparse includes the rejected argv word, which may be a host path.
        raise Refusal("invalid arguments, see masc-firecracker --help")


class Options(argparse.Namespace):
    action: str
    image_action: str
    reference: str
    kernel: Path
    rootfs: Path
    workspace: str | None
    keeper: str | None
    name: str
    generation: str | None
    owner_pid: int | None
    save_within_sec: float | None
    tail: int
    compute_path: Path


def seconds(value: str) -> float:
    number = float(value)
    if not 0 <= number < math.inf:
        raise ValueError(value)
    return number


def arguments(argv: Sequence[str]) -> Options:
    parser = Parser(prog="masc-firecracker", allow_abbrev=False)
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
    remove.add_argument("--workspace", required=True, type=workspace_hash)
    remove.add_argument("--keeper", required=True)
    commands.add_parser("check")
    for action in ("compute-serve", "compute-request", "compute-operator"):
        compute = commands.add_parser(action, allow_abbrev=False)
        compute.add_argument("compute_path", type=Path)
    workspace = commands.add_parser("workspace-request", allow_abbrev=False,
                                    help="serve a Keeper's OpenSSH shim channel on its work disk")
    workspace.add_argument("compute_path", type=Path)
    workspace.add_argument("name")
    pool = commands.add_parser("workspace-pool-request", allow_abbrev=False,
                               help="accept server-bound Keeper channels on a dedicated workspace pool")
    pool.add_argument("compute_path", type=Path)
    orphans = commands.add_parser("orphans", allow_abbrev=False)
    orphans.add_argument("--workspace", type=workspace_hash, required=True)
    boot = commands.add_parser("ensure", allow_abbrev=False, help="consume one Keeper boot request on stdin")
    boot.add_argument("--replace-generation", dest="generation",
                      help="replace only this unresponsive agent's generation")
    ending = [boot]
    for action in ("list", "inspect", "logs", "stop", "delete"):
        command = commands.add_parser(action, allow_abbrev=False)
        command.add_argument("--workspace", type=workspace_hash, help="full MASC workspace hash")
        command.add_argument("--keeper", help="restrict lookup to this Keeper in the workspace")
        if action != "list":
            command.add_argument("name")
        if action == "logs":
            command.add_argument("--tail", required=True, type=int, help="host lifecycle events")
        if action in ("stop", "delete"):
            command.add_argument("--generation", help="refuse if this guest has been replaced")
            command.add_argument("--owner-pid", type=int, help="require this server or a dead owner")
            ending.append(command)
        if action == "delete":
            command.add_argument("--force", action="store_true", required=True)
    for command in ending:
        command.add_argument("--save-within-sec", type=seconds,
                             help="how long a running guest may take to save its work disk before it ends, "
                             "0 to end it without asking (default: until it answers)")
    return parser.parse_args(argv, namespace=Options())


def _leave(_signal: int, _frame: FrameType | None) -> NoReturn:
    # MASC gave up on this launcher. Leave through the cleanup of whatever it
    # does, which takes along a VM that has not come up or is being stopped.
    sys.exit(128 + signal.SIGTERM)


def dispatch(args: Options) -> int:
    if args.action == "workspace-pool-request":
        from workspace_ssh import forward_pool

        return forward_pool(args.compute_path)
    if args.action == "workspace-request":
        from workspace_ssh import forward

        return forward(args.compute_path, args.name)
    if args.action == "compute-serve":
        from compute_rpc import serve

        serve(args.compute_path)
        return 0
    if args.action in ("compute-request", "compute-operator"):
        from compute_rpc import forward

        forward(args.compute_path, operator=args.action == "compute-operator")
        return 0
    if args.action == "check":
        check_host()
        print(json.dumps({"ready": True}))
        return 0
    if args.action in ("ensure", "stop", "delete"):
        signal.signal(signal.SIGTERM, _leave)
    if args.action == "ensure":
        command = check_host()
        store = open_store()
        plan = validate_plan(decode(sys.stdin.read()), store)
        print(json.dumps([ensure(store, plan, command, replace_generation=args.generation,
                                 save_within=args.save_within_sec)]))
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
        case "orphans":
            if args.workspace is None:
                raise Refusal("orphan inventory requires a workspace")
            print(json.dumps(orphan_candidates(store, args.workspace)))
        case "list" | "inspect":
            name = args.name if args.action == "inspect" else None
            rows = inspect_guests(store, args.workspace, name, keeper=args.keeper)
            if name is not None and not rows:
                return 1
            print(json.dumps(rows))
        case "stop" | "delete":
            if args.owner_pid is not None and args.owner_pid <= 0:
                raise Refusal("owner PID must be positive")
            stop(store, args.workspace, args.name, args.generation, keeper=args.keeper, owner_pid=args.owner_pid,
                 delete=args.action == "delete", save_within=args.save_within_sec)
        case "volume":
            if args.workspace is None or args.keeper is None:
                raise Refusal("volume deletion requires a workspace and Keeper")
            delete_volume(store, Volume(args.workspace, args.keeper))
        case "logs":
            sys.stdout.write(logs(store, args.workspace, args.name, args.tail, keeper=args.keeper))
        case _:
            raise Refusal("unsupported operation")
    return 0


def main() -> int:
    os.umask(0o077)
    try:
        return dispatch(arguments(sys.argv[1:]))
    except Refusal as error:
        detail = str(error)
    except OSError as error:
        detail = os.strerror(error.errno) if error.errno is not None else type(error).__name__
    except http.client.HTTPException:
        detail = "invalid Firecracker HTTP response"
    except (ValueError, OverflowError, RecursionError):
        detail = "invalid host configuration, request or guest response"
    print(f"masc-firecracker: {detail}", file=sys.stderr)
    return 2


if __name__ == "__main__":
    sys.exit(main())
