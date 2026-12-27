"""Prepare Firecracker block devices without mounting guest storage on the host."""

import os
from pathlib import Path
from shutil import which
import stat
import subprocess
from tempfile import TemporaryDirectory
from typing import TypeAlias
from uuid import NAMESPACE_URL, UUID, uuid5

from boot_plan import BootPlan, Refusal, Volume, volume_bytes
from fc_store import verify_ext_image

# Empty ext4 metadata and the journal need space in addition to the file data.
_MIB = 1024 * 1024
_BOOT_METADATA_BYTES = 16 * _MIB
_OWNER_FILE = ".masc-volume-owner"
VolumeOwner: TypeAlias = BootPlan | Volume


def _mkfs() -> str:
    program = which("mke2fs")
    if program is None or not os.path.isabs(program):
        raise Refusal("put e2fsprogs mke2fs on an absolute PATH entry")
    return program


def check_dependencies() -> None:
    _mkfs()


def _check_private_dir(path: Path) -> None:
    info = path.lstat()
    if (not stat.S_ISDIR(info.st_mode) or info.st_uid != os.geteuid()
            or stat.S_IMODE(info.st_mode) != 0o700):
        raise Refusal("volume storage must be an owned private directory")


def _write(path: Path, data: bytes, mode: int = 0o400) -> None:
    with path.open("xb") as stream:
        stream.write(data)
        os.fchmod(stream.fileno(), mode)


def _format(target: Path, *, size: int, source: Path, fs_id: UUID | None = None) -> None:
    with target.open("xb") as disk:
        os.fchmod(disk.fileno(), 0o600)
        disk.truncate(size)
    # Every format targets a new sparse file. Never format an existing volume,
    # even if it is unreadable or the guest could not mount it.
    uuid_args = [] if fs_id is None else ["-U", str(fs_id)]
    result = subprocess.run(
        [_mkfs(), "-q", "-F", "-t", "ext4", "-m", "0", "-E",
         "root_owner=0:0,lazy_itable_init=1,lazy_journal_init=1",
         *uuid_args, "-d", str(source), str(target)],
        stdin=subprocess.DEVNULL, stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL,
        check=False,
    )
    if result.returncode:
        raise Refusal(f"mke2fs failed with status {result.returncode}")
    with target.open("rb") as disk:
        os.fsync(disk.fileno())


def work_path(plan: VolumeOwner, store: Path) -> Path:
    return store / "volumes" / plan.workspace / (plan.keeper + ".ext4")


def _volume_id(plan: VolumeOwner) -> UUID:
    return uuid5(NAMESPACE_URL, "urn:masc:firecracker:work:" + plan.volume_owner)


def verify_work_file(plan: VolumeOwner, disk: Path, fd: int) -> None:
    info = os.fstat(fd)
    if (not stat.S_ISREG(info.st_mode) or info.st_uid != os.geteuid()
            or info.st_mode & 0o077 or info.st_nlink != 1
            or not os.path.samestat(info, disk.lstat())):
        raise Refusal("work volume must be a private, unshared regular file")
    verify_ext_image(fd, expected_uuid=_volume_id(plan))
    if isinstance(plan, BootPlan) and info.st_size != volume_bytes(plan.work_size):
        raise Refusal("work volume size differs from the requested capacity, disk preserved")


def check_work_drive(plan: VolumeOwner, store: Path) -> bool:
    disk = work_path(plan, store)
    try:
        _check_private_dir(disk.parent.parent)
        _check_private_dir(disk.parent)
        info = disk.lstat()
    except FileNotFoundError:
        return False
    if not stat.S_ISREG(info.st_mode):
        raise Refusal("work volume is not a regular file")
    fd = os.open(disk, os.O_RDONLY | os.O_NONBLOCK | os.O_NOFOLLOW)
    try:
        verify_work_file(plan, disk, fd)
    finally:
        os.close(fd)
    return True


def _work_drive(plan: BootPlan, store: Path) -> Path:
    disk = work_path(plan, store)
    if not check_work_drive(plan, store):
        parent = disk.parent
        for path in (parent.parent, parent):
            path.mkdir(mode=0o700, exist_ok=True)
            _check_private_dir(path)
        with TemporaryDirectory(dir=parent) as tmp:
            source = Path(tmp) / "tree"
            source.mkdir()
            source.chmod(0o755)
            _write(source / _OWNER_FILE, (plan.volume_owner + "\n").encode())
            (source / plan.keeper).mkdir(mode=0o700)
            new = Path(tmp) / "new.ext4"
            _format(new, size=volume_bytes(plan.work_size), source=source, fs_id=_volume_id(plan))
            # Atomic publication without ever replacing another disk.
            os.link(new, disk)
        directory = os.open(parent, os.O_DIRECTORY | os.O_RDONLY)
        try:
            os.fsync(directory)
        finally:
            os.close(directory)
        if not check_work_drive(plan, store):
            raise Refusal("work volume disappeared during creation")
    return disk


def _provision_drive(plan: BootPlan, run_dir: Path) -> Path:
    disk = run_dir / "provision.ext4"
    with TemporaryDirectory(dir=run_dir) as tmp:
        source = Path(tmp) / "tree"
        source.mkdir()
        source.chmod(0o755)
        (source / "identity").mkdir(mode=0o700)
        _write(source / _OWNER_FILE, (plan.volume_owner + "\n").encode())
        for leaf, content in plan.payload.items():
            _write(source / leaf, content, 0o500 if leaf == "masc-exec-shim" else 0o400)
        # Leave room for allocation groups and inode tables. Round up to MiB.
        total = sum(map(len, plan.payload.values()))
        size = _BOOT_METADATA_BYTES + ((2 * total + _MIB - 1) // _MIB) * _MIB
        _format(disk, size=size, source=source)
    return disk


def _drive(name: str, path: Path, *, root: bool, readonly: bool) -> dict[str, object]:
    return {
        "drive_id": name, "path_on_host": str(path), "is_root_device": root,
        "is_read_only": readonly, "cache_type": "Writeback",
    }


def prepare(plan: BootPlan, store: Path, run_dir: Path, kernel: Path,
            rootfs: Path, vsock: Path, *, staging: Path | None = None) -> dict[str, object]:
    work = _work_drive(plan, store)
    # The launcher's private staging directory moves to run_dir after
    # preparation, so a failed mkfs can leave the live guest untouched.
    created = _provision_drive(plan, run_dir if staging is None else staging)
    provision = run_dir / created.name
    # The guest checks the work volume owner before accepting a connection.
    # The two non-root drives are attached in the order used by /sbin/masc-init.
    config: dict[str, object] = {
        "boot-source": {
            "kernel_image_path": str(kernel),
            "boot_args": "console=ttyS0 reboot=k panic=1 rootwait rootfstype=ext4 init=/sbin/masc-init",
        },
        "machine-config": {"vcpu_count": plan.vcpu_count, "mem_size_mib": plan.memory_mib},
        "drives": [
            _drive("rootfs", rootfs, root=True, readonly=True),
            _drive("work", work, root=False, readonly=False),
            _drive("provision", provision, root=False, readonly=True),
        ],
        "vsock": {"guest_cid": 3, "uds_path": str(vsock)},
    }
    if plan.tap is not None:
        config["network-interfaces"] = [{"iface_id": "eth0", "host_dev_name": plan.tap.name}]
    return config
