"""Optional local connection reports through the host's masc_v1 ingress."""

from __future__ import annotations

import hmac
from http.client import HTTPConnection, HTTPException
import json
import os
from pathlib import Path
import re
import stat
import threading

from protocol import stable_id


class ConnectionPort:
    def __init__(self, key: Path, port: int):
        if not key.is_absolute() or not 0 < port <= 65535:
            raise ValueError("Specify an absolute webhook key and the local MASC port")
        self.key, self.port = key, port
        self.installation = key.parent.parent.name
        self.binding = key.parent.name
        # The installation also names a Patchbay module. Only the binding permits a dot.
        if (not re.fullmatch(r"[A-Za-z0-9_-]+", self.installation)
                or self.binding in (".", "..") or not re.fullmatch(r"[A-Za-z0-9_.-]+", self.binding)
                or key.name != "signing" or key.parents[2].name != "lane-webhooks"):
            raise ValueError("Use the selected installation's own lane-webhooks key")

    def _key(self):
        # Resolve a rotated key on every send. Do not follow links into another binding.
        directory = os.open(self.key.parents[2], os.O_RDONLY | os.O_DIRECTORY | os.O_NOFOLLOW)
        try:
            for part in (self.installation, self.binding):
                child = os.open(part, os.O_RDONLY | os.O_DIRECTORY | os.O_NOFOLLOW, dir_fd=directory)
                os.close(directory)
                directory = child
                info = os.fstat(directory)
                if info.st_uid != os.geteuid() or info.st_mode & 0o022:
                    raise ValueError("Use private webhook directories")
            fd = os.open("signing", os.O_RDONLY | os.O_NOFOLLOW | os.O_NONBLOCK, dir_fd=directory)
            with os.fdopen(fd, "rb") as source:
                info = os.fstat(fd)
                if (not stat.S_ISREG(info.st_mode) or info.st_nlink != 1 or info.st_uid != os.geteuid()
                        or info.st_mode & 0o077 or not 1 <= info.st_size <= 4096):
                    raise ValueError("Use a private signing file")
                raw = source.read(4097)
                if len(raw) != info.st_size:
                    raise ValueError("The key changed during the read")
                return raw
        finally:
            os.close(directory)

    def send(self, state):
        # The epoch never leaves this machine. Each retry uses the same ID and body.
        delivery_id = stable_id("camera", state["epoch"], state["revision"])
        body = json.dumps({"delivery_id": delivery_id, "payload": {
            "state": state["state"], "revision": state["revision"]}}, separators=(",", ":")).encode()
        signature = hmac.digest(self._key(), body, "sha256").hex()
        conn = HTTPConnection("127.0.0.1", self.port, timeout=5)
        try:
            conn.request("POST", f"/api/v1/lane-webhooks/{self.installation}/{self.binding}",
                         body, {"Content-Type": "application/json", "X-MASC-Signature": "sha256=" + signature})
            response = conn.getresponse()
            if response.status != 202:
                return False
            data = json.loads(response.read(2049))
            expected = stable_id("lane-webhook-event-v1", self.installation, self.binding, delivery_id)
            return (isinstance(data, dict) and data.get("state") in ("retained", "already_retained")
                    and data.get("event_id") == "webhook:" + expected)
        finally:
            conn.close()


def publish(preview, port, *, retry=1):
    """Keep the latest state. A delayed receipt must not delay the local stop button."""
    delivered = -1
    delay = retry
    while True:
        with preview.lock:
            state = preview.snapshot()
            if preview.closed:
                return
            preview.changed_event.clear()
            due = max(0., preview.deadline - preview.clock()) if preview.deadline else None
        if state["revision"] != delivered:
            try:
                acknowledged = port.send(state)
            except (OSError, ValueError, HTTPException, RecursionError):
                acknowledged = False
            if acknowledged:
                delivered = state["revision"]
                delay = retry
                continue
            due = min(delay, due) if due is not None else delay
            delay = min(30, delay * 2)
        preview.changed_event.wait(due)


def start(preview, port):
    thread = threading.Thread(target=publish, args=(preview, port), daemon=True)
    thread.start()
    return thread
