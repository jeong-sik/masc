"""Durable, owner-scoped compute jobs on one Linux worker."""

from __future__ import annotations

import base64
import binascii
from collections.abc import Set
from contextlib import contextmanager
from enum import StrEnum
from hashlib import sha256
from http.client import HTTPException
import json
import logging
from pathlib import Path
import re
import sqlite3
from threading import Thread
from typing import Protocol
from uuid import uuid4

from boot_plan import Refusal, positive, volume_bytes
from compute_guest import (
    Cancellation, Cancelled, GuestTransportError, MAX_FILES, MAX_FILE_BYTES,
    Profile, encode, guest_path,
)
from compute_workspaces import Headroom, Phase as WorkspacePhase, PriorGuest, SchedulerChanges, Workspaces
from workspace_history import History


class Phase(StrEnum):
    QUEUED = "queued"
    RUNNING = "running"
    RELEASING = "releasing"
    FINISHED = "finished"


class Result(StrEnum):
    SUCCEEDED = "succeeded"
    FAILED = "failed"
    CANCELLED = "cancelled"
    UNKNOWN = "outcome_unknown"


class Backend(Protocol):
    def boot(self, job: str, profile: Profile, caller: Cancellation, /) -> dict: ...
    def execute(self, job: str, guest: dict, profile: Profile, request: dict,
                cancellation: Cancellation, /) -> tuple[dict, dict[str, bytes]]: ...
    def release(self, job: str, guest: dict | None, /, *, preserve_work: bool) -> None: ...


def fields(value, required: Set[str], optional: Set[str] = frozenset()) -> dict:
    if not isinstance(value, dict):
        raise Refusal("not an object with named fields")
    if missing := required - value.keys():
        raise Refusal("missing " + ", ".join(sorted(missing)))
    if not value.keys() <= required | optional:
        raise Refusal("unknown fields")
    return value


def label(value, field: str) -> str:
    if not isinstance(value, str) or not re.fullmatch(r"[A-Za-z0-9_.@:-]{1,128}", value):
        raise Refusal("invalid " + field)
    return value


def canonical(value) -> str:
    return json.dumps(value, sort_keys=True, ensure_ascii=True, separators=(",", ":"), allow_nan=False)


def scheduling(profiles: dict[str, Profile], cpus: int, memory: int, queued: int) -> dict:
    return {"profiles": {name: vars(profile) for name, profile in profiles.items()},
            "max_cpus": cpus, "max_memory_mib": memory, "max_queued": queued}


def bounded_settings(value, ceilings: dict):
    settings = fields(value, ceilings.keys())
    limits = {key: positive(settings, key) for key in ("max_cpus", "max_memory_mib", "max_queued")}
    if any(amount > ceilings[key] for key, amount in limits.items()):
        raise Refusal("worker limits exceed the Linux configuration")
    available = ceilings["profiles"]
    configured = fields(settings["profiles"], available.keys())
    images = {profile["image"] for profile in available.values()}
    profiles = {}
    for name, value in configured.items():
        profile = fields(value, available[name].keys())
        cpus, memory, seconds = (positive(profile, key) for key in ("cpus", "memory_mib", "timeout_sec"))
        size, image = profile["work_size"], profile["image"]
        if not isinstance(image, str) or image not in images:
            raise Refusal("profile image is outside the Linux configuration")
        if (cpus > limits["max_cpus"] or memory > limits["max_memory_mib"]
                or seconds > available[name]["timeout_sec"] or not isinstance(size, str)
                or volume_bytes(size) > volume_bytes(available[name]["work_size"])):
            raise Refusal("profile resources exceed configured limits")
        profiles[name] = Profile(image, cpus, memory, size, seconds)
    return profiles, limits


