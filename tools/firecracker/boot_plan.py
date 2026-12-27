"""Decode MASC's Firecracker launch request before touching a running guest."""

from collections.abc import Mapping
from dataclasses import dataclass, field
from hashlib import sha256
from ipaddress import IPv4Address, IPv4Interface
import json
import os
from pathlib import Path
import re
import stat
import tomllib
from types import MappingProxyType
from typing import cast

_LABEL = "masc.mcp."
_OWNER = _LABEL + "owner_pid"
_STARTED = _LABEL + "started_at"
_SEGMENT = re.compile(r"[A-Za-z0-9_.-]+")
_VOLUME_SIZE = re.compile(r"([1-9][0-9]*)([mMgG])")
_MIB = 1024 * 1024


def mapping(value: object, key: str) -> Mapping[str, object]:
    if not isinstance(value, dict):
        raise ValueError(f"expected an object for {key}")
    items = cast(dict[object, object], value)
    if not all(isinstance(k, str) for k in items):
        raise ValueError(f"non-string key in {key}")
    return cast(Mapping[str, object], items)


def text(values: Mapping[str, object], key: str) -> str:
    value = values.get(key)
    if not isinstance(value, str) or not value or "\0" in value:
        raise ValueError(f"missing or invalid {key}")
    return value


def positive(values: Mapping[str, object], key: str) -> int:
    value = values.get(key)
    if type(value) is not int or value <= 0:
        raise ValueError(f"missing or invalid {key}")
    return value


def volume_bytes(size: str) -> int:
    match = _VOLUME_SIZE.fullmatch(size)
    if match is None:
        raise ValueError("work_size must be a positive integer followed by m or g")
    scale = _MIB if match[2].lower() == "m" else _MIB * 1024
    count = int(match[1]) * scale
    if count > (1 << 63) - 1:
        raise ValueError("work_size exceeds a signed file offset")
    return count


@dataclass(frozen=True, slots=True)
class Volume:
    workspace: str
    keeper: str

    def __post_init__(self) -> None:
        if not re.fullmatch("[0-9a-f]{32}", self.workspace):
            raise ValueError("invalid workspace hash")
        if not _SEGMENT.fullmatch(self.keeper) or self.keeper in (".", ".."):
            raise ValueError("invalid Keeper segment")

    @property
    def volume_owner(self) -> str:
        return f"{self.workspace}/{self.keeper}"


def label_map(value: object) -> Mapping[str, str]:
    values = mapping(value, "labels")
    labels = {k: text(values, k) for k in values}
    for key, expected in (("component", "keeper-sandbox"), ("kind", "keeper-vm"),
                          ("microvm_backend", "firecracker")):
        if labels.get(_LABEL + key) != expected:
            raise ValueError(f"invalid {key} label")
    Volume(text(labels, _LABEL + "base_path_hash"), text(labels, _LABEL + "keeper"))
    if not re.fullmatch("[1-9][0-9]*", text(labels, _OWNER)):
        raise ValueError("invalid owner PID")
    text(labels, _STARTED)
    return MappingProxyType(labels)


def _owned_bytes(path: Path, *, private: bool = False) -> bytes:
    """Inspect and read one descriptor. A FIFO must never block a launch."""
    if not path.is_absolute():
        raise ValueError("guest provision source must be absolute")
    with os.fdopen(os.open(path, os.O_RDONLY | os.O_NONBLOCK | os.O_NOFOLLOW), "rb") as src:
        info = os.fstat(src.fileno())
        if (not stat.S_ISREG(info.st_mode) or info.st_uid != os.geteuid()
                or info.st_mode & (0o077 if private else 0o022)):
            raise ValueError("invalid guest provision source ownership or permissions")
        return src.read()


@dataclass(frozen=True, slots=True)
class Tap:
    name: str
    address: IPv4Interface
    gateway: IPv4Address


def _network(store: Path, labels: Mapping[str, str], dns: object) -> Tap | None:
    mode = text(labels, _LABEL + "network")
    if mode == "none" and dns is None:
        return None
    if mode != "inherit" or not isinstance(dns, str):
        raise ValueError("Firecracker requires none without DNS or inherit with DNS")
    resolver = IPv4Address(dns)
    if resolver.is_loopback or resolver.is_link_local or resolver.is_unspecified or resolver.is_multicast:
        raise ValueError("Firecracker needs a reachable DNS server")
    path = (store / "networks" / labels[_LABEL + "base_path_hash"]
            / (labels[_LABEL + "keeper"] + ".toml"))
    try:
        raw = _owned_bytes(path)
    except FileNotFoundError as exc:
        raise ValueError("configure the Keeper TAP in the Firecracker network store") from exc
    cfg = mapping(tomllib.loads(raw.decode()), "TAP")
    if set(cfg) != {"tap", "address", "gateway"}:
        raise ValueError("TAP configuration requires tap, address and gateway")
    name = text(cfg, "tap")
    if not _SEGMENT.fullmatch(name) or name in (".", "..") or len(name) >= 16:
        raise ValueError("invalid Linux TAP name")
    address = IPv4Interface(text(cfg, "address"))
    gateway = IPv4Address(text(cfg, "gateway"))
    if gateway not in address.network or gateway == address.ip:
        raise ValueError("TAP gateway must be a separate address on the guest network")
    _check_tap(name)
    return Tap(name, address, gateway)


