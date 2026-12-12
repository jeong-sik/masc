"""Signal new mail through the installation's signed Patchbay input."""

import asyncio
import hmac
import json
import os
from pathlib import Path
import secrets
import shutil
import sqlite3
import stat
import sys

from protocol import stable_id


def listener_key(workspace: Path, *, create=False):
    # Use the installation identity's private file, including every byte.
    directory = os.open(workspace, os.O_RDONLY | os.O_DIRECTORY | os.O_NOFOLLOW)
    try:
        for part in ("secrets", "lane-webhooks", "radio-dj", "listener"):
            if create:
                try:
                    os.mkdir(part, mode=0o700, dir_fd=directory)
                except FileExistsError:
                    pass
            child = os.open(part, os.O_RDONLY | os.O_DIRECTORY | os.O_NOFOLLOW, dir_fd=directory)
            os.close(directory)
            directory = child
            info = os.fstat(directory)
            if info.st_uid != os.geteuid() or info.st_mode & 0o022:
                raise ValueError("The Radio DJ listener secret directory must be owner-controlled")
        if create:
            try:
                fd = os.open("signing", os.O_WRONLY | os.O_CREAT | os.O_EXCL, 0o600, dir_fd=directory)
            except FileExistsError:
                pass
            else:
                with os.fdopen(fd, "wb") as output:
                    output.write(secrets.token_hex(32).encode("ascii"))
        fd = os.open("signing", os.O_RDONLY | os.O_NOFOLLOW | os.O_NONBLOCK, dir_fd=directory)
        with os.fdopen(fd, "rb") as source:
            info = os.fstat(fd)
            if (not stat.S_ISREG(info.st_mode) or info.st_uid != os.geteuid() or info.st_nlink != 1
                    or info.st_mode & 0o077 or not info.st_size):
                raise ValueError("Use a private Radio DJ listener signing key")
            return source.read()
    finally:
        os.close(directory)


class MailSignal:
    def __init__(self, db: sqlite3.Connection, keeper: str, workspace: Path, port: int):
        if not 1 <= port <= 65535:
            raise ValueError("Use the local MASC HTTP port for listener notifications")
        self.db = db
        self.keeper = keeper
        self.workspace = workspace
        self.port = port
        self.task = None
        self.closed = False

    async def deliver(self, delivery_id):
        # No transcript, URL or show metadata goes into a cable or a host log.
        body = json.dumps({"delivery_id": delivery_id, "payload": {"kind": "listener_mail"}},
                          separators=(",", ":"))
        signature = hmac.digest(listener_key(self.workspace), body.encode(), "sha256").hex()
        # Use the Mac's HTTP client with a total deadline. Cancel the child on
        # detach even when the host is still holding the response open.
        curl = shutil.which("curl", path=os.defpath)
        if curl is None:
            return None
        config = f'header = "X-MASC-Signature: sha256={signature}"\ndata-binary = {json.dumps(body)}\n'
        child = await asyncio.create_subprocess_exec(
            curl, "--disable", "--silent", "--noproxy", "*", "--max-time", "5", "--max-filesize", "2048",
            "--header", "Content-Type: application/json", "--write-out", "\\n%{http_code}", "--config", "-",
            f"http://127.0.0.1:{self.port}/api/v1/lane-webhooks/radio-dj/listener",
            stdin=asyncio.subprocess.PIPE, stdout=asyncio.subprocess.PIPE, stderr=asyncio.subprocess.DEVNULL)
        try:
            output, _ = await child.communicate(config.encode())
        finally:
            if child.returncode is None:
                try:
                    child.kill()
                except ProcessLookupError:
                    pass
                await child.wait()
        payload, _, status = output.rpartition(b"\n")
        if child.returncode or status != b"202":
            return None
        receipt = json.loads(payload)
        # Lane_webhook_ingress_store.make_row binds a receipt to this
        # installation, binding and delivery, independent of key rotation.
        expected = "webhook:" + stable_id("lane-webhook-event-v1", "radio-dj", "listener", delivery_id)
        if (isinstance(receipt, dict) and receipt.get("state") in ("retained", "already_retained")
                and receipt.get("event_id") == expected):
            return expected
        return None

    def start(self):
        if not self.closed and (self.task is None or self.task.done()):
            self.task = asyncio.create_task(self.drain())

    async def drain(self):
        try:
            while row := self.db.execute("""
                SELECT m.seq, m.request_id, m.message_id FROM listener_mail m JOIN listener_signals s USING(seq)
                WHERE m.keeper = ? AND m.answer IS NULL AND s.state = 'pending' ORDER BY m.seq LIMIT 1
            """, (self.keeper,)).fetchone():
                delivery = stable_id("listener_mail", self.keeper, row["request_id"], row["message_id"])
                self.db.execute("UPDATE listener_signals SET state = 'sending' WHERE seq = ?", (row["seq"],))
                try:
                    receipt = await self.deliver(delivery)
                except (OSError, ValueError, RecursionError):
                    receipt = None
                self.db.execute("UPDATE listener_signals SET event_id = ?, state = ? WHERE seq = ?",
                                (receipt, "retained" if receipt else "unconfirmed", row["seq"]))
        except sqlite3.Error:
            print("Radio DJ could not confirm listener notifications", file=sys.stderr, flush=True)

    async def close(self):
        self.closed = True
        if self.task is not None:
            self.task.cancel()
            try:
                await self.task
            except asyncio.CancelledError:
                pass
