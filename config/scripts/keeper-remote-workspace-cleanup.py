#!/usr/bin/env python3
"""Remote_ssh Keeper workspace cleanup payload, embedded in the MASC binary.

Removes the immediate entries of one Keeper's workspace root that nobody
has touched for the retention period, unless removing one could lose work
git knows about: a commit, a stash, a change that was not committed or an
untracked file. Inside an entry that was touched, it does the same for old
subdirectories, without entering a git tree or a Dune project. A file
outside every repository has only its age to go by
(RFC-storage-cleanup-steps-come-from-one-list-and-leave-a-result, 2.7).
Any fact the decision needs that cannot be read keeps the entry.

The shim that starts it says which paths live processes use, in
MASC_LIVE_PATHS: inside the box this runs in, the kernel shows no process
but its own. Without --apply it only reports. An operator who knows that
nothing uses the root can report by hand on the endpoint:
  MASC_LIVE_PATHS='{"paths":[]}' python3 - --root <keeper root> \\
    --retention-sec 172800 < this
"""

from __future__ import annotations

import argparse
from dataclasses import dataclass
import json
import os
from pathlib import Path
import shutil
import stat
import subprocess
import time
from typing import Any

# For one git command that hangs. The server bounds the whole run.
GIT_TIMEOUT_SEC = 60.0
# Exec_ssh_protocol.live_paths_env_name.
LIVE_PATHS_ENV = "MASC_LIVE_PATHS"
ERROR_TAIL_CHARS = 300


class Unreadable(Exception):
    """A fact the decision needs could not be read; the entry stays."""


class Touched(Exception):
    """Something in the entry changed within the retention; the entry stays."""


def git_env() -> dict[str, str]:
    env = dict(os.environ)
    # A credential prompt would hang until the timeout; fail instead.
    env["GIT_TERMINAL_PROMPT"] = "0"
    env["GIT_OPTIONAL_LOCKS"] = "0"
    return env


def git(repo: Path, *args: str) -> str:
    try:
        result = subprocess.run(
            ["git", "-C", str(repo), *args],
            text=True,
            capture_output=True,
            timeout=GIT_TIMEOUT_SEC,
            check=False,
            env=git_env(),
        )
    except (OSError, subprocess.TimeoutExpired) as error:
        raise Unreadable(f"git {args[0]} in {repo.name}: {error}") from error
    if result.returncode != 0:
        detail = result.stderr.strip()[-ERROR_TAIL_CHARS:]
        raise Unreadable(f"git {args[0]} in {repo.name} exited {result.returncode}: {detail}")
    return result.stdout


def tree_facts(entry: Path, cutoff: float) -> tuple[int, list[Path]]:
    """Allocated bytes and the git repositories of an entry nobody touched.

    Raises Touched at the first file or directory whose mtime or ctime is
    past [cutoff], so a tree in use is not read to its end. ctime counts
    because an archive extracted a minute ago carries its commit's old
    mtimes. Symlinks are measured, never followed.
    """

    def allocated(info: os.stat_result) -> int:
        if max(info.st_mtime, info.st_ctime) > cutoff:
            raise Touched
        return info.st_blocks * 512

    repos: list[Path] = []
    administrative_dirs: list[Path] = []
    owned_git_dirs: set[Path] = set()

    def fail(error: OSError) -> None:
        raise Unreadable(f"walk {entry.name}: {error}")

    try:
        top = entry.lstat()
        size = allocated(top)
        if not stat.S_ISDIR(top.st_mode):
            return size, repos
        for directory, dirs, files in os.walk(entry, followlinks=False, onerror=fail):
            here = Path(directory)
            for name in dirs + files:
                size += allocated((here / name).lstat())
            if ".git" in dirs or ".git" in files:
                repos.append(here)
                if ".git" in dirs:
                    owned_git_dirs.add((here / ".git").resolve(strict=True))
                else:
                    # Linked worktrees and initialized submodules point to
                    # an administrative directory already checked via them.
                    git_dir = git(here, "rev-parse", "--absolute-git-dir").removesuffix("\n")
                    owned_git_dirs.add(Path(git_dir).resolve(strict=True))
            elif "HEAD" in files and ("objects" in dirs or "commondir" in files):
                administrative_dirs.append(here.resolve(strict=True))
    except OSError as error:
        # A file that vanished or turned unreadable mid-walk: someone is here.
        raise Unreadable(f"walk {entry.name}: {error}") from error
    # An administrative directory can be visited before its worktree. Only
    # omit exact owned paths after discovery; orphaned submodule/worktree
    # directories and standalone repositories may still own unique commits.
    repos.extend(
        here for here in administrative_dirs if here not in owned_git_dirs
    )
    return size, repos


