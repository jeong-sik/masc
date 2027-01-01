#!/usr/bin/env python3
"""Exercise jobs and ordinary Keeper tools against one two-slot KVM worker."""

from __future__ import annotations

import argparse
import base64
from contextlib import ExitStack, contextmanager
import getpass
from hashlib import md5, sha256
import json
import os
from pathlib import Path
import re
import select
import shlex
import shutil
import socket
import struct
import subprocess
import sys
from tempfile import TemporaryDirectory
import time
from uuid import uuid4
from zipfile import ZipFile

import workspace_monitor

# An official build, which expects any Linux and not this image.
NODE = b"v24.24.0"


@contextmanager
def process(argv, *, pipes=False):
    with subprocess.Popen(argv, stdin=subprocess.PIPE if pipes else subprocess.DEVNULL,
                          stdout=subprocess.PIPE if pipes else None, text=pipes,
                          start_new_session=True) as child:
        try:
            yield child
        finally:
            if child.poll() is None:
                # For sudo sshd, a SIGTERM sent via sudo reaches its root-owned daemon.
                if argv[0] == "sudo":
                    subprocess.run(["sudo", "-n", "kill", "-TERM", "--", str(-child.pid)], check=False)
                else:
                    child.terminate()
                child.wait(timeout=30)


def await_result(invoke, seconds=30):
    deadline = time.monotonic() + seconds
    while time.monotonic() < deadline:
        result = invoke()
        if result:
            return result
        time.sleep(0.15)
    raise AssertionError("compute smoke did not reach its expected state")


