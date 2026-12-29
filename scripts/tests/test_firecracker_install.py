"""Host-side failure boundaries without an actual VZ runtime or network."""

import json
from pathlib import Path
import runpy
import tempfile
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
        self.config = self.host["plan"](self.port)
        self.record = self.root / "worker.json"
        self.key = self.root / "id_ed25519"
        self.pin = self.root / "known_hosts"
        self.row = dict(name=self.name, sshLocalPort=self.port, sshAddress="127.0.0.1", config=self.config,
                        status="Stopped", vmType="vz", arch="aarch64")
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
            if args[0] == "/usr/bin/curl":
                return b"unverified"
            raise AssertionError(args)

        self.prepare = self.host["prepare"]
        self.enterContext(patch.dict(self.prepare.__globals__, capture=capture, check_guest=self.guest))

    def test_resume_starts_only_the_recorded_worker_and_checks_the_pin(self):
        result = self.prepare(self.base, self.root, "", self.port, True)
        self.assertEqual(result, {"port": self.port, "name": self.name})
        self.assertIn(("limactl", "start", "--tty=false", self.name), self.calls)
        self.guest.assert_not_called()
        self.row["status"] = "Running"
        self.prepare(self.base, self.root, "", self.port, False)
        self.guest.assert_called_once_with(self.root, self.port)
        self.assertEqual(sum("start" in argv for argv in self.calls), 1)

    def test_stopped_worker_reserves_its_port_and_key_creation_is_retryable(self):
        namespace = self.prepare.__globals__
        socket = MagicMock()
        with patch.dict(namespace, socket=socket, secrets=Mock(randbelow=Mock(side_effect=[0, 1]))):
            self.config["ssh"]["localPort"] = 20000
            self.assertEqual(self.host["worker_port"](), 20001)
            socket.socket.return_value.__enter__.return_value.bind.assert_called_once_with(("127.0.0.1", 20001))

        self.key.unlink()
        with self.assertRaises(FileNotFoundError):
            self.prepare(self.base, self.root, "", self.port, True)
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
                self.host["ensure_key"](self.root, new=True)
            self.assertFalse(self.key.exists())
            fail = False
            self.host["ensure_key"](self.root, new=True)
            self.assertEqual(self.key.read_text(), "complete")
            self.assertEqual(self.key.with_suffix(".pub").read_text(), "public")

    def test_guest_failure_keeps_provisioning_retryable(self):
        self.record.write_text(json.dumps({**self.saved, "installed": False}))
        self.row["status"] = "Running"
        capture = self.prepare.__globals__["capture"]

        def capture_provisioning(*args, **kwargs):
            if args[0] == "/usr/bin/ssh-keygen":
                return b"ssh-ed25519 AAAA fixture"
            if "sudo" in args:
                self.calls.append(args)
                return b""
            return capture(*args, **kwargs)

        archive = MagicMock()
        archive.__enter__.return_value.read.return_value = b"provision"
        with patch.dict(self.prepare.__globals__, capture=capture_provisioning,
                        guest_shim=Mock(return_value=b"shim"), bundle=Mock(return_value=b"bundle"),
                        ZipFile=Mock(return_value=archive)):
            self.guest.side_effect = ValueError("guest not ready")
            with self.assertRaisesRegex(ValueError, "guest not ready"):
                self.prepare(self.base, self.root, "old", 0, False)
            self.assertFalse(json.loads(self.record.read_text())["installed"])
            self.guest.side_effect = None
            self.prepare(self.base, self.root, "new", 0, False)
        self.assertTrue(json.loads(self.record.read_text())["installed"])
        self.assertEqual(sum("sudo" in args for args in self.calls), 2)

    def test_host_key_change_is_never_enrolled(self):
        altered = "different host key\n"
        self.pin.write_text(altered)
        with self.assertRaisesRegex(ValueError, "host key changed"):
            self.prepare(self.base, self.root, "", self.port, False)
        self.assertEqual(self.pin.read_text(), altered)
        self.guest.assert_not_called()

    def test_no_provisioning_from_a_resume_or_unexpected_instance(self):
        for field, value in (("port", 50000), ("base", "/elsewhere"), ("installed", False)):
            with self.subTest(field=field):
                self.record.write_text(json.dumps({**self.saved, field: value}))
                with self.assertRaises(ValueError):
                    self.prepare(self.base, self.root, "", self.port, True)
        self.record.write_text(json.dumps(self.saved))
        self.config["mounts"] = [{"location": "~"}]
        with self.assertRaises(ValueError):
            self.prepare(self.base, self.root, "", self.port, False)
        self.assertFalse(any("start" in args or "create" in args for args in self.calls))
        self.guest.assert_not_called()

    def test_wrong_download_and_stale_shim_are_rejected(self):
        with self.assertRaisesRegex(ValueError, "checksum"):
            self.host["verified"]("https://fixture.invalid", "wrong")
        shim = self.base / ".masc/microvm/shim/masc-exec-shim"
        shim.parent.mkdir(parents=True)
        shim.write_bytes(b"\x7fELF\x02\x01" + b"\0" * 12 + b"\xb7\0MASC_SOURCE_IDENTITY=" + b"a" * 40 + b"/clean;")
        self.assertEqual(self.host["guest_shim"](self.base, "a" * 40 + "/clean"), shim.read_bytes())
        with self.assertRaisesRegex(ValueError, "same clean build"):
            self.host["guest_shim"](self.base, "b" * 40 + "/clean")


if __name__ == "__main__":
    unittest.main()
