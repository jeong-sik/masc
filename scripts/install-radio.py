#!/usr/bin/env python3
"""Provision the unified multi-channel Radio Lane Add-on, webhooks, and Patchbay cables.

Reads an external station data directory (never storing personal station files
inside the MASC repository), stages an immutable package digest under
`<base>/.masc/packages/.<installation>.published/<digest>/`, creates owner-only webhook
signing keys, and writes the Lane Add-on declaration and Patchbay patch TOMLs.

`install-radio.py upgrade` puts this checkout's radio in the place of an
installed one, which keeps its options and its cables. The webhooks follow the
people of station.toml.
"""

from __future__ import annotations

import argparse
from collections.abc import Callable, Iterable
from contextlib import contextmanager
import errno
import fcntl
import hashlib
import json
import os
from pathlib import Path
import re
import shlex
import shutil
import socket
import stat
import subprocess
import sys
import tempfile
import tomllib
from typing import NamedTuple
from urllib.parse import urlsplit

REPO_ROOT = Path(__file__).resolve().parents[1]
ADDONS_DIR = REPO_ROOT / "addons"
RADIO_PKG_DIR = ADDONS_DIR / "radio"
SCRIPTS_LIB_DIR = REPO_ROOT / "scripts" / "lib"
sys.dont_write_bytecode = True
for p in (str(RADIO_PKG_DIR), str(ADDONS_DIR), str(SCRIPTS_LIB_DIR)):
    if p not in sys.path:
        sys.path.insert(0, p)

import build_version
import clock_model
from models import (MAX_CONFIG_BYTES, PROGRAMME_ENDED, REQUEST_RECEIVED, PresenterReview, StationConfig, binding_id,
                    directory, load_spotify_toml, plain, read_private_file, slug, workspace_root)
from patchbay_signal import compatible, signing_key
import recording_decider
from stable_executable import (
    normalize_homebrew_cellar as _normalize_homebrew_cellar,
    stable_executable_path as _stable_executable_path,
)
from voice import DialogueModel


def _packaged(rel: Path) -> bool:
    """lane.toml is rendered separately; top-level Markdown is documentation."""
    return rel.as_posix() != "lane.toml" and not (len(rel.parts) == 1 and rel.name.endswith(".md"))


def discover_package_files(pkg_dir: Path = RADIO_PKG_DIR) -> tuple[str, ...]:
    """List the runtime package files git tracks under addons/radio/.

    Publication admits only what origin/main holds, so an untracked file such
    as a tool cache stays out of the package and out of its digest. Excludes
    lane.toml (rendered separately) and top-level Markdown documentation.
    Refuses a tracked symlink, any other entry that is not a regular file, and
    an entry left unmerged by a conflict.
    """
    try:
        listed = subprocess.run(
            ["git", "--no-replace-objects", "-C", str(pkg_dir), "ls-files", "--stage", "-z", "--", "."],
            check=True, stdout=subprocess.PIPE, stderr=subprocess.PIPE,
        ).stdout
    except OSError as exc:
        raise ValueError(f"Cannot list the radio package files git tracks under {pkg_dir}: {exc}") from exc
    except subprocess.CalledProcessError as exc:
        reason = os.fsdecode(exc.stderr).strip()
        raise ValueError(f"Cannot list the radio package files git tracks under {pkg_dir}: {reason}") from exc
    files: set[str] = set()
    for entry in listed.split(b"\0"):
        if not entry:
            continue
        meta, name = entry.split(b"\t", 1)
        mode, _, stage = meta.split(b" ")
        rel = Path(os.fsdecode(name))
        if stage != b"0":
            raise ValueError(f"Refusing an unmerged radio package file: {pkg_dir / rel}")
        if mode == b"120000":
            raise ValueError(f"Refusing symlinked radio package file: {pkg_dir / rel}")
        if mode not in (b"100644", b"100755"):
            raise ValueError(f"Refusing radio package entry that is not a file: {pkg_dir / rel}")
        if _packaged(rel):
            files.add(rel.as_posix())
    if not files:
        raise ValueError(f"No radio package files found under {pkg_dir}")
    return tuple(sorted(files))


def _quote(value: str) -> str:
    return json.dumps(str(value), ensure_ascii=False)


def _validate_port(value: int | None, name: str) -> int | None:
    if value is None:
        return None
    if type(value) is not int or not (1 <= value <= 65535):
        raise ValueError(f"{name} must be an integer between 1 and 65535")
    return value


DEFAULT_KEEP_RELEASES = 3
HASH_DIR_RE = re.compile(r"[0-9a-f]{64}")
PROGRAM_GREETING_SECONDS = 10
PATCHBAY_WORKER = "masc-addon-worker"
# The programs that judge for the station. Each first names its keys, and the package knows which it needs.
PROGRAMS: dict[str, Callable[[str], bool]] = {
    "masc-radio-decide": clock_model.same_names,
    "masc-radio-recording": recording_decider.same_names,
}


def _validate_keep_releases(value: int) -> int:
    if type(value) is not int or value < 1:
        raise ValueError("keep-releases must be an integer >= 1")
    return value


def _validate_origin(value: str | None) -> str | None:
    if value is None:
        return None
    raw = value.strip()
    parsed = urlsplit(raw)
    if parsed.username is not None or parsed.password is not None or parsed.query or parsed.fragment or parsed.path not in ("", "/"):
        raise ValueError("origin must be a bare scheme://host[:port]")
    if parsed.scheme == "https" and parsed.hostname:
        return raw.rstrip("/")
    if parsed.scheme == "http" and parsed.hostname in ("127.0.0.1", "localhost", "::1"):
        return raw.rstrip("/")
    raise ValueError("origin must use https:// or loopback http://127.0.0.1[:port]")


def _ensure_safe_subdir(parent: Path, name: str) -> Path:
    """Create or open a direct non-symlink owner-controlled child directory."""
    parent_fd = os.open(parent, os.O_RDONLY | os.O_DIRECTORY | os.O_NOFOLLOW)
    try:
        try:
            os.mkdir(name, mode=0o700, dir_fd=parent_fd)
        except FileExistsError:
            pass
        child_fd = os.open(name, os.O_RDONLY | os.O_DIRECTORY | os.O_NOFOLLOW, dir_fd=parent_fd)
        try:
            info = os.fstat(child_fd)
            if info.st_uid != os.geteuid() or info.st_mode & 0o022:
                raise ValueError(f"{parent / name} must be an owner-controlled non-symlink directory")
        finally:
            os.close(child_fd)
    finally:
        os.close(parent_fd)
    return parent / name


def _validate_regular_no_symlink(
    path: Path, label: str, *, executable: bool = False, secret: bool = False, max_bytes: int = 4096
) -> Path:
    if path.is_symlink():
        raise ValueError(f"{label} must not be a symlink")
    if executable:
        try:
            dir_fd = os.open(path.parent, os.O_RDONLY | os.O_DIRECTORY | os.O_NOFOLLOW)
        except OSError as exc:
            raise ValueError(f"{label} parent directory is invalid") from exc
        try:
            pinfo = os.fstat(dir_fd)
            if not stat.S_ISDIR(pinfo.st_mode) or pinfo.st_uid != os.geteuid() or (pinfo.st_mode & 0o022):
                raise ValueError(f"{label} parent directory must be owner-controlled")
            fd = os.open(path.name, os.O_RDONLY | os.O_NOFOLLOW | os.O_NONBLOCK, dir_fd=dir_fd)
        except ValueError:
            raise
        except OSError as exc:
            raise ValueError(f"{label} must be a regular non-symlink file") from exc
        finally:
            os.close(dir_fd)
        try:
            info = os.fstat(fd)
        finally:
            os.close(fd)
        if (not stat.S_ISREG(info.st_mode)
                or info.st_uid != os.geteuid()
                or (info.st_mode & 0o022)
                or not os.access(path, os.X_OK)):
            raise ValueError(f"{label} must be an owner-controlled executable regular file")
    else:
        info = path.lstat()
        if not stat.S_ISREG(info.st_mode):
            raise ValueError(f"{label} must be a regular file")
    if secret:
        read_private_file(path, max_bytes=max_bytes, secret=True)
    return path.resolve(strict=True)


def _validate_data_dir(path: Path) -> Path:
    if path.is_symlink():
        raise ValueError("data-dir must not be a symlink")
    info = path.lstat()
    if not stat.S_ISDIR(info.st_mode) or info.st_uid != os.geteuid() or info.st_mode & 0o022:
        raise ValueError("data-dir must be an owner-controlled directory (chmod 700)")
    return path.resolve(strict=True)


def _validate_soloist_dir(path: Path) -> Path:
    if path.is_symlink():
        raise ValueError("spotify-soloist must not be a symlink")
    info = path.lstat()
    if not stat.S_ISDIR(info.st_mode) or info.st_uid != os.geteuid() or info.st_mode & 0o077:
        raise ValueError("spotify-soloist must be a private owner-only directory (chmod 700)")
    resolved = path.resolve(strict=True)
    native_bin = resolved / "soloist"
    native_data = resolved / "data"
    native_cache = resolved / "cache"
    if native_bin.is_symlink() or native_data.is_symlink() or native_cache.is_symlink():
        raise ValueError("spotify-soloist soloist/data/cache entries must not be symlinks")
    if native_bin.exists() and native_data.exists():
        if not native_bin.is_file() or not os.access(native_bin, os.X_OK):
            raise ValueError("spotify-soloist soloist binary must be an executable regular file")
        cinfo = native_bin.lstat()
        if not stat.S_ISREG(cinfo.st_mode) or cinfo.st_uid != os.geteuid() or cinfo.st_mode & 0o022:
            raise ValueError("spotify-soloist soloist binary must be an owner-controlled regular file")
        if not native_data.is_dir():
            raise ValueError("spotify-soloist data/ must be a non-symlink directory")
        dinfo = native_data.lstat()
        if dinfo.st_uid != os.geteuid() or dinfo.st_mode & 0o022:
            raise ValueError("spotify-soloist data/ directory must be owner-controlled")
        if native_cache.exists():
            if not native_cache.is_dir():
                raise ValueError("spotify-soloist cache/ must be a non-symlink directory")
            cache_info = native_cache.lstat()
            if cache_info.st_uid != os.geteuid() or cache_info.st_mode & 0o022:
                raise ValueError("spotify-soloist cache/ directory must be owner-controlled")
        return resolved
    bin_dir = resolved / "bin"
    if bin_dir.is_symlink() or not bin_dir.is_dir():
        raise ValueError("spotify-soloist must contain soloist+data/ or a non-symlink bin/soloist")
    binfo = bin_dir.lstat()
    if binfo.st_uid != os.geteuid() or binfo.st_mode & 0o022:
        raise ValueError("spotify-soloist bin/ directory must be owner-controlled")
    cli = bin_dir / "soloist"
    if cli.is_symlink() or not cli.is_file() or not os.access(cli, os.X_OK):
        raise ValueError("spotify-soloist must contain an executable bin/soloist file")
    cinfo = cli.lstat()
    if not stat.S_ISREG(cinfo.st_mode) or cinfo.st_uid != os.geteuid() or cinfo.st_mode & 0o022:
        raise ValueError("spotify-soloist bin/soloist must be an owner-controlled regular file")
    return resolved


