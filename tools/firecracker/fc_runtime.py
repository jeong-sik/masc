# pyright: strict
"""Serialize by work volume, so even two network modes cannot open it together."""
from __future__ import annotations

from collections import deque
from collections.abc import Iterator, Mapping
from contextlib import contextmanager
from dataclasses import asdict, dataclass, replace
from pathlib import Path
import re
import secrets
import shutil

from boot_plan import BootPlan, label_map, mapping, positive, text
import fc_process as vm
from fc_store import (
    decode, directory, image_at, key, locked, owned_file, private, reference, sync_directory,
    write_json,
)
from provision import check_work_drive, prepare, work_path

_CURRENT = "guest.json"
_OWNER = "masc.mcp.owner_pid"
_WORKSPACE = "masc.mcp.base_path_hash"
_KEEPER = "masc.mcp.keeper"
_MIB = 1024 * 1024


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
    def slot_key(self) -> str:
        return key(self.labels[_WORKSPACE] + "/" + self.labels[_KEEPER])

    def run_dir(self, store: Path) -> Path:
        # Include the volume identity. A misplaced generation cannot name a
        # different Keeper's run directory. Leave room for Unix socket names.
        return store / "r" / key(self.slot_key + self.generation)[:32]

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


def _load(slot: Path) -> Guest | None:
    try:
        source = owned_file(slot / _CURRENT)
    except FileNotFoundError:
        return None
    data = decode(source.read_text())
    if "child" not in data:
        raise ValueError("guest manifest missing process binding")
    guest = Guest(
        text(data, "name"), text(data, "generation"), label_map(data.get("labels")),
        reference(text(data, "image")), positive(data, "cpus"), positive(data, "memory_mib"),
        text(data, "identity_revision"), text(data, "fingerprint"),
        _process(data.get("owner")), _process(data["child"]) if data["child"] is not None else None,
    )
    if (guest.slot_key != slot.name or guest.labels[_WORKSPACE] != slot.parent.name
            or not re.fullmatch("[0-9a-f]{32}", guest.generation)
            or int(guest.labels[_OWNER]) != guest.owner.pid):
        raise ValueError("guest record does not match its work volume or server")
    return guest


def _event(run: Path, name: str) -> None:
    # Host lifecycle only. Guest serial output can contain credentials and
    # has no bound, so it must not become a host file.
    with (run / "lifecycle.log").open("a") as stream:
        print("Firecracker host:", name, file=stream)


@contextmanager
def _observe(run: Path, guest: Guest) -> Iterator[int | None]:
    with vm.pinned(guest.child) as fd:
        if fd is None:
            vm.verify_absent(run / "api")
        else:
            directory(run)
            if guest.child is None or vm.api_state(run / "api", guest.generation, guest.child.pid) != vm.State.RUNNING:
                raise ValueError("cannot confirm the recorded Firecracker instance is running")
        yield fd


def _stop(run: Path, fd: int, *, force: bool) -> None:
    vm.terminate(fd, force=force)
    vm.verify_absent(run / "api")
    _event(run, "stopped")


def _remove(slot: Path, run: Path) -> None:
    # Only a caller holding the slot after proving absence may unlink boot
    # material. Persistent work disks live outside this directory.
    try:
        directory(run)
    except FileNotFoundError:
        pass
    else:
        shutil.rmtree(run)
        sync_directory(run.parent)
    (slot / _CURRENT).unlink()
    sync_directory(slot)


def ensure(store: Path, plan: BootPlan, command: tuple[str, ...]) -> dict[str, object]:
    image = image_at(store, plan.image)
    if image is None:
        raise ValueError("Firecracker image missing, run masc-firecracker image import")
    owner = vm.identity(int(plan.labels[_OWNER]))
    new = Guest(plan.name, secrets.token_hex(16), plan.labels, plan.image, plan.vcpu_count,
                plan.memory_mib, plan.identity_revision, plan.fingerprint, owner, None)
    run = new.run_dir(store)
    vm.check_socket_path(run / "v")
    private(run.parent)
    workspace = private(private(store / "guests") / plan.workspace)
    slot = private(workspace / new.slot_key)
    with locked(slot):
        old = _load(slot)
        exists = check_work_drive(plan, store)
        if old is not None:
            if old.child is not None and not exists:
                raise ValueError("the recorded work volume is missing, refusing an empty replacement")
            previous = old.run_dir(store)
            with _observe(previous, old) as fd:
                if fd is not None:
                    vm.verify_disk_in_use(work_path(plan, store))
                    if old.owner == owner and old.fingerprint == new.fingerprint:
                        (previous / "provision.ext4").unlink(missing_ok=True)
                        return old.row(store, running=True, fresh=False)
                    if old.owner != owner:
                        with vm.pinned(old.owner) as server:
                            if server is not None:
                                raise ValueError("another live MASC server owns this work disk")
                    _stop(previous, fd, force=True)
            _remove(slot, previous)
        run.mkdir(mode=0o700)
        sync_directory(run.parent)
        # Record the directory before writing any credential. Recovery of
        # an interrupted preparation sees child=None, never a runnable guest.
        new.save(slot)
        sync_directory(slot.parent)
        sync_directory(workspace.parent)
        sync_directory(store)
        _event(run, "preparing guest disks")
        launched = False
        try:
            machine = prepare(plan, store, run, image.kernel, image.rootfs, run / "v")
            write_json(run / "machine.json", machine)
            vm.launch(command, run, new.generation, work_path(plan, store),
                      lambda child: replace(new, child=child).save(slot))
            launched = True
        finally:
            if not launched:
                failed = _load(slot)
                if failed is not None:
                    with _observe(run, failed) as current:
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
        raise ValueError("ambiguous guest name, specify --workspace")
    return matches[0] if matches else None


def inspect_guests(store: Path, workspace: str | None, name: str | None) -> list[dict[str, object]]:
    def read(slot: Path, guest: Guest) -> dict[str, object]:
        with locked(slot, shared=True):
            if guest != _load(slot):
                raise ValueError("guest changed while reading inventory")
            with _observe(guest.run_dir(store), guest) as fd:
                return guest.row(store, running=fd is not None)

    if name is None:
        return [read(slot, guest) for slot, guest in _records(store, workspace, None)]
    match = _select(store, workspace, name)
    return [] if match is None else [read(*match)]


def stop(store: Path, workspace: str | None, name: str, generation: str | None, *, delete: bool) -> None:
    match = _select(store, workspace, name)
    if match is None:
        return
    slot, guest = match
    with locked(slot):
        if guest != _load(slot) or (generation is not None and generation != guest.generation):
            raise ValueError("guest generation changed, preserving the new guest")
        run = guest.run_dir(store)
        with _observe(run, guest) as fd:
            if fd is not None:
                _stop(run, fd, force=delete)
        if delete:
            _remove(slot, run)


def logs(store: Path, workspace: str | None, name: str, tail: int) -> str:
    match = _select(store, workspace, name)
    if match is None:
        raise ValueError("no such Firecracker guest")
    slot, guest = match
    with locked(slot, shared=True):
        if guest != _load(slot):
            raise ValueError("guest changed while reading logs")
        with owned_file(directory(guest.run_dir(store)) / "lifecycle.log").open() as stream:
            return "".join(deque(stream, maxlen=tail))
