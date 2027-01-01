"""Per-Keeper work disks sharing the job scheduler's physical capacity."""

from __future__ import annotations

from collections.abc import Callable, Iterator
from contextlib import contextmanager
from dataclasses import dataclass, field, replace
from enum import Enum, auto
from http.client import HTTPException
import logging
import select
import socket
from threading import Condition, Thread, current_thread
import time
from typing import Protocol

from boot_plan import Refusal
from compute_guest import (Cancellation, Cancelled, GuestHandshakeTimeout, GuestTransportError, Profile,
                           WorkspaceSyncFailed)
from workspace_history import History


@dataclass(frozen=True)
class Workspace:
    profile: str
    work_size: str
    idle_sec: int


class Backend(Protocol):
    identity: str
    silence_sec: int

    def start_guest(self, name: str, profile: Profile, caller: Cancellation, /) -> dict: ...
    def sync_guest(self, guest: dict, *, caller: Cancellation, within: float | None) -> None:
        """The guest has [within] to say hello. None for one that starts: until its VM ends."""
        ...

    def release_guest(self, name: str, guest: dict | None, /, *, save: bool) -> None:
        """[save] has the guest put what programs wrote since the last command on its disk first."""
        ...


@dataclass(frozen=True)
class Headroom:
    cpus: int
    memory_mib: int
    # At least one earlier owner fits in capacity already returned, even
    # if its thread has not yet got the scheduler lock to claim it.
    waiter_can_start: bool


class Budget(Protocol):
    profiles: dict[str, Profile]
    max_queued: int

    def workspace_headroom(self, *, before: str | None = None) -> Headroom: ...


class Caller(Cancellation):
    """The forced command closes this socket when its SSH client goes away."""

    def __init__(self, client: socket.socket):
        super().__init__()
        self.client = client
        self.poller = select.poll()
        self.poller.register(client, 0)

    def check(self):
        super().check()
        if self.poller.poll(0):
            raise Cancelled()


@dataclass
class Pending:
    profile: str
    callers: set[Caller] = field(default_factory=set)
    since: float = field(default_factory=time.monotonic)


class SchedulerChanges(Condition):
    """One wakeup for job threads and clients waiting on a socket hangup."""

    def __init__(self):
        super().__init__()
        self.signals: set[socket.socket] = set()

    def notify_all(self):
        super().notify_all()
        for signal in self.signals:
            signal.close()
        self.signals.clear()

    def wait_connected(self, caller: Caller):
        # Called with the scheduler lock held once. Register before unlocking:
        # a change in the gap before poll() still leaves a hangup. Neither
        # socket carries input before handoff. No timer or watcher thread.
        reader, signal = socket.socketpair()
        with reader, signal:
            poller = select.poll()
            poller.register(caller.client, 0)
            poller.register(reader, 0)
            self.signals.add(signal)
            self.release()
            try:
                poller.poll()
            finally:
                self.acquire()
                self.signals.discard(signal)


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


class Writeback(Enum):
    NOT_REQUIRED = auto()
    CONFIRMED = auto()
    UNCONFIRMED = auto()


def flush_workspace(backend: Backend, name: str, guest: dict, within: float) -> Writeback:
    try:
        backend.sync_guest(guest, caller=Cancellation(), within=within)
    except (GuestTransportError, WorkspaceSyncFailed, OSError) as error:
        # Another syncfs on a new descriptor can succeed after an I/O
        # error without recovering the lost data. Never clear this result.
        logging.warning("Workspace %s generation %s writeback unconfirmed: %s",
                        name, guest["generation"], error)
        return Writeback.UNCONFIRMED
    return Writeback.CONFIRMED


