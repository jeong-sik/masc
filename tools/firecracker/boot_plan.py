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
from typing import TypeAlias, cast

import fc_policy

_LABEL = "masc.mcp."
_OWNER = _LABEL + "owner_pid"
_STARTED = _LABEL + "started_at"
_NETWORK = _LABEL + "network"
_SEGMENT = re.compile(r"[A-Za-z0-9_.-]+")
_VOLUME_SIZE = re.compile(r"([1-9][0-9]*)([mMgG])")
_MIB = 1024 * 1024


class Refusal(ValueError):
    """A diagnostic safe to report to MASC without source bytes or host paths."""


def mapping(value: object, key: str) -> Mapping[str, object]:
    if not isinstance(value, dict):
        raise Refusal(f"expected an object for {key}")
    items = cast(dict[object, object], value)
    if not all(isinstance(k, str) for k in items):
        raise Refusal(f"non-string key in {key}")
    return cast(Mapping[str, object], items)


def text(values: Mapping[str, object], key: str) -> str:
    value = values.get(key)
    if not isinstance(value, str) or not value or "\0" in value:
        raise Refusal(f"missing or invalid {key}")
    return value


def positive(values: Mapping[str, object], key: str) -> int:
    value = values.get(key)
    if type(value) is not int or value <= 0:
        raise Refusal(f"missing or invalid {key}")
    return value


def volume_bytes(size: str) -> int:
    match = _VOLUME_SIZE.fullmatch(size)
    if match is None:
        raise Refusal("work_size must be a positive integer followed by m or g")
    scale = _MIB if match[2].lower() == "m" else _MIB * 1024
    count = int(match[1]) * scale
    if count > (1 << 63) - 1:
        raise Refusal("work_size exceeds a signed file offset")
    return count


def workspace_hash(value: str) -> str:
    if not re.fullmatch("[0-9a-f]{32}", value):
        raise Refusal("invalid workspace hash")
    return value


def keeper_segment(name: str) -> str:
    if not _SEGMENT.fullmatch(name) or name in (".", ".."):
        raise Refusal("invalid Keeper segment")
    return name


@dataclass(frozen=True, slots=True)
class Volume:
    workspace: str
    keeper: str

    def __post_init__(self) -> None:
        workspace_hash(self.workspace)
        keeper_segment(self.keeper)

    @property
    def volume_owner(self) -> str:
        return f"{self.workspace}/{self.keeper}"


def label_map(value: object) -> Mapping[str, str]:
    values = mapping(value, "labels")
    required = {"component", "kind", "microvm_backend", "base_path_hash",
                "keeper", "network", "owner_pid", "started_at"}
    if set(values) != {_LABEL + field for field in required}:
        raise Refusal("unknown or missing Firecracker label")
    labels = {k: text(values, k) for k in values}
    for key, expected in (("component", "keeper-sandbox"), ("kind", "keeper-vm"),
                          ("microvm_backend", "firecracker")):
        if labels.get(_LABEL + key) != expected:
            raise Refusal(f"invalid {key} label")
    Volume(text(labels, _LABEL + "base_path_hash"), text(labels, _LABEL + "keeper"))
    if not re.fullmatch("[1-9][0-9]*", text(labels, _OWNER)):
        raise Refusal("invalid owner PID")
    if text(labels, _NETWORK) not in ("none", "inherit", "policy"):
        raise Refusal("unsupported guest network")
    return MappingProxyType(labels)


def _owned_bytes(path: Path, *, private: bool = False) -> bytes:
    """Inspect and read one descriptor. A FIFO must never block a launch."""
    if not path.is_absolute():
        raise Refusal("guest provision source must be absolute")
    with os.fdopen(os.open(path, os.O_RDONLY | os.O_NONBLOCK | os.O_NOFOLLOW), "rb") as src:
        info = os.fstat(src.fileno())
        if (not stat.S_ISREG(info.st_mode) or info.st_uid != os.geteuid()
                or info.st_mode & (0o077 if private else 0o022)):
            raise Refusal("invalid guest provision source ownership or permissions")
        return src.read()


@dataclass(frozen=True, slots=True)
class Tap:
    name: str
    address: IPv4Interface
    gateway: IPv4Address
    ifindex: int

    def verify(self) -> None:
        if _check_tap(self.name) != self.ifindex:
            raise Refusal("the dedicated TAP was replaced while preparing the guest")


Network: TypeAlias = Tap | fc_policy.Policy | None