def _atomic_write_private(target: Path, content: str):
    if target.is_symlink():
        raise ValueError(f"Refusing to overwrite symlink: {target}")
    fd, tmp_name = tempfile.mkstemp(prefix=f".{target.name}.", dir=target.parent)
    tmp_path = Path(tmp_name)
    try:
        os.chmod(tmp_path, 0o600)
        with os.fdopen(fd, "w", encoding="utf-8") as out:
            out.write(content)
        os.replace(tmp_path, target)
    except BaseException:
        tmp_path.unlink(missing_ok=True)
        raise


def _git_head() -> str:
    """Resolve HEAD once so staged files, binaries, and source.json bind to one commit."""
    try:
        return subprocess.run(
            ["git", "--no-replace-objects", "--no-optional-locks", "-C", str(REPO_ROOT),
             "rev-parse", "--verify", "HEAD^{commit}"],
            check=True, stdout=subprocess.PIPE, stderr=subprocess.PIPE, text=True,
        ).stdout.strip()
    except (OSError, subprocess.CalledProcessError) as exc:
        raise ValueError(f"Cannot resolve HEAD of {REPO_ROOT}") from exc


def _source_record(commit: str = "HEAD") -> str:
    """Name the radio source at `commit` and the last commit that changed it.

    The worker compares the name with the one its MASC was built with. Both
    values stay the same while the radio does, so publishing an unchanged
    radio from a later commit still yields the same package.
    """
    try:
        return subprocess.run(["sh", str(SCRIPTS_LIB_DIR / "radio-source-id.sh"), str(REPO_ROOT), commit],
                              check=True, capture_output=True, text=True).stdout
    except (OSError, subprocess.CalledProcessError) as exc:
        raise ValueError(f"Cannot name the radio source at {commit} of {REPO_ROOT}") from exc


_GIT_PATHSPEC_ENV_VARS = frozenset({
    "GIT_LITERAL_PATHSPECS",
    "GIT_NOGLOB_PATHSPECS",
    "GIT_GLOB_PATHSPECS",
    "GIT_ICASE_PATHSPECS",
})


def _git_clean_pathspec_env() -> dict[str, str]:
    """Strip global git pathspec overrides that conflict with explicit --literal-pathspecs."""
    return {k: v for k, v in os.environ.items() if k not in _GIT_PATHSPEC_ENV_VARS}


def _staged_commit_mismatches(
    commit: str,
    staging: Path,
    manifest_source: bytes,
    package_files: tuple[str, ...],
    *,
    include_installer: bool = False,
) -> list[str]:
    """Return repository paths whose staged bytes or membership differ from `commit`."""
    git_env = _git_clean_pathspec_env()

    def git_bytes(*args: str) -> bytes:
        try:
            return subprocess.run(
                ["git", "--no-replace-objects", "--no-optional-locks", "--literal-pathspecs",
                 "-C", str(REPO_ROOT), *args],
                check=True, stdout=subprocess.PIPE, stderr=subprocess.PIPE, env=git_env,
            ).stdout
        except (OSError, subprocess.CalledProcessError) as exc:
            raise ValueError(f"Cannot verify staged radio files against {commit}") from exc

    mismatches: list[str] = []
    # The list comes from the index; a file removed only from the index would
    # otherwise leave the package without a file `commit` still holds.
    committed = {
        rel.as_posix()
        for raw in git_bytes("ls-tree", "-r", "-z", "--name-only", commit, "--", "addons/radio").split(b"\0")
        if raw and _packaged(rel := Path(os.fsdecode(raw)).relative_to("addons/radio"))
    }
    if committed != set(package_files):
        mismatches.extend(f"addons/radio/{rel}" for rel in sorted(committed.symmetric_difference(package_files)))

    inputs: dict[str, bytes] = {
        "addons/protocol.py": (staging / "protocol.py").read_bytes(),
        "addons/radio/lane.toml": manifest_source,
        **{f"addons/radio/{rel}": (staging / rel).read_bytes() for rel in package_files},
    }
    if include_installer:
        inputs.update({
            "scripts/install-radio.py": Path(__file__).read_bytes(),
            "scripts/lib/stable_executable.py": (SCRIPTS_LIB_DIR / "stable_executable.py").read_bytes(),
            "scripts/lib/radio-source-id.sh": (SCRIPTS_LIB_DIR / "radio-source-id.sh").read_bytes(),
        })

    # Compare the staged bytes, not just the worktree status after copying.
    tree = git_bytes("ls-tree", "-r", "-z", commit, "--", *inputs)
    blobs: dict[str, str] = {}
    for entry in tree.split(b"\0"):
        if not entry:
            continue
        meta, raw_name = entry.split(b"\t", 1)
        mode, kind, oid = meta.decode("ascii").split()
        if kind == "blob" and mode in ("100644", "100755"):
            blobs[os.fsdecode(raw_name)] = oid
    algorithm = git_bytes("rev-parse", "--show-object-format").decode("ascii").strip()
    for name, contents in inputs.items():
        blob = hashlib.new(algorithm, b"blob %d\0" % len(contents) + contents).hexdigest()
        if blobs.get(name) != blob and name not in mismatches:
            mismatches.append(name)
    return mismatches


def _package_digest(staging: Path) -> str:
    h = hashlib.sha256()
    for p in sorted(staging.rglob("*")):
        if p.is_symlink():
            raise ValueError(f"Unexpected symlink in package: {p.name}")
        if p.is_file():
            rel = str(p.relative_to(staging)).encode("utf-8")
            h.update(rel + b"\0" + hashlib.sha256(p.read_bytes()).hexdigest().encode("ascii") + b"\n")
    return h.hexdigest()


def _contains(descendant: str, commit: str) -> bool:
    """Whether a commit of this checkout holds another. One that git does not know is not held."""
    return subprocess.run(
        ["git", "--no-replace-objects", "-C", str(REPO_ROOT), "merge-base", "--is-ancestor", commit, descendant],
        stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL,
    ).returncode == 0


def _release_source(staging: Path, manifest_source: bytes, package_files: tuple[str, ...],
                    *, upgrade: bool = False, expected_head: str | None = None,
                    source_record_text: str | None = None) -> str:
    """Admit the exact inputs published by main, including the installer itself.

    An upgrade goes with a MASC install, which builds a detached commit that
    main may already have passed. It needs a merged commit, not the newest.
    """
    def git(*args: str) -> str:
        try:
            return subprocess.run(
                ["git", "--no-replace-objects", "-C", str(REPO_ROOT), *args],
                check=True, stdout=subprocess.PIPE, stderr=subprocess.PIPE, text=True,
            ).stdout.strip()
        except (OSError, subprocess.CalledProcessError) as exc:
            raise ValueError("Cannot verify origin/main for radio publication. Use --dry-run to preview.") from exc

    head = git("rev-parse", "--verify", "HEAD^{commit}")
    if expected_head is not None and head != expected_head:
        raise ValueError(
            f"Radio checkout HEAD changed during staging "
            f"({expected_head[:build_version.SHORT_COMMIT]} -> {head[:build_version.SHORT_COMMIT]}). Preview again."
        )
    if upgrade:
        if not _contains("refs/remotes/origin/main", head):
            raise ValueError(f"This checkout ({head[:build_version.SHORT_COMMIT]}) is not merged into origin/main.")
    # rev-parse names a detached HEAD "HEAD"; symbolic-ref would fail there.
    elif git("rev-parse", "--symbolic-full-name", "HEAD") != "refs/heads/main":
        raise ValueError("Publish radio only from main. Use --dry-run in development worktrees.")
    elif git("ls-remote", "--exit-code", "origin", "refs/heads/main") != f"{head}\trefs/heads/main":
        raise ValueError("The radio publisher must be at the current origin/main commit.")
    mismatches = _staged_commit_mismatches(
        head, staging, manifest_source, package_files, include_installer=True,
    )
    if mismatches:
        raise ValueError(f"Radio publication input differs from origin/main: {', '.join(mismatches)}")
    expected_record = _source_record(head)
    record_path = staging / build_version.RECORD
    if not record_path.is_file() or record_path.read_text(encoding="utf-8") != expected_record:
        raise ValueError("Staged radio source record does not match the verified commit.")
    if source_record_text is not None and source_record_text != expected_record:
        raise ValueError("Radio source record changed during staging. Preview again.")
    return head


def _exchange_names(left: Path, right: Path):
    """Keep every installed manifest readable while adopting its directory."""
    import ctypes

    libc = ctypes.CDLL(None, use_errno=True)
    if sys.platform == "darwin" and hasattr(libc, "renamex_np"):
        rename = libc.renamex_np
        rename.argtypes = (ctypes.c_char_p, ctypes.c_char_p, ctypes.c_uint)
        result = rename(os.fsencode(left), os.fsencode(right), 2)  # RENAME_SWAP
    elif sys.platform.startswith("linux") and hasattr(libc, "renameat2"):
        rename = libc.renameat2
        rename.argtypes = (ctypes.c_int, ctypes.c_char_p, ctypes.c_int, ctypes.c_char_p, ctypes.c_uint)
        result = rename(-100, os.fsencode(left), -100, os.fsencode(right), 2)  # AT_FDCWD, RENAME_EXCHANGE
    else:
        raise OSError(errno.ENOTSUP, "Atomic radio directory adoption is unavailable")
    if result != 0:
        code = ctypes.get_errno()
        raise OSError(code, os.strerror(code), os.fspath(left))


def _pending_adoption(archive: Path) -> bool:
    """Recognize only the publisher's unexchanged relative self-link."""
    try:
        info = archive.lstat()
    except FileNotFoundError:
        return False
    if (stat.S_ISLNK(info.st_mode) and info.st_uid == os.geteuid()
            and info.st_nlink == 1 and os.readlink(archive) == archive.name):
        return True
    raise ValueError("Radio package archive path is already occupied")


def _stage_publication(workspace: Path, installation: str, releases: Path, declaration: Path):
    """Use a disjoint release root so a refused promotion cannot even change
    the resolved path of the running worker. Branch installers require a real
    directory at the public name and cannot stage through a link.
    """
    parent = _ensure_safe_subdir(workspace, "packages")
    _ensure_safe_subdir(parent, releases.name)
    public = parent / installation
    archive = parent / f".{installation}.previous"
    if public.is_symlink():
        if (public.lstat().st_uid != os.geteuid()
                or os.readlink(public) not in (releases.name, archive.name)):
            raise ValueError("Unexpected radio package directory link")
        _ensure_safe_subdir(parent, os.readlink(public))
        return
    if not public.exists():
        public.symlink_to(releases.name)
        return
    _ensure_safe_subdir(parent, installation)
    if _pending_adoption(archive):
        # The swap operand is created only after the live declaration points
        # at a managed release. A later main revision can resume this step.
        manifest = tomllib.loads(_installed_text(declaration) or "").get("manifest_path")
        if not isinstance(manifest, str):
            raise ValueError("No published radio declaration for interrupted adoption")
        active = Path(manifest)
        if (active.parent.parent != releases or active.name != "lane.toml"
                or not re.fullmatch("[0-9a-f]{64}", active.parent.name)):
            raise ValueError("The current radio declaration does not point into managed releases")


