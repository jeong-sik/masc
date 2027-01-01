"""Project Linux measurements and bind registered endpoints to local Lima instances."""

from collections import Counter, defaultdict
from concurrent.futures import ThreadPoolExecutor
import json
import math
import os
from pathlib import Path
import re
import select
import shlex
import stat
import subprocess
import tempfile
import time

# Stream the same trusted sampler to both account types. Do not install a
# file or run a program from the remote account's PATH or home directory.
_LAUNCH = """import os, runpy, sys
with os.fdopen(os.memfd_create("masc-observe"), "w+b") as bundle:
    bundle.write(sys.stdin.buffer.read())
    bundle.flush()
    runpy.run_path("/proc/self/fd/" + str(bundle.fileno()), run_name="__main__")
"""
_LABEL = re.compile(r"[a-zA-Z0-9_.-]{1,128}")
_MAX = 2**53 - 1


def command(mode, user, seconds):
    """[seconds] is when nobody waits for the sample any more. It ends itself then."""
    return ["/usr/bin/python3", "-I", "-B", "-c", _LAUNCH, mode, user, str(max(1, math.ceil(seconds)))]


def check(ok):
    if not ok:
        raise ValueError("invalid worker observation")


def number(row, key, minimum=1):
    value = row[key]
    check(type(value) is int and minimum <= value <= _MAX)
    return value


def guest_row(row, managed):
    keeper, state = row["keeper"], row["state"]
    check(_LABEL.fullmatch(keeper) and state in ("running", "stopped"))
    guest = dict(keeper=keeper, state=state, cpus=number(row, "cpus"), memory=number(row, "memory"))
    if "generation" in row:
        check(_LABEL.fullmatch(row["id"]) and re.fullmatch("[0-9a-f]{32}", row["generation"]))
        guest.update(id=row["id"], generation=row["generation"])
    if state == "running":
        for key in ("rss_bytes", "age_sec"):
            if key in row:
                guest[key] = number(row, key, 0)
        if "cpu_cores" in row:
            cpu = row["cpu_cores"]
            check(cpu is None or (type(cpu) in (float, int) and 0 <= cpu <= _MAX))
            guest["cpu_cores"] = cpu
        if managed and "users" in row:
            guest["users"] = number(row, "users", 0)
            if row.get("terminal") is True:
                check(guest["users"] > 0)
                guest["terminal"] = True
            if not guest["users"]:
                guest["idle_left_sec"] = number(row, "idle_left_sec", 0)
            if "tickets" in row:
                tickets, last = row["tickets"], row["last_ticket"]
                check(isinstance(tickets, list) and len(tickets) <= guest["users"])
                check(all(re.fullmatch("[0-9a-f]{32}", value) for value in tickets))
                check(len(set(tickets)) == len(tickets))
                check(last is None or re.fullmatch("[0-9a-f]{32}", last))
                guest.update(tickets=tickets, last_ticket=last)
    return guest


def history_view(data):
    if data is None:
        return None
    since = number(data, "since")
    as_of = number(data, "as_of")
    check(since <= as_of)
    interrupted = None if data["interrupted"] is None else number(data, "interrupted")
    check(interrupted is None or since <= interrupted <= as_of)
    hours = []
    end_hour = as_of - as_of % 3600
    previous = end_hour - 7 * 24 * 3600
    check(type(data["hours"]) is list)
    for record in data["hours"]:
        at = number(record, "at", 0)
        check(at % 3600 == 0 and previous < at <= end_hour and at + 3600 > since)
        counts = {key: number(record, key, 0) for key in (
            "boots", "requests", "probes", "wait_ms", "busy_ms", "idle_ms")}
        hours.append(dict(at=at, **counts))
        previous = at
    return dict(since=since, as_of=as_of, interrupted=interrupted, hours=hours)


def scheduler_view(data, profile):
    if data is None:
        return None
    capacity = data["capacity"]
    result = {key: number(capacity, key, 0) for key in (
        "reserved_cpus", "reserved_memory_mib", "available_cpus", "available_memory_mib",
        "starting", "busy", "idle", "releasing", "unconfirmed", "queued_jobs", "running_jobs", "releasing_jobs")}
    if "workspace_queue" in capacity:
        queue = capacity["workspace_queue"]
        result["workspace_queue"] = {"waiting": number(queue, "waiting", 0), "limit": number(queue, "limit")}
    check(type(capacity["stopping"]) is bool)
    result["stopping"] = capacity["stopping"]
    for resource in ("cpus", "memory_mib"):
        maximum, guest = "max_" + resource, "guest_" + resource
        check(number(capacity, guest) <= number(capacity, maximum) <= profile[maximum])
        check(result["available_" + resource] <= max(0, capacity[maximum] - result["reserved_" + resource]))
        check(not capacity["stopping"] or not result["available_" + resource])
        result[maximum], result[guest] = capacity[maximum], capacity[guest]
    try:
        history = history_view(data["history"])
    except (ValueError, TypeError, KeyError):
        history = None
    return dict(capacity=result, history=history)


