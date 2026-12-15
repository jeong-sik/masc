"""One local preview. A remote request can ask for consent, never grant it."""

from __future__ import annotations

from dataclasses import dataclass, field
import secrets
import threading
import time


class Conflict(Exception):
    """The page observed an old request, or another tab owns the camera."""


@dataclass
class Preview:
    port: int
    clock: object = time.monotonic
    state: str = "idle"
    revision: int = 0
    changed: float = field(default_factory=time.time)
    # A browser never resumes a request or a device from a previous worker.
    epoch: str = field(default_factory=lambda: secrets.token_hex(16))
    owner: str | None = field(default=None, repr=False)
    deadline: float = 0
    lock: object = field(default_factory=threading.RLock, repr=False)
    changed_event: object = field(default_factory=threading.Event, repr=False)
    closed: bool = False

    def close(self):
        with self.lock:
            self.closed = True
            self.changed_event.set()

    def _move(self, state):
        self.revision += 1
        self.changed = time.time()
        self.state = state
        self.changed_event.set()

    def _expire(self):
        if self.deadline and self.clock() >= self.deadline:
            # A missing heartbeat does not prove that a physical device stopped.
            self._move("unconfirmed" if self.owner else "expired")
            self.owner = None
            self.deadline = 0

    def _snapshot(self):
        return {"epoch": self.epoch, "revision": self.revision, "state": self.state}

    def snapshot(self):
        with self.lock:
            self._expire()
            return self._snapshot()

    def observe(self):
        with self.lock:
            self._expire()
            # A heartbeat must not wake Keepers or change the output digest.
            fields = {"state": self.state, "revision": self.revision,
                      "preview_url": f"http://127.0.0.1:{self.port}/"}
            return {"rows": [{
                "id": f"preview-{self.revision}", "lane_id": "camera/status",
                "kind": "value", "title": "Camera", "observed_at": self.changed,
                "subject_id": "preview", "fields": fields, "actor": None,
                "clock": None, "evidence": [], "related_ids": [],
            }], "coverage": []}

    def ask(self, action, *, revision=None):
        with self.lock:
            self._expire()
            if revision is not None and revision != self.revision:
                return {"status": "failed_before_effect", "result": {"reason": "stale_row"},
                        "output": self.observe()}
            if action == "request_preview":
                if not self.owner and self.state != "requested":
                    self._move("requested")
                    self.deadline = self.clock() + 120
            elif action == "disconnect":
                if self.owner:
                    if self.state != "stopping":
                        self._move("stopping")
                elif self.state == "requested":
                    self._move("cancelled")
                    self.deadline = 0
            else:
                raise ValueError("unknown action")
            return {"status": "confirmed", "result": {"state": self.state}, "output": self.observe()}

    def event(self, body):
        with self.lock:
            self._expire()
            event = body.get("event")
            if event in ("start", "decline"):
                if set(body) != {"event", "epoch", "revision"} or type(body["revision"]) is not int:
                    raise ValueError("invalid consent")
                if self.owner or body["epoch"] != self.epoch or body["revision"] != self.revision:
                    raise Conflict
                if event == "decline":
                    if self.state != "requested":
                        raise Conflict
                    self._move("declined")
                    self.deadline = 0
                else:
                    self.owner = secrets.token_hex(24)
                    self._move("opening")
                    self.deadline = self.clock() + 15
                    return {**self._snapshot(), "lease": self.owner}
            else:
                if set(body) != {"event", "lease"} or not isinstance(body["lease"], str):
                    raise ValueError("invalid lease")
                if not self.owner or self.owner != body["lease"]:
                    raise Conflict
                if event in ("denied", "unavailable", "lost", "stopped"):
                    self._move("stopped" if self.state == "stopping" else event)
                    self.owner = None
                    self.deadline = 0
                elif event in ("playing", "keep"):
                    if self.state != "stopping":
                        if event == "playing" and self.state == "opening":
                            self._move("live")
                        self.deadline = self.clock() + 15
                else:
                    raise ValueError("unknown event")
            return self._snapshot()