def live_paths(answer: str | None) -> list[Path]:
    """The paths below the root that live processes use, as the shim read them.

    No answer is not an empty one: a shim that does not know the question
    leaves the variable out, and then nothing may go.
    """
    if answer is None:
        raise Unreadable("the endpoint's shim did not say which paths are in use")
    fields = json.loads(answer)
    if "unreadable" in fields:
        raise Unreadable(fields["unreadable"])
    return [Path(path) for path in fields["paths"]]


class Origins:
    """What each origin advertises, asked once per sweep.

    A Keeper keeps many worktrees of one repository, and one answer names
    every branch and pull request of it. An origin that did not answer is
    not asked again either.
    """

    def __init__(self) -> None:
        self.answers: dict[str, frozenset[str] | Unreadable] = {}

    def advertised(self, repo: Path) -> frozenset[str]:
        url = git(repo, "remote", "get-url", "origin").strip()
        if url not in self.answers:
            try:
                lines = git(repo, "ls-remote", "origin").splitlines()
                self.answers[url] = frozenset(line.split()[0] for line in lines if line.strip())
            except Unreadable as error:
                self.answers[url] = error
        answer = self.answers[url]
        if isinstance(answer, Unreadable):
            raise answer
        return answer


def is_linked_worktree(repo: Path) -> bool:
    """Whether the refs and the stash of [repo] live in a main repository.

    A submodule also has a .git file, but its Git directory is its own.
    """
    own, shared = git(
        repo, "rev-parse", "--path-format=absolute", "--git-dir", "--git-common-dir"
    ).splitlines()
    return own != shared


def unpushed_tip(repo: Path, *, linked: bool, origins: Origins) -> str | None:
    """The first commit that would be lost with [repo].

    In a repository of its own that is a HEAD, a branch or a tag no remote is
    known to hold. The branches and tags a linked worktree sees stay in its
    main repository, so only a HEAD that none of them and no remote reaches
    is at stake. A tip is also held when origin advertises that exact object
    (a PR head or a tag fetched without a tracking ref).
    """
    own_refs = () if linked else ("--branches", "--tags")
    held = ("--branches", "--tags", "--remotes") if linked else ("--remotes",)

    def lost(*tips: str) -> bool:
        return bool(git(repo, "rev-list", "--max-count=1", *tips, "--not", *held).strip())

    try:
        head = [git(repo, "rev-parse", "--verify", "HEAD").strip()]
    except Unreadable:
        # A repository with no commit yet has no HEAD to lose.
        if git(repo, "rev-list", "--all", "--max-count=1").strip():
            raise
        head = []
    # One question for all of them: a clone can carry a thousand tags.
    if not lost(*head, *own_refs):
        return None
    refs = (
        ""
        if linked
        else git(repo, "for-each-ref", "--format=%(objectname)", "refs/heads", "refs/tags")
    )
    advertised = origins.advertised(repo)
    return next(
        (tip for tip in dict.fromkeys(refs.split() + head) if tip not in advertised and lost(tip)),
        None,
    )


def foreign_worktree(repo: Path, entry: Path) -> Path | None:
    """A linked worktree of the main repository [repo] outside [entry].

    Removing a linked worktree loses no commit: they live in its main
    repository. Removing a main repository breaks its worktrees elsewhere.
    """
    if not (repo / ".git").is_dir():
        return None
    for line in git(repo, "worktree", "list", "--porcelain").splitlines():
        if line.startswith("worktree "):
            path = Path(line[len("worktree ") :])
            if not path.resolve().is_relative_to(entry.resolve()):
                return path
    return None


def keep_reason(repo: Path, entry: Path, origins: Origins) -> str | None:
    name = repo.relative_to(entry.parent)
    if git(repo, "rev-parse", "--is-inside-git-dir").strip() == "true":
        # A standalone administrative directory may own an external worktree;
        # a bare repository may be the only copy of its commits. Neither has
        # the worktree contract required by the checks below.
        return f"Git directory in {name}"
    linked = is_linked_worktree(repo)
    if not linked and git(repo, "stash", "list").strip():
        return f"stash in {name}"
    if git(repo, "status", "--porcelain", "--untracked-files=normal").strip():
        return f"uncommitted changes in {name}"
    tip = unpushed_tip(repo, linked=linked, origins=origins)
    if tip is not None:
        return f"commit {tip[:12]} only in {name}"
    outside = foreign_worktree(repo, entry)
    if outside is not None:
        return f"worktree {outside} of {name} lives outside"
    return None


def free_kib(root: Path) -> int:
    return shutil.disk_usage(root).free // 1024


