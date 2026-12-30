"""Sample a Linux worker as its login user. Never open a workspace channel."""

from hashlib import file_digest, md5
import json
import os
from pathlib import Path
import pwd
import signal
import socket
import sys
import time
import tomllib

import fc_monitor


def ticks():
    # Linux accounts guest and guest_nice in user and nice already.
    cpu = Path("/proc/stat").read_text().splitlines()[0].split()
    if cpu[0] != "cpu" or len(cpu) < 9:
        raise ValueError("CPU counters unavailable")
    counters = list(map(int, cpu[1:9]))
    return sum(counters), counters[3] + counters[4]


def operator_read(state, operation, arguments):
    # No connection to a guest. The read crosses the service's private
    # operator socket and returns no compute job inputs or names.
    payload = dict(worker="masc-workspace", operation=operation, arguments=arguments)
    try:
        with socket.socket(socket.AF_UNIX) as peer:
            peer.settimeout(0.5)
            peer.connect(str(state / "operator.sock"))
            peer.sendall(json.dumps(payload).encode() + b"\n")
            with peer.makefile("rb") as stream:
                reply = json.loads(stream.readline(512 * 1024 + 1))
        if reply.get("ok") is True and isinstance(reply.get("result"), dict):
            return reply["result"]
    except (OSError, ValueError, AttributeError, RecursionError):
        return None


def annotate_activity(state, guests, idle_sec, leases=None):
    # A live VMM alone provides no evidence of a borrowed workspace.
    if leases is None:
        leases = operator_read(state, "workspace_activity", {})
    if not isinstance(leases, dict):
        return
    for guest in guests:
        lease = leases.get(guest["generation"])
        if not isinstance(lease, dict) or guest["state"] != "running":
            continue
        users, idle = lease.get("users"), lease.get("idle_for_sec")
        if type(users) is int and users > 0 and idle is None:
            guest.update(users=users)
            if lease.get("terminal") is True:
                guest.update(terminal=True)
        elif type(users) is int and users == 0 and type(idle) is int and idle >= 0:
            guest.update(users=0, idle_left_sec=max(0, idle_sec - idle))
        else:
            continue
        if "tickets" in lease:
            guest.update(tickets=lease["tickets"], last_ticket=lease.get("last_ticket"))


def managed_profile(state):
    cfg = tomllib.loads(Path("/opt/masc-pool/compute.toml").read_text())
    if (cfg["worker_id"] != "masc-workspace" or cfg["state_dir"] != str(state)
            or not (state / "pool.sock").is_socket()):
        raise ValueError("not a managed workspace service")
    name = cfg["workspace_pool"]["profile"]
    profile = cfg["profiles"][name]
    with Path("/opt/masc-pool/worker.pyz").open("rb") as machine:
        worker_hash = file_digest(machine, "sha256").hexdigest()
    return dict(max_cpus=cfg["max_cpus"], max_memory_mib=cfg["max_memory_mib"],
                guest_cpus=profile["cpus"], guest_memory_mib=profile["memory_mib"],
                idle_sec=cfg["workspace_pool"]["idle_sec"], shim_source=cfg["shim_source"],
                profile_name=name, worker_hash=worker_hash)


def expired(*_):
    raise TimeoutError("inventory busy")


def measure(*, managed):
    state = Path.home() / "state" if managed else Path.home()
    profile = managed_profile(state) if managed else {}
    scope = md5(os.fsencode(state / "workspaces"), usedforsecurity=False).hexdigest() if managed else None
    signal.signal(signal.SIGALRM, expired)
    signal.alarm(4)
    try:
        samples = fc_monitor.begin(scope)
    except (OSError, ValueError, OverflowError, RecursionError):
        # Unknown is never equivalent to an empty pool, including during an update.
        samples = None
    finally:
        signal.alarm(0)
    # Host and VMM counters share one interval, independent of fleet size.
    before, idle = ticks()
    time.sleep(0.25)
    after, idle_end = ticks()
    elapsed = after - before
    busy = elapsed - (idle_end - idle)
    try:
        guests = [sample.finish() for sample in samples] if samples is not None else None
    except (OSError, ValueError, OverflowError):
        guests = None
    if managed:
        report = operator_read(state, "workspace_overview", {"profile": profile.pop("profile_name")})
        profile["scheduler"] = None if not report else {
            "capacity": report.get("capacity"), "history": report.get("history")}
        if guests:
            annotate_activity(state, guests, profile["idle_sec"], report.get("activity") if report else None)
    ram = {k.rstrip(":"): int(v) * 1024 for k, v, unit in (
        line.split() for line in Path("/proc/meminfo").read_text().splitlines()
        if line.startswith(("MemTotal:", "MemAvailable:"))) if unit == "kB"}
    disk = os.statvfs(state)
    return dict(
        cpu_percent=round(100 * busy / elapsed, 1) if elapsed > 0 and 0 <= busy <= elapsed else None,
        memory_total=ram["MemTotal"], memory_available=ram["MemAvailable"],
        disk_total=disk.f_blocks * disk.f_frsize, disk_available=disk.f_bavail * disk.f_frsize,
        guests=guests, **profile,
    )


if __name__ == "__main__":
    if sys.argv[2] != pwd.getpwuid(os.geteuid()).pw_name or sys.argv[1] not in ("managed", "linked"):
        raise ValueError("unexpected Linux worker account")
    print(json.dumps(measure(managed=sys.argv[1] == "managed")))
