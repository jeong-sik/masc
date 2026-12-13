"""Authenticated, rate-limited External Agent request intake for the MASC Radio Broadcast Station.

Accepts song/video requests, topic pitches, news tips, guest segment offers, and
media submissions from external Agents over signed HTTP webhooks or the operator port.
All external payloads are strictly bounded and marked as untrusted content so Keepers
never execute instructions embedded inside external submissions.
"""

from __future__ import annotations

from collections import OrderedDict, deque
import hashlib
import hmac
import json
import os
from pathlib import Path
import re
import sqlite3
import stat
import threading
import time
import unicodedata

from inputs import Refusal, fields, require_str
from models import apple_song_id, identity, read_private_file, slug, spotify_track_uri, video_id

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
MAX_CLIENT_REPLAY_CACHE = 2048
MAX_PENDING_EXTERNAL = 200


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
    """Strip C0/C1/DEL/bidi format controls and bound untrusted external Agent text."""
    cleaned = require_str(value, label, max_len=limit)
    out_chars: list[str] = []
    for ch in cleaned:
        if ch in ("\n", "\t"):
            out_chars.append(ch)
            continue
        code = ord(ch)
        if code < 32 or 0x7F <= code <= 0x9F:
            continue
        if unicodedata.category(ch) in ("Cc", "Cf", "Cs"):
            continue
        out_chars.append(ch)
    result = "".join(out_chars).strip()
    if not result:
        raise Refusal("invalid_input", f"{label} must contain printable text")
    return result


def canonical_media_url(raw_url: str) -> str | None:
    if vid := video_id(raw_url):
        return f"https://www.youtube.com/watch?v={vid}"
    if aid := apple_song_id(raw_url):
        return f"https://music.apple.com/us/song/{aid}"
    if suri := spotify_track_uri(raw_url):
        return suri
    return None


def load_agent_clients(path: Path | None) -> dict[str, dict]:
    """Read operator-provisioned owner-only (chmod 600) HMAC credentials for external Agent clients."""
    if path is None:
        return {}
    try:
        raw_bytes = read_private_file(path, max_bytes=MAX_CLIENTS_BYTES, secret=True)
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


def _single_header(headers, name: str) -> str | None:
    if hasattr(headers, "getall"):
        vals = headers.getall(name, [])
        if len(vals) != 1:
            return None
        return vals[0]
    val = headers.get(name)
    return val if isinstance(val, str) else None