def project(raw, *, managed):
    """Never relay worker logs, labels, commands, credentials or filesystem paths."""
    data = json.loads(raw)
    result = {}
    for kind in ("memory", "disk"):
        total, available = kind + "_total", kind + "_available"
        result[total] = number(data, total)
        result[available] = number(data, available, 0)
        check(result[available] <= result[total])
    cpu = data["cpu_percent"]
    check(cpu is None or (type(cpu) in (float, int) and 0 <= cpu <= 100))
    if managed:
        for key in ("max_cpus", "max_memory_mib", "guest_cpus", "guest_memory_mib", "idle_sec"):
            result[key] = number(data, key)
        check(result["guest_cpus"] <= result["max_cpus"] and result["guest_memory_mib"] <= result["max_memory_mib"])
        check(re.fullmatch(r"(?:[a-f0-9]{40}|[a-f0-9]{64})/clean", data["shim_source"]))
        result["shim_source"] = data["shim_source"]
        if "worker_hash" in data:
            check(re.fullmatch("[0-9a-f]{64}", data["worker_hash"]))
            result["worker_hash"] = data["worker_hash"]
            try:
                result["scheduler"] = scheduler_view(data.get("scheduler"), result)
            except (ValueError, KeyError, TypeError):
                result["scheduler"] = None
    if data["guests"] is None:
        return dict(**result, cpu_percent=cpu, guests=None)
    check(type(data["guests"]) is list)
    guests = [guest_row(row, managed) for row in data["guests"]]
    if managed:
        check(len({g["keeper"] for g in guests}) == len(guests))
        check(all(g.get("idle_left_sec", 0) <= result["idle_sec"] for g in guests))
    else:
        # One account may contain multiple workspace scopes with the same label.
        check(len({g["generation"] for g in guests}) == len(guests))
    return dict(**result, cpu_percent=cpu, guests=guests)


def owned(path, *, directory=False, private=False):
    info = path.lstat()
    check(info.st_uid == os.geteuid() and not info.st_mode & (0o077 if private else 0o022))
    check(stat.S_ISDIR(info.st_mode) if directory else stat.S_ISREG(info.st_mode) and info.st_nlink == 1)
    return path


def pin_for(base, endpoint):
    path = base / endpoint["pin"]
    parts = path.relative_to(base / ".masc" / "ssh").parts
    check(parts and ".." not in parts)
    for folder in path.relative_to(base).parts[:-1]:
        base = owned(base / folder, directory=True)
    with owned(path).open("rb") as stream:
        raw = stream.read(4097)
    # Copy only a literal, single-host pin. Never pass a registry path or an
    # OpenSSH directive, wildcard or CA to the client.
    check(len(raw) <= 4096 and len(raw.splitlines()) == 1)
    fields = raw.split()
    check(len(fields) >= 3 and fields[0] == f'[127.0.0.1]:{endpoint["port"]}'.encode()
          and fields[1] == b"ssh-ed25519" and re.fullmatch(rb"[a-zA-Z0-9+/]{68}", fields[2]))
    return b" ".join(fields[:3]) + b"\n"


def lima_key(row):
    home = Path(os.environ.get("LIMA_HOME") or Path.home() / ".lima")
    check(home.is_absolute())
    # Lima reports the canonical root, including when its disks are
    # on another volume. Keep rejecting links *inside* the key directory.
    try:
        home = home.resolve(strict=True)
    except RuntimeError as error:  # symlink loop on Python < 3.13
        raise ValueError("cannot resolve Lima home") from error
    check(str(home) == row["LimaHome"] and not re.search(r"[%$\r\n]", str(home)))
    keys = owned(owned(home, directory=True) / "_config", directory=True)
    key = owned(keys / "user", private=True)
    check(str(key) == row["IdentityFile"])
    return key


def receive(argv, payload, deadline):
    # The helper runs on a web read. Bound time and memory even if a
    # misconfigured login prints unbounded output instead of our JSON.
    with tempfile.TemporaryFile() as source:
        source.write(payload)
        source.seek(0)
        with subprocess.Popen(argv, stdin=source, stdout=subprocess.PIPE, stderr=subprocess.DEVNULL) as proc:
            try:
                raw = bytearray()
                while len(raw) <= 512 * 1024:
                    remaining = deadline - time.monotonic()
                    if remaining <= 0 or not select.select([proc.stdout], [], [], remaining)[0]:
                        raise TimeoutError
                    chunk = proc.stdout.read1(16384)
                    if not chunk:
                        check(proc.wait(timeout=max(0, deadline - time.monotonic())) == 0)
                        return raw
                    raw.extend(chunk)
                raise ValueError("oversized worker response")
            finally:
                if proc.poll() is None:
                    proc.kill()


