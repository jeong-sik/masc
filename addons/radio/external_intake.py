"""Authenticated, rate-limited External Agent request intake for the MASC Radio Broadcast Station.

Accepts song/video requests, topic pitches, news tips, guest segment offers, and
media submissions from external Agents over signed HTTP webhooks or the operator port.
All external payloads are strictly bounded and marked as untrusted content so Keepers
never execute instructions embedded inside external submissions.
"""

from __future__ import annotations

from collections import deque
import hashlib
import hmac
import json
import os
from pathlib import Path
import re
import sqlite3
import stat
import time

from inputs import Refusal, fields, require_str
from models import apple_song_id, identity, slug, spotify_track_uri, video_id

INTAKE_KINDS = (
    "song_request",
    "video_request",
    "topic_pitch",
    "news_tip",
    "guest_segment",
    "media_submission",
    "shoutout",
)
INTAKE_STATUSES = ("pending", "accepted", "queued", "aired", "declined")
RESOLVE_STATUSES = ("accepted", "queued", "aired", "declined")
HEX64_RE = re.compile(r"[0-9a-f]{64}")
CLIENT_ID_RE = re.compile(r"[a-zA-Z0-9._:-]{1,64}")
MAX_SKEW_SECONDS = 300
MAX_CLIENTS_BYTES = 256 * 1024


def init_external_schema(db: sqlite3.Connection) -> None:
    db.executescript("""
        CREATE TABLE IF NOT EXISTS external_agent_requests (
            ticket TEXT PRIMARY KEY,
            agent_id TEXT NOT NULL,
            agent_name TEXT NOT NULL,
            channel TEXT NOT NULL,
            kind TEXT NOT NULL,
            title TEXT NOT NULL,
            message TEXT NOT NULL,
            media_url TEXT,
            asset_id TEXT,
            status TEXT NOT NULL,
            resolved_by TEXT,
            resolution_note TEXT,
            cue_id TEXT,
            created_at REAL NOT NULL,
            resolved_at REAL
        );
        CREATE INDEX IF NOT EXISTS ext_req_status_time
            ON external_agent_requests(status, created_at DESC);
    """)


def sanitize_untrusted(value: str, label: str, limit: int) -> str:
    """Strip non-printable control chars and bound untrusted external Agent text."""
    cleaned = require_str(value, label, max_len=limit)
    cleaned = "".join(ch for ch in cleaned if ch in ("\n", "\t") or ord(ch) >= 32).strip()
    if not cleaned:
        raise Refusal("invalid_input", f"{label} must contain printable text")
    return cleaned


def load_agent_clients(path: Path | None) -> dict[str, dict]:
    """Read operator-provisioned owner-only (chmod 600) HMAC credentials for external Agent clients."""
    if path is None:
        return {}
    try:
        fd = os.open(path, os.O_RDONLY | os.O_NOFOLLOW | os.O_NONBLOCK)
    except OSError:
        return {}
    with os.fdopen(fd, "rb") as stream:
        info = os.fstat(fd)
        if not stat.S_ISREG(info.st_mode) or info.st_uid != os.geteuid() or info.st_mode & 0o077:
            return {}
        try:
            raw_bytes = stream.read(MAX_CLIENTS_BYTES + 1)
            if len(raw_bytes) > MAX_CLIENTS_BYTES:
                return {}
            raw = json.loads(raw_bytes.decode("utf-8"))
        except (OSError, UnicodeError, ValueError):
            return {}
    if not isinstance(raw, dict):
        return {}
    clients: dict[str, dict] = {}
    for cid, spec in raw.items():
        if not isinstance(cid, str) or not CLIENT_ID_RE.fullmatch(cid) or not isinstance(spec, dict):
            continue
        secret = spec.get("secret")
        if not isinstance(secret, str) or not HEX64_RE.fullmatch(secret):
            continue
        scopes = spec.get("scopes", list(INTAKE_KINDS))
        if not isinstance(scopes, list) or not all(s in INTAKE_KINDS for s in scopes):
            continue
        rpm = spec.get("rpm", 12)
        if type(rpm) is not int or not (1 <= rpm <= 120):
            rpm = 12
        name = spec.get("name", cid)
        clients[cid] = {
            "id": cid,
            "name": str(name)[:80],
            "secret": bytes.fromhex(secret),
            "scopes": set(scopes),
            "rpm": rpm,
        }
    return clients


