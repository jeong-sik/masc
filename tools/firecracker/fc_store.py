# pyright: strict
"""Per-login Firecracker files. Image tags never become filesystem paths."""
from __future__ import annotations

from collections.abc import Iterator, Mapping
from contextlib import contextmanager
from dataclasses import dataclass
import fcntl
from hashlib import sha256
import json
import os
from pathlib import Path
import pwd
import re
import shutil
import stat
import tempfile
from uuid import UUID

from boot_plan import Refusal, Tap, mapping, text


def directory(path: Path, *, shared_parent: bool = False) -> Path:
    info = path.lstat()
    forbidden = 0o022 if shared_parent else 0o077
    if not stat.S_ISDIR(info.st_mode) or info.st_uid != os.geteuid() or info.st_mode & forbidden:
        raise Refusal("unsafe Firecracker directory ownership or permissions")
    return path


def private(path: Path) -> Path:
    path.mkdir(mode=0o700, exist_ok=True)
    return directory(path)


def open_store(*, create: bool = True) -> Path:
    # HOME and XDG settings can differ between an operator and a MASC server.
    try:
        home = Path(pwd.getpwuid(os.geteuid()).pw_dir)
    except KeyError as error:
        raise Refusal("the MASC user needs a local account") from error
    if not home.is_absolute():
        raise Refusal("the login account needs an absolute home directory")
    parent = directory(home, shared_parent=True)
    for component in (".local", "share", "masc"):
        parent = parent / component
        if create:
            parent.mkdir(mode=0o700, exist_ok=True)
        directory(parent, shared_parent=True)
    return (private if create else directory)(parent / "firecracker")


def owned_file(path: Path, *, immutable: bool = False) -> Path:
    info = path.lstat()
    forbidden = 0o277 if immutable else 0o077
    if (not stat.S_ISREG(info.st_mode) or info.st_uid != os.geteuid()
            or info.st_nlink != 1 or info.st_mode & forbidden or info.st_size == 0):
        raise Refusal("unsafe or empty Firecracker file")
    return path


@contextmanager
def locked(directory_path: Path, *, shared: bool = False) -> Iterator[None]:
    fd = os.open(directory(directory_path), os.O_RDONLY | os.O_DIRECTORY | os.O_NOFOLLOW)
    try:
        fcntl.flock(fd, fcntl.LOCK_SH if shared else fcntl.LOCK_EX)
        yield
    finally:
        os.close(fd)


def sync_directory(path: Path) -> None:
    fd = os.open(path, os.O_RDONLY | os.O_DIRECTORY | os.O_NOFOLLOW)
    try:
        os.fsync(fd)
    finally:
        os.close(fd)


def decode(raw: str) -> Mapping[str, object]:
    def unique(pairs: list[tuple[str, object]]) -> dict[str, object]:
        result = dict(pairs)
        if len(result) != len(pairs):
            raise Refusal("duplicate JSON key")
        return result

    data: object = json.loads(raw, object_pairs_hook=unique)
    return mapping(data, "JSON")


def write_json(path: Path, data: Mapping[str, object]) -> None:
    with tempfile.NamedTemporaryFile(mode="w", dir=path.parent, delete=False) as out:
        temporary = Path(out.name)
        try:
            json.dump(data, out, allow_nan=False)
            out.flush()
            os.fsync(out.fileno())
            os.replace(temporary, path)
            sync_directory(path.parent)
        finally:
            temporary.unlink(missing_ok=True)


def key(value: str) -> str:
    return sha256(value.encode()).hexdigest()