def _check_tap(name: str) -> None:
    # Linux if_tun.h. Firecracker can create TAPs if run with elevated
    # capabilities. Only accept an interface the operator has already made.
    iff_tap = 0x0002
    flags = Path("/sys/class/net") / name / "tun_flags"
    if not (int(flags.read_text().strip(), 0) & iff_tap):
        raise ValueError("configured network interface is not a TAP")


@dataclass(frozen=True, slots=True)
class BootPlan:
    name: str
    image: str
    labels: Mapping[str, str]
    uid: int
    gid: int
    vcpu_count: int
    memory_mib: int
    work_size: str
    shim_path: str
    config_path: str
    identity_dir: str
    identity_revision: str
    work_root: str
    dns: str | None
    tap: Tap | None
    payload: Mapping[str, bytes] = field(repr=False)

    @property
    def workspace(self) -> str:
        return self.labels[_LABEL + "base_path_hash"]

    @property
    def keeper(self) -> str:
        return self.labels[_LABEL + "keeper"]

    @property
    def volume_owner(self) -> str:
        return Volume(self.workspace, self.keeper).volume_owner

    @property
    def fingerprint(self) -> str:
        stable = {k: v for k, v in self.labels.items() if k != _STARTED}
        files = {k: sha256(v).hexdigest() for k, v in self.payload.items()}
        facts = (self.name, self.image, stable, self.uid, self.gid, self.vcpu_count,
                 self.memory_mib, volume_bytes(self.work_size), self.work_root,
                 self.identity_revision, files)
        return sha256(json.dumps(facts, sort_keys=True).encode()).hexdigest()


def _identity(path: Path) -> Mapping[str, bytes]:
    info = path.lstat()
    if (not path.is_absolute() or not stat.S_ISDIR(info.st_mode)
            or info.st_uid != os.geteuid() or info.st_mode & 0o077):
        raise ValueError("invalid guest identity directory")
    names = frozenset(child.name for child in path.iterdir())
    if names and names not in ({"hosts.yml", "gitconfig"}, {"hosts.yml", "config.yml", "gitconfig"}):
        raise ValueError("invalid guest identity snapshot")
    return {"identity/" + leaf: _owned_bytes(path / leaf, private=True) for leaf in names}


def validate_plan(value: object, store: Path) -> BootPlan:
    data = mapping(value, "boot request")
    if set(data) != {"name", "image", "labels", "uid", "gid", "vcpu_count", "memory_mib",
                     "work_size", "shim_path", "config_path", "identity_dir",
                     "identity_revision", "work_root", "dns"}:
        raise ValueError("unknown or missing Firecracker boot field")
    labels = label_map(data["labels"])
    name = text(data, "name")
    if not _SEGMENT.fullmatch(name) or name in (".", ".."):
        raise ValueError("invalid guest name")
    uid, gid = positive(data, "uid"), positive(data, "gid")
    if uid != os.geteuid() or gid != os.getegid():
        raise ValueError("guest owner differs from the MASC user")
    work_root = text(data, "work_root")
    if work_root != "/masc-work/" + labels[_LABEL + "keeper"]:
        raise ValueError("work root does not name this Keeper")
    size = text(data, "work_size")
    volume_bytes(size)
    shim = text(data, "shim_path")
    config = text(data, "config_path")
    identity = text(data, "identity_dir")
    dns = data["dns"]
    tap = _network(store, labels, dns)
    payload = {
        "masc-exec-shim": _owned_bytes(Path(shim)),
        "masc-exec-shim.conf": _owned_bytes(Path(config)),
        "owner": f"{uid}:{gid}\n".encode(),
        "work-root": (work_root + "\n").encode(),
        **_identity(Path(identity)),
    }
    if tap is not None:
        payload.update({
            "tap": (tap.name + "\n").encode(),
            "address": (str(tap.address) + "\n").encode(),
            "gateway": (str(tap.gateway) + "\n").encode(),
            "resolv.conf": f"nameserver {dns}\n".encode(),
        })
    return BootPlan(
        name=name, image=text(data, "image"), labels=labels, uid=uid, gid=gid,
        vcpu_count=positive(data, "vcpu_count"), memory_mib=positive(data, "memory_mib"),
        work_size=size, shim_path=shim, config_path=config, identity_dir=identity,
        identity_revision=text(data, "identity_revision"), work_root=work_root,
        dns=dns if isinstance(dns, str) else None, tap=tap, payload=MappingProxyType(payload),
    )
