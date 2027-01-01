"""Programs that read what the radio gives them."""

from __future__ import annotations

from collections.abc import Sequence
import subprocess
import tempfile


def run_fed(
    command: Sequence[str], source: bytes, *, timeout: float, check: bool = False,
    pass_fds: tuple[int, ...] = (),
) -> subprocess.CompletedProcess[bytes]:
    """Run a program that reads `source` from a file.

    A pipe can stop both sides for ever. When macOS runs out of pipe memory, a
    new pipe holds 512 bytes, and select() still calls a full one writable. The
    writer then sleeps until the program reads, the program sleeps until someone
    reads its answer, and the time limit never comes.
    """
    with tempfile.TemporaryFile() as stream:
        stream.write(source)
        stream.seek(0)
        return subprocess.run(command, stdin=stream, capture_output=True, timeout=timeout, check=check,
                              pass_fds=pass_fds)
