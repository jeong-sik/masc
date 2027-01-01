"""Private Linux socket behind an operator-installed, forced OpenSSH command."""

from __future__ import annotations

from collections.abc import Mapping
from contextlib import ExitStack, contextmanager
import json
import logging
import os
from pathlib import Path
import signal
import socket
import socketserver
import stat
import sys
from threading import Thread
import tomllib
from typing import cast

from boot_plan import Refusal, positive, volume_bytes
from compute_guest import Firecracker, MAX_WIRE_BYTES, Profile
from compute_jobs import Jobs, canonical, fields, label
from fc_store import decode, locked, private
from workspace_internet import Internet
import workspace_ssh


def dispatch(jobs: Jobs, worker_id: str, keepers: frozenset[str], request: Mapping) -> dict:
    call = fields(dict(request), {"worker", "keeper", "operation", "arguments"})
    if call["worker"] != worker_id:
        raise Refusal("compute request addressed a different worker")
    owner = label(call["keeper"], "Keeper name")
    args = call["arguments"]
    # Discovery answers whether this caller can use the service. A denied
    # caller learns nothing about profiles, other owners or resources.
    if call["operation"] == "profiles":
        fields(args, set())
        if owner not in keepers:
            return {"access": "not_granted", "profiles": []}
        return {"access": "granted", **jobs.available_profiles()}
    if owner not in keepers:
        raise Refusal("this worker is not available to the requesting Keeper")
    match call["operation"]:
        case "submit":
            return jobs.submit(owner, args)
        case "group_submit":
            return jobs.submit_group(owner, args)
        case "group_status":
            fields(args, {"group_id"})
            return jobs.group_status(owner, label(args["group_id"], "group ID"))
        case "group_cancel":
            fields(args, {"group_id"})
            return jobs.cancel_group(owner, label(args["group_id"], "group ID"))
        case "status":
            fields(args, {"job_id"})
            return jobs.status(owner, label(args["job_id"], "job ID"))
        case "cancel":
            fields(args, {"job_id"})
            return jobs.cancel(owner, label(args["job_id"], "job ID"))
        case "file":
            fields(args, {"job_id", "name"})
            if not isinstance(args["name"], str):
                raise Refusal("invalid file name")
            return jobs.file(owner, label(args["job_id"], "job ID"), args["name"])
        case "acknowledge":
            fields(args, {"job_id"})
            return jobs.acknowledge(owner, label(args["job_id"], "job ID"))
        case "group_acknowledge":
            fields(args, {"group_id"})
            return jobs.acknowledge_group(owner, label(args["group_id"], "group ID"))
        case _:
            raise Refusal("unknown compute operation")


def operator_dispatch(jobs: Jobs, worker_id: str, keepers: frozenset[str], request: Mapping) -> dict:
    call = fields(dict(request), {"worker", "operation", "arguments"})
    if call["worker"] != worker_id:
        raise Refusal("compute operator requested a different worker")
    args = call["arguments"]
    match call["operation"]:
        case "workspace_overview":
            fields(args, {"profile"})
            return jobs.workspace_overview(label(args["profile"], "workspace profile"))
        case "workspace_activity":
            fields(args, set())
            return jobs.workspaces.activity()
        case "jobs":
            fields(args, set(), {"before"})
            return jobs.list_jobs(positive(args, "before") if "before" in args else None)
        case "settings":
            fields(args, set())
            return jobs.settings()
        case "save_settings":
            fields(args, {"revision", "settings"})
            return jobs.save_settings(positive(args, "revision"), args["settings"])
        case "completions":
            fields(args, {"keepers"})
            if not isinstance(args["keepers"], list):
                raise Refusal("invalid compute completion Keeper list")
            owners = keepers.intersection(label(owner, "Keeper name") for owner in args["keepers"])
            return jobs.completions(owners)
        case "status" | "cancel" | "file":
            if not isinstance(args, dict):
                raise Refusal("invalid compute job request")
            owner = jobs.owner_of(label(args.get("job_id"), "job ID"))
            return dispatch(jobs, worker_id, frozenset({owner}), {**call, "keeper": owner})
        case _:
            raise Refusal("unknown compute operator operation")


