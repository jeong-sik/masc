"""Keeper-to-Human operator request & approval bridge for the MASC Radio Broadcast Station.

Lets Keepers running the station ask the human operator for editorial decisions,
rights clearances, custom images/videos/songs, or live answers — while keeping
operator replies strictly gated to the authenticated operator port.
"""

from __future__ import annotations

import json
import math
import os
import sqlite3
import time
from urllib.parse import urlsplit

from inputs import Refusal, fields, require_bool, require_str
from models import identity, slug

REQUEST_KINDS = ("approval", "asset", "editorial", "question", "escalation")
DECISIONS = ("approve", "reject", "answer")
STATUSES = ("pending", "answered", "expired", "withdrawn")
MAX_PENDING_HUMAN = 200


def init_human_schema(db: sqlite3.Connection) -> None:
    db.executescript("""
        CREATE TABLE IF NOT EXISTS human_requests (
            ticket TEXT PRIMARY KEY,
            keeper TEXT NOT NULL,
            channel TEXT NOT NULL,
            kind TEXT NOT NULL,
            title TEXT NOT NULL,
            prompt TEXT NOT NULL,
            options TEXT NOT NULL,
            blocking INTEGER NOT NULL DEFAULT 0,
            status TEXT NOT NULL,
            decision TEXT,
            answer TEXT,
            selected_option TEXT,
            asset_id TEXT,
            url TEXT,
            created_at REAL NOT NULL,
            expires_at REAL NOT NULL,
            answered_at REAL
        );
        CREATE INDEX IF NOT EXISTS human_req_status_time
            ON human_requests(status, created_at DESC);
    """)


def _safe_https_url(raw: str) -> str:
    val = require_str(raw, "url", max_len=1024).strip()
    if any(ch.isspace() or ord(ch) < 32 for ch in val):
        raise Refusal("invalid_input", "url must not contain whitespace or control characters")
    parsed = urlsplit(val)
    if parsed.scheme != "https" or not parsed.hostname or parsed.username is not None or parsed.password is not None:
        raise Refusal("invalid_input", "url must be an HTTPS URL with a valid host")
    return val


