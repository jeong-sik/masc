"""Host-side failure boundaries without VZ or external downloads."""

from contextlib import redirect_stderr, redirect_stdout
import hashlib
from http.server import BaseHTTPRequestHandler, HTTPServer
import io
import json
import os
from pathlib import Path
import runpy
import subprocess
import sys
import tempfile
import threading
import time
import unittest
from unittest.mock import MagicMock, Mock, patch

HOST = Path(__file__).resolve().parents[1] / "firecracker/workspace-host.py"


class Installation(unittest.TestCase):
    def setUp(self):
        self.host = runpy.run_path(str(HOST))
        self.base = Path(self.enterContext(tempfile.TemporaryDirectory()))
        self.root = self.base / "work"
        self.root.mkdir()
        self.port = 51313
        self.name = "masc-fc-000000000001"
        self.config = self.host["plan"](self.port, 3072)
        self.record = self.root / "worker.json"
        self.key = self.root / "id_ed25519"
        self.pin = self.root / "known_hosts"
        self.files = self.host["WorkerFiles"](self.record, self.key, self.pin)
        self.row = dict(name=self.name, sshLocalPort=self.port, sshAddress="127.0.0.1", config=self.config,
                        status="Stopped", vmType="vz", arch="aarch64", memory=3072 << 20)
        self.saved = dict(name=self.name, base=str(self.base), port=self.port, installed=True)
        for file, value in [(self.record, json.dumps(self.saved)), (self.key, "fixture"),
                            (self.pin, f"[127.0.0.1]:{self.port} ssh-ed25519 AAAA\n")]:
            file.write_text(value)
            file.chmod(0o600)
        self.calls = []
        self.guest = Mock()

        def capture(*args, **_kwargs):
            self.calls.append(args)
            if args[:2] == ("limactl", "list"):
                return json.dumps(self.row).encode()
            if "cat" in args:
                return b"ssh-ed25519 AAAA fixture\n"
            if "start" in args or "is-active" in args:
                return b""
            raise AssertionError(args)

        self.manage = Mock()
        self.enterContext(patch.dict(self.host["prepare"].__globals__, capture=capture, check_guest=self.guest,
                                     manage=self.manage, answer_seconds=30))

    def prepare(self, *args, memory_mib=3072, declared=False):
        return self.host["prepare"](*args, memory_mib=memory_mib, declared=declared)

    def test_a_declared_size_waits_for_guests_and_a_boot(self):
        space = self.host["prepare"].__globals__
        listing = space["capture"]
        done: list[object] = []
        broken = ""
        memory = 3072

        def capture(*argv, **options):
            nonlocal memory
            if argv[1] == broken:
                raise subprocess.CalledProcessError(1, "limactl")
            if argv[1] == "stop":
                self.row["status"] = "Stopped"
            elif argv[1] == "edit":
                self.assertEqual(self.row["status"], "Stopped")
                memory = int(argv[argv.index("--set") + 1].split('"')[1].removesuffix("MiB"))
                self.row["memory"] = memory << 20
            elif argv[1] == "start":
                self.row["status"] = "Running"
            else:
                return listing(*argv, **options)
            done.append(argv[1])
            return b""

        def manage(_name, _files, operation, size):
            if operation == broken:
                raise subprocess.CalledProcessError(1, "limactl")
            done.append((operation, size))

        def reset(status):
            nonlocal memory
            done.clear()
            memory = 3072
            self.row.update(status=status, memory=memory << 20)

        def follow(resume, *, memory_mib=4096, declared=True):
            self.prepare(self.base, self.files, "", self.port, resume, memory_mib=memory_mib, declared=declared)
            return done, memory

        with patch.dict(space, capture=capture, manage=manage):
            reset("Running")
            self.assertEqual(follow(False), ([("--close", 4096), "stop", "edit", "start", ("--fit", 4096)], 4096))
            reset("Stopped")
            self.assertEqual(follow(True), (["edit", "start", ("--fit", 4096)], 4096))
            # A server that starts beside a running worker changes nothing.
            reset("Running")
            self.assertEqual(follow(True), ([], 3072))
            # Nobody declared a size. The run check only opens the service.
            self.assertEqual(follow(False, declared=False), ([("--keep", 3072)], 3072))
            # The worker already has the size. Its guests may still have an older split.
            done.clear()
            self.assertEqual(follow(False, memory_mib=3072), ([("--fit", 3072)], 3072))

            reset("Running")
            broken = "--close"
            with self.assertRaises(subprocess.CalledProcessError):
                follow(False)
            self.assertEqual((done, self.row["status"], memory), ([], "Running", 3072))

            # This Mac cannot give the size: the worker is off with the one it had.
            broken = "start"
            with self.assertRaises(subprocess.CalledProcessError):
                follow(False)
            self.assertEqual((done, self.row["status"], memory),
                             ([("--close", 4096), "stop", "edit", "edit"], "Stopped", 3072))
            broken = ""
            done.clear()
            self.assertEqual(follow(True, declared=False), (["start", ("--keep", 3072)], 3072))

    def test_worker_files_stay_bound_to_their_base_and_supplied_locations(self):
        layout = self.host["worker_files"]
        locate = self.host["worker_directory"]
        paths = [Path("state") / "worker data" / leaf for leaf in ("worker.meta", "identity", "pin")]
        peer = self.base / "peer"
        (self.base / "state").mkdir()
        (peer / "state").mkdir(parents=True)
        files = layout(self.base, paths)
        other = layout(peer, paths)
        self.assertEqual(locate(self.base, files, create=True), files.root)
        for src, target in zip(self.files, files, strict=True):
            src.rename(target)
        self.assertIsNone(locate(peer, other, create=False, optional=True))
        self.assertFalse(other.root.exists())
        self.assertEqual(self.prepare(self.base, files, "", self.port, True)["name"], self.name)
        self.assertEqual(len([c for c in self.calls if "start" in c]), 1)
        other.root.symlink_to(files.root)
        with self.assertRaises(ValueError):
            locate(peer, other, create=False)
        for bad in (Path("../worker"), self.record, Path("foreign/group/worker"), paths[1]):
            with self.assertRaises(ValueError):
                layout(self.base, [bad, *paths[1:]])

    def test_resume_starts_only_the_recorded_worker_and_checks_the_pin(self):
        result = self.prepare(self.base, self.files, "", self.port, True)
        self.assertEqual(result, {"port": self.port, "name": self.name})
        self.assertIn(("limactl", "start", "--tty=false", self.name), self.calls)
        self.guest.assert_not_called()
        self.row["status"] = "Running"
        self.prepare(self.base, self.files, "", self.port, False)
        self.guest.assert_called_once_with(self.files, self.port)
        self.assertEqual(sum("start" in argv for argv in self.calls), 1)

    def test_a_check_tells_the_worker_the_saved_switch_after_its_guest_answered(self):
        listing = self.host["prepare"].__globals__["capture"]
        told = []

        def capture(*args, **options):
            if args[0] == "/usr/bin/ssh":
                self.guest.assert_called()
                told.append(args[-1])
                return b""
            return listing(*args, **options)

        self.row["status"] = "Running"
        with patch.dict(self.host["prepare"].__globals__, capture=capture):
            for saved in ("on", "off"):
                self.host["prepare"](self.base, self.files, "", self.port, False,
                                     memory_mib=3072, declared=False, internet=saved)
        self.assertEqual(told, ["masc-internet on", "masc-internet off"])

    def test_dashboard_observes_without_creating_keys_booting_or_leasing(self):
        inspect = self.host["inspect_worker"]
        self.row.update(cpus=2, memory=3 << 30, disk=16 << 30)
        home = self.base / ".masc"
        home.mkdir()
        files = self.host["worker_files"](self.base, [
            Path(".masc/ssh/firecracker") / path.name for path in self.files
        ])
        native_capture = inspect.__globals__["capture"]
        service_state = b"LoadState=loaded\nActiveState=active\n"

        def capture(*argv, **options):
            if argv == ("limactl", "--version"):
                return b"limactl version 2.0.3\n"
            if argv[4:6] == ("systemctl", "show"):
                return service_state
            return native_capture(*argv, **options)

        with patch.dict(inspect.__globals__, supports_nested=lambda: True, capture=capture), \
                patch("shutil.which", return_value="/fake/limactl"):
            self.assertEqual(inspect(self.base, files, "", 0)["state"], "empty")
            self.assertEqual(list(home.iterdir()), [])
            (home / "ssh").mkdir()
            self.root.rename(home / "ssh/firecracker")
            self.assertEqual(inspect(self.base, files, "", self.port)["state"], "stopped")
            self.assertEqual(self.calls, [("limactl", "list", "--format", "json")])
            self.row["status"] = "Running"
            sample = {"guests": [], "cpu_percent": 0}
            with patch.dict(inspect.__globals__, sample_worker=Mock(return_value=sample)) as patched:
                self.assertEqual(inspect(self.base, files, "", self.port)["usage"], sample)
                patched["sample_worker"].assert_called_once_with(self.name)
                for state in (b"inactive", b"failed"):
                    service_state = b"LoadState=loaded\nActiveState=" + state + b"\n"
                    unavailable = inspect(self.base, files, "", self.port)
                    self.assertEqual((unavailable["state"], unavailable["reason"]),
                                     ("unavailable", "service"))
                service_state = b"LoadState=not-found\nActiveState=inactive\n"
                self.assertEqual(inspect(self.base, files, "", self.port)["reason"], "sample")
                with self.assertRaises(ValueError):
                    inspect(self.base, files, "", self.port + 1)
                (home / "ssh/firecracker/known_hosts").write_text("wrong key\n")
                with self.assertRaises(ValueError):
                    inspect(self.base, files, "", self.port)
                patched["sample_worker"].assert_called_once_with(self.name)
        self.guest.assert_not_called()
        self.assertFalse(any("start" in command for command in self.calls))

    def test_dashboard_observes_only_the_verified_linux_resource_fields(self):
        self.enterContext(patch.object(sys, "path", [str(HOST.parent), *sys.path]))
        sample = self.host["sample_worker"]
        guest = dict(keeper="review", state="running", cpus=1, memory=512 << 20)
        metrics = dict(memory_total=1024, memory_available=0, disk_total=1024, disk_available=512,
                       max_cpus=2, max_memory_mib=1024, guest_cpus=1, guest_memory_mib=512,
                       cpu_percent=0, idle_sec=30, shim_source="c" * 40 + "/clean",
                       guests=[guest])
        raw = {**metrics, "logs": "private", "guests": [{**guest, "path": "private"}]}
        bundle = MagicMock()
        bundle.return_value.__enter__.return_value.read.return_value = b"pass"
        capture = Mock(side_effect=lambda *_, **_kw: json.dumps(raw).encode())
        with patch.dict(sample.__globals__, ZipFile=bundle, capture=capture):
            self.assertEqual(sample(self.name), metrics)
            raw["guests"][0]["state"] = "indeterminate"
            with self.assertRaises(ValueError):
                sample(self.name)
            raw["guests"] = None
            pending = sample(self.name)
            self.assertIsNone(pending["guests"])
            self.assertEqual(pending["disk_total"], metrics["disk_total"])
            raw["guests"] = []
            raw["cpu_percent"] = None
            self.assertIsNone(sample(self.name)["cpu_percent"])
            raw.pop("memory_available")
            with self.assertRaises(KeyError):
                sample(self.name)

    def test_web_progress_tracks_partial_transfer_without_exposing_terminals(self):
        download = self.host["download"]
        url, _, size = self.host["KERNEL"]
        out = io.StringIO()
        with patch.dict(download.__globals__, events=True), redirect_stdout(out), redirect_stderr(io.StringIO()):
            self.host["progress"]("private machine path")
            download(url, 2048, size)
        self.assertEqual(json.loads(out.getvalue()), {"step": "kernel", "received": 2048, "total": size})

    def test_web_confirmation_cannot_follow_a_same_port_replacement(self):
        main = self.host["main"]
        first = hashlib.sha256(self.record.read_bytes()).hexdigest()
        other = dict(self.saved, name="masc-fc-000000000002")
        self.record.write_text(json.dumps(other))
        second = hashlib.sha256(self.record.read_bytes()).hexdigest()
        mask = os.umask(0o077)
        self.addCleanup(os.umask, mask)
        for flag in ("--events", "--update-shim", "--update-worker"):
            start = Mock(return_value=other)
            argv = ["setup", "--base-path", str(self.base), "--source", "a" * 40 + "/clean", flag,
                    "--answer-timeout-sec", "30",
                    "--memory-mib", "4096", "--declared-memory",
                    "--worker-files", *(str(p.relative_to(self.base)) for p in self.files)]
            with (patch.dict(main.__globals__, supports_nested=Mock(return_value=True), shutil=Mock(),
                             prepare=start, update_shim=start), redirect_stdout(io.StringIO())):
                for old in ("absent", first):
                    with (patch.object(sys, "argv", [*argv, "--expected-record", old]), self.assertRaises(ValueError)):
                        main()
                start.assert_not_called()
                with patch.object(sys, "argv", [*argv, "--expected-record", second]):
                    main()
                start.assert_called_once()

    def test_web_setup_distinguishes_an_installation_in_progress(self):
        import fcntl

        root = self.base / ".masc/ssh/firecracker"
        root.mkdir(parents=True)
        fd = os.open(root, os.O_RDONLY | os.O_DIRECTORY)
        self.addCleanup(os.close, fd)
        fcntl.flock(fd, fcntl.LOCK_EX | fcntl.LOCK_NB)
        main = self.host["main"]
        out = io.StringIO()
        args = ["setup", "--base-path", str(self.base), "--source", "a" * 40 + "/clean", "--events",
                "--answer-timeout-sec", "30"]
        args.extend(["--worker-files", *(str(root.relative_to(self.base) / p.name) for p in self.files)])
        mask = os.umask(0o077)
        self.addCleanup(os.umask, mask)
        with (patch.dict(main.__globals__, supports_nested=Mock(return_value=True), shutil=Mock()),
              patch.object(sys, "argv", args), redirect_stdout(out), self.assertRaises(ValueError)):
            main()
        self.assertEqual(json.loads(out.getvalue().splitlines()[-1]), {"step": "busy"})
        self.assertEqual(list(root.iterdir()), [])

    def test_stopped_worker_reserves_its_port_and_key_creation_is_retryable(self):
        namespace = self.host["prepare"].__globals__
        socket = MagicMock()
        with patch.dict(namespace, socket=socket, secrets=Mock(randbelow=Mock(side_effect=[0, 1]))):
            self.config["ssh"]["localPort"] = 20000
            self.assertEqual(self.host["worker_port"](), 20001)
            socket.socket.return_value.__enter__.return_value.bind.assert_called_once_with(("127.0.0.1", 20001))

        self.key.unlink()
        with self.assertRaises(FileNotFoundError):
            self.prepare(self.base, self.files, "", self.port, True)
        self.assertFalse(self.key.exists())

        def keygen(*args):
            key = args[args.index("-f") + 1]
            key.write_text("partial")
            key.chmod(0o600)
            if fail:
                raise OSError("interrupted")
            key.write_text("complete")
            key.with_suffix(".pub").write_text("public")

        with patch.dict(namespace, capture=keygen):
            fail = True
            with self.assertRaisesRegex(OSError, "interrupted"):
                self.host["ensure_key"](self.key, new=True)
            self.assertFalse(self.key.exists())
            fail = False
            self.host["ensure_key"](self.key, new=True)
            self.assertEqual(self.key.read_text(), "complete")
            self.assertEqual(self.key.with_suffix(".pub").read_text(), "public")

    def test_guest_failure_keeps_provisioning_retryable(self):
        (self.base / ".masc").mkdir()
        self.record.write_text(json.dumps({**self.saved, "installed": False}))
        capture = self.host["prepare"].__globals__["capture"]

        def capture_provisioning(*args, **kwargs):
            if args[0] == "/usr/bin/ssh-keygen":
                return b"ssh-ed25519 AAAA fixture"
            if "start" in args:
                self.row["status"] = "Running"
            if "sudo" in args:
                self.calls.append(args)
                return b""
            if "stop" in args:
                raise subprocess.CalledProcessError(1, args)
            return capture(*args, **kwargs)

        archive = MagicMock()
        archive.__enter__.return_value.read.return_value = b"provision"
        with patch.dict(self.host["prepare"].__globals__, capture=capture_provisioning,
                        guest_shim=Mock(return_value=b"shim"), bundle=Mock(return_value=b"bundle"),
                        ZipFile=Mock(return_value=archive)):
            self.guest.side_effect = ValueError("guest not ready")
            errors = io.StringIO()
            with redirect_stderr(errors), self.assertRaisesRegex(ValueError, "guest not ready"):
                self.prepare(self.base, self.files, "old", 0, False)
            self.assertIn(self.name, errors.getvalue().splitlines()[-1])
            self.assertIn("Could not stop", errors.getvalue().splitlines()[-1])
            self.assertFalse(json.loads(self.record.read_text())["installed"])
            self.row["status"] = "Running"
            self.guest.side_effect = None
            self.prepare(self.base, self.files, "new", 0, False)
        self.assertTrue(json.loads(self.record.read_text())["installed"])
        self.assertEqual(sum("sudo" in args for args in self.calls), 2)

    def test_host_key_change_is_never_enrolled(self):
        altered = "different host key\n"
        self.pin.write_text(altered)
        with self.assertRaisesRegex(ValueError, "host key changed"):
            self.prepare(self.base, self.files, "", self.port, False)
        self.assertEqual(self.pin.read_text(), altered)
        self.guest.assert_not_called()

    def test_no_provisioning_from_a_resume_or_unexpected_instance(self):
        for field, value in (("port", 50000), ("base", "/elsewhere"), ("installed", False)):
            with self.subTest(field=field):
                self.record.write_text(json.dumps({**self.saved, field: value}))
                with self.assertRaises(ValueError):
                    self.prepare(self.base, self.files, "", self.port, True)
        self.record.write_text(json.dumps(self.saved))
        self.config["mounts"] = [{"location": "~"}]
        with self.assertRaises(ValueError):
            self.prepare(self.base, self.files, "", self.port, False)
        self.assertFalse(any("start" in args or "create" in args for args in self.calls))
        self.guest.assert_not_called()

    def test_failed_download_never_starts_a_worker_or_changes_the_saved_identity(self):
        (self.base / ".masc").mkdir()
        self.record.write_text(json.dumps({**self.saved, "installed": False}))
        identity = self.record.read_bytes()
        failed = Mock(side_effect=OSError("download interrupted"))
        capture = Mock(return_value=b"ssh-ed25519 AAAA")
        with patch.dict(self.host["prepare"].__globals__, instance=Mock(return_value=None), capture=capture,
                        guest_shim=Mock(return_value=b"shim"), bundle=failed, ZipFile=MagicMock()):
            with self.assertRaisesRegex(OSError, "download interrupted"):
                self.prepare(self.base, self.files, "source", 0, False)
        self.assertEqual(self.record.read_bytes(), identity)
        self.assertEqual(self.key.read_text(), "fixture")
        self.assertEqual([call.args[0] for call in capture.call_args_list], ["/usr/bin/ssh-keygen"])
        self.guest.assert_not_called()

    def test_lima_noise_is_hidden_but_failures_and_ongoing_work_are_visible(self):
        capture = runpy.run_path(str(HOST))["capture"]
        stdout, stderr = io.StringIO(), io.StringIO()
        notified = threading.Event()
        messages = []

        def report(message):
            messages.append(message)
            if len(messages) > 1:
                notified.set()

        with redirect_stdout(stdout), redirect_stderr(stderr):
            child = [sys.executable, "-c", "import sys;print('READY',file=sys.stderr);print(42)"]
            self.assertEqual(capture(*child, quiet=True), b"42\n")
            self.assertEqual(stderr.getvalue(), "")
            with self.assertRaises(subprocess.CalledProcessError):
                capture(sys.executable, "-c", "raise SystemExit('cannot start VM')", quiet=True)
            self.assertIn("cannot start VM", stderr.getvalue())
            with patch.dict(self.host["prepare"].__globals__, progress=report):
                with self.host["phase"]("fixture", interval=0.01):
                    self.assertTrue(notified.wait(5))
            # stdout is reserved for the JSON receipt decoded by the CLI.
            self.assertEqual(stdout.getvalue(), "")

    def test_work_in_a_worker_goes_on_only_while_that_worker_answers(self):
        capture = runpy.run_path(str(HOST))["capture"]
        answers = Mock()

        def work(seconds):
            return capture(sys.executable, "-c", f"import time;time.sleep({seconds});print(42)", worker=self.name)

        with patch.dict(capture.__globals__, answer_seconds=0.2, ask=answers):
            self.assertEqual(work(1), b"42\n")
            answers.assert_called_with("limactl", "shell", self.name, "--", "true", quiet=True)
            answers.side_effect = subprocess.TimeoutExpired("limactl", 0.2)
            started = time.monotonic()
            with self.assertRaises(subprocess.TimeoutExpired):
                work(120)
            self.assertLess(time.monotonic() - started, 60)

    def test_real_curl_resumes_a_short_response_and_restarts_if_range_is_ignored(self):
        data = bytes(range(256)) * 100
        digest = hashlib.sha256(data).hexdigest()
        starts = []
        prefix = 5534

        class Asset(BaseHTTPRequestHandler):
            def log_message(self, format, *args):
                pass

            def do_GET(self):
                selected = self.headers.get("Range")
                starts.append(selected)
                if self.path == "/refuse" and selected:
                    self.send_error(416)
                    return
                resume = self.path == "/range" and selected == f"bytes={prefix}-"
                self.send_response(206 if resume else 200)
                if resume:
                    self.send_header("Content-Range", f"bytes {prefix}-{len(data) - 1}/{len(data)}")
                body = data[prefix:] if resume else data
                self.send_header("Content-Length", str(len(body)))
                self.end_headers()
                self.wfile.write(body[:prefix] if len(starts) == 1 else body)

        server = self.enterContext(HTTPServer(("127.0.0.1", 0), Asset))
        thread = threading.Thread(target=server.serve_forever, args=(0.02,), daemon=True)
        thread.start()
        self.addCleanup(thread.join)
        self.addCleanup(server.shutdown)
        popen = subprocess.Popen

        def loopback(argv, **kwargs):
            # Use the real curl and file descriptor with an isolated local
            # origin. No change to production HTTPS or redirect handling.
            args = list(argv)
            args[args.index("--proto") + 1] = "=http"
            return popen([*args[:-1], "--noproxy", "*", args[-1]], **kwargs)

        fetch = self.host["verified"]
        with patch.object(subprocess, "Popen", side_effect=loopback), \
                patch.dict(fetch.__globals__, time=Mock(monotonic=lambda: 0)):
            for path in ("range", "ignore", "refuse"):
                starts.clear()
                url = f"http://127.0.0.1:{server.server_port}/{path}"
                self.assertEqual(fetch(self.root, url, digest, len(data)), data)
                self.assertEqual(starts, [None, f"bytes={prefix}-"] + ([] if path == "range" else [None]))
                self.assertEqual((self.root / digest).read_bytes(), data)
                (self.root / digest).unlink()

    def test_verified_debian_uses_lima_read_only_or_resumes_a_pinned_qcow2(self):
        data = b"qcow" * 330000
        pin = hashlib.sha512(data).hexdigest()
        url = "https://fixture.invalid/debian.qcow2"
        fixture = {"location": url, "digest": "sha512:" + pin, "arch": "aarch64"}
        cached = (self.base / "Library/Caches/lima/download/by-url-sha256" /
                  hashlib.sha256(url.encode()).hexdigest() / "data")
        cached.parent.mkdir(parents=True)
        cached.write_bytes(data)
        cached.chmod(0o600)
        disk = self.root / (pin + ".qcow2")
        partial = self.root / (disk.name + ".partial")
        starts = []

        def resume(source, output, size, offset):
            self.assertEqual((source, size), (url, len(data)))
            starts.append(offset)
            output.write(data[offset:])
            return 0

        image = self.host["debian_image"]
        with (patch.dict(os.environ, HOME=str(self.base)),
              patch.dict(image.__globals__, DEBIAN=fixture, DEBIAN_SIZE=len(data), transfer=resume)):
            self.assertEqual(image(self.root), cached.resolve())
            self.assertFalse(disk.exists())
            # A stale sidecar in Lima cannot make changed image bytes trusted.
            cached.with_name("sha512.digest").write_text(fixture["digest"])
            damaged = b"x" * len(data)
            cached.write_bytes(damaged)
            partial.write_bytes(data[:18000])
            partial.chmod(0o600)
            with redirect_stderr(io.StringIO()) as notes:
                self.assertEqual(image(self.root), disk)
            self.assertIn("Could not verify Lima's cached Debian image", notes.getvalue())
            self.assertEqual(image(self.root), disk)
            self.assertEqual(starts, [18000])
            self.assertEqual(cached.read_bytes(), damaged)
            self.assertEqual(disk.read_bytes(), data)
            self.assertFalse(partial.exists())
            with self.assertRaisesRegex(ValueError, "invalid worker asset pin"):
                self.host["fetch_file"](self.root, url, pin, len(data) + 1)

    def test_truncated_debian_does_not_create_a_vm(self):
        image = self.host["prepare_disk"]
        incomplete = Mock(side_effect=ValueError("Debian download incomplete"))
        capture = Mock()
        with patch.dict(image.__globals__, debian_image=incomplete, capture=capture):
            with self.assertRaisesRegex(ValueError, "Debian download incomplete"):
                image(None, self.root, self.name, self.port, 3072)
        capture.assert_not_called()

    def test_repair_only_a_stopped_diskless_installation(self):
        folder = self.base / self.name
        folder.mkdir(mode=0o700)
        self.row["dir"] = str(folder)
        path = self.root / "one image.qcow2"
        disk = Mock(return_value=path)
        prepare = self.host["prepare_disk"]

        def edit(*argv, **kwargs):
            self.assertEqual(argv[:2], ("limactl", "edit"))
            self.assertEqual(argv[-1], self.name)
            self.assertTrue(kwargs["quiet"])
            location = json.loads(argv[argv.index("--set") + 1].split(" = ", 1)[1])
            self.config["images"] = [{**self.config["images"][0], "location": location}]

        mutate = Mock(side_effect=edit)
        with patch.dict(prepare.__globals__, debian_image=disk, capture=mutate, instance=lambda _: self.row):
            self.row["status"] = "Running"
            prepare(self.row, self.root, self.name, self.port, 3072)
            self.row["status"] = "Stopped"
            filenames = ("basedisk", "diffdisk", "image", "disk")
            for filename in filenames:
                with self.subTest(existing=filename):
                    existing = folder / filename
                    existing.touch()
                    try:
                        prepare(self.row, self.root, self.name, self.port, 3072)
                        disk.assert_not_called()
                        mutate.assert_not_called()
                    finally:
                        existing.unlink()

            for filename in filenames:
                with self.subTest(appeared=filename):
                    existing = folder / filename

                    def disk_appears(_cache, existing=existing):
                        existing.touch()
                        return path

                    disk.side_effect = disk_appears
                    try:
                        with self.assertRaisesRegex(ValueError, "changed during download"):
                            prepare(self.row, self.root, self.name, self.port, 3072)
                        mutate.assert_not_called()
                    finally:
                        existing.unlink(missing_ok=True)
            disk.side_effect = None
            link = folder / "disk"
            link.symlink_to("diffdisk")
            disk.reset_mock()
            prepare(self.row, self.root, self.name, self.port, 3072)
            disk.assert_not_called()
            mutate.assert_not_called()
            link.unlink()
            result = prepare(self.row, self.root, self.name, self.port, 3072)
            self.assertEqual(result["config"]["images"][0]["location"], str(path))
            self.assertEqual(result["config"]["images"][0]["digest"], self.host["DEBIAN"]["digest"])
            prepare(result, self.root, self.name, self.port, 3072)
            # Same local source after an interrupted edit. Another process
            # can start the worker during the cache check on this retry too.
            with patch.dict(prepare.__globals__, instance=lambda _: {**self.row, "status": "Running"}):
                with self.assertRaisesRegex(ValueError, "changed during download"):
                    prepare(result, self.root, self.name, self.port, 3072)
            mutate.assert_called_once()

    def test_failed_start_reports_the_worker_state_without_stopping_twice(self):
        (self.base / ".masc").mkdir()
        self.record.write_text(json.dumps({**self.saved, "installed": False}))
        capture = self.host["prepare"].__globals__["capture"]

        def failed(*args, **kwargs):
            if args[0] == "/usr/bin/ssh-keygen":
                return b"ssh-ed25519 AAAA"
            if "start" in args:
                self.calls.append(args)
                self.row["status"] = after
                raise subprocess.CalledProcessError(1, args)
            return capture(*args, **kwargs)

        with patch.dict(self.host["prepare"].__globals__, capture=failed, guest_shim=Mock(return_value=b"shim"),
                        bundle=Mock(return_value=b"fixture"), ZipFile=MagicMock()):
            for after in ("Stopped", "Broken"):
                self.row["status"] = "Stopped"
                with redirect_stderr(io.StringIO()) as notes, self.assertRaises(subprocess.CalledProcessError):
                    self.prepare(self.base, self.files, "new", 0, False)
                self.assertIn("limactl list" if after == "Broken" else "already stopped", notes.getvalue())
            with self.assertRaisesRegex(ValueError, "limactl list"):
                self.prepare(self.base, self.files, "new", 0, False)
        self.assertEqual(sum("start" in args for args in self.calls), 2)
        self.assertFalse(any("stop" in args for args in self.calls))
        self.assertFalse(json.loads(self.record.read_text())["installed"])
        self.guest.assert_not_called()

    def test_download_continues_on_the_next_run_and_checks_the_cache(self):
        contents = b"kernel bytes"
        digest = hashlib.sha256(contents).hexdigest()
        fetch = self.host["verified"]
        args = self.root, "https://fixture.invalid/kernel", digest, len(contents)
        starts = []

        def incomplete(_url, output, _size, offset):
            starts.append(offset)
            output.write(contents[offset:offset + 2])
            return 28

        with patch.dict(fetch.__globals__, transfer=incomplete, time=Mock(monotonic=lambda: 0)):
            with self.assertRaisesRegex(ValueError, "download incomplete"):
                fetch(*args)
        self.assertEqual(starts, [0, 2, 4])
        self.assertFalse((self.root / digest).exists())

        def complete(_url, output, _size, offset):
            starts.append(offset)
            output.write(contents[offset:])
            return 0

        with patch.dict(fetch.__globals__, transfer=complete):
            self.assertEqual(fetch(*args), contents)
            self.assertEqual(fetch(*args), contents)
            self.assertEqual(starts, [0, 2, 4, 6])
            (self.root / digest).write_bytes(b"not a kernel")
            self.assertEqual(fetch(*args), contents)
            self.assertEqual(starts[-1], 0)
            (self.root / digest).write_bytes(contents + b" trailing")
            self.assertEqual(fetch(*args), contents)
        self.assertFalse((self.root / (digest + ".partial")).exists())

    def test_transient_tls_failure_keeps_the_offset_and_unsafe_cache_is_identified(self):
        cache = self.root / "cache"
        cache.mkdir()
        cache.chmod(0o770)
        with self.assertRaises(ValueError) as error:
            self.host["directory"](cache)
        self.assertIn(str(cache), str(error.exception))
        cache.chmod(0o700)
        self.host["directory"](cache)
        content = b"a kernel"
        digest = hashlib.sha256(content).hexdigest()
        starts = []

        def transfer(_url, output, _size, offset, _limit):
            starts.append(offset)
            if len(starts) == 1:
                output.write(content[:3])
                return 28
            if len(starts) == 2:
                return 35
            output.write(content[offset:])
            return 0

        fetch = self.host["verified"]
        with patch.dict(fetch.__globals__, transfer=transfer, time=Mock(monotonic=lambda: 0)):
            self.assertEqual(fetch(cache, "https://fixture.invalid/kernel", digest, len(content)), content)
        self.assertEqual(starts, [0, 3, 3])

    def test_failed_ranges_and_corrupt_responses_do_not_publish_untrusted_bytes(self):
        fetch = self.host["verified"]
        digest = hashlib.sha256(b"verified").hexdigest()
        args = self.root, "https://fixture.invalid/asset", digest, 8
        partial = self.root / (digest + ".partial")
        partial.write_bytes(b"old")
        partial.chmod(0o600)
        starts = []

        def no_range(_url, output, _size, offset, _limit):
            starts.append(offset)
            if offset:
                return 33
            output.write(b"not-safe")
            return 0

        with patch.dict(fetch.__globals__, transfer=no_range, time=Mock(monotonic=lambda: 0)):
            with self.assertRaisesRegex(ValueError, "checksum mismatch"):
                fetch(*args)
            self.assertEqual(starts, [3, 0])
            self.assertFalse((self.root / digest).exists())
            self.assertEqual(partial.read_bytes(), b"")
            partial.unlink()
            partial.symlink_to(self.key)
            with self.assertRaises(OSError):
                fetch(*args)
            self.assertEqual(self.key.read_text(), "fixture")

    def test_stale_shim_is_rejected(self):
        shim = self.base / ".masc/microvm/shim/masc-exec-shim"
        shim.parent.mkdir(parents=True)
        shim.write_bytes(b"\x7fELF\x02\x01" + b"\0" * 12 + b"\xb7\0MASC_SOURCE_IDENTITY=" + b"a" * 40 + b"/clean;")
        self.assertEqual(self.host["guest_shim"](self.base, "a" * 40 + "/clean"), shim.read_bytes())
        with self.assertRaisesRegex(ValueError, "same clean build"):
            self.host["guest_shim"](self.base, "b" * 40 + "/clean")


if __name__ == "__main__":
    unittest.main()