def _retire_branch_staging(public: Path):
    if public.is_symlink():
        return
    # Only after switching the live declaration away from this directory.
    # Preserve every old absolute path, including during the name exchange.
    archive = public.with_name(f".{public.name}.previous")
    if not _pending_adoption(archive):
        archive.symlink_to(archive.name)
    _exchange_names(public, archive)


def _is_owned_real_dir(path: Path) -> bool:
    try:
        info = path.lstat()
    except OSError:
        return False
    return (
        stat.S_ISDIR(info.st_mode)
        and not stat.S_ISLNK(info.st_mode)
        and info.st_uid == os.geteuid()
    )


def _declared_manifest(declaration: Path, installed: str) -> Path | None:
    manifest = tomllib.loads(installed).get("manifest_path")
    if not isinstance(manifest, str):
        return None
    path = Path(manifest)
    return path if path.is_absolute() else declaration.parent / path


def _active_manifest_path(declaration: Path) -> tuple[bool, Path | None]:
    """Return (parse_ok, manifest_path). Fail closed if declaration exists but cannot be parsed."""
    try:
        installed = _installed_text(declaration)
    except (OSError, ValueError):
        return False, None
    if installed is None:
        return True, None
    try:
        path = _declared_manifest(declaration, installed)
    except tomllib.TOMLDecodeError:
        return False, None
    return path is not None, path


def _release_name_for_path(target: Path, releases_dir: Path) -> str | None:
    """If target sits at or beneath releases_dir/<64-hex>, return that <64-hex> name."""
    roots = (
        Path(os.path.normpath(releases_dir)),
        releases_dir.resolve(strict=False),
    )
    candidates = (
        Path(os.path.normpath(target)),
        target.resolve(strict=False),
    )
    for root in roots:
        for cand in candidates:
            try:
                rel = cand.relative_to(root)
            except ValueError:
                continue
            if rel.parts and HASH_DIR_RE.fullmatch(rel.parts[0]):
                return rel.parts[0]
    return None


def _path_is_within(target: Path, directory: Path) -> bool:
    roots = (
        Path(os.path.normpath(directory)),
        directory.resolve(strict=False),
    )
    candidates = (
        Path(os.path.normpath(target)),
        target.resolve(strict=False),
    )
    for root in roots:
        for cand in candidates:
            try:
                cand.relative_to(root)
                return True
            except ValueError:
                continue
    return False


def _collect_symlinked_releases(releases_dir: Path, scan_dirs: tuple[Path, ...]) -> tuple[bool, set[str]]:
    """Return (ok, hash_names) referenced by symlinks in scan_dirs pointing into releases_dir."""
    protected: set[str] = set()
    seen: set[Path] = set()
    for scan_dir in scan_dirs:
        norm = Path(os.path.normpath(scan_dir))
        if norm in seen:
            continue
        seen.add(norm)
        if not _is_owned_real_dir(scan_dir):
            continue
        try:
            with os.scandir(scan_dir) as entries:
                for entry in entries:
                    if not entry.is_symlink():
                        continue
                    raw_target = os.readlink(entry.path)
                    target = Path(raw_target)
                    if not target.is_absolute():
                        target = scan_dir / target
                    if name := _release_name_for_path(target, releases_dir):
                        protected.add(name)
        except OSError:
            return False, set()
    return True, protected


def _gc_releases(
    releases_dir: Path,
    *,
    keep: int = DEFAULT_KEEP_RELEASES,
    protected_names: set[str] | frozenset[str] = frozenset(),
    active_manifest: Path | None = None,
    extra_scan_dirs: tuple[Path, ...] = (),
) -> tuple[list[str], list[str]]:
    """Safely prune older unreferenced 64-hex release directories.

    Retains:
    - active declared hash dir (from active_manifest and protected_names)
    - any release hash dir targeted by a symlink in releases_dir, its parent, or extra_scan_dirs
    - the `keep` newest valid owner-controlled hash dirs by (mtime_ns, name)
    Never touches symlinks, non-directories, non-hex entries, or dirs owned by another uid.
    Returns (removed_names, errors).
    """
    keep = _validate_keep_releases(keep)
    if not _is_owned_real_dir(releases_dir) or not _is_owned_real_dir(releases_dir.parent):
        return [], []
    scan_dirs = (releases_dir, releases_dir.parent, *extra_scan_dirs)
    scan_ok, symlink_refs = _collect_symlinked_releases(releases_dir, scan_dirs)
    if not scan_ok:
        return [], [f"Skipped GC for {releases_dir}: unable to inspect symlinks"]
    protected = set(protected_names) | symlink_refs
    if active_manifest is not None:
        if active_name := _release_name_for_path(active_manifest, releases_dir):
            protected.add(active_name)
    candidates: list[tuple[int, str, Path]] = []
    try:
        with os.scandir(releases_dir) as entries:
            for entry in entries:
                if not HASH_DIR_RE.fullmatch(entry.name):
                    continue
                try:
                    info = entry.stat(follow_symlinks=False)
                except OSError:
                    continue
                if (not stat.S_ISDIR(info.st_mode)
                        or stat.S_ISLNK(info.st_mode)
                        or info.st_uid != os.geteuid()):
                    continue
                candidates.append((info.st_mtime_ns, entry.name, Path(entry.path)))
    except OSError as exc:
        return [], [f"Skipped GC for {releases_dir}: {exc}"]
    candidates.sort(key=lambda item: (item[0], item[1]), reverse=True)
    protected.update(name for _, name, _ in candidates[:keep])
    removed: list[str] = []
    errors: list[str] = []
    for _, name, path in candidates:
        if name in protected:
            continue
        if not _is_owned_real_dir(path):
            continue
        try:
            shutil.rmtree(path)
            removed.append(name)
        except OSError as exc:
            errors.append(f"Failed to prune {path}: {exc}")
    return removed, errors


def _cleanup_previous_archive(
    packages_dir: Path,
    installation: str,
    releases: Path,
    declaration: Path,
) -> bool:
    """Remove `.<installation>.previous` when `<installation>` already points to `releases`
    and no adoption or live reference remains."""
    if not _is_owned_real_dir(packages_dir):
        return False
    public = packages_dir / installation
    archive = packages_dir / f".{installation}.previous"
    try:
        pub_info = public.lstat()
    except OSError:
        return False
    if (not stat.S_ISLNK(pub_info.st_mode)
            or pub_info.st_uid != os.geteuid()
            or os.readlink(public) != releases.name):
        return False
    try:
        arch_info = archive.lstat()
    except FileNotFoundError:
        return False
    except OSError:
        return False
    if (stat.S_ISLNK(arch_info.st_mode)
            or not stat.S_ISDIR(arch_info.st_mode)
            or arch_info.st_uid != os.geteuid()):
        return False
    parse_ok, active_manifest = _active_manifest_path(declaration)
    if not parse_ok:
        return False
    if active_manifest is not None and _path_is_within(active_manifest, archive):
        return False
    try:
        with os.scandir(packages_dir) as entries:
            for entry in entries:
                if not entry.is_symlink():
                    continue
                raw_target = os.readlink(entry.path)
                target = Path(raw_target)
                if not target.is_absolute():
                    target = packages_dir / target
                if _path_is_within(target, archive):
                    return False
    except OSError:
        return False
    shutil.rmtree(archive)
    return True


def _prune_after_promotion(
    *,
    workspace: Path,
    installation: str,
    releases: Path,
    declaration: Path,
    active_digest: str,
    data_dir: Path | None,
    keep_releases: int,
) -> dict:
    parse_ok, active_manifest = _active_manifest_path(declaration)
    if not parse_ok:
        return {
            "pruned_releases": {},
            "previous_archive_removed": False,
            "errors": [f"Skipped GC: could not parse {declaration}"],
        }
    pruned: dict[str, list[str]] = {}
    errors: list[str] = []
    gc_specs: list[tuple[Path, tuple[Path, ...]]] = [(releases, ())]
    if data_dir is not None:
        gc_specs.append((data_dir / "public-receiver" / "releases", (data_dir,)))
    ws_public_releases = workspace / "public-receiver" / "releases"
    if all(os.path.normpath(ws_public_releases) != os.path.normpath(p) for p, _ in gc_specs):
        gc_specs.append((ws_public_releases, (workspace,)))
    for gc_dir, extra_dirs in gc_specs:
        removed, dir_errors = _gc_releases(
            gc_dir,
            keep=keep_releases,
            protected_names={active_digest},
            active_manifest=active_manifest,
            extra_scan_dirs=extra_dirs,
        )
        if removed:
            pruned[str(gc_dir)] = removed
        errors.extend(dir_errors)
    previous_removed = False
    try:
        previous_removed = _cleanup_previous_archive(releases.parent, installation, releases, declaration)
    except OSError as exc:
        errors.append(f"Failed to remove previous archive: {exc}")
    for err in errors:
        print(f"Warning: {err}", file=sys.stderr)
    return {
        "pruned_releases": pruned,
        "previous_archive_removed": previous_removed,
        "errors": errors,
    }


@contextmanager
def _publication_lock(config_dir: Path, *, dry_run: bool):
    if dry_run:
        yield
        return
    config_dir.mkdir(parents=True, exist_ok=True, mode=0o700)
    fd = os.open(config_dir, os.O_RDONLY | os.O_DIRECTORY | os.O_NOFOLLOW)
    try:
        fcntl.flock(fd, fcntl.LOCK_EX)
        _ensure_safe_subdir(config_dir, "lane-addons")
        _ensure_safe_subdir(config_dir, "patches")
        yield
    finally:
        os.close(fd)


def _installed_text(path: Path) -> str | None:
    try:
        return read_private_file(path).decode("utf-8")
    except FileNotFoundError:
        return None


STATION_PROBE_SECONDS = 1.0


def _live_station_socket(declaration: Path) -> Path | None:
    """The socket the live controller connects to, or None for an embedded clock."""
    installed = _installed_text(declaration)
    if installed is None:
        return None
    manifest = tomllib.loads(installed).get("manifest_path")
    if not isinstance(manifest, str):
        raise ValueError("the live declaration names no manifest_path")
    # MASC resolves a relative manifest_path against the declaration directory.
    manifest_path = Path(manifest) if Path(manifest).is_absolute() else declaration.parent / manifest
    text = _installed_text(manifest_path)
    if text is None:
        raise ValueError(f"the live manifest is missing: {manifest_path}")
    command = tomllib.loads(text).get("command")
    if not isinstance(command, list):
        raise ValueError(f"the live manifest has no command: {manifest_path}")
    if "--station-socket" not in command:
        return None
    at = command.index("--station-socket") + 1
    if at >= len(command) or not isinstance(command[at], str):
        raise ValueError(f"the live manifest names no station socket: {manifest_path}")
    return Path(command[at])