def frame(stream) -> bytes:
    line = stream.readline(MAX_WIRE_BYTES + 1)
    if len(line) > MAX_WIRE_BYTES or not line.endswith(b"\n"):
        raise Refusal("incomplete or oversized compute request")
    return line


def packet(value) -> bytes:
    wire = canonical(value).encode("ascii") + b"\n"
    if len(wire) > MAX_WIRE_BYTES:
        raise Refusal("compute response exceeds transfer limit")
    return wire


class Server(socketserver.UnixStreamServer):
    def __init__(self, path: Path, jobs: Jobs, worker_id: str, keepers: frozenset[str], *, operator: bool = False):
        self.jobs = jobs
        self.worker_id = worker_id
        self.keepers = keepers
        self.operator = operator
        super().__init__(str(path), Request)


class Request(socketserver.StreamRequestHandler):
    def handle(self):
        try:
            server = cast(Server, self.server)
            request = decode(frame(self.rfile).decode("utf-8"))
            if server.operator:
                result = operator_dispatch(server.jobs, server.worker_id, server.keepers, request)
            else:
                result = dispatch(server.jobs, server.worker_id, server.keepers, request)
            response = packet({"ok": True, "result": result})
        except Refusal as error:
            response = packet({"ok": False, "error": str(error)})
        except (UnicodeError, json.JSONDecodeError):
            response = packet({"ok": False, "error": "invalid compute request"})
        except OSError:
            return
        except Exception:
            logging.exception("Compute request could not be settled")
            response = packet({
                "ok": False, "uncertain": True,
                "error": "operation outcome unknown; inspect the job or repeat the same request ID",
            })
        self.wfile.write(response)


def state_path(path: Path) -> Path:
    if not path.is_absolute():
        raise Refusal("compute state path must be absolute")
    return private(path)


def clear_socket(path: Path):
    if os.path.lexists(path):
        if not stat.S_ISSOCK(path.lstat().st_mode):
            raise Refusal("compute socket path contains another file")
        path.unlink()


@contextmanager
def serving(server: socketserver.BaseServer, name: str):
    thread = Thread(target=server.serve_forever, name=name)
    thread.start()
    try:
        yield
    finally:
        server.shutdown()
        thread.join()


