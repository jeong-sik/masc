# pyright: strict
"""Exercise the shipped host CLI, including real Linux process ownership and API sockets."""
from __future__ import annotations

from collections.abc import Callable, Iterator
from concurrent.futures import ThreadPoolExecutor
from contextlib import contextmanager
import fcntl
import json
import os
from pathlib import Path
import secrets
import select
import socket
import struct
import subprocess
import sys
import tempfile
from threading import Thread
import time
from typing import cast
import unittest
import zipapp

_SOURCE = Path(__file__).resolve().parents[2] / "tools" / "firecracker"
_TAG = "registry:5000/masc/base:fixture"
_WORKSPACE = "a" * 32
_GUEST = "masc-keeper-vm-alice-none-aaaaaaaa"

# Supply the host devices, image store and VMM. The zipapp still parses and plans
# the guest, publishes disks, locks, forks, calls GET / and uses pidfds.
_RUN = """
import runpy, sys
from pathlib import Path
from unittest.mock import patch

archive, store, fixture = sys.argv[1:4]
sys.path.insert(0, archive)
sys.argv = [archive, *sys.argv[4:]]

def format_drive(target, *, size, source, fs_id=None):
    if (Path(store) / "reject-format").exists():
        raise OSError("failed input in " + store)
    if fs_id is None and (Path(store) / "drop-route").exists():
        (target.parent / "v_1022").unlink()
    if fs_id is None and (Path(store) / "swap-tap").exists():
        (Path(store) / "net/tap0/ifindex").write_text("20")
    with target.open("xb") as drive:
        drive.write((source / ".masc-volume-owner").read_bytes())
        if fs_id is not None:
            drive.seek(1024 + 0x38)
            drive.write(bytes.fromhex("53ef"))
            drive.seek(1024 + 0x68)
            drive.write(fs_id.bytes)
        drive.truncate(size)

with (patch("fc_store.open_store", return_value=Path(store)),
      patch("boot_plan._TUN_DEVICE", Path("/dev/null")),
      patch("boot_plan._NET_CLASS", Path(store) / "net"),
      patch("provision._format", side_effect=format_drive),
      patch("fc_process.check_host", return_value=(sys.executable, "-I", fixture, "--fake-vmm"))):
    runpy.run_path(archive, run_name="__main__")
"""


# What the status screen reads, from the same archive.
_STATUS = """
import json, sys
from pathlib import Path
from unittest.mock import patch

sys.path.insert(0, sys.argv[1])
import fc_monitor

with patch("fc_monitor.open_store", return_value=Path(sys.argv[2])):
    print(json.dumps([sample.finish() for sample in fc_monitor.begin(None)]))
"""


def _fake_agent(relay: socket.socket, store: Path, generation: str) -> None:
    def frame(kind: int, payload: bytes) -> bytes:
        return struct.pack(">BI", kind, len(payload)) + payload

    while True:
        connection, _ = relay.accept()
        with connection, connection.makefile("rb") as requests:
            if requests.readline() != b"CONNECT 1023\n":
                continue
            if (store / "silent").exists():
                (store / "asked").touch()
                requests.read(1)
                continue
            connection.sendall(b"OK 1024\n" + frame(1, b"{}"))
            if requests.read(1) != b"S":
                continue
            if (store / "mute").exists():
                (store / "asked").touch()
                requests.read(1)
                continue
            refusal = store / "unsaved"
            if refusal.exists():
                connection.sendall(frame(5, refusal.read_bytes()))
                continue
            with (store / "saves").open("a") as saves:
                saves.write(generation + "\n")
            connection.sendall(frame(4, bytes(5)))


def _fake_vmm(argv: list[str]) -> int:
    args = dict(zip(argv[::2], argv[1::2], strict=True))
    api = Path(args["--api-sock"])
    run = api.parent
    store = run.parents[1]
    if (store / "reject-boot").exists():
        return 42
    machine = json.loads(Path(args["--config-file"]).read_bytes())
    vsock = Path(machine["vsock"]["uds_path"])
    work = Path(machine["drives"][1]["path_on_host"])
    credentials = Path(machine["drives"][2]["path_on_host"])
    with (work.open("r+b") as writable, credentials.open("rb") as boot,
          socket.socket(socket.AF_UNIX) as listener, socket.socket(socket.AF_UNIX) as relay):
        if writable.readline() != boot.readline():
            return 43
        relay.bind(str(vsock))
        relay.listen()
        Thread(target=_fake_agent, args=(relay, store, args["--id"]), daemon=True).start()
        while (store / "hold-api").exists() and (store / "active").exists():
            time.sleep(0.02)
        listener.bind(str(api))
        listener.listen()
        listener.settimeout(0.2)
        while (store / "active").exists() and not (run / "exit-vmm").exists():
            try:
                connection, _ = listener.accept()
            except TimeoutError:
                continue
            with connection:
                if not connection.recv(1024).startswith(b"GET / HTTP/1.1\r\n"):
                    continue
                generation = "foreign" if (run / "wrong-id").exists() else args["--id"]
                body = json.dumps({"id": generation, "state": "Running"}).encode()
                connection.sendall(b"HTTP/1.1 200 OK\r\nContent-Length: "
                                   + str(len(body)).encode() + b"\r\n\r\n" + body)
    return 0