def _station_listens(path: Path) -> bool:
    """Whether a station still accepts connections on its socket."""
    with socket.socket(socket.AF_UNIX) as probe:
        probe.settimeout(STATION_PROBE_SECONDS)
        try:
            probe.connect(str(path))
        except (FileNotFoundError, ConnectionRefusedError):
            return False
        except (TimeoutError, BlockingIOError):
            return True
    return True


def _keep_clock_owner(declaration: Path, station_socket: Path | None, *, embedded_clock: bool):
    """An update never moves the clock implicitly.

    A separate station keeps the clock lock. A controller published without
    its socket starts an embedded clock instead, which cannot take that lock and
    exits at every attach while Keepers lose the radio tools. Either explicit
    flag states the owner, so a missing live manifest blocks only an update
    that names neither.
    """
    if embedded_clock:
        return
    try:
        live_socket = _live_station_socket(declaration)
    except (OSError, ValueError) as exc:
        if station_socket is not None:
            # The flag names the owner. MASC cannot load an installation whose
            # manifest is unreadable, so no running controller depends on it.
            return
        raise ValueError(
            f"Cannot tell whether the live installation drives a separate station: {exc}. "
            "Pass --station-socket with its socket to keep one, or --embedded-clock for a clock in MASC."
        ) from exc
    if live_socket is None:
        return
    if station_socket is None:
        raise ValueError(
            f"The live installation drives the separate station at {live_socket}. "
            f"Pass --station-socket {shlex.quote(str(live_socket))} to keep it. To return the clock to MASC, "
            "stop and disable that station service first, then pass --embedded-clock."
        )
    # The station reads its socket from its own package, so a running station
    # keeps the old one until its service restarts with the new package.
    if station_socket != live_socket and _station_listens(live_socket):
        raise ValueError(
            f"A station is still listening at {live_socket}, not at {station_socket}. "
            f"Pass --station-socket {shlex.quote(str(live_socket))} to keep it, or stop that station "
            "service before moving its socket."
        )


class _UpgradeFrom(NamedTuple):
    """The installed station that an upgrade read, and the webhooks it is to have."""
    declaration: str
    outputs: frozenset[str]
    webhooks: list[dict[str, object]]


def _publish_pair(declaration: Path, patch: Path, next_declaration: str, next_patch: str | None,
                  *, dry_run: bool, publish: str | None, prepare,
                  upgrade_from: _UpgradeFrom | None = None, review_routes=()) -> tuple[str, bool]:
    # The preview binds both the current and proposed pair, including the
    # immutable manifest path. A stale plan must never overwrite a newer one.
    old_declaration, old_patch = _installed_text(declaration), _installed_text(patch)
    # An upgrade takes its options from the station *before* it stages a
    # preview. The preview ID alone cannot detect a change in that interval.
    if upgrade_from is not None:
        if old_declaration != upgrade_from.declaration:
            raise ValueError("The radio installation changed while preparing the upgrade.")
        if tomllib.loads(next_declaration).get("webhooks", []) != upgrade_from.webhooks:
            raise ValueError("The people of station.toml changed while preparing the upgrade.")
    plan = json.dumps([str(declaration), old_declaration, old_patch, next_declaration, next_patch, review_routes])
    publish_id = hashlib.sha256(plan.encode()).hexdigest()
    changed = (old_declaration, old_patch) != (next_declaration, next_patch)
    if dry_run:
        return publish_id, changed
    if old_declaration is not None:
        old = tomllib.loads(old_declaration)
        new = tomllib.loads(next_declaration)
        if (old.get("enabled", True) is not True or old.get("operator_authority") is not True
                or any(old.get(k) != new[k] for k in ("id", "run_id", "binding"))
                or old.keys() - new.keys() - {"enabled"}):
            raise ValueError("Refusing to replace a disabled or operator-customized declaration.")
    if old_patch is not None and tomllib.loads(old_patch).get("patch", {}).get("enabled") is not True:
        raise ValueError("Refusing to re-enable a disabled station patch.")
    existing = old_declaration is not None or old_patch is not None
    if (publish is not None or (existing and changed)) and publish != publish_id:
        raise ValueError("Radio update needs the current --publish ID from --dry-run with these options.")
    prepare()
    if (_installed_text(declaration), _installed_text(patch)) != (old_declaration, old_patch):
        raise ValueError("Station configuration changed during preparation. Preview again.")
    if old_patch != next_patch:
        _atomic_write_private(patch, next_patch)
    try:
        if (_installed_text(declaration), _installed_text(patch)) != (old_declaration, next_patch):
            raise ValueError("Station configuration changed before publication. Preview again.")
        if old_declaration != next_declaration:
            _atomic_write_private(declaration, next_declaration)
    except (OSError, ValueError):
        if old_patch != next_patch and _installed_text(patch) == next_patch:
            if old_patch is None:
                patch.unlink()
            else:
                _atomic_write_private(patch, old_patch)
        raise
    return publish_id, changed


def _toml_key(value: str) -> str:
    if value and all(c.isalnum() or c in "-_" for c in value):
        return value
    return _quote(value)


def _cable_text(cable_id: str, source: str, target: str, wake: str) -> str:
    return (
        f'\n[[cables]]\nid = {_quote(cable_id)}\n'
        f'from = {_quote(source)}\n'
        f'to = {_quote(target)}\n'
        f'wake = {_quote(wake)}\nwhen = "any"\nexclude_actor = false\n'
    )


class _Cable(NamedTuple):
    id: str
    source: str
    target: str
    wake: str
    shared: bool = False


def _add_cables(installed: str, planned: Iterable[_Cable]) -> str:
    """Connect the planned outputs. An output that is one person's own keeps the cable it has.

    Wake never identifies a cable's role.
    """
    cables = tomllib.loads(installed).get("cables", [])
    ids = {c["id"] for c in cables}
    additions = []
    for cable in planned:
        if any(c["from"] == cable.source and (not cable.shared or c["to"] == cable.target) for c in cables):
            continue
        if cable.id in ids:
            raise ValueError(f"Patch already uses {cable.id} for a different output. Check its routing.")
        additions.append(_cable_text(cable.id, cable.source, cable.target, cable.wake))
    return installed + "".join(additions)


def _is_header(line: str) -> bool:
    try:
        return line.lstrip().startswith("[") and bool(tomllib.loads(line))
    except tomllib.TOMLDecodeError:
        return False


def _without_cables(installed: str, gone: set[str]) -> str:
    """Take whole [[cables]] blocks out of the patch. What is written between blocks stays."""
    expected = tomllib.loads(installed)
    expected["cables"] = [cable for cable in expected["cables"] if cable["id"] not in gone]
    lines = installed.splitlines(keepends=True)
    starts = [*(i for i, line in enumerate(lines) if _is_header(line)), len(lines)]
    cut: set[int] = set()
    for start, end in zip(starts, starts[1:]):
        while not lines[end - 1].strip() or lines[end - 1].lstrip().startswith("#"):
            end -= 1
        try:
            cables = tomllib.loads("".join(lines[start:end])).get("cables", [])
        except tomllib.TOMLDecodeError:
            continue
        if len(cables) == 1 and cables[0].get("id") in gone:
            blank_above = start > 0 and not lines[start - 1].strip()
            cut.update(range(start - blank_above, end))
    rest = "".join(line for i, line in enumerate(lines) if i not in cut)
    if {"cables": [], **tomllib.loads(rest)} != expected:
        raise ValueError("Cannot take the cables of a person who left out of the patch. Check its layout.")
    return rest


# The prefixes of the outputs that belong to one person.
LINE_ROLES = ("mic", "script", "panel", "desk", "return")


def _output(installation: str, name: str) -> str:
    return f"addon:{installation}/{installation}.out.{name}"


def _inbox(keeper: str) -> str:
    return f"keeper:{keeper}.in.inbox"


class _PrivateLine(NamedTuple):
    keeper: str
    wake: str
    receives_questions: bool


class _Wiring(NamedTuple):
    outputs: str
    webhooks: str
    patch: str
    lines: dict[str, _PrivateLine | None]
    cables: dict[str, list[_Cable]]
    returns: list[str]


def _render_outputs_and_cables(
    installation: str, station: StationConfig, review_to: tuple[str, ...] = (), *, steer: bool = False,
) -> _Wiring:
    hosts, panelists = station.all_participants()
    standby_hosts = station.all_standby_hosts()
    newsroom = station.all_newsroom()
    output_blocks: list[str] = []
    webhook_blocks: list[str] = []
    cable_blocks: list[str] = []
    returns: list[str] = []
    # Port allocation happens once. Both the cable and the operator's
    # invitation declaration use this plan, including on a return line.
    lines: dict[str, _PrivateLine | None] = {
        "cue": None, "requests": None, REQUEST_RECEIVED: None, PROGRAMME_ENDED: None, "script_review": None,
    }

    # The cables that come with a person's line.
    cables: dict[str, list[_Cable]] = {}

    def cable(cable_id: str, output: str, target: str, wake: str = "now", *, shared: bool = False) -> _Cable:
        made = _Cable(cable_id, _output(installation, output), target, wake, shared)
        cable_blocks.append(_cable_text(made.id, made.source, made.target, made.wake))
        return made

    def route(prefix: str, name: str, wake: str = "now", *, receives_questions: bool = False) -> str:
        b = binding_id(prefix, name)
        line = _PrivateLine(name, wake, receives_questions)
        if b in lines and lines[b] != line:
            raise ValueError(f"Conflicting recipients or delivery roles for output {b}")
        lines[b] = line
        return b

    for index, target in enumerate(dict.fromkeys(review_to), 1):
        cable(f"review-route-{index}", "script_review", plain(target))

    for name in [*hosts, *standby_hosts]:
        route("mic", name)
    for name in [*hosts, *standby_hosts, *newsroom]:
        route("script", name)
    for name in panelists:
        route("panel", name, receives_questions=True)
    for name in newsroom:
        route("desk", name)
    if steer:
        # One return line per person across channels and roles. Invitations,
        # newsroom pitches, listener messages and idle notices stay separate.
        guests = set(panelists)
        for name in [*hosts, *standby_hosts, *panelists]:
            returns.append(route("return", name, "steer", receives_questions=name in guests))

    for b, line in lines.items():
        if line is None:
            continue
        output_blocks.append(f'\n[world.outputs.{_toml_key(b)}]\nlanes = [{_quote(f"radio/{b}")}]\n')
        cables[b] = [cable(b, b, _inbox(line.keeper), line.wake)]

    for h in hosts:
        cables[binding_id("mic", h)].append(
            cable(binding_id("requests", h), "requests", _inbox(h), "carry", shared=True))

    for b, line in lines.items():
        fork = (f'fork = {{ kind = "radio_panel", guest = {_quote(line.keeper)} }}\n'
                if line is not None and line.receives_questions else "")
        webhook_blocks.append(
            f'\n[[webhooks]]\nid = {_quote(b)}\n'
            'direction = "inbound"\nprotocol = "masc_v1"\n'
            'identity = { kind = "installation" }\n'
            f'output_id = {_quote(b)}\n'
            'secret_name = "signing"\n'
            + fork
        )

    # A personal Keeper takes rows only from an operator patch. The operator
    # who runs the installer writes this file for a new station, so hosts,
    # panelists and editors with an account owner receive its cables. A
    # reinstall keeps an existing patch as it is (see preserve_patch).
    patch_toml = (
        "[patch]\n"
        f"name = {_quote(station.name)}\n"
        f"description = {_quote(station.motto or 'Multi-channel radio broadcast patch')}\n"
        "enabled = true\n"
        "operator_authority = true\n"
        + "".join(cable_blocks)
    )
    return _Wiring("".join(output_blocks), "".join(webhook_blocks), patch_toml, lines, cables,
                   list(dict.fromkeys(returns)))