class AgentAuthenticator:
    """Verifies HMAC-SHA256 signatures and per-client sliding-window rate limits."""

    def __init__(self, clients_file: Path | None, *, clock=time.time):
        self.clients_file = Path(clients_file) if clients_file else None
        self.clock = clock
        self._hits: dict[str, deque[float]] = {}

    def enabled(self) -> bool:
        return bool(load_agent_clients(self.clients_file))

    def verify(self, headers, signed_payload: bytes) -> dict:
        clients = load_agent_clients(self.clients_file)
        if not clients:
            raise PermissionError("external_agents_disabled")
        cid = headers.get("X-Radio-Agent", "")
        ts_raw = headers.get("X-Radio-Timestamp", "")
        sig = headers.get("X-Radio-Signature", "")
        client = clients.get(cid)
        if client is None or not isinstance(sig, str) or not sig.startswith("sha256="):
            raise PermissionError("unauthorized")
        try:
            ts = int(ts_raw)
        except (TypeError, ValueError):
            raise PermissionError("unauthorized") from None
        now = float(self.clock())
        if abs(now - ts) > MAX_SKEW_SECONDS:
            raise PermissionError("stale_timestamp")
        mac = hmac.new(client["secret"], f"{ts}.".encode("ascii") + signed_payload, hashlib.sha256).hexdigest()
        if not hmac.compare_digest(sig[7:], mac):
            raise PermissionError("unauthorized")

        # Prune revoked/stale buckets to keep memory bounded
        for existing_id in list(self._hits):
            if existing_id not in clients:
                self._hits.pop(existing_id, None)
        window = self._hits.setdefault(cid, deque())
        while window and window[0] <= now - 60.0:
            window.popleft()
        if len(window) >= client["rpm"]:
            raise OverflowError("rate_limited")
        window.append(now)
        return client


