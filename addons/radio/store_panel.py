"""Panel dialogue turns, listener requests, and reactions persistence methods for RadioStore."""

from __future__ import annotations

import json
import os
import re
import sqlite3
import time
from collections.abc import Callable, Iterator, Sequence
from dataclasses import dataclass
from enum import Enum

from models import (
    AskState,
    ReactionKind,
    RequestStatus,
    SegmentKind,
    SegmentStatus,
    SignalKind,
    StandbyState,
    binding_id,
    handle,
    identity,
    slug,
)
from protocol import webhook_event_id
from store_schema import DEFAULT_MAX_PENDING_REQUESTS
from store_session import StoreSession


class RequestRefusal(Enum):
    CLOSED = "reading_programme"
    FULL = "queue_full"
    MISMATCH = "submission_mismatch"


@dataclass(frozen=True, slots=True)
class ListenerReceipt:
    row: dict[str, object]
    repeated: bool


def request_id_for_submission(submission_id: object) -> str:
    """Only the browser keeps the random submission ID. The station stores its derived key."""
    if not isinstance(submission_id, str) or not re.fullmatch(r"[0-9a-f]{32}", submission_id):
        raise ValueError("submission_id must be 32 lowercase hexadecimal digits")
    return identity("radio-request-submission-v1", submission_id)


@dataclass(frozen=True, slots=True)
class ListenerSubmission:
    channel: str
    listener: str
    query: str
    note: str
    track_id: str | None

    def matches(self, row: dict[str, object]) -> bool:
        # A selected track can have a new catalogue title by the next visit.
        return (
            row["channel"] == self.channel and row["listener_name"] == self.listener
            and row["note"] == self.note and row["track_id"] == self.track_id
            and (self.track_id is not None or row["query_text"] == self.query)
        )