class _Fixture(unittest.TestCase):
    def setUp(self) -> None:
        directory = tempfile.TemporaryDirectory()
        self.addCleanup(directory.cleanup)
        self.store = Path(directory.name)
        self.archive = self.store / "masc-firecracker"
        zipapp.create_archive(_SOURCE, self.archive, filter=lambda p: p.suffix == ".py")
        (self.store / "active").touch()
        self.addCleanup((self.store / "active").unlink)
        self.kernel = self.store / "kernel"
        self.kernel.write_bytes(b"fixture")
        self.rootfs = self.store / "rootfs"
        self.rootfs.write_bytes(bytes(1024 + 0x38) + b"\x53\xef")
        self.image_args = ("image", "import", _TAG, "--kernel", str(self.kernel),
                           "--rootfs", str(self.rootfs))
        self.run_cli(*self.image_args)

    def invoke_cli(
        self, *args: str, request: dict[str, object] | None = None,
    ) -> subprocess.CompletedProcess[str]:
        result = subprocess.run(
            [sys.executable, "-I", "-c", _RUN, str(self.archive), str(self.store),
             str(Path(__file__).resolve()), *args],
            input=json.dumps(request), capture_output=True, text=True, timeout=20, check=False,
        )
        self.assertNotIn(str(self.store), result.stderr)
        self.assertNotIn("http://masc:", result.stdout + result.stderr)
        return result

    def run_cli(self, *args: str, request: dict[str, object] | None = None,
                status: int = 0) -> str:
        result = self.invoke_cli(*args, request=request)
        self.assertEqual(status, result.returncode, (args, result.stdout, result.stderr))
        return result.stdout


class FirecrackerImages(_Fixture):
    def test_image_store(self) -> None:
        self.run_cli("inspect", "--workspace", str(self.store), "guest", status=2)
        self.run_cli("image", "inspect", "unregistered:tag", status=1)
        self.assertEqual({"reference": _TAG}, json.loads(self.run_cli("image", "inspect", _TAG)))
        self.kernel.write_bytes(b"second")
        self.run_cli(*self.image_args, status=2)
        stored = tuple((self.store / "images").glob("*/kernel"))
        self.assertEqual([b"fixture"], [file.read_bytes() for file in stored])
        self.rootfs.write_bytes(b"wrong format")
        self.run_cli("image", "import", "bad:tag", *self.image_args[3:], status=2)
        self.assertEqual([{"reference": _TAG}], json.loads(self.run_cli("image", "list")))
        stored[0].unlink()
        self.run_cli("image", "inspect", _TAG, status=2)
        self.run_cli("image", "list", status=2)


@unittest.skipUnless(sys.platform == "linux" and os.geteuid() and os.getegid(),
                     "Linux non-root account required for guest uid and pidfd tests")