def job_request(value, *, group_request: str | None = None) -> dict:
    identifier = "name" if group_request is not None else "request_id"
    args = fields(value, {identifier, "profile", "argv"}, {"inputs", "outputs"})
    request_id = label(args[identifier], identifier)
    if group_request is not None:
        # Neither component can contain a slash. A single job cannot claim a member's ID.
        request_id = f"{group_request}/{request_id}"
    argv = args["argv"]
    if (not isinstance(argv, list) or not argv or not argv[0]
            or any(not isinstance(arg, str) or "\0" in arg for arg in argv)
            or sum(len(arg.encode("utf-8")) + 1 for arg in argv) > 65536):
        raise Refusal("use a nonempty argv with at most 65536 encoded bytes")
    inputs = args.get("inputs", [])
    outputs = args.get("outputs", [])
    if not isinstance(inputs, list) or len(inputs) > MAX_FILES:
        raise Refusal("too many input files")
    if not isinstance(outputs, list) or len(outputs) > MAX_FILES:
        raise Refusal("too many output files")
    decoded = []
    paths: set[str] = set()
    total = 0
    for entry in inputs:
        item = fields(entry, {"path", "data"})
        path = guest_path(item["path"])
        if path in paths or not isinstance(item["data"], str):
            raise Refusal("invalid or duplicate input file")
        try:
            data = base64.b64decode(item["data"], validate=True)
        except (ValueError, binascii.Error) as error:
            raise Refusal("invalid input file bytes") from error
        total += len(data)
        if total > MAX_FILE_BYTES:
            raise Refusal("input files exceed the aggregate transfer limit")
        paths.add(path)
        decoded.append({"path": path, "data": encode(data)})
    for path in paths:
        prefix = path + "/"
        if any(other.startswith(prefix) for other in paths):
            raise Refusal("an input file cannot also be a directory")
    outputs = [guest_path(path) for path in outputs]
    if len(set(outputs)) != len(outputs):
        raise Refusal("duplicate output file")
    return {
        "request_id": request_id,
        "profile": label(args["profile"], "profile"),
        "argv": argv, "inputs": decoded, "outputs": outputs,
    }


def group_outcome(members: list[sqlite3.Row]) -> Result | None:
    if any(row["phase"] != Phase.FINISHED for row in members):
        return None
    outcomes = {Result(row["outcome"]) for row in members}
    for outcome in (Result.UNKNOWN, Result.FAILED, Result.CANCELLED):
        if outcome in outcomes:
            return outcome
    return Result.SUCCEEDED


