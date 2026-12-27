"""Guest boot configuration and work disk ownership without KVM or mkfs."""

import os
from pathlib import Path
import sys
import tempfile
import unittest
from unittest.mock import patch
from uuid import UUID

sys.path.insert(0, str(Path(__file__).resolve().parents[2] / "tools" / "firecracker"))
from boot_plan import validate_plan  # noqa: E402
import provision  # noqa: E402


class Provision(unittest.TestCase):
    def setUp(self) -> None:
        area = tempfile.TemporaryDirectory()
        self.addCleanup(area.cleanup)
        self.store = Path(area.name)
        self.shim = self.store / "shim"
        self.shim.write_bytes(b"test shim")
        self.config = self.store / "shim.conf"
        self.config.write_bytes(b"remote_root=/masc-work\n")
        self.identity = self.store / "account"
        self.identity.mkdir(mode=0o700)
        self.base = "a" * 32
        self.labels = {
            "masc.mcp.keeper": "alice", "masc.mcp.base_path_hash": self.base,
            "masc.mcp.network": "none", "masc.mcp.owner_pid": str(os.getpid()),
            "masc.mcp.started_at": "100.0", "masc.mcp.kind": "keeper-vm",
            "masc.mcp.microvm_backend": "firecracker", "masc.mcp.component": "keeper-sandbox",
        }
        self.request: dict[str, object] = {
            "name": "masc-keeper-vm-alice-none-aaaaaaaa", "labels": self.labels,
            "image": "masc:build", "uid": os.geteuid(), "gid": os.getegid(),
            "vcpu_count": 2, "memory_mib": 512, "work_size": "64m",
            "dns": None, "work_root": "/masc-work/alice",
            "shim_path": str(self.shim), "config_path": str(self.config),
            "identity_dir": str(self.identity), "identity_revision": "unconfigured",
        }

    def _boot(self, run: str, request: dict[str, object]) -> dict[str, object]:
        path = self.store / run
        path.mkdir(mode=0o700)
        plan = validate_plan(request, self.store)
        return provision.prepare(plan, self.store, path, self.store / "kernel",
                                 self.store / "rootfs", path / "vsock")

    @staticmethod
    def make_disk(target: Path, *, size: int, source: Path, fs_id: UUID | None = None) -> None:
        with target.open("xb") as disk:
            os.fchmod(disk.fileno(), 0o600)
            disk.write((source / ".masc-volume-owner").read_bytes())
            if fs_id is not None:
                disk.seek(1024 + 0x38)
                disk.write(b"\x53\xef")
                disk.seek(1024 + 0x68)
                disk.write(fs_id.bytes)
            disk.truncate(size)

    def test_persistent_disk_is_scoped_and_reboot_does_not_format_it(self) -> None:
        with patch.object(provision, "_format", self.make_disk):
            first = self._boot("first", self.request)
            disk = self.store / "volumes" / self.base / "alice.ext4"
            with disk.open("r+b") as data:
                data.write(b"written by guest")
            second = self._boot("second", self.request)
            other = self._boot("other", {**self.request, "labels": {
                **self.labels, "masc.mcp.base_path_hash": "b" * 32}})
            with disk.open("rb") as data:
                self.assertEqual(data.read(16), b"written by guest")
            self.assertNotIn("network-interfaces", first)
            self.assertNotEqual(first["vsock"], second["vsock"])
            self.assertNotEqual(first["drives"], other["drives"])
            self.assertTrue((self.store / "volumes" / ("b" * 32) / "alice.ext4").is_file())
            with self.assertRaises(ValueError):
                self._boot("resized", {**self.request, "work_size": "128m"})
            self.assertEqual(disk.stat().st_size, 64 * 1024 * 1024)
            foreign = self.store / "volumes" / ("b" * 32) / "alice.ext4"
            saved = disk.rename(self.store / "original")
            foreign.rename(disk)
            with self.assertRaises(ValueError):
                self._boot("foreign", self.request)
            self.assertTrue(saved.exists())
            self.assertTrue(disk.exists())

    def test_invalid_request_cannot_create_a_disk(self) -> None:
        for change in ({"uid": 0}, {"work_root": "/masc-work/other"}, {"memory_mib": True},
                       {"dns": "8.8.8.8"}, {"work_size": "0m"}, {"extra": True},
                       {"labels": {**self.labels, "masc.mcp.network": "policy"}}):
            with self.assertRaises(ValueError):
                validate_plan({**self.request, **change}, self.store)
        (self.identity / "hosts.yml").symlink_to(self.config)
        with self.assertRaises((ValueError, OSError)):
            validate_plan(self.request, self.store)
        self.assertFalse((self.store / "volumes").exists())

    def test_preflight_refuses_a_foreign_volume_without_changing_it(self) -> None:
        plan = validate_plan(self.request, self.store)
        self.assertFalse(provision.check_work_drive(plan, self.store))
        parent = self.store / "volumes" / self.base
        parent.parent.mkdir(mode=0o700)
        parent.mkdir(mode=0o700)
        disk = parent / "alice.ext4"
        disk.symlink_to(self.config)
        with self.assertRaises(ValueError):
            provision.check_work_drive(plan, self.store)
        self.assertTrue(disk.is_symlink())
        self.assertEqual(self.config.read_bytes(), b"remote_root=/masc-work\n")

    def test_only_explicit_tap_reaches_the_vmm(self) -> None:
        request = {**self.request, "dns": "192.0.2.1",
                   "labels": {**self.labels, "masc.mcp.network": "inherit"}}
        with self.assertRaises(ValueError):
            validate_plan(request, self.store)
        directory = self.store / "networks" / self.base
        directory.mkdir(parents=True)
        (directory / "alice.toml").write_text(
            'tap="tap-k1"\naddress="192.0.2.2/30"\ngateway="192.0.2.1"\n')
        with (patch.object(provision, "_format", self.make_disk),
              patch("boot_plan._check_tap") as check):
            boot = self._boot("online", request)
            check.assert_called_once_with("tap-k1")
        self.assertEqual(boot["network-interfaces"], [{"iface_id": "eth0", "host_dev_name": "tap-k1"}])

    def test_bad_tap_addresses_are_rejected_before_replacing_the_guest(self) -> None:
        request = {**self.request, "dns": "192.0.2.1",
                   "labels": {**self.labels, "masc.mcp.network": "inherit"}}
        config = self.store / "networks" / self.base / "alice.toml"
        config.parent.mkdir(parents=True)
        with patch("boot_plan._check_tap") as check:
            for address, gateway in (("2/30", "0"), ("2/30", "3"), ("0/30", "1"),
                                     ("3/30", "1"), ("2/30", "2"), ("2/30", "5")):
                with self.subTest(address=address, gateway=gateway), self.assertRaises(ValueError):
                    config.write_text(f'tap="tap0"\naddress="192.0.2.{address}"\ngateway="192.0.2.{gateway}"\n')
                    validate_plan(request, self.store)
            check.assert_not_called()
            config.write_text('tap="tap0"\naddress="192.0.2.0/31"\ngateway="192.0.2.1"\n')
            self.assertIsNotNone(validate_plan(request, self.store).tap)

    def test_immutable_inputs_decide_guest_reuse(self) -> None:
        plan = validate_plan(self.request, self.store)
        later = {**self.request, "labels": {**self.labels, "masc.mcp.started_at": "101.0"}}
        self.assertEqual(plan.fingerprint, validate_plan(later, self.store).fingerprint)
        self.shim.write_bytes(b"other build")
        self.assertNotEqual(plan.fingerprint, validate_plan(later, self.store).fingerprint)
        self.assertEqual(plan.payload["masc-exec-shim"], b"test shim")


if __name__ == "__main__":
    unittest.main()