def serve(config: Path) -> None:
    if os.getuid() == 0 or os.getgid() == 0:
        raise Refusal("compute needs a dedicated non-root account")
    os.umask(0o077)
    cfg = fields(tomllib.loads(config.read_text()), {
        "worker_id", "state_dir", "shim_path", "shim_source", "keepers", "profiles",
        "max_cpus", "max_memory_mib", "max_queued",
    }, {"workspaces", "workspace_pool"})
    worker_id = label(cfg["worker_id"], "worker ID")
    state = state_path(Path(cfg["state_dir"]))
    shim = Path(cfg["shim_path"])
    if not shim.is_absolute() or not isinstance(cfg["shim_source"], str):
        raise Refusal("compute needs an absolute shim path and a source identity")
    max_cpus = positive(cfg, "max_cpus")
    max_memory = positive(cfg, "max_memory_mib")
    max_queued = positive(cfg, "max_queued")
    if not isinstance(cfg["keepers"], list) or (not cfg["keepers"] and "workspace_pool" not in cfg):
        raise Refusal("configure at least one allowed Keeper")
    keepers = frozenset(label(keeper, "Keeper name") for keeper in cfg["keepers"])
    if not isinstance(cfg["profiles"], dict) or not cfg["profiles"]:
        raise Refusal("configure at least one compute profile")
    profiles = {}
    for name, profile in cfg["profiles"].items():
        fields(profile, {"image", "cpus", "memory_mib", "work_size", "timeout_sec"})
        if not isinstance(profile["image"], str) or not profile["image"]:
            raise Refusal("profile image must name an imported image")
        if not isinstance(profile["work_size"], str):
            raise Refusal("profile work_size must name a volume size")
        volume_bytes(profile["work_size"])
        cpus = positive(profile, "cpus")
        memory = positive(profile, "memory_mib")
        if cpus > max_cpus or memory > max_memory:
            raise Refusal("profile resources exceed the entire compute worker")
        profiles[label(name, "profile")] = Profile(
            profile["image"], cpus, memory, profile["work_size"], positive(profile, "timeout_sec"),
        )
    specs = workspace_ssh.policy(cfg, profiles)
    if specs:
        logging.basicConfig(level=logging.INFO)
    with locked(state):
        path = state / "compute.sock"
        operator_path = state / "operator.sock"
        workspace_path = state / ("pool.sock" if "workspace_pool" in cfg else "workspace.sock")
        clear_socket(path)
        clear_socket(operator_path)
        clear_socket(workspace_path)
        # Never mix durable Keeper volumes with disposable compute job IDs.
        work_backend = None
        prior = None
        # A guest that is up answers within the longest time that a command in it may take.
        silence = max(profile.timeout_sec for profile in profiles.values())
        shared = [specs] if isinstance(specs, workspace_ssh.Workspace) else list(specs.values())
        workspace_silence = max((profiles[spec.profile].timeout_sec for spec in shared), default=silence)
        internet = Internet(state / "internet") if "workspace_pool" in cfg else None
        work_dir = state / "workspaces"
        if specs or work_dir.exists():
            work_backend = Firecracker(private(work_dir), shim, cfg["shim_source"], workspace_silence, internet)
            prior = workspace_ssh.prior_guests(work_backend)
        jobs = Jobs(state, Firecracker(state, shim, cfg["shim_source"], silence),
                    profiles, max_cpus, max_memory, max_queued, prior=prior)
        try:
            with (ExitStack() as services, Server(path, jobs, worker_id, keepers) as server,
                  Server(operator_path, jobs, worker_id, keepers, operator=True) as operator):
                def shutdown(_signal, _frame):
                    Thread(target=server.shutdown, daemon=True).start()

                signal.signal(signal.SIGTERM, shutdown)
                signal.signal(signal.SIGINT, shutdown)
                if internet is not None:
                    services.enter_context(internet)
                    services.enter_context(serving(internet, "workspace-internet"))
                if specs and work_backend is not None:
                    work = services.enter_context(
                        workspace_ssh.Server(workspace_path, jobs, work_backend, specs, internet))
                    services.enter_context(serving(work, "workspace"))
                with serving(operator, "compute-operator"):
                    try:
                        server.serve_forever()
                    finally:
                        # Stop dispatch before waiting for active SSH channels to drain.
                        jobs.stop_admission()
        finally:
            path.unlink(missing_ok=True)
            operator_path.unlink(missing_ok=True)
            workspace_path.unlink(missing_ok=True)
            jobs.close()


def forward(state: Path, *, operator: bool = False):
    # This process is the SSH key's forced command. It has no shell,
    # profile switching or filesystem input selected by the SSH caller.
    command = "masc-compute-operator-v2" if operator else "masc-compute-v2"
    original = os.environ.get("SSH_ORIGINAL_COMMAND")
    if original is not None and original != command:
        raise Refusal("this SSH key only accepts " + command)
    path = state_path(state) / ("operator.sock" if operator else "compute.sock")
    request = frame(sys.stdin.buffer)
    with socket.socket(socket.AF_UNIX, socket.SOCK_STREAM) as conn:
        conn.connect(str(path))
        conn.sendall(request)
        with conn.makefile("rb") as reply:
            sys.stdout.buffer.write(frame(reply))
            sys.stdout.buffer.flush()