def _follow_people(installation: str, installed: str, wiring: _Wiring, outputs: frozenset[str]) -> str:
    """Connect the people who came since [outputs] were published, and disconnect those who left.

    Only a cable as this script writes it goes. One that the operator drew stays.
    """
    cables = {c["id"]: (c["from"], c["to"]) for c in tomllib.loads(installed).get("cables", [])}
    gone: set[str] = set()
    for name, (source, target) in cables.items():
        who = target.removeprefix("keeper:").removesuffix(".in.inbox")
        if (name not in outputs or name in wiring.lines or source != _output(installation, name)
                or target != _inbox(who) or all(name != binding_id(role, who) for role in LINE_ROLES)):
            continue
        gone.add(name)
        requests = binding_id("requests", who)
        if name == binding_id("mic", who) and cables.get(requests) == (_output(installation, "requests"), target):
            gone.add(requests)
    rest = _without_cables(installed, gone) if gone else installed
    return _add_cables(rest, (cable for line, made in wiring.cables.items() if line not in outputs for cable in made))


def _render_manifest(
    *,
    source: str,
    installation: str,
    python_bin: str,
    base_path: Path,
    masc_port: int,
    data_dir: Path | None,
    music_dir: Path | None,
    media_dir: Path | None,
    web_port: int | None,
    local_port: int | None,
    origin: str | None,
    ffmpeg: str | None,
    elevenlabs_key_file: Path | None,
    runtime_tts: bool,
    voice_python: str | None,
    voice_model_dir: Path | None,
    apple_music_token_file: Path | None,
    spotify_toml: Path | None,
    spotify_soloist: Path | None,
    image_gen: Path | None,
    video_gen: Path | None,
    music_gen: Path | None,
    local_audio: bool,
    local_channel: str | None,
    no_youtube: bool,
    extra_outputs: str,
    dialogue_model: str | None = None,
    dialogue_chime: bool = False,
    station_socket: Path | None = None,
    decide: str | None = None,
    recording: str | None = None,
    prepare_panel: bool = False,
    presenter_review: PresenterReview = PresenterReview.INVITATION,
) -> str:
    parsed = tomllib.loads(source)
    cmd = list(parsed["command"])
    cmd[0] = python_bin
    # The published package owns the sender even after the next MASC upgrade.
    cmd.extend(["--patchbay-worker", f"./{PATCHBAY_WORKER}"])
    if station_socket is not None:
        cmd.extend(["--station-socket", str(station_socket)])
    cmd.extend(["--base-path", str(base_path), "--masc-port", str(masc_port), "--installation", installation])
    if presenter_review == PresenterReview.PATCH:
        cmd.extend(["--presenter-review", presenter_review.value])
    if data_dir is not None:
        cmd.extend(["--data-dir", str(data_dir)])
    if music_dir is not None:
        cmd.extend(["--music-dir", str(music_dir)])
    if media_dir is not None:
        cmd.extend(["--media-dir", str(media_dir)])
    if web_port is not None:
        cmd.extend(["--web-port", str(web_port)])
    if local_port is not None:
        cmd.extend(["--local-port", str(local_port)])
    if origin is not None:
        cmd.extend(["--origin", origin])
    if ffmpeg is not None:
        cmd.extend(["--ffmpeg", ffmpeg])
    if decide is not None:
        cmd.extend(["--decide", decide])
    if recording is not None:
        cmd.extend(["--recording", recording])
    if elevenlabs_key_file is not None:
        cmd.extend(["--elevenlabs-key-file", str(elevenlabs_key_file)])
    if dialogue_model is not None:
        cmd.extend(["--dialogue-model", DialogueModel(dialogue_model).value])
    if dialogue_chime:
        cmd.append("--dialogue-chime")
    if prepare_panel:
        cmd.append("--prepare-panel")
    if runtime_tts:
        cmd.append("--runtime-tts")
    if voice_python is not None:
        cmd.extend(["--voice-python", voice_python])
    if voice_model_dir is not None:
        cmd.extend(["--voice-model-dir", str(voice_model_dir)])
    if apple_music_token_file is not None:
        cmd.extend(["--apple-music-token-file", str(apple_music_token_file)])
    if spotify_toml is not None:
        cmd.extend(["--spotify-toml", str(spotify_toml)])
    if spotify_soloist is not None:
        cmd.extend(["--spotify-soloist", str(spotify_soloist)])
    if image_gen is not None:
        cmd.extend(["--image-gen", str(image_gen)])
    if video_gen is not None:
        cmd.extend(["--video-gen", str(video_gen)])
    if music_gen is not None:
        cmd.extend(["--music-gen", str(music_gen)])
    if local_audio:
        cmd.append("--local-audio")
    if local_channel is not None:
        cmd.extend(["--local-channel", local_channel])
    if no_youtube:
        cmd.append("--no-youtube")

    # Update only root-table `id` and `command` declarations (never inside
    # multiline strings, arrays, or `[table]` / `[[array-of-tables]]` sections)
    # and verify full TOML round-trip parity for all untouched root keys.
    original = tomllib.loads(source)
    rewritten = _rewrite_root_toml_keys(
        source,
        {
            "id": _quote(installation),
            "command": json.dumps(cmd, ensure_ascii=False),
        },
    )
    verified_base = tomllib.loads(rewritten)
    if verified_base.get("id") != installation or verified_base.get("command") != cmd:
        raise ValueError("rendered lane.toml failed root id/command round-trip verification")
    for key, val in original.items():
        if key in ("id", "command"):
            continue
        if verified_base.get(key) != val:
            raise ValueError(f"rendered lane.toml unexpectedly altered root key {key!r}")
    if not rewritten.endswith("\n"):
        rewritten += "\n"
    rendered = rewritten + extra_outputs
    verified = tomllib.loads(rendered)
    if verified.get("id") != installation or verified.get("command") != cmd:
        raise ValueError("rendered lane.toml failed final round-trip verification")
    return rendered


def _scan_toml_string(src: str, pos: int) -> int:
    """Return index immediately after a TOML string literal starting at `pos`."""
    n = len(src)
    if src.startswith('"""', pos):
        i = pos + 3
        while i < n:
            if src[i] == "\\":
                i += 2
                continue
            if src.startswith('"""', i):
                # Consume up to 2 extra quotes belonging to the string tail (TOML spec).
                end = i + 3
                while end < n and end - (i + 3) < 2 and src[end] == '"':
                    end += 1
                return end
            i += 1
        raise ValueError("unterminated TOML multiline basic string")
    if src.startswith("'''", pos):
        found = src.find("'''", pos + 3)
        if found == -1:
            raise ValueError("unterminated TOML multiline literal string")
        close_end = found + 3
        end = close_end
        while end < n and end - close_end < 2 and src[end] == "'":
            end += 1
        return end
    quote = src[pos]
    i = pos + 1
    while i < n:
        ch = src[i]
        if ch == "\\" and quote == '"':
            i += 2
            continue
        if ch == quote:
            return i + 1
        if ch in "\r\n":
            raise ValueError("unterminated TOML single-line string")
        i += 1
    raise ValueError("unterminated TOML string")


def _scan_toml_value_end(src: str, pos: int) -> int:
    """Return index at the end of a TOML value expression (before newline/EOF)."""
    n = len(src)
    i = pos
    bracket_depth = 0
    brace_depth = 0
    while i < n:
        ch = src[i]
        if ch in ('"', "'"):
            i = _scan_toml_string(src, i)
            continue
        if ch == "#":
            while i < n and src[i] not in "\r\n":
                i += 1
            if bracket_depth == 0 and brace_depth == 0:
                return i
            continue
        if ch == "[":
            bracket_depth += 1
        elif ch == "]":
            bracket_depth = max(0, bracket_depth - 1)
        elif ch == "{":
            brace_depth += 1
        elif ch == "}":
            brace_depth = max(0, brace_depth - 1)
        elif ch in "\r\n" and bracket_depth == 0 and brace_depth == 0:
            return i
        i += 1
    return i


def _rewrite_root_toml_keys(source: str, replacements: dict[str, str]) -> str:
    """Replace top-level TOML keys strictly in the root table, preserving everything else."""
    n = len(source)
    i = 0
    out: list[str] = []
    replaced: set[str] = set()
    while i < n:
        line_start = i
        while i < n and source[i] in " \t":
            i += 1
        if i >= n:
            out.append(source[line_start:i])
            break
        ch = source[i]
        if ch in "\r\n":
            i += 1
            out.append(source[line_start:i])
            continue
        if ch == "#":
            while i < n and source[i] not in "\r\n":
                i += 1
            if i < n and source[i] == "\r":
                i += 1
            if i < n and source[i] == "\n":
                i += 1
            out.append(source[line_start:i])
            continue
        if ch == "[":
            # First table / array-of-tables header ends the root table.
            out.append(source[line_start:])
            break

        # Parse a root-table key (bare or quoted; ignore dotted keys by checking `=`).
        key_start = i
        if ch in ('"', "'"):
            key_end = _scan_toml_string(source, i)
            key_name = tomllib.loads(f"{source[key_start:key_end]} = 0")
            key_str = next(iter(key_name))
            i = key_end
        else:
            while i < n and (source[i].isalnum() or source[i] in "_-"):
                i += 1
            key_str = source[key_start:i]

        while i < n and source[i] in " \t":
            i += 1
        if i >= n or source[i] != "=":
            # Dotted key or non-target syntax: skip the whole statement verbatim.
            stmt_end = _scan_toml_value_end(source, i)
            if stmt_end < n and source[stmt_end] == "\r":
                stmt_end += 1
            if stmt_end < n and source[stmt_end] == "\n":
                stmt_end += 1
            out.append(source[line_start:stmt_end])
            i = stmt_end
            continue

        i += 1
        while i < n and source[i] in " \t":
            i += 1
        val_end = _scan_toml_value_end(source, i)
        nl_start = val_end
        if val_end < n and source[val_end] == "\r":
            val_end += 1
        if val_end < n and source[val_end] == "\n":
            val_end += 1
        if key_str in replacements and key_str not in replaced:
            out.append(f"{key_str} = {replacements[key_str]}{source[nl_start:val_end]}")
            replaced.add(key_str)
        else:
            out.append(source[line_start:val_end])
        i = val_end

    missing = sorted(set(replacements) - replaced)
    if missing:
        raise ValueError(f"lane.toml missing root key(s): {', '.join(missing)}")
    return "".join(out)


