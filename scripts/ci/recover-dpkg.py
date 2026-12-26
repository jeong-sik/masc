#!/usr/bin/env python3
"""Wait for package-manager locks, then give dpkg the rest of the retry budget."""

import errno
import fcntl
from pathlib import Path
import subprocess
import sys
import tempfile
import time

LOCKS = (
    Path("/var/lib/dpkg/lock-frontend"),
    Path("/var/lib/dpkg/lock"),
    Path("/var/cache/apt/archives/lock"),
)


def locked(path):
    try:
        with path.open("r+b") as handle:
            # apt and dpkg use POSIX record locks, not flock locks.
            fcntl.lockf(handle, fcntl.LOCK_EX | fcntl.LOCK_NB)
    except FileNotFoundError:
        return False
    except OSError as error:
        if error.errno in (errno.EACCES, errno.EAGAIN):
            return True
        raise
    return False


def recover(seconds):
    deadline = time.monotonic() + seconds
    while any(locked(path) for path in LOCKS):
        remaining = deadline - time.monotonic()
        if remaining <= 0:
            print("Timed out waiting for package-manager locks.", file=sys.stderr)
            return 1
        time.sleep(min(1, remaining))

    remaining = deadline - time.monotonic()
    if remaining <= 0:
        print("No retry budget left for dpkg recovery.", file=sys.stderr)
        return 1

    # Keep recovery out of the shell's signal group and off its output pipes.
    # If it runs past the budget, stop retrying and let dpkg finish on the runner.
    with tempfile.TemporaryFile() as log:
        process = subprocess.Popen(
            ["dpkg", "--configure", "-a"],
            stdin=subprocess.DEVNULL,
            stdout=log,
            stderr=subprocess.STDOUT,
            start_new_session=True,
        )
        try:
            status = process.wait(timeout=max(0, deadline - time.monotonic()))
        except subprocess.TimeoutExpired:
            print("dpkg recovery exceeded the retry budget; leaving it to finish.", file=sys.stderr)
            return 1
        log.seek(0)
        sys.stdout.buffer.write(log.read())
        return status if status >= 0 else 1


if __name__ == "__main__":
    sys.exit(recover(int(sys.argv[1])))
