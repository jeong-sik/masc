"""Versions a public receiver reports to the Lane worker it relays.

The receiver names the listener page it holds and the package modules it
runs. The worker names its own copy of the same files the same way, so an
operator can see whether listeners get what the last publish shipped.
Nothing here acts on the answer: it is a reading, not a gate, and the worker
keeps only the last report in memory.
"""
from __future__ import annotations

from collections.abc import Iterable, Mapping
from dataclasses import dataclass
import hashlib
import logging
from pathlib import Path
import re
import tomllib
from types import ModuleType
from typing import Literal

LOG = logging.getLogger("radio.receiver_version")
STUDIO_PATH = "/studio"
# The worker names the page it serves on each schedule answer, so a
# receiver holding its own copy can follow a publish.
PAGE_HEADER = "X-Radio-Site"
SITE_HEADER = "X-Radio-Receiver-Site"
CODE_HEADER = "X-Radio-Receiver-Code"
MODULES_HEADER = "X-Radio-Receiver-Modules"
# The worker names the published package it runs from, so a receiver that is
# told where packages are can replace itself with that one.
PACKAGE_HEADER = "X-Radio-Package"
# A receiver started without its own page copy relays the worker's page.
FORWARDS = "forwards"
DIGEST = re.compile(r"[0-9a-f]{64}")
# Well under the 255-byte file name limit, so a listed name cannot make a
# path lookup fail.
MAX_MODULE_NAME = 100
MODULE = re.compile(rf"[A-Za-z_][A-Za-z0-9_]{{0,{MAX_MODULE_NAME - 1}}}")

Match = Literal["same", "different", "unseen", "unreadable"]


def _inputs(path: Path) -> dict[str, list[str]]:
    with path.open("rb") as stream:
        declared = tomllib.load(stream)
    modules = declared.get("modules")
    if declared.keys() != {"modules"} or not isinstance(modules, dict) or not modules:
        raise ValueError("Expected a receiver module table")
    for module, files in modules.items():
        if (not MODULE.fullmatch(module) or not isinstance(files, list) or not files
                or not all(isinstance(f, str) and "\0" not in f and Path(f).name == f and Path(f).suffix in {".toml", ".sql"}
                           for f in files) or len(set(files)) != len(files)):
            raise ValueError(f"Invalid receiver inputs for {module}")
    return modules


# Compare each candidate with the input set of the running receiver.
# Its own manifest travels with receiver_version when the set changes.
TABLES = _inputs(Path(__file__).with_name("receiver-inputs.toml"))


def _digest(parts: Mapping[str, bytes]) -> str:
    h = hashlib.sha256()
    for name in sorted(parts):
        body = parts[name]
        h.update(b"%s\0%d\0" % (name.encode(), len(body)))
        h.update(body)
    return h.hexdigest()


def site_digest(files: Mapping[str, bytes]) -> str:
    """Name a listener page by its file names and bytes."""
    return _digest(files)


def offered_page(headers: Mapping[str, str]) -> str | None:
    """The page a worker's schedule answer names, if it names one."""
    page = headers.get(PAGE_HEADER)
    return page if page is not None and DIGEST.fullmatch(page) else None


def package_headers(root: Path) -> dict[str, str]:
    """Name the package at root. A checkout has no package to name."""
    return {PACKAGE_HEADER: root.name} if DIGEST.fullmatch(root.name) else {}


def offered_package(headers: Mapping[str, str]) -> str | None:
    """The package a worker's schedule answer names, if it names one."""
    package = headers.get(PACKAGE_HEADER)
    return package if package is not None and DIGEST.fullmatch(package) else None


def code_digest(code: Mapping[str, bytes]) -> str:
    """Name a set of package modules by module name and bytes."""
    return _digest(code)


def import_path(root: Path) -> tuple[Path, ...]:
    # Mirror public_receiver.py: the parent joins the import path only when
    # the package does not carry protocol.py itself.
    root = root.resolve()
    return (root,) if (root / "protocol.py").is_file() else (root, root.parent)


def _module_input(source: Path) -> bytes:
    body = source.read_bytes()
    tables = {}
    for table in TABLES.get(source.stem, ()):
        path = source.with_name(table)
        if path.is_symlink():
            raise OSError("A receiver input cannot be a symbolic link")
        try:
            tables[table] = path.read_bytes()
        except FileNotFoundError:
            # Keep the names and bytes that are present in an older release.
            # A missing peer still changes the digest and invokes --check.
            continue
    return _digest({source.name: body, **tables}).encode("ascii") if tables else body


