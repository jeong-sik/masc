"""A receiver issues at most one live turn. Every launch starts with a new microphone."""

import contextlib
import fcntl
import os
import secrets
import time

from exchange import assignment, current_call, directory, packet, publish, response_path, roster, sync_folder
from microphone import as_heard
from radio_plan import SLOT, exact, identity, slot


@contextlib.contextmanager
def exclusive(folder):
    """One real or rehearsal desk per exchange. A static off-air page needs no lock."""
    fd = os.open(directory(folder), os.O_RDONLY | os.O_DIRECTORY | os.O_NOFOLLOW)
    try:
        fcntl.flock(fd, fcntl.LOCK_EX | fcntl.LOCK_NB)
        yield
    finally:
        os.close(fd)


class Stage:
    def __init__(self, folder, plan, mode, *, clock=time.time, monotonic=time.monotonic):
        if mode not in ("rehearsal", "live"):
            raise ValueError("Choose a rehearsal or a live microphone")
        self.folder = directory(folder)
        self.plan = plan
        self.mode = mode
        self.clock = clock
        self.monotonic = monotonic
        self.mic = self.folder / "microphone.json"
        self.call = None
        self.end = 0
        self.latest = 0

    def offered(self, start):
        host = assignment(roster(self.folder, self.plan), start)
        if host and host["accepted"] <= self.clock():
            return host
        return None

    def open(self, context, *, seconds, expected_start):
        if self.call is not None:
            raise ValueError("One turn at a time")
        now = int(self.clock())
        start = slot(now)
        host = self.offered(start)
        if not host or start != expected_start or now < self.latest:
            raise ValueError("No timely booking for this break")
        if type(seconds) is not int or seconds <= 0:
            raise ValueError("A microphone needs time to answer")
        deadline = min(start + SLOT, now + seconds)
        data = {"host": host["host"], "invitation": host["invitation"], "format": self.plan.revision,
                "mode": self.mode, "issued": now, "deadline": deadline, "start": start,
                "context": {**context, "nonce": secrets.token_hex(16)}}
        data["ticket"] = identity("live-mic-v1", data)
        end = self.monotonic() + (deadline - self.clock())
        try:
            publish(self.mic, data)
        except OSError:
            # The rename may have succeeded before a directory sync failed.
            with contextlib.suppress(OSError):
                self.close()
            raise
        self.end, self.latest, self.call = end, now, data
        return data

    def current(self, call, now):
        if (self.call is not call or self.mode != call["mode"] or self.monotonic() >= self.end
                or now < self.latest or now >= call["deadline"]):
            return False
        return current_call(self.folder, self.plan, now, roster(self.folder, self.plan)) == call

    def authorized(self):
        if not self.call:
            return False
        now = int(self.clock())
        if not self.current(self.call, now):
            self.close()
            return False
        self.latest = now
        return True

    def response(self, call):
        result = packet(response_path(self.folder, call["ticket"]))
        if result is None:
            return None
        exact(result, ("ticket", "host", "start", "mode", "issued", "deadline", "submitted", "content"))
        for key in ("ticket", "host", "start", "mode", "issued", "deadline"):
            if type(result[key]) is not type(call[key]) or result[key] != call[key]:
                raise ValueError("Answer belongs to another live break")
        if (type(result["submitted"]) is not int
                or not call["issued"] <= result["submitted"] <= self.clock() < call["deadline"]):
            raise ValueError("Late or future response")
        words, song = as_heard(call, result["content"])
        answer = {k: v for k, v in call.items() if k != "context"}
        answer.update(words=words, next=song, kind=result["content"]["kind"], submitted=result["submitted"])
        return answer

    def receive(self):
        if not self.authorized():
            return None
        answer = self.response(self.call)
        return answer if answer is not None and self.authorized() else None

    def matches(self, call, answer):
        """Provider threads may check a turn but must never close a newer one."""
        try:
            return (self.call is call and self.response(call) == answer and self.current(call, int(self.clock()))
                    and self.call is call and self.mode == call["mode"] and self.monotonic() < self.end
                    and self.latest <= self.clock() < call["deadline"])
        except (OSError, ValueError, TypeError, KeyError, RecursionError):
            return False

    def close(self):
        self.call = None
        for _ in range(2):
            try:
                publish(self.mic, None)
                return
            except OSError:
                pass
        # A full disk may prevent even an empty replacement packet.
        self.mic.unlink(missing_ok=True)
        sync_folder(self.folder)
