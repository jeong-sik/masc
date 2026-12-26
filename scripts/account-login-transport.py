#!/usr/bin/env python3
"""Private bidirectional login transport; never records terminal input/output.

The native caller supplies only a resolved argv and account environment. Commands
on stdin are NDJSON; stdout contains output chunks and one process-exit record.
Authentication is observed by the caller, never inferred from terminal text.
"""
import codecs
from collections import deque
import errno
import fcntl
import json
import os
import select
import signal
import struct
import subprocess
import sys
import termios


KEYS = {'enter': b'\r', 'up': b'\x1b[A', 'down': b'\x1b[B',
        'tab': b'\t', 'eof': b'\x04'}


def emit(event, **fields):
    print(json.dumps(dict(event=event, **fields)), flush=True)


def suppress_echo(slave):
    """Only through the slave: set through the master, macOS drops the output nobody
    has read yet."""
    attributes = termios.tcgetattr(slave)
    echo = termios.ECHO | termios.ECHONL
    if attributes[3] & echo:
        attributes[3] &= ~echo
        termios.tcsetattr(slave, termios.TCSANOW, attributes)


def take_terminal():
    fcntl.ioctl(0, termios.TIOCSCTTY, 0)


def has_ended(pid):
    """Whether the child has ended. It is not reaped, so its PID stays reserved."""
    if sys.platform != 'darwin':
        return os.waitid(os.P_PID, pid, os.WEXITED | os.WNOHANG | os.WNOWAIT) is not None
    # On macOS os.waitid came with Python 3.13, and Apple's own Python is 3.9.
    # A process that has ended can no longer be watched there.
    queue = select.kqueue()
    try:
        watch = select.kevent(pid, select.KQ_FILTER_PROC, select.KQ_EV_ADD, select.KQ_NOTE_EXIT)
        told = queue.control([watch], 1, 0)
    finally:
        queue.close()
    for event in told:
        if event.flags & select.KQ_EV_ERROR and event.data != errno.ESRCH:
            raise OSError(event.data, os.strerror(event.data))
    return bool(told)


def kill_group(pid):
    try:
        os.killpg(pid, signal.SIGKILL)
    except ProcessLookupError:
        pass
    except PermissionError:
        # Darwin reports EPERM for a group containing only its reserved zombie
        # leader. Keep failures against a still-running leader visible.
        if sys.platform != 'darwin' or not has_ended(pid):
            raise


