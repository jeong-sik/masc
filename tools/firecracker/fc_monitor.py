# pyright: strict
"""One read-only sample of the VMMs in a Linux account. Never lease a guest."""

from __future__ import annotations

from dataclasses import dataclass
import os
from pathlib import Path
import time

from boot_plan import Refusal
from fc_guest import Guest, guest_slots, load_guest
import fc_process as vm
from fc_store import directory, open_store


@dataclass(frozen=True, slots=True)
class Counters:
    at: float
    ticks: int
    rss: int

    @classmethod
    def read(cls, child: vm.Process) -> Counters:
        fields = vm.stat_fields(child.pid)
        if len(fields) < 24 - 2 or int(fields[22 - 3]) != child.ticks:
            raise Refusal("VMM changed during observation")
        # Linux /proc/PID/stat fields 14, 15 and 24, indexed from field 3.
        return cls(time.monotonic(), int(fields[14 - 3]) + int(fields[15 - 3]),
                   int(fields[24 - 3]) * os.sysconf("SC_PAGE_SIZE"))

    def cores_since(self, start: Counters) -> float | None:
        elapsed = self.at - start.at
        if elapsed <= 0 or self.ticks < start.ticks:
            return None
        return round((self.ticks - start.ticks) / os.sysconf("SC_CLK_TCK") / elapsed, 3)


@dataclass(frozen=True, slots=True)
class Sample:
    guest: Guest
    before: Counters | None

    @classmethod
    def begin(cls, guest: Guest) -> Sample:
        with vm.pinned(guest.child) as fd:
            if fd is None or guest.child is None:
                return cls(guest, None)
            try:
                return cls(guest, Counters.read(guest.child))
            except (OSError, ValueError):
                return cls(guest, None)

    def finish(self) -> dict[str, object]:
        guest = self.guest
        result: dict[str, object] = {
            "keeper": guest.volume.keeper, "id": guest.name, "generation": guest.generation,
            "state": "stopped", "cpus": guest.cpus, "memory": guest.memory_mib << 20,
        }
        # The PID, start time and boot ID name one VMM. Pin the same one again
        # before publishing any process measurements.
        with vm.pinned(guest.child) as fd:
            if fd is None or guest.child is None:
                return result
            measured: dict[str, object] = {}
            try:
                after = Counters.read(guest.child)
                uptime = float(Path("/proc/uptime").read_text().split()[0])
                age = int(uptime - guest.child.ticks / os.sysconf("SC_CLK_TCK"))
                measured.update(cpu_cores=after.cores_since(self.before) if self.before else None,
                                rss_bytes=after.rss, age_sec=max(0, age))
            except (OSError, ValueError):
                pass
            if not vm.exited(fd):
                result.update(measured, state="running")
        return result


def begin(workspace: str | None) -> list[Sample]:
    """Read the records and the processes they name. A launcher holds the lock of
    its slot until the VM is up, and a VMM can leave its API unanswered, so this
    takes no lock and asks no VMM. One slow VM would hide all the others."""
    try:
        store = open_store(create=False)
        directory(store / "guests")
    except FileNotFoundError:
        # A provisioned account might never have launched a VM.
        return []
    samples: list[Sample] = []
    for slot, volume in guest_slots(store, workspace, keeper=None, create=False):
        guest = load_guest(slot, expected=volume)
        if guest is not None:
            samples.append(Sample.begin(guest))
    return samples
