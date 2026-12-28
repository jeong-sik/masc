"""A PTY for two independent Work inbox frames. No live server or data."""
import base64
import errno
import hashlib
import json
import os
from pathlib import Path
import pty
import subprocess
import sys
import tempfile
import termios
import tty
import zlib


def record(executable: Path, scene: str, directory: Path) -> None:
    master, slave = pty.openpty()
    tty.setraw(slave)
    termios.tcsetwinsize(slave, (48, 190))
    env = {"HOME": str(directory), "TERM": "xterm-256color", "LANG": "C.UTF-8"}
    with subprocess.Popen([executable, scene, directory], stdin=slave, stdout=slave,
                          cwd=directory, env=env) as child:
        os.close(slave)
        raw = bytearray()
        try:
            while True:
                try:
                    part = os.read(master, 65536)
                except OSError as exc:
                    if exc.errno != errno.EIO:
                        raise
                    break
                if not part:
                    break
                raw.extend(part)
        finally:
            os.close(master)
        if child.wait(timeout=12):
            raise SystemExit("The frame process failed")
    print("FRAME-ID", scene, hashlib.sha256(executable.read_bytes()).hexdigest(),
          len(raw), hashlib.sha256(raw).hexdigest())
    for name, data in (("tty", bytes(raw)), ("cells", (directory / "grid.txt").read_bytes()),
                       ("payload", (directory / "shown.json").read_bytes())):
        encoded = base64.b64encode(zlib.compress(data, 9)).decode("ascii")
        for part in range(0, len(encoded), 900):
            print("INBOX64", scene, name, part, encoded[part:part+900])
    print("SHOWN", scene, json.loads((directory / "shown.json").read_text()))


for scene in ("approval", "question"):
    with tempfile.TemporaryDirectory() as directory:
        record(Path(sys.argv[1]).resolve(), scene, Path(directory))