def exercise_queue(ssh, overview, inventory, start_keeper):
    # Keep two real leases pinned with their shim input withheld. Deliver
    # each frame once, only after this same SSH command receives its grant.
    def start(stack, owner, *, action="run", control=()):
        proc = stack.enter_context(subprocess.Popen(
            [ssh[0], *control, *ssh[1:], "masc-workspace", owner, action], stdin=subprocess.PIPE,
            stdout=subprocess.PIPE, stderr=subprocess.PIPE))
        stack.callback(proc.kill)
        return proc

    def granted(proc):
        if not select.select([proc.stdout], [], [], 30)[0]:
            raise AssertionError(("no workspace grant", overview()))
        assert proc.stdout.readline() == b"ready\n", proc.poll()

    def run(proc, owner):
        def encoded(text):
            return base64.b64encode(text.encode()).decode()

        root = encoded("/masc-work/" + owner)
        argv = ["/bin/sh", "-ec", "printf x >> once && cat once"]
        body = json.dumps(dict(v=3, mode="guest_local", argv=list(map(encoded, argv)), env=[],
                               cwd=root, remote_root=root, stdin_len=0, timeout_sec=20)).encode()
        proc.stdin.write(struct.pack(">Q", len(body)) + body)
        proc.stdin.flush()
        assert proc.wait(timeout=30) == 0 and proc.stdout.read() == b"x", proc.stderr.read()

    def waiting():
        return overview()["capacity"]["workspace_queue"]["waiting"]

    with ExitStack() as stack:
        first = start(stack, "queue-first")
        second = start(stack, "queue-second")
        granted(first)
        granted(second)
        started = time.monotonic()
        third = start(stack, "queue-third")
        await_result(lambda: waiting() == 1)
        dropped = start(stack, "queue-cancel")
        await_result(lambda: waiting() == 2)
        dropped.kill()
        dropped.wait(timeout=10)
        await_result(lambda: waiting() == 1)
        assert overview()["capacity"]["busy"] == 2 and third.poll() is None
        run(first, "queue-first")
        granted(third)
        elapsed = time.monotonic() - started
        assert not waiting()
        assert {vm["id"] for vm in inventory()} == {"queue-second", "queue-third"}
        # Both slots are still in use. A new master opens for a command
        # and another Keeper queues behind it. Even with that pressure the
        # master and the first run must reach the same VM generation.
        path = Path(stack.enter_context(TemporaryDirectory())) / "master"
        control = ("-S", str(path))
        master = start(stack, "queue-open", action="open", control=("-M", *control))
        master.stdin.write(b"+")
        master.stdin.flush()
        await_result(lambda: waiting() == 1)
        last = start(stack, "queue-last")
        await_result(lambda: waiting() == 2)
        run(third, "queue-third")
        assert select.select([master.stdout], [], [], 30)[0], "opening probe did not answer"
        probe = json.loads(master.stdout.readline())
        assert probe["name"] == "masc-exec-shim" and path.is_socket(), probe
        generation, = [vm["generation"] for vm in inventory() if vm["id"] == "queue-open"]
        # As on the server, fail if SSH cannot use this exact master.
        command = start(stack, "queue-open", control=(*control, "-o", "ProxyCommand=false"))
        granted(command)
        assert overview()["activity"][generation]["users"] == 2 and waiting() == 1
        master.stdin.write(b"-")
        master.stdin.flush()
        await_result(lambda: overview()["activity"][generation]["users"] == 1)
        run(command, "queue-open")
        granted(last)
        assert master.poll() is None and generation not in overview()["activity"] and waiting() == 0
        run(last, "queue-last")
        run(second, "queue-second")
    print(f"Workspace queue PASS: same SSH request granted in {elapsed:.3f}s, one disconnect, five isolated writes.")
    print("Workspace handoff PASS: one generation from the probe through the first command, "
          "next Keeper admitted while the SSH master stayed open.")

    def counts():
        hours = overview()["history"]["hours"]
        return [sum(h[field] for h in hours) for field in ("boots", "probes", "requests")]

    # Drive the ordinary Keeper in one server process. The first tool
    # opens the master. The later tools refresh on that master.
    # Keep a later owner queued throughout each tool's readiness checks.
    with ExitStack() as stack:
        keeper, base = start_keeper(stack)
        active = [(name, start(stack, name)) for name in ("dispatch-a", "dispatch-b")]
        for _, proc in active:
            granted(proc)
        cases = ("Execute cold", "Execute refresh", "Read refresh", "deferred Execute",
                 "overlapping Execute", "keeper_code_query")
        for index, label in enumerate(cases):
            assert overview()["capacity"]["busy"] == 2
            boots, probes, requests = counts()
            keeper.stdin.write(b"n")
            keeper.stdin.flush()
            await_result(lambda: waiting() == 1 or keeper.poll() is not None)
            assert keeper.poll() is None, (label, keeper.returncode)
            name = f"dispatch-next-{index}"
            later = start(stack, name)
            await_result(lambda: waiting() == 2)
            if label == "overlapping Execute":
                # Only now let the parent scope close. Both slots stay
                # occupied until the child's handoff belongs to it alone.
                keeper.stdin.write(b"r")
                keeper.stdin.flush()
                returned = base / ".dispatcher-returned"
                await_result(lambda: returned.exists() or keeper.poll() is not None)
                assert returned.is_file() and waiting() == 2 and keeper.poll() is None, label
            owner, first = active.pop(0)
            run(first, owner)
            granted(later)
            marker = base / f".checked-dispatch-{index}"
            await_result(lambda: marker.exists() or keeper.poll() is not None)
            assert marker.is_file(), label
            active.append((name, later))
            assert not waiting() and {vm["id"] for vm in inventory()} == {n for n, _ in active}
            now, checked, granted_runs = counts()
            # One boot for the tool and one for the next owner. At least
            # five readiness commands, the payload and the next owner's run.
            assert now == boots + 2 and checked > probes and granted_runs >= requests + 7, (
                label, now - boots, checked - probes, granted_runs - requests)
            print(f"Workspace dispatch PASS: {label}, one tool boot, {checked - probes} probe(s), "
                  f"{granted_runs - requests - 1} tool channels, next Keeper admitted.")
        assert keeper.wait(timeout=30) == 0
        for name, proc in active:
            run(proc, name)