def is_unit(directory: Path) -> bool:
    """A directory that goes whole or not at all.

    A git working tree, a Git directory and a Dune project are trees someone
    builds or reads as one piece: removing only their old part (docs/, an
    untouched pack) breaks the rest. Any other directory is a container whose
    old subdirectories can go on their own.
    """
    return (
        os.path.lexists(directory / ".git")
        or (directory / "dune-project").is_file()
        or (
            (directory / "HEAD").is_file()
            and ((directory / "objects").is_dir() or (directory / "commondir").is_file())
        )
    )


@dataclass(frozen=True)
class Sweep:
    """What every entry of one run is judged by."""

    root: Path
    cutoff: float
    in_use: list[Path]
    apply: bool
    origins: Origins


def judge(entry: Path, record: dict[str, Any], sweep: Sweep) -> bool:
    """Decide one entry and fill [record]. True when it was touched within
    the retention, the only case where something inside it can still be old."""
    try:
        record["allocated_bytes"], repos = tree_facts(entry, sweep.cutoff)
        if any(path == entry or path.is_relative_to(entry) for path in sweep.in_use):
            record["result"] = "skipped"
            record["reason"] = "live process uses it"
            return False
        reason = next(
            (found for repo in repos if (found := keep_reason(repo, entry, sweep.origins)) is not None),
            None,
        )
    except Touched:
        record["result"] = "skipped"
        record["reason"] = "touched within retention"
        return True
    except Unreadable as error:
        record["result"] = "skipped"
        record["reason"] = str(error)
        return False
    if reason is not None:
        record["result"] = "skipped"
        record["reason"] = reason
        return False
    if not sweep.apply:
        record["result"] = "would remove"
        return False
    try:
        if entry.is_dir():
            shutil.rmtree(entry)
        else:
            entry.unlink()
        record["result"] = "removed"
    except OSError as error:
        record["result"] = "failed"
        record["reason"] = str(error)[-ERROR_TAIL_CHARS:]
    return False


def sweep_inside(container: Path, records: list[dict[str, Any]], sweep: Sweep) -> None:
    """The old subdirectories of a container touched within the retention.

    A Keeper that keeps writing notes into one directory keeps that whole
    directory young; the old copies beside the notes would otherwise never
    go. Only subdirectories are judged here: files, dot entries and symlinks
    inside stay. A young subdirectory that is not a unit is entered in turn.
    Only subdirectories that were old get a record, so the report does not
    list every young directory on the way down.
    """
    try:
        children = sorted(container.iterdir(), key=lambda path: path.name)
    except OSError as error:
        records.append(
            {
                "name": str(container.relative_to(sweep.root)),
                "result": "skipped",
                "reason": f"list: {error}"[-ERROR_TAIL_CHARS:],
            }
        )
        return
    for child in children:
        if child.name.startswith(".") or child.is_symlink() or not child.is_dir():
            continue
        record: dict[str, Any] = {"name": str(child.relative_to(sweep.root))}
        if judge(child, record, sweep):
            if not is_unit(child):
                sweep_inside(child, records, sweep)
            continue
        records.append(record)


def run(
    root: Path, retention_sec: float, apply: bool, *, live: str | None, now: float | None = None
) -> dict[str, Any]:
    if not root.is_dir() or root.is_symlink():
        raise ValueError(f"not a real Keeper workspace root: {root}")
    root = root.resolve(strict=True)
    cutoff = (time.time() if now is None else now) - retention_sec
    report: dict[str, Any] = {
        "root": str(root),
        "apply": apply,
        "free_kib_before": free_kib(root),
        "entries": [],
    }
    try:
        in_use = live_paths(live)
    except Unreadable as error:
        report["skip"] = str(error)
        report["free_kib_after"] = report["free_kib_before"]
        return report
    sweep = Sweep(root, cutoff, in_use, apply, Origins())
    records: list[dict[str, Any]] = report["entries"]
    for entry in sorted(root.iterdir(), key=lambda path: path.name):
        record: dict[str, Any] = {"name": entry.name}
        records.append(record)
        if entry.name.startswith("."):
            # Home and tool state: the Keeper's gh login (.config/gh) and the
            # remote write tool's .masc-write.* temporaries live here.
            record["result"] = "skipped"
            record["reason"] = "dot entry"
            continue
        if entry.is_symlink():
            record["result"] = "skipped"
            record["reason"] = "symlink"
            continue
        young = judge(entry, record, sweep)
        if young and entry.is_dir() and not is_unit(entry):
            sweep_inside(entry, records, sweep)
    report["free_kib_after"] = free_kib(root)
    return report


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--root", type=Path, required=True)
    parser.add_argument("--retention-sec", type=float, required=True)
    parser.add_argument("--apply", action="store_true")
    args = parser.parse_args()
    live = os.environ.pop(LIVE_PATHS_ENV, None)
    print(json.dumps(run(args.root, args.retention_sec, args.apply, live=live)))