def _resolve_config_dir(workspace: Path, explicit: Path | None) -> Path:
    raw = explicit.expanduser() if explicit is not None else workspace / "config"
    if raw.is_symlink():
        raise ValueError("config directory must not be a symlink")
    if raw.exists():
        info = raw.lstat()
        if not stat.S_ISDIR(info.st_mode) or info.st_uid != os.geteuid() or info.st_mode & 0o022:
            raise ValueError("config directory must be owner-controlled")
    return raw.resolve()


def _carry_program(name: str, source: str, package: Path, *, expected_source: str):
    """Put a copy into the package, check its keys, and check that it was built from expected_source."""
    copy = package / name
    shutil.copyfile(source, copy)
    os.chmod(copy, 0o700)
    try:
        greeting = subprocess.run([copy], cwd=package, stdin=subprocess.DEVNULL, stdout=subprocess.PIPE,
                                  timeout=PROGRAM_GREETING_SECONDS).stdout
    except (OSError, subprocess.TimeoutExpired) as exc:
        raise ValueError(f"{name} does not name its keys ({type(exc).__name__}): {source}") from exc
    if not PROGRAMS[name](greeting.decode("utf-8", "replace")):
        raise ValueError(f"{name} names other keys than this package. Pass the one built from this commit: {source}")
    try:
        provenance = subprocess.run(
            [copy, "--source-id"], cwd=package, stdin=subprocess.DEVNULL,
            stdout=subprocess.PIPE, stderr=subprocess.PIPE, timeout=PROGRAM_GREETING_SECONDS,
        )
    except (OSError, subprocess.TimeoutExpired) as exc:
        raise ValueError(f"{name} does not report its radio source ID ({type(exc).__name__}): {source}") from exc
    reported_stamp = provenance.stdout.decode("utf-8", "replace").strip()
    named = build_version.NAMED.fullmatch(reported_stamp) if provenance.returncode == 0 else None
    if named is None:
        raise ValueError(
            f"{name} does not report a valid radio source ID (exit {provenance.returncode}). "
            f"Pass the one built from this commit: {source}"
        )
    if named[1] != expected_source:
        raise ValueError(
            f"{name} was built from radio source {named[1]}, not {expected_source}. "
            f"Pass the one built from this commit: {source}"
        )


def _carry_patchbay(source: str, staging: Path) -> Path:
    """Pin the MASC companion in the same digest as this station's command."""
    path = _stable_executable_path(source, PATCHBAY_WORKER, allow_which=True)
    copy = staging / PATCHBAY_WORKER
    shutil.copyfile(path, copy)
    copy.chmod(0o700)
    try:
        check = subprocess.run([copy, "radio-patchbay", "--protocol"], cwd=staging,
                               stdin=subprocess.DEVNULL, capture_output=True, timeout=PROGRAM_GREETING_SECONDS)
    except (OSError, subprocess.TimeoutExpired) as exc:
        raise ValueError(f"Cannot check the radio protocol of {path}") from exc
    if check.returncode or not compatible(check.stdout.decode("utf-8", "replace")):
        raise ValueError(f"Use a {PATCHBAY_WORKER} with the radio Patchbay protocol: {path}")
    return copy


def _review_routes(program: Path, config: Path, installation: str, *, replacing: bool) -> list[dict]:
    """Use the rack's own parser and graph search. A route is not a delivery receipt."""
    command = [program, "radio-patchbay", "--routes", "--config-root", config, "--installation", installation]
    if replacing:
        command.append("--replace-station-patch")
    try:
        check = subprocess.run(command, stdin=subprocess.DEVNULL, capture_output=True, timeout=PROGRAM_GREETING_SECONDS)
        if check.returncode:
            raise ValueError(f"Cannot verify presenter review: {check.stderr.decode('utf-8', 'replace').strip()}")
        routes = json.loads(check.stdout)
    except (OSError, subprocess.TimeoutExpired, json.JSONDecodeError) as exc:
        raise ValueError("Cannot read the installed presenter review routes") from exc
    def listener(value) -> bool:
        return (isinstance(value, dict) and set(value) == {"patch", "digest", "inputs", "walks"}
                and isinstance(value["patch"], str) and bool(value["patch"])
                and isinstance(value["digest"], str) and HASH_DIR_RE.fullmatch(value["digest"]) is not None
                and isinstance(value["inputs"], list) and bool(value["inputs"])
                and all(isinstance(jack, str) and jack for jack in value["inputs"])
                and isinstance(value["walks"], list)
                and all(isinstance(walk, dict) and set(walk) == {"walk", "keeper"}
                        and all(isinstance(name, str) and name for name in walk.values()) for walk in value["walks"]))

    if not isinstance(routes, list) or not all(listener(route) for route in routes):
        raise ValueError("Invalid presenter review route report")
    if not any(route["walks"] for route in routes):
        raise ValueError(f"No enabled patch leads addon:{installation}/{installation}.out.exact:script_verdict to a walk")
    return routes


