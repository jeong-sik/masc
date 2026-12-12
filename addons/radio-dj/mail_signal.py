"""Notify the DJ when a listener sends new mail."""

import asyncio
from pathlib import Path
import sqlite3
import sys

from protocol import stable_id
from patchbay_signal import deliver, signing_key


def listener_key(workspace, *, create=False):
    return signing_key(workspace, "radio-dj", "listener", create=create)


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
        return await deliver(self.workspace, self.port, "radio-dj", "listener", delivery_id, "listener_mail")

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
