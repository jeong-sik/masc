"""Per-Keeper work disks sharing the job scheduler's physical capacity."""

from __future__ import annotations

from collections.abc import Iterator
from contextlib import contextmanager
from dataclasses import dataclass, replace
from enum import Enum, auto
from http.client import HTTPException
import logging
from threading import Condition, Thread
import time
from typing import Protocol

from boot_plan import Refusal
from compute_guest import GuestHandshakeTimeout, GuestTransportError, Profile, WorkspaceSyncFailed


@dataclass(frozen=True)
class Workspace:
    profile: str
    work_size: str
    idle_sec: int


class Backend(Protocol):
    identity: str

    def start_guest(self, name: str, profile: Profile, /) -> dict: ...
    def sync_guest(self, guest: dict, *, starting: bool) -> None: ...
    def release_guest(self, name: str, guest: dict | None, /) -> None: ...


class Budget(Protocol):
    profiles: dict[str, Profile]

    def workspace_headroom(self) -> tuple[int, int]: ...


@dataclass(frozen=True)
class PriorGuest:
    backend: Backend
    name: str
    guest: dict
    cpus: int
    memory_mib: int
    running: bool


class Phase(Enum):
    STARTING = auto()
    READY = auto()
    RELEASING = auto()
    UNCONFIRMED = auto()


@dataclass(frozen=True, eq=False)
class Idle:
    since: float


def flush_workspace(backend: Backend, name: str, guest: dict) -> bool:
    try:
        backend.sync_guest(guest, starting=False)
    except GuestHandshakeTimeout:
        # No command was sent. Keep the guest and retry the readiness check.
        raise
    except (GuestTransportError, WorkspaceSyncFailed) as error:
        # Keep the disk for recovery. Another sync can miss an error that the
        # filesystem already reported, so it cannot confirm this writeback.
        logging.warning("Workspace %s generation %s writeback unconfirmed: %s",
                        name, guest["generation"], error)
        return False
    return True


@dataclass
class Allocation:
    cpus: int
    memory_mib: int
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
        self.recoveries: list[Thread] = []

    def recover(self, prior: list[PriorGuest]):
        # Install every reservation before the job scheduler starts. A slow
        # release must not block unrelated guests or allow a second boot.
        with self.changed:
            for row in prior:
                entry = Allocation(row.cpus, row.memory_mib, Phase.RELEASING, row.guest, users=0)
                self.allocations[row.name] = entry
                thread = Thread(target=self._release, name="recover-" + row.name,
                                args=(row.name, entry, row.backend), kwargs={"flush": row.running})
                self.recoveries.append(thread)
                thread.start()

    def reserved(self) -> tuple[int, int]:
        return (sum(a.cpus for a in self.allocations.values()),
                sum(a.memory_mib for a in self.allocations.values()))

    def make_room(self, cpus: int, memory: int) -> bool:
        """Under the scheduler lock, ask only sufficiently many idle guests to yield."""
        idle = []
        for entry in self.allocations.values():
            if entry.phase == Phase.RELEASING:
                cpus -= entry.cpus
                memory -= entry.memory_mib
            elif entry.phase == Phase.READY and entry.idle is not None:
                idle.append((entry.idle.since, entry))
        victims = []
        for _, entry in sorted(idle, key=lambda pair: pair[0]):
            if cpus <= 0 and memory <= 0:
                break
            victims.append(entry)
            cpus -= entry.cpus
            memory -= entry.memory_mib
        if cpus > 0 or memory > 0:
            return False
        for entry in victims:
            entry.phase = Phase.RELEASING
        if victims:
            self.changed.notify_all()
        return True

    def _take(self, owner: str, spec: Workspace, budget: Budget) -> tuple[Allocation, Profile | None]:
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
                        return entry, None
                else:
                    profile = replace(budget.profiles[spec.profile], work_size=spec.work_size)
                    cpus, memory = budget.workspace_headroom()
                    if profile.cpus <= cpus and profile.memory_mib <= memory:
                        entry = Allocation(profile.cpus, profile.memory_mib)
                        self.allocations[owner] = entry
                        return entry, profile
                    if not self.make_room(profile.cpus - cpus, profile.memory_mib - memory):
                        raise Refusal("no capacity for a workspace while other work is active")
                self.changed.wait()
            raise Refusal("workspace service is stopping")

    def _release(self, name: str, entry: Allocation, backend: Backend, *, flush: bool):
        writeback_confirmed = None
        while True:
            try:
                if flush and entry.guest is not None:
                    writeback_confirmed = flush_workspace(backend, name, entry.guest)
                    flush = False
                backend.release_guest(name, entry.guest)
            except (GuestHandshakeTimeout, HTTPException, OSError, ValueError):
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
                if writeback_confirmed is False:
                    logging.warning("Workspace %s released with writeback unconfirmed, work disk retained", name)
                else:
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
            flush = entry.phase != Phase.STARTING
            entry.phase = Phase.RELEASING
        self._release(name, entry, backend, flush=flush)

    @contextmanager
    def lease(self, name: str, spec: Workspace, budget: Budget, backend: Backend) -> Iterator[dict]:
        entry, boot = self._take(name, spec, budget)
        try:
            if boot is not None:
                guest = backend.start_guest(name, boot)
                entry.guest = guest
                # Refuse an image without syncfs before the first write.
                backend.sync_guest(guest, starting=True)
                with self.changed:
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
                if entry.phase == Phase.READY:
                    entry.phase = Phase.RELEASING
            raise
        finally:
            self._return(name, spec, entry, backend)

    def close(self):
        with self.changed:
            self.stopping = True
            self.changed.notify_all()