def run(argv, size):
    terminal = size is not None
    child = None
    master = slave = None
    input_fd = None
    outputs = {}
    interrupted = False
    pending = b''
    queued_input = bytearray()
    input_eof = False
    input_written = 0
    input_ready_at = deque()
    ended = False

    def interrupt(_signum, _frame):
        nonlocal interrupted
        interrupted = True

    previous = {sig: signal.signal(sig, interrupt)
                for sig in (signal.SIGTERM, signal.SIGINT)}
    try:
        if terminal:
            # Configure the slave before the client can print a prompt or receive
            # a code. The size is the screen the caller reads the output into.
            master, slave = os.openpty()
            fcntl.ioctl(slave, termios.TIOCSWINSZ, struct.pack('HHHH', *size, 0, 0))
            suppress_echo(slave)
            child = subprocess.Popen(argv, stdin=slave, stdout=slave, stderr=slave,
                                     start_new_session=True, preexec_fn=take_terminal)
            input_fd = master
            outputs[master] = ('terminal', codecs.getincrementaldecoder('utf-8')('replace'))
        else:
            child = subprocess.Popen(argv, stdin=subprocess.PIPE, stdout=subprocess.PIPE,
                                     stderr=subprocess.PIPE, start_new_session=True)
            input_fd = child.stdin.fileno()
            outputs = {stream.fileno(): (name, codecs.getincrementaldecoder('utf-8')('replace'))
                       for name, stream in (('stdout', child.stdout), ('stderr', child.stderr))}
        os.set_blocking(input_fd, False)
        while not interrupted:
            # The leader's PID stays reserved until its complete group is gone.
            # This detects a leader exiting while a descendant still holds pipes.
            if not ended and has_ended(child.pid):
                ended = True
                kill_group(child.pid)
            if ended and not outputs:
                break
            if ended:
                queued_input.clear()
                input_ready_at.clear()
            # Transport responsiveness, not an authentication/session deadline.
            writable_input = [input_fd] if input_fd is not None and queued_input else []
            readable, writable, _ = select.select([0, *outputs], writable_input, [], 0.1)
            # The slave is held open here, so its output has no end of file.
            if ended and terminal and master not in readable:
                break
            for fd in readable:
                if fd == 0:
                    data = os.read(0, 65536)
                    if not data:
                        interrupted = True
                        break
                    pending += data
                    while b'\n' in pending:
                        line, pending = pending.split(b'\n', 1)
                        command = json.loads(line)
                        if command == {'kind': 'cancel'}:
                            interrupted = True
                            queued_input.clear()
                            break
                        if ended:
                            continue
                        operator_input = True
                        if set(command) == {'kind', 'text'} and command['kind'] == 'text' and isinstance(command['text'], str):
                            data = command['text'].encode() + (b'\r' if terminal else b'\n')
                        elif set(command) == {'kind', 'key'} and command['kind'] == 'key' and command['key'] in KEYS:
                            if not terminal and command['key'] == 'eof':
                                input_eof = True
                                input_ready_at.append(input_written + len(queued_input))
                                continue
                            data = KEYS[command['key']]
                            if not terminal and command['key'] == 'enter':
                                data = b'\n'
                        elif (terminal and set(command) == {'kind', 'data'}
                              and command['kind'] == 'terminal_reply'
                              and isinstance(command['data'], str)):
                            data = command['data'].encode()
                            operator_input = False
                        else:
                            raise ValueError('invalid input')
                        if input_fd is not None and not input_eof:
                            queued_input.extend(data)
                            if operator_input:
                                input_ready_at.append(input_written + len(queued_input))
                else:
                    name, decoder = outputs[fd]
                    try:
                        data = os.read(fd, 65536)
                    except OSError as error:
                        if error.errno != errno.EIO:
                            raise
                        data = b''
                    text = decoder.decode(data, final=not data)
                    if text:
                        emit('output', stream=name, text=text)
                    if not data:
                        del outputs[fd]
            # Read cancellation/disconnect before offering queued data to the
            # client. A full pipe must never prevent control-plane progress.
            if interrupted:
                queued_input.clear()
                break
            if input_fd in writable and queued_input:
                try:
                    if terminal:
                        suppress_echo(slave)
                    written = os.write(input_fd, queued_input)
                    del queued_input[:written]
                    input_written += written
                except BlockingIOError:
                    pass
                except termios.error:
                    # The terminal goes with the client that has just ended.
                    if not has_ended(child.pid):
                        raise
                    queued_input.clear()
                    input_ready_at.clear()
                except OSError as error:
                    if error.errno not in (errno.EPIPE, errno.EIO):
                        raise
                    queued_input.clear()
                    input_ready_at.clear()
                    input_eof = not terminal
            if input_eof and not queued_input and input_fd is not None:
                child.stdin.close()
                input_fd = None
            # Replies share the PTY stream but never acknowledge operator input.
            while input_ready_at and input_ready_at[0] <= input_written:
                input_ready_at.popleft()
                emit('input_ready')
    finally:
        if child is not None:
            kill_group(child.pid)
        # The master first: closing the slave waits for output that is not read.
        for fd in (master, slave):
            if fd is not None:
                os.close(fd)
        if child is not None:
            code = child.wait()
            for stream in (child.stdin, child.stdout, child.stderr):
                if stream is not None:
                    stream.close()
        for sig, handler in previous.items():
            signal.signal(sig, handler)
    if interrupted:
        emit('cancelled')
    else:
        emit('exited', code=code)


if __name__ == '__main__':
    try:
        mode, *command = sys.argv[1:]
        size = None
        if mode == 'pty':
            rows, cols, *command = command
            size = (int(rows), int(cols))
            if not all(0 < n < 65536 for n in size):
                raise ValueError('invalid terminal size')
        elif mode != 'pipe':
            raise ValueError('invalid invocation')
        if not command:
            raise ValueError('invalid invocation')
        run(command, size)
    except (OSError, subprocess.SubprocessError, termios.error, ValueError, TypeError, KeyError):
        # No traceback, argv, input, or provider diagnostics in server logs.
        emit('transport_error')
        sys.exit(1)