def probe(row, pin, key, bundle, deadline):
    user = row["config"]["user"]["name"]
    check(re.fullmatch(r"[a-zA-Z_][a-zA-Z0-9_.-]{0,63}", user))
    # No user SSH config, shared master, agent, inherited trust or enrollment.
    # Host authentication must succeed before ssh sends the fixed command.
    with tempfile.NamedTemporaryFile(dir="/tmp") as trusted:
        trusted.write(pin)
        trusted.flush()
        argv = ["/usr/bin/ssh", "-F", "none", "-T", "-i", str(key), "-p", str(row["sshLocalPort"])]
        for option in (
            "BatchMode=yes", "IdentitiesOnly=yes", "IdentityAgent=none", "ControlPath=none",
            "ClearAllForwardings=yes", "ForwardAgent=no", "HostKeyAlgorithms=ssh-ed25519",
            "StrictHostKeyChecking=yes", "UpdateHostKeys=no", "GlobalKnownHostsFile=none",
            "UserKnownHostsFile=" + trusted.name,
        ):
            argv.extend(["-o", option])
        argv.extend([user + "@127.0.0.1", shlex.join(command("linked", user, deadline - time.monotonic()))])
        return receive(argv, bundle, deadline)


def read_instance(row, pins, bundle, deadline):
    # Exceptions may include paths, remote output or the full argv. Project
    # only the failing stage. One login at a time per physical instance.
    results = []
    verified = False
    for pin, aliases in pins.items():
        reason = "identity"
        if verified:
            results.append(dict(state="unverified", reason="pin", endpoints=aliases))
            continue
        try:
            key = lima_key(row)
            if time.monotonic() >= deadline:
                raise TimeoutError
            reason = "ssh"
            raw = probe(row, pin, key, bundle, deadline)
            verified = True
            reason = "sample"
            capacity = {k: number(row, k) for k in ("cpus", "memory", "disk")}
            usage = project(raw, managed=False)
        except (OSError, ValueError, KeyError, TypeError, subprocess.SubprocessError, RecursionError) as failure:
            if isinstance(failure, (TimeoutError, subprocess.TimeoutExpired)):
                reason = "timeout"
            results.append(dict(state="unavailable", endpoints=aliases, reason=reason))
        else:
            results.append(dict(state="running", name=row["name"], endpoints=aliases, usage=usage, **capacity))
    return results


def linked(base, endpoints, instances, managed_name, bundle, *, within):
    """Join locally, before any SSH. One sample per instance, including its verified aliases."""
    by_port = defaultdict(list)
    names = Counter()
    for row in instances:
        if row.get("name") != managed_name and row.get("sshAddress") == "127.0.0.1":
            by_port[row.get("sshLocalPort")].append(row)
            names[row.get("name")] += 1
    groups = defaultdict(lambda: defaultdict(list))
    excluded = []
    for ep in endpoints:
        if not by_port.get(ep["port"]):
            continue  # A non-Lima SSH endpoint is outside this view.
        reason = "address"
        try:
            row, = by_port[ep["port"]]
            check(type(ep["port"]) is int and 1 <= ep["port"] <= 65535
                  and _LABEL.fullmatch(row["name"]) and names[row["name"]] == 1)
            reason = "power"
            check(row["status"] == "Running")
            reason = "login"
            check(ep["user"] == row["config"]["user"]["name"])
            reason = "pin"
            pin = pin_for(base, ep)
            groups[ep["port"]][pin].append(ep["endpoint"])
        except (OSError, ValueError, KeyError, TypeError):
            excluded.append(dict(state="unverified", endpoints=[ep["endpoint"]], reason=reason))

    # Share one SSH time budget across the fleet. A stalled address must
    # not consume a fresh timeout ahead of every subsequent worker.
    end = time.monotonic() + within

    def sample(port):
        return read_instance(by_port[port][0], groups[port], bundle, end)

    if len(groups) < 2:
        return (sample(next(iter(groups))) if groups else []) + excluded
    # Each task owns an ssh subprocess and a pair of temporary files on
    # the Mac. Keep fan-out bounded even with a large local catalog.
    with ThreadPoolExecutor(max_workers=4) as pool:
        return [row for batch in pool.map(sample, groups) for row in batch] + excluded
