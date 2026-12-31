"""Run only inside a Firecracker guest, through an interactive exec-shim request."""

import errno
import os
import select
import signal
import struct
import termios


def drain(master: int) -> bool:
    try:
        data = os.read(master, 16384)
    except BlockingIOError:
        return False
    except OSError as error:
        if error.errno == errno.EIO:  # Linux slave closed
            return False
        raise
    if not data:
        return False
    while data:
        data = data[os.write(1, data):]
    return True


def pump(master: int, shell: int) -> None:
    # Each input record starts with a big-endian uint16. Nonzero is
    # the byte count, zero introduces a (rows, columns) resize. Read
    # only one record ahead even when the foreground job stops reading.
    os.set_blocking(master, False)
    incoming = bytearray()
    pending = b""
    os.write(1, b"masc-pty-v1\n")
    while True:
        wanted = 2
        if len(incoming) >= 2:
            length = int.from_bytes(incoming[:2], "big")
            wanted += length or 4
        reading, writing, _ = select.select(
            [master, shell] if pending else [master, shell, 0], [master] if pending else [], [],
        )
        if shell in reading:
            # A job can inherit the slave and keep it open after the
            # interactive shell exits. Drain the tty's final queued lines
            # without waiting on that job or letting it extend the lease.
            for _ in range(16):
                if not drain(master):
                    break
            return
        if master in reading and not drain(master):
            return
        if master in writing:
            try:
                pending = pending[os.write(master, pending):]
            except BlockingIOError:
                pass
        if 0 in reading:
            chunk = os.read(0, wanted - len(incoming))
            if not chunk:
                return
            incoming.extend(chunk)
            if wanted > 2 and len(incoming) == wanted:
                if incoming[:2] == b"\0\0":
                    rows, columns = struct.unpack(">HH", incoming[2:])
                    termios.tcsetwinsize(master, (rows, columns))
                else:
                    pending = bytes(incoming[2:])
                incoming.clear()


def main():
    # A closed shim channel must not strand the shell, even when a full
    # PTY input buffer prevents the pump from reading EOF.
    pid, master = os.forkpty()
    if pid == 0:
        # exec preserves ignored and masked signals. Restore job-control
        # and pipeline semantics even when inherited from Python or PID 1.
        for sig in (signal.SIGPIPE, signal.SIGINT, signal.SIGQUIT, signal.SIGHUP,
                    signal.SIGTERM, signal.SIGTSTP, signal.SIGTTIN, signal.SIGTTOU):
            signal.signal(sig, signal.SIG_DFL)
        signal.pthread_sigmask(signal.SIG_SETMASK, [])
        env = {"TERM": "xterm-256color", "HOME": os.getcwd(), "PATH": "/usr/bin:/bin",
               "LANG": "C.UTF-8", "HISTFILE": "/dev/null"}
        # The shim read these from the guest's own boot files. They name the way out.
        env.update((name, value) for name, value in os.environ.items()
                   if name.lower() in ("http_proxy", "https_proxy", "no_proxy"))
        os.execve("/bin/bash", ["bash", "--noprofile", "--norc", "-i"], env)

    def stop(_signal, _frame):
        raise SystemExit(1)

    signal.signal(signal.SIGTERM, stop)
    try:
        termios.tcsetwinsize(master, (24, 80))
        shell = os.pidfd_open(pid)
        try:
            pump(master, shell)
        finally:
            os.close(shell)
    finally:
        os.close(master)
        if os.waitpid(pid, os.WNOHANG)[0] == 0:
            try:
                os.kill(pid, signal.SIGKILL)
            except ProcessLookupError:
                pass
            os.waitpid(pid, 0)


if __name__ == "__main__":
    main()