def exercise_terminal(ssh, overview, stale, disconnect):
    ssh = [*ssh, "masc-workspace firecracker-proof"]

    def refuse():
        result = subprocess.run([*ssh, "terminal", stale], input=b"", capture_output=True, timeout=10)
        assert result.returncode != 0 and not result.stdout

    refuse()
    assert not overview()["activity"], "a closed VM was restarted"
    subprocess.run([*ssh, "probe"], check=True, stdout=subprocess.PIPE, timeout=30)
    generation, = overview()["activity"]
    assert generation != stale

    def receive(proc, *markers, seconds=10):
        end = time.monotonic() + seconds
        data = bytearray()
        while any(marker not in data for marker in markers):
            if not select.select([proc.stdout], [], [], max(0, end - time.monotonic()))[0]:
                raise AssertionError(("PTY response timeout", markers, data[-512:]))
            part = os.read(proc.stdout.fileno(), 4096)
            assert part, ("PTY ended before response", data[-256:])
            data.extend(part)

    def send(proc, data):
        proc.stdin.write(struct.pack(">H", len(data)) + data)
        proc.stdin.flush()

    def foreground(proc):
        # A printf before sleep races bash's hand-off of the foreground
        # process group. Observe the waiting process itself, not a tty echo.
        send(proc, b"python3 -IS -c 'import os,signal,sys,time; "
                   b"assert os.tcgetpgrp(0)==os.getpgrp(); "
                   b"signal.signal(signal.SIGINT, lambda *_: sys.exit(\"caught-\"+\"interrupt\")); "
                   b"print(\"holding-\"+\"input\", flush=True); time.sleep(60)'\r")
        receive(proc, b"holding-input")

    with subprocess.Popen([*ssh, "terminal", generation], stdin=subprocess.PIPE, stdout=subprocess.PIPE) as proc:
        try:
            receive(proc, b"masc-pty-v1\n")
            assert overview()["activity"][generation]["terminal"] is True
            refuse()
            proc.stdin.write(struct.pack(">HHH", 0, 37, 105))
            prompt = b"ready-for-input$ "
            send(proc, b"PS1='ready-for-''input$ '\r")
            receive(proc, prompt)
            send(proc, b"test -t 0 && test -t 1 && pwd\r")
            receive(proc, b"/masc-work/firecracker-proof", prompt)
            send(proc, b"python3 -IS -c 'import os; print(tuple(os.get_terminal_size()))'\r")
            receive(proc, b"(105, 37)", prompt)
            foreground(proc)
            send(proc, b"\x03")
            receive(proc, b"caught-interrupt", prompt)
            send(proc, b"printf 'resumed-%s\\n' input\r")
            receive(proc, b"resumed-input", prompt)
            send(proc, b"printf 'leaving-%s\\n' shell; exit 0\r")
            receive(proc, b"leaving-shell")
            try:
                assert proc.wait(timeout=10) == 0
            except subprocess.TimeoutExpired as error:
                # Capture only this fixed, disposable shell's trailing bytes.
                tail = os.read(proc.stdout.fileno(), 1024) if select.select([proc.stdout], [], [], 0)[0] else None
                raise AssertionError(("SSH did not exit after shell exit", tail, overview()["activity"])) from error
        finally:
            if proc.poll() is None:
                proc.kill()
    def terminal_closed():
        return not overview()["activity"].get(generation, {}).get("terminal")

    await_result(terminal_closed)
    # One open terminal follows the operator's switch. The proxy's own answer comes
    # first, so a guest that never reached it does not pass for a closed one.
    refused, reached = b"403-000", b"200-200"

    def turn(wanted):
        subprocess.run([*ssh[:-1], "masc-internet " + wanted], check=True, stdin=subprocess.DEVNULL, timeout=20)

    with subprocess.Popen([*ssh, "terminal", generation], stdin=subprocess.PIPE, stdout=subprocess.PIPE) as proc:
        def ask(address, answer):
            send(proc, b"curl -s -o /dev/null -m 20 --retry 5 --retry-connrefused "
                       b"-w 'answer-%{http_connect}-%{http_code}\\n' " + address + b"\r")
            receive(proc, b"answer-" + answer + b"\r\n", seconds=25)

        try:
            receive(proc, b"masc-pty-v1\n")
            send(proc, b"python3 -IS -c 'import socket; s = socket.create_server((\"127.0.0.1\", 8099)); "
                       b"c = s.accept()[0]; c.recv(4096); "
                       b"c.sendall(b\"HTTP/1.1 200 OK\\r\\nContent-Length: 0\\r\\n\\r\\n\")' &\r")
            ask(b"http://localhost:8099/", b"000-200")
            for wanted, public in ((None, refused), ("on", reached), ("off", refused)):
                if wanted is not None:
                    turn(wanted)
                ask(b"https://github.com/", public)
                ask(b"https://169.254.169.254/", refused)
                if public == reached:
                    # What a Keeper does with a tool that the image does not have.
                    send(proc, b"curl -fsS --retry 5 https://nodejs.org/dist/" + NODE + b"/node-" + NODE
                               + b"-linux-x64.tar.gz | tar -xz --strip-components=2 node-" + NODE
                               + b"-linux-x64/bin/node && ./node -p '\"started-\" + process.version'\r")
                    receive(proc, b"started-" + NODE, seconds=180)
            send(proc, b"exit 0\r")
            assert proc.wait(timeout=10) == 0
        finally:
            if proc.poll() is None:
                proc.kill()
    await_result(terminal_closed)
    print("Workspace internet PASS: an open terminal followed the switch and reached no private address.")
    # Cancel through the actual server session with guest output pending.
    disconnect(generation)
    await_result(lambda: not overview()["activity"], seconds=20)


