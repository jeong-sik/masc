"""Exercise managed shim replacement with temporary files, never a real service."""

from contextlib import redirect_stdout
from hashlib import sha256
import io
import json
import os
from pathlib import Path
import runpy
import subprocess
import sys
import tempfile
import tomllib
from types import SimpleNamespace
import unittest
from unittest.mock import Mock, patch
from zipfile import ZipFile

SCRIPTS = Path(__file__).resolve().parents[1] / "firecracker"
OLD = "1" * 40 + "/clean"
NEW = "2" * 40 + "/clean"
PUBLIC = b"ssh-ed25519 AAAA"
IMAGE = ("workspace-image.py", "build-rootfs.sh", "masc-init")


def binary(source):
    return b"\x7fELF\x02\x01" + b"\0" * 12 + b"\xb7\0MASC_SOURCE_IDENTITY=" + source.encode() + b";"


def answer(source):
    return b"ready\n" + json.dumps({"source_identity": source}).encode() + b"\n"


class Mac(unittest.TestCase):
    def test_terminal_executes_the_pinned_forced_command_only_for_the_reviewed_vm(self):
        base = Path(self.enterContext(tempfile.TemporaryDirectory()))
        host = runpy.run_path(str(SCRIPTS / "workspace-host.py"))
        attach = host["attach_terminal"]
        files = host["WorkerFiles"](base / "worker.json", base / "key", base / "pin")
        name, generation = "masc-fc-012345678abc", "a" * 32
        guest = dict(state="running", generation=generation, keeper="pilot", users=0)
        usage = dict(worker_current=True, shim_source=NEW, guests=[guest])
        known = dict(state="running", name=name, usage=usage)
        inspect, execute = Mock(), Mock()
        with patch.dict(attach.__globals__, inspect_worker=inspect, ensure_key=Mock(), answer_seconds=30,
                        os=SimpleNamespace(execv=execute)):
            for measurement in ({**known, "name": "different"}, {**known, "state": "stopped"},
                                {**known, "usage": {**usage, "worker_current": False}},
                                {**known, "usage": {**usage, "shim_source": OLD}},
                                {**known, "usage": {**usage, "guests": None}},
                                *({**known, "usage": {**usage, "guests": [{**guest, **delta}]}} for delta in (
                                    {"keeper": "other"}, {"generation": "b" * 32}, {"terminal": True},
                                    {"state": "stopped"}))):
                inspect.return_value = measurement
                with self.assertRaises(ValueError):
                    attach(base, files, NEW, 22345, name, "pilot", generation)
            inspect.return_value = known
            with self.assertRaises(ValueError):
                attach(base, files, NEW, 22345, name, "pilot run", generation)
            execute.assert_not_called()
            attach(base, files, NEW, 22345, name, "pilot", generation)
            execute.assert_called_once()
            command = execute.call_args.args[1]
            self.assertEqual(command[-2:], ["masc-pool@127.0.0.1", f"masc-workspace pilot terminal {generation}"])
            self.assertIn("StrictHostKeyChecking=yes", command)
            self.assertIn("UserKnownHostsFile=" + str(files.pin), command)
            self.assertIn("ServerAliveInterval=15", command)
            self.assertIn("ServerAliveCountMax=3", command)
            self.assertNotIn("ServerAliveInterval=15", host["ssh_command"](files, 22345, "probe"))

    def test_the_internet_switch_reaches_only_the_recorded_worker(self):
        base = Path(self.enterContext(tempfile.TemporaryDirectory())).resolve()
        host = runpy.run_path(str(SCRIPTS / "workspace-host.py"))
        turn = host["turn_internet"]
        files = host["WorkerFiles"](base / "worker.json", base / "key", base / "pin")
        files.state.write_text(json.dumps(
            dict(base=str(base), name="masc-fc-012345678abc", port=22345, installed=True)))
        files.state.chmod(0o600)
        send = Mock()
        with patch.dict(turn.__globals__, ensure_key=Mock(), capture=send):
            with self.assertRaises(ValueError):
                turn(base, files, 22346, "on")
            send.assert_not_called()
            self.assertEqual(turn(base, files, 22345, "on"), dict(name="masc-fc-012345678abc", port=22345))
            self.assertEqual(send.call_args.args[-2:], ("masc-pool@127.0.0.1", "masc-internet on"))
            # A worker without the switch is closed already. No other failure says so.
            for code, wanted, settled in ((2, "off", True), (2, "on", False), (1, "off", False), (255, "off", False)):
                with self.subTest(code=code, wanted=wanted):
                    send.side_effect = subprocess.CalledProcessError(code, ["ssh"])
                    if settled:
                        turn(base, files, 22345, wanted)
                    else:
                        with self.assertRaises(subprocess.CalledProcessError):
                            turn(base, files, 22345, wanted)

    def test_host_requires_fresh_idle_evidence_and_a_new_service_receipt(self):
        base = Path(self.enterContext(tempfile.TemporaryDirectory()))
        root = base / "worker"
        root.mkdir()
        key = root / "id_ed25519"
        key.write_bytes(b"fixture")
        key.chmod(0o600)
        program = base / "host.pyz"
        with ZipFile(program, "w") as archive:
            archive.writestr("workspace-linux.py", "fixture")
            archive.writestr("worker.pyz", "new service")
            for part in IMAGE:
                archive.writestr(part, part)
        shim = base / ".masc/microvm/shim/masc-exec-shim"
        shim.parent.mkdir(parents=True)
        shim.write_bytes(binary(NEW))
        host = runpy.run_path(str(SCRIPTS / "workspace-host.py"))
        update = host["update_shim"]
        files = host["WorkerFiles"](root / "worker.json", key, root / "known_hosts")
        name, port = "masc-fc-012345678abc", 23451
        before = dict(name=name, state="running", local_shim=True, usage=dict(shim_source=OLD, guests=[]))
        after = {**before, "usage": dict(shim_source=NEW, guests=[])}
        busy = {**before, "usage": dict(shim_source=OLD, guests=[{"keeper": "alice"}])}
        unknown = {**before, "usage": dict(shim_source=OLD, guests=None)}
        inspect = Mock(side_effect=[busy, unknown, before, before, before, after])
        guest, send = Mock(), Mock()
        with patch.dict(update.__globals__, inspect_worker=inspect, check_guest=guest, capture=send,
                        public_key=Mock(return_value=PUBLIC), sys=SimpleNamespace(argv=[program])):
            with self.assertRaises(ValueError):
                update(base, files, NEW, 0)
            with self.assertRaises(ValueError):
                update(base, files, NEW, port)
            with self.assertRaises(ValueError):
                update(base, files, NEW, port)
            send.assert_not_called()
            with self.assertRaises(ValueError):
                update(base, files, NEW, port)
            guest.assert_not_called()
            self.assertEqual(update(base, files, NEW, port), dict(name=name, port=port))
        guest.assert_called_once_with(files, port)
        self.assertEqual(send.call_count, 2)
        with ZipFile(io.BytesIO(send.call_args.kwargs["data"])) as payload:
            self.assertEqual(set(payload.namelist()), {"key", "previous", "source", "shim", *IMAGE})
            self.assertEqual(payload.read("shim"), binary(NEW))
            self.assertEqual(payload.read("previous"), OLD.encode())
            self.assertEqual(payload.read("key"), PUBLIC)

        # The explicit package update works even if an operator already
        # changed the guest shim. A command on its own is not a service receipt.
        current = {**after, "usage": {**after["usage"], "worker_current": False, "worker_hash": "d" * 64}}
        upgraded = {**after, "usage": {**after["usage"], "worker_current": True}}
        reported = {**upgraded, "usage": {**upgraded["usage"], "scheduler": {"capacity": {}}}}
        inspect = Mock(side_effect=[current, upgraded, current, reported])
        guest.reset_mock()
        with patch.dict(update.__globals__, inspect_worker=inspect, check_guest=guest, capture=send,
                        public_key=Mock(return_value=PUBLIC), sys=SimpleNamespace(argv=[program])):
            with self.assertRaises(ValueError):
                update(base, files, NEW, port, worker=True)
            guest.assert_not_called()
            self.assertEqual(update(base, files, NEW, port, worker=True), dict(name=name, port=port))
        self.assertIn("--update-worker", send.call_args.args)
        with ZipFile(io.BytesIO(send.call_args.kwargs["data"])) as payload:
            self.assertEqual(payload.read("worker.pyz"), b"new service")
            self.assertEqual(payload.read("previous_worker"), b"d" * 64)
        guest.assert_called_once_with(files, port)

        # A non-zero exit may carry proof of restoration. Do not infer
        # it from an unchanged sample, a timeout, or a different worker.
        marker = b"masc-pool-previous-service-ready-v1\n"
        missing_report = current
        current = {**current, "usage": {**current["usage"], "scheduler": {"capacity": {}}}}
        for error, observed, restored in (
            (subprocess.CalledProcessError(1, "shell", output=marker), current, True),
            (subprocess.CalledProcessError(1, "shell", output=marker), missing_report, False),
            (subprocess.CalledProcessError(1, "shell", output=marker), {**current, "name": "different"}, False),
            (subprocess.CalledProcessError(1, "shell", output=marker), upgraded, False),
            (subprocess.CalledProcessError(1, "shell", output=b""), current, False),
            (subprocess.TimeoutExpired("shell", 240, output=marker), current, False),
        ):
            event = Mock()
            with self.subTest(error=error, observed=observed), patch.dict(
                update.__globals__, inspect_worker=Mock(side_effect=[current, observed]), check_guest=guest,
                capture=Mock(side_effect=error), report=event,
                public_key=Mock(return_value=PUBLIC), sys=SimpleNamespace(argv=[program]),
            ):
                with self.assertRaises(type(error)):
                    update(base, files, NEW, port, worker=True)
                self.assertEqual(event.call_args.args[0], "restored" if restored else "updating")
        guest.assert_called_once_with(files, port)


