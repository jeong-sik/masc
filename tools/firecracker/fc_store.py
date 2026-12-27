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

from boot_plan import mapping, text


def directory(path: Path, *, shared_parent: bool = False) -> Path:
    info = path.lstat()
    forbidden = 0o022 if shared_parent else 0o077
    if not stat.S_ISDIR(info.st_mode) or info.st_uid != os.geteuid() or info.st_mode & forbidden:
        raise ValueError(f"unsafe Firecracker directory: {path}")
    return path


def private(path: Path) -> Path:
    path.mkdir(mode=0o700, exist_ok=True)
    return directory(path)


def open_store() -> Path:
    # HOME and XDG settings can differ between an operator and a MASC server.
    home = Path(pwd.getpwuid(os.geteuid()).pw_dir)
    if not home.is_absolute():
        raise ValueError("the login account needs an absolute home directory")
    parent = directory(home, shared_parent=True)
    for component in (".local", "share", "masc"):
        parent = parent / component
        parent.mkdir(mode=0o700, exist_ok=True)
        directory(parent, shared_parent=True)
    return private(parent / "firecracker")


def owned_file(path: Path, *, immutable: bool = False) -> Path:
    info = path.lstat()
    forbidden = 0o277 if immutable else 0o077
    if (not stat.S_ISREG(info.st_mode) or info.st_uid != os.geteuid()
            or info.st_nlink != 1 or info.st_mode & forbidden or info.st_size == 0):
        raise ValueError(f"unsafe Firecracker file: {path}")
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
            raise ValueError("duplicate JSON key")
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


def reference(value: str) -> str:
    # The host accepts the same repository:tag grammar as the MASC catalog.
    if not re.fullmatch(r"[A-Za-z0-9._/:][A-Za-z0-9._/:-]*:[A-Za-z0-9._-]+", value):
        raise ValueError("expected an image repository:tag")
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
        raise ValueError("image reference conflicts with its location")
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
            raise ValueError("expected a nonempty regular image file")
        # Set read-only permissions at creation. Only this descriptor can write.
        writable = os.open(target, os.O_WRONLY | os.O_CREAT | os.O_EXCL, 0o400)
        with os.fdopen(writable, "wb") as out:
            shutil.copyfileobj(src, out)
            out.flush()
            os.fsync(out.fileno())
            current = os.fstat(src.fileno())
            if before.st_ctime_ns != current.st_ctime_ns or out.tell() != before.st_size:
                raise ValueError("image source changed during import")


def import_image(store: Path, tag: str, kernel: Path, rootfs: Path) -> Image:
    dest = private(store / "images") / key(reference(tag))
    with tempfile.TemporaryDirectory(dir=store) as staging:
        folder = Path(staging)
        _copy(kernel, folder / "kernel")
        _copy(rootfs, folder / "rootfs.ext4")
        # ext4 superblock starts at byte 1024, s_magic is little endian at 0x38.
        with (folder / "rootfs.ext4").open("rb") as image:
            image.seek(1024 + 0x38)
            if image.read(2) != b"\x53\xef":
                raise ValueError("rootfs is not an ext filesystem image")
        write_json(folder / "image.json", {"reference": tag})
        with locked(dest.parent):
            if image_at(store, tag) is not None:
                raise ValueError("image reference already exists, import a new tag")
            folder.rename(dest)
            sync_directory(dest.parent)
    return _image(dest)