def _usable_unicast(ip: IPv4Address) -> bool:
    return not (ip.is_loopback or ip.is_link_local or ip.is_unspecified or ip.is_multicast or ip.is_reserved)


def _network(store: Path, labels: Mapping[str, str], request: Mapping[str, object]) -> Network:
    mode = labels[_NETWORK]
    dns = request["dns"]
    if mode == "policy":
        policy = mapping(request["policy"], "policy")
        if (dns is not None or set(policy) != {"socket", "port", "env"}
                or positive(policy, "port") != fc_policy.PORT):
            raise Refusal("Firecracker policy requires a private proxy without guest DNS")
        route = fc_policy.Policy.parse(text(policy, "socket"), mapping(policy["env"], "policy env"))
        if route is None:
            raise Refusal("invalid or unavailable Firecracker policy listener or proxy environment")
        return route
    if mode == "none" and dns is None:
        return None
    if mode != "inherit" or not isinstance(dns, str):
        raise Refusal("only Firecracker inherit mode requires guest DNS")
    resolver = IPv4Address(dns)
    if not _usable_unicast(resolver):
        raise Refusal("Firecracker needs a reachable DNS server")
    path = (store / "networks" / labels[_LABEL + "base_path_hash"]
            / (labels[_LABEL + "keeper"] + ".toml"))
    try:
        raw = _owned_bytes(path)
    except FileNotFoundError as exc:
        raise Refusal("configure the Keeper TAP in the Firecracker network store") from exc
    cfg = mapping(tomllib.loads(raw.decode()), "TAP")
    if set(cfg) != {"tap", "address", "gateway"}:
        raise Refusal("TAP configuration requires tap, address and gateway")
    name = text(cfg, "tap")
    if not _SEGMENT.fullmatch(name) or name in (".", "..") or len(name) >= 16:
        raise Refusal("invalid Linux TAP name")
    address = IPv4Interface(text(cfg, "address"))
    gateway = IPv4Address(text(cfg, "gateway"))
    if gateway not in address.network or gateway == address.ip:
        raise Refusal("TAP gateway must be a separate address on the guest network")
    network = address.network
    for ip in (address.ip, gateway):
        # Both ends of a point-to-point /31 are usable (RFC 3021).
        if (not _usable_unicast(ip) or (network.prefixlen < 31
                and ip in (network.network_address, network.broadcast_address))):
            raise Refusal("TAP address and gateway must be usable IPv4 host addresses")
    return Tap(name, address, gateway, _check_tap(name))


_TUN_DEVICE = Path("/dev/net/tun")
_NET_CLASS = Path("/sys/class/net")
# Linux UAPI if_tun.h and if.h. Administrative UP survives a detached
# single-queue TAP, whereas carrier is absent until the VMM attaches.
_IFF_TAP = 0x0002
_IFF_MULTI_QUEUE = 0x0100
_IFF_UP = 0x0001
# drivers/net/tun.c owner_show and group_show use -1 for unassigned IDs.
# An assigned ID outside the caller's user namespace is still assigned.
_UNASSIGNED_ID = -1


def _check_tap(name: str) -> int:
    # Opening the clone device checks the actual permissions. No TUNSETIFF
    # is issued here, so this never creates or attaches to an interface.
    try:
        fd = os.open(_TUN_DEVICE, os.O_RDWR | os.O_NONBLOCK | os.O_NOFOLLOW)
    except OSError as exc:
        raise Refusal("Firecracker needs read/write access to /dev/net/tun") from exc
    try:
        if not stat.S_ISCHR(os.fstat(fd).st_mode):
            raise Refusal("expected the /dev/net/tun character device")
    finally:
        os.close(fd)
    device = _NET_CLASS / name
    try:
        index = int((device / "ifindex").read_text())
        tun = int((device / "tun_flags").read_text(), 0)
        flags = int((device / "flags").read_text(), 0)
        owner = int((device / "owner").read_text())
        group = int((device / "group").read_text())
        confirmed = int((device / "ifindex").read_text())
    except (OSError, ValueError) as exc:
        raise Refusal("cannot inspect the configured TAP in this network namespace") from exc
    # Firecracker opens a TAP without IFF_MULTI_QUEUE. Linux tun_set_iff
    # checks the queue mode and both assigned credentials before attaching.
    if confirmed != index or index <= 0:
        raise Refusal("TAP changed during inspection")
    if not (tun & _IFF_TAP) or tun & _IFF_MULTI_QUEUE:
        raise Refusal("Firecracker needs a dedicated single-queue TAP")
    if not (flags & _IFF_UP):
        raise Refusal("bring the dedicated TAP up before starting this guest")
    if (owner not in (_UNASSIGNED_ID, os.geteuid())
            or group not in (_UNASSIGNED_ID, os.getegid(), *os.getgroups())):
        raise Refusal("the TAP owner or group excludes this MASC account")
    return index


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
    network: Network
    payload: Mapping[str, bytes] = field(repr=False)

    @property
    def tap(self) -> Tap | None:
        return self.network if isinstance(self.network, Tap) else None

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
        facts: tuple[object, ...] = (
            self.name, self.image, stable, self.uid, self.gid, self.vcpu_count, self.memory_mib,
            volume_bytes(self.work_size), self.work_root, self.identity_revision, files,
        )
        if isinstance(self.network, fc_policy.Policy):
            facts = (*facts, str(self.network.socket), self.network.listener)
        elif isinstance(self.network, Tap):
            facts = (*facts, self.network.ifindex)
        return sha256(json.dumps(facts, sort_keys=True).encode()).hexdigest()


