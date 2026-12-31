# pyright: strict
"""Serialize by work volume, so even two network modes cannot open it together."""
from __future__ import annotations

from collections import deque
from collections.abc import Iterator
from contextlib import contextmanager
from dataclasses import replace
import os
from pathlib import Path
import shutil
import sys

from boot_plan import BootPlan, Refusal, Volume
from fc_guest import CURRENT, Guest, guest_slots, load_guest, next_guest, observed_vmm, select_guest, slot_for
import fc_policy
import fc_process as vm
from fc_store import directory, image_at, locked, owned_file, private, sync_directory, tap_lease, write_json
from provision import check_work_drive, prepare, verify_work_file, work_path

_VSOCK = "v"


def _verify_route(plan: BootPlan, run: Path) -> None:
    tap = plan.tap
    if tap is not None:
        tap.verify()
    if isinstance(plan.network, fc_policy.Policy) and not plan.network.connected_to(run / _VSOCK):
        raise Refusal("Firecracker policy listener changed or is no longer available")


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
    with observed_vmm(store, guest) as fd:
        if fd is None and guest.child is not None and check_work_drive(guest.volume, store):
            with vm.disk_lock(work_path(guest.volume, store)) as lease:
                if lease is None:
                    raise Refusal("recorded process exited but work disk is still in use")
        yield fd


def _stop(run: Path, fd: int, *, force: bool, save_within: float | None) -> None:
    # The guest gets no shutdown, and a program that a command left behind can
    # have written since the last command ended. A guest that has just been
    # found silent gets no time to save, and is not asked.
    try:
        if save_within != 0:
            vm.save_work_disk(run / _VSOCK, save_within)
    except (OSError, Refusal) as error:
        print(f"masc-firecracker: stopping a VM whose work disk was not saved: {error}", file=sys.stderr)
    finally:
        # An agent that does not answer must not keep its VM running, also
        # when whoever waits for this process ends it.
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
    (slot / CURRENT).unlink()
    sync_directory(slot)


def ensure(store: Path, plan: BootPlan, command: tuple[str, ...],
           *, replace_generation: str | None = None, save_within: float | None = None) -> dict[str, object]:
    image = image_at(store, plan.image)
    if image is None:
        raise Refusal("Firecracker image missing, run masc-firecracker image import")
    new = next_guest(plan)
    run = new.run_dir(store)
    vm.check_socket_path(run / _VSOCK)
    private(run.parent)
    slot = slot_for(store, new.volume)
    with _writer(slot) as pending, tap_lease(store, plan.tap, plan.volume_owner) as tap_fd:
        old = load_guest(slot)
        if replace_generation is not None and (old is None or old.generation != replace_generation):
            raise Refusal("guest changed since the failed agent check")
        exists = check_work_drive(plan, store)
        if old is not None:
            _require_owner(old, new.owner.pid)
            if old.child is not None and not exists:
                raise Refusal("the recorded work volume is missing, refusing an empty replacement")
            previous = old.run_dir(store)
            with _observe(store, old) as fd:
                if fd is not None:
                    vm.verify_disk_in_use(work_path(plan, store))
                    if (replace_generation is None and old.owner == new.owner
                            and old.fingerprint == new.fingerprint):
                        _verify_route(plan, previous)
                        (previous / "provision.ext4").unlink(missing_ok=True)
                        return old.row(store, running=True, fresh=False)
        if slot.stat().st_dev != run.parent.stat().st_dev or os.path.lexists(run):
            raise Refusal("cannot publish a new Firecracker run directory atomically")
        # If the launcher dies while mke2fs is still alive, that child must
        # never resolve an old argument to the next generation's files.
        pending.mkdir(mode=0o700)
        staging = pending / new.generation
        staging.mkdir(mode=0o700)
        _event(staging, "preparing guest disks")
        if isinstance(plan.network, fc_policy.Policy):
            fc_policy.link(staging / _VSOCK).symlink_to(plan.network.socket)
        machine = prepare(plan, store, run, image.kernel, image.rootfs, run / _VSOCK, staging=staging)
        write_json(staging / "machine.json", machine)
        with vm.pinned(new.owner) as caller:
            if caller is None:
                raise Refusal("the requesting MASC server exited during guest preparation")
        # Recheck after both disk formatting and the old VMM's API round trip.
        if old is None:
            _verify_route(plan, staging)
        else:
            with _observe(store, old) as fd:
                _verify_route(plan, staging)
                if fd is not None:
                    _stop(old.run_dir(store), fd, force=True, save_within=save_within)
            _remove(slot, old.run_dir(store))
        # Publish the recovery coordinate before the rename. No child
        # can open a work disk until launch publishes its PID and boot ID.
        new.save(slot)
        staging.rename(run)
        sync_directory(run.parent)
        sync_directory(pending)
        sync_directory(slot.parent)
        sync_directory(slot.parent.parent)
        sync_directory(store)
        launched = False
        try:
            vm.launch(command, run, new.generation, work_path(plan, store),
                      lambda child: replace(new, child=child).save(slot), tap_fd=tap_fd)
            launched = True
        finally:
            if not launched:
                failed = load_guest(slot)
                if failed is not None:
                    with _observe(store, failed) as current:
                        if current is None:
                            _remove(slot, run)
        # Firecracker has opened the read-only block device. It keeps its
        # descriptor and the last close now reclaims the credential bytes.
        (run / "provision.ext4").unlink()
        _event(run, "running")
        return new.row(store, running=True, fresh=True)