class Linux(unittest.TestCase):
    def setUp(self):
        self.root = Path(self.enterContext(tempfile.TemporaryDirectory()))
        self.home = self.root / "home"
        self.home.mkdir()
        self.original = self.home / "masc-exec-shim"
        self.original.write_bytes(binary(OLD))
        self.state = self.home / "state"
        self.unit = self.root / "masc-pool.service"
        self.config = self.root / "compute.toml"
        self.owner = self.root / "owner"
        self.owner.write_bytes(PUBLIC)
        self.before = f"""worker_id = "masc-workspace"
keepers = []
state_dir = "{self.state}"
shim_path = "{self.original}"
shim_source = "{OLD}"
max_cpus = 2
max_memory_mib = 1024
[profiles.offline]
image = "masc-workspace:arm64-{"0" * 64}"
cpus = 1
memory_mib = 512
[workspace_pool]
profile = "offline"
idle_sec = 30
""".encode()
        self.config.write_bytes(self.before)
        self.contents = dict(source=NEW.encode(), previous=OLD.encode(), key=PUBLIC, shim=binary(NEW),
                             **{part: part.encode() for part in IMAGE})
        self.bundle = Mock()
        self.bundle.read.side_effect = self.contents.__getitem__
        linux = runpy.run_path(str(SCRIPTS / "workspace-linux.py"))
        self.update = linux["update_shim"]
        self.fit = linux["fit"]
        self.close_resized = linux["close_resized"]
        self.open_service = linux["open_service"]
        self.owned_account = linux["owned_account"]
        account = SimpleNamespace(pw_uid=os.getuid() or 65534, pw_gid=os.getgid() or 65534, pw_dir=str(self.home))
        self.drain = Mock()
        self.started = []
        self.inventory = Mock(return_value=b"[]")
        self.ready = Mock()
        self.probe = Mock(return_value=answer(NEW))
        self.operator = Mock(return_value=json.dumps({"ok": True, "result": {"capacity": {}}}).encode())
        self.service_state = Mock(return_value=("failed", 0))
        self.elapsed = 0.0
        # What the worker's image store holds, by the name an image was built under.
        self.images = {}

        def build_image(argv, **kwargs):
            self.assertIs(kwargs["stdout"], sys.stderr)
            self.assertEqual(argv[-3:-1], [self.root / "workspace-image.py", "--image-only"])
            self.images.setdefault(argv[-1], [(self.root / part).read_bytes() for part in IMAGE])

        self.build_image = Mock(side_effect=build_image)
        self.install = Mock()

        def advance(seconds):
            self.elapsed += seconds

        def worker(args, **kwargs):
            if "compute-operator" in args:
                return self.operator(args, **kwargs)
            if "workspace-pool-request" in args:
                return self.probe(args, **kwargs)
            return self.inventory(args, **kwargs)

        def service_control(_tool, operation, _unit):
            if operation == "start":
                self.started.append(self.config.read_bytes())

        self.enterContext(patch.dict(
            self.update.__globals__, ROOT=self.root, HOME=self.home, STATE=self.state, SERVICE=self.unit,
            pwd=Mock(getpwnam=Mock(return_value=account)), drain=self.drain, run=service_control,
            subprocess=Mock(check_output=worker, run=self.build_image, DEVNULL=subprocess.DEVNULL,
                            SubprocessError=subprocess.SubprocessError),
            wait_ready=self.ready, service_state=self.service_state,
            install_packages=self.install, answer_seconds=30,
            time=SimpleNamespace(monotonic=lambda: self.elapsed, sleep=advance),
        ))
        self.unit.write_bytes(linux["service_definition"]())

    def test_service_handoff_checks_the_old_package_and_recovers_both_files(self):
        package = self.root / "worker.pyz"
        package.write_bytes(b"original worker")
        self.contents["worker.pyz"] = b"new worker"
        self.contents["previous_worker"] = b"0" * 64
        with self.assertRaises(ValueError):
            self.update(self.bundle, worker=True)
        self.drain.assert_not_called()
        self.contents["previous_worker"] = sha256(package.read_bytes()).hexdigest().encode()
        self.probe.return_value = b"ready\n" + json.dumps({
            "source_identity": NEW, "capabilities": ["masc-workspace-ticket-v1"]}).encode()
        self.operator.side_effect = [b'{"ok":false}', b'{"ok":true,"result":{}}']
        receipt = io.StringIO()
        with redirect_stdout(receipt), self.assertRaises(ValueError):
            self.update(self.bundle, worker=True)
        self.assertEqual(package.read_bytes(), b"original worker")
        self.assertEqual(self.config.read_bytes(), self.before)
        self.assertEqual(receipt.getvalue(), "masc-pool-previous-service-ready-v1\n")
        requests = [json.loads(call.kwargs["input"]) for call in self.operator.call_args_list]
        self.assertEqual([r["operation"] for r in requests], ["workspace_overview", "workspace_activity"])
        self.operator.side_effect = None
        self.update(self.bundle, worker=True)
        self.assertEqual(package.read_bytes(), b"new worker")
        self.assertEqual(tomllib.loads(self.config.read_text())["shim_source"], NEW)
        self.assertEqual((self.root / "worker.previous.pyz").read_bytes(), b"original worker")
        self.assertEqual(self.operator.call_args.kwargs["user"], os.getuid() or 65534)

    def test_service_only_change_preserves_an_intervening_operator_edit(self):
        package = self.root / "worker.pyz"
        package.write_bytes(b"original")
        self.contents.update(previous=NEW.encode(), **{"worker.pyz": b"candidate",
                             "previous_worker": sha256(package.read_bytes()).hexdigest().encode()})
        aligned = self.before.replace(OLD.encode(), NEW.encode())
        self.config.write_bytes(aligned)
        self.drain.side_effect = lambda: package.write_bytes(b"operator")
        receipt = io.StringIO()
        with redirect_stdout(receipt), self.assertRaises(ValueError):
            self.update(self.bundle, worker=True)
        self.assertFalse(receipt.getvalue())
        self.assertEqual(self.config.read_bytes(), aligned)
        self.assertEqual(package.read_bytes(), b"operator")
        self.probe.assert_not_called()

    def test_a_new_service_learns_how_long_a_guest_may_take_to_answer(self):
        package = self.root / "worker.pyz"
        package.write_bytes(b"service 0")
        self.probe.return_value = b"ready\n" + json.dumps({
            "source_identity": NEW, "capabilities": ["masc-workspace-ticket-v1"]}).encode()
        for number, (seconds, whole, previous) in enumerate([(45.5, 46, OLD), (300.0, 300, NEW)], start=1):
            self.contents.update(previous=previous.encode(), **{
                "worker.pyz": f"service {number}".encode(),
                "previous_worker": sha256(package.read_bytes()).hexdigest().encode()})
            with patch.dict(self.update.__globals__, answer_seconds=seconds):
                self.update(self.bundle, worker=True)
            self.assertEqual(tomllib.loads(self.config.read_text())["answer_timeout_sec"], whole)

    def image(self):
        return tomllib.loads(self.config.read_text())["profiles"]["offline"]["image"]

    def test_an_update_leaves_an_image_that_masc_did_not_make(self):
        self.config.write_bytes(self.before.replace(b"masc-workspace:arm64-" + b"0" * 64, b"operator:v1"))
        self.update(self.bundle)
        self.assertEqual(self.image(), "operator:v1")
        self.assertEqual(tomllib.loads(self.config.read_text())["shim_source"], NEW)
        self.build_image.assert_not_called()

    def test_an_update_moves_guests_to_the_image_its_files_make(self):
        self.update(self.bundle)
        first = self.image()
        self.assertEqual(self.images, {first: [part.encode() for part in IMAGE]})
        # Another build with the same files keeps the image.
        self.contents.update(source=OLD.encode(), shim=binary(OLD), previous=NEW.encode())
        self.probe.return_value = answer(OLD)
        self.update(self.bundle)
        self.assertEqual(self.image(), first)
        # One that adds a program does not, and a guest that does not start
        # in the new image brings the service back to the one before.
        self.contents.update(source=NEW.encode(), shim=binary(NEW), previous=OLD.encode(),
                             **{"workspace-image.py": b"one more program"})
        settled = self.config.read_bytes()
        with redirect_stdout(io.StringIO()), self.assertRaises(ValueError):
            self.update(self.bundle)
        self.assertEqual(self.config.read_bytes(), settled)
        self.assertEqual(self.started[-1], settled)
        self.probe.return_value = answer(NEW)
        self.update(self.bundle)
        self.assertNotEqual(self.image(), first)
        self.assertEqual(self.images[self.image()][0], b"one more program")

    def test_an_update_installs_what_builds_the_image_before_it_touches_the_service(self):
        self.install.side_effect = subprocess.CalledProcessError(100, "apt-get")
        with self.assertRaises(subprocess.CalledProcessError):
            self.update(self.bundle)
        self.build_image.assert_not_called()
        self.drain.assert_not_called()
        self.assertEqual(self.config.read_bytes(), self.before)
        self.install.side_effect = lambda: self.build_image.assert_not_called()
        self.update(self.bundle)
        self.build_image.assert_called_once()

    def test_an_image_that_does_not_build_leaves_the_service_running(self):
        self.build_image.side_effect = subprocess.CalledProcessError(1, "workspace-image.py")
        with self.assertRaises(subprocess.CalledProcessError):
            self.update(self.bundle)
        self.drain.assert_not_called()
        self.assertEqual(self.config.read_bytes(), self.before)

    def test_updates_only_the_guest_fields_and_retains_the_previous_slot(self):
        before = tomllib.loads(self.before.decode())
        self.update(self.bundle)
        updated = tomllib.loads(self.config.read_text())
        next_path = Path(updated["shim_path"])
        self.assertNotEqual(next_path, self.original)
        before["profiles"]["offline"]["image"] = self.image()
        self.assertEqual(updated, {**before, "shim_path": str(next_path), "shim_source": NEW})
        self.assertEqual(next_path.read_bytes(), binary(NEW))
        self.assertEqual(self.original.read_bytes(), binary(OLD))
        self.assertEqual((self.root / "compute.previous.toml").read_bytes(), self.before)
        self.contents.update(source=OLD.encode(), shim=binary(OLD), previous=NEW.encode())
        self.probe.return_value = answer(OLD)
        self.update(self.bundle)
        self.assertEqual(next_path.read_bytes(), binary(NEW))
        self.assertEqual(Path(tomllib.loads(self.config.read_text())["shim_path"]).read_bytes(), binary(OLD))
        self.assertEqual(len(self.started), 2)

    def test_guests_split_what_the_worker_has_beyond_linux(self):
        account = self.owned_account(PUBLIC.decode())
        self.inventory.return_value = json.dumps([{"id": "work-in-progress"}]).encode()
        for change in (lambda: self.fit(account, 4096, keep=False), lambda: self.close_resized(account, 4096)):
            with self.assertRaises(ValueError):
                change()
        self.assertEqual(self.config.read_bytes(), self.before)
        self.drain.assert_not_called()

        self.inventory.return_value = b"[]"
        original = tomllib.loads(self.before.decode())
        self.fit(account, 4096, keep=False)
        wanted = {**original, "max_memory_mib": 3072,
                  "profiles": {"offline": {**original["profiles"]["offline"], "memory_mib": 1536}}}
        self.assertEqual(tomllib.loads(self.config.read_text()), wanted)
        self.assertEqual(self.started, [self.config.read_bytes()])
        self.fit(account, 4096, keep=False)
        self.drain.assert_called_once()

        # Four guests of one CPU each get a quarter.
        self.config.write_bytes(self.config.read_bytes().replace(b"max_cpus = 2", b"max_cpus = 4"))
        self.fit(account, 4096, keep=False)
        self.assertEqual(tomllib.loads(self.config.read_text())["profiles"]["offline"]["memory_mib"], 768)
        with self.assertRaises(ValueError):
            self.fit(account, 1024, keep=False)

    def test_a_resize_that_stopped_halfway_is_finished_or_undone_by_the_next_check(self):
        account = self.owned_account(PUBLIC.decode())
        # The service closed for 4 GiB, and then the worker did not turn off.
        self.close_resized(account, 4096)
        self.assertEqual(self.started, [])
        self.open_service()
        self.fit(account, 4096, keep=False)
        self.assertEqual(self.started, [self.config.read_bytes()])
        self.drain.assert_called_once()

        # The setting is gone and the worker still has 3 GiB: two guests of
        # 1.5 GiB would leave Linux nothing.
        self.fit(account, 3072, keep=True)
        self.assertEqual(tomllib.loads(self.config.read_text())["max_memory_mib"], 2048)
        self.assertEqual(self.started[-1], self.config.read_bytes())

        # A split the worker can hold is the operator's, whatever it is.
        self.config.write_bytes(self.before)
        self.fit(account, 3072, keep=True)
        self.assertEqual(self.config.read_bytes(), self.before)

    def test_owner_unit_source_and_late_guest_must_all_agree_before_drain(self):
        self.owner.write_bytes(b"ssh-ed25519 OTHER")
        with self.assertRaises(ValueError):
            self.update(self.bundle)
        self.owner.write_bytes(PUBLIC)
        self.contents["previous"] = ("3" * 40 + "/clean").encode()
        with self.assertRaises(ValueError):
            self.update(self.bundle)
        self.contents["previous"] = OLD.encode()
        self.contents["shim"] = binary(OLD)
        with self.assertRaises(ValueError):
            self.update(self.bundle)
        self.contents["shim"] = binary(NEW)
        self.inventory.return_value = json.dumps([{"id": "work-in-progress"}]).encode()
        with self.assertRaises(ValueError):
            self.update(self.bundle)
        self.inventory.assert_called_once()
        self.inventory.return_value = b"[]"
        self.unit.write_bytes(b"custom service")
        with self.assertRaises(ValueError):
            self.update(self.bundle)
        self.drain.assert_not_called()
        self.assertEqual(self.config.read_bytes(), self.before)
        self.assertEqual(self.started, [])

    def test_failed_start_restores_the_prior_configuration_and_reports_failure(self):
        self.ready.side_effect = [TimeoutError("no service socket"), None]
        with self.assertRaises(TimeoutError):
            self.update(self.bundle)
        self.assertEqual(self.started[-1], self.before)
        self.assertEqual(self.config.read_bytes(), self.before)
        self.assertEqual(self.original.read_bytes(), binary(OLD))
        self.assertEqual(len(self.started), 2)

    def test_restored_files_alone_do_not_confirm_a_restart(self):
        self.ready.side_effect = TimeoutError("service socket missing")
        receipt = io.StringIO()
        with redirect_stdout(receipt), self.assertRaises(TimeoutError):
            self.update(self.bundle)
        self.assertEqual(self.config.read_bytes(), self.before)
        self.assertFalse(receipt.getvalue())

    def test_a_service_that_stopped_is_not_waited_for(self):
        wait = runpy.run_path(str(SCRIPTS / "workspace-linux.py"))["wait_ready"]
        with patch.dict(wait.__globals__, STATE=self.state, answer_seconds=3600, service_state=self.service_state):
            for state in ("failed", "inactive"):
                self.service_state.return_value = state, 0
                with self.subTest(state=state), self.assertRaisesRegex(ValueError, "service stopped"):
                    wait()

    def test_a_stale_pool_socket_cannot_confirm_a_restore(self):
        self.ready.side_effect = [TimeoutError("new service failed"), None]
        self.operator.side_effect = subprocess.CalledProcessError(1, "compute-operator")
        receipt = io.StringIO()
        with redirect_stdout(receipt), self.assertRaises(TimeoutError):
            self.update(self.bundle)
        self.assertEqual(self.elapsed, self.ready.call_args.kwargs["deadline"])
        self.assertEqual(self.config.read_bytes(), self.before)
        self.assertEqual(self.started[-1], self.before)
        self.assertFalse(receipt.getvalue())
        self.probe.assert_not_called()

    def test_a_delayed_operator_can_confirm_the_restored_service_without_replaying_the_update(self):
        self.ready.side_effect = [TimeoutError("new service failed"), None]
        self.operator.side_effect = [
            subprocess.CalledProcessError(1, "compute-operator"),
            subprocess.TimeoutExpired("compute-operator", 10),
            b'{"ok":true,"result":{}}',
        ]
        receipt = io.StringIO()
        with redirect_stdout(receipt), self.assertRaisesRegex(TimeoutError, "new service failed"):
            self.update(self.bundle)
        self.assertEqual(receipt.getvalue(), "masc-pool-previous-service-ready-v1\n")
        self.assertLess(self.elapsed, self.ready.call_args.kwargs["deadline"])
        self.assertEqual(self.started[-1], self.before)
        self.assertEqual(len(self.started), 2)
        self.assertTrue(all(json.loads(call.kwargs["input"])["operation"] == "workspace_activity"
                            for call in self.operator.call_args_list))
        self.probe.assert_not_called()

    def test_an_edit_while_awaiting_the_old_daemon_is_not_mistaken_for_restoration(self):
        self.ready.side_effect = [TimeoutError("new service failed"), None]
        changed = self.before.replace(b"idle_sec = 30", b"idle_sec = 60")

        def answer_after_edit(*_args, **_kwargs):
            self.config.write_bytes(changed)
            return b'{"ok":true,"result":{}}'

        self.operator.side_effect = answer_after_edit
        receipt = io.StringIO()
        with redirect_stdout(receipt), self.assertRaises(TimeoutError):
            self.update(self.bundle)
        self.assertEqual(self.config.read_bytes(), changed)
        self.assertFalse(receipt.getvalue())
        self.probe.assert_not_called()

    def test_an_operator_edit_during_drain_is_preserved(self):
        operator = self.before.replace(b"idle_sec = 30", b"idle_sec = 60")
        self.drain.side_effect = lambda: self.config.write_bytes(operator)
        with self.assertRaises(ValueError):
            self.update(self.bundle)
        self.assertEqual(self.started, [operator])
        self.assertEqual(self.config.read_bytes(), operator)

    def test_an_incompatible_guest_rolls_back_even_when_the_service_socket_is_ready(self):
        self.probe.return_value = answer(OLD)
        self.service_state.return_value = "active", 17
        with self.assertRaises(ValueError):
            self.update(self.bundle)
        self.probe.assert_called_once()
        self.assertEqual(self.drain.call_count, 2)
        self.assertEqual(self.config.read_bytes(), self.before)
        self.assertEqual(self.started[-1], self.before)
        self.assertEqual(len(self.started), 2)

    def test_recovery_still_attempts_to_start_after_an_io_failure(self):
        backup = self.root / "compute.previous.toml"

        def lose_backup(*, deadline=None):
            if deadline is not None:
                return
            backup.unlink()
            raise TimeoutError("service start failed")

        self.ready.side_effect = lose_backup
        receipt = io.StringIO()
        with redirect_stdout(receipt), self.assertRaises(FileNotFoundError) as failure:
            self.update(self.bundle)
        self.assertEqual(failure.exception.filename, str(backup))
        self.assertEqual(len(self.started), 2)
        self.assertEqual(self.original.read_bytes(), binary(OLD))
        self.assertFalse(receipt.getvalue())
        self.operator.assert_not_called()

    def test_timed_out_channel_belongs_to_the_unprivileged_child_before_rollback(self):
        self.probe.side_effect = subprocess.TimeoutExpired("probe", 65)
        self.service_state.return_value = "active", 17
        with self.assertRaises(subprocess.TimeoutExpired):
            self.update(self.bundle)
        args, options = self.probe.call_args
        self.assertEqual(args[0][0], "/usr/bin/python3")
        self.assertNotEqual(options["user"], 0)
        self.assertNotEqual(options["group"], 0)
        self.assertEqual(options["extra_groups"], ())
        self.assertEqual(options["env"]["SSH_ORIGINAL_COMMAND"], "masc-workspace .install probe")
        self.assertEqual(self.config.read_bytes(), self.before)
        self.assertEqual(self.started[-1], self.before)

    def test_refuses_to_follow_a_config_symlink(self):
        other = self.root / "other"
        self.config.replace(other)
        self.config.symlink_to(other)
        with self.assertRaises(ValueError):
            self.update(self.bundle)
        self.assertEqual(other.read_bytes(), self.before)
        self.drain.assert_not_called()


if __name__ == "__main__":
    unittest.main()
