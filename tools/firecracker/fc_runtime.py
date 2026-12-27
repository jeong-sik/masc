# pyright: strict
"""Serialize by work volume, so even two network modes cannot open it together."""
from __future__ import annotations

from collections import deque
from collections.abc import Iterator, Mapping
from contextlib import contextmanager
from dataclasses import asdict, dataclass, replace
import os
from pathlib import Path
import re
import secrets
import shutil

from boot_plan import BootPlan, Refusal, Volume, label_map, mapping, positive, text
import fc_process as vm
from fc_store import (
    decode, directory, image_at, key, locked, owned_file, private, reference, sync_directory,
    write_json,
)
from provision import check_work_drive, prepare, verify_work_file, work_path

_CURRENT = "guest.json"
_OWNER = "masc.mcp.owner_pid"
_WORKSPACE = "masc.mcp.base_path_hash"
_KEEPER = "masc.mcp.keeper"
_MIB = 1024 * 1024
_GENERATION_BYTES = 16


def _process(raw: object) -> vm.Process:
    fields = mapping(raw, "process")
    return vm.Process(positive(fields, "pid"), positive(fields, "ticks"), text(fields, "boot"))


@dataclass(frozen=True, slots=True)
class Guest:
    name: str
    generation: str
    labels: Mapping[str, str]
    image: str
    cpus: int
    memory_mib: int
    identity_revision: str
    fingerprint: str
    owner: vm.Process
    child: vm.Process | None

    @property
    def volume(self) -> Volume:
        return Volume(self.labels[_WORKSPACE], self.labels[_KEEPER])

    def run_dir(self, store: Path) -> Path:
        # Include the volume identity. A misplaced generation cannot name a
        # different Keeper's run directory. Leave room for Unix socket names.
        coordinate = self.volume.volume_owner + "\0" + self.generation
        return store / "r" / key(coordinate)[:2 * _GENERATION_BYTES]

    def save(self, slot: Path) -> None:
        write_json(slot / _CURRENT, {
            "name": self.name, "generation": self.generation, "labels": dict(self.labels),
            "image": self.image, "cpus": self.cpus, "memory_mib": self.memory_mib,
            "identity_revision": self.identity_revision, "fingerprint": self.fingerprint,
            "owner": asdict(self.owner), "child": asdict(self.child) if self.child else None,
        })

    def row(self, store: Path, *, running: bool, fresh: bool | None = None) -> dict[str, object]:
        row: dict[str, object] = {
            "id": self.name, "generation": self.generation, "vsock": str(self.run_dir(store) / "v"),
            "configuration": {
                "labels": dict(self.labels), "image": {"reference": self.image},
                "resources": {"cpus": self.cpus, "memoryInBytes": self.memory_mib * _MIB},
                "identity_revision": self.identity_revision,
            },
            "status": {"state": "running" if running else "stopped"},
        }
        return row if fresh is None else {**row, "fresh": fresh}


def _slot(store: Path, volume: Volume) -> Path:
    workspace = private(private(store / "guests") / volume.workspace)
    return private(workspace / key(volume.volume_owner))


def _load(slot: Path) -> Guest | None:
    try:
        source = owned_file(slot / _CURRENT)
    except FileNotFoundError:
        return None
    data = decode(source.read_text())
    if "child" not in data:
        raise Refusal("guest manifest missing process binding")
    guest = Guest(
        text(data, "name"), text(data, "generation"), label_map(data.get("labels")),
        reference(text(data, "image")), positive(data, "cpus"), positive(data, "memory_mib"),
        text(data, "identity_revision"), text(data, "fingerprint"),
        _process(data.get("owner")), _process(data["child"]) if data["child"] is not None else None,
    )
    if (key(guest.volume.volume_owner) != slot.name or guest.labels[_WORKSPACE] != slot.parent.name
            or len(guest.generation) != 2 * _GENERATION_BYTES
            or not re.fullmatch("[0-9a-f]+", guest.generation)
            or int(guest.labels[_OWNER]) != guest.owner.pid):
        raise Refusal("guest record does not match its work volume or server")
    return guest