def install_radio(args, *, upgrade_from: _UpgradeFrom | None = None) -> dict:
    upgrade = upgrade_from is not None
    installation = slug(args.installation, "installation")
    keep_releases = _validate_keep_releases(getattr(args, "keep_releases", DEFAULT_KEEP_RELEASES))
    masc_port = _validate_port(args.masc_port, "masc-port")
    assert masc_port is not None
    web_port = _validate_port(args.web_port, "web-port")
    local_port = _validate_port(args.local_port, "local-port")
    origin = _validate_origin(args.origin) if args.origin else None
    local_channel = slug(args.local_channel, "local-channel") if args.local_channel else None

    python_bin = _stable_executable_path(args.python or sys.executable, "python")
    station_socket = getattr(args, "station_socket", None)
    if station_socket is not None:
        station_socket = Path(station_socket)
        if not station_socket.is_absolute() or station_socket.is_symlink():
            raise ValueError("station-socket must be an absolute socket path")
        parent = _validate_data_dir(station_socket.parent)
        if parent.stat().st_mode & 0o077:
            raise ValueError("station-socket directory must be private (chmod 700)")
        if station_socket.exists() and not station_socket.is_socket():
            raise ValueError("station-socket must not replace an existing file")
        station_socket = parent / station_socket.name
        # sun_path holds 108 bytes on Linux and 104 on macOS, including NUL.
        limit = 107 if sys.platform.startswith("linux") else 103
        if len(os.fsencode(station_socket)) > limit:
            raise ValueError(f"Resolved station-socket path exceeds {limit} bytes")

    ffmpeg_bin = (
        _stable_executable_path(args.ffmpeg, "ffmpeg", allow_which=True)
        if args.ffmpeg
        else None
    )
    programs = {}
    for name, path in (("masc-radio-decide", getattr(args, "decide", None)),
                       ("masc-radio-recording", getattr(args, "recording", None))):
        if path:
            try:
                programs[name] = _stable_executable_path(path, name, allow_which=True)
            except ValueError as exc:
                raise ValueError(f"{exc}. Pass the one built from the commit you publish.") from exc

    key_file = _validate_regular_no_symlink(args.elevenlabs_key_file, "elevenlabs-key-file", secret=True) if args.elevenlabs_key_file else None
    voice_python = _stable_executable_path(args.voice_python, "voice-python") if args.voice_python else None
    voice_model_dir = _validate_data_dir(args.voice_model_dir) if args.voice_model_dir else None
    data_dir = _validate_data_dir(args.data_dir) if args.data_dir else None
    review = args.presenter_review
    if review == PresenterReview.PATCH and (data_dir is None or not (data_dir / "station.toml").is_file()):
        raise ValueError("script_verdict needs --data-dir with station.toml")
    music_dir = _validate_data_dir(args.music_dir) if args.music_dir else None
    media_dir_raw = getattr(args, "media_dir", None)
    media_dir = _validate_data_dir(media_dir_raw) if media_dir_raw else None
    apple_raw = getattr(args, "apple_music_token_file", None)
    apple_token_file = _validate_regular_no_symlink(apple_raw, "apple-music-token-file", secret=True, max_bytes=8192) if apple_raw else None
    sp_toml_raw = getattr(args, "spotify_toml", None)
    spotify_toml = None
    if sp_toml_raw:
        sp_path = Path(sp_toml_raw)
        if sp_path.is_symlink():
            raise ValueError("spotify-toml must not be a symlink")
        try:
            load_spotify_toml(sp_path)
        except OSError as exc:
            raise ValueError(f"spotify-toml cannot be read safely: {exc.strerror or type(exc).__name__}") from None
        spotify_toml = sp_path.resolve(strict=True)
    elif data_dir is not None:
        auto_sp = data_dir / "spotify.toml"
        if auto_sp.is_symlink():
            raise ValueError("spotify.toml must not be a symlink")
        try:
            load_spotify_toml(auto_sp)
        except FileNotFoundError:
            pass
        except OSError as exc:
            raise ValueError(f"spotify.toml cannot be read safely: {exc.strerror or type(exc).__name__}") from None
    soloist_raw = getattr(args, "spotify_soloist", None)
    spotify_soloist = _validate_soloist_dir(soloist_raw) if soloist_raw else None
    image_gen_raw = getattr(args, "image_gen", None)
    image_gen = _validate_regular_no_symlink(image_gen_raw, "image-gen", executable=True) if image_gen_raw else None
    video_gen_raw = getattr(args, "video_gen", None)
    video_gen = _validate_regular_no_symlink(video_gen_raw, "video-gen", executable=True) if video_gen_raw else None
    music_gen_raw = getattr(args, "music_gen", None)
    music_gen = _validate_regular_no_symlink(music_gen_raw, "music-gen", executable=True) if music_gen_raw else None

    base_path = Path(args.base_path).resolve(strict=True)
    workspace = workspace_root(base_path)
    config_dir = _resolve_config_dir(workspace, args.config_dir)

    station_toml_path = (data_dir / "station.toml") if data_dir is not None else None
    station = StationConfig.load(station_toml_path)
    if local_channel is not None:
        station.channel(local_channel)

    wiring = _render_outputs_and_cables(
        installation, station, tuple(getattr(args, "review_to", ())), steer=getattr(args, "steer", False),
    )
    extra_outputs, webhook_blocks = wiring.outputs, wiring.webhooks
    patch_toml, bindings = wiring.patch, list(wiring.lines)
    manifest_source = (RADIO_PKG_DIR / "lane.toml").read_bytes()
    manifest_text = _render_manifest(
        source=manifest_source.decode("utf-8"),
        installation=installation,
        python_bin=python_bin,
        station_socket=station_socket,
        base_path=base_path,
        masc_port=masc_port,
        data_dir=data_dir,
        music_dir=music_dir,
        media_dir=media_dir,
        web_port=web_port,
        local_port=local_port,
        origin=origin,
        ffmpeg=ffmpeg_bin,
        decide="./masc-radio-decide" if "masc-radio-decide" in programs else None,
        recording="./masc-radio-recording" if "masc-radio-recording" in programs else None,
        presenter_review=review,
        elevenlabs_key_file=key_file,
        dialogue_model=getattr(args, "dialogue_model", None),
        dialogue_chime=bool(getattr(args, "dialogue_chime", False)),
        prepare_panel=bool(getattr(args, "prepare_panel", False)),
        runtime_tts=bool(getattr(args, "runtime_tts", False)),
        voice_python=voice_python,
        voice_model_dir=voice_model_dir,
        apple_music_token_file=apple_token_file,
        spotify_toml=spotify_toml,
        spotify_soloist=spotify_soloist,
        image_gen=image_gen,
        video_gen=video_gen,
        music_gen=music_gen,
        local_audio=bool(args.local_audio),
        local_channel=local_channel,
        no_youtube=bool(args.no_youtube),
        extra_outputs=extra_outputs,
    )

    stage_parent = None if args.dry_run else workspace
    with tempfile.TemporaryDirectory(prefix=".stage-", dir=stage_parent) as tmp_stage:
        staging = Path(tmp_stage)
        os.chmod(staging, 0o700)
        proto_src = ADDONS_DIR / "protocol.py"
        if not proto_src.is_file() or proto_src.is_symlink():
            raise ValueError("Missing addons/protocol.py")
        shutil.copyfile(proto_src, staging / "protocol.py")
        os.chmod(staging / "protocol.py", 0o600)

        package_files = discover_package_files(RADIO_PKG_DIR)
        for rel in package_files:
            src = RADIO_PKG_DIR / rel
            if not src.is_file() or src.is_symlink():
                raise ValueError(f"Radio package file is missing or not a regular file on disk: {rel}")
            dst = staging / rel
            dst.parent.mkdir(parents=True, exist_ok=True, mode=0o700)
            shutil.copyfile(src, dst)
            os.chmod(dst, 0o600)
        source_head = _git_head()
        source_record_text = _source_record(source_head)
        try:
            expected_source = json.loads(source_record_text)["source"]
        except (ValueError, KeyError, TypeError) as exc:
            raise ValueError(f"Cannot parse the radio source record for {REPO_ROOT}") from exc
        if not isinstance(expected_source, str) or build_version.OBJECT_ID.fullmatch(expected_source) is None:
            raise ValueError(f"Invalid radio source ID for {REPO_ROOT}: {expected_source!r}")

        # A package runs its own copies. Another build elsewhere cannot leave it with a program it refuses
        # or stamp HEAD's source.json onto a binary built from another radio source.
        for name, source in programs.items():
            _carry_program(name, source, staging, expected_source=expected_source)
        companion = _carry_patchbay(args.patchbay_worker, staging)

        (staging / "lane.toml").write_text(manifest_text, encoding="utf-8")
        os.chmod(staging / "lane.toml", 0o600)
        # Stamp source.json only when the staged package bytes match source_head
        # exactly; mismatched bytes must never carry HEAD's source ID, and
        # _release_source refuses any mismatch before touching live files.
        staged_mismatches = _staged_commit_mismatches(
            source_head, staging, manifest_source, package_files,
        )
        if not staged_mismatches:
            (staging / build_version.RECORD).write_text(source_record_text, encoding="utf-8")
            os.chmod(staging / build_version.RECORD, 0o600)

        digest = _package_digest(staging)
        releases = workspace / "packages" / f".{installation}.published"
        target = releases / digest
        manifest_path = target / "lane.toml"
        declaration_toml = (
            f"id = {_quote(installation)}\n"
            f"run_id = {_quote(installation)}\n"
            "operator_authority = true\n"
            f"manifest_path = {_quote(str(manifest_path))}\n"
            + webhook_blocks
            + "\n[binding]\nsources = []\n"
        )
        decl_path = config_dir / "lane-addons" / f"{installation}.toml"
        patch_path = config_dir / "patches" / f"{installation}.toml"

        def check_published_package():
            if target.is_symlink():
                raise ValueError(f"Package target must not be a symlink: {target}")
            info = target.lstat()
            if not stat.S_ISDIR(info.st_mode) or info.st_uid != os.geteuid() or info.st_mode & 0o022:
                raise ValueError(f"Existing package directory has unsafe permissions: {target}")
            # Content identity alone cannot establish that the worker can run.
            for name in (PATCHBAY_WORKER, *programs):
                _validate_regular_no_symlink(target / name, name, executable=True)
            if _package_digest(target) != digest:
                raise ValueError(f"Existing package directory {target.name} does not match expected digest")

        def prepare():
            _stage_publication(workspace, installation, releases, decl_path)
            if target.exists() or target.is_symlink():
                check_published_package()
            else:
                os.replace(staging, target)
                staging.mkdir(mode=0o700)
            for binding in bindings:
                signing_key(workspace, installation, binding, create=True)
            if StationConfig.load(station_toml_path).revision != station.revision:
                raise ValueError("The station roster changed during preparation. Preview again.")
            if review == PresenterReview.PATCH and routes != _review_routes(
                target / PATCHBAY_WORKER, config_dir, installation, replacing=replacing,
            ):
                raise ValueError("The presenter review patch changed during preparation. Preview again.")

        with _publication_lock(config_dir, dry_run=args.dry_run):
            _keep_clock_owner(decl_path, station_socket, embedded_clock=args.embedded_clock)
            release = None if args.dry_run else _release_source(
                staging, manifest_source, package_files,
                upgrade=upgrade, expected_head=source_head, source_record_text=source_record_text,
            )
            # Resolve the operator's current routing under the publication lock.
            installed = _installed_text(patch_path)
            preserve_patch = upgrade or (installed is not None and not getattr(args, "replace_patch", False))
            replacing = not preserve_patch
            routes = (_review_routes(companion, config_dir, installation, replacing=replacing)
                      if review == PresenterReview.PATCH else [])
            if upgrade_from is not None:
                # The cables are the operator's, down to a station that has none.
                patch_toml = (None if installed is None
                              else _follow_people(installation, installed, wiring, upgrade_from.outputs))
                preserve_patch = patch_toml == installed
            elif preserve_patch:
                if getattr(args, "steer", False):
                    patch_toml = _add_cables(installed, (cable for b in wiring.returns for cable in wiring.cables[b]))
                    preserve_patch = patch_toml == installed
                else:
                    tomllib.loads(installed)
                    patch_toml = installed
            # The next install must be able to read every file it inspects.
            for kind, content in (("declaration", declaration_toml), ("manifest", manifest_text),
                                  ("patch", patch_toml)):
                if content is not None and len(content.encode("utf-8")) > MAX_CONFIG_BYTES:
                    raise ValueError(f"Radio {kind} exceeds the {MAX_CONFIG_BYTES} byte configuration limit")
            publish_id, changed = _publish_pair(
                decl_path, patch_path, declaration_toml, patch_toml,
                dry_run=args.dry_run, publish=args.publish, prepare=prepare, upgrade_from=upgrade_from,
                review_routes=routes,
            )
            if upgrade and args.dry_run and not changed:
                # This is the last step when the upgrade has nothing to publish.
                check_published_package()
            gc_summary = None
            if not args.dry_run:
                try:
                    _retire_branch_staging(releases.parent / installation)
                except (ImportError, OSError, ValueError) as exc:
                    raise SystemExit(
                        "Radio published, but branch staging could not be retired. "
                        f"Keep other installers stopped and rerun this publisher. {exc}"
                    ) from exc
                # An upgrade does not know how many packages the operator keeps.
                if not upgrade:
                    gc_summary = _prune_after_promotion(
                        workspace=workspace,
                        installation=installation,
                        releases=releases,
                        declaration=decl_path,
                        active_digest=digest,
                        data_dir=data_dir,
                        keep_releases=keep_releases,
                    )

    result = {
        "installation": installation,
        "digest": digest,
        "source_commit": release,
        "publish_id": publish_id,
        "changed": changed,
        "manifest_path": str(manifest_path),
        "declaration_path": str(decl_path),
        "patch_path": str(patch_path),
        "patch_preserved": preserve_patch,
        "presenter_review": review.value,
        "presenter_routes": routes,
        "channels": [ch.id for ch in station.channels],
        "webhooks": bindings,
        "manifest_toml": manifest_text,
        "declaration_toml": declaration_toml,
        "patch_toml": patch_toml,
    }
    if gc_summary is not None:
        result["gc"] = gc_summary
    return result


def _options(command: list[str]) -> list[str]:
    """What _render_manifest put after the words of the template."""
    return command[min(command.index(first) for first in ("--station-socket", "--base-path") if first in command):]


def _webhooks_by_id(webhooks: list[dict[str, object]]) -> dict[str, dict[str, object]]:
    indexed: dict[str, dict[str, object]] = {}
    for webhook in webhooks:
        name = webhook.get("id")
        if not isinstance(name, str) or not name.strip():
            raise ValueError("The station has a webhook without an id.")
        if name in indexed:
            raise ValueError(f"The station has a duplicate webhook id: {name}.")
        indexed[name] = webhook
    return indexed


def _webhook_changes(old: dict[str, dict[str, object]], new: dict[str, dict[str, object]]) -> str:
    """Explain the ordered comparison made again by _publish_pair before writing."""
    # Inserting or removing one name does not reorder the remaining webhooks.
    before = (name for name in old if name in new)
    after = (name for name in new if name in old)
    found = {
        "add": [name for name in new if name not in old],
        "remove": [name for name in old if name not in new],
        "change": [name for name in old if name in new and old[name] != new[name]],
        "reorder": [target for source, target in zip(before, after, strict=True) if source != target],
    }
    return "; ".join(f"{verb} {', '.join(names)}" for verb, names in found.items() if names)


def _upgrade_steer(station: StationConfig, outputs: frozenset[str]) -> bool | None:
    """Whether the package was published with return lines. None when nobody who could tell is left."""
    hosts, panelists = station.all_participants()
    people = [*hosts, *station.all_standby_hosts(), *panelists]
    stayed = [name for name in people if {binding_id("mic", name), binding_id("panel", name)} & outputs]
    if people and not stayed:
        return None
    return any(binding_id("return", name) in outputs for name in stayed)


def _upgrade_webhooks(installation: str, station: StationConfig, webhooks: list[dict[str, object]],
                      outputs: list[str]) -> tuple[bool, list[dict[str, object]]]:
    """The webhooks for the people of station.toml. Refuses when that would undo the operator's own edit.

    The installed package offers [outputs]. A webhook that it offers and the
    declaration lacks was taken out by hand. One that it does not offer was
    added by hand.
    """
    old, published = _webhooks_by_id(webhooks), frozenset(outputs)
    steer = _upgrade_steer(station, published)
    wiring = _render_outputs_and_cables(installation, station, steer=bool(steer))
    wanted = tomllib.loads(wiring.webhooks)["webhooks"]
    new = _webhooks_by_id(wanted)

    def before(name: str) -> dict[str, object]:
        """A return line names its guest only while that person is on the panel."""
        line, hook = wiring.lines[name], new[name]
        if line is None or name not in wiring.returns:
            return hook
        plain = {key: value for key, value in hook.items() if key != "fork"}
        on_panel = binding_id("panel", line.keeper) in published
        return plain | {"fork": {"kind": "radio_panel", "guest": line.keeper}} if on_panel else plain

    fixed = [name for name, line in wiring.lines.items() if line is None]
    order = [*fixed, *(name for name in outputs if name not in fixed)]
    edited = (any(name in published and name not in old for name in new)
              or any(name not in published and name not in new for name in old)
              or any(name in new and hook != before(name) for name, hook in old.items())
              or [name for name in old if name in published] != [name for name in order if name in old])
    if steer is not None and not edited:
        return steer, wanted

    subject = "The station's webhooks"
    publish = "Publish it once by hand with its options" + (" and --steer" if steer else "")
    if steer is None and old.keys() - new.keys():
        # With a completely new roster nothing tells whether --steer was used.
        returns = tomllib.loads(_render_outputs_and_cables(installation, station, steer=True).webhooks)["webhooks"]
        subject = "Without --steer the station's webhooks"
        publish += (". If you used --steer, keep it. With --steer the changes are: "
                    + _webhook_changes(old, _webhooks_by_id(returns)))
    raise ValueError(f"{subject} would change: {_webhook_changes(old, new)}. {publish}. After that it follows MASC again.")