class PanelStoreMixin(StoreSession):
    # ---- Panel Dialogue Turns ----

    def create_panel_ask(
        self,
        *,
        ask_segment_id: str,
        guest: str,
        prompt: str,
        review_before_air: bool = False,
        now: float | None = None,
    ) -> dict:
        ts = time.time() if now is None else now
        with self.transaction():
            question = self.db.execute(
                """SELECT channel, speaker, thread_id FROM segments
                   WHERE id=? AND kind=? AND is_panel=0 AND speaker IS NOT NULL AND thread_id IS NOT NULL""",
                (ask_segment_id, SegmentKind.VOICE),
            ).fetchone()
            if question is None:
                raise ValueError("Panel invitations require a host voice segment in a conversation")
            cid, host, tid = question
            row = self.db.execute(
                "SELECT COALESCE(MAX(turn_index), 0) AS m FROM panel_asks WHERE thread_id = ?",
                (tid,),
            ).fetchone()
            turn_index = int(row["m"]) + 1 if row else 1
            ask_id = identity("radio-ask-v2", tid, turn_index, host, guest, ts, os.urandom(8).hex())
            self.db.execute(
                """
                INSERT INTO panel_asks(
                    id, channel, thread_id, host, guest, prompt, turn_index,
                    ask_segment_id, state, created_at, updated_at, reply_review_id
                ) VALUES(?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?)
                """,
                (
                    ask_id, cid, tid, host, guest, prompt, turn_index,
                    ask_segment_id, AskState.OPEN.value, ts, ts,
                    identity("panel-reply-review", ask_id) if review_before_air else None,
                ),
            )
            # An invitation takes priority over an unanswered relief offer,
            # even when another channel made the offer first.
            self.db.execute(
                "UPDATE standby_offers SET state=?, decline_reason='panel_duty', updated_at=? "
                "WHERE relief_host=? AND state=?",
                (StandbyState.CANCELLED.value, ts, guest, StandbyState.OPEN.value),
            )
        return self.get_panel_ask(ask_id)

    def question_for_segment(self, segment_id: str) -> dict | None:
        row = self.db.execute("SELECT * FROM panel_asks WHERE ask_segment_id=?", (segment_id,)).fetchone()
        return dict(row) if row else None

    # Compare admissions within this thread even when clocks tie. A pickup
    # can only refer to answers already submitted when the host queued it.
    # A later retraction of a completed broadcast does not undo its airtime.
    _PANEL_CONTEXT_CURRENT = """
        NOT EXISTS (
            SELECT 1 FROM panel_asks prior
            JOIN segments q ON q.id=prior.ask_segment_id AND q.rowid<line.rowid
                AND q.programme_key IS line.programme_key
            LEFT JOIN segments r ON r.id=prior.reply_segment_id
            WHERE prior.channel=line.channel AND prior.thread_id=line.thread_id
              AND (q.status IN ('cancelled','failed','skipped')
                OR (q.started_at IS NULL AND (prior.state NOT IN ('open','answered') OR q.created_at<:cutoff))
                OR (r.rowid<line.rowid AND (r.status IN ('cancelled','failed','skipped')
                    OR (r.status='queued' AND r.created_at<:cutoff))))
        )
    """

    def panel_context_current(self, segment_id: str, now: float) -> bool:
        # A guest reply belongs to its question, a song to its introduction.
        # Never treat either as a later host turn by its own insertion time.
        return self.db.execute(
            f"""SELECT 1 FROM segments line
                WHERE line.id=COALESCE(
                    (SELECT ask_segment_id FROM panel_asks WHERE reply_segment_id=:id),
                    (SELECT intro_segment_id FROM track_intros WHERE track_segment_id=:id), :id)
                  AND {self._PANEL_CONTEXT_CURRENT}""",
            {"id": segment_id, "cutoff": self.queue_cutoff(now)},
        ).fetchone() is not None

    _PANEL_QUESTION_JOIN = """
        JOIN segments q ON q.id=a.ask_segment_id AND q.channel=a.channel
          AND q.thread_id=a.thread_id AND q.speaker=a.host AND q.kind='voice' AND q.is_panel=0
    """

    def reply_origin_current(self, reply_id: str, now: float, *, starting: bool = False) -> bool:
        """A prepared answer can wait behind its question but cannot air alone."""
        row = self.db.execute(
            f"""SELECT a.state, q.status, q.started_at, q.created_at
               FROM panel_asks a {self._PANEL_QUESTION_JOIN}
               JOIN segments r ON r.id=a.reply_segment_id AND r.channel=a.channel
                 AND r.thread_id=a.thread_id AND r.speaker=a.guest AND r.is_panel=1
               WHERE a.reply_segment_id=?""", (reply_id,),
        ).fetchone()
        if not row or row["state"] != AskState.ANSWERED:
            return False
        if row["status"] == SegmentStatus.QUEUED:
            return not starting and row["created_at"] >= self.queue_cutoff(now)
        return row["started_at"] is not None and row["status"] in (SegmentStatus.PLAYING, SegmentStatus.FINISHED)

    def get_panel_ask(self, ask_id: str) -> dict | None:
        row = self.db.execute("SELECT * FROM panel_asks WHERE id = ?", (ask_id,)).fetchone()
        return dict(row) if row else None

    def panel_invitation(self, installation: str, event: str, guest: str) -> tuple[dict, str] | None:
        """Resolve a host-attested delivery against the original wire, including a receipt in flight."""
        binding = binding_id("panel", guest)
        rows = self.db.execute(
            """SELECT id, binding, return_binding, payload_json FROM signals
               WHERE kind=:kind AND binding=:binding AND reserved=0 AND receipt_id=:event
               UNION ALL
               SELECT id, binding, return_binding, payload_json FROM signals
               WHERE kind=:kind AND binding=:binding AND reserved=0 AND receipt_id IS NULL""",
            {"kind": SignalKind.PANEL_ASK, "binding": binding, "event": event},
        )
        for row in rows:
            wire = row["return_binding"] or row["binding"]
            if webhook_event_id(installation, wire, row["id"]) != event:
                continue
            if wire not in (binding, binding_id("return", guest)):
                return None
            payload = json.loads(row["payload_json"])
            ask = self.get_panel_ask(payload["ask_id"])
            if (not ask or ask["guest"] != guest
                    or row["id"] != self._signal_id(binding, SignalKind.PANEL_ASK, f"ask:{ask['id']}")
                    or any(payload.get(k) != ask[k] for k in ("channel", "thread_id", "guest", "host"))):
                return None
            return ask, wire
        return None

    def completed_panel_return(self, channel: str, ask_id: str, thread: str, now: float,
                               *, reply_id: str | None = None) -> bool:
        """Only the exact guest reply holding the floor can prompt an introduction."""
        ask = self.get_panel_ask(ask_id)
        if not ask or ask["channel"] != channel or ask["thread_id"] != thread:
            return False
        reply = self.get_meta(f"panel_pickup:{channel}")
        if not reply or reply != ask["reply_segment_id"] or (reply_id is not None and reply_id != reply):
            return False
        question = self.get_segment(ask["ask_segment_id"])
        if not question or question["ends_at"] is None or question["ends_at"] > now:
            return False
        segment = self.get_segment(reply)
        # Playout order can identify a new discussion while an earlier
        # answer is still ahead of the corrected wall clock. As before,
        # do not propose a song in that ambiguous interval.
        if segment and self.db.execute(
            """SELECT 1 FROM segments WHERE channel=? AND started_at>? AND programme_key=?
               AND kind='voice' AND is_panel=1 AND status='finished' LIMIT 1""",
            (channel, now, segment["programme_key"]),
        ).fetchone():
            return False
        return bool(segment and segment["status"] == SegmentStatus.FINISHED
                    and segment["ends_at"] is not None and segment["ends_at"] <= now)

    def pending_reply_for(self, channel: str, question_id: str, host: str) -> bool:
        return self.db.execute(
            "SELECT 1 FROM panel_asks WHERE channel = ? AND ask_segment_id = ? AND host = ? AND state = ? LIMIT 1",
            (channel, question_id, host, AskState.OPEN.value),
        ).fetchone() is not None

    def pending_question_ids(self, channel: str) -> list[str | None]:
        rows = self.db.execute(
            "SELECT ask_segment_id FROM panel_asks INDEXED BY idx_asks_open_guest WHERE channel = ? AND state = 'open'",
            (channel,),
        )
        return [row["ask_segment_id"] for row in rows]

    def retire_stale_panel_pickup(self, channel: str, programme: str | None) -> None:
        """A continuous programme can reuse its key after another presenter takes over."""
        self.db.execute(
            """DELETE FROM meta WHERE key=? AND NOT EXISTS (
                   SELECT 1 FROM segments WHERE id=meta.value AND channel=? AND programme_key=?
               )""",
            (f"panel_pickup:{channel}", channel, programme),
        )

    def panel_pickup(self, channel: str, programme: str) -> sqlite3.Row | None:
        """The guest currently holding the mic or waiting for the presenter's return."""
        return self.db.execute(
            """SELECT r.status, r.ends_at, r.started_at, a.id AS ask_id
               FROM meta m JOIN segments r ON r.id=m.value
               JOIN panel_asks a ON a.reply_segment_id=r.id AND a.state='answered'
                 AND a.channel=r.channel AND a.thread_id=r.thread_id AND a.guest=r.speaker
               WHERE m.key=? AND r.channel=? AND r.programme_key=?
                 AND r.is_panel=1 AND r.status IN ('playing','finished')""",
            (f"panel_pickup:{channel}", channel, programme),
        ).fetchone()

    def panel_pickup_pending(self, channel: str, programme: str) -> bool:
        return self.panel_pickup(channel, programme) is not None

    def awaiting_panel_answer(
        self, channel: str, programme: str, cutoff: float, *, can_queue: Callable[[dict], bool],
    ) -> bool:
        """A standalone question reserves its guest's turn. A paired song was already announced."""
        rows = self.db.execute(
            "SELECT q.* " + self._OPEN_PANEL_SQL + """
              AND a.channel=:channel AND q.programme_key=:programme
              AND NOT EXISTS (SELECT 1 FROM track_intros WHERE intro_segment_id=q.id)""",
            {"channel": channel, "programme": programme, "cutoff": cutoff},
        )
        return any(row["status"] != SegmentStatus.QUEUED or can_queue(dict(row)) for row in rows)

    # A queued question has no deadline yet. Reads and writes can arrive
    # between ticks, before the clock records expiry and notifies the host.
    # Unfiltered maintenance reads must still see broken links so the clock
    # can withdraw them. Guest reads and decisions require a usable question.
    _OPEN_PANEL_SQL = f"""
        FROM panel_asks AS a INDEXED BY idx_asks_open_guest LEFT {_PANEL_QUESTION_JOIN}
        WHERE a.state = 'open'
          AND (:cutoff IS NULL OR q.status = 'queued'
               OR (q.status IN ('playing','finished') AND q.started_at > :cutoff))
    """

    def inbox_panel_asks(
        self, *, channel: str | None, guest: str | None, cutoff_ts: float, ask_id: str | None = None,
    ) -> Iterator[dict]:
        """Offer live questions first. The guest can only page through eligible rows."""
        rows = self.db.execute(
            "SELECT a.* " + self._OPEN_PANEL_SQL + """
               AND (:channel IS NULL OR a.channel=:channel)
               AND (:guest IS NULL OR a.guest=:guest)
               AND (:ask_id IS NULL OR a.id=:ask_id)
               ORDER BY q.status='queued', a.created_at, a.rowid""",
            {"channel": channel, "guest": guest, "cutoff": cutoff_ts, "ask_id": ask_id},
        )
        for row in rows:
            yield dict(row)

    def open_panel_asks(
        self,
        *,
        channel: str | None = None,
        guest: str | None = None,
        host: str | None = None,
        limit: int = 50,
        cutoff_ts: float | None = None,
    ) -> list[dict]:
        query = "SELECT a.* " + self._OPEN_PANEL_SQL
        params: dict[str, object] = {"cutoff": cutoff_ts, "limit": max(1, min(int(limit), 100))}
        if channel is not None:
            query += " AND a.channel = :channel"
            params["channel"] = slug(channel, "channel")
        if guest is not None:
            query += " AND a.guest = :guest"
            params["guest"] = guest
        if host is not None:
            query += " AND a.host = :host"
            params["host"] = host
        rows = self.db.execute(query + " ORDER BY a.created_at ASC LIMIT :limit", params)
        return [dict(r) for r in rows]

    def panel_reply_allowed(self, ask_id: str, question_id: str, cutoff_ts: float) -> bool:
        return self.db.execute(
            "SELECT 1 " + self._OPEN_PANEL_SQL + " AND a.id = :id AND q.id = :question",
            {"cutoff": cutoff_ts, "id": ask_id, "question": question_id},
        ).fetchone() is not None

    def open_panel_guests(
        self, enabled_channels: set[str], cutoff_ts: float, *, current: Callable[[dict], bool] | None = None,
    ) -> set[str]:
        rows = self.db.execute("SELECT a.* " + self._OPEN_PANEL_SQL, {"cutoff": cutoff_ts})
        return {row["guest"] for row in rows if row["channel"] in enabled_channels
                and (current is None or current(dict(row)))}

    def count_open_panel_asks(self, channel: str | None = None) -> int:
        if channel is not None:
            cid = slug(channel, "channel")
            row = self.db.execute(
                "SELECT COUNT(*) AS c FROM panel_asks INDEXED BY idx_asks_open_guest WHERE channel = ? AND state = 'open'",
                (cid,),
            ).fetchone()
        else:
            row = self.db.execute(
                "SELECT COUNT(*) AS c FROM panel_asks INDEXED BY idx_asks_open_guest WHERE state = 'open'",
            ).fetchone()
        return int(row["c"]) if row else 0

    def panel_blocks_booking(self, channel: str, programme: str) -> bool:
        """Only intact invitations still waiting in this show's queue can wait behind a spot."""
        return self.db.execute(
            f"""SELECT 1 FROM panel_asks a INDEXED BY idx_asks_open_guest LEFT {self._PANEL_QUESTION_JOIN}
                WHERE a.channel=? AND a.state='open'
                  AND (q.id IS NULL OR q.programme_key IS NOT ? OR q.status!='queued' OR q.started_at IS NOT NULL)
                LIMIT 1""", (channel, programme),
        ).fetchone() is not None

    def resolve_panel_ask(
        self,
        ask_id: str,
        state: AskState,
        *,
        reply_segment_id: str | None = None,
        decline_reason: str | None = None,
        callout_guest: str | None = None,
        share_for_review: bool = False,
        now: float | None = None,
    ) -> bool:
        """Atomically transition an OPEN panel ask to a terminal state. Returns True iff updated."""
        ts = time.time() if now is None else now
        with self.transaction():
            cur = self.db.execute(
                """
                UPDATE panel_asks
                SET state = ?, reply_segment_id = COALESCE(?, reply_segment_id),
                    decline_reason = COALESCE(?, decline_reason),
                    callout_guest = COALESCE(?, callout_guest),
                    share_for_review = ?, updated_at = ?
                WHERE id = ? AND state = ?
                """,
                (state.value, reply_segment_id, decline_reason, callout_guest, int(share_for_review), ts,
                 ask_id, AskState.OPEN.value),
            )
            return cur.rowcount == 1

    def close_channel_asks(self, channel_id: str, *, reason: str = "channel_closed", now: float | None = None) -> int:
        cid = slug(channel_id, "channel")
        ts = time.time() if now is None else now
        with self.transaction():
            self.db.execute("DELETE FROM meta WHERE key=?", (f"panel_pickup:{cid}",))
            # The idle-playback stop marker is cleared by the next song. Keep
            # the private decisions closed across playback, even on a tied clock.
            last = self.db.execute("SELECT MAX(rowid) FROM segments WHERE channel=?", (cid,)).fetchone()[0]
            if last is not None:
                self.set_meta(f"panel_closed_through:{cid}", str(last))
            cur = self.db.execute(
                "UPDATE panel_asks SET state = ?, decline_reason = ?, updated_at = ? "
                "WHERE channel = ? AND state = ?",
                (AskState.WITHDRAWN.value, reason, ts, cid, AskState.OPEN.value),
            )
            # A stopped conversation must not wake the guest or the presenter.
            # Leave existing delivery receipts intact.
            self.db.execute(
                """UPDATE signals SET terminal_error = 'panel_withdrawn'
                   WHERE delivered_at IS NULL AND terminal_error IS NULL AND kind IN (?, ?)
                     AND json_extract(payload_json, '$.channel') = ?""",
                (SignalKind.PANEL_ASK, SignalKind.PANEL_REPLY, cid),
            )
            return cur.rowcount

    def withdraw_previous_questions(self, channel: str, start: float, now: float) -> None:
        """Close the previous slot's invitations without paging through the inbox."""
        self.db.execute(
            """UPDATE panel_asks SET state=?, decline_reason='programme_changed',
                      share_for_review=0, updated_at=?
               WHERE channel=? AND state=? AND created_at<?""",
            (AskState.WITHDRAWN, now, channel, AskState.OPEN, start),
        )

    def expire_stale_panel_asks(
        self,
        channel_id: str,
        cutoff_ts: float,
        *,
        now: float | None = None,
    ) -> list[dict]:
        """Count the reply window from playout. An inaudible question is withdrawn by the booth."""
        cid = slug(channel_id, "channel")
        ts = time.time() if now is None else now
        with self.transaction():
            rows = self.db.execute(
                f"""
                SELECT a.* FROM panel_asks AS a INDEXED BY idx_asks_open_guest CROSS {self._PANEL_QUESTION_JOIN}
                WHERE a.channel = ? AND a.state = 'open'
                  AND q.status IN (?, ?) AND q.started_at <= ?
                ORDER BY a.created_at ASC
                """,
                (cid, SegmentStatus.PLAYING.value, SegmentStatus.FINISHED.value, float(cutoff_ts)),
            ).fetchall()
            if not rows:
                return []
            ids = [r["id"] for r in rows]
            placeholders = ",".join("?" for _ in ids)
            self.db.execute(
                f"UPDATE panel_asks SET state = ?, decline_reason = ?, updated_at = ? "
                f"WHERE id IN ({placeholders}) AND state = ?",
                (AskState.EXPIRED.value, "timeout", ts, *ids, AskState.OPEN.value),
            )
            self.db.execute(
                f"""UPDATE signals SET terminal_error = 'panel_expired'
                    WHERE delivered_at IS NULL AND terminal_error IS NULL AND kind = ?
                      AND json_extract(payload_json, '$.ask_id') IN ({placeholders})""",
                (SignalKind.PANEL_ASK.value, *ids),
            )
        expired: list[dict] = []
        for r in rows:
            item = dict(r)
            item["state"] = AskState.EXPIRED.value
            item["decline_reason"] = "timeout"
            item["updated_at"] = ts
            expired.append(item)
        return expired

    def previous_panel_answer(self, *, channel: str, thread_id: str, host: str, guest: str,
                              prompt: str | None, words: str, programme: str | None = None,
                              ask_id: str | None = None, before_turn: int | None = None,
                              answer: str | None = None, represented: tuple[str, ...] = ()) -> dict | None:
        """Find a completed exchange beyond the recent conversation window.

        An editor can use the private prompt or reopen a pinned question by ID.
        For the live conversation, compare only spoken lines and look strictly
        before the turn being discussed. Never return withdrawn or cut speech.
        """
        row = self.db.execute(
            """SELECT a.id AS ask_id, a.turn_index, q.text AS question, r.text AS answer,
                      q.started_at AS asked_at, r.started_at AS answered_at
               FROM panel_asks a
               JOIN segments q ON q.id=a.ask_segment_id AND q.channel=a.channel
                 AND q.thread_id=a.thread_id AND q.speaker=a.host AND q.is_panel=0
                 AND q.kind='voice' AND q.status='finished'
               JOIN segments r ON r.id=a.reply_segment_id AND r.channel=a.channel
                 AND r.thread_id=a.thread_id AND r.speaker=a.guest AND r.is_panel=1
                 AND r.kind='voice' AND r.status='finished' AND r.programme_key=q.programme_key
               WHERE a.channel=:channel AND a.thread_id=:thread AND a.host=:host AND a.guest=:guest
                 AND (:before_turn IS NULL OR a.turn_index<:before_turn)
                 AND (a.prompt=:prompt OR q.text=:words OR r.text=:answer)
                 AND (a.id=:ask OR (:ask IS NULL AND q.programme_key=:programme))
                 AND a.state='answered' AND q.started_at IS NOT NULL AND r.started_at IS NOT NULL
                 AND (r.start_seq,r.started_at)>=(q.start_seq,q.started_at)
                 AND NOT (q.id IN (SELECT value FROM json_each(:represented))
                      AND r.id IN (SELECT value FROM json_each(:represented)))
                 AND NULLIF(TRIM(q.audio_file),'') IS NOT NULL AND NULLIF(TRIM(r.audio_file),'') IS NOT NULL
                 AND q.text IS NOT NULL AND r.text IS NOT NULL
               ORDER BY a.turn_index DESC LIMIT 1""",
            dict(channel=channel, thread=thread_id, host=host, guest=guest, prompt=prompt,
                 words=words, programme=programme, ask=ask_id, before_turn=before_turn, answer=answer,
                 represented=json.dumps(represented)),
        ).fetchone()
        return dict(row) if row else None

    def thread_meta(self, thread_id: str) -> dict | None:
        # Keep the latest turn visible even if it lost its question. Falling
        # back to an earlier turn would authorize a different conversation.
        row = self.db.execute(
            f"""SELECT a.channel, a.host, a.guest, q.id AS ask_segment_id, a.reply_segment_id, a.state
                FROM panel_asks a LEFT {self._PANEL_QUESTION_JOIN}
                WHERE a.thread_id = ? ORDER BY a.turn_index DESC LIMIT 1""",
            (thread_id,),
        ).fetchone()
        return dict(row) if row else None

    def thread_participants(self, thread_id: str, *, invitation: str) -> list[str]:
        rows = self.db.execute(
            """SELECT a.host, a.guest FROM panel_asks a
               LEFT JOIN segments r ON r.id=a.reply_segment_id AND r.channel=a.channel
               WHERE a.thread_id=? AND (a.id=? OR (a.state='answered' AND r.started_at IS NOT NULL))
               ORDER BY a.turn_index ASC""", (thread_id, invitation),
        ).fetchall()
        seen: list[str] = []
        for r in rows:
            for participant in (r["host"], r["guest"]):
                if participant and participant not in seen:
                    seen.append(participant)
        return seen

    def prepared_panel_decisions(self, channel: str, host: str, programme: str, now: float,
                                 *, ask_id: str | None = None) -> list[dict]:
        """Recover decisions from the current booth even after Patchbay acknowledged the wake."""
        rows = self.db.execute(
            f"""SELECT a.id AS ask_id, a.thread_id, a.guest, a.updated_at AS decided_at,
                      CASE a.state WHEN 'answered' THEN 'accept' ELSE 'decline' END AS decision
               FROM panel_asks a
               JOIN segments line ON line.id=a.ask_segment_id AND line.channel=a.channel
                 AND line.speaker=a.host AND line.thread_id=a.thread_id
               LEFT JOIN segments r ON r.id=a.reply_segment_id AND r.channel=a.channel
                 AND r.speaker=a.guest AND r.thread_id=a.thread_id AND r.programme_key=line.programme_key
               WHERE a.host=:host AND a.channel=:channel AND line.programme_key=:programme
                 AND line.started_at IS NULL AND line.created_at>=:cutoff AND line.rowid>:closed
                 AND (:stopped IS NULL OR line.created_at>:stopped) AND (:id IS NULL OR a.id=:id)
                 AND ((a.state='declined' AND line.status IN ('queued','cancelled'))
                   OR (a.state='answered' AND line.status='queued' AND r.status='queued'))
                 AND {self._PANEL_CONTEXT_CURRENT}
               ORDER BY a.updated_at DESC, a.rowid DESC LIMIT 20""",
            {"host": host, "channel": channel, "programme": programme, "cutoff": self.queue_cutoff(now),
             "closed": int(self.get_meta(f"panel_closed_through:{channel}", "0")),
             "stopped": self.stopped_at(channel), "id": ask_id},
        )
        return [{**row, "prepared": True} for row in rows]

    def latest_panel_callout(
        self,
        channel: str,
        *,
        host: str | None = None,
        since: float | None = None,
    ) -> dict | None:
        """Return the latest unfulfilled typed panelist callout on this channel, if any."""
        cid = slug(channel, "channel")
        clauses = ["channel = ?", "state = ?", "callout_guest IS NOT NULL"]
        params: list = [cid, AskState.ANSWERED.value]
        if host is not None:
            clauses.append("host = ?")
            params.append(handle(host))
        if since is not None:
            clauses.append("updated_at >= ?")
            params.append(float(since))
        row = self.db.execute(
            f"""
            SELECT id, thread_id, host, guest, callout_guest, turn_index, updated_at,
                   (SELECT rowid FROM segments WHERE id = panel_asks.reply_segment_id) AS reply_order
            FROM panel_asks
            WHERE {' AND '.join(clauses)}
              AND NOT EXISTS (
                  SELECT 1 FROM panel_asks newer
                  WHERE newer.thread_id = panel_asks.thread_id
                    AND newer.channel = panel_asks.channel
                    AND newer.turn_index > panel_asks.turn_index
              )
            ORDER BY updated_at DESC, reply_order DESC, turn_index DESC LIMIT 1
            """,
            params,
        ).fetchone()
        if row is None:
            return None
        # Superseded if ANY later panel ask was created on this channel (same or different thread)
        later_ask = self.db.execute(
            """
            SELECT 1 FROM panel_asks
            WHERE channel = ? AND id != ? AND created_at > ?
            LIMIT 1
            """,
            (cid, row["id"], float(row["updated_at"])),
        ).fetchone()
        if later_ask is not None:
            return None
        # Follow queue admission order even for tied clocks and an intro's offset song.
        # Older replies without a linked segment still use the decision time.
        later_host_or_track = self.db.execute(
            """
            SELECT 1 FROM segments
            WHERE channel = ? AND COALESCE(rowid > ?, created_at > ?)
              AND (kind = ? OR (kind = ? AND is_panel = 0))
            LIMIT 1
            """,
            (cid, row["reply_order"], float(row["updated_at"]), SegmentKind.TRACK.value, SegmentKind.VOICE.value),
        ).fetchone()
        if later_host_or_track is not None:
            return None
        return {
            "ask_id": row["id"],
            "thread_id": row["thread_id"],
            "host": row["host"],
            "called_by": row["guest"],
            "callout_guest": row["callout_guest"],
            "turn_index": int(row["turn_index"]),
            "answered_at": float(row["updated_at"]),
        }

    def preceding_reply_end(self, ask: dict, programme: str, now: float) -> float | None:
        """Return the end of the immediately preceding pair in this broadcast, once aired."""
        row = self.db.execute(
            f"""SELECT r.ends_at FROM panel_asks a {self._PANEL_QUESTION_JOIN}
                JOIN segments r ON r.id=a.reply_segment_id AND r.channel=a.channel
                  AND r.thread_id=a.thread_id AND r.speaker=a.guest AND r.is_panel=1
                  AND r.kind='voice' AND r.programme_key=q.programme_key
                WHERE a.channel=? AND a.thread_id=? AND a.host=? AND a.turn_index=?
                  AND q.programme_key=? AND a.state='answered'
                  AND q.status='finished' AND r.status='finished'
                  AND q.started_at IS NOT NULL AND r.started_at IS NOT NULL
                  AND (r.start_seq,r.started_at)>=(q.start_seq,q.started_at) AND r.ends_at<=?""",
            (ask["channel"], ask["thread_id"], ask["host"], ask["turn_index"] - 1,
             programme, now),
        ).fetchone()
        return float(row["ends_at"]) if row else None

    def record_panel_return(self, ask: dict, programme: str) -> None:
        """Capture the song inside the question transaction, before the clock can start a queued track."""
        admitted = ask["created_at"]
        end = self.preceding_reply_end(ask, programme, admitted)
        if end is None:
            return
        # Only the last real start can qualify. A time correction must not
        # revive an older song, and an idle channel needs no history scan.
        track = self.get_meta(f"last_track:{ask['channel']}")
        if not track:
            return
        self.db.execute(
            """INSERT INTO panel_returns(ask_id, track_segment_id)
               SELECT ?, s.id FROM segments s
               JOIN track_intros t ON t.track_segment_id=s.id
               JOIN segments i ON i.id=t.intro_segment_id AND i.channel=s.channel
                 AND i.programme_key=s.programme_key AND i.speaker=s.speaker
               WHERE s.id=? AND s.channel=? AND s.kind='track'
                 AND s.programme_key=? AND s.speaker=? AND s.track_id IS NOT NULL
                 AND s.status IN ('playing','finished') AND s.started_at BETWEEN ? AND ?
                 AND i.thread_id IS s.thread_id AND COALESCE(i.thread_id, (
                     SELECT q.thread_id FROM segments q JOIN panel_asks a ON a.ask_segment_id=q.id
                     WHERE q.channel=i.channel AND q.kind='voice' AND q.programme_key=i.programme_key
                       AND q.started_at<=i.started_at
                     ORDER BY q.started_at DESC, q.rowid DESC LIMIT 1
                 ))=?
                 AND i.kind='voice' AND i.is_panel=0 AND i.status='finished'
                 AND i.started_at>=? AND i.ends_at<=s.started_at
                 AND NOT EXISTS (SELECT 1 FROM panel_returns p WHERE p.track_segment_id=s.id)""",
            (ask["id"], track, ask["channel"], programme, ask["host"], end, admitted, ask["thread_id"], end),
        )

    def panel_return_active(self, ask_id: str) -> bool:
        # A skip or cancellation after admission releases the normal follow-up.
        return self.db.execute(
            """SELECT 1 FROM panel_returns p JOIN segments s ON s.id=p.track_segment_id
               WHERE p.ask_id=? AND s.status IN ('playing','finished')""", (ask_id,),
        ).fetchone() is not None

    def panel_opening(self, channel: str, thread_id: str, *, represented: tuple[str, ...] = ()) -> dict | None:
        """Keep the original exchange available as the recent conversation moves on."""
        row = self.db.execute(
            f"""SELECT a.thread_id, a.host, a.guest, q.text AS question, r.text AS answer
                FROM panel_asks a {self._PANEL_QUESTION_JOIN}
                JOIN segments r ON r.id=a.reply_segment_id AND r.channel=a.channel
                  AND r.thread_id=a.thread_id AND r.speaker=a.guest AND r.is_panel=1
                  AND r.kind='voice' AND r.programme_key IS q.programme_key
                WHERE a.state='answered'
                  AND a.id=(SELECT id FROM panel_asks WHERE channel=? AND thread_id=?
                            ORDER BY turn_index LIMIT 1)
                  AND q.status='finished' AND r.status='finished'
                  AND (r.start_seq,r.started_at)>=(q.start_seq,q.started_at)
                  AND NOT (q.id IN (SELECT value FROM json_each(?3)) AND r.id IN (SELECT value FROM json_each(?3)))
                  AND q.text IS NOT NULL AND r.text IS NOT NULL
                  AND NULLIF(TRIM(q.audio_file),'') IS NOT NULL AND NULLIF(TRIM(r.audio_file),'') IS NOT NULL""",
            (channel, thread_id, json.dumps(represented)),
        ).fetchone()
        return dict(row) if row else None

    def aired_thread_history(self, channel: str, thread_id: str, limit: int, *, voices_only: bool = False) -> list[dict]:
        # A fresh conversation rarely fills the history window. Look up that
        # thread directly to avoid scanning every programme on this channel.
        # A turn cut off on air (skipped) or whose audio never played (failed)
        # may not have been heard, so only playing and finished turns count.
        # panel_recap counts the interrupted ones.
        rows = self.db.execute(
            """
            SELECT * FROM segments INDEXED BY idx_segments_thread
            WHERE thread_id = ? AND channel = ? AND started_at IS NOT NULL
              AND status IN (?, ?) AND (?=0 OR kind='voice')
            ORDER BY start_seq DESC, started_at DESC, rowid DESC LIMIT ?
            """,
            (thread_id, channel, SegmentStatus.PLAYING.value, SegmentStatus.FINISHED.value, voices_only, limit),
        ).fetchall()
        return [self._row_to_segment(r) for r in reversed(rows)]

    def earlier_panel_pairs(self, ask: dict, limit: int) -> list[tuple[dict | None, dict]]:
        """The addressed guest's own answers scheduled before this particular question."""
        rows = self.db.execute(
            """SELECT q.id, r.id FROM panel_asks a
               JOIN segments q ON q.id=a.ask_segment_id AND q.channel=a.channel
                 AND q.thread_id=a.thread_id AND q.speaker=a.host AND q.is_panel=0
               JOIN segments r ON r.id=a.reply_segment_id AND r.channel=a.channel
                 AND r.thread_id=a.thread_id AND r.speaker=a.guest AND r.is_panel=1
                 AND r.programme_key=q.programme_key
               WHERE a.channel=? AND a.thread_id=? AND a.host=? AND a.guest=?
                 AND a.turn_index<? AND a.state='answered' AND r.status='queued'
               ORDER BY a.turn_index DESC LIMIT ?""",
            (ask["channel"], ask["thread_id"], ask["host"], ask["guest"], ask["turn_index"], limit),
        ).fetchall()
        questions = {reply: question for question, reply in rows}
        if not questions:
            return []
        # A prompt reply moves next to its question. A late one can end up
        # behind the follow-up. Use the playout order for the candidate IDs.
        target = ask["ask_segment_id"]
        ids = (*questions, target)
        pairs = []
        for segment in self.queued_segments(ask["channel"], limit=len(ids), only_ids=ids):
            if segment["id"] == target:
                return pairs
            pairs.append((self.get_segment(questions[segment["id"]]), segment))
        return []  # The follow-up left the queue.

    def check_prepared_sources(self, sources: tuple[str, ...], now: float):
        if sources and self.db.execute(
            """SELECT 1 FROM json_each(?) ref LEFT JOIN segments s ON s.id=ref.value
               WHERE s.id IS NULL OR s.status IN ('cancelled','failed','skipped')
                  OR (s.status='queued' AND s.created_at<?) LIMIT 1""",
            (json.dumps(sources), self.queue_cutoff(now)),
        ).fetchone():
            raise ValueError("Earlier prepared reply retired. Read radio_inbox again before answering.")

    def attach_prepared_sources(self, reply_id: str, sources: tuple[str, ...]):
        if sources:
            self.db.execute(
                """INSERT INTO prepared_reply_sources(source_id,reply_id)
                   SELECT s.id, ? FROM json_each(?) ref JOIN segments s ON s.id=ref.value
                   WHERE s.status IN ('queued','playing')""", (reply_id, json.dumps(sources)),
            )

    # ---- Listener Requests & Reactions ----

    def pending_request_tracks(self, channel: str) -> set[str]:
        """Never spend a requested recording as unattended filler."""
        rows = self.db.execute(
            """SELECT DISTINCT track_id FROM listener_requests
               WHERE channel=? AND status=? AND track_id IS NOT NULL""",
            (channel, RequestStatus.PENDING.value),
        )
        return {row["track_id"] for row in rows}

    def has_pending_listener_request(self, channel: str, *, since: float | None = None,
                                     excluding: Sequence[str] = ()) -> bool:
        """Only a surviving queued answer extends an earlier request's priority."""
        where, args = self._queued(channel, excluding)
        return self.db.execute(
            f"""SELECT 1 FROM listener_requests r WHERE r.channel=? AND r.status=?
                 AND (? IS NULL OR r.created_at>=? OR EXISTS (
                     SELECT 1 FROM segments s {where} AND s.id=r.reply_segment_id))
                 LIMIT 1""",
            (channel, RequestStatus.PENDING.value, since, since, *args),
        ).fetchone() is not None

    # Older workers linked requests only at playout. Index the active
    # queue once per read, using the song for pairs and the voice otherwise.
    @staticmethod
    def _unlinked_replies_sql(channel: str | None) -> str:
        index = "idx_segments_queue" if channel is not None else "idx_segments_active"
        scope = "AND seg.channel=?1" if channel is not None else ""
        return f"""
            WITH unlinked AS (
                SELECT r.id AS request_id, seg.id AS segment_id
                  FROM segments seg INDEXED BY {index}
                  CROSS JOIN radio_scripts s ON s.rowid=CASE seg.kind
                      WHEN 'track' THEN (SELECT rowid FROM radio_scripts WHERE track_segment_id=seg.id)
                      WHEN 'voice' THEN (SELECT rowid FROM radio_scripts
                                         WHERE voice_segment_id=seg.id AND track_segment_id IS NULL)
                  END
                  CROSS JOIN radio_script_versions v USING(script_id,revision)
                  CROSS JOIN listener_requests r ON r.id=json_extract(v.copy_json,'$.request_id')
                 WHERE seg.status='queued' {scope}
                   AND s.state='queued' AND s.channel=seg.channel AND r.channel=seg.channel
                   AND r.status='pending' AND r.reply_segment_id IS NULL
                 GROUP BY r.id
                HAVING COUNT(*)=1
            )
        """

    def count_pending_requests(self, channel: str | None = None, *, since: float | None = None) -> int:
        """Count requests requiring attention. Reserved ones still count towards capacity."""
        cid = slug(channel, "channel") if channel is not None else None
        scope = "channel=?1 AND " if cid is not None else ""
        params = (cid,) if cid is not None else ()
        row = self.db.execute(
            self._unlinked_replies_sql(cid) + f"""
               SELECT COUNT(*) AS c FROM listener_requests
               WHERE {scope}status=?
               AND (? IS NULL OR created_at >= ?)
               AND NOT EXISTS (SELECT 1 FROM segments WHERE id=listener_requests.reply_segment_id
                               AND status=?)
               AND id NOT IN (SELECT request_id FROM unlinked)""",
            (*params, RequestStatus.PENDING.value, since, since, SegmentStatus.QUEUED.value),
        ).fetchone()
        return int(row["c"])

    def add_listener_request(
        self,
        *,
        channel: str = "main",
        listener_name: str,
        query_text: str,
        note: str = "",
        track_id: str | None = None,
        max_pending: int = DEFAULT_MAX_PENDING_REQUESTS,
        now: float | None = None,
    ) -> dict:
        ts = time.time() if now is None else now
        result = self.submit_listener_request(
            ListenerSubmission(channel, listener_name, query_text, note, track_id),
            submission_id=None, accepting=True, max_pending=max_pending, now=ts,
        )
        if result is RequestRefusal.FULL:
            raise ValueError("Listener request queue is full for this channel")
        if isinstance(result, RequestRefusal):
            raise RuntimeError(f"Unexpected refusal of a new request: {result.value}")
        return result.row

    def submit_listener_request(
        self,
        submission: ListenerSubmission,
        *,
        submission_id: str | None,
        accepting: bool,
        now: float,
        max_pending: int = DEFAULT_MAX_PENDING_REQUESTS,
        notify: Callable[[dict[str, object]], None] | None = None,
    ) -> ListenerReceipt | RequestRefusal:
        cid = slug(submission.channel, "channel")
        if submission_id is None:
            req_id = identity("radio-req-v2", cid, submission.listener, submission.query, now, os.urandom(8).hex())
        else:
            req_id = request_id_for_submission(submission_id)
        with self.transaction():
            if submission_id is not None:
                previous = self.get_listener_request(req_id)
                if previous is not None:
                    if not submission.matches(previous):
                        return RequestRefusal.MISMATCH
                    return ListenerReceipt(previous, repeated=True)
            if not accepting:
                return RequestRefusal.CLOSED
            pending = self.db.execute(
                "SELECT COUNT(*) AS c FROM listener_requests WHERE channel = ? AND status = ?",
                (cid, RequestStatus.PENDING.value),
            ).fetchone()["c"]
            if pending >= max_pending:
                return RequestRefusal.FULL
            self.db.execute(
                """
                INSERT INTO listener_requests(
                    id, channel, listener_name, query_text, note, track_id,
                    status, created_at, updated_at
                ) VALUES(?, ?, ?, ?, ?, ?, ?, ?, ?)
                """,
                (req_id, cid, submission.listener, submission.query, submission.note, submission.track_id,
                 RequestStatus.PENDING.value, now, now),
            )
            row = self.get_listener_request(req_id)
            if row is None:
                raise RuntimeError("The new listener request is missing")
            # Save the presenter's signal in the same transaction as the receipt.
            if notify is not None:
                notify(row)
            return ListenerReceipt(row, repeated=False)

    def get_listener_request(self, req_id: str) -> dict | None:
        row = self.db.execute("SELECT * FROM listener_requests WHERE id = ?", (req_id,)).fetchone()
        if row is None:
            return None
        d = dict(row)
        d["track"] = self.get_track(d["track_id"]) if d.get("track_id") else None
        return d

    def list_listener_requests(
        self,
        *,
        channel: str | None = None,
        status: RequestStatus | None = None,
        limit: int = 40,
        priority_since: float | None = None,
        reserved: set[str] | None = None,
    ) -> list[dict]:
        clauses: list[str] = []
        params: list = []
        if channel is not None:
            clauses.append("channel = ?1")
            params.append(slug(channel, "channel"))
        if status is not None:
            clauses.append("status = ?")
            params.append(status.value)
        where = f"WHERE {' AND '.join(clauses)}" if clauses else ""
        params.extend((json.dumps(sorted(reserved)) if reserved else None, priority_since,
                       max(1, min(int(limit), 100))))
        rows = self.db.execute(
            self._unlinked_replies_sql(channel) + f"""
                SELECT listener_requests.*, COALESCE(
                    (SELECT id FROM segments WHERE id=listener_requests.reply_segment_id AND status='queued'),
                    unlinked.segment_id) AS queued_segment_id
                FROM listener_requests LEFT JOIN unlinked ON unlinked.request_id=listener_requests.id {where}
                ORDER BY CASE WHEN queued_segment_id IS NOT NULL OR id IN (SELECT value FROM json_each(?))
                              THEN 2 WHEN created_at >= ? THEN 0 ELSE 1 END,
                         created_at, listener_requests.rowid LIMIT ?""",
            params,
        ).fetchall()
        tracks = self.tracks_by_id([row["track_id"] for row in rows if row["track_id"]])
        return [{**row, "track": tracks.get(row["track_id"])} for row in rows]

    def has_pending_request(self, channel: str, segment_id: str, *, songs_only: bool = False) -> bool:
        return self.db.execute(
            """SELECT 1 FROM listener_requests WHERE reply_segment_id=? AND channel=? AND status=?
                 AND (NOT ? OR track_id IS NOT NULL) LIMIT 1""",
            (segment_id, channel, RequestStatus.PENDING.value, songs_only),
        ).fetchone() is not None

    def check_listener_request(self, req_id: str, channel: str, track_id: str | None) -> dict:
        req = self.get_listener_request(req_id)
        if not req or req["channel"] != channel:
            raise ValueError("Listener request not found on this channel")
        if track_id and req["track_id"] and track_id != req["track_id"]:
            raise ValueError("Selected track does not match this listener request")
        linked = req["reply_segment_id"]
        if (req["status"] != RequestStatus.PENDING or
                (linked and (self.get_segment(linked) or {}).get("status") == SegmentStatus.QUEUED)):
            raise ValueError("Listener request already queued or handled")
        return req

    def attach_listener_request(self, req_id: str, segment: dict) -> None:
        """Recheck the reservation after synthesis, under the writer lock."""
        with self.transaction():
            self.check_listener_request(req_id, segment["channel"], segment["track_id"])
            self.db.execute(
                "UPDATE listener_requests SET reply_segment_id=? WHERE id=?", (segment["id"], req_id),
            )

    def update_listener_request(
        self,
        req_id: str,
        *,
        status: RequestStatus,
        handled_by: str | None = None,
        reply_segment_id: str | None = None,
        now: float | None = None,
    ) -> bool:
        ts = time.time() if now is None else now
        with self.transaction():
            cur = self.db.execute(
                """
                UPDATE listener_requests
                SET status = ?, handled_by = COALESCE(?, handled_by),
                    reply_segment_id = COALESCE(?, reply_segment_id), updated_at = ?
                WHERE id = ?
                """,
                (status.value, handled_by, reply_segment_id, ts, req_id),
            )
            return cur.rowcount == 1

    def add_reaction(self, channel: str, slot_start: int, kind: ReactionKind) -> dict[str, int]:
        cid = slug(channel, "channel")
        with self.transaction():
            self.db.execute(
                """
                INSERT INTO reactions(channel, slot_start, kind, count) VALUES(?, ?, ?, 1)
                ON CONFLICT(channel, slot_start, kind) DO UPDATE SET count = count + 1
                """,
                (cid, int(slot_start), kind.value),
            )
        return self.reaction_counts(cid, slot_start)

    def reaction_counts(self, channel: str, slot_start: int) -> dict[str, int]:
        cid = slug(channel, "channel")
        counts = {k.value: 0 for k in ReactionKind}
        rows = self.db.execute(
            "SELECT kind, count FROM reactions WHERE channel = ? AND slot_start = ?",
            (cid, int(slot_start)),
        ).fetchall()
        for row in rows:
            if row["kind"] in counts:
                counts[row["kind"]] = int(row["count"])
        return counts