def _require_owner(guest: Guest, owner_pid: int | None) -> None:
    # An explicit operator command may omit this precondition. Automated
    # teardown gives its own PID and cannot act for another live server.
    if owner_pid is None or guest.owner.pid == owner_pid:
        return
    with vm.pinned(guest.owner) as server:
        if server is not None:
            raise Refusal("another live MASC server owns this work disk")


def _event(run: Path, name: str) -> None:
    # Host lifecycle only. Guest serial output can contain credentials and
    # has no bound, so it must not become a host file.
    flags = os.O_WRONLY | os.O_APPEND | os.O_CREAT | os.O_NOFOLLOW | os.O_NONBLOCK
    with os.fdopen(os.open(run / "lifecycle.log", flags, 0o600), "a") as stream:
        if os.fstat(stream.fileno()).st_nlink != 1:
            raise Refusal("the guest lifecycle log is shared")
        print("Firecracker host:", name, file=stream)


@contextmanager
def _observe(store: Path, guest: Guest) -> Iterator[int | None]:
    run = guest.run_dir(store)
    with vm.pinned(guest.child) as fd:
        if fd is None:
            vm.verify_absent(run / "api")
            if guest.child is not None and check_work_drive(guest.volume, store):
                with vm.disk_lock(work_path(guest.volume, store)) as lease:
                    if lease is None:
                        raise Refusal("recorded process exited but work disk is still in use")
        else:
            directory(run)
            if guest.child is None or vm.api_state(run / "api", guest.generation, guest.child.pid) != vm.State.RUNNING:
                raise Refusal("cannot confirm the recorded Firecracker instance is running")
        yield fd


def _stop(run: Path, fd: int, *, force: bool) -> None:
    vm.terminate(fd, force=force)
    vm.verify_absent(run / "api")
    _event(run, "stopped")


def _discard(run: Path) -> None:
    try:
        directory(run)
    except FileNotFoundError:
        return
    shutil.rmtree(run)
    sync_directory(run.parent)


@contextmanager
def _writer(slot: Path) -> Iterator[Path]:
    with locked(slot):
        # No VMM ever opens this address. The next owner can discard an
        # interrupted preparation without making an assumption about a VM.
        staging = slot / "preparing"
        _discard(staging)
        try:
            yield staging
        finally:
            _discard(staging)


def _remove(slot: Path, run: Path) -> None:
    # Only a caller holding the slot after proving absence may unlink boot
    # material. Persistent work disks live outside this directory.
    _discard(run)
    (slot / _CURRENT).unlink()
    sync_directory(slot)


def ensure(store: Path, plan: BootPlan, command: tuple[str, ...]) -> dict[str, object]:
    image = image_at(store, plan.image)
    if image is None:
        raise Refusal("Firecracker image missing, run masc-firecracker image import")
    owner = vm.identity(int(plan.labels[_OWNER]))
    new = Guest(plan.name, secrets.token_hex(_GENERATION_BYTES), plan.labels, plan.image, plan.vcpu_count,
                plan.memory_mib, plan.identity_revision, plan.fingerprint, owner, None)
    run = new.run_dir(store)
    vm.check_socket_path(run / "v")
    private(run.parent)
    slot = _slot(store, new.volume)
    with _writer(slot) as staging:
        old = _load(slot)
        exists = check_work_drive(plan, store)
        if old is not None:
            _require_owner(old, owner.pid)
            if old.child is not None and not exists:
                raise Refusal("the recorded work volume is missing, refusing an empty replacement")
            previous = old.run_dir(store)
            with _observe(store, old) as fd:
                if fd is not None:
                    vm.verify_disk_in_use(work_path(plan, store))
                    if old.owner == owner and old.fingerprint == new.fingerprint:
                        (previous / "provision.ext4").unlink(missing_ok=True)
                        return old.row(store, running=True, fresh=False)
        if slot.stat().st_dev != run.parent.stat().st_dev or os.path.lexists(run):
            raise Refusal("cannot publish a new Firecracker run directory atomically")
        staging.mkdir(mode=0o700)
        _event(staging, "preparing guest disks")
        machine = prepare(plan, store, run, image.kernel, image.rootfs, run / "v", staging=staging)
        write_json(staging / "machine.json", machine)
        with vm.pinned(owner) as caller:
            if caller is None:
                raise Refusal("the requesting MASC server exited during guest preparation")
        if old is not None:
            with _observe(store, old) as fd:
                if fd is not None:
                    _stop(old.run_dir(store), fd, force=True)
            _remove(slot, old.run_dir(store))
        # Publish the recovery coordinate before the rename. No child
        # can open a work disk until launch publishes its PID and boot ID.
        new.save(slot)
        staging.rename(run)
        sync_directory(run.parent)
        sync_directory(slot)
        sync_directory(slot.parent)
        sync_directory(slot.parent.parent)
        sync_directory(store)
        launched = False
        try:
            vm.launch(command, run, new.generation, work_path(plan, store),
                      lambda child: replace(new, child=child).save(slot))
            launched = True
        finally:
            if not launched:
                failed = _load(slot)
                if failed is not None:
                    with _observe(store, failed) as current:
                        if current is None:
                            _remove(slot, run)
        # Firecracker has opened the read-only block device. It keeps its
        # descriptor and the last close now reclaims the credential bytes.
        (run / "provision.ext4").unlink()
        _event(run, "running")
        return new.row(store, running=True, fresh=True)