class AgentAuthenticator:
    """Verifies method+path-bound HMAC-SHA256 signatures, replay protection, and per-client RPM."""

    def __init__(self, clients_file: Path | None, *, clock=time.time):
        self.clients_file = Path(clients_file) if clients_file else None
        self.clock = clock
        self._lock = threading.Lock()
        self._hits: dict[str, deque[float]] = {}
        self._seen_sigs: dict[str, OrderedDict[tuple[int, str], float]] = {}
        self._cache_stamp: tuple[int, ...] | None = None
        self._cache_clients: dict[str, dict] = {}

    def _get_clients(self) -> dict[str, dict]:
        if self.clients_file is None:
            return {}
        try:
            st = self.clients_file.lstat()
            pst = self.clients_file.parent.lstat()
        except OSError:
            self._cache_stamp = None
            self._cache_clients = {}
            return {}
        if (not stat.S_ISREG(st.st_mode)
                or st.st_uid != os.geteuid()
                or st.st_nlink != 1
                or (st.st_mode & 0o077)
                or not stat.S_ISDIR(pst.st_mode)
                or pst.st_uid != os.geteuid()
                or (pst.st_mode & 0o022)):
            self._cache_stamp = None
            self._cache_clients = {}
            return {}
        stamp = (
            st.st_ino, st.st_mtime_ns, st.st_ctime_ns, st.st_size,
            st.st_mode, st.st_uid, st.st_nlink,
            pst.st_ino, pst.st_mode, pst.st_uid,
        )
        if stamp == self._cache_stamp:
            return self._cache_clients
        loaded = load_agent_clients(self.clients_file)
        self._cache_stamp = stamp if loaded else None
        self._cache_clients = loaded
        return loaded

    def enabled(self) -> bool:
        with self._lock:
            return bool(self._get_clients())

    def verify(
        self,
        headers,
        signed_payload: bytes,
        *,
        method: str = "POST",
        path: str = "/agent/request",
        prevent_replay: bool = False,
    ) -> dict:
        with self._lock:
            clients = self._get_clients()
            if not clients:
                raise PermissionError("external_agents_disabled")
            cid = _single_header(headers, "X-Radio-Agent")
            ts_raw = _single_header(headers, "X-Radio-Timestamp")
            sig = _single_header(headers, "X-Radio-Signature")
            if not cid or not ts_raw or not sig or not sig.startswith("sha256="):
                raise PermissionError("unauthorized")
            try:
                ts = int(ts_raw)
            except (TypeError, ValueError):
                raise PermissionError("unauthorized") from None
            now = float(self.clock())
            # Check timestamp skew before client lookup to avoid client ID enumeration
            if abs(now - ts) > MAX_SKEW_SECONDS:
                raise PermissionError("unauthorized")
            client = clients.get(cid)
            if client is None:
                raise PermissionError("unauthorized")

            prefix = f"{ts}.{method.upper()}.{path}.".encode("utf-8")
            mac = hmac.new(client["secret"], prefix + signed_payload, hashlib.sha256).hexdigest()
            sig_hex = sig[7:]
            if not hmac.compare_digest(sig_hex, mac):
                raise PermissionError("unauthorized")

            # Prune revoked/stale client buckets to keep memory bounded
            for existing_id in list(self._hits):
                if existing_id not in clients:
                    self._hits.pop(existing_id, None)
            for existing_id in list(self._seen_sigs):
                if existing_id not in clients:
                    self._seen_sigs.pop(existing_id, None)

            # Prune expired replay cache entries for this client and detect replays
            # BEFORE checking RPM, while inserting into replay cache ONLY AFTER RPM passes
            # so 429 rate-limited requests do not poison future retries and cross-client traffic
            # cannot evict another client's in-window signatures.
            cutoff_replay = now - (2 * MAX_SKEW_SECONDS)
            client_seen = self._seen_sigs.setdefault(cid, OrderedDict())
            while client_seen:
                oldest_key, oldest_ts = next(iter(client_seen.items()))
                if oldest_ts <= cutoff_replay:
                    client_seen.popitem(last=False)
                else:
                    break
            rkey = (ts, sig_hex)
            if prevent_replay and rkey in client_seen:
                raise PermissionError("replay_detected")

            window = self._hits.setdefault(cid, deque())
            while window and window[0] <= now - 60.0:
                window.popleft()
            if len(window) >= client["rpm"]:
                raise OverflowError("rate_limited")
            window.append(now)

            if prevent_replay:
                client_seen[rkey] = now
                max_cap = max(MAX_CLIENT_REPLAY_CACHE, client["rpm"] * ((2 * MAX_SKEW_SECONDS) // 60 + 2))
                while len(client_seen) > max_cap:
                    client_seen.popitem(last=False)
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
            media_url = canonical_media_url(raw_url)
            if not media_url:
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
            else identity("ext-agent-v1", agent_id, channel, now, title, os.urandom(8).hex())
        )
        with self.db:
            if req_id:
                existing = self.db.execute(
                    "SELECT * FROM external_agent_requests WHERE ticket=?", (ticket,)
                ).fetchone()
                if existing is not None:
                    return {**self._row(existing), "duplicate": True}
            pending_count = self.db.execute(
                "SELECT count(*) FROM external_agent_requests WHERE status='pending'"
            ).fetchone()[0]
            if pending_count >= MAX_PENDING_EXTERNAL:
                raise Refusal("queue_full", "External agent intake queue is full")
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
