# pyright: strict
"""A guest can reach its Keeper's private proxy through one vsock port."""

from collections.abc import Mapping
from dataclasses import dataclass, field
import os
from pathlib import Path
import re
import stat
from typing import TypeAlias


PORT = 1022
_ENV = ("http_proxy", "https_proxy", "HTTP_PROXY", "HTTPS_PROXY")
_PROXY = re.compile(rf"http://masc:[0-9a-f]{{48}}@127\.0\.0\.1:{PORT}")
# The name Keeper_egress_lane gives its listener.
_SOCKET_NAME = re.compile(r"eg-[0-9a-f]{16}")
# Flags, Type and St from Linux /proc/net/unix.
_LISTENING_STREAM = (b"00010000", b"0001")
_UNCONNECTED = b"01"
_Listener: TypeAlias = tuple[int, int, int]


# A server that a guest's own command starts is reached inside the guest.
_LOOPBACK = "localhost,127.0.0.1,::1"


def proxy_environment(proxy: str) -> dict[str, str]:
    return dict.fromkeys(_ENV, proxy)


def link(vsock: Path) -> Path:
    # Firecracker resolves guest-initiated connections at <uds_path>_<port>.
    return vsock.with_name(f"{vsock.name}_{PORT}")


def _listener(path: Path) -> _Listener | None:
    uid = os.geteuid()
    try:
        for parent in reversed(path.parents):
            info = parent.lstat()
            if not stat.S_ISDIR(info.st_mode) or info.st_uid not in (uid, 0):
                return None
            if info.st_mode & 0o022 and not info.st_mode & stat.S_ISVTX:
                return None
            if parent == path.parent and (info.st_uid != uid or stat.S_IMODE(info.st_mode) != 0o700):
                return None
        entry = path.lstat()
    except FileNotFoundError:
        return None
    if not stat.S_ISSOCK(entry.st_mode) or entry.st_uid != uid or entry.st_nlink != 1:
        return None

    # A connect-and-close probe becomes an unreadable request in the proxy's
    # audit stream. Linux exposes the listen flag, stream type, state, socket
    # inode and original bind name without accepting a connection.
    name = os.fsencode(path)
    listener = None
    with Path("/proc/net/unix").open("rb") as table:
        for line in table:
            fields = line.removesuffix(b"\n").split(None, 7)
            if len(fields) != 8 or fields[7] != name or fields[5] != _UNCONNECTED:
                continue
            # A listener can stay open after unlink while another socket
            # binds the same name. Refuse that ambiguity.
            if listener is not None or (fields[3], fields[4]) != _LISTENING_STREAM:
                return None
            listener = int(fields[6])
    return None if listener is None else (entry.st_dev, entry.st_ino, listener)


@dataclass(frozen=True, slots=True)
class Policy:
    socket: Path
    listener: _Listener
    proxy: str = field(repr=False)

    @classmethod
    def parse(cls, address: str, env: Mapping[str, object]) -> "Policy | None":
        proxy = env.get("http_proxy")
        if (not isinstance(proxy, str) or not _PROXY.fullmatch(proxy)
                or env != proxy_environment(proxy)):
            return None
        path = Path(address)
        if (not path.is_absolute() or str(path) != address or ".." in path.parts
                or "\n" in address or not _SOCKET_NAME.fullmatch(path.name)):
            return None
        listener = _listener(path)
        return None if listener is None else cls(path, listener, proxy)

    def connected_to(self, vsock: Path) -> bool:
        route = link(vsock)
        return (route.is_symlink() and route.readlink() == self.socket
                and self.listener == _listener(self.socket))

    def environment(self) -> bytes:
        env = {**proxy_environment(self.proxy), **dict.fromkeys(("no_proxy", "NO_PROXY"), _LOOPBACK)}
        return "".join(f"{name}={value}\n" for name, value in env.items()).encode("ascii")