class FirecrackerGuests(_Fixture):
    def setUp(self) -> None:
        super().setUp()
        self.identity = self.store / "identity"
        self.identity.mkdir(mode=0o700)
        self.disk = self.store / "volumes" / _WORKSPACE / "alice.ext4"

    def request(self, *, workspace: str = _WORKSPACE, owner: int | None = None,
                keeper: str = "alice", network: str = "none") -> dict[str, object]:
        return {
            "name": f"masc-keeper-vm-{keeper}-{network}-aaaaaaaa", "image": _TAG,
            "labels": {
                "masc.mcp.keeper": keeper, "masc.mcp.network": network,
                "masc.mcp.base_path_hash": workspace, "masc.mcp.component": "keeper-sandbox",
                "masc.mcp.kind": "keeper-vm", "masc.mcp.microvm_backend": "firecracker",
                "masc.mcp.owner_pid": str(os.getpid() if owner is None else owner),
                "masc.mcp.started_at": "100",
            },
            "uid": os.geteuid(), "gid": os.getegid(), "vcpu_count": 1, "memory_mib": 512,
            "identity_revision": "fixture", "identity_dir": str(self.identity),
            "shim_path": str(self.kernel), "config_path": str(self.rootfs),
            "work_root": f"/masc-work/{keeper}", "work_size": "16m", "dns": None,
        }

    def ensure(self, request: dict[str, object]) -> dict[str, object]:
        return cast(dict[str, object], json.loads(self.run_cli("ensure", request=request))[0])

    def policy_request(self, path: Path, token: str) -> dict[str, object]:
        url = f"http://masc:{token}@127.0.0.1:1022"
        env = dict.fromkeys(("http_proxy", "HTTP_PROXY", "https_proxy", "HTTPS_PROXY"), url)
        return {**self.request(network="policy"),
                "policy": {"socket": str(path), "port": 1022, "env": env}}

    def test_policy_routes_only_the_current_generation_and_keeps_the_listener_owned_by_masc(self) -> None:
        first = self.store / ("eg-" + secrets.token_hex(8))
        second = self.store / ("eg-" + secrets.token_hex(8))
        token = secrets.token_hex(24)
        request = self.policy_request(first, token)
        with socket.socket(socket.AF_UNIX) as proxy, socket.socket(socket.AF_UNIX) as other:
            proxy.bind(str(first))
            proxy.listen()
            other.bind(str(second))
            other.listen()
            guest = self.ensure(request)
            self.assertFalse(self.ensure(request)["fresh"])
            # Validation must not produce empty requests in the proxy audit log.
            proxy.setblocking(False)
            with self.assertRaises(BlockingIOError):
                proxy.accept()
            proxy.settimeout(2)
            link = Path(str(guest["vsock"]) + "_1022")
            with socket.socket(socket.AF_UNIX) as client:
                client.settimeout(2)
                client.connect(str(link))
                peer, _ = proxy.accept()
                with peer:
                    peer.settimeout(2)
                    client.sendall(b"x")
                    self.assertEqual(peer.recv(1), b"x")
            record, = self.store.glob("guests/*/*/guest.json")
            child = json.loads(record.read_text())["child"]["pid"]
            for path in (record, link.parent / "machine.json", link.parent / "lifecycle.log",
                         Path("/proc") / str(child) / "cmdline"):
                self.assertNotIn(token.encode(), path.read_bytes())
            self.assertNotIn(token, self.run_cli("list"))
            self.assertFalse((link.parent / "provision.ext4").exists())
            link.unlink()
            link.symlink_to(second)
            self.run_cli("ensure", request=request, status=2)
            link.unlink()
            link.symlink_to(first)
            disk = self.disk.stat().st_ino
            rotated = self.ensure(self.policy_request(second, token))
            self.assertNotEqual(guest["generation"], rotated["generation"])
            self.assertFalse(os.path.lexists(link))
            renewed = self.ensure(self.policy_request(second, secrets.token_hex(24)))
            self.assertNotEqual(rotated["generation"], renewed["generation"])
            self.assertEqual(self.disk.stat().st_ino, disk)
            self.run_cli("stop", str(renewed["id"]), "--generation", str(renewed["generation"]))
            self.assertFalse(os.path.lexists(str(renewed["vsock"]) + "_1022"))
            self.run_cli("delete", "--force", str(renewed["id"]))
            self.assertTrue(first.is_socket() and second.is_socket())

    def test_invalid_or_lost_policy_route_preserves_the_live_guest(self) -> None:
        initial = self.ensure(self.request())
        live = self.store / ("eg-" + secrets.token_hex(8))
        alias = self.store / ("eg-" + secrets.token_hex(8))
        token = secrets.token_hex(24)
        alias.symlink_to(live)
        request = self.policy_request(live, token)
        shared = self.store / "shared"
        shared.mkdir()
        shared.chmod(0o755)
        with socket.socket(socket.AF_UNIX) as exposed:
            exposed.bind(str(shared / live.name))
            exposed.listen()
            self.run_cli("ensure", request=self.policy_request(shared / live.name, token), status=2)
        with socket.socket(socket.AF_UNIX) as listener:
            listener.bind(str(live))
            self.run_cli("ensure", request=request, status=2)
            listener.listen()
            self.run_cli("ensure", request=self.policy_request(alias, token), status=2)
            lost = self.store / "drop-route"
            lost.touch()
            self.run_cli("ensure", request=request, status=2)
            lost.unlink()
            self.assertFalse(list(self.store.rglob("preparing")))
        # The path is still a socket after the listener closes.
        self.assertTrue(live.is_socket())
        self.run_cli("ensure", request=request, status=2)
        self.assertEqual(initial["generation"], self.ensure(self.request())["generation"])
        with socket.socket(socket.AF_UNIX) as replacement:
            live.unlink()
            replacement.bind(str(live))
            replacement.listen()
            online = self.ensure(request)
            self.assertNotEqual(initial["generation"], online["generation"])
            closed = self.ensure(self.request())
            self.assertFalse(os.path.lexists(str(online["vsock"]) + "_1022"))
            self.assertFalse(os.path.lexists(str(closed["vsock"]) + "_1022"))
            self.assertTrue(live.is_socket())

    def tap_request(self, workspace: str = _WORKSPACE) -> dict[str, object]:
        config = self.store / "networks" / workspace / "alice.toml"
        config.parent.mkdir(parents=True, exist_ok=True)
        config.write_text('tap="tap0"\naddress="192.0.2.2/30"\ngateway="192.0.2.1"\n')
        return {**self.request(workspace=workspace, network="inherit"), "dns": "192.0.2.1"}

    def prepare_tap(self) -> tuple[Path, dict[str, str]]:
        interface = self.store / "net" / "tap0"
        interface.mkdir(parents=True)
        # Administratively up, no carrier until the VMM attaches.
        ready = {"ifindex": "19", "tun_flags": "0x1002", "flags": "0x1",
                 "owner": str(os.geteuid()), "group": str(os.getegid())}
        for key, value in ready.items():
            (interface / key).write_text(value)
        return interface, ready

    def test_tap_is_exclusive_across_workspaces_until_the_vmm_exits(self) -> None:
        self.prepare_tap()
        workspaces = (_WORKSPACE, "b" * 32)
        requests = {ws: self.tap_request(ws) for ws in workspaces}
        peers = {ws: self.ensure(self.request(workspace=ws)) for ws in workspaces}
        disks = {ws: self.store / "volumes" / ws / "alice.ext4" for ws in workspaces}
        initial = {ws: disk.stat() for ws, disk in disks.items()}
        with ThreadPoolExecutor(max_workers=2) as pool:
            pending = {ws: pool.submit(self.invoke_cli, "ensure", request=req)
                       for ws, req in requests.items()}
            results = {ws: job.result() for ws, job in pending.items()}
        winner, other = sorted(workspaces, key=lambda ws: results[ws].returncode)
        self.assertEqual((0, 2), (results[winner].returncode, results[other].returncode))
        first = cast(dict[str, object], json.loads(results[winner].stdout)[0])
        self.assertNotEqual(peers[winner]["generation"], first["generation"])
        # Both launchers have exited. Only the child can still hold the TAP.
        original, competing = requests[winner], requests[other]
        closed, peer = self.request(workspace=other), peers[other]
        disk, before = disks[other], initial[other]
        self.run_cli("ensure", request=competing, status=2)
        self.assertEqual(peer["generation"], self.ensure(closed)["generation"])
        self.assertEqual(first["generation"], self.ensure(original)["generation"])
        self.assertTrue(os.path.samestat(before, disk.stat()))
        # The original volume may hand over its lock through a live replacement.
        replaced = self.ensure({**original, "vcpu_count": 2})
        self.assertNotEqual(first["generation"], replaced["generation"])
        self.run_cli("ensure", request=competing, status=2)
        self.run_cli("stop", "--workspace", winner, str(replaced["id"]),
                     "--generation", str(replaced["generation"]))
        next_peer = self.ensure(competing)
        self.assertNotEqual(peer["generation"], next_peer["generation"])
        self.assertTrue(os.path.samestat(before, disk.stat()))
        self.run_cli("ensure", request=original, status=2)
        self.exit_vmm(other, next_peer)
        # No stop or cleanup command retired the crashed guest's claim.
        self.assertTrue(self.ensure(original)["fresh"])

    def test_unavailable_or_replaced_tap_preserves_the_running_guest(self) -> None:
        current = self.ensure(self.request())
        disk = self.disk.stat()
        request = self.tap_request()
        interface, ready = self.prepare_tap()

        def refused() -> None:
            self.run_cli("ensure", request=request, status=2)
            self.assertEqual(current["generation"], self.ensure(self.request())["generation"])
            self.assertTrue(os.path.samestat(disk, self.disk.stat()))

        foreign_group = max(os.getegid(), *os.getgroups(), 0) + 1
        for key, invalid in (("flags", "0"), ("tun_flags", "0x1"), ("tun_flags", "0x102"),
                             ("owner", "0"), ("group", str(foreign_group))):
            with self.subTest(field=key, value=invalid):
                (interface / key).write_text(invalid)
                refused()
                (interface / key).write_text(ready[key])
        swap = self.store / "swap-tap"
        swap.touch()
        refused()
        swap.unlink()
        self.assertFalse(list(self.store.rglob("preparing")))
        # Linux reports -1 for each unassigned UID or GID.
        (interface / "owner").write_text("-1")
        (interface / "group").write_text("-1")
        connected = self.ensure(request)
        self.assertNotEqual(current["generation"], connected["generation"])
        self.assertEqual(connected["generation"], self.ensure(request)["generation"])
        (interface / "ifindex").write_text("21")
        self.assertNotEqual(connected["generation"], self.ensure(request)["generation"])
        self.assertTrue(os.path.samestat(disk, self.disk.stat()))

    def test_concurrent_start_and_scoped_replacement(self) -> None:
        with ThreadPoolExecutor(max_workers=2) as pool:
            a, b = pool.map(self.ensure, [self.request(), self.request()])
        self.assertEqual(a["generation"], b["generation"])
        self.assertEqual({True, False}, {a["fresh"], b["fresh"]})
        vsock = Path(str(a["vsock"]))
        self.assertTrue(vsock.is_socket())
        self.assertFalse((vsock.parent / "provision.ext4").exists())
        self.assertTrue(self.run_cli("logs", "--tail", "1", _GUEST))
        self.run_cli("ensure", request={**self.request(), "work_size": "17m"}, status=2)
        self.assertEqual(a["generation"], self.ensure(self.request())["generation"])
        marker = self.disk.stat().st_ino
        self.run_cli("stop", "--workspace", _WORKSPACE, _GUEST)
        row = json.loads(self.run_cli("inspect", _GUEST))[0]
        self.assertEqual("stopped", row["status"]["state"])
        new = self.ensure(self.request())
        self.assertNotEqual(new["vsock"], a["vsock"])
        self.run_cli("delete", "--force", _GUEST, "--generation", str(a["generation"]), status=2)
        self.assertEqual(new["generation"], self.ensure(self.request())["generation"])
        self.run_cli("delete", "--force", _GUEST, "--generation", str(new["generation"]))
        self.assertEqual(marker, self.disk.stat().st_ino)
        self.assertEqual([], json.loads(self.run_cli("list")))

    def test_replace_only_the_unresponsive_generation(self) -> None:
        first = self.ensure(self.request())
        disk = self.disk.stat().st_ino
        retry = ("ensure", "--replace-generation", str(first["generation"]))
        # Failed preparation must leave the original guest available for recovery.
        failure = self.store / "reject-format"
        failure.touch()
        self.run_cli(*retry, request=self.request(), status=2)
        self.assertEqual(first["generation"], self.ensure(self.request())["generation"])
        failure.unlink()
        second = json.loads(self.run_cli(*retry, request=self.request()))[0]
        self.assertTrue(second["fresh"])
        self.assertNotEqual(first["vsock"], second["vsock"])
        self.assertEqual(disk, self.disk.stat().st_ino)
        self.run_cli(*retry, request=self.request(), status=2)
        self.assertEqual(second["generation"], self.ensure(self.request())["generation"])
        self.run_cli("delete", "--force", _GUEST)
        self.run_cli(*retry, request=self.request(), status=2)
        self.assertEqual([], json.loads(self.run_cli("list")))

    def test_a_planned_stop_saves_the_work_disk_first(self) -> None:
        first = self.ensure(self.request())
        self.run_cli("delete", "--force", _GUEST)
        self.assertEqual([first["generation"]], (self.store / "saves").read_text().split())
        # A failed save is told, and the VM still goes away.
        (self.store / "unsaved").write_text("syncfs: No space left on device")
        self.ensure(self.request())
        stopped = self.invoke_cli("delete", "--force", _GUEST)
        self.assertEqual(0, stopped.returncode)
        self.assertIn("syncfs: No space left on device", stopped.stderr)
        self.assertEqual([], json.loads(self.run_cli("list")))

    def test_one_keeper_is_independent_of_unreadable_neighbors(self) -> None:
        current = self.ensure(self.request())
        self.assertTrue(current["owner_alive"])
        neighbor = self.store / "guests" / _WORKSPACE / ("f" * 64)
        neighbor.mkdir(mode=0o700)
        record = next((neighbor.parent).glob("*/guest.json"))
        (neighbor / record.name).write_text("broken record")
        args = ("--workspace", _WORKSPACE, "--keeper", "alice")
        self.run_cli("list", "--keeper", "alice", status=2)
        self.run_cli("list", "--workspace", _WORKSPACE, status=2)
        observed = json.loads(self.run_cli("list", *args))
        self.assertEqual(current["generation"], observed[0]["generation"])
        self.run_cli("delete", "--force", *args, "--generation", str(current["generation"]), _GUEST)
        self.assertEqual([], json.loads(self.run_cli("list", *args)))
        self.assertTrue((neighbor / record.name).is_file())

    def test_stop_remove_and_reboot_while_another_guest_is_locked_and_unavailable(self) -> None:
        with subprocess.Popen([sys.executable, "-I", "-c", "import sys; sys.stdin.read()"],
                              stdin=subprocess.PIPE) as other:
            neighbor = self.ensure(self.request(keeper="bob", owner=other.pid))
            alice = self.ensure(self.request(owner=other.pid))
            other.communicate(timeout=5)
        records = self.store / "guests" / _WORKSPACE
        bad_slot = records / ("d" * 64)
        bad_slot.mkdir(mode=0o700)
        (bad_slot / "guest.json").write_bytes(b"unreadable")
        blocked, = (path.parent for path in records.glob("*/guest.json") if path.parent != bad_slot
                    and json.loads(path.read_bytes())["generation"] == neighbor["generation"])
        # Keep the second VM alive but with no reachable API.
        api = Path(str(neighbor["vsock"])).parent / "api"
        offline = api.rename(api.with_name("offline"))
        fd = os.open(blocked, os.O_DIRECTORY | os.O_RDONLY)
        try:
            fcntl.flock(fd, fcntl.LOCK_EX)
            candidates = json.loads(self.run_cli("orphans", "--workspace", _WORKSPACE))
            self.assertCountEqual(candidates, [
                {"unreadable_slot": bad_slot.name},
                {"keeper": "alice", "generation": alice["generation"]},
                {"keeper": "bob", "generation": neighbor["generation"]},
            ])
            scope = ("--workspace", _WORKSPACE, "--keeper", "alice")
            self.run_cli("delete", "--force", *scope, "--generation", str(alice["generation"]),
                         "--owner-pid", str(os.getpid()), _GUEST)
            self.assertEqual([], json.loads(self.run_cli("list", *scope)))
            self.assertTrue(self.disk.is_file())
            new = self.ensure(self.request())
            self.assertNotEqual(alice["generation"], new["generation"])
            self.run_cli("delete", "--force", *scope, "--generation", str(new["generation"]), _GUEST)
            self.run_cli("volume", "delete", *scope)
            self.assertFalse(self.disk.exists())
        finally:
            os.close(fd)
            offline.rename(api)

    def test_inspect_does_not_wait_for_another_keepers_disk(self) -> None:
        current = self.ensure(self.request())
        pending = self.store / "guests" / _WORKSPACE / ("0" * 64)
        pending.mkdir(mode=0o700)
        fd = os.open(pending, os.O_DIRECTORY | os.O_RDONLY)
        try:
            fcntl.flock(fd, fcntl.LOCK_EX)
            observed = json.loads(self.run_cli("inspect", _GUEST))[0]
            self.assertEqual(current["generation"], observed["generation"])
            listed, = json.loads(self.run_cli("list", "--workspace", _WORKSPACE))
            self.assertEqual(current["generation"], listed["generation"])
        finally:
            os.close(fd)

    def test_list_observes_publication_and_removal_under_the_slot_lock(self) -> None:
        current = self.ensure(self.request())
        record, = self.store.glob("guests/*/*/guest.json")
        ready = record.with_name("prepared")
        booting: dict[str, object] = json.loads(record.read_bytes())
        booting["child"] = None

        def read_during(publish: Callable[[], object], *args: str, status: int = 0) -> str:
            # Hold the real writer lock until the CLI attempts its shared
            # lock. Signal just before flock so no sleep or race is needed.
            reader, writer = socket.socketpair()
            with reader, writer:
                reader.settimeout(8)
                signal = f"""
import fcntl, os
flock = fcntl.flock
def notified(fd, mode):
    if mode == fcntl.LOCK_SH:
        os.write({writer.fileno()}, b"r")
    return flock(fd, mode)
fcntl.flock = notified
"""
                fd = os.open(record.parent, os.O_DIRECTORY | os.O_RDONLY)
                try:
                    fcntl.flock(fd, fcntl.LOCK_EX)
                    with subprocess.Popen(
                        [sys.executable, "-I", "-c", signal + _RUN, str(self.archive), str(self.store),
                         str(Path(__file__).resolve()), *args],
                        pass_fds=(writer.fileno(),), stdout=subprocess.PIPE, stderr=subprocess.PIPE, text=True,
                    ) as child:
                        try:
                            self.assertEqual(reader.recv(1), b"r")
                            publish()
                        finally:
                            fcntl.flock(fd, fcntl.LOCK_UN)
                        out, err = child.communicate(timeout=10)
                        self.assertEqual(child.returncode, status, (out, err))
                        return out
                finally:
                    os.close(fd)

        def begin_launch() -> None:
            record.rename(ready)
            record.write_text(json.dumps(booting))
            record.chmod(0o600)

        begin_launch()
        out = read_during(lambda: ready.replace(record), "list", "--workspace", _WORKSPACE)
        row, = json.loads(out)
        self.assertEqual(row["generation"], current["generation"])
        self.assertEqual(row["status"]["state"], "running")

        # A named inspection must still reject a changed selection.
        begin_launch()
        read_during(lambda: ready.replace(record), "inspect", _GUEST, status=2)

        self.run_cli("stop", _GUEST, "--generation", str(current["generation"]))
        removed = read_during(record.unlink, "list", "--workspace", _WORKSPACE, "--keeper", "alice")
        self.assertEqual(json.loads(removed), [])
        self.assertTrue(self.disk.is_file())

    def exit_vmm(self, workspace: str, guest: dict[str, object]) -> None:
        record, = (self.store / "guests" / workspace).glob("*/guest.json")
        child = os.pidfd_open(json.loads(record.read_text())["child"]["pid"])
        try:
            poller = select.poll()
            poller.register(child, select.POLLIN)
            (Path(str(guest["vsock"])).parent / "exit-vmm").touch()
            self.assertTrue(poller.poll(5000))
        finally:
            os.close(child)

    def test_crashed_guest_loses_its_socket_but_keeps_the_disk(self) -> None:
        old = self.ensure(self.request())
        before = self.disk.stat().st_ino
        self.exit_vmm(_WORKSPACE, old)
        stopped = json.loads(self.run_cli("inspect", _GUEST))[0]
        self.assertEqual("stopped", stopped["status"]["state"])
        replacement = self.ensure(self.request())
        self.assertNotEqual(old["vsock"], replacement["vsock"])
        self.assertEqual(before, self.disk.stat().st_ino)

    def launched(self) -> int | None:
        for record in self.store.glob("guests/*/*/guest.json"):
            child = json.loads(record.read_text())["child"]
            if child is not None:
                return child["pid"]
        return None

    @contextmanager
    def launcher(self, *args: str, request: dict[str, object] | None = None) -> Iterator[subprocess.Popen[str]]:
        with subprocess.Popen(
            [sys.executable, "-I", "-c", _RUN, str(self.archive), str(self.store),
             str(Path(__file__).resolve()), *args],
            stdin=subprocess.PIPE, stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL, text=True,
        ) as launcher:
            assert launcher.stdin is not None
            launcher.stdin.write("" if request is None else json.dumps(request))
            launcher.stdin.close()
            yield launcher

    def give_up(self, *args: str, reached: Callable[[], bool], request: dict[str, object] | None = None) -> None:
        """End a launcher once it has got to [reached]. Its VM must have ended with it."""
        with self.launcher(*args, request=request) as launcher:
            until = time.monotonic() + 10
            while not reached() and time.monotonic() < until:
                time.sleep(0.02)
            pid = self.launched()
            assert pid is not None
            vmm = os.pidfd_open(pid)
            try:
                launcher.terminate()
                launcher.wait(timeout=15)
                poller = select.poll()
                poller.register(vmm, select.POLLIN)
                self.assertTrue(poller.poll(0))
            finally:
                os.close(vmm)

    def states(self) -> dict[object, object]:
        status = subprocess.run([sys.executable, "-I", "-c", _STATUS, str(self.archive), str(self.store)],
                                capture_output=True, text=True, timeout=20, check=True)
        return {row["keeper"]: row["state"] for row in cast(list[dict[str, object]], json.loads(status.stdout))}

    def test_a_vm_that_is_starting_hides_no_vm_from_the_status(self) -> None:
        self.ensure(self.request(keeper="bob"))
        self.assertEqual({"bob": "running"}, self.states())
        hold = self.store / "hold-api"
        hold.touch()
        both = {"alice": "running", "bob": "running"}
        with self.launcher("ensure", request=self.request()) as launcher:
            try:
                until = time.monotonic() + 10
                while (seen := self.states()) != both and time.monotonic() < until:
                    time.sleep(0.02)
                starting = launcher.poll() is None
            finally:
                # Leaving this block waits for the launcher, which waits for this.
                hold.unlink()
            self.assertEqual(0, launcher.wait(timeout=15))
        self.assertTrue(starting)
        self.assertEqual(both, seen)

    def test_giving_up_on_a_launch_ends_the_vm_that_had_not_come_up(self) -> None:
        hold = self.store / "hold-api"
        hold.touch()
        self.give_up("ensure", request=self.request(), reached=lambda: self.launched() is not None)
        hold.unlink()
        self.assertTrue(self.ensure(self.request())["fresh"])

    def test_giving_up_on_a_delete_ends_a_vm_that_never_says_it_saved(self) -> None:
        self.ensure(self.request())
        (self.store / "mute").touch()
        self.give_up("delete", "--force", _GUEST, reached=(self.store / "asked").exists)
        self.run_cli("delete", "--force", _GUEST)
        self.assertTrue(self.ensure(self.request())["fresh"])

    def test_a_vm_whose_agent_says_nothing_is_replaced_and_removed_in_the_time_given(self) -> None:
        silent, asked = self.store / "silent", self.store / "asked"
        first = self.ensure(self.request())
        silent.touch()
        # Its caller has just waited for it in vain.
        second = json.loads(self.run_cli(
            "ensure", "--replace-generation", str(first["generation"]), "--save-within-sec", "0",
            request=self.request()))[0]
        self.assertTrue(second["fresh"])
        self.assertFalse(asked.exists())
        # A caller that does not know finds out within its limit.
        ended = self.invoke_cli("delete", "--force", _GUEST, "--save-within-sec", "0.5")
        self.assertEqual(0, ended.returncode)
        self.assertIn("work disk was not saved", ended.stderr)
        self.assertTrue(asked.exists())
        self.assertEqual([], json.loads(self.run_cli("list")))
        silent.unlink()
        self.assertTrue(self.ensure(self.request())["fresh"])
        self.run_cli("delete", "--force", _GUEST, "--save-within-sec", "nan", status=2)

    def test_unreadable_identity_or_missing_volume_cannot_replace_a_guest(self) -> None:
        a = self.ensure(self.request())
        run = Path(str(a["vsock"])).parent
        (run / "wrong-id").touch()
        self.run_cli("delete", "--force", _GUEST, status=2)
        self.run_cli("ensure", request=self.request(), status=2)
        (run / "wrong-id").unlink()
        saved = self.disk.rename(self.store / "saved")
        self.run_cli("ensure", request=self.request(), status=2)
        saved.rename(self.disk)
        self.assertEqual(a["generation"], self.ensure(self.request())["generation"])

    def test_owners_and_workspaces(self) -> None:
        with subprocess.Popen([sys.executable, "-I", "-c", "import sys; sys.stdin.read()"],
                              stdin=subprocess.PIPE) as other:
            first = self.ensure(self.request(owner=other.pid))
            self.run_cli("ensure", request=self.request(), status=2)
            other.communicate(timeout=5)
        current = self.ensure(self.request())
        self.assertNotEqual(current["generation"], first["generation"])
        second = self.ensure(self.request(workspace="b" * 32))
        self.run_cli("delete", "--force", _GUEST, status=2)
        self.run_cli("delete", "--force", "--workspace", _WORKSPACE, _GUEST)
        remaining = json.loads(self.run_cli("list"))
        self.assertEqual([second["generation"]], [row["generation"] for row in remaining])

    def test_disk_lock_outlives_the_launch_command_and_guards_a_lost_record(self) -> None:
        first = self.ensure(self.request())
        record, = self.store.glob("guests/*/*/guest.json")
        lost = record.rename(self.store / "lost")
        self.run_cli("ensure", request=self.request(), status=2)
        self.run_cli("volume", "delete", "--workspace", _WORKSPACE, "--keeper", "alice", status=2)
        lost.rename(record)
        self.assertEqual(first["generation"], self.ensure(self.request())["generation"])

    def test_only_the_owner_or_its_successor_can_remove_a_guest(self) -> None:
        with subprocess.Popen([sys.executable, "-I", "-c", "import sys; sys.stdin.read()"],
                              stdin=subprocess.PIPE) as other:
            first = self.ensure(self.request(owner=other.pid))
            command = ("delete", "--force", _GUEST, "--workspace", _WORKSPACE,
                       "--generation", str(first["generation"]), "--owner-pid", str(os.getpid()))
            self.run_cli(*command, status=2)
            self.assertEqual(first["generation"], json.loads(self.run_cli("inspect", _GUEST))[0]["generation"])
            other.communicate(timeout=5)
        self.run_cli(*command)
        self.assertEqual([], json.loads(self.run_cli("list")))

    def test_delete_volume_requires_an_unclaimed_owned_disk(self) -> None:
        self.ensure(self.request())
        command = ("volume", "delete", "--keeper", "alice", "--workspace")
        self.run_cli(*command, _WORKSPACE, status=2)
        self.run_cli("delete", "--force", _GUEST)
        self.run_cli(*command, "b" * 32)
        self.assertTrue(self.disk.is_file())
        self.run_cli(*command, "..", status=2)
        original = self.disk.rename(self.store / "original")
        with self.disk.open("xb") as unknown:
            os.fchmod(unknown.fileno(), 0o600)
            unknown.truncate(original.stat().st_size)
        self.run_cli(*command, _WORKSPACE, status=2)
        self.assertEqual(self.disk.stat().st_size, original.stat().st_size)
        self.disk.unlink()
        original.rename(self.disk)
        self.run_cli(*command, _WORKSPACE)
        self.assertFalse(self.disk.exists())
        self.run_cli(*command, _WORKSPACE)

    def test_rejected_configuration_does_not_leave_boot_media(self) -> None:
        self.run_cli("ensure", request={**self.request(), "identity_dir": str(self.store / "private")}, status=2)
        (self.store / "reject-boot").touch()
        self.run_cli("ensure", request=self.request(), status=2)
        self.assertEqual([], json.loads(self.run_cli("list")))
        self.assertFalse(list(self.store.rglob("provision.ext4")))
        self.assertTrue(self.disk.is_file())
        (self.store / "reject-boot").unlink()
        self.assertTrue(self.ensure(self.request())["fresh"])

    def test_failed_replacement_preparation_preserves_the_running_guest(self) -> None:
        initial = self.ensure(self.request())
        changed = {**self.request(), "memory_mib": 1024}
        failure = self.store / "reject-format"
        failure.touch()
        self.run_cli("ensure", request=changed, status=2)
        current = json.loads(self.run_cli("inspect", _GUEST))[0]
        self.assertEqual(initial["generation"], current["generation"])
        self.assertEqual("running", current["status"]["state"])
        self.assertFalse(list(self.store.rglob("preparing")))
        failure.unlink()
        self.assertNotEqual(initial["generation"], self.ensure(changed)["generation"])


if __name__ == "__main__":
    if sys.argv[1:2] == ["--fake-vmm"]:
        sys.exit(_fake_vmm(sys.argv[2:]))
    unittest.main()
