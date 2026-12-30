"""Sample a Linux worker as its login user. Never open a workspace channel."""

from hashlib import md5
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


def annotate_activity(state, guests, idle_sec):
    # Old workers do not implement this operator request. Neither a live
    # process nor its CPU usage provides evidence of a borrowed workspace.
    try:
        with socket.socket(socket.AF_UNIX) as peer:
            peer.settimeout(0.5)
            peer.connect(str(state / "operator.sock"))
            peer.sendall(b'{"worker":"masc-workspace","operation":"workspace_activity","arguments":{}}\n')
            with peer.makefile("rb") as stream:
                reply = json.loads(stream.readline(65537))
        if reply.get("ok") is not True or not isinstance(reply.get("result"), dict):
            return
        for guest in guests:
            lease = reply["result"].get(guest["generation"])
            if not isinstance(lease, dict) or guest["state"] != "running":
                continue
            users, idle = lease.get("users"), lease.get("idle_for_sec")
            if type(users) is int and users > 0 and idle is None:
                guest.update(users=users)
            elif type(users) is int and users == 0 and type(idle) is int and idle >= 0:
                guest.update(users=0, idle_left_sec=max(0, idle_sec - idle))
    except (OSError, ValueError, AttributeError, RecursionError):
        pass


def managed_profile(state):
    cfg = tomllib.loads(Path("/opt/masc-pool/compute.toml").read_text())
    if (cfg["worker_id"] != "masc-workspace" or cfg["state_dir"] != str(state)
            or not (state / "pool.sock").is_socket()):
        raise ValueError("not a managed workspace service")
    profile = cfg["profiles"][cfg["workspace_pool"]["profile"]]
    return dict(max_cpus=cfg["max_cpus"], max_memory_mib=cfg["max_memory_mib"],
                guest_cpus=profile["cpus"], guest_memory_mib=profile["memory_mib"],
                idle_sec=cfg["workspace_pool"]["idle_sec"], shim_source=cfg["shim_source"])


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
    if managed and guests:
        annotate_activity(state, guests, profile["idle_sec"])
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