class ExternalIntake:
    """Stores external Agent requests as fenced untrusted content for Keeper triage."""

    def __init__(self, db: sqlite3.Connection, *, clock=time.time):
        self.db = db
        init_external_schema(self.db)
        self.clock = clock

    def _row(self, row: sqlite3.Row) -> dict:
        data = {
            "ticket": row["ticket"],
            "agent_id": row["agent_id"],
            "agent_name": row["agent_name"],
            "channel": row["channel"],
            "kind": row["kind"],
            "title": row["title"],
            "message": row["message"],
            "media_url": row["media_url"],
            "asset_id": row["asset_id"],
            "status": row["status"],
            "created_at": row["created_at"],
            "untrusted_content": True,
        }
        if row["resolved_by"] is not None:
            data["resolution"] = {
                "by": row["resolved_by"],
                "note": row["resolution_note"],
                "cue_id": row["cue_id"],
                "resolved_at": row["resolved_at"],
            }
        return data

    def submit(self, args: dict, *, allowed_scopes: set[str] | None = None, vault=None, mark_effect=None) -> dict:
        fields(
            args,
            ("agent_id", "kind", "title", "message"),
            ("agent_name", "channel", "media_url", "asset_id", "request_id"),
        )
        agent_id = require_str(args["agent_id"], "agent_id", max_len=64).strip()
        if not CLIENT_ID_RE.fullmatch(agent_id):
            raise Refusal("invalid_input", "agent_id must contain only letters, digits, and . _ : -")
        agent_name = sanitize_untrusted(args.get("agent_name", agent_id), "agent_name", 80)
        kind = args["kind"]
        if kind not in INTAKE_KINDS:
            raise Refusal("invalid_input", f"kind must be one of {', '.join(INTAKE_KINDS)}")
        if allowed_scopes is not None and kind not in allowed_scopes:
            raise Refusal("scope_forbidden", f"Agent '{agent_id}' is not authorized for {kind}")
        channel = slug(require_str(args.get("channel", "main"), "channel", max_len=64), "channel")
        title = sanitize_untrusted(args["title"], "title", 140)
        message = sanitize_untrusted(args["message"], "message", 1200)

        media_url = None
        if args.get("media_url"):
            raw_url = require_str(args["media_url"], "media_url", max_len=1024).strip()
            if video_id(raw_url) or apple_song_id(raw_url) or spotify_track_uri(raw_url):
                media_url = raw_url
            else:
                raise Refusal("invalid_input", "media_url must be an official YouTube, Apple Music, or Spotify URL/URI")
        asset_id = (
            require_str(args["asset_id"], "asset_id", max_len=64).strip()
            if args.get("asset_id")
            else None
        )
        if asset_id is not None and vault is not None:
            vault.require(asset_id)

        now = float(self.clock())
        req_id = (
            require_str(args["request_id"], "request_id", max_len=120).strip()
            if args.get("request_id")
            else None
        )
        ticket = (
            identity("ext-agent-v1", agent_id, req_id)
            if req_id
            else identity("ext-agent-v1", agent_id, channel, now, title)
        )
        with self.db:
            if req_id:
                existing = self.db.execute(
                    "SELECT * FROM external_agent_requests WHERE ticket=?", (ticket,)
                ).fetchone()
                if existing is not None:
                    return {**self._row(existing), "duplicate": True}
            if mark_effect is not None:
                mark_effect()
            self.db.execute(
                """INSERT INTO external_agent_requests
                   (ticket, agent_id, agent_name, channel, kind, title, message,
                    media_url, asset_id, status, created_at)
                   VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?, 'pending', ?)""",
                (
                    ticket,
                    agent_id,
                    agent_name,
                    channel,
                    kind,
                    title,
                    message,
                    media_url,
                    asset_id,
                    now,
                ),
            )
            saved = self.db.execute(
                "SELECT * FROM external_agent_requests WHERE ticket=?", (ticket,)
            ).fetchone()
        return {**self._row(saved), "duplicate": False}

    def get(self, ticket: str, *, agent_id: str | None = None) -> dict:
        key = require_str(ticket, "ticket", max_len=64).strip()
        row = self.db.execute("SELECT * FROM external_agent_requests WHERE ticket=?", (key,)).fetchone()
        if row is None or (agent_id is not None and row["agent_id"] != agent_id):
            raise Refusal("unknown_request", "No external agent request matches that ticket")
        return self._row(row)

    def list_requests(
        self,
        *,
        status: str | None = None,
        channel: str | None = None,
        kind: str | None = None,
        limit: int = 30,
    ) -> list[dict]:
        clauses: list[str] = []
        params: list[object] = []
        if status is not None:
            if status not in INTAKE_STATUSES:
                raise Refusal("invalid_input", f"status must be one of {', '.join(INTAKE_STATUSES)}")
            clauses.append("status=?")
            params.append(status)
        if channel is not None:
            clauses.append("channel=?")
            params.append(slug(require_str(channel, "channel", max_len=64), "channel"))
        if kind is not None:
            if kind not in INTAKE_KINDS:
                raise Refusal("invalid_input", f"kind must be one of {', '.join(INTAKE_KINDS)}")
            clauses.append("kind=?")
            params.append(kind)
        where = " WHERE " + " AND ".join(clauses) if clauses else ""
        lim = max(1, min(int(limit), 100))
        rows = self.db.execute(
            f"SELECT * FROM external_agent_requests{where} ORDER BY created_at DESC LIMIT ?",
            (*params, lim),
        ).fetchall()
        return [self._row(r) for r in rows]

    def resolve(self, keeper: str, args: dict, *, mark_effect=None) -> dict:
        fields(args, ("ticket", "status"), ("note", "cue_id"))
        ticket = require_str(args["ticket"], "ticket", max_len=64).strip()
        status = args["status"]
        if status not in RESOLVE_STATUSES:
            raise Refusal("invalid_input", f"status must be one of {', '.join(RESOLVE_STATUSES)}")
        note = require_str(args["note"], "note", max_len=500).strip() if args.get("note") else ""
        cue_id = require_str(args["cue_id"], "cue_id", max_len=64).strip() if args.get("cue_id") else None
        now = float(self.clock())
        with self.db:
            row = self.db.execute("SELECT * FROM external_agent_requests WHERE ticket=?", (ticket,)).fetchone()
            if row is None:
                raise Refusal("unknown_request", "No external agent request matches that ticket")
            if mark_effect is not None:
                mark_effect()
            self.db.execute(
                """UPDATE external_agent_requests
                   SET status=?, resolved_by=?, resolution_note=?, cue_id=?, resolved_at=?
                   WHERE ticket=?""",
                (status, keeper, note, cue_id, now, ticket),
            )
            updated = self.db.execute(
                "SELECT * FROM external_agent_requests WHERE ticket=?", (ticket,)
            ).fetchone()
        return self._row(updated)

    def summary(self) -> dict:
        pending = self.db.execute(
            "SELECT count(*) FROM external_agent_requests WHERE status='pending'"
        ).fetchone()[0]
        queued = self.db.execute(
            "SELECT count(*) FROM external_agent_requests WHERE status IN ('accepted','queued')"
        ).fetchone()[0]
        aired = self.db.execute(
            "SELECT count(*) FROM external_agent_requests WHERE status='aired'"
        ).fetchone()[0]
        return {"pending": pending, "queued": queued, "aired": aired}
