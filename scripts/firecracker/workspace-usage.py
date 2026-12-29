"""Read the managed Linux worker as its service user. Never open a workspace channel."""

from hashlib import md5
import json
import os
from pathlib import Path
import subprocess
import time
import tomllib


def ticks():
    # Linux accounts guest and guest_nice in user and nice already.
    cpu = Path("/proc/stat").read_text().splitlines()[0].split()
    if cpu[0] != "cpu" or len(cpu) < 9:
        raise ValueError("CPU counters unavailable")
    counters = list(map(int, cpu[1:9]))
    return sum(counters), counters[3] + counters[4]


def inventory(state):
    scope = md5(os.fsencode(state / "workspaces"), usedforsecurity=False).hexdigest()
    records = json.loads(subprocess.check_output([
        "/usr/bin/python3", "-I", "-B", "/opt/masc-pool/worker.pyz", "list", "--workspace", scope,
    ], timeout=5))
    rows = []
    for entry in records:
        resources = entry["configuration"]["resources"]
        rows.append(dict(keeper=entry["id"], state=entry["status"]["state"],
                         cpus=resources["cpus"], memory=resources["memoryInBytes"]))
    return rows


def measure():
    cfg = tomllib.loads(Path("/opt/masc-pool/compute.toml").read_text())
    state = Path.home() / "state"
    if (cfg["worker_id"] != "masc-workspace" or cfg["state_dir"] != str(state)
            or not (state / "pool.sock").is_socket()):
        raise ValueError("not a managed workspace service")
    profile = cfg["profiles"][cfg["workspace_pool"]["profile"]]
    try:
        guests = inventory(state)
    except subprocess.TimeoutExpired:
        # A launch may hold the inventory lock. The worker metrics are
        # independent of the inventory; an unknown count cannot authorize
        # any operation that requires an idle worker.
        guests = None
    # Start after the inventory helper exits so that its Python startup
    # cost does not dominate an otherwise idle worker's short CPU sample.
    before, idle = ticks()
    time.sleep(0.25)
    after, idle_end = ticks()
    elapsed = after - before
    busy = elapsed - (idle_end - idle)
    ram = {k.rstrip(":"): int(v) * 1024 for k, v, unit in (
        line.split() for line in Path("/proc/meminfo").read_text().splitlines()
        if line.startswith(("MemTotal:", "MemAvailable:"))) if unit == "kB"}
    disk = os.statvfs(state)
    return dict(
        cpu_percent=round(100 * busy / elapsed, 1) if elapsed > 0 and 0 <= busy <= elapsed else None,
        memory_total=ram["MemTotal"], memory_available=ram["MemAvailable"],
        disk_total=disk.f_blocks * disk.f_frsize, disk_available=disk.f_bavail * disk.f_frsize,
        max_cpus=cfg["max_cpus"], max_memory_mib=cfg["max_memory_mib"],
        guest_cpus=profile["cpus"], guest_memory_mib=profile["memory_mib"],
        idle_sec=cfg["workspace_pool"]["idle_sec"], shim_source=cfg["shim_source"],
        guests=guests,
    )


if __name__ == "__main__":
    print(json.dumps(measure()))