def _records(store: Path, workspace: str | None, name: str | None) -> Iterator[tuple[Path, Guest]]:
    private(store / "r")
    for root in sorted(private(store / "guests").iterdir()):
        if workspace is not None and root.name != workspace:
            continue
        for slot in sorted(directory(root).iterdir()):
            with locked(slot, shared=True):
                guest = _load(slot)
            if guest is not None and (name is None or guest.name == name):
                yield slot, guest


def _select(store: Path, workspace: str | None, name: str) -> tuple[Path, Guest] | None:
    matches = tuple(_records(store, workspace, name))
    if len(matches) > 1:
        raise Refusal("ambiguous guest name, specify --workspace")
    return matches[0] if matches else None


def inspect_guests(store: Path, workspace: str | None, name: str | None) -> list[dict[str, object]]:
    def read(slot: Path, guest: Guest) -> dict[str, object]:
        with locked(slot, shared=True):
            if guest != _load(slot):
                raise Refusal("guest changed while reading inventory")
            with _observe(store, guest) as fd:
                return guest.row(store, running=fd is not None)

    if name is None:
        return [read(slot, guest) for slot, guest in _records(store, workspace, None)]
    match = _select(store, workspace, name)
    return [] if match is None else [read(*match)]


def stop(store: Path, workspace: str | None, name: str, generation: str | None,
         *, owner_pid: int | None, delete: bool) -> None:
    match = _select(store, workspace, name)
    if match is None:
        return
    slot, guest = match
    with _writer(slot):
        if guest != _load(slot) or (generation is not None and generation != guest.generation):
            raise Refusal("guest generation changed, preserving the new guest")
        _require_owner(guest, owner_pid)
        run = guest.run_dir(store)
        with _observe(store, guest) as fd:
            if fd is not None:
                _stop(run, fd, force=delete)
        if delete:
            _remove(slot, run)


def delete_volume(store: Path, volume: Volume) -> None:
    slot = _slot(store, volume)
    with _writer(slot):
        if _load(slot) is not None:
            raise Refusal("remove the Keeper guest before deleting its work disk")
        if not check_work_drive(volume, store):
            return
        disk = work_path(volume, store)
        with vm.disk_lock(disk) as fd:
            if fd is None:
                raise Refusal("work disk is still in use")
            verify_work_file(volume, disk, fd)
            disk.unlink()
            sync_directory(disk.parent)


def logs(store: Path, workspace: str | None, name: str, tail: int) -> str:
    match = _select(store, workspace, name)
    if match is None:
        raise Refusal("no such Firecracker guest")
    slot, guest = match
    with locked(slot, shared=True):
        if guest != _load(slot):
            raise Refusal("guest changed while reading logs")
        with owned_file(directory(guest.run_dir(store)) / "lifecycle.log").open() as stream:
            return "".join(deque(stream, maxlen=tail))