def exercise_workspace(root, temp, state, launcher, user, port, key, known_hosts, capacity, *, pool=False):
    base = temp / "keeper"
    env = dict(os.environ, EIO_BACKEND="posix", DUNE_SOURCEROOT=str(root))
    subprocess.run([root / "_build/default/bin/main_eio.exe", "init", "--base-path", base,
                    "--config-only"], env=env, check=True)
    config = base / ".masc/config"
    (base / ".masc/traces").mkdir(exist_ok=True)
    (config / "keepers").mkdir(exist_ok=True)
    (config / "keepers/firecracker-proof.toml").write_text("""
[keeper]
activation_mode = "manual"
sandbox_profile = "remote_ssh"
remote_endpoint = "workspace"
network_mode = "inherit"
instructions = "Work on the assigned files."
""")
    with (config / "runtime.toml").open("a") as runtime:
        runtime.write(f"""
[exec.ssh.endpoints.workspace]
host = "127.0.0.1"
port = {port}
user = {json.dumps(user)}
identity_file = {json.dumps(str(key))}
known_hosts_file = {json.dumps(str(known_hosts))}
remote_root = "/masc-work"
""")
        if pool:
            runtime.write('workspace_pool = "firecracker"\ndefault_for_new_keepers = true\n')

    workspace = md5(os.fsencode(state / "workspaces"), usedforsecurity=False).hexdigest()
    archive = temp / "observer.pyz"
    subprocess.run([sys.executable, root / "scripts/firecracker/package-workspace.py", archive], check=True)
    with ZipFile(archive) as package:
        monitor = package.read("monitor.pyz")

    def measured():
        data = subprocess.check_output(workspace_monitor.command("linked", user, 8), input=monitor)
        return workspace_monitor.project(data, managed=False)["guests"]

    def inventory():
        return json.loads(subprocess.check_output([launcher, "list", "--workspace", workspace]))

    def overview():
        with socket.socket(socket.AF_UNIX, socket.SOCK_STREAM) as channel:
            channel.settimeout(5)
            channel.connect(str(state / "operator.sock"))
            channel.sendall(b'{"worker":"smoke","operation":"workspace_overview","arguments":{"profile":"linux"}}\n')
            with channel.makefile("rb") as stream:
                return json.loads(stream.readline())["result"]

    def drive(stage, *arguments):
        (base / ".firecracker-smoke").write_text(str(base.resolve()) + "\n")
        subprocess.run([root / "_build/default/test/firecracker/test_firecracker_smoke.exe",
                        base, stage, *arguments], check=True, env=env, timeout=90)

    def start_keeper(stack):
        (base / ".firecracker-smoke").write_text(str(base.resolve()) + "\n")
        child = stack.enter_context(subprocess.Popen(
            [root / "_build/default/test/firecracker/test_firecracker_smoke.exe", base, "workspace-handoff"],
            env=dict(env, MASC_KEEPER_SANDBOX_PREFLIGHT_ENABLED="true", MASC_KEEPER_SSH_PREFLIGHT_TTL_SEC="0",
                     MASC_KEEPER_SSH_PREFLIGHT_READ_TTL_SEC="0"),
            stdin=subprocess.PIPE))
        stack.callback(child.kill)
        return child, base

    def visit(stage):
        started = time.monotonic()
        drive(stage, *([state] if pool else []))
        elapsed = time.monotonic() - started
        machines = inventory()
        assert len(machines) == 1 and machines[0]["status"]["state"] == "running", machines
        assert machines[0]["id"] == "firecracker-proof", machines
        observed = [row for row in measured() if row["generation"] == machines[0]["generation"]]
        assert len(observed) == 1 and observed[0]["keeper"] == "firecracker-proof", observed
        assert observed[0]["rss_bytes"] > 0 and observed[0]["cpu_cores"] >= 0, observed
        free = capacity()
        assert (free["available_cpus"], free["available_memory_mib"]) == (1, 512), free
        report = overview()
        assert report["capacity"]["available_cpus"] == 1, report
        assert machines[0]["generation"] in report["activity"], report
        # The launcher rejects an inventory snapshot that overlaps removal.
        # The worker returns capacity only once that removal has completed.
        await_result(lambda: capacity() == before)
        assert not inventory(), "returned capacity still has an allocated workspace"
        assert not any(row["generation"] == machines[0]["generation"] for row in measured())
        print(f"Workspace {stage} tools {elapsed:.3f}s, returned by {time.monotonic()-started:.3f}s")
        return machines[0]["generation"]

    before = capacity()
    assert not inventory()
    first = visit("workspace-write")
    second = visit("workspace-resume")
    assert first != second
    summary = overview()
    assert summary["capacity"]["available_cpus"] == 2 and not summary["activity"], summary
    hours = summary["history"]["hours"]
    assert sum(h["boots"] for h in hours) == 2, hours
    assert sum(h["requests"] for h in hours) > 0 and sum(h["idle_ms"] for h in hours) > 0, hours
    print("Workspace history PASS: two boots, channel grants and idle time persisted after both releases.")
    print("Workspace PASS: Keeper Write, idle release, Edit on another boot, Read and Execute, full capacity.")
    if pool:
        ssh = ["ssh", "-F", "none", "-T", "-i", str(key), "-p", str(port), "-o", "BatchMode=yes",
               "-o", "IdentitiesOnly=yes", "-o", "StrictHostKeyChecking=yes",
               "-o", f"UserKnownHostsFile={known_hosts}", f"{user}@127.0.0.1"]
        exercise_queue(ssh, overview, inventory, start_keeper)
        await_result(lambda: capacity() == before)
        assert not inventory(), "queued work left a VM after returning capacity"
        exercise_terminal(ssh, overview, second,
                          lambda generation: drive("workspace-terminal", generation))
        # The READY lease disappears before disk sync and VMM teardown.
        # Confirm release with the budget and the independent VMM list.
        await_result(lambda: capacity() == before, seconds=20)
        assert not inventory(), "terminal left a VM after its budget was returned"
        print("Workspace PTY PASS: pinned shell, two-way I/O, resize, interrupt, exit, disconnect, stale refusal and full release.")


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("kernel", type=Path)
    parser.add_argument("rootfs", type=Path)
    parser.add_argument("shim", type=Path)
    args = parser.parse_args()
    launcher = shutil.which("masc-firecracker")
    if launcher is None:
        raise SystemExit("masc-firecracker is required")
    ref = "compute-smoke:" + uuid4().hex
    subprocess.run([launcher, "image", "import", ref, "--kernel", str(args.kernel.resolve()),
                    "--rootfs", str(args.rootfs.resolve())], check=True)
    identities = set(re.findall(rb"MASC_SOURCE_IDENTITY=([0-9a-f]{40}/clean);", args.shim.read_bytes()))
    assert len(identities) == 1, identities
    source = identities.pop().decode()
    root = Path(__file__).resolve().parents[2]
    name = getpass.getuser()
    with TemporaryDirectory(prefix="mfc-", dir=Path.home()) as scratch, ExitStack() as stack:
        temp = Path(scratch)
        state = temp / "state"
        workspace = md5(os.fsencode(state), usedforsecurity=False).hexdigest()
        config = temp / "compute.toml"

        def literal(value):
            return json.dumps(str(value))

        def configuration(state_dir, workspace_section):
            return f"""
worker_id = "smoke"
keepers = ["smoke-keeper"]
state_dir = {literal(state_dir)}
shim_path = {literal(args.shim.resolve())}
shim_source = {literal(source)}
max_cpus = 2
max_memory_mib = 1024
max_queued = 8
answer_timeout_sec = 20
[profiles.linux]
image = {literal(ref)}
cpus = 1
memory_mib = 512
work_size = "80m"
timeout_sec = 20
[{workspace_section}]
profile = "linux"
idle_sec = 4
work_size = "2g"
        """
        config.write_text(configuration(state, "workspaces.firecracker-proof"))
        server = stack.enter_context(process([launcher, "compute-serve", str(config)]))
        await_result(lambda: (state / "compute.sock").is_socket() or
                     (server.poll() is not None and sys.exit("compute server stopped")))

        host_key = temp / "host_key"
        key = temp / "keeper_key"
        operator_key = temp / "operator_key"
        workspace_key = temp / "workspace_key"
        pool_key = temp / "pool_key"
        pool_state = temp / "pool"
        for path in (host_key, key, operator_key, workspace_key, pool_key):
            subprocess.run(["ssh-keygen", "-q", "-t", "ed25519", "-N", "", "-f", str(path)], check=True)
        with socket.socket() as candidate:
            candidate.bind(("127.0.0.1", 0))
            port = candidate.getsockname()[1]
        known_hosts = temp / "known_hosts"
        known_hosts.write_text(f"[127.0.0.1]:{port} " + host_key.with_suffix(".pub").read_text())
        forced = shlex.join([launcher, "compute-request", str(state)])
        forced_operator = shlex.join([launcher, "compute-operator", str(state)])
        forced_workspace = shlex.join([launcher, "workspace-request", str(state), "firecracker-proof"])
        forced_pool = shlex.join([launcher, "workspace-pool-request", str(pool_state)])
        authorized = temp / "authorized_keys"
        authorized.write_text(f'restrict,command="{forced}" ' + key.with_suffix(".pub").read_text()
                              + f'restrict,command="{forced_operator}" ' + operator_key.with_suffix(".pub").read_text()
                              + f'restrict,command="{forced_workspace}" ' + workspace_key.with_suffix(".pub").read_text()
                              + f'restrict,command="{forced_pool}" ' + pool_key.with_suffix(".pub").read_text())
        authorized.chmod(0o600)
        daemon = temp / "sshd_config"
        daemon.write_text(f"""
ListenAddress 127.0.0.1
Port {port}
HostKey {host_key}
PidFile {temp / "sshd.pid"}
AuthorizedKeysFile {authorized}
AllowUsers {name}
StrictModes yes
PubkeyAuthentication yes
PasswordAuthentication no
KbdInteractiveAuthentication no
PermitRootLogin no
DisableForwarding yes
PermitTTY no
UsePAM yes
        """)
        subprocess.run(["sudo", "-n", "install", "-d", "-m", "0755", "/run/sshd"], check=True)
        sshd = stack.enter_context(process(["sudo", "-n", "/usr/sbin/sshd", "-D", "-e", "-f", str(daemon)]))
        await_result(lambda: sshd.poll() is not None and sys.exit("smoke sshd failed")
                     or ssh_ready(port))
        worker = stack.enter_context(process([
            sys.executable, str(root / "addons/compute/worker.py"), "--host", "127.0.0.1",
            "--user", name, "--port", str(port), "--identity", str(key),
            "--known-hosts", str(known_hosts), "--operator-identity", str(operator_key),
            "--worker-id", "smoke", "--max-reply-bytes", "4194304",
        ], pipes=True))
        seq = 0

        def mcp(method, params):
            nonlocal seq
            seq += 1
            assert worker.stdin is not None and worker.stdout is not None
            worker.stdin.write(json.dumps({"jsonrpc": "2.0", "id": seq, "method": method, "params": params}) + "\n")
            worker.stdin.flush()
            response = json.loads(worker.stdout.readline())
            assert response["id"] == seq and "result" in response, response
            response = response["result"]
            assert not response.get("isError"), response
            return response

        def call(tool, args, files=None):
            wire = {"tool": tool, "arguments": args, "caller": {"kind": "keeper", "name": "smoke-keeper"}}
            if files is not None:
                wire["files"] = files
            return mcp("tools/call", {"name": "lane_call", "arguments": wire})

        def inventory():
            return json.loads(subprocess.check_output([launcher, "list", "--workspace", workspace]))

        def operator_call(tool, args):
            reply = mcp("tools/call", {"name": "lane_operator", "arguments": {
                "tool": tool, "arguments": args,
            }})["structuredContent"]
            assert reply["status"] == "confirmed", reply
            return reply["result"]

        mcp("initialize", {})
        tools = mcp("tools/list", {})["tools"]
        assert "compute_group_submit" in {tool["name"] for tool in tools}
        capacity = call("compute_profiles", {})["structuredContent"]["capacity"]
        assert capacity["available_cpus"] == 2 and capacity["available_memory_mib"] == 1024, capacity
        assert not inventory()
        # The first two jobs use the skill's commands on a common artifact.
        # Keep their VMs alive while we observe the third waiting for capacity.
        sample = b"parallel input\n"
        checks = [
            ("digest", ["sha256sum", "sample"], "shared", sha256(sample).hexdigest().encode() + b"  sample\n"),
            ("bytes", ["stat", "-c", "%s", "sample"], "shared", f"{len(sample)}\n".encode()),
            ("copy", ["cat", "sample"], "separate", b"next wave"),
        ]
        group = call("compute_group_submit", {"request_id": "compare", "jobs": [
            {"name": name, "profile": "linux",
             "argv": ["/bin/sh", "-c", '"$@" > report && sleep 8', "check", *command],
             "inputs": [{"path": "sample", "artifact": reference}], "outputs": ["report"]}
            for name, command, reference, _ in checks
        ]}, {
            key: {"mime_type": "text/plain", "data": base64.b64encode(data).decode()}
            for key, data in (("shared", sample), ("separate", b"next wave"))
        })["structuredContent"]
        jobs = [member["job_id"] for member in group["jobs"]]

        def status(job):
            return call("compute_status", {"job_id": job})["structuredContent"]

        def group_status():
            return call("compute_group_status", {"group_id": group["group_id"]})["structuredContent"]

        try:
            guests = await_result(lambda: (rows if len(rows := inventory()) == 2
                                           and all(row["status"]["state"] == "running" for row in rows) else None))
        except AssertionError as error:
            raise AssertionError(f"both VMs were never running: {[status(job) for job in jobs]}") from error
        running = group_status()
        assert {row["id"] for row in guests} == {"compute-" + job for job in jobs[:2]}, guests
        assert running["jobs"][2]["phase"] == "queued" and running["jobs"][2]["guest"] is None, running
        for job, (_, _, _, expected) in zip(jobs, checks, strict=True):
            row = await_result(lambda: (current if (current := status(job))["phase"] == "finished" else None))
            assert row["outcome"] == "succeeded", row
            result = call("compute_result_file", {"job_id": job, "name": "files/report"})
            assert base64.b64decode(result["content"][1]["resource"]["blob"]) == expected, result
        assert not inventory(), "compute VMs are still allocated"
        final = group_status()
        assert final["finished"] and final["outcome"] == "succeeded", final
        generations = {row["guest"] for row in final["jobs"]}
        assert len(generations) == 3 and None not in generations, final
        assert {row["guest"] for row in final["jobs"][:2]} == {row["generation"] for row in guests}, final
        free = call("compute_profiles", {})["structuredContent"]["capacity"]
        assert free == capacity, free
        listed = operator_call("jobs", {})["jobs"]
        assert {row["job_id"] for row in listed if row["owner"] == "smoke-keeper"} == set(jobs), listed
        report = operator_call("file", {"job_id": jobs[0], "name": "files/report"})
        assert base64.b64decode(report["data"]) == checks[0][3], report
        configured = operator_call("settings", {})
        updated = operator_call("save_settings", {"revision": configured["revision"],
                                                  "settings": {**configured["settings"], "max_queued": 4}})
        assert updated["settings"]["max_queued"] == 4
        assert operator_call("settings", {})["settings"] == updated["settings"]
        print("Compute PASS: two concurrent guests, one queued then started, three verified files and full release.")
        print("Compute operator PASS: separate forced SSH identity listed jobs, retrieved output and saved limits.")
        # sshd requires trusted parents for the account's authorized keys.
        # Keeper writes, including local receipts, belong outside that home.
        with TemporaryDirectory(prefix="keeper-tools-") as tools:
            exercise_workspace(root, Path(tools), state, launcher, name, port, workspace_key, known_hosts,
                               lambda: call("compute_profiles", {})["structuredContent"]["capacity"])

        # A different key and state root exercise the server-bound channel
        # without giving the existing fixed key authority over the pool.
        pool_config = temp / "pool.toml"
        pool_config.write_text(configuration(pool_state, "workspace_pool"))
        pool = stack.enter_context(process([launcher, "compute-serve", str(pool_config)]))
        await_result(lambda: (pool_state / "pool.sock").is_socket() or
                     (pool.poll() is not None and sys.exit("workspace pool stopped")))

        def pool_capacity():
            with socket.socket(socket.AF_UNIX, socket.SOCK_STREAM) as channel:
                channel.settimeout(5)
                channel.connect(str(pool_state / "compute.sock"))
                channel.sendall(b'{"worker":"smoke","keeper":"smoke-keeper","operation":"profiles","arguments":{}}\n')
                with channel.makefile("rb") as stream:
                    return json.loads(stream.readline())["result"]["capacity"]

        with TemporaryDirectory(prefix="pool-tools-") as tools:
            exercise_workspace(root, Path(tools), pool_state, launcher, name, port, pool_key, known_hosts,
                               pool_capacity, pool=True)
        print("Workspace pool PASS: server-bound SSH, durable Keeper tools and full release.")


def ssh_ready(port: int) -> bool:
    try:
        with socket.create_connection(("127.0.0.1", port), timeout=0.25) as conn:
            return conn.recv(64).startswith(b"SSH-")
    except OSError:
        return False


if __name__ == "__main__":
    main()
