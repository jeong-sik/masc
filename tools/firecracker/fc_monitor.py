# pyright: strict
"""One read-only sample of the VMMs in a Linux account. Never lease a guest."""

from __future__ import annotations

from dataclasses import dataclass
import os
from pathlib import Path
import time

from boot_plan import Refusal
from fc_guest import CURRENT, Guest, guest_slots, load_guest, observed_vmm
import fc_process as vm
from fc_store import directory, locked, open_store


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
    running: bool
    before: Counters | None

    @classmethod
    def begin(cls, store: Path, guest: Guest) -> Sample:
        with observed_vmm(store, guest) as fd:
            if fd is None or guest.child is None:
                return cls(guest, False, None)
            try:
                before = Counters.read(guest.child)
            except (OSError, ValueError):
                before = None
            if vm.exited(fd):
                raise Refusal("VMM exited during observation")
            return cls(guest, True, before)

    def finish(self) -> dict[str, object]:
        guest = self.guest
        result: dict[str, object] = {
            "keeper": guest.volume.keeper, "id": guest.name, "generation": guest.generation,
            "state": "running" if self.running else "stopped",
            "cpus": guest.cpus, "memory": guest.memory_mib << 20,
        }
        child = guest.child
        if not self.running or child is None:
            return result
        # Never hold a slot lock across the sampling interval. Re-pin the
        # same VMM before publishing any process measurements.
        with vm.pinned(child) as fd:
            if fd is None:
                raise Refusal("VMM replaced during observation")
            try:
                after = Counters.read(child)
                uptime = float(Path("/proc/uptime").read_text().split()[0])
                result.update(cpu_cores=after.cores_since(self.before) if self.before else None,
                              rss_bytes=after.rss, age_sec=max(0, int(uptime - child.ticks / os.sysconf("SC_CLK_TCK"))))
            except (OSError, ValueError):
                pass
            if vm.exited(fd):
                raise Refusal("VMM exited during observation")
        return result


def begin(workspace: str | None) -> list[Sample]:
    try:
        store = open_store(create=False)
        directory(store / "guests")
    except FileNotFoundError:
        # A provisioned account might never have launched a VM.
        return []
    samples: list[Sample] = []
    for slot, volume in guest_slots(store, workspace, keeper=None, create=False):
        try:
            (slot / CURRENT).lstat()
        except FileNotFoundError:
            continue
        with locked(slot, shared=True):
            guest = load_guest(slot, expected=volume)
            if guest:
                samples.append(Sample.begin(store, guest))
    return samples
