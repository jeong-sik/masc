"""Per-Keeper work disks sharing the job scheduler's physical capacity."""

from __future__ import annotations

from collections.abc import Iterator
from contextlib import contextmanager
from dataclasses import dataclass, replace
from enum import Enum, auto
from http.client import HTTPException
import logging
from threading import Condition
import time
from typing import Protocol

from boot_plan import Refusal
from compute_guest import GuestTransportError, Profile


@dataclass(frozen=True)
class Workspace:
    profile: str
    work_size: str
    idle_sec: int


class Backend(Protocol):
    identity: str

    def start_guest(self, name: str, profile: Profile, /) -> dict: ...
    def flush_work_disk(self, name: str, guest: dict, /) -> None: ...
    def release_guest(self, name: str, guest: dict | None, /) -> None: ...


class Budget(Protocol):
    profiles: dict[str, Profile]

    def free_resources(self) -> tuple[int, int]: ...


class Phase(Enum):
    STARTING = auto()
    READY = auto()
    RELEASING = auto()
    UNCONFIRMED = auto()


@dataclass(frozen=True, eq=False)
class Idle:
    since: float


@dataclass
class Allocation:
    profile: Profile
    phase: Phase = Phase.STARTING
    guest: dict | None = None
    users: int = 1
    # Each return supersedes the previous idle waiter, even if a call
    # connected and left before that waiter was scheduled again.
    idle: Idle | None = None


class Workspaces:
    """A returned SSH command leaves a warm guest until idle or under pressure.

    Use the Jobs condition for admission and handoff. Never hold it across
    a boot, a client request or a stop. Only the last returning request waits
    for idle, so no timer or lifecycle thread is needed per configured Keeper.
    """

    def __init__(self, changed: Condition):
        self.changed = changed
        self.allocations: dict[str, Allocation] = {}
        self.stopping = False

    def reserved(self) -> tuple[int, int]:
        return (sum(a.profile.cpus for a in self.allocations.values()),
                sum(a.profile.memory_mib for a in self.allocations.values()))

    def make_room(self, cpus: int, memory: int) -> bool:
        """Under the scheduler lock, ask only sufficiently many idle guests to yield."""
        idle = []
        for entry in self.allocations.values():
            if entry.phase == Phase.RELEASING:
                cpus -= entry.profile.cpus
                memory -= entry.profile.memory_mib
            elif entry.phase == Phase.READY and entry.idle is not None:
                idle.append((entry.idle.since, entry))
        victims = []
        for _, entry in sorted(idle, key=lambda pair: pair[0]):
            if cpus <= 0 and memory <= 0:
                break
            victims.append(entry)
            cpus -= entry.profile.cpus
            memory -= entry.profile.memory_mib
        if cpus > 0 or memory > 0:
            return False
        for entry in victims:
            entry.phase = Phase.RELEASING
        if victims:
            self.changed.notify_all()
        return True

    def _take(self, owner: str, spec: Workspace, budget: Budget) -> Allocation:
        with self.changed:
            while not self.stopping:
                entry = self.allocations.get(owner)
                if entry is not None:
                    if entry.phase == Phase.UNCONFIRMED:
                        raise Refusal("the previous workspace has not confirmed release")
                    if entry.phase == Phase.READY:
                        entry.users += 1
                        entry.idle = None
                        self.changed.notify_all()
                        return entry
                else:
                    profile = replace(budget.profiles[spec.profile], work_size=spec.work_size)
                    cpus, memory = budget.free_resources()
                    if profile.cpus <= cpus and profile.memory_mib <= memory:
                        entry = Allocation(profile)
                        self.allocations[owner] = entry
                        return entry
                    if not self.make_room(profile.cpus - cpus, profile.memory_mib - memory):
                        raise Refusal("no capacity for a workspace while other work is active")
                self.changed.wait()
            raise Refusal("workspace service is stopping")

    def _release(self, name: str, entry: Allocation, backend: Backend):
        if entry.guest is not None:
            try:
                backend.flush_work_disk(name, entry.guest)
            except (GuestTransportError, OSError, ValueError):
                logging.warning("Workspace %s work disk flush unconfirmed before release", name,
                                exc_info=True)
        while True:
            try:
                backend.release_guest(name, entry.guest)
            except (HTTPException, OSError, ValueError):
                logging.exception("Workspace %s release unconfirmed, retaining capacity", name)
                with self.changed:
                    entry.phase = Phase.UNCONFIRMED
                    self.changed.notify_all()
                    if self.changed.wait_for(lambda: self.stopping, timeout=2):
                        return
            else:
                with self.changed:
                    del self.allocations[name]
                    self.changed.notify_all()
                logging.info("Workspace %s released, work disk retained", name)
                return

    def _return(self, name: str, spec: Workspace, entry: Allocation, backend: Backend):
        with self.changed:
            entry.users -= 1
            if entry.users:
                return
            if entry.phase == Phase.READY:
                stamp = entry.idle = Idle(time.monotonic())
                self.changed.notify_all()
                self.changed.wait_for(
                    lambda: entry.idle is not stamp or entry.phase == Phase.RELEASING or self.stopping,
                    timeout=spec.idle_sec,
                )
                if entry.idle is not stamp:
                    return
            entry.phase = Phase.RELEASING
        self._release(name, entry, backend)

    @contextmanager
    def lease(self, name: str, spec: Workspace, budget: Budget, backend: Backend) -> Iterator[dict]:
        entry = self._take(name, spec, budget)
        try:
            if entry.phase == Phase.STARTING:
                guest = backend.start_guest(name, entry.profile)
                with self.changed:
                    entry.guest = guest
                    entry.phase = Phase.READY
                    self.changed.notify_all()
                logging.info("Workspace %s started generation %s", name, guest["generation"])
            if entry.guest is None:
                raise Refusal("workspace launch did not return a guest")
            yield entry.guest
        except GuestTransportError:
            # Retire a broken generation only after any other borrowers leave.
            # A later SSH channel can boot again. Never replay this request.
            with self.changed:
                entry.phase = Phase.RELEASING
            raise
        finally:
            self._return(name, spec, entry, backend)

    def close(self):
        with self.changed:
            self.stopping = True
            self.changed.notify_all()