class Jobs:
    def __init__(self, state: Path, backend: Backend, profiles: dict[str, Profile],
                 max_cpus: int, max_memory_mib: int, max_queued: int,
                 *, prior: list[PriorGuest] | None = None):
        self.backend = backend
        self.profiles = profiles
        self.max_cpus = max_cpus
        self.max_memory_mib = max_memory_mib
        self.max_queued = max_queued
        self.ceilings = scheduling(profiles, max_cpus, max_memory_mib, max_queued)
        self.changed = SchedulerChanges()
        self.active: dict[str, Cancellation] = {}
        self.stopping = False
        self.db = sqlite3.connect(state / "jobs.sqlite3", check_same_thread=False)
        self.db.row_factory = sqlite3.Row
        self.db.execute("PRAGMA synchronous=FULL")
        self.db.execute("PRAGMA foreign_keys=ON")
        self.db.executescript("""
            CREATE TABLE IF NOT EXISTS jobs (
                id TEXT PRIMARY KEY,
                owner TEXT NOT NULL,
                request_id TEXT NOT NULL,
                digest TEXT NOT NULL,
                request TEXT,
                profile TEXT NOT NULL,
                profile_config TEXT NOT NULL,
                cpus INTEGER NOT NULL,
                memory_mib INTEGER NOT NULL,
                phase TEXT NOT NULL,
                cancel_requested INTEGER NOT NULL DEFAULT 0,
                guest TEXT,
                outcome TEXT,
                result TEXT,
                cleanup_error TEXT,
                preserve_work INTEGER NOT NULL DEFAULT 0,
                notify_retained INTEGER NOT NULL DEFAULT 0,
                UNIQUE(owner, request_id)
            );
            CREATE INDEX IF NOT EXISTS jobs_pending_completion ON jobs(owner)
                WHERE phase='finished' AND notify_retained=0;
            CREATE TABLE IF NOT EXISTS job_groups (
                id TEXT PRIMARY KEY,
                owner TEXT NOT NULL,
                request_id TEXT NOT NULL,
                digest TEXT NOT NULL,
                UNIQUE(owner, request_id)
            );
            CREATE TABLE IF NOT EXISTS group_members (
                job_id TEXT PRIMARY KEY REFERENCES jobs(id),
                group_id TEXT NOT NULL REFERENCES job_groups(id),
                name TEXT NOT NULL,
                UNIQUE(group_id, name)
            );
            CREATE TABLE IF NOT EXISTS files (
                job TEXT NOT NULL REFERENCES jobs(id),
                name TEXT NOT NULL,
                data BLOB NOT NULL,
                PRIMARY KEY (job, name)
            );
            CREATE TABLE IF NOT EXISTS settings (
                singleton INTEGER PRIMARY KEY CHECK (singleton=1),
                revision INTEGER NOT NULL,
                ceilings TEXT NOT NULL,
                value TEXT NOT NULL
            );
        """)
        with self.db:
            base = canonical(self.ceilings)
            self.db.execute("""
                INSERT INTO settings VALUES(1,1,?,?)
                ON CONFLICT(singleton) DO UPDATE SET
                    revision=revision+1, ceilings=excluded.ceilings, value=excluded.value
                WHERE settings.ceilings != excluded.ceilings
            """, (base, base))
            self.apply_settings(json.loads(self.settings_row()["value"]))
            # Linux configuration changes can lower the ceiling while there
            # are queued jobs with larger, already accepted profiles.
            self.db.execute("""
                UPDATE jobs SET phase=?, outcome=?, result=?, request=NULL
                WHERE phase=? AND (cpus > ? OR memory_mib > ?)
            """, (Phase.FINISHED, Result.FAILED,
                  canonical({"detail": "queued job exceeds the worker's CPU or memory limits after restart"}),
                  Phase.QUEUED, self.max_cpus, self.max_memory_mib))
            # A process could have stopped between submitting a command and
            # saving its receipt. Observe the scoped VM and reclaim capacity.
            self.db.execute("""
                UPDATE jobs SET phase=?, outcome=?, result=?, preserve_work=1, request=NULL
                WHERE phase=?
            """, (Phase.RELEASING, Result.UNKNOWN,
                  canonical({"detail": "Linux worker restarted before recording the result"}),
                  Phase.RUNNING))
        self.workspaces = Workspaces(self.changed, History(state))
        if prior:
            self.workspaces.recover(prior)
        self.scheduler = Thread(target=self.schedule, name="compute-scheduler")
        self.scheduler.start()

    def stop_admission(self):
        with self.changed:
            self.stopping = True
            self.workspaces.close()
            for cancellation in self.active.values():
                cancellation.cancel()
            self.changed.notify_all()

    def close(self):
        self.stop_admission()
        with self.changed:
            self.changed.wait_for(lambda: not self.active)
        self.scheduler.join()
        self.workspaces.wait_for_recovery()
        self.workspaces.history.close()
        self.db.close()

    @contextmanager
    def write(self):
        with self.changed, self.db:
            yield

    def find(self, owner: str, job: str) -> sqlite3.Row:
        row = self.db.execute("SELECT * FROM jobs WHERE owner=? AND id=?", (owner, job)).fetchone()
        if row is None:
            raise Refusal("no such job for this Keeper")
        return row

    def owner_of(self, job: str) -> str:
        with self.changed:
            row = self.db.execute("SELECT owner FROM jobs WHERE id=?", (job,)).fetchone()
            if row is None:
                raise Refusal("no such compute job")
            return row["owner"]

    def list_jobs(self, before: int | None) -> dict:
        with self.changed:
            rows = self.db.execute("""
                SELECT rowid AS cursor,id,owner,request_id,profile,phase,outcome,cancel_requested
                FROM jobs WHERE (? IS NULL OR rowid < ?) ORDER BY rowid DESC LIMIT 51
            """, (before, before)).fetchall()
            items = []
            for row in rows[:50]:
                item = dict(row)
                item.pop("cursor")
                item["job_id"] = item.pop("id")
                item["cancel_requested"] = bool(item["cancel_requested"])
                items.append(item)
            return {"jobs": items, "next_before": rows[49]["cursor"] if len(rows) > 50 else None}

    def settings_row(self):
        return self.db.execute("SELECT * FROM settings WHERE singleton=1").fetchone()

    def settings(self) -> dict:
        with self.changed:
            row = self.settings_row()
            return {"revision": row["revision"], "settings": json.loads(row["value"]),
                    "ceilings": self.ceilings}

    def free_resources(self) -> tuple[int, int]:
        # Admission and the external capacity view include unfinished
        # releases in both pools. Negative headroom after a settings change
        # matters when deciding how many idle VMs need to be returned.
        with self.changed:
            reserved = self.db.execute("""
                SELECT COALESCE(sum(cpus), 0), COALESCE(sum(memory_mib), 0)
                FROM jobs WHERE phase IN (?, ?)
            """, (Phase.RUNNING, Phase.RELEASING)).fetchone()
            cpus, memory = self.workspaces.reserved()
            return self.max_cpus - reserved[0] - cpus, self.max_memory_mib - reserved[1] - memory

    def workspace_headroom(self, *, before: str | None = None) -> Headroom:
        # A cold boot cannot win the wakeup race for capacity that a queued
        # job asked us to free. Keep spare CPU and RAM available to others.
        with self.changed:
            cpus, memory = self.free_resources()
            yielding_cpus, yielding_memory = self.workspaces.reclaimable()
            # A queued job larger than the available and reclaimable slots
            # cannot use them yet. Leave those slots open for smaller work.
            for row in self.db.execute("SELECT cpus, memory_mib FROM jobs WHERE phase=? ORDER BY rowid",
                                       (Phase.QUEUED,)):
                if row[0] <= cpus + yielding_cpus and row[1] <= memory + yielding_memory:
                    cpus -= row[0]
                    memory -= row[1]
            # Earlier workspace owners get first choice of slots they can
            # actually use. Resolve their profiles again after settings edits.
            waiting = 0
            for name in self.workspaces.pending_profiles(before):
                size = self.profiles[name]
                # Count a queue place only when the slot is still owed.
                # The next owner's admission then cannot depend on when
                # the thread receiving the returned VM gets scheduled.
                if size.cpus > cpus or size.memory_mib > memory:
                    waiting += 1
                if size.cpus <= cpus + yielding_cpus and size.memory_mib <= memory + yielding_memory:
                    cpus -= size.cpus
                    memory -= size.memory_mib
            return Headroom(cpus, memory, waiting)

    def workspace_overview(self, profile: str) -> dict:
        """One scheduler observation. Queued work can have priority over a new workspace."""
        with self.changed:
            size = self.profiles.get(profile)
            if size is None:
                raise Refusal("unknown workspace profile")
            free_cpu, free_ram = self.free_resources()
            room = self.workspace_headroom()
            entries = self.workspaces.allocations.values()
            jobs = {phase: n for phase, n in self.db.execute(
                "SELECT phase, COUNT(*) FROM jobs WHERE phase!=? GROUP BY phase", (Phase.FINISHED,))}
            return {
                "capacity": {
                    "max_cpus": self.max_cpus, "max_memory_mib": self.max_memory_mib,
                    "guest_cpus": size.cpus, "guest_memory_mib": size.memory_mib,
                    "reserved_cpus": self.max_cpus - free_cpu, "reserved_memory_mib": self.max_memory_mib - free_ram,
                    "available_cpus": 0 if self.stopping else max(0, room.cpus),
                    "available_memory_mib": 0 if self.stopping else max(0, room.memory_mib),
                    "starting": sum(e.phase == WorkspacePhase.STARTING for e in entries),
                    "busy": sum(e.phase == WorkspacePhase.READY and e.users > 0 for e in entries),
                    "idle": sum(e.phase == WorkspacePhase.READY and e.idle is not None for e in entries),
                    "releasing": sum(e.phase == WorkspacePhase.RELEASING for e in entries),
                    "unconfirmed": sum(e.phase == WorkspacePhase.UNCONFIRMED for e in entries),
                    "workspace_queue": {"waiting": room.waiting, "limit": self.max_queued},
                    "queued_jobs": jobs.get(Phase.QUEUED, 0), "running_jobs": jobs.get(Phase.RUNNING, 0),
                    "releasing_jobs": jobs.get(Phase.RELEASING, 0), "stopping": self.stopping,
                },
                "activity": self.workspaces.activity(include_tickets=True),
                "history": self.workspaces.history_view(),
            }

    def available_profiles(self) -> dict:
        with self.changed:
            cpus, memory = self.free_resources()
            return {
                "profiles": [{"name": name, **vars(profile)} for name, profile in sorted(self.profiles.items())],
                "capacity": {
                    "max_cpus": self.max_cpus, "max_memory_mib": self.max_memory_mib,
                    "max_queued": self.max_queued, "queue_slots": self.queue_slots(),
                    "available_cpus": max(0, cpus),
                    "available_memory_mib": max(0, memory),
                },
            }

    def queue_slots(self) -> int:
        queued = self.db.execute("SELECT count(*) FROM jobs WHERE phase=?", (Phase.QUEUED,)).fetchone()[0]
        return max(0, self.max_queued - queued)

    def apply_settings(self, value: dict):
        profiles, limits = bounded_settings(value, self.ceilings)
        self.profiles = profiles
        self.max_cpus = limits["max_cpus"]
        self.max_memory_mib = limits["max_memory_mib"]
        self.max_queued = limits["max_queued"]

    def save_settings(self, revision: int, value: dict) -> dict:
        with self.changed:
            _, limits = bounded_settings(value, self.ceilings)
            with self.db:
                row = self.settings_row()
                if revision != row["revision"]:
                    raise Refusal("compute settings changed; reload before saving")
                pending = self.db.execute("""
                    SELECT count(*) FROM jobs WHERE phase=? AND (cpus > ? OR memory_mib > ?)
                """, (Phase.QUEUED, limits["max_cpus"], limits["max_memory_mib"])).fetchone()[0]
                if pending:
                    raise Refusal("new limits would leave queued jobs unable to start")
                body = canonical(value)
                if body != row["value"]:
                    self.db.execute("UPDATE settings SET value=?,revision=revision+1 WHERE singleton=1", (body,))
            self.apply_settings(value)
            self.changed.notify_all()
            return self.settings()

    def view(self, row: sqlite3.Row) -> dict:
        return {
            "job_id": row["id"], "request_id": row["request_id"], "profile": row["profile"],
            "phase": row["phase"], "outcome": row["outcome"],
            "cancel_requested": bool(row["cancel_requested"]),
            "guest": json.loads(row["guest"])["generation"] if row["guest"] is not None else None,
            "result": json.loads(row["result"]) if row["result"] is not None else None,
            "cleanup_error": row["cleanup_error"],
            "work_retained": bool(row["preserve_work"]),
            "completion_retained": bool(row["notify_retained"]),
            "files": [dict(file) for file in self.db.execute(
                "SELECT name, length(data) AS bytes FROM files WHERE job=? ORDER BY name", (row["id"],)
            )],
        }

    def enqueue(self, owner: str, request: dict) -> str:
        profile = self.profiles.get(request["profile"])
        if profile is None:
            raise Refusal("unknown compute profile")
        body = canonical(request)
        job = uuid4().hex
        self.db.execute("""
            INSERT INTO jobs(id,owner,request_id,digest,request,profile,profile_config,cpus,memory_mib,phase)
            VALUES(?,?,?,?,?,?,?,?,?,?)
        """, (job, owner, request["request_id"], sha256(body.encode()).hexdigest(), body, request["profile"],
              canonical(vars(profile)), profile.cpus, profile.memory_mib, Phase.QUEUED))
        return job

    def check_admission(self, count: int):
        if self.stopping:
            raise Refusal("compute worker is stopping")
        if count > self.queue_slots():
            raise Refusal("not enough compute queue slots for this submission")

    def submit(self, owner: str, value: dict) -> dict:
        request = job_request(value)
        with self.write():
            row = self.db.execute(
                "SELECT * FROM jobs WHERE owner=? AND request_id=?", (owner, request["request_id"])
            ).fetchone()
            if row is not None:
                if row["digest"] != sha256(canonical(request).encode()).hexdigest():
                    raise Refusal("request ID was used for different work")
                return self.view(row)
            if self.db.execute("SELECT 1 FROM job_groups WHERE owner=? AND request_id=?",
                               (owner, request["request_id"])).fetchone():
                raise Refusal("request ID was used for a compute group")
            self.check_admission(1)
            job = self.enqueue(owner, request)
            self.changed.notify_all()
            return self.view(self.find(owner, job))

    def submit_group(self, owner: str, value: dict) -> dict:
        args = fields(value, {"request_id", "jobs"})
        request_id = label(args["request_id"], "group request ID")
        if not isinstance(args["jobs"], list) or not args["jobs"]:
            raise Refusal("a compute group needs at least one job")
        requests = [job_request(item, group_request=request_id) for item in args["jobs"]]
        if len({request["request_id"] for request in requests}) != len(requests):
            raise Refusal("each compute group member needs a unique name")
        digest = sha256(canonical(requests).encode()).hexdigest()
        with self.write():
            existing = self.db.execute(
                "SELECT id,digest FROM job_groups WHERE owner=? AND request_id=?", (owner, request_id)
            ).fetchone()
            if existing is not None:
                if existing["digest"] != digest:
                    raise Refusal("group request ID was used for different work")
                return self.group_status(owner, existing["id"])
            if self.db.execute("SELECT 1 FROM jobs WHERE owner=? AND request_id=?", (owner, request_id)).fetchone():
                raise Refusal("request ID was used for a single job")
            self.check_admission(len(requests))
            group = uuid4().hex
            self.db.execute("INSERT INTO job_groups(id,owner,request_id,digest) VALUES(?,?,?,?)",
                            (group, owner, request_id, digest))
            for item, request in zip(args["jobs"], requests, strict=True):
                job = self.enqueue(owner, request)
                self.db.execute("INSERT INTO group_members(job_id,group_id,name) VALUES(?,?,?)",
                                (job, group, item["name"]))
            self.changed.notify_all()
            return self.group_status(owner, group)

    def members(self, owner: str, group: str) -> list[sqlite3.Row]:
        rows = self.db.execute("""
            SELECT g.request_id AS group_request, m.name, j.id, j.profile, j.phase, j.outcome,
                   j.cancel_requested, j.notify_retained, j.guest, j.cleanup_error
            FROM job_groups g JOIN group_members m ON m.group_id=g.id
            JOIN jobs j ON j.id=m.job_id AND j.owner=g.owner
            WHERE g.owner=? AND g.id=? ORDER BY j.rowid
        """, (owner, group)).fetchall()
        if not rows:
            raise Refusal("no such compute group for this Keeper")
        return rows

    def group_status(self, owner: str, group: str) -> dict:
        with self.changed:
            rows = self.members(owner, group)
            outcome = group_outcome(rows)
            return {
                "group_id": group, "request_id": rows[0]["group_request"],
                "finished": outcome is not None, "outcome": outcome,
                "completion_retained": all(row["notify_retained"] for row in rows),
                "jobs": [{
                    "job_id": row["id"], "name": row["name"], "profile": row["profile"],
                    "phase": row["phase"], "outcome": row["outcome"],
                    "cancel_requested": bool(row["cancel_requested"]), "cleanup_error": row["cleanup_error"],
                    "guest": json.loads(row["guest"])["generation"] if row["guest"] is not None else None,
                } for row in rows],
            }

    def cancel_rows(self, rows: list[sqlite3.Row]):
        with self.db:
            for row in rows:
                if row["phase"] == Phase.QUEUED:
                    self.db.execute("""
                        UPDATE jobs SET phase=?,outcome=?,cancel_requested=1,request=NULL WHERE id=?
                    """, (Phase.FINISHED, Result.CANCELLED, row["id"]))
                elif row["phase"] == Phase.RUNNING:
                    self.db.execute("UPDATE jobs SET cancel_requested=1 WHERE id=?", (row["id"],))
        # Signal running guests only after every cancellation is durable.
        for row in rows:
            if row["phase"] == Phase.RUNNING and row["id"] in self.active:
                self.active[row["id"]].cancel()
        self.changed.notify_all()

    def cancel_group(self, owner: str, group: str) -> dict:
        with self.changed:
            self.cancel_rows(self.members(owner, group))
            return self.group_status(owner, group)

    def cancel(self, owner: str, job: str) -> dict:
        with self.changed:
            self.cancel_rows([self.find(owner, job)])
            return self.view(self.find(owner, job))

    def status(self, owner: str, job: str) -> dict:
        with self.changed:
            return self.view(self.find(owner, job))

    def file(self, owner: str, job: str, name: str) -> dict:
        with self.changed:
            self.find(owner, job)
            row = self.db.execute("SELECT data FROM files WHERE job=? AND name=?", (job, name)).fetchone()
            if row is None and name not in ("stdout", "stderr"):
                name = "files/" + guest_path(name)
                row = self.db.execute("SELECT data FROM files WHERE job=? AND name=?", (job, name)).fetchone()
            if row is None:
                raise Refusal("no such retained file for this job")
            return {"name": name, "data": encode(row["data"])}

    def completions(self, owners: Set[str]) -> dict:
        pending = {}
        with self.changed:
            for owner in owners:
                row = self.db.execute("""
                    SELECT j.id, j.request_id, j.outcome, m.group_id
                    FROM jobs j LEFT JOIN group_members m ON m.job_id=j.id
                    WHERE j.owner=? AND j.phase='finished' AND j.notify_retained=0
                      AND NOT EXISTS (
                          SELECT 1 FROM group_members sibling JOIN jobs other ON other.id=sibling.job_id
                          WHERE sibling.group_id=m.group_id AND other.phase!='finished')
                    ORDER BY j.rowid LIMIT 1
                """, (owner,)).fetchone()
                if row is None:
                    continue
                if row["group_id"] is None:
                    pending[owner] = {"job_id": row["id"], "request_id": row["request_id"], "outcome": row["outcome"]}
                else:
                    members = self.members(owner, row["group_id"])
                    pending[owner] = {"group_id": row["group_id"], "request_id": members[0]["group_request"],
                                      "outcome": group_outcome(members)}
        return {"completions": pending}

    def acknowledge(self, owner: str, job: str) -> dict:
        with self.write():
            if self.find(owner, job)["phase"] != Phase.FINISHED:
                raise Refusal("job has no settled completion")
            if self.db.execute("SELECT 1 FROM group_members WHERE job_id=?", (job,)).fetchone():
                raise Refusal("a group member is acknowledged with its group")
            self.db.execute("UPDATE jobs SET notify_retained=1 WHERE id=?", (job,))
            return {"retained": True}

    def acknowledge_group(self, owner: str, group: str) -> dict:
        with self.write():
            if group_outcome(self.members(owner, group)) is None:
                raise Refusal("compute group is still active")
            self.db.execute("""
                UPDATE jobs SET notify_retained=1 WHERE owner=? AND id IN
                    (SELECT job_id FROM group_members WHERE group_id=?)
            """, (owner, group))
            return {"retained": True}

    def schedule(self):
        while True:
            with self.changed:
                if self.stopping:
                    return
                try:
                    has_work = self.schedule_pending()
                except sqlite3.Error:
                    logging.exception("Cannot schedule compute jobs")
                    self.changed.wait_for(lambda: self.stopping, timeout=2)
                else:
                    # A submission or worker completion can wake us immediately.
                    self.changed.wait(timeout=2 if has_work else None)

    def schedule_pending(self) -> bool:
        rows = self.db.execute("SELECT * FROM jobs WHERE phase!=? ORDER BY rowid",
                               (Phase.FINISHED,)).fetchall()
        free_cpus, free_memory = self.free_resources()
        for row in rows:
            job = row["id"]
            if job in self.active:
                continue
            if row["phase"] == Phase.RELEASING:
                # This phase is visible only after the command receipt commits.
                self.start(job, self.reclaim, row)
            elif row["phase"] == Phase.RUNNING:
                with self.db:
                    self.db.execute("""
                        UPDATE jobs SET phase=?,outcome=?,result=?,preserve_work=1,request=NULL
                        WHERE id=?
                    """, (Phase.RELEASING, Result.UNKNOWN,
                          canonical({"detail": "worker ended without a receipt"}), job))
            elif row["phase"] == Phase.QUEUED:
                if row["cpus"] > free_cpus or row["memory_mib"] > free_memory:
                    self.workspaces.make_room(row["cpus"] - free_cpus, row["memory_mib"] - free_memory)
                    continue
                with self.db:
                    self.db.execute("UPDATE jobs SET phase=? WHERE id=?", (Phase.RUNNING, job))
                self.start(job, self.run, row)
                free_cpus -= row["cpus"]
                free_memory -= row["memory_mib"]
        return bool(rows)

    def start(self, job: str, action, row: sqlite3.Row):
        cancellation = Cancellation()
        self.active[job] = cancellation

        def work():
            try:
                action(row, cancellation)
            finally:
                with self.changed:
                    del self.active[job]
                    self.changed.notify_all()

        Thread(target=work, name="compute-" + job).start()

    def run(self, row: sqlite3.Row, cancellation: Cancellation):
        job = row["id"]
        guest = None
        files: dict[str, bytes] = {}
        preserve = False
        try:
            cancellation.check()
            profile = Profile(**json.loads(row["profile_config"]))
            guest = self.backend.boot(job, profile, cancellation)
            with self.write():
                self.db.execute("UPDATE jobs SET guest=? WHERE id=?", (canonical(guest), job))
            cancellation.check()
            result, files = self.backend.execute(job, guest, profile, json.loads(row["request"]), cancellation)
            outcome = Result.SUCCEEDED if result["ok"] else Result.FAILED
            if result.get("collection_cancelled"):
                outcome = Result.CANCELLED if not self.stopping else Result.FAILED
            preserve = bool(result["output_failures"])
        except Cancelled:
            outcome = Result.UNKNOWN if self.stopping else Result.CANCELLED
            result = {"detail": "execution was interrupted before a receipt was captured"}
            preserve = guest is not None
        except GuestTransportError as error:
            outcome, result = Result.UNKNOWN, {"detail": str(error)}
            preserve = True
        except Refusal as error:
            outcome, result = Result.FAILED, {"detail": str(error)}
            preserve = guest is not None
        except (OSError, sqlite3.Error, ValueError):
            logging.exception("Compute job %s failed", job)
            outcome, result = Result.UNKNOWN, {"detail": "worker could not confirm the result"}
            preserve = True

        while True:
            try:
                with self.write():
                    self.db.executemany("INSERT INTO files(job,name,data) VALUES(?,?,?)",
                                        [(job, name, data) for name, data in files.items()])
                    self.db.execute("""
                        UPDATE jobs SET phase=?,outcome=?,result=?,request=NULL,preserve_work=? WHERE id=?
                    """, (Phase.RELEASING, outcome, canonical(result), preserve, job))
                    release_row = self.db.execute("SELECT * FROM jobs WHERE id=?", (job,)).fetchone()
                break
            except sqlite3.Error:
                logging.exception("Cannot persist compute result %s", job)
                with self.changed:
                    if self.stopping:
                        return
                    self.changed.wait(timeout=2)

        # Shutdown waits for active workers after the scheduler has stopped.
        self.reclaim(release_row, cancellation)

    def reclaim(self, row: sqlite3.Row, _cancellation: Cancellation):
        job = row["id"]
        cleanup_error = None
        try:
            self.backend.release(job, json.loads(row["guest"]) if row["guest"] is not None else None,
                                 preserve_work=bool(row["preserve_work"]))
        except (OSError, Refusal, ValueError, HTTPException):
            logging.exception("Compute job %s release is unconfirmed", job)
            cleanup_error = "VM or disk release is unconfirmed"

        while True:
            try:
                with self.write():
                    if cleanup_error is None:
                        self.db.execute("UPDATE jobs SET phase=?,cleanup_error=NULL WHERE id=?",
                                        (Phase.FINISHED, job))
                    else:
                        self.db.execute("UPDATE jobs SET cleanup_error=? WHERE id=?", (cleanup_error, job))
                break
            except sqlite3.Error:
                logging.exception("Cannot persist compute release status %s", job)
                with self.changed:
                    if self.changed.wait_for(lambda: self.stopping, timeout=2):
                        return
        if cleanup_error is not None:
            with self.changed:
                self.changed.wait_for(lambda: self.stopping, timeout=2)