def upgrade_radio(args) -> str:
    """Publish this checkout's radio with the options and wiring of the installed one."""
    installation = slug(args.installation, "installation")
    base = Path(args.base_path).resolve(strict=True)
    workspace = workspace_root(base)
    declaration = _resolve_config_dir(workspace, None) / "lane-addons" / f"{installation}.toml"
    text = _installed_text(declaration)
    if text is None:
        return "No radio is installed."
    if tomllib.loads(text).get("enabled", True) is not True:
        return "The installed radio is turned off, so it stays as it is."
    manifest = _declared_manifest(declaration, text)
    if (manifest is None
            or _release_name_for_path(manifest, workspace / "packages" / f".{installation}.published") is None):
        raise ValueError(f"{declaration} names no package that this script published.")
    installed = build_version.Package.read(manifest.parent)
    if installed is None or installed.commit is None:
        raise ValueError("The installed radio does not say which commit it came from. Publish it once with its options.")
    if not _contains("HEAD", installed.commit):
        raise ValueError(f"The installed radio has changes that this checkout lacks "
                         f"({installed.commit[:build_version.SHORT_COMMIT]}).")

    package = tomllib.loads(read_private_file(manifest).decode("utf-8"))
    command, outputs = package["command"], list(package["world"]["outputs"])
    try:
        options = build_parser().parse_args(["--python", command[0], *_options(command)])
    except SystemExit as exc:
        raise ValueError("The installed radio runs with an option that this script does not know.") from exc
    if (options.base_path.resolve(strict=True) != base or options.installation != installation
            or options.config_dir is not None):
        raise ValueError("The installed radio names a different workspace or installation.")
    if options.station_socket is not None:
        # The link accepts a controller of the station's own package only.
        raise ValueError("Its station runs as a separate service, which MASC cannot move to a new package with it.")
    # The package names its own copies of the programs.
    options.patchbay_worker = args.patchbay_worker
    for name in ("decide", "recording"):
        if getattr(options, name) is not None:
            if getattr(args, name) is None:
                raise ValueError(f"The installed radio runs masc-radio-{name}. Pass this build's with --{name}.")
            setattr(options, name, getattr(args, name))

    station = StationConfig.load(options.data_dir / "station.toml" if options.data_dir else None)
    webhooks = tomllib.loads(text).get("webhooks", [])
    if not isinstance(webhooks, list) or any(not isinstance(row, dict) for row in webhooks):
        raise ValueError("The station's webhooks must be a list of tables.")
    options.steer, wanted = _upgrade_webhooks(installation, station, webhooks, outputs)
    upgrade_from = _UpgradeFrom(text, frozenset(outputs), wanted)

    options.dry_run = True
    plan = install_radio(options, upgrade_from=upgrade_from)
    planned = tomllib.loads(plan["manifest_toml"])["command"]
    if [planned[0], *_options(planned)] != [command[0], *_options(command)]:
        raise ValueError("The upgrade would change the options of the installed radio.")
    if not plan["changed"]:
        return f"The installed radio is this one already ({plan['digest'][:12]})."
    options.dry_run, options.publish = False, plan["publish_id"]
    result = install_radio(options, upgrade_from=upgrade_from)
    followed = _webhook_changes(_webhooks_by_id(webhooks), _webhooks_by_id(wanted))
    return (f"Published the radio of {result['source_commit'][:build_version.SHORT_COMMIT]} "
            f"({result['digest'][:12]}). A running MASC starts it now."
            + (f" Its webhooks follow station.toml: {followed}." if followed else ""))


def build_upgrade_parser() -> argparse.ArgumentParser:
    parser = argparse.ArgumentParser(prog="install-radio.py upgrade", description=upgrade_radio.__doc__)
    parser.add_argument("--base-path", type=Path, required=True, help="MASC workspace base path")
    parser.add_argument("--installation", default="radio", help="Lane Add-on installation slug")
    parser.add_argument("--decide", type=str, help="masc-radio-decide built from this checkout")
    parser.add_argument("--recording", type=str, help="masc-radio-recording built from this checkout")
    parser.add_argument("--patchbay-worker", default=PATCHBAY_WORKER, help="MASC companion for signals and host requests")
    return parser


def build_parser() -> argparse.ArgumentParser:
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--patchbay-worker", default=PATCHBAY_WORKER, help="Path to the MASC companion to package")
    parser.add_argument("--presenter-review", type=PresenterReview, choices=list(PresenterReview),
                        default=PresenterReview.INVITATION, help="Submit presenter copy by invitation or exact patch request")
    parser.add_argument("--base-path", type=Path, required=True, help="MASC workspace base path")
    parser.add_argument("--masc-port", type=int, required=True, help="Local MASC server port")
    parser.add_argument("--installation", default="radio", help="Lane Add-on installation slug")
    parser.add_argument("--config-dir", type=Path, help="Override MASC config dir (default <base>/.masc/config)")
    parser.add_argument("--data-dir", type=Path, help="External station config dir (station.toml, voices.json, spots.json, spotify.toml)")
    parser.add_argument("--music-dir", type=Path, help="Optional local audio files directory")
    parser.add_argument("--media-dir", type=Path, help="Optional local images/video/audio directory allowed for Keeper vault registration")
    parser.add_argument("--python", type=str, help="Python executable for the radio worker (e.g. venv with aiohttp)")
    clock = parser.add_mutually_exclusive_group()
    clock.add_argument("--station-socket", type=Path, help="Connect only to an independently supervised radio station")
    clock.add_argument("--embedded-clock", action="store_true",
                       help="Return the clock from a stopped separate station service to MASC")
    parser.add_argument("--ffmpeg", type=str, help="Path to ffmpeg binary")
    parser.add_argument("--decide", type=str,
                        help="Path to masc-radio-decide, built from this commit. The package carries a copy. "
                             "The worker records what it would choose beside its own choice")
    parser.add_argument("--recording", type=str,
                        help="Path to masc-radio-recording, built from this commit. The package carries a copy. "
                             "It says which recordings are the same song")
    parser.add_argument("--elevenlabs-key-file", type=Path, help="chmod 600 file containing ElevenLabs API key")
    parser.add_argument("--prepare-panel", action="store_true",
                        help="Invite only a directly wired guest to prepare a recorded answer during music")
    parser.add_argument("--dialogue-chime", action="store_true",
                        help="Use station chimes for late guest replies and notices too long for a show change")
    parser.add_argument("--dialogue-model", choices=list(DialogueModel),
                        help="Enable voice profiles with a default workspace, Supertonic or ElevenLabs dialogue model")
    parser.add_argument("--runtime-tts", action="store_true", help="Enable MASC runtime TTS fallback (masc voice-render)")
    parser.add_argument("--voice-python", type=str, help="Optional Python binary with local Supertonic TTS")
    parser.add_argument("--voice-model-dir", type=Path, help="Optional local Supertonic model directory")
    parser.add_argument("--apple-music-token-file", type=Path, help="Optional chmod 600 Apple MusicKit developer JWT file")
    parser.add_argument("--spotify-toml", type=Path, help="Optional chmod 600 TOML file with [spotify] client_id/client_secret (defaults to <data-dir>/spotify.toml)")
    parser.add_argument("--spotify-soloist", type=Path, help="Optional chmod 700 Spotify Soloist pairing dir (loopback only)")
    parser.add_argument("--image-gen", type=Path, help="Optional executable image generator hook")
    parser.add_argument("--video-gen", type=Path, help="Optional executable video generator hook")
    parser.add_argument("--music-gen", type=Path, help="Optional executable music generator hook")
    parser.add_argument("--web-port", type=int, help="Embedded web receiver port")
    parser.add_argument("--local-port", type=int, help="Optional secondary loopback web port")
    parser.add_argument("--origin", type=str, help="Public web origin URL (e.g. https://radio.example.org)")
    parser.add_argument("--local-audio", action="store_true", help="Enable local host speaker output")
    parser.add_argument("--local-channel", type=str, help="Channel slug played on local speaker")
    parser.add_argument("--no-youtube", action="store_true", help="Disable live YouTube search")
    parser.add_argument("--steer", action="store_true",
                        help="Route live mic handovers and panel calls to active turns (needs Patchbay steer)")
    parser.add_argument("--review-to", action="append", default=[], metavar="PATCHBAY_INPUT",
                        help="Initial script_review destination, e.g. group:editors.in.dispatch_one (repeatable)")
    parser.add_argument("--replace-patch", action="store_true",
                        help="Explicitly replace edited station wiring with a new generated patch")
    parser.add_argument("--keep-releases", type=int, default=DEFAULT_KEEP_RELEASES,
                        help=f"Number of newest valid releases to retain per release directory (default: {DEFAULT_KEEP_RELEASES})")
    parser.add_argument("--print-preset", action="store_true", help="Print the shipped broadcast-station Patchbay preset TOML and exit")
    mode = parser.add_mutually_exclusive_group()
    mode.add_argument("--publish", metavar="ID", help="Publish the exact replacement previewed with --dry-run")
    mode.add_argument("--dry-run", action="store_true", help="Stage package and print summary without writing declaration/patch")
    return parser


def main():
    os.umask(0o077)
    if "--print-preset" in sys.argv[1:]:
        preset_path = REPO_ROOT / "config" / "patch-templates" / "preset-broadcast-station" / "patch.toml"
        print(preset_path.read_text(encoding="utf-8"), end="")
        return
    if sys.argv[1:2] == ["upgrade"]:
        try:
            print(upgrade_radio(build_upgrade_parser().parse_args(sys.argv[2:])))
        except (OSError, ValueError) as exc:
            raise SystemExit(f"The installed radio stays as it is. {exc}") from exc
        return
    args = build_parser().parse_args()
    try:
        result = install_radio(args)
    except (OSError, ValueError) as exc:
        raise SystemExit(f"Radio installation refused. {exc}") from exc
    summary = {k: v for k, v in result.items() if k not in ("manifest_toml", "declaration_toml", "patch_toml")}
    print(json.dumps(summary, ensure_ascii=False, indent=2))


if __name__ == "__main__":
    main()
