"""Versioned radio copy. Only accepted words enter the playout transaction."""

from __future__ import annotations

from dataclasses import dataclass
from enum import StrEnum
import json
import secrets
from typing import TYPE_CHECKING

from models import (
    PlaybackMode, RequestStatus, SignalKind, binding_id, identity, plain, spoken, token,
)
from patchbay_signal import event_id

if TYPE_CHECKING:
    from air import AirEngine


class Verdict(StrEnum):
    APPROVE = "approve"
    REVISE = "revise"


class State(StrEnum):
    REVIEW = "in_review"
    CHANGES = "changes_requested"
    QUEUED = "queued"
    CANCELLED = "cancelled"


@dataclass(frozen=True)
class Approval:
    script_id: str
    revision: int
    reviewer: str
    event_id: str
    feedback: str | None


def _recording(track: dict | None) -> dict | None:
    if track is None:
        return None
    return {key: track[key] for key in ("id", "source", "artist", "title", "seconds")}


class ScriptDesk:
    """Use the air store for drafts, decisions, segment references and Patchbay outbox."""

    def __init__(self, air: AirEngine, installation: str):
        self.air = air
        self.store = air.store
        self.installation = installation

    @property
    def db(self):
        return self.store.db

    def _programme(self, channel: str, host: str, now: float) -> tuple[str, dict]:
        station = self.air.config.station
        ch = station.channel(channel)
        self.air._check_host_authority(station, ch, host, now)
        if self.air.wired_outputs and not {"script_review", binding_id("script", host)} <= self.air.wired_outputs:
            raise ValueError("Install the script review and return outputs before submitting copy")
        show, start, end = ch.current_show(now, station.tz())
        if ch.shows and show is None:
            raise ValueError("The channel is outside its programme")
        actual, _, _, _ = self.air.effective_host(ch, now, station.tz())
        if actual is not None and actual != host:
            raise ValueError("The script belongs to a different host")
        context = show.to_public(start, end, station.credits) if show else {"title": ch.name}
        context["language"] = station.language
        return identity("radio-programme", channel, host, actual, context), context

    def _get(self, script_id: str) -> dict:
        row = self.db.execute(
            """SELECT s.*, v.copy_json, v.review_event_id
               FROM radio_scripts s JOIN radio_script_versions v USING(script_id, revision)
               WHERE s.script_id = ?""", (token(script_id),),
        ).fetchone()
        if row is None:
            raise ValueError("Unknown script")
        return dict(row)

    def _first(self, programme: str) -> str | None:
        row = self.db.execute(
            """SELECT script_id FROM radio_scripts WHERE programme = ? AND state IN (?, ?)
               ORDER BY rowid LIMIT 1""", (programme, State.REVIEW, State.CHANGES),
        ).fetchone()
        return row["script_id"] if row else None

    def _pending(self, script_id: str, revision: int, state: State, now: float) -> dict:
        row = self._get(script_id)
        if row["revision"] != revision or State(row["state"]) != state:
            raise ValueError("Stale script revision or decision. Read radio_scripts again.")
        current, _ = self._programme(row["channel"], row["author"], now)
        if current != row["programme"] or self._first(current) != script_id:
            raise ValueError("Review the first outstanding script of the current programme")
        return row

    def _signal(self, row: dict, kind: SignalKind, now: float):
        review = kind == SignalKind.SCRIPT_REVIEW
        binding = "script_review" if review else binding_id("script", row["author"])
        delivery = self.store.enqueue_signal(
            binding=binding, kind=kind,
            payload={k: row[k] for k in ("script_id", "revision", "channel")},
            dedup_key=f"{row['script_id']}:{row['revision']}", now=now,
        )

        if review:
            # Predict the signed event before the HTTP response can race a Keeper wake.
            # An event ID by itself grants nothing. The host verifies the actual recipient.
            self.db.execute(
                "UPDATE radio_script_versions SET review_event_id=? WHERE script_id=? AND revision=?",
                (event_id(self.installation, binding, delivery), row["script_id"], row["revision"]),
            )

    def _wake_next(self, programme: str, now: float):
        first = self._first(programme)
        if first:
            self._signal(self._get(first), SignalKind.SCRIPT_REVIEW, now)

    def _summary(self, row: dict) -> dict:
        out = {key: row[key] for key in (
            "script_id", "revision", "author", "channel", "state",
            "voice_segment_id", "track_segment_id",
        )}
        out["next_for_review"] = (
            State(row["state"]) == State.REVIEW and self._first(row["programme"]) == row["script_id"]
        )
        for name in ("voice", "track"):
            sid = row[f"{name}_segment_id"]
            if sid:
                seg = self.store.get_segment(sid)
                out[f"{name}_status"] = seg["status"]
        return out

    def list(self, actor: str | None, *, script_id: str | None, channel: str | None,
             before_revision: int | None = None, include_closed: bool = False,
             before: str | None = None, grant: str | None = None) -> dict:
        station = self.air.config.station
        if channel is not None:
            station.channel(channel)
        if grant:
            authorized = self.db.execute(
                """SELECT s.script_id FROM radio_script_versions v
                   JOIN radio_scripts s USING(script_id, revision) WHERE v.review_event_id=?""", (grant,),
            ).fetchone()
            if not authorized or (script_id is not None and script_id != authorized["script_id"]):
                raise ValueError("The delivery does not identify a current script revision")
            script_id = authorized["script_id"]
        if script_id is not None:
            if before is not None or include_closed:
                raise ValueError("Use before and include_closed only for the list")
            row = self._get(script_id)
            if channel is not None and channel != row["channel"]:
                raise ValueError("Script belongs to another channel")
            if actor not in (None, row["author"]) and not grant:
                raise ValueError("Only the author, assigned editor and operator may read this script")
            # Bound each response to fit the Lane reply frame, retaining every version.
            versions = self.db.execute(
                """SELECT revision, copy_json, submitted_at, reviewer, decision, feedback, suggestion, reviewed_at
                   FROM radio_script_versions WHERE script_id = ? AND revision < ?
                   ORDER BY revision DESC LIMIT 12""",
                (script_id, before_revision if before_revision is not None else row["revision"] + 1),
            ).fetchall()
            history = []
            for version in versions:
                item = dict(version)
                item["copy"] = json.loads(item.pop("copy_json"))
                history.append(item)
            return {**self._summary(row), "programme": json.loads(row["context_json"]),
                    "history": history, "untrusted_content": True}
        if before_revision is not None:
            raise ValueError("before_revision requires script_id")
        if before is not None and not include_closed:
            raise ValueError("before requires include_closed")
        rows = self.db.execute(
            """SELECT * FROM radio_scripts
               WHERE (? OR state IN (?, ?)) AND (? IS NULL OR channel = ?)
                 AND (? IS NULL OR author = ?)
                 AND (? IS NULL OR rowid < (SELECT rowid FROM radio_scripts WHERE script_id = ?))
               ORDER BY CASE WHEN ? THEN -rowid ELSE rowid END""",
            (include_closed, State.REVIEW, State.CHANGES, channel, channel, actor, actor,
             before, before, include_closed),
        )
        items = []
        for row in rows:
            if not include_closed:
                try:
                    key, _ = self._programme(row["channel"], row["author"], self.air.clock())
                except ValueError:
                    continue
                if key != row["programme"]:
                    continue
            items.append(self._summary(row))
            if len(items) == 50:
                break
        return {"scripts": items, "count": len(items),
                "next_before": items[-1]["script_id"] if include_closed and len(items) == 50 else None}

    def reserved_tracks(self, channel: str, now: float) -> set[str]:
        pending = self.db.execute(
            """SELECT s.author, s.programme, v.copy_json FROM radio_scripts s
               JOIN radio_script_versions v USING(script_id,revision)
               WHERE s.channel=? AND s.state IN (?,?)""", (channel, State.REVIEW, State.CHANGES),
        )
        result = set()
        for row in pending:
            try:
                current, _ = self._programme(channel, row["author"], now)
            except ValueError:
                continue
            if row["programme"] == current:
                track = json.loads(row["copy_json"])["track_id"]
                if track:
                    result.add(track)
        return result

    def submit(self, author: str | None, channel: str, copy: dict, track: dict | None, now: float) -> dict:
        if author is None:
            raise ValueError("Scripted speech requires a Keeper host")
        programme, context = self._programme(channel, author, now)
        script_id = secrets.token_hex(32)
        with self.store.transaction():
            self.db.execute(
                """INSERT INTO radio_scripts(script_id, channel, author, programme, context_json,
                   revision, state) VALUES(?, ?, ?, ?, ?, 1, ?)""",
                (script_id, channel, author, programme, json.dumps(context), State.REVIEW),
            )
            self._version(script_id, 1, {**copy, "recording": _recording(track)}, now)
            row = self._get(script_id)
            if self._first(programme) == script_id:
                self._signal(row, SignalKind.SCRIPT_REVIEW, now)
            return self._summary(row)

    def _version(self, script_id: str, revision: int, copy: dict, now: float):
        self.db.execute(
            """INSERT INTO radio_script_versions(script_id, revision, copy_json, submitted_at)
               VALUES(?, ?, ?, ?)""", (script_id, revision, json.dumps(copy, ensure_ascii=False), now),
        )

    def revise(self, actor: str | None, script_id: str, revision: int, text: str, consent: bool,
               listen_for: str | None) -> dict:
        if consent is not True:
            raise ValueError("Consent is required for the revised wording")
        now = float(self.air.clock())
        with self.store.transaction():
            row = self._pending(script_id, revision, State.CHANGES, now)
            if actor != row["author"]:
                raise ValueError("Only the author may revise a script")
            copy = json.loads(row["copy_json"])
            words = spoken(text)
            if "{song}" in words:
                raise ValueError("Write out the spoken artist and title in the revision")
            cue = spoken(listen_for, 180) if listen_for is not None else copy["listen_for"]
            if cue is not None and not copy["track_id"]:
                raise ValueError("listen_for requires a track")
            if (words, cue) == (copy["text"], copy["listen_for"]):
                raise ValueError("Submit changed wording for the revision")
            self._version(script_id, revision + 1, {**copy, "text": words, "listen_for": cue}, now)
            self.db.execute("UPDATE radio_scripts SET state=?, revision=? WHERE script_id=?",
                            (State.REVIEW, revision + 1, script_id))
            updated = self._get(script_id)
            self._signal(updated, SignalKind.SCRIPT_REVIEW, now)
            return self._summary(updated)

    def cancel(self, actor: str | None, script_id: str, revision: int) -> dict:
        with self.store.transaction():
            row = self._get(script_id)
            if actor not in (None, row["author"]):
                raise ValueError("Only the author or operator may cancel a script")
            if row["revision"] != revision or State(row["state"]) not in (State.REVIEW, State.CHANGES):
                raise ValueError("Script already closed or revision changed")
            was_first = self._first(row["programme"]) == script_id
            self.db.execute("UPDATE radio_scripts SET state=? WHERE script_id=?", (State.CANCELLED, script_id))
            if was_first:
                self._wake_next(row["programme"], float(self.air.clock()))
            return self._summary(self._get(script_id))

    def cancel_channel(self, channel: str):
        self.db.execute(
            "UPDATE radio_scripts SET state=? WHERE channel=? AND state IN (?, ?)",
            (State.CANCELLED, channel, State.REVIEW, State.CHANGES),
        )

    async def review(self, actor: str | None, script_id: str, revision: int, verdict: Verdict,
                     feedback: str | None, suggestion: str | None, grant: str | None, mark_effect) -> dict:
        now = float(self.air.clock())
        with self.store.transaction():
            row = self._pending(script_id, revision, State.REVIEW, now)
            if not actor or actor == row["author"] or not grant or grant != row["review_event_id"]:
                raise ValueError("Only an independent Patchbay recipient for this revision can review it")
            note = plain(feedback, 600) if feedback is not None else None
            if verdict == Verdict.REVISE:
                if not note:
                    raise ValueError("Give the host a specific reason for the rewrite")
                example = spoken(suggestion) if suggestion is not None else None
                self.db.execute(
                    """UPDATE radio_script_versions SET reviewer=?, decision=?, feedback=?, suggestion=?, reviewed_at=?
                       WHERE script_id=? AND revision=?""", (actor, verdict, note, example, now, script_id, revision),
                )
                self.db.execute("UPDATE radio_scripts SET state=? WHERE script_id=?", (State.CHANGES, script_id))
                self._signal(row, SignalKind.SCRIPT_CHANGES, now)
                result = self._summary(self._get(script_id))
            elif suggestion is not None:
                raise ValueError("Suggested wording requires a revision and fresh host consent")
        if verdict == Verdict.REVISE:
            mark_effect()
            return result

        # Synthesis happens outside SQLite. Re-check the exact version and programme
        # inside the playout transaction, including any concurrent cancellation.
        copy = json.loads(row["copy_json"])
        recording = copy.pop("recording")
        if self.store.mode() != PlaybackMode.LIVE or self._track(copy) != recording:
            raise ValueError("Cannot queue this recording or programme. Check radio_scripts.")
        await self.air.speak(
            actor=row["author"], channel=row["channel"], consent=True, **copy,
            approval=Approval(script_id, revision, actor, grant, note), mark_effect=mark_effect,
        )
        return self._summary(self._get(script_id))

    def _track(self, copy: dict) -> dict | None:
        track_id = copy["track_id"]
        return _recording(self.store.get_track(track_id)) if track_id else None

    def commit(self, approval: Approval, voice: dict, track: dict | None, now: float):
        row = self._pending(approval.script_id, approval.revision, State.REVIEW, now)
        copy = json.loads(row["copy_json"])
        if (self.store.mode() != PlaybackMode.LIVE or approval.event_id != row["review_event_id"]
                or approval.reviewer == row["author"]
                or voice["speaker"] != row["author"] or voice["channel"] != row["channel"]
                or voice["text"] != copy["text"] or _recording(track["track"] if track else None) != copy["recording"]
                or (track["text"] if track else None) != copy["listen_for"]):
            raise ValueError("The programme, recording or approved copy changed")
        if copy["request_id"]:
            request = self.store.get_listener_request(copy["request_id"])
            if not request or request["status"] != RequestStatus.PENDING:
                raise ValueError("The listener request has already been handled")
        self.db.execute(
            """UPDATE radio_script_versions SET reviewer=?, decision=?, feedback=?, reviewed_at=?
               WHERE script_id=? AND revision=?""",
            (approval.reviewer, Verdict.APPROVE, approval.feedback, now, approval.script_id, approval.revision),
        )
        self.db.execute(
            "UPDATE radio_scripts SET state=?, voice_segment_id=?, track_segment_id=? WHERE script_id=?",
            (State.QUEUED, voice["id"], track["id"] if track else None, approval.script_id),
        )
        self._signal(row, SignalKind.SCRIPT_QUEUED, now)
        self._wake_next(row["programme"], now)