def _identity(path: Path) -> Mapping[str, bytes]:
    info = path.lstat()
    if (not path.is_absolute() or not stat.S_ISDIR(info.st_mode)
            or info.st_uid != os.geteuid() or info.st_mode & 0o077):
        raise Refusal("invalid guest identity directory")
    names = frozenset(child.name for child in path.iterdir())
    if names and names not in ({"hosts.yml", "gitconfig"}, {"hosts.yml", "config.yml", "gitconfig"}):
        raise Refusal("invalid guest identity snapshot")
    return {"identity/" + leaf: _owned_bytes(path / leaf, private=True) for leaf in names}


def validate_plan(value: object, store: Path) -> BootPlan:
    data = mapping(value, "boot request")
    labels = label_map(data.get("labels"))
    fields = {"name", "image", "labels", "uid", "gid", "vcpu_count", "memory_mib",
              "work_size", "shim_path", "config_path", "identity_dir",
              "identity_revision", "work_root", "dns"}
    if labels[_NETWORK] == "policy":
        fields.add("policy")
    if set(data) != fields:
        raise Refusal("unknown or missing Firecracker boot field")
    name = text(data, "name")
    if not _SEGMENT.fullmatch(name) or name in (".", ".."):
        raise Refusal("invalid guest name")
    uid, gid = positive(data, "uid"), positive(data, "gid")
    if uid != os.geteuid() or gid != os.getegid():
        raise Refusal("guest owner differs from the MASC user")
    work_root = text(data, "work_root")
    if work_root != "/masc-work/" + labels[_LABEL + "keeper"]:
        raise Refusal("work root does not name this Keeper")
    size = text(data, "work_size")
    volume_bytes(size)
    shim = text(data, "shim_path")
    config = text(data, "config_path")
    identity = text(data, "identity_dir")
    network = _network(store, labels, data)
    payload = {
        "masc-exec-shim": _owned_bytes(Path(shim)),
        "masc-exec-shim.conf": _owned_bytes(Path(config)),
        "owner": f"{uid}:{gid}\n".encode(),
        "work-root": (work_root + "\n").encode(),
        **_identity(Path(identity)),
    }
    if isinstance(network, Tap):
        payload.update({
            "tap": (network.name + "\n").encode(),
            "address": (str(network.address) + "\n").encode(),
            "gateway": (str(network.gateway) + "\n").encode(),
            "resolv.conf": f"nameserver {data['dns']}\n".encode(),
        })
    elif isinstance(network, fc_policy.Policy):
        shim_config = payload["masc-exec-shim.conf"]
        if any(line.partition(b"=")[0].strip() == b"env_file" for line in shim_config.splitlines()):
            raise Refusal("a Firecracker policy guest requires an unassigned shim env_file")
        payload["masc-exec-shim.conf"] = shim_config.rstrip(b"\n") + b"\nenv_file=/run/masc/policy.env\n"
        payload["policy.env"] = network.environment()
    return BootPlan(
        name=name, image=text(data, "image"), labels=labels, uid=uid, gid=gid,
        vcpu_count=positive(data, "vcpu_count"), memory_mib=positive(data, "memory_mib"),
        work_size=size, shim_path=shim, config_path=config, identity_dir=identity,
        identity_revision=text(data, "identity_revision"), work_root=work_root,
        network=network, payload=MappingProxyType(payload),
    )
