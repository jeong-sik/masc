"""Publish the trpg-table Lane package into a MASC workspace.

The package is published as it is in the repository: nothing in its manifest
is rendered. Its worker runs as a host process, so the published directory is
the worker, and the shared modules the worker imports are published beside it.
"""
from __future__ import annotations

import hashlib
from pathlib import Path
import re
import tempfile
import tomllib

INSTALLATION = "trpg-table"
# The one Skill a player Keeper selects to take its turn: skills/<name>/SKILL.md in the package.
PLAYER_SKILL = "trpg-table"
IMPORT = re.compile(r"(?m)^\s*(?:from\s+([A-Za-z_][A-Za-z0-9_.]*)\s+import|import\s+([^\n#(]+))")


def imported_modules(source: str) -> set[str]:
    """The top-level modules one Python file imports with a plain import line."""
    modules: set[str] = set()
    for match in IMPORT.finditer(source):
        if match.group(1):
            modules.add(match.group(1).split(".")[0])
        else:
            modules.update(item.strip().split(".")[0].split(" as ")[0].strip()
                           for item in match.group(2).split(",") if item.strip())
    return modules


def package_files(addons: Path) -> dict[str, bytes]:
    """The package's own tree, and beside it the shared modules its worker imports,
    and those theirs, until nothing more is imported from beside the package."""
    package = addons / INSTALLATION
    files: dict[str, bytes] = {}
    for path in sorted(package.rglob("*")):
        if path.is_symlink():
            raise ValueError(f"Refusing symlinked package file: {path}")
        if not path.is_file() or "__pycache__" in path.parts or path.suffix == ".pyc" \
                or path.name == "README.md":
            continue
        files[path.relative_to(package).as_posix()] = path.read_bytes()
    if "lane.toml" not in files:
        raise ValueError(f"No manifest in {package}")
    check_manifest(files["lane.toml"])
    scanned: set[str] = set()
    while unread := [name for name in files if name.endswith(".py") and name not in scanned]:
        for name in unread:
            scanned.add(name)
            for module in imported_modules(files[name].decode("utf-8")):
                shared = addons / f"{module}.py"
                if shared.is_symlink():
                    raise ValueError(f"Refusing symlinked shared module: {shared}")
                if shared.is_file() and f"{module}.py" not in files:
                    files[f"{module}.py"] = shared.read_bytes()
    return files


def check_manifest(data: bytes) -> None:
    """The host's rules for a host process that keeps state, read before anything is published."""
    manifest = tomllib.loads(data.decode("utf-8"))
    command, world, resources = manifest.get("command"), manifest.get("world"), manifest.get("resources")
    if manifest.get("id") != INSTALLATION or manifest.get("runtime") != "host_process" or "image" in manifest:
        raise ValueError(f"The {INSTALLATION} manifest must run as a host process")
    if not isinstance(command, list) or command.count("{state_dir}") != 1:
        raise ValueError(f"The {INSTALLATION} command must name {{state_dir}} exactly once")
    if not isinstance(resources, dict) or set(resources) != {"max_reply_bytes"}:
        raise ValueError(f"The {INSTALLATION} manifest must declare only max_reply_bytes under [resources]")
    state = world.get("state") if isinstance(world, dict) else None
    if not isinstance(state, dict) or state.get("mode") != "persistent":
        raise ValueError(f"The {INSTALLATION} manifest must keep persistent state: its command names {{state_dir}}")


def digest_of(files: dict[str, bytes]) -> str:
    digest = hashlib.sha256()
    for name, data in sorted(files.items()):
        digest.update(name.encode() + b"\0" + data + b"\0")
    return digest.hexdigest()


def check_published(target: Path, files: dict[str, bytes]) -> None:
    """A published package is exactly its files: nothing more, nothing changed."""
    if target.is_symlink() or not target.is_dir():
        raise ValueError(f"Published package is not a directory: {target}")
    present = sorted(path.relative_to(target).as_posix() for path in target.rglob("*") if path.is_file())
    if present != sorted(files):
        raise ValueError(f"Unexpected files in the published package at {target}")
    if any((target / name).is_symlink() or (target / name).read_bytes() != data for name, data in files.items()):
        raise ValueError(f"The published package does not match its revision at {target}")


def publish(packages: Path, files: dict[str, bytes]) -> Path:
    """Write the package under a digest of its content, whole or not at all."""
    target = packages / digest_of(files)
    if target.exists():
        check_published(target, files)
    else:
        packages.mkdir(parents=True, exist_ok=True)
        with tempfile.TemporaryDirectory(prefix=".publish-", dir=packages) as temporary:
            stage = Path(temporary) / "package"
            for name, data in files.items():
                (stage / name).parent.mkdir(parents=True, exist_ok=True)
                (stage / name).write_bytes(data)
            try:
                stage.rename(target)
            except OSError:
                if not target.is_dir():
                    raise
        check_published(target, files)
    return target / "lane.toml"