@dataclass
class Silence:
    """How long requests have waited for the guest's hello since it last answered.

    Each can leave before it comes, and the next one goes on from there. Time
    in which nobody waits does not count."""

    waited: float = 0
    waiting: int = 0
    since: float = 0

    def so_far(self) -> float:
        return self.waited + (time.monotonic() - self.since if self.waiting else 0)

    def enter(self):
        self.waited, self.since = self.so_far(), time.monotonic()
        self.waiting += 1

    def leave(self):
        self.waited, self.since = self.so_far(), time.monotonic()
        self.waiting -= 1

    def end(self):
        self.waited, self.since = 0, time.monotonic()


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
    busy_since: float | None = None
    tickets: set[str] = field(default_factory=set)
    last_ticket: str | None = None
    terminal: bool = False
    silence: Silence = field(default_factory=Silence)
    # Everyone who waits for the guest while it is STARTING.
    callers: list[Cancellation] = field(default_factory=list)

    @contextmanager
    def awaited_by(self, caller: Cancellation) -> Iterator[None]:
        self.callers.append(caller)
        try:
            yield
        finally:
            self.callers.remove(caller)


class Boot(Cancellation):
    """Cancelled once nobody waits for the guest any more, or the service stops.

    The request that started the boot can leave first. Another one that waits
    for the same guest then keeps it."""

    def __init__(self, workspaces: Workspaces, entry: Allocation):
        super().__init__()
        self.workspaces = workspaces
        self.entry = entry

    def check(self):
        super().check()
        with self.workspaces.changed:
            if self.workspaces.stopping:
                raise Cancelled()
            for caller in self.entry.callers:
                try:
                    caller.check()
                except Cancelled:
                    continue
                return
        raise Cancelled()


