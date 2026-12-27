"""Observe a test child that may exit between opening and reading procfs."""

from collections.abc import Callable
from pathlib import Path


def read_task_file(read: Callable[[], str]) -> str | None:
    try:
        return read()
    except (FileNotFoundError, ProcessLookupError):
        # Missing at open (ENOENT) or gone by the time procfs reads (ESRCH).
        return None


def process_state(pid: int) -> str | None:
    stat = read_task_file(Path(f"/proc/{pid}/stat").read_text)
    if stat is None:
        return None
    return stat.rsplit(")", 1)[1].split()[0]
