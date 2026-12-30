# pyright: strict
"""Persist only the Firecracker generation and the facts a later controller can verify."""
from __future__ import annotations

from collections.abc import Generator, Iterator, Mapping
from contextlib import contextmanager
from dataclasses import asdict, dataclass, fields
from pathlib import Path
import re
import secrets

from boot_plan import BootPlan, Refusal, Volume, label_map, mapping, positive, text
import fc_process as vm
from fc_store import decode, directory, key, owned_file, private, reference, write_json

CURRENT = "guest.json"
_OWNER = "masc.mcp.owner_pid"
_WORKSPACE = "masc.mcp.base_path_hash"
_KEEPER = "masc.mcp.keeper"
_MIB = 1024 * 1024
_GENERATION_BYTES = 16


def _process(raw: object) -> vm.Process:
    values = mapping(raw, "process")
    if set(values) != {field.name for field in fields(vm.Process)}:
        raise Refusal("unknown or missing process identity field")
    return vm.Process(positive(values, "pid"), positive(values, "ticks"), text(values, "boot"))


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
        write_json(slot / CURRENT, {
            "name": self.name, "generation": self.generation, "labels": dict(self.labels),
            "image": self.image, "cpus": self.cpus, "memory_mib": self.memory_mib,
            "identity_revision": self.identity_revision, "fingerprint": self.fingerprint,
            "owner": asdict(self.owner), "child": asdict(self.child) if self.child else None,
        })

    def row(self, store: Path, *, running: bool, fresh: bool | None = None) -> dict[str, object]:
        with vm.pinned(self.owner) as owner:
            owner_alive = owner is not None
        row: dict[str, object] = {
            "owner_alive": owner_alive,
            "id": self.name, "generation": self.generation, "vsock": str(self.run_dir(store) / "v"),
            "configuration": {
                "labels": dict(self.labels), "image": {"reference": self.image},
                "resources": {"cpus": self.cpus, "memoryInBytes": self.memory_mib * _MIB},
                "identity_revision": self.identity_revision,
            },
            "status": {"state": "running" if running else "stopped"},
        }
        return row if fresh is None else {**row, "fresh": fresh}


def slot_for(store: Path, volume: Volume) -> Path:
    workspace = private(private(store / "guests") / volume.workspace)
    return private(workspace / key(volume.volume_owner))


def load_guest(slot: Path, *, expected: Volume | None = None) -> Guest | None:
    try:
        source = owned_file(slot / CURRENT)
    except FileNotFoundError:
        return None
    data = decode(source.read_text())
    if set(data) != {field.name for field in fields(Guest)}:
        raise Refusal("unknown or missing guest record field")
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
    if expected is not None and guest.volume != expected:
        raise Refusal("guest record does not match the requested Keeper")
    return guest


def next_guest(plan: BootPlan) -> Guest:
    owner = vm.identity(int(plan.labels[_OWNER]))
    return Guest(plan.name, secrets.token_hex(_GENERATION_BYTES), plan.labels, plan.image,
                 plan.vcpu_count, plan.memory_mib, plan.identity_revision, plan.fingerprint,
                 owner, None)


@contextmanager
def observed_vmm(store: Path, guest: Guest) -> Generator[int | None, None, None]:
    """Check the boot, PID, start time, API peer and generation under the slot lock."""
    run = guest.run_dir(store)
    with vm.pinned(guest.child) as fd:
        if fd is None:
            vm.verify_absent(run / "api")
        else:
            directory(run)
            if guest.child is None or vm.api_state(run / "api", guest.generation, guest.child.pid) != vm.State.RUNNING:
                raise Refusal("cannot confirm the recorded Firecracker instance is running")
        yield fd


def guest_slots(store: Path, workspace: str | None,
                *, keeper: str | None, create: bool = True) -> Iterator[tuple[Path, Volume | None]]:
    """Find candidate directories without assuming which generation will be there."""
    ensure = private if create else directory
    ensure(store / "r")
    if keeper is not None:
        if workspace is None:
            raise Refusal("Keeper lookup requires a workspace")
        volume = Volume(workspace, keeper)
        try:
            root = directory(directory(store / "guests") / workspace)
            slot = directory(root / key(volume.volume_owner))
        except FileNotFoundError:
            return
        yield slot, volume
        return
    for root in sorted(ensure(store / "guests").iterdir()):
        if workspace is not None and root.name != workspace:
            continue
        for slot in sorted(directory(root).iterdir()):
            yield directory(slot), None


def orphan_candidates(store: Path, workspace: str) -> list[dict[str, str]]:
    """List candidates without taking a VM lock or probing a VMM API.

    A candidate is only a pointer. The caller separately verifies the
    current guest and requests deletion pinned to the same generation.
    """
    try:
        root = directory(directory(store / "guests") / workspace)
    except FileNotFoundError:
        return []
    result: list[dict[str, str]] = []
    for slot in sorted(root.iterdir()):
        try:
            guest = load_guest(directory(slot))
            if guest is None:
                continue
            with vm.pinned(guest.owner) as fd:
                if fd is None:
                    result.append({"keeper": guest.volume.keeper, "generation": guest.generation})
        except (OSError, ValueError, OverflowError, RecursionError):
            # Don't relay a malformed record or a host path. A damaged
            # neighbor must not hide recoverable guests in this workspace.
            result.append({"unreadable_slot": slot.name})
    return result


def select_guest(store: Path, workspace: str | None, name: str,
                 *, keeper: str | None = None) -> tuple[Path, Guest] | None:
    # Name lookups never wait for an unrelated Keeper's lock. The caller
    # must compare the selected record again under its own slot lock.
    match = None
    for slot, volume in guest_slots(store, workspace, keeper=keeper):
        guest = load_guest(slot, expected=volume)
        if guest is not None and guest.name == name:
            if match is not None:
                raise Refusal("ambiguous guest name, specify --workspace")
            match = slot, guest
    return match
