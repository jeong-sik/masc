"""Resolve the canonical day and segment files written by Dated_jsonl."""

from datetime import date
from pathlib import Path
import re


def dated_log_paths(root: Path) -> list[Path]:
    """Enumerate a store, excluding copied journals and noncanonical segments."""
    if root.is_symlink() or not root.is_dir():
        return []
    paths = []
    for folder in root.iterdir():
        if not re.fullmatch(r"[0-9]{4}-[0-9]{2}", folder.name) or folder.is_symlink() or not folder.is_dir():
            continue
        days = {p.name.partition(".")[0] for p in folder.glob("*.jsonl")}
        for day in days:
            if not re.fullmatch("[0-9]{2}", day):
                continue
            try:
                date.fromisoformat(f"{folder.name}-{day}")
            except ValueError:
                continue
            current = folder / (day + ".jsonl")
            if not current.is_symlink():
                paths.extend(day_files(current))
    return paths


def tool_call_log_paths(base_path: Path, path: Path) -> list[Path]:
    """Expand only this workspace's canonical DD.jsonl link to its day files.

    Other links, including an explicit completed segment, retain their exact
    single-file authority. A missing current file does not hide its segments.
    """
    root = (base_path / ".masc" / "tool_calls").absolute()
    try:
        relative = path.absolute().relative_to(root)
    except ValueError:
        return [path] if path.is_file() else []
    if (len(relative.parts) != 2
            or not re.fullmatch(r"[0-9]{4}-[0-9]{2}", relative.parts[0])
            or not re.fullmatch(r"[0-9]{2}\.jsonl", path.name)):
        return [path] if path.is_file() else []
    month, _ = relative.parts
    try:
        date.fromisoformat(f"{month}-{path.stem}")
    except ValueError:
        return [path] if path.is_file() else []
    if path.is_symlink() or path.parent.resolve() != root.resolve() / month:
        return [path] if path.is_file() else []
    return day_files(path)


def day_files(path: Path) -> list[Path]:
    """Expand a validated day using the store's numbered segments."""
    if path.exists() and not path.is_file():
        return []

    segments = []
    for candidate in path.parent.glob(f"{path.stem}.*.jsonl"):
        match = re.fullmatch(rf"{path.stem}\.([0-9]+)\.jsonl", candidate.name)
        if match is None:
            continue
        digits = match[1]
        sequence = int(digits)
        if (sequence > 0 and digits == f"{sequence:03d}"
                and candidate.is_file() and not candidate.is_symlink()):
            segments.append((sequence, candidate))
    paths = [candidate for _, candidate in sorted(segments)]
    if path.is_file():
        paths.append(path)
    return paths
