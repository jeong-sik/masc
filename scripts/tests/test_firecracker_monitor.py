"""Read-only dashboard observations, including partial and untrusted worker results."""

import io
from importlib import import_module
import json
import os
from pathlib import Path
import runpy
import subprocess
import sys
import tempfile
from threading import Barrier
import unittest
from unittest.mock import Mock, patch

ROOT = Path(__file__).resolve().parents[2]
SCRIPTS = ROOT / "scripts/firecracker"
sys.path.insert(0, str(ROOT / "tools/firecracker"))
sys.path.insert(0, str(SCRIPTS))

import fc_monitor  # noqa: E402
import fc_process  # noqa: E402

monitor = import_module("workspace_monitor")

GUEST = dict(keeper="archive", id="vm-1", generation="a" * 32, state="running",
             cpus=2, memory=1024 << 20, age_sec=51, cpu_cores=0.125, rss_bytes=175 << 20)
USAGE = dict(cpu_percent=8, memory_total=3072 << 20, memory_available=2048 << 20,
             disk_total=16 << 30, disk_available=13 << 30)


def payload(*guests):
    return json.dumps(dict(**USAGE, guests=guests, logs="private host log")).encode()


class LocalInventory(unittest.TestCase):
    def setUp(self):
        self.base = Path(self.enterContext(tempfile.TemporaryDirectory())).resolve()
        home = self.base / "lima"
        self.home = home
        key = home / "_config/user"
        key.parent.mkdir(parents=True)
        key.write_bytes(b"test-only")
        key.chmod(0o600)
        self.enterContext(patch.dict(os.environ, LIMA_HOME=str(home)))
        self.machine = dict(name="a", status="Running", sshAddress="127.0.0.1", sshLocalPort=24567,
                            config=dict(user=dict(name="tester"), ssh=dict(localPort=0)),
                            cpus=2, memory=3 << 30, disk=16 << 30, LimaHome=str(home), IdentityFile=str(key))
        self.pin = self.base / ".masc/ssh/known_hosts.d/lab"
        self.pin.parent.mkdir(parents=True)
        self.pin.write_text("[127.0.0.1]:24567 ssh-ed25519 " + "A" * 68 + "\n")
        self.link = dict(endpoint="lab", port=24567, user="tester", pin=str(self.pin.relative_to(self.base)))
        self.send = self.enterContext(patch.object(monitor, "receive", return_value=payload(GUEST)))

    def observe(self, endpoints=None, machines=None, *, managed=None, seconds=10):
        return monitor.linked(self.base, endpoints if endpoints is not None else [self.link],
                              machines if machines is not None else [self.machine],
                              managed, b"fixture", within=seconds)

    def test_one_verified_observation_per_local_worker_and_no_discovery_dials(self):
        other = dict(self.machine, name="unrelated", sshLocalPort=24568)
        self.assertFalse(self.observe([]))
        self.assertFalse(self.observe(managed="a"))
        self.assertFalse(self.observe(machines=[other]))
        self.assertFalse(self.observe(machines=[dict(self.machine, sshAddress="192.0.2.12")]))
        for changes in ({"status": "Stopped"}, {"config": {"user": {"name": "another"}}},
                        {"IdentityFile": "/tmp/untrusted"}, {"LimaHome": "/tmp"}):
            self.assertNotEqual(self.observe(machines=[dict(self.machine, **changes)])[0]["state"], "running")
        self.assertEqual(self.observe(seconds=-1)[0]["state"], "unavailable")
        self.assertEqual(self.observe(machines=[self.machine, self.machine])[0]["state"], "unverified")
        self.assertEqual(self.observe(machines=[self.machine, dict(self.machine, sshLocalPort=24568)])[0]["reason"],
                         "address")
        self.send.assert_not_called()

        def verify(argv, _bundle, _deadline):
            options = {argv[i+1].split("=", 1)[0]: argv[i+1].split("=", 1)[1]
                       for i, arg in enumerate(argv) if arg == "-o"}
            self.assertEqual(Path(options["UserKnownHostsFile"]).read_bytes(), self.pin.read_bytes())
            self.assertEqual(options["StrictHostKeyChecking"], "yes")
            self.assertEqual(options["GlobalKnownHostsFile"], "none")
            self.assertEqual(options["ControlPath"], "none")
            self.assertEqual(argv[argv.index("-i") + 1], self.machine["IdentityFile"])
            self.assertEqual(argv[argv.index("-p") + 1], "24567")
            self.assertEqual(argv[-2], "tester@127.0.0.1")
            return payload(dict(GUEST, command="private", users=3, idle_left_sec=0))

        self.send.side_effect = verify
        result, = self.observe([self.link, dict(self.link, endpoint="another")], [self.machine, other])
        self.send.assert_called_once()
        self.assertEqual(result["endpoints"], ["lab", "another"])
        self.assertEqual(result["usage"], dict(**USAGE, guests=[GUEST]))

    def test_mismatched_or_unsafe_pins_never_send_a_command(self):
        for raw in ("* ssh-ed25519 ", "[127.0.0.1]:1 ssh-ed25519 ", "@cert-authority * ssh-ed25519 "):
            self.pin.write_text(raw + "A" * 68 + "\n")
            self.assertEqual(self.observe()[0]["state"], "unverified")
        elsewhere = self.base / "elsewhere"
        elsewhere.write_text("[127.0.0.1]:24567 ssh-ed25519 " + "A" * 68 + "\n")
        self.pin.unlink()
        self.pin.symlink_to(elsewhere)
        for path in (self.pin, elsewhere, self.pin.parent / "../../../elsewhere"):
            result, = self.observe([dict(self.link, pin=str(path))])
            self.assertEqual(result["state"], "unverified")
        self.send.assert_not_called()

    def test_only_the_lima_root_may_redirect_to_another_volume(self):
        link = self.base / "mounted"
        link.symlink_to(self.home, target_is_directory=True)
        with patch.dict(os.environ, LIMA_HOME=str(link)):
            row, = self.observe()
            self.assertEqual(row["usage"]["guests"], [GUEST])
            key = self.home / "_config/user"
            original = key.rename(key.with_name("other"))
            key.symlink_to(original)
            self.assertEqual(self.observe()[0]["reason"], "identity")
            self.send.assert_called_once()

    def test_independent_logins_overlap_while_aliases_still_share_one_sample(self):
        second_pin = self.pin.with_name("second")
        second_pin.write_bytes(self.pin.read_bytes().replace(b":24567 ", b":24568 "))
        second = dict(self.link, endpoint="other", port=24568, pin=str(second_pin))
        rendezvous = Barrier(2, timeout=5)

        def respond(argv, _bundle, _deadline):
            rendezvous.wait()
            if argv[argv.index("-p") + 1] == "24567":
                raise TimeoutError("sensitive path must stay local")
            return payload(GUEST)

        self.send.side_effect = respond
        a, b = self.observe([self.link, second, dict(self.link, endpoint="alias")],
                            [self.machine, dict(self.machine, name="other", sshLocalPort=24568)])
        self.assertEqual(a, dict(state="unavailable", endpoints=["lab", "alias"], reason="timeout"))
        self.assertEqual(b["usage"]["guests"], [GUEST])
        self.assertEqual(self.send.call_count, 2)

    def test_ssh_failure_and_corrupt_measurements_are_never_counted(self):
        for failure, reason in ((subprocess.CalledProcessError(255, "ssh"), "ssh"), (TimeoutError(), "timeout")):
            self.send.side_effect = failure
            self.assertEqual(self.observe(), [dict(state="unavailable", endpoints=["lab"], reason=reason)])
        self.send.side_effect = None
        for bad in (dict(GUEST, rss_bytes=True), dict(GUEST, cpu_cores=float("nan")),
                    dict(GUEST, keeper="/private"), dict(GUEST, state="leased")):
            self.send.return_value = payload(bad)
            self.assertEqual(self.observe()[0]["reason"], "sample")
        self.send.return_value = payload(GUEST, GUEST)
        self.assertEqual(self.observe()[0]["state"], "unavailable")
        self.send.return_value = payload(GUEST, dict(GUEST, generation="b" * 32))
        self.assertEqual(len(self.observe()[0]["usage"]["guests"]), 2)

    def test_managed_read_failure_does_not_erase_an_independent_worker(self):
        host = runpy.run_path(str(SCRIPTS / "workspace-host.py"))
        inspect = host["inspect_fleet"]
        with patch.dict(inspect.__globals__, supports_nested=lambda: True, monitor_bundle=lambda: b"", answer_seconds=10,
                        capture=lambda *a, **k: json.dumps(self.machine).encode()), \
                patch("shutil.which", return_value="/test/limactl"), \
                patch.dict(inspect.__globals__, inspect_worker=Mock(side_effect=ValueError)) as scope:
            view = inspect(self.base, None, "", 5555, {"local": [self.link]})
            self.assertEqual(view["state"], "unavailable")
            self.assertEqual(view["reason"], "sample")
            self.assertEqual(view["linked"][0]["usage"]["guests"], [GUEST])
            scope["inspect_worker"].reset_mock()
            view = inspect(self.base, None, "", 0, {"managed": False, "local": [self.link]})
            self.assertEqual(view["linked"][0]["name"], "a")
            scope["inspect_worker"].assert_not_called()


