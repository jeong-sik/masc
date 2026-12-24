"""Resolve stable executable paths without pinning versioned Homebrew Cellar directories."""

from __future__ import annotations

import os
from pathlib import Path
import shutil


def normalize_homebrew_cellar(path: Path) -> Path:
    """Map a versioned Homebrew Cellar executable back to its stable bin/ or opt/ symlink."""
    # A venv python is a symlink to its base interpreter, so samefile() matches
    # <prefix>/bin/python3 too. That path has lost pyvenv.cfg, which Python looks
    # for beside the executable or one directory up (PEP 405). Keep the venv path.
    if (path.parent / "pyvenv.cfg").is_file() or (path.parent.parent / "pyvenv.cfg").is_file():
        return path
    parts = path.parts
    if len(parts) < 6 or parts[-2] != "bin":
        return path
    exe_name = parts[-1]
    for idx in range(1, len(parts) - 3):
        if parts[idx] == "Cellar":
            prefix = Path(*parts[:idx])
            formula = parts[idx + 1]
            for stable in (prefix / "bin" / exe_name, prefix / "opt" / formula / "bin" / exe_name):
                try:
                    if stable.is_file() and os.access(stable, os.X_OK) and os.path.samefile(stable, path):
                        return stable
                except OSError:
                    continue
            break
    return path


def stable_executable_path(raw_path: str, label: str, *, allow_which: bool = False) -> str:
    """Return an absolute executable path without pinning versioned Homebrew Cellar paths
    or dereferencing venv python symlinks (which must stay beside pyvenv.cfg)."""
    candidate = raw_path
    if allow_which and os.sep not in raw_path and (os.altsep is None or os.altsep not in raw_path):
        found = shutil.which(raw_path)
        if not found:
            raise ValueError(f"{label} binary is not executable: {raw_path}")
        candidate = found
    abs_path = Path(os.path.abspath(os.path.expanduser(candidate)))
    try:
        parent_resolved = abs_path.parent.resolve(strict=True)
    except OSError as exc:
        raise ValueError(f"{label} is not an executable file: {raw_path}") from exc
    preserved = parent_resolved / abs_path.name
    if not preserved.is_file() or not os.access(preserved, os.X_OK):
        raise ValueError(f"{label} is not an executable file: {raw_path}")
    return str(normalize_homebrew_cellar(preserved))