def loaded_code(root: Path, modules: Iterable[ModuleType]) -> dict[str, bytes]:
    """Inputs of the package modules this process imported, by module name.

    A script runs as __main__, so the file name, not the sys.modules key,
    names each module.
    """
    path = import_path(root)
    found: dict[str, bytes] = {}
    for module in modules:
        file = module.__dict__.get("__file__")
        if not isinstance(file, str):
            continue
        source = Path(file).resolve()
        if source.suffix == ".py" and source.parent in path:
            found[source.stem] = _module_input(source)
    return found


def package_code(root: Path, names: Iterable[str]) -> dict[str, bytes]:
    """Bytes the package at root holds for the named modules.

    A name the package lacks is left out, so a receiver still running a
    module the publish removed reads as different.
    """
    path = import_path(root)
    found: dict[str, bytes] = {}
    for name in names:
        source = next((d / f"{name}.py" for d in path if (d / f"{name}.py").is_file()), None)
        if source is not None:
            found[name] = _module_input(source)
    return found


def report_headers(site: str, code: Mapping[str, bytes]) -> dict[str, str]:
    return {SITE_HEADER: site, CODE_HEADER: code_digest(code), MODULES_HEADER: ",".join(sorted(code))}


@dataclass(frozen=True, slots=True)
class Report:
    site: str
    code: str
    modules: tuple[str, ...]
    at: float

    @classmethod
    def parse(cls, headers: Mapping[str, str], at: float) -> Report | None:
        site, code = headers.get(SITE_HEADER), headers.get(CODE_HEADER)
        listed = headers.get(MODULES_HEADER)
        if code is None or not DIGEST.fullmatch(code):
            return None
        if site is None or (site != FORWARDS and not DIGEST.fullmatch(site)):
            return None
        if not listed:
            return None
        modules = tuple(listed.split(","))
        if any(not MODULE.fullmatch(name) for name in modules) or list(modules) != sorted(set(modules)):
            return None
        return cls(site, code, modules, at)


class ReceiverWatch:
    """Hold the last report a receiver sent, with this worker's versions for it.

    A publish starts a new worker process from a new package directory, so
    the package digest taken for one module list stays true for the process.
    """

    def __init__(self, root: Path):
        self.root = root
        # Only the station's HTTP listeners can supply this, never a relay report.
        self.local_page: str | None = None
        # The report, the page this worker serves, and this package's digest
        # for the modules the report names (None when they could not be read).
        self.last: tuple[Report, str, str | None] | None = None
        self.unreadable: tuple[str, ...] | None = None

    def observe(self, headers: Mapping[str, str], at: float, *, page: str) -> None:
        # Listener requests the receiver relays never carry these headers, so
        # a report comes only from a receiver's own schedule poll.
        if (report := Report.parse(headers, at)) is None:
            return
        last = self.last
        own: str | None
        if last is not None and last[0].modules == report.modules and last[2] is not None:
            own = last[2]
        else:
            try:
                own = code_digest(package_code(self.root, report.modules))
                self.unreadable = None
            except OSError as exc:
                # A reading must never fail the schedule poll that carries it.
                # Retried with each report; warned once per failing spell.
                own = None
                if self.unreadable != report.modules:
                    self.unreadable = report.modules
                    LOG.warning("Cannot read the radio package to compare a receiver report: %s", exc)
        self.last = (report, page, own)

    def fields(self, now: float) -> dict[str, str | int]:
        page = ({"receiver_url": self.local_page,
                 "studio_url": self.local_page.removesuffix("/") + STUDIO_PATH}
                if self.local_page is not None else {})
        return {**page, **self._relay_fields(now)}

    def _relay_fields(self, now: float) -> dict[str, Match | int]:
        if self.last is None:
            return {"receiver_site": "unseen", "receiver_code": "unseen"}
        report, page, own = self.last
        site: Match = "same" if report.site in (FORWARDS, page) else "different"
        code: Match = "unreadable" if own is None else "same" if report.code == own else "different"
        return {"receiver_site": site, "receiver_code": code,
                "receiver_seen_age_s": max(0, int(now - report.at))}