class Measurements(unittest.TestCase):
    def test_managed_capacity_and_history_are_independent_of_the_vm_count_and_raw_fields(self):
        source = "f" * 40 + "/clean"
        limits = dict(max_cpus=3, max_memory_mib=2048, guest_cpus=1, guest_memory_mib=512)
        capacity: dict = dict(**limits, stopping=False, reserved_cpus=2, reserved_memory_mib=1024, starting=1,
                        busy=1, idle=0, releasing=0, unconfirmed=0, queued_jobs=1, running_jobs=0, releasing_jobs=0,
                        available_cpus=0, available_memory_mib=512)
        hour = dict(at=7200, boots=2, requests=3, probes=1, wait_ms=98, busy_ms=3500, idle_ms=1100)
        history = dict(since=7000, as_of=8000, interrupted=None, hours=[hour])
        def project(*, duplicates=False, available=0, guests=None):
            entries = [hour, hour] if duplicates else [{**hour, "tool": "private"}]
            scheduler = dict(capacity={**capacity, "queued_commands": "private", "available_cpus": available},
                             history={**history, "hours": entries})
            worker = dict(**USAGE, **limits, shim_source=source, idle_sec=30, worker_hash="e" * 64,
                          guests=guests, scheduler=scheduler)
            return monitor.project(json.dumps(worker), managed=True)

        self.assertEqual(project()["scheduler"], dict(capacity=capacity, history=history))
        capacity["workspace_queue"] = dict(waiting=2, limit=4, commands=["private"])
        self.assertEqual(project()["scheduler"]["capacity"]["workspace_queue"], dict(waiting=2, limit=4))
        capacity["workspace_queue"] = dict(waiting=-1, limit=4)
        self.assertIsNone(project()["scheduler"])
        del capacity["workspace_queue"]
        self.assertIsNone(project()["guests"])
        self.assertEqual(project(duplicates=True)["scheduler"], dict(capacity=capacity, history=None))
        inconsistent = project(available=2, guests=[GUEST])  # More than one unreserved CPU.
        self.assertIsNone(inconsistent["scheduler"])
        self.assertEqual(inconsistent["guests"], [GUEST])

    def test_tickets_are_accepted_only_for_live_managed_leases_of_the_same_generation(self):
        annotate = runpy.run_path(str(SCRIPTS / "workspace-usage.py"))["annotate_activity"]
        ticket = "f" * 32
        activity = dict(users=1, idle_for_sec=None, tickets=[ticket], last_ticket=ticket)
        guests = [dict(GUEST)]
        annotate(None, guests, 30, {"b" * 32: activity})
        self.assertEqual(guests, [GUEST])
        annotate(None, guests, 30, {"a" * 32: activity})
        self.assertEqual(monitor.guest_row(guests[0], managed=False), GUEST)
        self.assertEqual(monitor.guest_row(guests[0], managed=True)["tickets"], [ticket])
        with self.assertRaises(ValueError):
            monitor.guest_row({**guests[0], "tickets": ["unexpected"]}, managed=True)

    def test_no_store_initialization_from_a_read(self):
        with tempfile.TemporaryDirectory() as temp:
            with patch("pwd.getpwuid") as user:
                user.return_value.pw_dir = temp
                self.assertEqual(fc_monitor.begin(None), [])
                self.assertEqual(list(Path(temp).iterdir()), [])

    def test_sampling_rejects_reused_pid_and_preserves_zero_vs_missing(self):
        child = fc_process.Process(42, 1234, "boot")
        start = fc_monitor.Counters(1.0, 200, 123)
        self.assertIsNone(start.cores_since(start))
        self.assertEqual(fc_monitor.Counters(1.5, 200, 456).cores_since(start), 0)
        with patch("os.sysconf", side_effect={"SC_CLK_TCK": 100, "SC_PAGE_SIZE": 4096}.__getitem__), \
                patch.object(Path, "read_bytes") as read:
            fields = [0] * 25
            fields[14], fields[15], fields[22], fields[24] = 175, 50, 1234, 100
            read.return_value = ("42 (name ) with spaces) " + " ".join(map(str, fields[3:]))).encode()
            with patch("time.monotonic", return_value=1.5):
                after = fc_monitor.Counters.read(child)
            self.assertEqual(after.rss, 409600)
            self.assertEqual(after.cores_since(start), 0.5)
            with self.assertRaises(ValueError):
                fc_monitor.Counters.read(fc_process.Process(42, 1235, "boot"))

    def test_only_matching_live_generation_can_report_borrowers_or_idle(self):
        annotate = runpy.run_path(str(SCRIPTS / "workspace-usage.py"))["annotate_activity"]
        with patch("socket.socket") as connection:
            reader = connection.return_value.__enter__.return_value.makefile.return_value
            for result, expected in (
                ({"b" * 32: {"users": 2}}, {}),
                ({"a" * 32: {"users": 2}}, {"users": 2}),
                ({"a" * 32: {"users": 0, "idle_for_sec": 15}}, {"users": 0, "idle_left_sec": 15}),
                ({"a" * 32: {"users": 0}}, {}),
                (None, {}),
            ):
                reader.__enter__.return_value = io.BytesIO(json.dumps({"ok": bool(result), "result": result}).encode())
                guests = [dict(GUEST)]
                annotate(Path("/test"), guests, 30)
                self.assertEqual(guests[0], dict(GUEST, **expected))