@contextmanager
def tap_lease(store: Path, tap: Tap | None, volume_owner: str) -> Iterator[int | None]:
    """Keep one TAP with one work volume across VMM replacement and launcher exit."""
    if tap is None:
        yield None
        return
    root = private(store / "tap-locks")
    namespace = os.stat("/proc/self/ns/net").st_ino
    path = root / f"{namespace}-{tap.ifindex}"
    owner = key(volume_owner).encode("ascii")
    fd = os.open(path, os.O_CREAT | os.O_RDWR | os.O_NONBLOCK | os.O_NOFOLLOW, 0o600)
    try:
        info = os.fstat(fd)
        if (not stat.S_ISREG(info.st_mode) or info.st_uid != os.geteuid()
                or info.st_nlink != 1 or info.st_mode & 0o077):
            raise Refusal("unsafe TAP lock")
        # Serialize only acquisition and downgrade. The old VMM and its
        # replacement can hold shared locks concurrently for the same
        # volume. The volume writer serializes access to the actual disk.
        with locked(root):
            try:
                fcntl.flock(fd, fcntl.LOCK_EX | fcntl.LOCK_NB)
            except BlockingIOError:
                if os.pread(fd, len(owner) + 1, 0) != owner:
                    raise Refusal("another Keeper is using the dedicated TAP")
            else:
                # An unlocked marker carries no claim, including after a crash.
                os.ftruncate(fd, 0)
                if os.write(fd, owner) != len(owner):
                    raise Refusal("incomplete TAP owner record")
            fcntl.flock(fd, fcntl.LOCK_SH | fcntl.LOCK_NB)
        yield fd
    finally:
        os.close(fd)


def reference(value: str) -> str:
    # The host accepts the same repository:tag grammar as the MASC catalog.
    if not re.fullmatch(r"[A-Za-z0-9._/:][A-Za-z0-9._/:-]*:[A-Za-z0-9._-]+", value):
        raise Refusal("expected an image repository:tag")
    return value


@dataclass(frozen=True, slots=True)
class Image:
    reference: str
    kernel: Path
    rootfs: Path


def _image(folder: Path) -> Image:
    manifest = owned_file(directory(folder) / "image.json")
    tag = reference(text(decode(manifest.read_text()), "reference"))
    if folder.name != key(tag):
        raise Refusal("image reference conflicts with its location")
    return Image(tag, owned_file(folder / "kernel", immutable=True),
                 owned_file(folder / "rootfs.ext4", immutable=True))


def image_at(store: Path, tag: str) -> Image | None:
    folder = private(store / "images") / key(reference(tag))
    try:
        folder.lstat()
    except FileNotFoundError:
        return None
    return _image(folder)


def images(store: Path) -> tuple[Image, ...]:
    return tuple(_image(folder) for folder in sorted(private(store / "images").iterdir()))


def _copy(source: Path, target: Path) -> None:
    fd = os.open(source, os.O_RDONLY | os.O_NOFOLLOW | os.O_NONBLOCK)
    with os.fdopen(fd, "rb") as src:
        before = os.fstat(src.fileno())
        if not stat.S_ISREG(before.st_mode) or before.st_size == 0:
            raise Refusal("expected a nonempty regular image file")
        # Set read-only permissions at creation. Only this descriptor can write.
        writable = os.open(target, os.O_WRONLY | os.O_CREAT | os.O_EXCL, 0o400)
        with os.fdopen(writable, "wb") as out:
            shutil.copyfileobj(src, out)
            out.flush()
            os.fsync(out.fileno())
            current = os.fstat(src.fileno())
            if before.st_ctime_ns != current.st_ctime_ns or out.tell() != before.st_size:
                raise Refusal("image source changed during import")


def verify_ext_image(fd: int, *, expected_uuid: UUID | None = None) -> None:
    # Linux ext4/super.html. Read only fixed-width fields from the open
    # device. Never mount or walk a guest-controlled filesystem on the host.
    superblock = 1024
    magic_offset = 0x38
    uuid_offset = 0x68
    if os.pread(fd, 2, superblock + magic_offset) != b"\x53\xef":
        raise Refusal("not an ext filesystem image")
    if expected_uuid is not None and os.pread(fd, 16, superblock + uuid_offset) != expected_uuid.bytes:
        raise Refusal("work disk UUID does not belong to this workspace and Keeper")


def import_image(store: Path, tag: str, kernel: Path, rootfs: Path) -> Image:
    dest = private(store / "images") / key(reference(tag))
    with tempfile.TemporaryDirectory(dir=store) as staging:
        folder = Path(staging)
        _copy(kernel, folder / "kernel")
        _copy(rootfs, folder / "rootfs.ext4")
        with (folder / "rootfs.ext4").open("rb") as image:
            verify_ext_image(image.fileno())
        write_json(folder / "image.json", {"reference": tag})
        with locked(dest.parent):
            if image_at(store, tag) is not None:
                raise Refusal("image reference already exists, import a new tag")
            folder.rename(dest)
            sync_directory(dest.parent)
    return _image(dest)