class HumanBridge:
    """Durable bidirectional queue between autonomous Keepers and the human operator."""

    def __init__(self, db: sqlite3.Connection, *, clock=time.time):
        self.db = db
        init_human_schema(self.db)
        self.clock = clock

    def _expire(self, now: float) -> None:
        with self.db:
            self.db.execute(
                "UPDATE human_requests SET status='expired' WHERE status='pending' AND expires_at<=?",
                (now,),
            )

    def _row(self, row: sqlite3.Row, *, now: float | None = None) -> dict:
        status = row["status"]
        if now is not None and status == "pending" and float(row["expires_at"]) <= now:
            status = "expired"
        item = {
            "ticket": row["ticket"],
            "keeper": row["keeper"],
            "channel": row["channel"],
            "kind": row["kind"],
            "title": row["title"],
            "prompt": row["prompt"],
            "options": json.loads(row["options"]),
            "blocking": bool(row["blocking"]),
            "status": status,
            "created_at": row["created_at"],
            "expires_at": row["expires_at"],
        }
        if status == "answered":
            item["reply"] = {
                "decision": row["decision"],
                "message": row["answer"],
                "selected_option": row["selected_option"],
                "asset_id": row["asset_id"],
                "url": row["url"],
                "answered_at": row["answered_at"],
            }
        return item

    def ask(self, keeper: str, args: dict, *, mark_effect=None) -> dict:
        fields(
            args,
            ("kind", "title", "prompt"),
            ("channel", "options", "blocking", "expires_in", "request_id"),
        )
        kind = args["kind"]
        if kind not in REQUEST_KINDS:
            raise Refusal("invalid_input", f"kind must be one of {', '.join(REQUEST_KINDS)}")
        title = require_str(args["title"], "title", max_len=140).strip()
        prompt = require_str(args["prompt"], "prompt", max_len=1200).strip()
        channel = slug(require_str(args.get("channel", "main"), "channel", max_len=64), "channel")
        raw_options = args.get("options", [])
        if not isinstance(raw_options, list) or len(raw_options) > 6:
            raise Refusal("invalid_input", "options must be a list of up to 6 choices")
        options = [require_str(opt, "option", max_len=80).strip() for opt in raw_options]
        blocking = require_bool(args.get("blocking", False), "blocking")
        expires_in = args.get("expires_in", 3600)
        if type(expires_in) not in (int, float) or not math.isfinite(float(expires_in)) or not (60 <= float(expires_in) <= 86400):
            raise Refusal("invalid_input", "expires_in must be between 60 and 86400 seconds")

        now = float(self.clock())
        self._expire(now)
        req_id = require_str(args["request_id"], "request_id", max_len=120).strip() if args.get("request_id") else None
        ticket = (
            identity("human-req-v1", keeper, req_id)
            if req_id
            else identity("human-req-v1", keeper, channel, now, title, os.urandom(8).hex())
        )
        with self.db:
            if req_id:
                existing = self.db.execute("SELECT * FROM human_requests WHERE ticket=?", (ticket,)).fetchone()
                if existing is not None:
                    return {**self._row(existing), "duplicate": True}
            pending_count = self.db.execute(
                "SELECT count(*) FROM human_requests WHERE status='pending' AND expires_at>?",
                (now,),
            ).fetchone()[0]
            if pending_count >= MAX_PENDING_HUMAN:
                raise Refusal("queue_full", "Human operator request queue is full")
            if mark_effect is not None:
                mark_effect()
            self.db.execute(
                """INSERT INTO human_requests
                   (ticket, keeper, channel, kind, title, prompt, options, blocking,
                    status, created_at, expires_at)
                   VALUES (?, ?, ?, ?, ?, ?, ?, ?, 'pending', ?, ?)""",
                (
                    ticket,
                    keeper,
                    channel,
                    kind,
                    title,
                    prompt,
                    json.dumps(options, ensure_ascii=False),
                    1 if blocking else 0,
                    now,
                    now + float(expires_in),
                ),
            )
            saved = self.db.execute("SELECT * FROM human_requests WHERE ticket=?", (ticket,)).fetchone()
        return {**self._row(saved), "duplicate": False}

    def reply(self, args: dict, *, vault=None, mark_effect=None) -> dict:
        """Operator-only reply to a Keeper's request (optionally attaching a vault asset or HTTPS URL)."""
        fields(args, ("ticket", "decision", "message"), ("selected_option", "asset_id", "url"))
        ticket = require_str(args["ticket"], "ticket", max_len=64).strip()
        decision = args["decision"]
        if decision not in DECISIONS:
            raise Refusal("invalid_input", f"decision must be one of {', '.join(DECISIONS)}")
        message = require_str(args["message"], "message", max_len=2000).strip()
        selected = (
            require_str(args["selected_option"], "selected_option", max_len=80).strip()
            if args.get("selected_option")
            else None
        )
        asset_id = (
            require_str(args["asset_id"], "asset_id", max_len=64).strip()
            if args.get("asset_id")
            else None
        )
        url = _safe_https_url(args["url"]) if args.get("url") else None
        if asset_id is not None and vault is not None:
            vault.require(asset_id)

        now = float(self.clock())
        self._expire(now)
        with self.db:
            row = self.db.execute("SELECT * FROM human_requests WHERE ticket=?", (ticket,)).fetchone()
            if row is None:
                raise Refusal("unknown_request", "No human request matches that ticket")
            if row["status"] == "answered":
                return {**self._row(row), "duplicate": True}
            if row["status"] != "pending":
                raise Refusal("request_closed", f"Request is already {row['status']}")
            options = json.loads(row["options"])
            if selected is not None and options and selected not in options:
                raise Refusal("invalid_input", "selected_option must match one of the offered options")
            if mark_effect is not None:
                mark_effect()
            self.db.execute(
                """UPDATE human_requests
                   SET status='answered', decision=?, answer=?, selected_option=?,
                       asset_id=?, url=?, answered_at=?
                   WHERE ticket=?""",
                (decision, message, selected, asset_id, url, now, ticket),
            )
            updated = self.db.execute("SELECT * FROM human_requests WHERE ticket=?", (ticket,)).fetchone()
        return {**self._row(updated), "duplicate": False}

    def list_requests(
        self,
        *,
        status: str | None = None,
        channel: str | None = None,
        keeper: str | None = None,
        limit: int = 30,
    ) -> list[dict]:
        """Strictly read-only query; evaluates expiration dynamically without SQLite writes."""
        now = float(self.clock())
        clauses: list[str] = []
        params: list[object] = []
        if status is not None:
            if status not in STATUSES:
                raise Refusal("invalid_input", f"status must be one of {', '.join(STATUSES)}")
            if status == "pending":
                clauses.append("status='pending' AND expires_at>?")
                params.append(now)
            elif status == "expired":
                clauses.append("(status='expired' OR (status='pending' AND expires_at<=?))")
                params.append(now)
            else:
                clauses.append("status=?")
                params.append(status)
        if channel is not None:
            clauses.append("channel=?")
            params.append(slug(require_str(channel, "channel", max_len=64), "channel"))
        if keeper is not None:
            clauses.append("keeper=?")
            params.append(require_str(keeper, "keeper", max_len=64).strip())
        where = " WHERE " + " AND ".join(clauses) if clauses else ""
        lim = max(1, min(int(limit), 100))
        rows = self.db.execute(
            f"SELECT * FROM human_requests{where} ORDER BY created_at DESC LIMIT ?",
            (*params, lim),
        ).fetchall()
        return [self._row(r, now=now) for r in rows]

    def summary(self, *, keeper: str | None = None) -> dict:
        """Strictly read-only summary; evaluates expiration dynamically without SQLite writes."""
        now = float(self.clock())
        if keeper is not None:
            k = require_str(keeper, "keeper", max_len=64).strip()
            pending = self.db.execute(
                "SELECT count(*) FROM human_requests WHERE keeper=? AND status='pending' AND expires_at>?",
                (k, now),
            ).fetchone()[0]
            answered = self.db.execute(
                "SELECT count(*) FROM human_requests WHERE keeper=? AND status='answered'",
                (k,),
            ).fetchone()[0]
            blocking = self.db.execute(
                "SELECT count(*) FROM human_requests WHERE keeper=? AND status='pending' AND expires_at>? AND blocking=1",
                (k, now),
            ).fetchone()[0]
            return {"pending": pending, "blocking": blocking, "answered": answered}
        pending = self.db.execute(
            "SELECT count(*) FROM human_requests WHERE status='pending' AND expires_at>?", (now,)
        ).fetchone()[0]
        answered = self.db.execute("SELECT count(*) FROM human_requests WHERE status='answered'").fetchone()[0]
        blocking = self.db.execute(
            "SELECT count(*) FROM human_requests WHERE status='pending' AND expires_at>? AND blocking=1", (now,)
        ).fetchone()[0]
        return {"pending": pending, "blocking": blocking, "answered": answered}