def inspect_guests(store: Path, workspace: str | None, name: str | None,
                   *, keeper: str | None = None) -> list[dict[str, object]]:
    def observe(guest: Guest) -> dict[str, object]:
        with _observe(store, guest) as fd:
            return guest.row(store, running=fd is not None)

    if name is not None:
        match = select_guest(store, workspace, name, keeper=keeper)
        if match is None:
            return []
        slot, selected = match
        with locked(slot, shared=True):
            if selected != load_guest(slot):
                raise Refusal("guest changed while reading inventory")
            return [observe(selected)]

    # A list has no preselected generation. Skip empty slots without
    # waiting for disk preparation. Read each published record under the
    # same lock as its VMM check: launch fills in the child before unlock.
    rows: list[dict[str, object]] = []
    for slot, volume in guest_slots(store, workspace, keeper=keeper):
        try:
            (slot / CURRENT).lstat()
        except FileNotFoundError:
            continue
        with locked(slot, shared=True):
            guest = load_guest(slot, expected=volume)
            if guest is not None:
                rows.append(observe(guest))
    return rows


def stop(store: Path, workspace: str | None, name: str, generation: str | None,
         *, keeper: str | None = None, owner_pid: int | None, delete: bool,
         save_within: float | None = None) -> None:
    match = select_guest(store, workspace, name, keeper=keeper)
    if match is None:
        return
    slot, guest = match
    with _writer(slot):
        if guest != load_guest(slot) or (generation is not None and generation != guest.generation):
            raise Refusal("guest generation changed, preserving the new guest")
        _require_owner(guest, owner_pid)
        run = guest.run_dir(store)
        with _observe(store, guest) as fd:
            if fd is not None:
                _stop(run, fd, force=delete, save_within=save_within)
        if delete:
            _remove(slot, run)
        elif os.path.lexists(run):
            # A plain stop retains the record and logs. Only detach this
            # generation's link, never unlink the MASC listener itself.
            route = fc_policy.link(directory(run) / _VSOCK)
            if route.is_symlink():
                route.unlink()
                sync_directory(run)


def delete_volume(store: Path, volume: Volume) -> None:
    slot = slot_for(store, volume)
    with _writer(slot):
        if load_guest(slot) is not None:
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


def logs(store: Path, workspace: str | None, name: str, tail: int, *, keeper: str | None = None) -> str:
    match = select_guest(store, workspace, name, keeper=keeper)
    if match is None:
        raise Refusal("no such Firecracker guest")
    slot, guest = match
    with locked(slot, shared=True):
        if guest != load_guest(slot):
            raise Refusal("guest changed while reading logs")
        with owned_file(directory(guest.run_dir(store)) / "lifecycle.log").open() as stream:
            return "".join(deque(stream, maxlen=tail))