class Workspaces:
    """A returned SSH command leaves a warm guest until idle or under pressure.

    Use the Jobs condition for admission and handoff. Never hold it across
    a boot, a client request or a stop. Only the last returning request waits
    for idle, so no timer or lifecycle thread is needed per configured Keeper.
    """

    def __init__(self, changed: SchedulerChanges, history: History):
        self.changed = changed
        self.history = history
        self.allocations: dict[str, Allocation] = {}
        self.waiting: dict[str, Pending] = {}
        self.stopping = False
        self.recoveries: set[Thread] = set()

    def _recover_async(self, name: str, entry: Allocation, backend: Backend, *, flush: bool):
        # Called under the condition. The reservation stays visible while a
        # recovery runs, without tying an SSH request to its retry loop.
        def recover():
            try:
                self._release(name, entry, backend, flush=flush)
            finally:
                with self.changed:
                    self.recoveries.discard(current_thread())
                    self.changed.notify_all()

        thread = Thread(target=recover, name="recover-" + name)
        thread.start()
        self.recoveries.add(thread)

    def wait_for_recovery(self):
        with self.changed:
            self.changed.wait_for(lambda: not self.recoveries)

    def recover(self, prior: list[PriorGuest]):
        # Install every reservation before the job scheduler starts. A slow
        # release must not block unrelated guests or allow a second boot.
        with self.changed:
            for row in prior:
                entry = Allocation(row.cpus, row.memory_mib, Phase.RELEASING, row.guest, users=0)
                self.allocations[row.name] = entry
                self._recover_async(row.name, entry, row.backend, flush=row.running)

    def reserved(self) -> tuple[int, int]:
        return (sum(a.cpus for a in self.allocations.values()),
                sum(a.memory_mib for a in self.allocations.values()))

    def activity(self, *, include_tickets: bool = False) -> dict[str, dict]:
        """Only READY leases have a known channel count or a live idle timer."""
        with self.changed:
            now = time.monotonic()
            return {
                entry.guest["generation"]: {
                    "users": entry.users,
                    "idle_for_sec": int(now - entry.idle.since) if entry.idle else None,
                    **({"terminal": True} if entry.terminal else {}),
                    **({"tickets": sorted(entry.tickets), "last_ticket": entry.last_ticket}
                       if include_tickets else {}),
                }
                for entry in self.allocations.values()
                if entry.phase == Phase.READY and entry.guest is not None
            }

    def ask(self, name: str, limit: float, greet: Callable[[float], None]):
        """Have [greet] wait for the guest's hello, for as long as it is given. It gives
        up once requests have waited [limit] in all since the guest last answered
        any of them. A lease pins the allocation until return."""
        with self.changed:
            silence = self.allocations[name].silence
            silence.enter()
        heard = False
        try:
            while not heard:
                with self.changed:
                    left = limit - silence.so_far()
                try:
                    greet(left)
                    heard = True
                except GuestHandshakeTimeout:
                    with self.changed:
                        # Another request can have heard from it meanwhile.
                        if silence.so_far() >= limit:
                            raise
        finally:
            with self.changed:
                silence.leave()
                if heard:
                    silence.end()

    def heard(self, name: str):
        with self.changed:
            self.allocations[name].silence.end()

    @contextmanager
    def granted(self, name: str, *, delay: float, probe: bool, ticket: str | None) -> Iterator[None]:
        """Only after a descriptor handoff. A lease pins the allocation until return."""
        with self.changed:
            entry = self.allocations[name]
            if not probe:
                entry.last_ticket = ticket
                if ticket is not None:
                    entry.tickets.add(ticket)
            self.history.handoff(delay, probe=probe)
        try:
            yield
        finally:
            if ticket is not None:
                with self.changed:
                    entry.tickets.discard(ticket)

    def history_view(self) -> dict | None:
        now = time.monotonic()
        return self.history.snapshot(
            (now - since, entry.idle is not None) for entry in self.allocations.values()
            if entry.phase == Phase.READY
            and (since := entry.idle.since if entry.idle else entry.busy_since) is not None
        )

    def _release_ready(self, entry: Allocation):
        if entry.phase == Phase.READY:
            start = entry.idle.since if entry.idle else entry.busy_since
            if start is not None:
                self.history.span(time.monotonic() - start, idle=entry.idle is not None)
        entry.phase = Phase.RELEASING

    def reclaimable(self) -> tuple[int, int]:
        entries = [a for a in self.allocations.values()
                   if a.phase == Phase.RELEASING or (a.phase == Phase.READY and a.idle is not None)]
        return sum(a.cpus for a in entries), sum(a.memory_mib for a in entries)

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
            self._release_ready(entry)
        if victims:
            self.changed.notify_all()
        return True

    def pending_profiles(self, before: str | None) -> Iterator[str]:
        """In arrival order, one cold start per owner, up to the caller's turn."""
        for owner, pending in self.waiting.items():
            if owner == before:
                break
            yield pending.profile

    @contextmanager
    def _admission(self, owner: str, caller: Caller):
        with self.changed:
            try:
                yield
            finally:
                pending = self.waiting.get(owner)
                if pending is not None and caller in pending.callers:
                    pending.callers.remove(caller)
                    if not pending.callers:
                        del self.waiting[owner]
                        logging.info("Workspace %s left the capacity queue after %.3fs without starting",
                                     owner, time.monotonic() - pending.since)
                        self.changed.notify_all()

    def _take(self, owner: str, spec: Workspace, budget: Budget, caller: Caller,
              terminal_generation: str | None) -> tuple[Allocation, Profile | None]:
        with self._admission(owner, caller):
            while not self.stopping:
                # Its client can leave while it waits. Do not boot for nobody.
                caller.check()
                entry = self.allocations.get(owner)
                # The operator confirmed this boot only. Never wait for
                # another boot, create a guest, or evict a different VM.
                if terminal_generation is not None:
                    if (entry is None or entry.phase != Phase.READY or entry.guest is None
                            or entry.guest["generation"] != terminal_generation or entry.terminal):
                        raise Refusal("terminal requires the selected running workspace and a free console")
                if entry is not None:
                    if entry.phase == Phase.UNCONFIRMED:
                        raise Refusal("the previous workspace has not confirmed release")
                    if entry.phase == Phase.READY:
                        if entry.idle is not None:
                            entry.busy_since = time.monotonic()
                            self.history.span(entry.busy_since - entry.idle.since, idle=True)
                        entry.users += 1
                        if terminal_generation is not None:
                            entry.terminal = True
                        entry.idle = None
                        self.changed.notify_all()
                        return entry, None
                    # Waiting for our own boot or disk to settle does not
                    # compete with owners that need another VM.
                    with entry.awaited_by(caller):
                        self.changed.wait_connected(caller)
                    continue
                profile = replace(budget.profiles[spec.profile], work_size=spec.work_size)
                room = budget.workspace_headroom(before=owner)
                if profile.cpus <= room.cpus and profile.memory_mib <= room.memory_mib:
                    pending = self.waiting.pop(owner, None)
                    if pending is not None:
                        logging.info("Workspace %s got capacity after %.3fs in queue",
                                     owner, time.monotonic() - pending.since)
                    entry = Allocation(profile.cpus, profile.memory_mib)
                    self.allocations[owner] = entry
                    self.changed.notify_all()
                    return entry, profile
                # One place per Keeper until the last client leaves or
                # someone starts the shared VM. No command input is stored.
                pending = self.waiting.get(owner)
                if pending is None:
                    if len(self.waiting) >= budget.max_queued:
                        # A disk return wakes its own clients and the
                        # queue together. Let the owner that fits leave
                        # the queue first, regardless of wakeup order.
                        # No extra entry and no reservation on its behalf.
                        if room.waiter_can_start:
                            self.changed.wait_connected(caller)
                            continue
                        raise Refusal("workspace request queue is full")
                    pending = self.waiting[owner] = Pending(spec.profile)
                    logging.info("Workspace %s waiting for capacity (%d Keepers queued, limit %d)",
                                 owner, len(self.waiting), budget.max_queued)
                pending.callers.add(caller)
                self.make_room(profile.cpus - room.cpus, profile.memory_mib - room.memory_mib)
                self.changed.wait_connected(caller)
            raise Refusal("workspace service is stopping")

    def _release(self, name: str, entry: Allocation, backend: Backend, *, flush: bool):
        # Sync already has its own deadline. Only repeat
        # the generation-pinned teardown if its result was unconfirmed.
        left = backend.silence_sec - entry.silence.so_far()
        if entry.guest is None or not flush:
            writeback = Writeback.NOT_REQUIRED
        elif left <= 0:
            # Requests have already waited that long for an answer.
            writeback = Writeback.UNCONFIRMED
        else:
            writeback = flush_workspace(backend, name, entry.guest, left)
        while True:
            try:
                # Asking a guest that did not manage to sync only takes as long again.
                backend.release_guest(name, entry.guest, save=writeback == Writeback.CONFIRMED)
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
                if writeback == Writeback.UNCONFIRMED:
                    logging.warning("Workspace %s released with writeback unconfirmed, inspect the work disk", name,
                                    extra={"writeback": writeback})
                else:
                    logging.info("Workspace %s released, work disk retained", name)
                return

    def _return(self, name: str, spec: Workspace, entry: Allocation, backend: Backend, *, terminal: bool):
        with self.changed:
            if terminal:
                entry.terminal = False
            entry.users -= 1
            if entry.users:
                return
            if entry.phase != Phase.READY:
                flush = entry.phase != Phase.STARTING
                entry.phase = Phase.RELEASING
                self._recover_async(name, entry, backend, flush=flush)
                return
            stamp = entry.idle = Idle(time.monotonic())
            if entry.busy_since is not None:
                self.history.span(stamp.since - entry.busy_since, idle=False)
                entry.busy_since = None
            self.changed.notify_all()
            self.changed.wait_for(
                lambda: entry.idle is not stamp or entry.phase == Phase.RELEASING or self.stopping,
                timeout=spec.idle_sec,
            )
            if entry.idle is not stamp:
                return
            self._release_ready(entry)
        self._release(name, entry, backend, flush=True)

    @contextmanager
    def lease(self, name: str, spec: Workspace, budget: Budget, backend: Backend, caller: Caller, *,
              terminal_generation: str | None = None) -> Iterator[dict]:
        entry, boot = self._take(name, spec, budget, caller, terminal_generation)
        try:
            if boot is not None:
                with entry.awaited_by(caller):
                    waiting = Boot(self, entry)
                    guest = backend.start_guest(name, boot, waiting)
                    entry.guest = guest
                    # Refuse an image without syncfs before the first write.
                    backend.sync_guest(guest, caller=waiting, within=None)
                with self.changed:
                    entry.phase = Phase.READY
                    entry.busy_since = time.monotonic()
                    self.history.booted()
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
                    self._release_ready(entry)
            raise
        finally:
            self._return(name, spec, entry, backend, terminal=terminal_generation is not None)

    def close(self):
        with self.changed:
            self.stopping = True
            self.changed.notify_all()
