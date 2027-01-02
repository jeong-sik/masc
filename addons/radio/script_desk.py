"""Versioned radio copy. Only accepted words enter the playout transaction."""

from __future__ import annotations

import asyncio
from contextlib import nullcontext
from dataclasses import dataclass
from datetime import date, datetime
from enum import StrEnum
import json
import logging
import math
from pathlib import Path
import secrets
import sqlite3
import subprocess
from collections.abc import Sequence
from typing import TYPE_CHECKING, Callable, Literal
from urllib.parse import urlsplit

import airplay
import reserve_desk
from inputs import (
    PERMANENT_RETAKE_REFUSAL_CODES,
    NoAirtime,
    PermanentRefusal,
    PermanentRefusalCode,
    Refusal,
    RetryableRefusal,
    SpeechUnavailable,
    fields,
)
from models import (
    AIR_TICK_SECONDS, LIVE_QUEUE, PRIVATE_NOTE_MAX, AskState, Delivery, NewsroomKind, NewsroomStatus, PanelQueue,
    PlaybackMode, PresenterReview, QueueRemoval, ReplyDecision, RequestStatus, SegmentKind, SegmentStatus, SignalKind,
    binding_id, identity, plain, spoken, token,
)
from news_wire import active_sources, publication_check, selected_article
from panel_mix import Backchannel
from patchbay_signal import event_id
from shift_log import (aired_dialogue, earlier_wording, on_air_today, recent_host_lines, recent_invitations, review_line,
                       set_aside_recording)
from song_rotation import expand, used_in_rotation
from store import UnreadReview
from store_segments import QUEUE_SONGS

if TYPE_CHECKING:
    from sqlite3 import Row
    from air import AirEngine
    from air_playback import _Booth
    from models import ChannelConfig, StationConfig

LOG = logging.getLogger("radio.scripts")

# This query is also embedded in Radio_store. Both recorders must observe
# the same evidence before starting a voice and again at queue admission.
_RECORDING_APPROVAL = Path(__file__).with_name("recording-approval.sql").read_text(encoding="utf-8")

# A planning estimate until a recording exists. Speakers and delivery
# rates vary. Only a measured duration can settle an actual cut.
SLOWEST_SPEECH_CHARS_PER_SECOND = 5.5
SPEECH_PADDING_SECONDS = 2.0
MAX_SPEECH_RETRY_SECONDS = 600

# A rewrite has no segment yet. An approved song stays reserved until its
# queue entry starts. Look up both from live work in a growing archive.
_SONG_SCRIPT_IDS = """
    SELECT rowid FROM radio_scripts INDEXED BY idx_radio_scripts_pending
    WHERE channel=?1 AND state IN (?2,?3)
    UNION
    SELECT s.rowid FROM segments seg INDEXED BY idx_segments_queue
    CROSS JOIN radio_scripts s INDEXED BY idx_radio_scripts_track ON s.track_segment_id=seg.id
    WHERE seg.channel=?1 AND seg.status=?4
"""

MUSIC_BREAK_GUIDANCE = (
    "When show.review_music_breaks is on, a song you choose needs delivery=scripted with a private break_note. "
    "For a listener's song, send its request_id to use delivery=ad_lib or scripted without a break_note. "
    "If the request has only a title or link, check the version with radio_search first. "
    "Curator offers still need review."
)

AUTHORED_GUIDANCE = (
    "A Keeper's list shows only scripts they wrote. Its count excludes assigned reviews. "
    "For a radio_script_review, call radio_scripts with the full webhook_event_id "
    "from the script_review output in Work Events."
)


class Verdict(StrEnum):
    APPROVE = "approve"
    REVISE = "revise"
    RESELECT = "reselect"


class RecordingStatus(StrEnum):
    INVITATION = "invitation"
    PATCH = "patch"
    PENDING = "pending"
    INVALID = "invalid"
    NOT_APPROVED = "not_approved"


class State(StrEnum):
    REVIEW = "in_review"
    CHANGES = "changes_requested"
    QUEUED = "queued"
    CANCELLED = "cancelled"


class DeliveryState(StrEnum):
    PENDING = "pending"
    RETAINED = "retained"
    FAILED = "failed"
    WITHDRAWN = "withdrawn"


@dataclass(frozen=True, slots=True)
class _CancelScript:
    reason: str
    # Cancelling a script pair directly leaves any host invitation for reconciliation.
    removal = QueueRemoval.KEEP_INVITATION


@dataclass(frozen=True, slots=True)
class _CancelSegments:
    ids: tuple[str, ...]
    # An unowned item goes through finish_segment(CANCELLED).
    removal = QueueRemoval.WITHDRAW_INVITATION


@dataclass(frozen=True, slots=True, repr=False)
class _ReviewedVersion:
    """The copy and the decision in the same database read as its grant."""
    author: str
    channel: str
    programme: str
    copy_json: str
    submitted_at: float
    review_ask_id: str | None
    suggestion: str | None
    reviewed_at: float


@dataclass(frozen=True)
class Approval:
    script_id: str
    revision: int
    reviewer: str
    event_id: str | None
    feedback: str | None
    patch_request: str | None = None
    version: _ReviewedVersion | None = None

    @classmethod
    def saved(cls, decision: Row) -> Approval | None:
        if decision["status"] not in (RecordingStatus.INVITATION, RecordingStatus.PATCH):
            return None
        version = _ReviewedVersion(
            decision["author"], decision["channel"], decision["programme"], decision["copy_json"],
            decision["submitted_at"], decision["review_ask_id"], decision["suggestion"], decision["reviewed_at"],
        )
        return cls(decision["script_id"], decision["revision"], decision["reviewer"], decision["review_event_id"],
                   decision["feedback"], decision["request_id"], version)


@dataclass(slots=True)
class _Retake:
    """The next attempt at an approved copy that has no audio."""
    due: float = 0.0
    failed: int = 0
    refusal: str | None = None


def _recording(track: dict | None) -> dict | None:
    if track is None:
        return None
    return {key: track[key] for key in ("id", "source", "artist", "title", "seconds")}


# What the playout takes from a presenter's stored copy.
AIRED_COPY = ("text", "track_id", "listen_for", "ask_guest", "question", "thread_id", "request_id",
              "allow_station_music")
# The rest of a stored copy. A waiting draft with any other field was written by
# another release, and nobody here can tell what its reviewer has to check.
STORED_COPY = frozenset(AIRED_COPY) | {
    "recording", "break_note", "self_review", "panel_report", "script_sources", "excerpt_id", "music_offer",
    "previous_segment_id", "repeat_of_ask_id", "panel_reply_id", "panel_reply", "newsroom",
}


def _cited(copy: dict) -> bool:
    news = copy.get("newsroom")
    return "panel_report" in copy or "script_sources" in copy or bool(news and news.get("edition"))


def _submitted_copy(version: dict) -> dict:
    # A later answer can finish while the editor still has this draft.
    submitted = version.copy()
    submitted.pop("repeat_of_ask_id", None)
    # A retry with a different private observation must not queue another take.
    submitted.pop("self_review", None)
    submitted.pop("break_note", None)
    # Compare the spoken proposal first, then check its private sources for a conflict.
    submitted.pop("script_sources", None)
    # Attribution can change without changing what the author submitted.
    submitted.pop("music_offer", None)
    # Older versions omitted false. Normalize only for retry comparison.
    submitted.setdefault("allow_station_music", False)
    return submitted


def _without_track(copy: dict) -> dict:
    # Recording rights, screen cues and music-break reasoning stay on the
    # previous version. The thread and any invitation still belong to the host.
    story = {**copy, "track_id": None, "recording": None, "listen_for": None}
    story.pop("break_note", None)
    story.pop("music_offer", None)
    story.pop("allow_station_music", None)
    story.pop("same_recording", None)
    return story


def checked_reference(value: dict, today: date, stamp_key: Literal["published_on", "checked_on"]) -> dict:
    """A citation for the editor, or the source read by the patch review desk."""
    row = fields(value, ("publisher", stamp_key, "url", "fact"))
    stamp = plain(row[stamp_key], 10)
    day = date.fromisoformat(stamp)
    if day.isoformat() != stamp or day > today:
        raise ValueError(f"Use {stamp_key} through today in YYYY-MM-DD station time")
    url = plain(row["url"], 400)
    link = urlsplit(url)
    if (link.scheme != "https" or not link.hostname or link.username is not None or link.port == 0
            or any(c.isspace() or c in '<>\\' for c in url)):
        raise ValueError("Use the public HTTPS address of the original report")
    return {"publisher": plain(row["publisher"], 80), stamp_key: stamp,
            "url": url, "fact": plain(row["fact"], 240)}


class ScriptDesk:
    """Use the air store for drafts, decisions, segment references and Patchbay outbox."""

    def __init__(self, air: AirEngine, installation: str, *, presenter_review: PresenterReview = PresenterReview.INVITATION):
        self.air = air
        self.store = air.store
        self.installation = installation
        self.presenter_review = presenter_review
        # Copies approved while no engine spoke, by channel, and the attempts under way.
        self._retakes: dict[str, dict[tuple[str, int], _Retake]] = {}
        self.recordings: dict[tuple[str, int], asyncio.Task[None]] = {}

    @property
    def db(self):
        return self.store.db

    def has_review_outputs(self, host: str) -> bool:
        return {"script_review", binding_id("script", host)} <= self.air.wired_outputs

    def _programme(self, channel: str, host: str, now: float, newsroom: bool = False) -> tuple[str, dict]:
        station = self.air.config.station
        ch = station.channel(channel)
        via_desk = newsroom and station.is_newsroom(host)
        if not ch.enabled:
            raise ValueError("The channel is disabled")
        if not via_desk:
            self.air._check_host_authority(station, ch, host, now)
        if self.air.wired_outputs and not self.has_review_outputs(host):
            raise ValueError("Install the script review and return outputs before submitting copy")
        show, start, end = ch.current_show(now, station.tz())
        if ch.shows and show is None:
            raise ValueError("The channel is outside its programme")
        actual, shift, _, _ = self.air.effective_host(ch, now, station.tz())
        if not via_desk and actual is not None and actual != host:
            raise ValueError("The script belongs to a different host")
        context = show.to_public(start, end, station.credits) if show else {"title": ch.name}
        if show and show.review_panel_sources:
            # A policy change while a draft is pending requires a new review.
            context["review_panel_sources"] = True
        context["language"] = station.language
        programme = identity("radio-programme", channel, actual, context)
        if shift and shift["programme_booking_id"]:
            programme = identity(programme, shift["programme_booking_id"])
        return programme, context

    def _get(self, script_id: str) -> dict:
        row = self.db.execute(
            """SELECT s.*, v.copy_json, v.review_event_id, v.review_ask_id, v.submitted_at,
                      v.reviewed_at, v.reviewer, v.decision, v.feedback
               FROM radio_scripts s JOIN radio_script_versions v USING(script_id, revision)
               WHERE s.script_id = ?""", (token(script_id),),
        ).fetchone()
        if row is None:
            raise ValueError("Unknown script")
        return dict(row)

    @staticmethod
    def _awaiting_recording(row: dict | Row) -> bool:
        """The editor has decided. Only the audio is missing."""
        return row["state"] == State.REVIEW and row["decision"] == Verdict.APPROVE

    def _patch_request(self, row: dict | Row) -> Row | None:
        """A submitted round can be waiting for the station to prepare its question."""
        return self.db.execute(
            """SELECT round, requested_at, request_id, asked_at, outcome, settled_at
               FROM radio_script_patch_rounds WHERE script_id=? AND revision=?
               ORDER BY round DESC LIMIT 1""", (row["script_id"], row["revision"]),
        ).fetchone()

    def _in_line(self, rows: list[Row]) -> list[Row]:
        """A listener's song goes before the presenter's own pick, unless that pick already has its turn.

        An editor has it, or it is approved and its recording is due.
        """
        if len(rows) < 2:
            return rows
        songs = {row["script_id"]: row for row in self.db.execute(
            f"""{QUEUE_SONGS}
                SELECT script_id, requested, yields FROM script_songs
                WHERE script_id IN (SELECT value FROM json_each(?))""",
            (json.dumps([row["script_id"] for row in rows]),),
        )}
        requests = {row["programme"] for row in rows if songs[row["script_id"]]["requested"]}

        def gives_way(row: Row) -> bool:
            has_its_turn = row["state"] == State.REVIEW and (row["review_event_id"] or row["decision"])
            return bool(songs[row["script_id"]]["yields"] and row["programme"] in requests and not has_its_turn)

        return sorted(rows, key=gives_way)

    def _recording_approval(self, row: dict | Row) -> Row:
        decision = self.db.execute(_RECORDING_APPROVAL, (row["script_id"], row["revision"])).fetchone()
        if decision is None:
            raise ValueError("The script revision changed during recording")
        return decision

    def _first(self, programme: str, *, editor: bool = False) -> str | None:
        """Recordings take their turn in this order. The editor has a separate line."""
        rows = self.db.execute(
            """SELECT s.script_id, s.programme, s.state, v.decision, v.review_event_id,
                      EXISTS (SELECT 1 FROM radio_script_patch_rounds p
                              WHERE p.script_id=s.script_id AND p.revision=s.revision) AS with_patch
               FROM radio_scripts s JOIN radio_script_versions v USING(script_id, revision)
               WHERE s.programme=? AND (s.state=? OR (s.state=? AND v.decision IS NOT NULL))
               ORDER BY s.rowid""", (programme, State.REVIEW, State.CHANGES),
        ).fetchall()
        return next((row["script_id"] for row in self._in_line(rows) if not (editor and row["with_patch"])), None)

    def _pending(self, script_id: str, revision: int, state: State, now: float,
                 *, admitted_voice: str | None = None, recording: bool = False) -> dict:
        row = self._get(script_id)
        if row["revision"] != revision or State(row["state"]) != state:
            raise ValueError("Stale script revision or decision. Read radio_scripts again.")
        copy = json.loads(row["copy_json"])
        # A patch can return the later of two drafts to its author first. A presenter can
        # also rewrite their own pick while a listener's song is ahead of it.
        returned = state == State.CHANGES and (
            self._patch_request(row) is not None or ("newsroom" not in copy and "panel_reply" not in copy))
        if (self._stale_reason(row, copy, now, admitted_voice=admitted_voice)
                or (not returned and self._first(row["programme"], editor=not recording) != script_id)):
            raise ValueError("Review the first outstanding script of the current programme")
        return row

    def _host_copies(self, channel: str, *, programme: str | None = None, host: str | None = None):
        """Read outstanding host drafts in order, including requested rewrites."""
        return self.db.execute(
            """SELECT s.*, v.copy_json, v.submitted_at, v.reviewed_at, v.decision, v.review_event_id FROM radio_scripts s
               JOIN radio_script_versions v USING(script_id, revision)
               WHERE s.channel=? AND s.state IN (?, ?) AND json_type(v.copy_json, '$.newsroom') IS NULL
                 AND json_type(v.copy_json, '$.panel_reply') IS NULL
                 AND (? IS NULL OR s.programme=?) AND (? IS NULL OR s.author=?)
               ORDER BY s.rowid""", (channel, State.REVIEW, State.CHANGES, programme, programme, host, host),
        )

    def _judged_host_copies(self, channel: str, *, programme: str | None = None, host: str | None = None) -> list[Row]:
        """Host drafts that hold a place. One that nobody could judge is back with its author."""
        return [row for row in self._host_copies(channel, programme=programme, host=host)
                if row["state"] != State.CHANGES or row["decision"] is not None]

    def _first_host_copy(self, channel: str, *, programme: str) -> Row | None:
        return next(iter(self._in_line(self._judged_host_copies(channel, programme=programme))), None)

    def can_offer_panel_return(self, ch: ChannelConfig, host: str, exchange: dict, now: float) -> bool:
        """The desk can take a presenter script responding to this finished answer."""
        if not self.air.wired_outputs:
            return False
        try:
            self._programme(ch.id, host, now)
        except ValueError:
            return False
        key = self.air._programme_key(ch, now)
        thread = exchange["thread_id"]
        return bool(key and self.store.panel_pickup_pending(ch.id, key)
                    and self.store.completed_panel_return(ch.id, exchange["ask_id"], thread, now)
                    and self.air.thread_current(thread, ch, now)
                    and not self.pending_host_script(ch.id, host, now)
                    and not self.next_song_reserved(ch.id))

    def pending_host_script(self, channel: str, host: str, now: float) -> dict | None:
        """Only the presenter's own current draft, separate from playable audio."""
        for row in self._host_copies(channel, host=host):
            if not self._stale_reason(row, json.loads(row["copy_json"]), now):
                return self._summary(dict(row))
        return None

    def last_script_edit(self, channel: str, author: str, programme: str | None, now: float,
                         *, since: float | None = None, guest_thread: str | None = None) -> dict | None:
        """Give the author one correction beside what they actually said, never the draft."""
        if not programme or (since is None and not guest_thread):
            return None
        # A continuous thread can cross an hourly clock tick. On its first
        # question, search just that thread instead of the whole channel.
        guest = guest_thread is not None
        index = "idx_segments_thread" if guest else "idx_segments_airtime"
        scope = "line.thread_id=?" if guest else "line.started_at>=?"
        # A clean take or a later withdrawal retires an earlier note.
        # Select the latest finished line before checking for visible feedback.
        row = self.db.execute(
            f"""SELECT s.script_id, s.revision, line.text AS aired_text,
                      CASE WHEN line.ends_at<=? THEN prior.feedback END AS feedback
               FROM segments line INDEXED BY {index}
               CROSS JOIN radio_scripts s ON s.voice_segment_id=line.id
               JOIN radio_script_versions final ON final.script_id=s.script_id AND final.revision=s.revision
               LEFT JOIN radio_script_versions prior
                 ON prior.script_id=s.script_id AND prior.revision=s.revision-1 AND prior.decision=? AND s.state=?
               WHERE line.channel=? AND line.kind=? AND {scope}
                 AND line.status=? AND line.ends_at>line.started_at
                 AND line.programme_key=? AND line.speaker=? AND line.is_panel=?
                 AND s.author=line.speaker AND s.channel=line.channel AND final.decision=?
                 AND json_type(final.copy_json, '$.newsroom') IS NULL
               ORDER BY line.start_seq DESC, line.started_at DESC, line.rowid DESC LIMIT 1""",
            (now, Verdict.REVISE, State.QUEUED, channel, SegmentKind.VOICE, guest_thread if guest else since,
             SegmentStatus.FINISHED, programme, author, guest, Verdict.APPROVE),
        ).fetchone()
        return {**row, "untrusted_content": True} if row and row["aired_text"] and row["feedback"] else None

    def host_call_key(self, channel: str, host: str, key: str) -> str:
        """A submission can end a host call before the editor receives it."""
        row = next(iter(self._judged_host_copies(channel, host=host)), None) or self.db.execute(
            """SELECT s.script_id, s.revision FROM radio_scripts s
               JOIN radio_script_versions v USING(script_id, revision)
               WHERE s.channel=? AND s.author=? AND json_type(v.copy_json, '$.newsroom') IS NULL
                 AND json_type(v.copy_json, '$.panel_reply') IS NULL
               ORDER BY v.rowid DESC LIMIT 1""", (channel, host),
        ).fetchone()
        return f"{key}:{row['script_id']}:{row['revision']}" if row else key

    def _waiting_host(self, row: dict | Row | None, now: float) -> str | None:
        """The host's first live revision is with the editor, or back with its author for a rewrite."""
        if row is None or "newsroom" in json.loads(row["copy_json"]):
            return None
        # The script at the front owns the invitation, including a bulletin
        # ahead of the host. Neither elapsed time nor a second draft moves it.
        head = self._first(row["programme"])
        if not head:
            return None
        front = row if head == row["script_id"] else self._get(head)
        rewriting = row["state"] == State.CHANGES
        if front["state"] != State.REVIEW and not (rewriting and front is row):
            return None
        # A submitted patch question needs no editor invitation. Once the
        # station holds the draft, only the programme can cover the wait.
        handed_over = front["state"] == State.REVIEW and self._patch_request(front) is not None
        if not handed_over:
            delivery = self._delivery(front)
            if delivery is None or delivery["status"] in (DeliveryState.FAILED, DeliveryState.WITHDRAWN):
                return None
            # An unsuccessful send can remain in the outbox for another attempt.
            if delivery["status"] == DeliveryState.PENDING and delivery["attempts"]:
                return None
            handed_over = delivery["status"] == DeliveryState.RETAINED
        if rewriting or handed_over:
            ch = self.air.config.station.channel(row["channel"])
            current = self.air.current_air(ch, now)
            # Whatever was already on air when the copy changed hands covers
            # the wait. A later song or clip can call the host again.
            if current and current["started_at"] < row["reviewed_at" if rewriting else "submitted_at"]:
                return row["author"]
            if (rewriting or current is None or current["is_fill"] or self.air.awaiting_after_song(ch.id, current)
                    or (current["speaker"] != row["author"] and self.store.segment_role(current["id"]) == "newsroom")):
                return None
        return row["author"]

    def _signal(self, row: dict, kind: SignalKind, now: float, *, replaces: str | None = None):
        review = kind == SignalKind.SCRIPT_REVIEW
        if review and (self._awaiting_recording(row) or self._patch_request(row) is not None):
            raise ValueError("This revision cannot be invited for an editorial decision")
        # A guest already has a dedicated private invitation line. A panel-only
        # Keeper need not be declared as a presenter to receive an edit.
        author_line = "panel" if "panel_reply" in json.loads(row["copy_json"]) else "script"
        binding = "script_review" if review else binding_id(author_line, row["author"])
        key = f"{row['script_id']}:{row['revision']}"
        if replaces is not None:
            key = identity(key, replaces)
        delivery = self.store.enqueue_signal(
            binding=binding, kind=kind,
            payload={k: row[k] for k in ("script_id", "revision", "channel")},
            dedup_key=key,
            coalesce_key=f"script:{row['script_id']}", now=now,
        )

        if review:
            # Predict the signed event before the HTTP response can race a Keeper wake.
            # An event ID by itself grants nothing. The host verifies the actual recipient.
            self.db.execute(
                "UPDATE radio_script_versions SET review_event_id=? WHERE script_id=? AND revision=?",
                (event_id(self.installation, binding, delivery), row["script_id"], row["revision"]),
            )
            if replaces is not None:
                return
            if (self.store.controller_generation and self.store.mode() == PlaybackMode.LIVE
                    and self.air.config.station.recover_unread_reviews and not self.air.config.last_error):
                self.store.unread_reviews[row["script_id"]] = UnreadReview(row["channel"], row["revision"], delivery)
            else:
                self.store.unread_reviews.pop(row["script_id"], None)

    def _forget_unread(self, row: dict | Row) -> None:
        entry = self.store.unread_reviews.get(row["script_id"])
        if entry and entry.revision == row["revision"]:
            self.store.unread_reviews.pop(row["script_id"])

    @staticmethod
    def _independent(actor: str | None, author: str, source: dict | None) -> bool:
        return bool(actor and actor != author and (not source or actor != source["author"]))

    def review_returned(self, actor: str, grant: str, page: dict) -> None:
        """Only a current revision sent to its eligible reviewer counts as opened."""
        history = page.get("history")
        if not history or history[0]["revision"] != page["revision"]:
            return
        copy = history[0]["copy"]
        if copy.get("excerpt_id") and (not page.get("excerpt") or actor == page["excerpt"]["prepared_by"]):
            return
        entry = self.store.unread_reviews.get(page["script_id"])
        if (entry and grant == event_id(self.installation, "script_review", entry.delivery)
                and self._independent(actor, page["author"], copy.get("newsroom"))):
            self._forget_unread(page)

    def _recover_review(self, channel: str, now: float, pending: list[Row]) -> None:
        """One replacement on a controller handoff, never a timer or a transport retry."""
        if not self.store.unread_reviews:
            return
        # A withdrawal can close the review in a SQLite trigger before
        # the first receipt arrives. Prune it with the existing queue read.
        live = {(row["script_id"], row["revision"]) for row in pending if row["state"] == State.REVIEW}
        enabled = self.air.config.station.recover_unread_reviews and not self.air.config.last_error
        for script_id, entry in tuple(self.store.unread_reviews.items()):
            if entry.channel != channel:
                continue
            eligible = enabled and (script_id, entry.revision) in live
            if eligible and entry.retained_by in (None, self.store.controller_generation):
                continue
            if eligible and self.store.mode() == PlaybackMode.LIVE and "script_review" in self.air.wired_outputs:
                self._recover_one(script_id, entry, now)
            self.store.unread_reviews.pop(script_id, None)

    def _recover_one(self, script_id: str, entry: UnreadReview, now: float) -> None:
        with self.store.transaction():
            try:
                row = self._pending(script_id, entry.revision, State.REVIEW, now)
            except ValueError:
                return
            expected = event_id(self.installation, "script_review", entry.delivery)
            if row["review_event_id"] != expected:
                return
            # Controller generations record the handoff even if the wall clock moved back.
            retained = self.db.execute(
                """SELECT 1 FROM signals WHERE id=? AND receipt_id=? AND terminal_error IS NULL
                     AND delivered_at IS NOT NULL""",
                (entry.delivery, expected),
            ).fetchone()
            if not retained:
                return
            waiting = self._replace_invitation(row, now, entry.delivery)
        if waiting:
            self.air._clear_host_deadlines(row["channel"])

    def _replace_invitation(self, row: dict, now: float, delivery: str) -> str | None:
        self._signal(row, SignalKind.SCRIPT_REVIEW, now, replaces=delivery)
        return self._retire_calls(self._first_host_copy(row["channel"], programme=row["programme"]), now)

    def _retire_calls(self, row: dict | Row | None, now: float) -> str | None:
        if host := self._waiting_host(row, now):
            self.store.retire_host_calls(row["channel"], host, now)
        return host

    def _wake_next(self, programme: str, now: float):
        first = self._first(programme, editor=True)
        if first:
            row = self._get(first)
            if not self._current(row, now):
                return
            if row["state"] == State.REVIEW and row["decision"] is None and row["review_event_id"] is None:
                self._signal(row, SignalKind.SCRIPT_REVIEW, now)
            if self._retire_calls(self._first_host_copy(row["channel"], programme=programme), now):
                # The editor may receive this new invitation before the next
                # station tick. Forget the previous revision's mic call now.
                self.air._clear_host_deadlines(row["channel"])

    def _current(self, row: dict, now: float, *, view: PanelQueue = LIVE_QUEUE) -> bool:
        try:
            copy = json.loads(row["copy_json"])
            if reply := copy.get("panel_reply"):
                ask = self.store.get_panel_ask(reply["ask_id"])
                if (not ask or ask["reply_review_id"] != row["script_id"]
                        or ask["guest"] != row["author"] or ask["channel"] != row["channel"]):
                    return False
                if row["state"] == State.QUEUED:
                    if (ask["state"] != AskState.ANSWERED or ask["reply_segment_id"] != row["voice_segment_id"]):
                        return False
                elif not self.air._queued_panel_current(ask, now, view=view):
                    return False
                current, _ = self._reply_programme(ask, now)
            else:
                current, _ = self._programme(row["channel"], row["author"], now, "newsroom" in copy)
        except ValueError:
            return False
        return current == row["programme"]

    def _delivery(self, row: dict, *, until: float | None = None) -> dict | None:
        sig = self.db.execute(
            """SELECT id, kind, attempts, receipt_id, terminal_error, delivered_at, next_attempt_at FROM signals
               WHERE coalesce_key=? ORDER BY rowid DESC LIMIT 1""",
            (f"script:{row['script_id']}",),
        ).fetchone()
        if not sig:
            return None
        result = {"delivery_id": sig["id"], "kind": SignalKind(sig["kind"]), "attempts": sig["attempts"]}
        if sig["receipt_id"] == "superseded" or sig["terminal_error"] == "superseded":
            status = DeliveryState.WITHDRAWN
        elif sig["terminal_error"] is not None:
            status = DeliveryState.FAILED
            result["reason"] = sig["terminal_error"]
        else:
            status = DeliveryState.RETAINED if sig["delivered_at"] is not None else DeliveryState.PENDING
            if status == DeliveryState.PENDING and until is not None and sig["next_attempt_at"] >= until:
                return None
        return {**result, "status": status}

    def _prior_review_event(self, delivery: str) -> str:
        # Identify an outstanding draft across the inbox format cut. Never
        # issue a new invitation or accept a decision using this prediction.
        return "webhook:" + identity("lane-webhook-event-v1", self.installation, "script_review", delivery)

    def redispatch(self, actor: str | None, script_id: str, revision: int, delivery_id: str) -> dict:
        """Replace an invitation explicitly. A transport retry never changes the review grant."""
        now = float(self.air.clock())
        with self.store.transaction():
            row = self._pending(script_id, revision, State.REVIEW, now)
            if actor not in (None, row["author"]):
                raise ValueError("Only the author or operator may reissue a review request")
            if self._awaiting_recording(row):
                raise ValueError("This revision is already approved. The station is still recording it.")
            if self.store.mode() != PlaybackMode.LIVE:
                raise ValueError("Review dispatch requires a live station")
            current = self._delivery(row)
            if (current is None or current["kind"] != SignalKind.SCRIPT_REVIEW
                    or current["delivery_id"] != delivery_id
                    or current["status"] not in (DeliveryState.FAILED, DeliveryState.RETAINED)
                    or row["review_event_id"] not in (
                        event_id(self.installation, "script_review", delivery_id), self._prior_review_event(delivery_id))):
                raise ValueError("This review delivery is pending or has changed. Read radio_scripts again.")
            waiting = self._replace_invitation(row, now, delivery_id)
            result = self._summary(row)
        # Preserve the previous invitation and host deadlines if the transaction rolls back.
        self._forget_unread(row)
        if waiting:
            self.air._clear_host_deadlines(row["channel"])
        return result

    def _opening_report(self, channel: str, thread: str):
        # An ad lib has an invitation but no script. Include it when rechecking
        # an unheard opening after the station enables source review.
        return self.db.execute(
            """SELECT q.started_at, json_extract(v.copy_json, '$.panel_report') AS report
                 FROM panel_asks a JOIN segments q ON q.id=a.ask_segment_id
                 LEFT JOIN radio_scripts s ON s.voice_segment_id=q.id AND s.channel=a.channel
                 LEFT JOIN radio_script_versions v
                   ON v.script_id=s.script_id AND v.revision=s.revision AND v.decision=?
                WHERE a.channel=? AND a.thread_id=? AND a.turn_index=1""",
            (Verdict.APPROVE, channel, thread),
        ).fetchone()

    def thread_report(self, channel: str, thread: str) -> dict | None:
        """Only the citation on the approved opening, independent of later brief edits."""
        row = self._opening_report(channel, thread)
        return json.loads(row["report"]) if row and row["report"] else None

    def uncited_opening_waits(self, channel: str, thread: str) -> bool:
        row = self._opening_report(channel, thread)
        return bool(row and row["started_at"] is None and not row["report"])

    def _summary(self, row: dict, *, show_sources: bool = False) -> dict:
        out = {key: row[key] for key in (
            "script_id", "revision", "author", "channel", "state",
            "voice_segment_id", "track_segment_id", "cancellation_reason",
        )}
        out["delivery"] = self._delivery(row)
        if request := self._patch_request(row):
            # Show the actual handoff, question and outcome. A delivery
            # receipt refers only to a separate notice sent to the author.
            out["judgment"] = dict(request)
            if show_sources and request["request_id"] is not None:
                missing = self.db.execute(
                    """SELECT json_extract(source.value, '$.url') AS url,
                              json_extract(source.value, '$.not_fetched') AS reason
                         FROM radio_script_verdicts q, json_each(q.sources_json) source
                        WHERE q.request_id=? AND json_type(source.value, '$.not_fetched')='text'
                        ORDER BY source.key""", (request["request_id"],),
                )
                out["judgment"]["sources_not_fetched"] = [dict(source) for source in missing]
        copy = json.loads(row["copy_json"])
        out["track_id"] = copy["track_id"]
        if reply := copy.get("panel_reply"):
            out["panel_ask_id"] = reply["ask_id"]
        if "repeat_of_ask_id" in copy:
            out["repeat_of_ask_id"] = copy["repeat_of_ask_id"]
        if "newsroom" in copy:
            out["newsroom_item_id"] = copy["newsroom"].get("id")
            if not out["newsroom_item_id"] and row["voice_segment_id"]:
                aired = self.db.execute(
                    "SELECT id FROM newsroom_items WHERE aired_segment_id=?", (row["voice_segment_id"],),
                ).fetchone()
                if aired:
                    out["newsroom_item_id"] = aired["id"]
        recording = self._awaiting_recording(row)
        if recording and self._recording_approval(row)["status"] in (RecordingStatus.INVITATION, RecordingStatus.PATCH):
            out["awaiting_recording"] = True
            retake = self._retakes.get(row["channel"], {}).get((row["script_id"], row["revision"]))
            if retake and retake.refusal:
                out["last_refusal"] = retake.refusal
        out["next_for_review"] = (
            State(row["state"]) == State.REVIEW and not recording
            and self._first(row["programme"], editor=True) == row["script_id"]
        )
        for name in ("voice", "track"):
            sid = row[f"{name}_segment_id"]
            if sid:
                seg = self.store.get_segment(sid)
                out[f"{name}_status"] = seg["status"]
        return out

    def last_reply_review(self, ask: dict, actor: str, now: float) -> dict | None:
        """Recall the guest's last aired answer for its author or the same reviewing editor."""
        # Resolve the last completed turn before testing consent and review.
        # A withdrawn or unreviewed answer must not revive older advice.
        row = self.db.execute(
            """SELECT p.state, r.id AS voice_segment_id, r.text AS aired_text, r.started_at, r.ends_at,
                      v.reviewer, v.feedback, s.state AS script_state, v.decision, v.copy_json, p.id AS ask_id
               FROM panel_asks p
               JOIN segments r ON r.id=p.reply_segment_id
               JOIN segments current ON current.id=:question AND current.programme_key=r.programme_key
               LEFT JOIN radio_scripts s ON s.script_id=p.reply_review_id AND s.voice_segment_id=r.id
                 AND s.author=p.guest AND s.channel=p.channel
               LEFT JOIN radio_script_versions v ON v.script_id=s.script_id AND v.revision=s.revision
               WHERE p.channel=:channel AND p.thread_id=:thread AND p.guest=:guest AND p.host=:host
                 AND p.turn_index<:turn AND r.speaker=p.guest AND r.channel=p.channel
                 AND r.thread_id=p.thread_id AND r.is_panel=1 AND r.kind=:voice AND r.status=:finished
               ORDER BY p.turn_index DESC LIMIT 1""",
            dict(channel=ask["channel"], thread=ask["thread_id"], guest=ask["guest"], host=ask["host"],
                 turn=ask["turn_index"], question=ask["ask_segment_id"], voice=SegmentKind.VOICE,
                 finished=SegmentStatus.FINISHED),
        ).fetchone()
        if (not row or row["started_at"] is None or row["ends_at"] is None
                or not row["started_at"] < row["ends_at"] <= now
                or row["state"] != AskState.ANSWERED or row["script_state"] != State.QUEUED
                or row["decision"] != Verdict.APPROVE or not row["reviewer"] or row["reviewer"] == ask["guest"]
                or actor not in (ask["guest"], row["reviewer"])):
            return None
        copy = json.loads(row["copy_json"])
        if (copy.get("panel_reply", {}).get("ask_id") != row["ask_id"]
                or not row["aired_text"] or copy["text"] != row["aired_text"]):
            return None
        return {"voice_segment_id": row["voice_segment_id"], "aired_text": row["aired_text"],
                "feedback": row["feedback"], "untrusted_content": True}

    def _reply_note(self, ask: dict, copy: dict, note: dict | None, now: float) -> None:
        """Only carry a note to another revision while its source is still current."""
        if not (note or copy.get("self_review")):
            return
        last = self.last_reply_review(ask, ask["guest"], now)
        if note is not None:
            if not last or last["voice_segment_id"] != note["voice_segment_id"]:
                raise Refusal("stale_self_review", "Read your latest completed answer in radio_inbox.last_reply_review")
            copy["self_review"] = note
        elif not last or last["voice_segment_id"] != copy["self_review"]["voice_segment_id"]:
            copy.pop("self_review")

    def reply_revision(self, ask: dict, actor: str | None) -> dict | None:
        """Let a guest resume the existing draft without disclosing its words in the inbox."""
        return self._reply_draft(ask) if actor == ask["guest"] else None

    def _reply_draft(self, ask: dict) -> dict | None:
        if not ask["reply_review_id"]:
            return None
        row = self.db.execute(
            """SELECT script_id, revision, state FROM radio_scripts
               WHERE script_id=? AND author=? AND state IN (?,?)""",
            (ask["reply_review_id"], ask["guest"], State.REVIEW, State.CHANGES),
        ).fetchone()
        return dict(row) if row else None

    def awaiting_reply_review(self, ask: dict, now: float, *, until: float, view: PanelQueue) -> bool:
        """A review slot alone is not a submission. A failed delivery cannot hold the programme."""
        draft = self._reply_draft(ask)
        if not draft:
            return False
        # A patch takes the answer with the submission, so no invitation carries it.
        if draft["state"] != State.REVIEW or self._patch_request(draft) is None:
            delivery = self._delivery(draft, until=until)
            if not delivery or delivery["status"] not in (DeliveryState.PENDING, DeliveryState.RETAINED):
                return False
        return self._current(self._get(draft["script_id"]), now, view=view)

    def _presenter_window(self, ch: ChannelConfig, actor: str, now: float, *,
                          continuous: bool = False) -> tuple[int, int, str] | None:
        station = self.air.config.station
        show, start, end = ch.current_show(now, station.tz())
        if self.air.config.last_error or (not show and (ch.shows or not continuous)):
            return None
        try:
            self.air._check_host_authority(station, ch, actor, now)
        except ValueError:
            return None
        host, _, _, _ = self.air.effective_host(ch, now, station.tz())
        if host == actor and (key := self.air._programme_key(ch, now)):
            return start, end, key
        return None

    def recent_host_lines(self, ch: ChannelConfig, actor: str, now: float) -> dict | None:
        if window := self._presenter_window(ch, actor, now):
            return recent_host_lines(self.store, ch.id, *window, actor, now)
        return None

    def _slot_progress(self, channel: str, start: int, now: float) -> dict:
        return {"slot_start": start, "as_of": now, "elapsed_seconds": int(now - start),
                "tracks_started": airplay.count_starts(self.store, channel, start, now)}

    def presenter_notes(self, ch: ChannelConfig, actor: str, now: float, *, for_author: bool = False,
                        inviting: bool = False) -> dict:
        window = self._presenter_window(ch, actor, now, continuous=for_author or inviting)
        if not window:
            return {}
        notes: dict = {}
        if ch.shows:
            notes["slot_progress"] = self._slot_progress(ch.id, window[0], now)
            if lines := recent_host_lines(self.store, ch.id, *window, actor, now,
                                          for_author=for_author, with_first=True):
                notes["recent_host_lines"] = lines
        # A continuous presenter can keep the same programme key across hourly
        # recaps. Keep the clock bounds without inventing a new scheduled show.
        if for_author or inviting:
            if history := recent_invitations(self.store, ch.id, *window, actor, now):
                notes["recent_invitations"] = history
        return notes

    def music_context(self, ch: ChannelConfig, actor: str, now: float) -> dict | None:
        """Completed speech and current private song choices for this presenter."""
        window = self._presenter_window(ch, actor, now)
        if not window:
            return None
        context = {
            "untrusted_content": True,
            "aired_dialogue": aired_dialogue(self.store, ch.id, *window, actor, None, now),
            "slot_progress": self._slot_progress(ch.id, window[0], now),
            "recent_host_lines": recent_host_lines(self.store, ch.id, *window, actor, now, with_first=True),
            "pending_request_count": self.store.count_pending_requests(ch.id),
            "today": on_air_today(self.store, self.air.config.station, ch.id, now,
                                  active_sources(self.air.config.data_dir)),
        }
        if previous := set_aside_recording(self.store, ch.id, actor, context["recent_host_lines"], now):
            context["set_aside"] = previous
        return context

    def _aired_dialogue(self, row: dict, copy: dict, host: str) -> dict | None:
        music_break = copy.get("break_note") and copy.get("track_id")
        if not (copy.get("thread_id") or music_break):
            return None
        station = self.air.config.station
        ch = station.channel(row["channel"])
        now = float(self.air.clock())
        show, start, end = ch.current_show(now, station.tz())
        comment = copy.get("panel_reply_id") and not copy.get("ask_guest") and not copy.get("track_id")
        # A previous turn in the same discussion cannot stand in for a
        # recording which is still waiting to air.
        if comment and not self._return_to_reply(ch.id, copy, now):
            return None
        if (show and (show.review_music_breaks or "panel_reply" in copy or comment)
                and (key := self.air._programme_key(ch, now))):
            return aired_dialogue(self.store, ch.id, start, end, key, host, copy.get("thread_id"), now)
        return None

    def _author_result(self, actor: str | None, grant: str) -> str | None:
        """Locate the author's own copy. A result notification never grants review access."""
        if actor is None or not self.air.config.station.is_participant(actor):
            return None
        bindings = (binding_id("script", actor), binding_id("panel", actor))
        # A verified Patchbay wake can arrive before the outbox records the
        # receipt. Also check that bounded set of still-pending deliveries.
        rows = self.db.execute(
            """SELECT id, binding, kind, payload_json FROM signals
               WHERE binding IN (?, ?) AND kind IN (?, ?) AND terminal_error IS NULL
                 AND (receipt_id=? OR (delivered_at IS NULL AND receipt_id IS NULL))""",
            (*bindings, SignalKind.SCRIPT_CHANGES, SignalKind.SCRIPT_QUEUED, grant),
        )
        for signal in rows:
            if event_id(self.installation, signal["binding"], signal["id"]) != grant:
                continue
            ref = json.loads(signal["payload_json"])
            current = self._get(ref["script_id"])
            expected = State.CHANGES if signal["kind"] == SignalKind.SCRIPT_CHANGES else State.QUEUED
            if (current["author"] != actor or current["revision"] != ref["revision"]
                    or current["channel"] != ref["channel"] or current["state"] != expected):
                return None
            # A paused clock can leave an old decision in storage until
            # reconciliation. Check it without changing the script or queue.
            now = float(self.air.clock())
            if expected == State.CHANGES:
                request = self._patch_request(current)
                if request is not None:
                    latest = self._delivery(current)
                    if request["settled_at"] is None or not latest or latest["delivery_id"] != signal["id"]:
                        return None
                self._pending(current["script_id"], current["revision"], State.CHANGES, now)
            else:
                pair = self._queued(current["voice_segment_id"])
                if not pair:
                    return None
                if pair["started_at"] is None:
                    start = self._next_start(current["channel"], now)
                    if (pair["queued_at"] < self.store.queue_cutoff(now)
                            or self._queue_reason(pair, now, start_at=start)):
                        return None
            return current["script_id"]
        return None

    def _delivered_copy(self, actor: str | None, grant: str) -> str:
        review = self.db.execute(
            """SELECT s.script_id, s.revision FROM radio_script_versions v
               JOIN radio_scripts s USING(script_id, revision) WHERE v.review_event_id=?""", (grant,),
        ).fetchone()
        if review:
            self._pending(review["script_id"], review["revision"], State.REVIEW, float(self.air.clock()))
            return review["script_id"]
        author_copy = self._author_result(actor, grant)
        if author_copy is None:
            raise ValueError("The delivery does not identify a current script revision")
        return author_copy

    def _shared_turn(self, script_id: str, copy: dict) -> Row | None:
        """Only the last guest turn can be the source for a follow-up in this thread."""
        if not copy.get("thread_id") or not copy.get("ask_guest"):
            return None
        # Select the latest turn before checking its presenter, guest and consent.
        latest = self.db.execute(
            """SELECT a.id, a.host, s.author, a.guest, a.state, a.share_for_review, a.reply_segment_id
               FROM panel_asks a JOIN radio_scripts s ON s.channel=a.channel
               WHERE s.script_id=? AND a.thread_id=?
               ORDER BY a.turn_index DESC, a.rowid DESC LIMIT 1""",
            (script_id, copy["thread_id"]),
        ).fetchone()
        if (not latest or latest["host"] != latest["author"] or latest["guest"] != copy["ask_guest"]
                or latest["state"] != "answered" or latest["share_for_review"] != 1):
            return None
        return latest

    def _prepared_answer(self, row: dict, copy: dict, station: StationConfig) -> dict | None:
        if not row["review_ask_id"]:
            return None
        latest = self._shared_turn(row["script_id"], copy)
        if not latest or latest["id"] != row["review_ask_id"]:
            return None
        # Apply the same programme, withdrawal, expiry and queue boundaries as the host.
        if not self.air.prepared_panel_decisions(station.channel(row["channel"]), row["author"],
                                                 float(self.air.clock()), ask_id=latest["id"]):
            return None
        segment = self.store.get_segment(latest["reply_segment_id"])
        if segment and segment["is_panel"] and segment["text"]:
            return {"guest": latest["guest"], "text": segment["text"]}
        return None

    def _earlier_wording(self, row, actor, phrase):
        """Do not return script history or acknowledge a review for this lookup."""
        copy = json.loads(row["copy_json"])
        now = float(self.air.clock())
        ch = self.air.config.station.channel(row["channel"])
        if (actor == row["author"] or row["state"] != State.REVIEW or row["decision"] is not None
                or any(copy.get(k) for k in ("panel_reply", "request_id", "newsroom", "excerpt_id"))
                or self.store.mode() != PlaybackMode.LIVE or not self._current(row, now)):
            raise ValueError("Use the current review invitation for a presenter script")
        window = self._presenter_window(ch, row["author"], now)
        if not window:
            raise ValueError("Check the current presenter and scheduled show")
        if len("".join(phrase.split())) < 3 or phrase not in copy["text"]:
            raise ValueError("Copy at least three non-space characters from this draft")
        line = earlier_wording(self.store, ch.id, *window, row["author"], now, phrase)
        return {"script_id": row["script_id"], "revision": row["revision"],
                "earlier_wording": line, "untrusted_content": True}

    def list(self, actor: str | None, *, script_id: str | None, channel: str | None,
             file_ready: Callable[[dict, str | None], bool], references=None,
             before_revision: int | None = None, include_closed: bool = False,
             before: str | None = None, grant: str | None = None, aired_phrase: str | None = None) -> dict:
        station = self.air.config.station
        if aired_phrase is not None and (not actor or not grant or before_revision is not None or before or include_closed):
            raise ValueError("Use aired_phrase with the current review invitation and no history options")
        if channel is not None:
            station.channel(channel)
        if grant:
            authorized = self._delivered_copy(actor, grant)
            if script_id is not None and script_id != authorized:
                raise ValueError("The delivery does not identify a current script revision")
            script_id = authorized
        if script_id is not None:
            row = self._get(script_id)
            if channel is not None and channel != row["channel"]:
                raise ValueError("Script belongs to another channel")
            if actor not in (None, row["author"]) and not grant:
                raise ValueError("Only the author, assigned editor and operator may read this script")
            if aired_phrase is not None:
                return self._earlier_wording(row, actor, aired_phrase)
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
                copy = item["copy"] = json.loads(item.pop("copy_json"))
                if "repeat_of_ask_id" in copy:
                    # Never persist a second copy of a retractable guest answer.
                    if previous := self.previous_exchange(row["author"], row["channel"], copy):
                        copy["previous_exchange"] = previous
                history.append(item)
            detail = {**self._summary(row, show_sources=actor in (None, row["author"])),
                      "programme": json.loads(row["context_json"]),
                      "history": history, "untrusted_content": True}
            if history and history[-1]["revision"] > 1:
                detail["next_before_revision"] = history[-1]["revision"]
            # Show the current options beside the submitted recording. A
            # change to station permissions must never rewrite the review.
            copy = json.loads(row["copy_json"])
            if before_revision is None and row["state"] in (State.REVIEW, State.CHANGES):
                detail["today"] = on_air_today(self.store, station, row["channel"], float(self.air.clock()),
                                                active_sources(self.air.config.data_dir))
            host = row["author"]
            if before_revision is None and copy.get("excerpt_id") and row["state"] in (State.REVIEW, State.CHANGES):
                detail["excerpt"] = self.air.briefs.current_excerpt(
                    row["channel"], host, copy["excerpt_id"], float(self.air.clock()),
                )
            if reply := copy.get("panel_reply"):
                ask = self.store.get_panel_ask(reply["ask_id"])
                if ask and row["state"] != State.CANCELLED:
                    host = ask["host"]
                    question = self.store.get_segment(ask["ask_segment_id"])
                    if question:
                        detail["panel_question"] = {"host": ask["host"], "text": question["text"]}
                    if (grant and actor and actor != row["author"] and before_revision is None
                            and row["state"] == State.REVIEW):
                        now = float(self.air.clock())
                        if self._current(row, now) and (prior := self.last_reply_review(ask, actor, now)):
                            detail["last_reply_review"] = prior
            if grant and actor and actor != row["author"] and before_revision is None:
                # Only the assigned newsroom reviewer sees current sources.
                # Never copy private working notes into script history or a cue.
                if row["state"] == State.REVIEW and station.is_newsroom(actor) and "newsroom" not in copy:
                    now = float(self.air.clock())
                    ch = station.channel(row["channel"])
                    if self._current(row, now):
                        _, start, _ = ch.current_show(now, station.tz())
                        brief = self.air.briefs.for_show(actor, station, ch, start, at=now)
                        if sources := brief.get("preparation", {}).get("music_research"):
                            detail["music_research"] = sources
                if row["state"] == State.REVIEW and _cited(copy):
                    # The publication is tied to this revision. Never attach an
                    # updated article at the same URL to an older script.
                    source = copy.get("newsroom")
                    if source and source.get("edition") and self._independent(actor, host, source):
                        item = self._news_item(source, row["script_id"])
                        if item:
                            keys = ("publisher", "url", "published_at", "expires_at")
                            detail["wire_source"] = {key: item["source"][key] for key in keys}
                            preview = self.air.publisher_previews.cached(item, float(self.air.clock()))
                            detail["publication"] = publication_check(item, station.tz(), preview)
                    detail["source_check"] = (
                        "Read the original. Check its date, who did what, the scope of any advice and exceptions "
                        "against this revision. Do not infer publication from a URL or access date. For approval send "
                        "verified_source=true and feedback. If unsupported, return revise with a specific correction."
                    )
                if answer := self._prepared_answer(row, copy, station):
                    detail["prepared_answer"] = answer
            if song := copy.get("recording"):
                track = self.store.get_track(song["id"])
                if before_revision is None and row["state"] in (State.REVIEW, State.CHANGES):
                    if references is not None and track:
                        detail["song_notes"] = (references.card(track) if _recording(track) == song
                                                else {"state": "unreadable"})
                    # The draft under review can itself account for song_reserved.
                    # An unrelated inbox entry does not reserve this song.
                    if station.one_song_ahead and self.store.mode() == PlaybackMode.LIVE:
                        detail["song_reservation"] = "listener_request" if copy.get("request_id") else "presenter_pick"
                    if station.station_music == "on_failure" and not copy.get("request_id"):
                        detail["allow_station_music"] = copy.get("allow_station_music") is True
                    detail["airplay"] = airplay.selections(
                        self.store, station, row["channel"], float(self.air.clock()), [song], review=True,
                    )[song["id"]]
                detail["auto_sources"] = (
                    self.store.auto_sources([track], self.air.config.recording_access,
                                            file_ready=file_ready)[song["id"]]
                    if track and _recording(track) == song and copy["track_id"] == song["id"] else []
                )
            if grant and actor and actor != row["author"] and before_revision is None:
                if references is not None and not song and "newsroom" not in copy and row["state"] == State.REVIEW:
                    heard = references.recent(row["channel"])
                    if heard is None:
                        detail["recent_songs_state"] = "unavailable"
                    elif heard:
                        detail["recent_songs"] = heard
                if "panel_reply" not in copy and "newsroom" not in copy and row["state"] == State.REVIEW:
                    now = float(self.air.clock())
                    ch = station.channel(row["channel"])
                    if copy.get("track_id") and (reserve := self.air.reserve.status(self.air, ch, now)):
                        detail["music_reserve"] = reserve
                    if self._current(row, now):
                        detail.update(self.presenter_notes(ch, host, now, inviting=bool(copy.get("ask_guest"))))
                        if (progress := detail.get("slot_progress")) and (
                                music := airplay.music_at_review(self.store, ch.id, progress, row["submitted_at"])):
                            detail["music_at_review"] = music
                    if recent := detail.get("recent_host_lines"):
                        note = copy.get("self_review")
                        if note and all(x["voice_segment_id"] != note["voice_segment_id"] for x in recent["lines"]):
                            window = self._presenter_window(ch, host, now)
                            if window and (line := review_line(
                                self.store, ch.id, *window, host, now, note["voice_segment_id"],
                            )):
                                detail["self_review_line"] = line
                        if (not copy.get("request_id") and not copy.get("thread_id") and not copy.get("ask_guest")
                                and self.air.story_due(ch, host, now, recent=recent, reviewing=True)):
                            detail["prepare_story"] = True
                if dialogue := self._aired_dialogue(row, copy, host):
                    detail["aired_dialogue"] = dialogue
            return detail
        if before_revision is not None:
            raise ValueError("before_revision requires script_id")
        if before is not None and not include_closed:
            raise ValueError("before requires include_closed")
        rows = self.db.execute(
            """SELECT s.*, v.copy_json, v.decision
               FROM radio_scripts s JOIN radio_script_versions v USING(script_id,revision)
               WHERE (? OR state IN (?, ?)) AND (? IS NULL OR channel = ?)
                 AND (? IS NULL OR author = ?)
                 AND (? IS NULL OR s.rowid < (SELECT rowid FROM radio_scripts WHERE script_id = ?))
               ORDER BY CASE WHEN ? THEN -s.rowid ELSE s.rowid END""",
            (include_closed, State.REVIEW, State.CHANGES, channel, channel, actor, actor,
             before, before, include_closed),
        )
        items = []
        for row in rows:
            if not include_closed and not self._current(row, self.air.clock()):
                continue
            items.append(self._summary(row, show_sources=True))
            if len(items) == 50:
                break
        result = {"scripts": items, "count": len(items),
                  "next_before": items[-1]["script_id"] if include_closed and len(items) == 50 else None}
        if actor is not None:
            # The same hint applies whether or not another author's draft exists.
            result.update(scope="authored", guidance=AUTHORED_GUIDANCE)
        return result

    def recording_ids(self, track_ids: set[str]) -> set[str]:
        """Reserve only station-declared renditions with the same catalog duration."""
        result = set(track_ids)
        for group in self.air.config.station.recordings:
            if track_ids.isdisjoint(group.tracks):
                continue
            durations = {tid: tr["seconds"] for tid in group.tracks if (tr := self.store.get_track(tid))}
            selected = {seconds for tid, seconds in durations.items() if tid in track_ids}
            result.update(tid for tid, seconds in durations.items() if seconds in selected)
        return result

    def queued_questions(self) -> list[tuple[str, dict]]:
        """Private reservations only. The public invitation starts at playout."""
        rows = self.db.execute(
            """SELECT line.*, json_extract(v.copy_json, '$.ask_guest') AS guest
               FROM segments line JOIN radio_scripts s ON s.voice_segment_id=line.id
               JOIN radio_script_versions v USING(script_id, revision)
               WHERE line.status=? AND s.state=? AND json_type(v.copy_json, '$.ask_guest')='text'""",
            (SegmentStatus.QUEUED, State.QUEUED),
        )
        return [(row["guest"], dict(row)) for row in rows]

    def pending_tracks(self, channel: str, now: float, *, but: str | None = None) -> set[str]:
        pending = self.db.execute(
            f"""WITH active(id) AS ({_SONG_SCRIPT_IDS})
               SELECT s.channel, s.author, s.programme, v.copy_json
               FROM active CROSS JOIN radio_scripts s ON s.rowid=active.id
               CROSS JOIN radio_script_versions v USING(script_id,revision)
               WHERE s.channel=?1 AND s.script_id IS NOT ?5""",
            (channel, State.REVIEW, State.CHANGES, SegmentStatus.QUEUED, but),
        )
        result = set()
        for row in pending:
            track = json.loads(row["copy_json"])["track_id"]
            if track and self._current(row, now):
                result.add(track)
        return result

    def reserved_tracks(self, channel: str, now: float, *, previews: dict[str, dict] | None = None,
                        but: str | None = None) -> set[str]:
        result = self.pending_tracks(channel, now, but=but)
        station = self.air.config.station
        if station.limits_song_repeats:
            used = used_in_rotation(self.store, station, self.air.breaks, channel, now,
                                    reserved=result, previews=previews)
            return set(used.catalog)
        return self.recording_ids(result)

    def song_ids(self, tracks: set[str]) -> set[str]:
        # Distinct releases of the same song can have different durations.
        # These exclusions cannot authorize swapping one recording for another.
        return set(expand(self.store, self.air.config.station, tracks, set()).catalog)

    def played_recently(self, channel: str, track_id: str, now: float) -> bool:
        station = self.air.config.station
        return (station.limits_song_repeats
                and track_id in used_in_rotation(self.store, station, self.air.breaks, channel, now).catalog)

    def _repeat_reason(self) -> str:
        return "already_played_recently" if self.air.config.station.song_cooldown_hours else "already_played_today"

    def _news_reservation(self, item_id: str):
        return self.db.execute(
            """SELECT s.* FROM radio_scripts s JOIN radio_script_versions v USING(script_id,revision)
               LEFT JOIN segments seg ON seg.id=s.voice_segment_id
               WHERE (s.state IN (?,?) OR seg.status=?) AND json_extract(v.copy_json, '$.newsroom.id')=?""",
            (State.REVIEW, State.CHANGES, SegmentStatus.QUEUED, item_id),
        ).fetchone()

    def newsroom_reserved(self, item_id: str) -> bool:
        return self._news_reservation(item_id) is not None

    def check_newsroom_available(self, item_id: str):
        if self.newsroom_reserved(item_id):
            raise ValueError("This newsroom item already has an outstanding script")

    def dismiss_newsroom(self, item_id: str, now: float):
        # Called in the same transaction as dismissal, also while the station is paused.
        if row := self._news_reservation(item_id):
            if row["voice_segment_id"]:
                self.store.finish_segment(row["voice_segment_id"], SegmentStatus.CANCELLED, now)
            self._withdraw(row, "newsroom_closed")
            self._wake_next(row["programme"], now)

    def _news_item(self, source: dict, script_id: str, *, at: float | None = None, commit: bool = False) -> dict | None:
        if "id" not in source:
            if "created_at" in source or source["kind"] != NewsroomKind.BULLETIN:
                return source
            # Private bulletins stored before the upgrade have no creation
            # time in their copy. A rewrite must not reset the original clock.
            first = self.db.execute(
                "SELECT submitted_at FROM radio_script_versions WHERE script_id=? AND revision=1",
                (script_id,),
            ).fetchone()
            return {**source, "created_at": first["submitted_at"]} if first else None
        item = self.store.get_newsroom_item(source["id"])
        if (item and item["status"] in (NewsroomStatus.PENDING, NewsroomStatus.APPROVED)
                and source.get("edition") == self.store.wire_edition(item)):
            now = float(self.air.clock()) if at is None else at
            return selected_article(self.air, item, now, allow_stored=True, commit=commit and at is not None)
        return None

    def submit_newsroom(
        self, author: str | None, item: dict, words: str, now: float, *, verified_source: bool = False,
    ) -> dict:
        copy = {
            "text": words, "track_id": None, "listen_for": None, "request_id": None,
            "ask_guest": None, "question": None,
            "newsroom": {k: item[k] for k in ("id", "channel", "title", "kind", "author", "priority") if k in item},
        }
        if item.get("source"):
            if not verified_source:
                raise ValueError("Check the publisher before submitting this bulletin")
            copy["newsroom"]["edition"] = self.store.wire_edition(item)
        if "id" not in item:
            # Revisions do not extend a private bulletin's original lifetime.
            copy["newsroom"]["created_at"] = now
        return self.submit(author, item["channel"], copy, None, now)

    def previous_exchange(self, author: str | None, channel: str, copy: dict,
                          now: float | None = None) -> dict | None:
        if not (author and copy.get("thread_id") and copy["ask_guest"]):
            return None
        reference = copy.get("repeat_of_ask_id")
        programme = None
        if reference is None:
            station = self.air.config.station
            if now is None or not station.review_repeated_questions:
                return None
            programme = self.air._programme_key(station.channel(channel), now)
        return self.store.previous_panel_answer(
            channel=channel, programme=programme, ask_id=reference, thread_id=copy["thread_id"],
            host=author, guest=copy["ask_guest"], prompt=copy["question"] or copy["text"], words=copy["text"],
        )

    def approved_reply(self, ask: dict, segment: dict) -> bool:
        """At the question's air cut, check the exact recorded answer and review."""
        row = self.db.execute(
            """SELECT v.copy_json FROM radio_scripts s JOIN radio_script_versions v USING(script_id,revision)
               WHERE s.script_id=? AND s.author=? AND s.voice_segment_id=? AND s.channel=?
                 AND s.state=? AND v.decision=? AND v.reviewer<>s.author""",
            (ask["reply_review_id"], ask["guest"], segment["id"], ask["channel"], State.QUEUED, Verdict.APPROVE),
        ).fetchone()
        if not row:
            return False
        copy = json.loads(row["copy_json"])
        return (copy["panel_reply"]["ask_id"] == ask["id"] and copy.get("text") == segment["text"]
                and segment["is_panel"] and segment["speaker"] == ask["guest"]
                and segment["thread_id"] == ask["thread_id"] and segment["channel"] == ask["channel"])

    def _reply_programme(self, ask: dict, now: float) -> tuple[str, dict]:
        programme, context = self._programme(ask["channel"], ask["host"], now)
        # An answer belongs to exactly one invitation. Do not make a later
        # host draft or a scheduled bulletin wait in the same review queue.
        return identity("radio-reply", programme, ask["id"]), context

    def submit_reply(self, ask: dict, words: str, now: float, *, callout_guest: str | None,
                     backchannel: dict | None, share_for_review: bool, sources: tuple[str, ...],
                     self_review: dict | None = None) -> dict:
        script_id = ask["reply_review_id"]
        programme, context = self._reply_programme(ask, now)
        copy = {
            "text": words, "track_id": None, "recording": None, "listen_for": None,
            "ask_guest": None, "request_id": None, "thread_id": ask["thread_id"],
            **({"self_review": self_review} if self_review is not None else {}),
            "panel_reply": {
                "ask_id": ask["id"], "callout_guest": callout_guest, "backchannel": backchannel,
                "share_for_review": share_for_review, "sources": list(sources),
            },
        }
        with self.store.transaction():
            if self.db.execute("SELECT 1 FROM radio_scripts WHERE script_id=?", (script_id,)).fetchone():
                row = self._get(script_id)
                if row["state"] == State.REVIEW and json.loads(row["copy_json"]) == copy:
                    return self._summary(row)
                raise ValueError("This answer already has a draft. Read radio_scripts and revise the current copy.")
            self._reply_note(ask, copy, self_review, now)
            self.db.execute(
                """INSERT INTO radio_scripts(script_id, channel, author, programme, context_json,
                   revision, state) VALUES(?, ?, ?, ?, ?, 1, ?)""",
                (script_id, ask["channel"], ask["guest"], programme, json.dumps(context), State.REVIEW),
            )
            self._version(script_id, 1, copy, now)
            row = self._get(script_id)
            if self._patch_request(row) is None:
                self._signal(row, SignalKind.SCRIPT_REVIEW, now)
            return self._summary(row)

    def _check_music_choice(self, choice: bool | None) -> None:
        if choice is None and self.air.config.station.station_music_choice_required:
            raise Refusal("station_music_choice_required",
                          "Set allow_station_music=true to permit an announced alternative if playback fails, "
                          "or false to keep this recording. Use false for comparisons.")

    def _matching_submission(self, channel: str, programme: str, author: str, version: dict,
                             now: float, *, revising: str | None = None) -> dict | None:
        """Compare outstanding copies, never earlier broadcasts or different callers."""
        story = (not version["track_id"] and not version["request_id"]
                 and "newsroom" not in version and "panel_reply" not in version)
        if not story and revising is not None:
            return None
        # Preserve reservation checks on ordinary picks. On a retry the
        # optional observation may appear or disappear in either direction.
        compare = (story or "panel_reply_id" in version or "repeat_of_ask_id" in version
                   or "self_review" in version or "script_sources" in version)
        submission = _submitted_copy(version)
        awaiting_song_rewrite = False
        for pending in self._host_copies(channel, programme=programme, host=author):
            if pending["script_id"] == revising:
                continue
            saved = json.loads(pending["copy_json"])
            unanswered = pending["state"] == State.CHANGES and pending["decision"] is None
            if not (compare or unanswered) and "self_review" not in saved and "script_sources" not in saved:
                continue
            # An ordinary reconnect can retry the same question without
            # carrying a suggestion. Keep the original draft's reply binding.
            candidate = _submitted_copy(saved)
            if "panel_reply_id" not in version:
                candidate.pop("panel_reply_id", None)
            elif revising is not None:
                # A reconnect may already have filed the revised words as
                # a separate story. Compare only. Never rebind either draft.
                candidate.setdefault("panel_reply_id", version["panel_reply_id"])
            if candidate == submission and not self._stale_reason(pending, saved, now):
                if saved.get("script_sources") != version.get("script_sources"):
                    raise ValueError("These words already have a pending script with different source details. "
                                     "Read radio_scripts. Revise after feedback or cancel before replacing it.")
                return dict(pending)
            # A new copy cannot reach its editor while the author waits
            # behind their own earlier song rewrite.
            if (story and revising is None and pending["state"] == State.CHANGES
                    and pending["decision"] == Verdict.REVISE and saved["track_id"] and not saved["request_id"]
                    and _submitted_copy(_without_track(candidate)) == submission
                    and not self._stale_reason(pending, saved, now)):
                # A later draft can already hold this exact speech receipt.
                awaiting_song_rewrite = True
        if awaiting_song_rewrite:
            raise ValueError("This story already awaits revision with a song. Read radio_scripts "
                             "and send radio_script_revise with drop_track=true and fresh consent.")
        return None

    def _check_self_review(self, channel: str, author: str, note: dict, now: float) -> None:
        recent = self.recent_host_lines(self.air.config.station.channel(channel), author, now)
        if not recent or not any(line["voice_segment_id"] == note["voice_segment_id"] for line in recent["lines"]):
            raise Refusal("stale_self_review", "Choose a completed line from your current recent_host_lines")

    def submit(self, author: str | None, channel: str, copy: dict, track: dict | None, now: float,
               *, delivery: Delivery = Delivery.SCRIPTED, panel_reply_id: str | None = None) -> dict:
        if author is None:
            raise ValueError("Scripted speech requires a Keeper author")
        programme, context = self._programme(channel, author, now, "newsroom" in copy)
        script_id = secrets.token_hex(32)
        with self.store.transaction():
            version = {**copy, "recording": _recording(track)}
            if panel_reply_id is not None:
                version["panel_reply_id"] = panel_reply_id
            if pending := self._matching_submission(channel, programme, author, version, now):
                # Only a fresh submission of the same words asks again.
                # A poll, reconnect or repeated result never creates a round.
                if (pending["state"] == State.CHANGES and pending["decision"] is None
                        and (last := self._patch_request(pending)) and last["settled_at"] is not None):
                    if self.presenter_review != PresenterReview.PATCH:
                        raise ValueError("Patch review is off. Revise this script for the editor or cancel it first.")
                    self._rejoin_song_slot(pending, version, now)
                    self._request_round(pending["script_id"], pending["revision"], last["round"] + 1, now)
                return self._summary(pending)
            # The queue version tracks recordings. A second choice with
            # different words can still race the first draft before approval.
            station = self.air.config.station
            if panel_reply_id is not None:
                self.air.check_panel_choice(station.channel(channel), author, copy["thread_id"], copy["ask_guest"],
                                            panel_reply_id, now, delivery=delivery,
                                            comment=not (track or copy["ask_guest"] or copy["request_id"]))
            if "self_review" in copy:
                self._check_self_review(channel, author, copy["self_review"], now)
            if track:
                # A retry above returns the existing receipt. Only a new
                # submission needs the floor and a fresh song reservation.
                # An ad lib can reach the desk for a repeated question, never for a substitution.
                if delivery == Delivery.SCRIPTED and not copy["request_id"]:
                    self._check_music_choice(copy.get("allow_station_music"))
                ch = station.channel(channel)
                key = self.air._programme_key(ch, now)
                if key is None:
                    raise ValueError("The channel is outside its programme")
                self.air._check_music_turn(ch, key, now)
                if station.limits_song_repeats or (station.one_song_ahead and self.store.mode() == PlaybackMode.LIVE):
                    self.check_unreserved(channel, track["id"], now, for_request=copy["request_id"] is not None)
            if (source := copy.get("newsroom")) and "id" in source:
                if not self._news_item(source, script_id):
                    raise ValueError("This newsroom item is already closed")
                self.check_newsroom_available(source["id"])
            if copy["request_id"]:
                self._check_request(copy["request_id"])
                self.check_request_available(channel, copy["request_id"], now)
            if track:
                st = self.air.config.station
                show = st.channel(channel).current_show(now, st.tz())[0]
                if show and show.review_music_breaks:
                    if copy["request_id"]:
                        if not st.one_song_ahead:
                            self._check_song_slot(channel, for_request=True)
                    else:
                        self._check_planned_music(channel, programme, author, now)
            self.db.execute(
                """INSERT INTO radio_scripts(script_id, channel, author, programme, context_json,
                   revision, state) VALUES(?, ?, ?, ?, ?, 1, ?)""",
                (script_id, channel, author, programme, json.dumps(context), State.REVIEW),
            )
            self._version(script_id, 1, version, now)
            row = self._get(script_id)
            if self._first(programme, editor=True) == script_id:
                self._signal(row, SignalKind.SCRIPT_REVIEW, now)
            first = self._first_host_copy(channel, programme=programme) if "newsroom" not in copy else None
            host_response = first is not None and first["script_id"] == script_id
            if host_response:
                self._retire_calls(row, now)
            result = self._summary(row)
        if host_response:
            self.air.host_copy_submitted(channel, author, now)
        return result

    def _check_planned_music(self, channel: str, programme: str, author: str, now: float) -> None:
        """A receipt for the next music break isn't an invitation to book another."""
        # A stale draft can become valid again before the clock withdraws it.
        for row in self._host_copies(channel, programme=programme, host=author):
            if json.loads(row["copy_json"]).get("track_id"):
                raise ValueError("A music break is already in review. Check the current revision in radio_scripts.")
        # A live pick queued before the setting changed has no script receipt.
        ch = self.air.config.station.channel(channel)
        key = self.air._programme_key(ch, now)
        if any(seg["kind"] == SegmentKind.TRACK and seg["speaker"] == author
               and self.air._matches_programme(seg, ch, key, now)
               for seg in self.store.queued_ownership(channel)):
            raise ValueError("A music break is already queued. Check radio_status and prepare the next discussion.")

    def _version(self, script_id: str, revision: int, copy: dict, now: float):
        # Freeze the reference at submission, never the private words.
        turn = self._shared_turn(script_id, copy)
        self.db.execute(
            """INSERT INTO radio_script_versions(script_id, revision, copy_json, submitted_at, review_ask_id)
               VALUES(?, ?, ?, ?, ?)""",
            (script_id, revision, json.dumps(copy, ensure_ascii=False), now, turn["id"] if turn else None),
        )
        if self.presenter_review == PresenterReview.PATCH:
            self._request_round(script_id, revision, 1, now)

    def _request_round(self, script_id: str, revision: int, round_number: int, now: float) -> None:
        self.db.execute(
            """INSERT INTO radio_script_patch_requests(script_id, revision, round, requested_at)
               VALUES(?, ?, ?, ?)""", (script_id, revision, round_number, now),
        )
        self._recall_notices(script_id, now)

    def _music_origin(self, row, copy, now):
        if not (song := copy.get("recording")):
            return None
        ch = self.air.config.station.channel(row["channel"])
        return reserve_desk.origin(self.air, ch, row["author"], song, now, prior=copy.get("music_offer"))

    def _reviewed_origin(self, row, copy, actor, now):
        origin = self._music_origin(row, copy, now)
        if origin and any(p["curator"] == actor for p in origin["proposals"]):
            raise ValueError("A curator cannot review their own selection")
        return origin

    def revise(self, actor: str | None, script_id: str, revision: int, text: str, consent: bool,
               listen_for: str | None, *, break_note: str | None = None, drop_invitation: bool = False,
               drop_listen_for: bool = False, drop_track: bool = False, replacement_track_id: str | None = None,
               allow_station_music: bool | None = None, self_review: dict | None = None,
               report: dict | None = None, script_sources: list[dict] | None = None) -> dict:
        if consent is not True:
            raise ValueError("Consent is required for the revised wording")
        now = float(self.air.clock())
        with self.store.transaction():
            row = self._pending(script_id, revision, State.CHANGES, now)
            if actor != row["author"]:
                raise ValueError("Only the author may revise a script")
            copy = json.loads(row["copy_json"])
            words = spoken(text, 480 if "newsroom" in copy or "panel_reply" in copy else 600)
            if reply := copy.get("panel_reply"):
                if reply["backchannel"] is not None:
                    Backchannel.parse(reply["backchannel"], words)
                # A prior answer can arrive while the author is rewriting.
                # Keep both the earlier and newly available dependencies.
                ask = self.store.get_panel_ask(reply["ask_id"])
                sources = self.air.private_reply_sources(ask, now)
                reply["sources"] = list(dict.fromkeys([*reply["sources"], *sources]))
            if "{song}" in words or "{previous_song}" in words:
                raise ValueError("Write out the spoken artist and title in the revision")
            if drop_listen_for:
                if listen_for is not None:
                    raise ValueError("Omit listen_for when setting drop_listen_for=true")
                if copy["listen_for"] is None:
                    raise ValueError("This draft has no listening cue to remove")
                cue = None
            else:
                cue = spoken(listen_for, 180) if listen_for is not None else copy["listen_for"]
            replacing = replacement_track_id is not None
            wants_another = row["decision"] == Verdict.RESELECT
            copy.pop("same_recording", None)
            if drop_track:
                if wants_another or not copy["track_id"] or copy["request_id"]:
                    raise ValueError("Only a regular rewrite of a presenter pick may drop its song")
                if replacing or listen_for is not None or allow_station_music:
                    raise ValueError("Omit song options when setting drop_track=true")
                copy = _without_track(copy)
                cue = None
            elif replacing:
                if not copy["track_id"] or copy["request_id"]:
                    raise ValueError("Only a presenter's own pick can be replaced")
                if not break_note:
                    raise ValueError("Explain the replacement in a new break_note")
                self._check_music_choice(allow_station_music)
                channel = row["channel"]
                track = self.store.get_track(replacement_track_id)
                if not track or replacement_track_id == copy["track_id"]:
                    raise ValueError("Choose another recording from the verified catalogue")
                ch = self.air.config.station.channel(channel)
                key = self.air._programme_key(ch, now)
                if key is None:
                    raise ValueError("The programme has ended")
                self.air._check_music_turn(ch, key, now)
                self.check_unreserved(channel, replacement_track_id, now, replacing_script=script_id)
                # The rejected recording's cue and fallback permission belong to that revision.
                if listen_for is None:
                    cue = None
                copy.pop("allow_station_music", None)
                copy.update(track_id=replacement_track_id, recording=_recording(track), listen_for=None)
                copy.pop("music_offer", None)
                copy.pop("same_recording", None)
            elif wants_another:
                raise ValueError("The editor asks for another song. Send replacement_track_id with a new break_note")
            if proposal := self._music_origin(row, copy, now):
                copy["music_offer"] = proposal
            if cue is not None and not copy["track_id"]:
                raise ValueError("listen_for requires a track")
            note = plain(break_note, PRIVATE_NOTE_MAX) if break_note is not None else copy.get("break_note")
            # A presenter can first designate the original during revision.
            # Keep an omitted choice distinct from an explicit refusal of music.
            prior = copy.get("allow_station_music")
            fallback = prior if allow_station_music is None else allow_station_music
            if not copy["track_id"] or copy["request_id"]:
                if fallback:
                    raise ValueError("Station alternatives require a song without a listener request")
                fallback = prior
            review_changed = self_review is not None and self_review != copy.get("self_review")
            prior_report = copy.get("panel_report")
            if report is not None:
                if not prior_report:
                    raise ValueError("Only a sourced opening can revise its panel_report")
                today = datetime.fromtimestamp(now, self.air.config.station.tz()).date()
                copy["panel_report"] = checked_reference(report, today, "published_on")
            prior_sources = copy.get("script_sources")
            if script_sources is not None:
                if reply or "newsroom" in copy:
                    raise ValueError("Only a presenter draft can take script_sources")
                today = datetime.fromtimestamp(now, self.air.config.station.tz()).date()
                copy.pop("script_sources", None)
                if script_sources:
                    copy["script_sources"] = [checked_reference(source, today, "checked_on")
                                              for source in script_sources]
            if drop_invitation:
                if not copy.get("ask_guest"):
                    raise ValueError("This draft has no guest invitation to remove")
                # The previous revision keeps its full proposal. A new review
                # covers the changed intent even when the closing words fit.
                copy["ask_guest"] = copy["question"] = None
            elif (not drop_track and not replacing and not review_changed and prior_report == copy.get("panel_report")
                  and prior_sources == copy.get("script_sources")
                  and (words, cue, note, fallback) == (
                      copy["text"], copy["listen_for"], copy.get("break_note"), prior,
                  )):
                raise ValueError("Submit changed wording for the revision")
            if note is not None:
                copy["break_note"] = note
            if reply:
                self._reply_note(ask, copy, self_review, now)
            elif self_review is not None:
                if "newsroom" in copy:
                    raise ValueError("Self-review is available on presenter and guest scripts only")
                self._check_self_review(row["channel"], row["author"], self_review, now)
                copy["self_review"] = self_review
            elif drop_track or replacing or drop_invitation:
                # Keep the original intention on the version it described.
                copy.pop("self_review", None)
            updated_copy = {**copy, "text": words, "listen_for": cue}
            if fallback != prior:
                updated_copy["allow_station_music"] = fallback
            updated_copy.pop("repeat_of_ask_id", None)
            if previous := self.previous_exchange(actor, row["channel"], updated_copy, now):
                updated_copy["repeat_of_ask_id"] = previous["ask_id"]
            if self._matching_submission(
                row["channel"], row["programme"], row["author"], updated_copy, now, revising=script_id,
            ):
                raise ValueError("This story already has another draft. Read radio_scripts and use "
                                 "radio_script_cancel on the redundant draft, or change the wording.")
            if row["decision"] is None:
                self._rejoin_song_slot(row, updated_copy, now)
            self._version(script_id, revision + 1, updated_copy, now)
            self.db.execute("UPDATE radio_scripts SET state=?, revision=? WHERE script_id=?",
                            (State.REVIEW, revision + 1, script_id))
            updated = self._get(script_id)
            if self._first(row["programme"], editor=True) == script_id:
                self._signal(updated, SignalKind.SCRIPT_REVIEW, now)
            else:
                self._wake_next(row["programme"], now)
            if "panel_reply" not in copy:
                self._retire_calls(updated, now)
            result = self._summary(updated)
        if "newsroom" not in copy and "panel_reply" not in copy:
            self.air.host_copy_submitted(row["channel"], row["author"], now)
        return result

    def cancel(self, actor: str | None, script_id: str, revision: int) -> dict:
        with self.store.transaction():
            row = self._get(script_id)
            if actor not in (None, row["author"]):
                raise ValueError("Only the author or operator may cancel a script")
            if row["revision"] != revision or State(row["state"]) not in (State.REVIEW, State.CHANGES):
                raise ValueError("Script already closed or revision changed")
            self._withdraw(row)
            self._wake_next(row["programme"], float(self.air.clock()))
            return self._summary(self._get(script_id))

    def _withdraw(self, row: dict, reason: str = "withdrawn"):
        copy = row if "copy_json" in row.keys() else self._get(row["script_id"])
        self._forget_unread(copy)
        if reply := json.loads(copy["copy_json"]).get("panel_reply"):
            self.store._withdraw_question(reply["ask_id"], reason, float(self.air.clock()))
        self.db.execute("UPDATE radio_scripts SET state=?, cancellation_reason=? WHERE script_id=?",
                        (State.CANCELLED, reason, row["script_id"]))
        now = float(self.air.clock())
        self.db.execute(
            """UPDATE radio_script_verdicts SET outcome='dropped', settled_at=?, request_json=NULL
               WHERE script_id=? AND settled_at IS NULL""", (now, row["script_id"]),
        )
        self._recall_notices(row["script_id"], now)

    def _recall_notices(self, script_id: str, now: float):
        self.db.execute(
            """UPDATE signals SET delivered_at=?, receipt_id='superseded'
               WHERE coalesce_key=? AND delivered_at IS NULL AND terminal_error IS NULL""",
            (now, f"script:{script_id}"),
        )

    def pending_channels(self) -> set[str]:
        rows = self.db.execute("SELECT DISTINCT channel FROM radio_scripts WHERE state IN (?, ?)",
                               (State.REVIEW, State.CHANGES))
        return {row["channel"] for row in rows}

    def cancel_channel_queue(self, channel: str) -> int:
        """Retire unsent copy and the queue atomically. Keep actual appearances."""
        with self.store.transaction():
            for row in self.db.execute(
                """SELECT s.script_id FROM radio_scripts s
                   LEFT JOIN segments v ON v.id=s.voice_segment_id
                   WHERE s.channel=? AND (s.state IN (?, ?) OR (s.state=? AND v.status=? AND v.started_at IS NULL))""",
                (channel, State.REVIEW, State.CHANGES, State.QUEUED, SegmentStatus.QUEUED),
            ).fetchall():
                self._withdraw(row, "channel_stopped")
            return self.store.cancel_queued(channel)

    def next_song_reserved(self, channel: str, *, replacing_script: str | None = None,
                           excluding: tuple[str, ...] = (), for_fill: bool = False, for_request: bool = False) -> bool:
        """An edit can reverse a temporary mismatch. Only actual withdrawal frees the slot.

        With `for_request` only another listener's song counts. The presenter's own pick airs after it.
        With `for_fill` an approved song without audio does not count: a station song can cover its wait
        if it is over by `fill_deadline`.
        """
        if self.store.mode() != PlaybackMode.LIVE:
            return False
        # With timed notices a station song covers the wait. It does not take the presenter's slot.
        if self.store.queued_song(channel, station_songs=not self.air.config.station.timed_minutes,
                                  requested_only=for_request, excluding=excluding):
            return True
        rows = self.db.execute(
            """SELECT s.state, v.decision FROM radio_scripts s JOIN radio_script_versions v USING(script_id, revision)
               WHERE s.channel=? AND (s.state=? OR (s.state=? AND (v.decision IS NOT NULL OR EXISTS (
                   SELECT 1 FROM radio_script_patch_rounds p
                    WHERE p.script_id=s.script_id AND p.revision=s.revision AND p.settled_at IS NULL))))
                 AND json_extract(v.copy_json, '$.track_id') IS NOT NULL
                 AND s.script_id IS NOT ? AND (NOT ? OR json_extract(v.copy_json, '$.request_id') IS NOT NULL)""",
            (channel, State.REVIEW, State.CHANGES, replacing_script, for_request),
        )
        return any(not (for_fill and self._awaiting_recording(row)) for row in rows)

    def _check_song_slot(self, channel: str, *, for_request: bool, replacing_script: str | None = None) -> None:
        if self.next_song_reserved(channel, replacing_script=replacing_script, for_request=for_request):
            raise Refusal("next_song_reserved",
                          "Another listener's song is already in review or queued. Leave this request pending "
                          "until that song starts or is withdrawn." if for_request else
                          "The next song is already in review or queued. Check radio_scripts and radio_status. "
                          "Choose another after it starts or is withdrawn. A listener's song can be submitted now.")

    def _rejoin_song_slot(self, row: dict, copy: dict, now: float) -> None:
        # The draft retains its own recording and request, but an unanswered
        # round released the next slot. Claim it again under the writer lock.
        if copy.get("track_id") is None:
            return
        station = self.air.config.station
        channel = row["channel"]
        requested = copy.get("request_id") is not None
        show = station.channel(channel).current_show(now, station.tz())[0]
        if station.one_song_ahead or (requested and show and show.review_music_breaks):
            self._check_song_slot(channel, for_request=requested, replacing_script=row["script_id"])

    def check_unreserved(self, channel: str, track_id: str, now: float, *, replacing_script: str | None = None,
                         for_request: bool = False):
        if self.air.config.station.one_song_ahead:
            self._check_song_slot(channel, for_request=for_request, replacing_script=replacing_script)
        if track_id in self.reserved_tracks(channel, now, but=replacing_script):
            if self.air.config.station.song_cooldown_hours:
                raise ValueError("This song is reserved or has aired recently on this channel. Choose a different song.")
            if self.air.config.station.one_play_per_day:
                raise ValueError("This song is reserved or has aired today on this channel. Choose a different song.")
            raise ValueError("This song has a pending or queued introduction. Check radio_scripts before playing it.")

    def reserved_requests(self, channel: str, now: float, *, only: str | None = None,
                          include_queued: bool = True, submitted_since: float | None = None,
                          for_fill: bool = False, view: PanelQueue = LIVE_QUEUE) -> set[str]:
        # On speech-only copy the voice owns the request.
        rows = self.db.execute(
            f"""WITH active(id) AS (
                   {_SONG_SCRIPT_IDS}
                   UNION
                   SELECT s.rowid FROM segments seg INDEXED BY idx_segments_queue
                   CROSS JOIN radio_scripts s INDEXED BY idx_radio_scripts_voice ON s.voice_segment_id=seg.id
                   WHERE seg.channel=?1 AND seg.status=?4 AND s.track_segment_id IS NULL
               )
               SELECT s.channel, s.author, s.programme, s.state, v.copy_json, v.decision,
                      coalesce(s.track_segment_id, s.voice_segment_id) AS reserved_segment,
                      json_extract(v.copy_json, '$.request_id') AS request_id
               FROM active CROSS JOIN radio_scripts s ON s.rowid=active.id
               CROSS JOIN radio_script_versions v USING(script_id,revision)
               WHERE s.channel=?1 AND json_type(v.copy_json, '$.request_id')='text'
                 AND (?5 IS NULL OR json_extract(v.copy_json, '$.request_id')=?5)
                 AND (?6 OR s.state IN (?2,?3))
                 AND (?7 IS NULL OR (SELECT f.submitted_at FROM radio_script_versions f
                                     WHERE f.script_id=s.script_id AND f.revision=1) >= ?7)""",
            (channel, State.REVIEW, State.CHANGES, SegmentStatus.QUEUED, only, include_queued, submitted_since),
        )
        skipped = frozenset(view.skipped)
        return {row["request_id"] for row in rows
                if not (row["state"] == State.QUEUED and row["reserved_segment"] in skipped)
                and not (for_fill and self._awaiting_recording(row))
                and self._current(row, now, view=view)}

    def has_reserved_request(self, channel: str, now: float, *, include_queued: bool = True,
                             submitted_since: float | None = None, for_fill: bool = False,
                             view: PanelQueue = LIVE_QUEUE) -> bool:
        """With `for_fill` an approved answer without audio does not count, as in `next_song_reserved`."""
        ids = self.reserved_requests(channel, now, include_queued=include_queued,
                                     submitted_since=submitted_since, for_fill=for_fill, view=view)
        return any(self._request_pending(rid) for rid in ids)

    def fill_deadline(self, channel: str, now: float, *, whole_picks: bool = False) -> float:
        """When the station's own material must be over to leave every approved copy without audio its airtime.

        The end of the programme can cut the presenter's own pick short, so only `whole_picks` counts its song.
        """
        return min((self._latest_start(row, now, whole_picks) for row in self._unrecorded(channel)), default=math.inf)

    @staticmethod
    def _speech_budget(copy: dict) -> float:
        return len(copy["text"]) / SLOWEST_SPEECH_CHARS_PER_SECOND + SPEECH_PADDING_SECONDS + AIR_TICK_SECONDS

    def preferred_pick_start(self, channel: str, now: float) -> float:
        """Leave time for spoken lines ahead of the first presenter pick under review."""
        lead = 0.0
        for row in self._in_line(self._judged_host_copies(channel)):
            copy = json.loads(row["copy_json"])
            if self._stale_reason(row, copy, now):
                continue
            if (copy.get("request_id") or copy.get("music_offer") or copy.get("thread_id")
                    or copy.get("ask_guest")):
                return math.inf
            if copy.get("recording"):
                if row["state"] != State.REVIEW:
                    return math.inf
                return self._latest_start(row, now, whole_picks=True) - lead
            lead += self._speech_budget(copy)
        return math.inf

    @staticmethod
    def _latest_start(row: Row, now: float, whole_picks: bool) -> float:
        """The last moment this copy can start and still keep its airtime.

        The words have no recording to measure, so their length is an estimate. It can pass
        while the real recording would still fit, so the limit holds until the song alone is too long.
        """
        copy = json.loads(row["copy_json"])
        offer = copy.get("music_offer")
        end = offer["deadline"] if offer else json.loads(row["context_json"]).get("end")
        if end is None:
            return math.inf  # A continuous channel has no deadline.
        words = ScriptDesk._speech_budget(copy)
        song = copy["recording"]["seconds"] if copy["recording"] else 0
        if offer or copy["request_id"]:
            if now > end - song:
                return math.inf  # This song plays whole or not at all. Nothing is left to protect.
        elif not whole_picks:
            song = 0
        return end - song - words

    def check_request_available(self, channel: str, request_id: str, now: float):
        if self.reserved_requests(channel, now, only=request_id):
            raise ValueError("A script is already handling that request")

    def _check_request(self, request_id: str):
        if not self._request_pending(request_id):
            raise ValueError("The listener request has already been handled")

    def _next_start(self, channel: str, now: float) -> float:
        current = self.store.current_segment(channel)
        return self.air.music.next_handoff(current, now)

    def reconcile(self, channel: str, now: float) -> str | None:
        """Cancel stale work and identify the host waiting on the current review."""
        # Check approved pairs while the current song can still cover a rewrite.
        pending = self.db.execute(
            self._QUEUED + " WHERE line.channel=? AND line.status='queued' AND s.state='queued'",
            (channel,),
        ).fetchall()
        if pending:
            start = self._next_start(channel, now)
            for row in pending:
                if reason := self._queue_reason(row, now, start_at=start):
                    with self.store.transaction():
                        self._cancel_pair(row, reason, now)
        rows = self.db.execute(
            """SELECT s.*, v.copy_json, v.submitted_at, v.reviewed_at, v.decision, v.feedback, v.review_event_id
               FROM radio_scripts s JOIN radio_script_versions v USING(script_id,revision)
               WHERE s.channel=? AND s.state IN (?,?) ORDER BY s.rowid""", (channel, State.REVIEW, State.CHANGES),
        ).fetchall()
        stale = []
        hosts = []
        for row in rows:
            copy = json.loads(row["copy_json"])
            reason = self._stale_reason(row, copy, now)
            if not reason and self._awaiting_recording(row):
                reason = self._cast_reason(row, copy, now) or self._recording_reason(row, copy)
            if reason:
                stale.append((row, reason))
            elif ("newsroom" not in copy and "panel_reply" not in copy
                  and (row["state"] != State.CHANGES or row["decision"] is not None)):
                hosts.append(row)
        if stale:
            with self.store.transaction():
                for row, reason in stale:
                    self._withdraw(row, reason)
                for programme in {r["programme"] for r, _ in stale}:
                    self._wake_next(programme, now)
        self._recover_review(channel, now, rows)
        return self._waiting_host(next(iter(self._in_line(hosts)), None), now)

    def _stale_reason(self, row: dict, copy: dict, now: float, *, admitted_voice: str | None = None) -> str | None:
        if not self._current(row, now):
            return "programme_changed"
        pending = row["state"] in (State.REVIEW, State.CHANGES)
        if pending and not copy.keys() <= STORED_COPY:
            return "draft_format_changed"
        if (copy.get("excerpt_id") and (pending or row["started_at"] is None)
                and not self.air.briefs.current_excerpt(row["channel"], row["author"], copy["excerpt_id"], now)):
            return "excerpt_withdrawn"
        if ("repeat_of_ask_id" in copy and (pending or row["started_at"] is None)
                and not self.previous_exchange(row["author"], row["channel"], copy)):
            return "panel_exchange_changed"
        if "newsroom" in copy:
            item = self._news_item(copy["newsroom"], row["script_id"])
            if not item:
                return "newsroom_closed"
            deadline = self.store.news_deadline(item)
            if deadline is not None and now >= deadline:
                return "newsroom_closed"
        if self._track(copy) != copy["recording"]:
            return "recording_changed"
        if "music_offer" in copy:
            if not self.air.reserve._playable(self.air, [copy["track_id"]]):
                return "recording_changed"
            if pending and not self._fits_offer(copy, now, None):
                return "intro_too_late"
        if pending and copy["track_id"] and self.played_recently(row["channel"], copy["track_id"], now):
            return self._repeat_reason()
        if pending and copy.get("previous_segment_id"):
            # Commit runs after inserting this voice inside the same transaction.
            current = self.store.current_segment(row["channel"])
            first = self.store.next_queued(row["channel"])
            if (not current or current["id"] != copy["previous_segment_id"]
                    or current["ends_at"] is None or now >= current["ends_at"]
                    or (first and first["id"] != admitted_voice)):
                return "previous_song_changed"
        # thread_current may itself inspect queued scripts.
        if pending and copy.get("thread_id") and "panel_reply" not in copy:
            ch = self.air.config.station.channel(row["channel"])
            if not self.air.thread_current(copy["thread_id"], ch, now):
                return "panel_context_changed"
            # A reconnect can advance the same conversation during review.
            if reply_id := copy.get("panel_reply_id"):
                latest = self.store.thread_meta(copy["thread_id"])
                if not latest or latest["reply_segment_id"] != reply_id:
                    return "panel_context_changed"
                reply = self.store.get_segment(reply_id)
                if not reply or (reply["status"] == SegmentStatus.FINISHED
                                 and not self._return_to_reply(row["channel"], copy, now)):
                    return "panel_context_changed"
        if copy["request_id"] and not self._request_pending(copy["request_id"]):
            return "request_handled"
        return None

    @staticmethod
    def _fits_voice(row: dict, voice: dict, now: float, *, handoff: bool, requested_seconds: float = 0.0) -> bool:
        # A last word can land on the cut. A guest or a song still needs a tick to start.
        deadline = json.loads(row["context_json"]).get("end")
        finish = now + voice["duration"]
        return deadline is None or ((not handoff or finish + AIR_TICK_SECONDS < deadline)
                                    and finish + requested_seconds <= deadline)

    @staticmethod
    def _fits_offer(copy: dict, start: float, intro: float | None) -> bool:
        # At the second cut the introduction has aired. Even a late tick
        # must leave room for the entire recording before the original end.
        if intro is not None:
            start += intro + AIR_TICK_SECONDS
        return start + copy["recording"]["seconds"] <= copy["music_offer"]["deadline"]

    def needs_previous_song(self, segment_id: str) -> bool:
        """Only a reviewed back announcement must immediately follow the last song."""
        return self.db.execute(
            """SELECT 1 FROM radio_scripts s JOIN radio_script_versions v USING(script_id, revision)
               WHERE s.voice_segment_id=? AND json_extract(v.copy_json, '$.previous_segment_id') IS NOT NULL""",
            (segment_id,),
        ).fetchone() is not None

    def _request_pending(self, request_id: str) -> bool:
        request = self.store.get_listener_request(request_id)
        return bool(request and request["status"] == RequestStatus.PENDING)

    _QUEUED = """SELECT s.*, v.copy_json, v.submitted_at, line.duration, line.started_at,
                        line.status AS voice_status, line.created_at AS queued_at
                 FROM radio_scripts s JOIN radio_script_versions v USING(script_id,revision)
                 JOIN segments line ON line.id=s.voice_segment_id"""

    def _queued(self, segment_id: str):
        return self.db.execute(
            self._QUEUED + " WHERE s.voice_segment_id=? OR s.track_segment_id=?",
            (segment_id, segment_id),
        ).fetchone()

    def has_pending_song_request(self, channel: str, segment_id: str) -> bool:
        if self.store.has_pending_request(channel, segment_id):
            return True
        # Older approved pairs linked the request only at start_item.
        row = self._queued(segment_id)
        if not row or row["channel"] != channel or row["track_segment_id"] != segment_id:
            return False
        request = json.loads(row["copy_json"]).get("request_id")
        return bool(request and self._request_pending(request))

    def approved_host_pick(self, line: dict, song: dict) -> bool:
        """Tie the queued recording to this reviewed introduction, excluding listener and guest turns."""
        row = self.db.execute(
            """SELECT v.copy_json FROM radio_scripts s JOIN radio_script_versions v USING(script_id,revision)
               WHERE s.voice_segment_id=? AND s.track_segment_id=? AND s.author=? AND s.channel=?
                 AND s.state=? AND v.decision=? AND v.reviewer<>s.author""",
            (line["id"], song["id"], line["speaker"], line["channel"], State.QUEUED, Verdict.APPROVE),
        ).fetchone()
        if not row:
            return False
        copy = json.loads(row["copy_json"])
        return (copy["track_id"] == song["track_id"] and not copy["request_id"] and not copy["ask_guest"]
                and self.store.queued_song_after(line["channel"], line["id"]) == song["id"])

    def heard_pair(self, channel: str, reply: str, now: float) -> bool:
        """A scripted reaction needs both recordings in full, even after the floor returns.

        Read the recorded lengths here. The ordinary segment view reports
        elapsed airtime and can make a cut sound complete.
        """
        return self.db.execute(
            """SELECT 1 FROM panel_asks a JOIN segments q ON q.id=a.ask_segment_id
               JOIN segments r ON r.id=a.reply_segment_id
               WHERE a.reply_segment_id=? AND a.channel=? AND q.channel=a.channel AND r.channel=a.channel
                 AND q.programme_key=r.programme_key AND q.thread_id=a.thread_id AND r.thread_id=a.thread_id
                 AND q.status='finished' AND q.duration>0 AND q.ends_at>=q.started_at+q.duration AND q.ends_at<=?
                 AND r.status='finished' AND r.duration>0 AND r.ends_at>=r.started_at+r.duration AND r.ends_at<=?""",
            (reply, channel, now, now),
        ).fetchone() is not None

    def _return_to_reply(self, channel: str, copy: dict, now: float) -> bool:
        """An approved follow-up creates a new turn. Check actual airtime at the microphone."""
        key = self.air._programme_key(self.air.config.station.channel(channel), now)
        pickup = key and self.store.panel_pickup(channel, key)
        if (not copy.get("ask_guest") and not copy.get("track_id")
                and not self.heard_pair(channel, copy["panel_reply_id"], now)):
            return False
        return bool(pickup and self.store.completed_panel_return(
            channel, pickup["ask_id"], copy["thread_id"], now, reply_id=copy["panel_reply_id"],
        ))

    def _queue_reason(self, row, now: float, *, start_at: float, starting: bool = False, commit: bool = False,
                      projected_segment: str | None = None) -> str | None:
        """Validate the pending pair without resolving the air queue recursively.

        `starting` checks the actual start. `commit` also records the news edition it airs with.
        """

        if row["state"] != State.QUEUED:
            return "withdrawn"
        copy = json.loads(row["copy_json"])
        if reason := self._stale_reason(row, copy, now):
            return reason
        if "music_offer" in copy:
            # A projection of the song itself has already charged the introduction.
            intro = (row["duration"] if row["started_at"] is None
                     and projected_segment != row["track_segment_id"] else None)
            if not self._fits_offer(copy, start_at, intro):
                return "intro_too_late"
        if row["started_at"] is not None:
            return None
        if row["voice_status"] != SegmentStatus.QUEUED:
            return "recording_unavailable"
        channel = row["channel"]
        if "newsroom" in copy:
            item = self._news_item(copy["newsroom"], row["script_id"], at=now if starting else None, commit=commit)
            if not item:
                return "newsroom_closed"
            deadline = self.store.news_deadline(item)
            until = json.loads(row["context_json"]).get("end")
            finish = start_at + row["duration"]
            if ((deadline is not None and finish > deadline) or (until is not None and finish > until)
                    or (item.get("source") and item["source"]["published_at"] > now)):
                return "bulletin_too_late"
        if starting and copy.get("panel_reply_id") and not self._return_to_reply(channel, copy, now):
            return "panel_context_changed"
        if starting and copy.get("previous_segment_id"):
            recent = self.store.recent_segments(channel, limit=1)
            if not recent or recent[0]["id"] != copy["previous_segment_id"]:
                return "previous_song_changed"
        guest = copy["ask_guest"]
        # A queued reservation can move earlier. At the actual start
        # of the introduction, the entire requested recording must fit.
        handoff = bool(row["track_segment_id"] or guest)
        song = copy["recording"] if starting and copy["request_id"] else None
        if not self._fits_voice(row, row, start_at, handoff=handoff, requested_seconds=song["seconds"] if song else 0):
            return "intro_too_late" if handoff else "no_airtime"
        return self._cast_reason(row, copy, now)

    def _cast_reason(self, row, copy: dict, now: float) -> str | None:
        """An approved copy still needs its newsreader and its guest free for this channel."""
        guest = copy["ask_guest"]
        if not guest and "newsroom" not in copy:
            return None
        station = self.air.config.station
        busy = self.air.busy_hosts(station, now, row["channel"])
        if "newsroom" in copy and row["author"] in busy:
            return "presenter_unavailable"
        if guest and (guest in busy or not station.panel_allowed(station.channel(row["channel"]), now, guest)):
            return "guest_unavailable"
        return None

    def can_queue(self, segment_id: str, now: float, *, start_at: float | None = None) -> bool:
        row = self._queued(segment_id)
        return row is None or self._queue_reason(
            row, now, start_at=now if start_at is None else start_at,
            projected_segment=segment_id if start_at is not None else None,
        ) is None

    def _cancel_pair(self, row, reason: str, now: float):
        self.db.execute(
            "UPDATE segments SET status=?, ends_at=? WHERE id IN (?,?) AND status=?",
            (SegmentStatus.CANCELLED, now, row["voice_segment_id"], row["track_segment_id"],
             SegmentStatus.QUEUED),
        )
        if row["started_at"] is None:
            self._withdraw(row, reason)

    def recover_notices(self, now: float):
        with self.store.transaction():
            # Keep the original outbox ID and retry schedule. An undelivered
            # invitation predicts the current host event before the first wake.
            pending = self.db.execute(
                """SELECT id FROM signals WHERE kind=? AND binding='script_review'
                   AND delivered_at IS NULL AND terminal_error IS NULL""",
                (SignalKind.SCRIPT_REVIEW,),
            ).fetchall()
            for signal in pending:
                self.db.execute(
                    """UPDATE radio_script_versions SET review_event_id=?
                       WHERE review_event_id=? AND decision IS NULL""",
                    (event_id(self.installation, "script_review", signal["id"]), self._prior_review_event(signal["id"])),
                )
            # Older workers cancelled the audio without withdrawing the queued receipt.
            rows = self.db.execute(
                """SELECT s.*, line.started_at FROM radio_scripts s JOIN segments line ON line.id=s.voice_segment_id
                   WHERE s.state='queued' AND line.status='cancelled'
                     AND line.started_at IS NULL AND line.created_at < ?""",
                (self.store.queue_cutoff(now),),
            ).fetchall()
            for row in rows:
                self._cancel_pair(row, "queue_expired", now)

    def cancel_unplayed(self, segment_id: str, reason: str, now: float):
        row = self._queued(segment_id)
        if row and row["state"] == State.QUEUED:
            self._cancel_pair(row, reason, now)

    def _late_live_song(self, seg: dict, start: float, until: float) -> str | None:
        # An immediate closing line can itself reach the handover.
        if seg["created_at"] < start and seg["created_at"] + seg["duration"] < until:
            song = self.store.requested_song_after(seg["channel"], seg["id"])
            if song and start + seg["duration"] + song[1] > until:
                return song[0]
        return None

    def late_request_after(self, seg: dict, start: float, until: float) -> str | None:
        """Project only the request deadline, without starting or withdrawing the pair."""
        row = self._queued(seg["id"])
        if row is None:
            return self._late_live_song(seg, start, until)
        # Older approved requests can have no listener-to-segment link yet.
        if row["track_segment_id"]:
            copy = json.loads(row["copy_json"])
            if copy["request_id"] and not self._fits_voice(
                    row, row, start, handoff=True, requested_seconds=copy["recording"]["seconds"]):
                return row["track_segment_id"]
        return None

    def _repeat_cut(self, seg: dict, now: float) -> tuple[str, ...] | None:
        """The segments a song repeat limit cancels with this item, or None when it may air.

        The operator may have enabled rotation while an introduction was
        waiting. Cancel the pair before announcing an unavailable song. With
        timed notices the reserve applied the rotation when it chose its song,
        and may have returned one early because nothing fresh was left.
        """
        station = self.air.config.station
        if not station.limits_song_repeats or (station.timed_minutes and self.store.station_songs([seg["id"]])):
            return None
        channel = seg["channel"]
        song = self.store.song_for_intro(channel, seg["id"]) if seg["kind"] == SegmentKind.VOICE else None
        track_id = song[1] if song else seg["track_id"]
        if not track_id or not self.played_recently(channel, track_id, now):
            return None
        return (seg["id"], song[0]) if song else (seg["id"],)

    def _start_cut(self, seg: dict, row: Row | None, now: float, *, until: float | None,
                   commit: bool) -> _CancelScript | _CancelSegments | None:
        """The same repeat limits, listener deadlines and approved script at the actual cut."""
        if (repeated := self._repeat_cut(seg, now)) is not None:
            return _CancelScript(self._repeat_reason()) if row else _CancelSegments(repeated)
        if row is None:
            if (until is not None and seg["kind"] == SegmentKind.VOICE
                    and (song := self._late_live_song(seg, now, until))):
                return _CancelSegments((seg["id"], song))
        elif reason := self._queue_reason(row, now, start_at=now, starting=True, commit=commit):
            return _CancelScript(reason)
        return None

    def start_refusal(self, seg: dict, now: float, *, until: float | None) -> QueueRemoval | None:
        cut = self._start_cut(seg, self._queued(seg["id"]), now, until=until, commit=False)
        return cut.removal if cut else None

    def start_item(self, seg: dict, now: float, *, until: float | None) -> dict | None:
        """Check the exact queue item inside the station's playout transaction."""
        channel = seg["channel"]
        row = self._queued(seg["id"])
        cut = self._start_cut(seg, row, now, until=until, commit=True)
        if isinstance(cut, _CancelSegments):
            for segment_id in cut.ids:
                self.store.finish_segment(segment_id, SegmentStatus.CANCELLED, now)
            return None
        if row is None:
            return self.store.start_segment(seg["id"], now, until=until)
        if isinstance(cut, _CancelScript):
            self._cancel_pair(row, cut.reason, now)
            return None
        copy = json.loads(row["copy_json"])
        voice = seg["id"] == row["voice_segment_id"]
        guest = copy["ask_guest"]
        request = copy["request_id"]
        started = self.store.start_segment(seg["id"], now, until=until)
        if started and "newsroom" in copy:
            source = copy["newsroom"]
            if "id" in source:
                updated = self.store.update_newsroom_item(
                    source["id"], status=NewsroomStatus.AIRED, handled_by=row["author"],
                    spoken_text=started["text"], aired_segment_id=started["id"], now=now,
                )
                if not updated:
                    raise ValueError("This newsroom item is already closed")
                if source.get("edition"):
                    self.store.record_news_script(source["id"], started["text"], now)
            else:
                # A new prepared bulletin is private until its approved words air.
                self.store.create_newsroom_item(
                    channel=channel, author=source["author"], kind=NewsroomKind(source["kind"]),
                    title=source["title"], priority=source["priority"], body=started["text"],
                    spoken_text=started["text"], status=NewsroomStatus.AIRED, handled_by=row["author"],
                    aired_segment_id=started["id"], now=now,
                )
        elif started and voice and guest and not self.store.question_for_segment(started["id"]):
            self.air._announce(started, guest, copy["question"], now)
        # Earlier queues did not link the request until its segment started.
        if (started and request and (not voice or not row["track_segment_id"])
                and self._request_pending(request)):
            self.store.update_listener_request(
                request, status=RequestStatus.REPLIED if voice else RequestStatus.PLAYED,
                handled_by=row["author"], reply_segment_id=seg["id"], now=now,
            )
        return started

    def _needs_panel_feedback(self, copy: dict, note: str | None) -> bool:
        return not note and (
            "panel_reply" in copy
            or bool(copy.get("ask_guest") and self.air.config.station.review_prepared_replies)
        )

    def _recording_reason(self, row: dict | Row, copy: dict) -> str | None:
        """Permanent pre-recording prerequisites for an approved script without audio."""
        station = self.air.config.station
        if self._needs_panel_feedback(copy, row["feedback"]):
            return PermanentRefusalCode.REVIEW_POLICY_CHANGED.value
        guest = copy.get("ask_guest")
        if guest and station.review_prepared_replies and not self.air._preparation_wired(guest):
            return PermanentRefusalCode.PREPARED_REPLY_UNWIRED.value
        source = copy.get("newsroom")
        if source is None or (row["author"] and source.get("kind") == NewsroomKind.BULLETIN):
            try:
                self.air.speaker_voice(row["author"])
            except ValueError:
                return PermanentRefusalCode.SPEECH_RENDERER_UNAVAILABLE.value
        return None

    def _check_panel_feedback(self, copy: dict, note: str | None):
        if self._needs_panel_feedback(copy, note):
            raise ValueError("Explain what the question opens, what the answer adds, or what needs rewriting.")

    async def review(self, actor: str | None, script_id: str, revision: int, verdict: Verdict,
                     feedback: str | None, suggestion: str | None, grant: str | None, mark_effect, *,
                     verified_excerpt_id: str | None = None, verified_source: bool = False) -> dict:
        now = float(self.air.clock())
        with self.store.transaction():
            row = self._pending(script_id, revision, State.REVIEW, now)
            submitted = json.loads(row["copy_json"])
            source = submitted.get("newsroom")
            reply = submitted.get("panel_reply")
            if source and not self._news_item(source, script_id):
                raise ValueError("This newsroom item is already closed")
            if (not self._independent(actor, row["author"], source)
                    or not grant or grant != row["review_event_id"]):
                raise ValueError("Only an independent Patchbay recipient for this revision can review it")
            self._reviewed_origin(row, submitted, actor, now)
            note = plain(feedback, PRIVATE_NOTE_MAX) if feedback is not None else None
            self._check_panel_feedback(submitted, note or row["feedback"])
            expected = submitted.get("excerpt_id") if verdict == Verdict.APPROVE else None
            if verified_excerpt_id != expected:
                raise ValueError("Confirm the reviewed excerpt ID only when approving its exact script")
            if expected:
                excerpt = self.air.briefs.current_excerpt(row["channel"], row["author"], expected, now)
                if not excerpt or actor == excerpt["prepared_by"]:
                    raise ValueError("The excerpt needs a reviewer independent of its producer")
            if verdict == Verdict.APPROVE and _cited(submitted):
                if verified_source is not True or not note:
                    raise ValueError("Check the cited source first. Approve with verified_source=true and feedback "
                                     "or request a revision if the source does not support the words.")
            elif verified_source:
                raise ValueError("Use verified_source only to approve a cited draft")
            if verdict == Verdict.RESELECT and (
                    not submitted.get("recording") or submitted.get("request_id") or source or reply):
                raise ValueError("Only a presenter song without a listener request can be reselected")
            if verdict in (Verdict.REVISE, Verdict.RESELECT):
                if not note:
                    raise ValueError("Give the author a specific reason for the rewrite")
                example = spoken(suggestion, 480 if source or reply else 600) if suggestion is not None else None
                self.db.execute(
                    """UPDATE radio_script_versions SET reviewer=?, decision=?, feedback=?, suggestion=?, reviewed_at=?
                       WHERE script_id=? AND revision=?""", (actor, verdict, note, example, now, script_id, revision),
                )
                self.db.execute("UPDATE radio_scripts SET state=? WHERE script_id=?", (State.CHANGES, script_id))
                self._signal(row, SignalKind.SCRIPT_CHANGES, now)
                if self._first(row["programme"], editor=True) != script_id:
                    # A listener's song does not wait for this rewrite.
                    self._wake_next(row["programme"], now)
                result = self._summary(self._get(script_id))
            elif suggestion is not None:
                raise ValueError("Suggested wording requires a revision and fresh host consent")
            self._forget_unread(row)  # A decision may still be rendering across the handoff.
        if verdict in (Verdict.REVISE, Verdict.RESELECT):
            mark_effect()
            return result
        approval = Approval(script_id, revision, actor, grant, note)
        if self._awaiting_recording(row) or self._first(row["programme"]) != script_id:
            # Approving again asks for the next attempt now. The pause may have grown long.
            self._keep_approval(approval)
            mark_effect()
            return self._summary(self._get(script_id))
        try:
            await self._record(row, approval, mark_effect)
        except SpeechUnavailable as exc:
            retake = self._keep_approval(approval)
            retake.refusal = str(exc)
            self._postpone(retake)
            mark_effect()
        return self._summary(self._get(script_id))

    async def _record(self, row: dict, approval: Approval, mark_effect: Callable[[], None] | None = None,
                      *, turn: _Booth | None = None) -> None:
        """Speak one approved revision and queue it.

        Synthesis happens outside SQLite. The playout transaction re-checks the exact
        version and programme, including any concurrent cancellation.
        """
        copy = json.loads(row["copy_json"])
        source, reply = copy.get("newsroom"), copy.get("panel_reply")
        if self.store.mode() != PlaybackMode.LIVE or self._track(copy) != copy["recording"]:
            raise ValueError("Cannot queue this recording or programme. Check radio_scripts.")
        if copy["request_id"]:
            self._check_request(copy["request_id"])
        if reply:
            result = await self.air.panel_reply(
                actor=row["author"], ask_id=reply["ask_id"], decision=ReplyDecision.ACCEPT,
                consent=True, text=copy["text"], callout_guest=reply["callout_guest"],
                backchannel=reply["backchannel"], share_for_review=reply["share_for_review"],
                approval=approval, mark_effect=mark_effect,
            )
        elif source:
            async with nullcontext(turn) if turn else self.air._host_turn(row["channel"], None) as turn:
                item = self._news_item(source, row["script_id"])
                if not item:
                    raise ValueError("This newsroom item is already closed")
                result = await self.air.air_newsroom_item(
                    item=item if "id" in source else None, create_spec=None if "id" in source else item,
                    actor=row["author"], consent=True, spoken_text=copy["text"],
                    verified_source=bool(source.get("edition")), approval=approval, turn=turn, mark_effect=mark_effect,
                )
        else:
            result = await self.air.speak(
                actor=row["author"], channel=row["channel"], consent=True,
                **{key: copy[key] for key in AIRED_COPY if key in copy},
                approval=approval, turn=turn, mark_effect=mark_effect,
            )
        if result.get("rehearsal"):
            raise ValueError("The station is rehearsing. No decision was committed.")

    def _keep_approval(self, approval: Approval) -> _Retake:
        """The decision stands without audio. The station clock records the copy later."""
        now = float(self.air.clock())
        with self.store.transaction():
            # This is a decision from an invited editor. Another recipient
            # of that invitation may add feedback before recording starts.
            row = self._pending(approval.script_id, approval.revision, State.REVIEW, now)
            decision = self._recording_approval(row)
            status = RecordingStatus(decision["status"])
            if not self._can_decide(row, approval, decision):
                raise ValueError("The programme, recording or approved copy changed")
            self._approval_origin(row, approval, status, now)
            # Approving again without a word leaves the first decision as it is.
            if approval.feedback or not self._awaiting_recording(row):
                self._save_approval(approval, now)
        # A new entry is due at once. An attempt under way puts its own pause on the old one.
        retake = self._retakes.setdefault(row["channel"], {})[approval.script_id, approval.revision] = _Retake()
        return retake

    def _save_approval(self, approval: Approval, now: float) -> None:
        self.db.execute(
            """UPDATE radio_script_versions SET reviewer=?, decision=?, feedback=?, reviewed_at=?
               WHERE script_id=? AND revision=?""",
            (approval.reviewer, Verdict.APPROVE, approval.feedback, now, approval.script_id, approval.revision),
        )

    def _postpone(self, retake: _Retake) -> None:
        # An attempt can cost money or a busy computer's time even when it fails.
        retake.failed += 1
        base = self.air.config.station.speech_retry_seconds
        delay = min(retake.failed * base, max(base, MAX_SPEECH_RETRY_SECONDS))
        retake.due = float(self.air.clock()) + delay

    def _unrecorded(self, channel: str) -> list[Row]:
        """Approved copies that have no audio yet, oldest first."""
        approved = self.db.execute(
            """SELECT s.*, v.copy_json, v.review_event_id, v.reviewer
               FROM radio_scripts s JOIN radio_script_versions v USING(script_id, revision)
               WHERE s.channel=? AND s.state=? AND v.decision=? ORDER BY s.rowid""",
            (channel, State.REVIEW, Verdict.APPROVE),
        ).fetchall()
        return [row for row in approved if self._first(row["programme"]) == row["script_id"]]

    def _ready_to_record(self, channel: str, now: float) -> list[tuple[Row, Approval]]:
        """Recheck before retiring a broken approval. A pending round keeps its place."""
        while True:
            ready = []
            for row in self._unrecorded(channel):
                decision = self._recording_approval(row)
                status = RecordingStatus(decision["status"])
                if status == RecordingStatus.INVALID:
                    with self.store.transaction():
                        if (self.store.mode() != PlaybackMode.LIVE
                                or self._first(row["programme"]) != row["script_id"]
                                or self._recording_approval(row)["status"] != RecordingStatus.INVALID):
                            continue
                        self._withdraw(row, "invalid_recording_approval")
                        self._wake_next(row["programme"], now)
                    break  # The same programme can have a second approved copy.
                approval = Approval.saved(decision)
                if approval is not None and decision["copy_json"] == row["copy_json"]:
                    ready.append((row, approval))
            else:
                return ready

    def record_approved(self, channel: str, now: float) -> None:
        """Record the approved copies that have no audio yet, each at its own pace.

        The approval lasts until its copy is queued, sent back or withdrawn. `reconcile` has
        just withdrawn whatever this moment no longer allows.
        """
        rows = self._ready_to_record(channel, now)
        known = self._retakes.pop(channel, {})
        if not rows:
            return
        self._retakes[channel] = {}
        for row, approval in rows:
            key = row["script_id"], row["revision"]
            retake = self._retakes[channel][key] = known.get(key) or _Retake()
            if key not in self.recordings and now >= retake.due:
                self.recordings[key] = asyncio.create_task(self._record_again(dict(row), retake, approval))

    async def _record_again(self, row: dict, retake: _Retake, approval: Approval) -> None:
        """One attempt beside the presenter. Slow engines must not hold the microphone."""
        key = row["script_id"], row["revision"]
        try:
            current = self.check_approval(approval, float(self.air.clock()))
            await self._record(current, approval, turn=self.air._side_turn(current["channel"]))
        except (ValueError, OSError, RuntimeError, sqlite3.Error, subprocess.SubprocessError) as exc:
            if not self.air._shutting_down:
                with self.store.transaction():
                    self._refuse_retake(row, approval, retake, exc)
        finally:
            del self.recordings[key]  # First. A failed read of the settings must not block the next attempt.
            self._postpone(retake)

    def _refuse_retake(self, row: dict, approval: Approval, retake: _Retake, exc: Exception) -> None:
        """An old voice failure must not withdraw a different decision in the same revision."""
        current = self._get(row["script_id"])
        if (current["revision"] != row["revision"] or not self._awaiting_recording(current)
                or Approval.saved(self._recording_approval(current)) != approval):
            # Sent back, revised or withdrawn while the engine was at work, or queued just before this error.
            if not isinstance(exc, ValueError):
                LOG.warning("An attempt to record script %s failed after its state had changed (%s): %s",
                            row["script_id"], type(exc).__name__, exc)
            return
        if isinstance(exc, NoAirtime):
            if exc.too_long:
                # The next recording would be as long. Do not pay for it.
                self._withdraw(row, exc.code)
                self._wake_next(row["programme"], float(self.air.clock()))
                return
            retake.refusal = str(exc)
            LOG.warning("Approved script %s is not queued yet (%s): %s", row["script_id"], type(exc).__name__, exc)
            return
        if (isinstance(exc, Refusal) and not isinstance(exc, RetryableRefusal)
                and exc.code in PERMANENT_RETAKE_REFUSAL_CODES
                and self.store.mode() == PlaybackMode.LIVE and not self.air.config.last_error):
            # Only explicit permanent refusal codes (policy, wiring, or input invariants)
            # withdraw an approved script; transient synthesis races and unclassified
            # ValueError failures keep the approval awaiting recording so retry or
            # reconcile can settle them cleanly.
            LOG.warning("Withdrawing approved script %s after permanent refusal (%s): %s",
                        row["script_id"], exc.code, exc)
            self._withdraw(row, exc.code)
            self._wake_next(row["programme"], float(self.air.clock()))
            return
        retake.refusal = str(exc) if isinstance(exc, ValueError) else f"The attempt failed ({type(exc).__name__})"
        LOG.warning("Approved script %s is not queued yet (%s): %s", row["script_id"], type(exc).__name__, exc)

    def stop_recordings(self) -> asyncio.Future[list]:
        """Cancel every attempt. The caller waits for them before the store closes."""
        for task in self.recordings.values():
            task.cancel()
        return asyncio.gather(*self.recordings.values(), return_exceptions=True)

    def _track(self, copy: dict) -> dict | None:
        track_id = copy["track_id"]
        return _recording(self.store.get_track(track_id)) if track_id else None

    def _can_decide(self, row: dict, approval: Approval, decision: Row) -> bool:
        return (approval.version is None and decision["status"] in (RecordingStatus.NOT_APPROVED, RecordingStatus.INVITATION)
                and row["decision"] in (None, Verdict.APPROVE) and decision["round"] is None
                and bool(approval.event_id) and approval.event_id == row["review_event_id"]
                and approval.patch_request is None and self._independent(
                    approval.reviewer, row["author"], json.loads(row["copy_json"]).get("newsroom")))

    def check_approval(self, approval: Approval, now: float, *, admitted_voice: str | None = None) -> dict:
        row = self._pending(approval.script_id, approval.revision, State.REVIEW, now,
                            admitted_voice=admitted_voice, recording=True)
        decision = self._recording_approval(row)
        status = RecordingStatus(decision["status"])
        if status == RecordingStatus.NOT_APPROVED:
            # The first invited review may record and save the decision together.
            granted = self._can_decide(row, approval, decision)
        else:
            granted = approval == Approval.saved(decision) and decision["copy_json"] == row["copy_json"]
        if not granted:
            raise ValueError("The programme, recording or approved copy changed")
        return self._approval_origin(row, approval, status, now)

    def _approval_origin(self, row: dict, approval: Approval, status: RecordingStatus, now: float) -> dict:
        if self.store.mode() != PlaybackMode.LIVE:
            raise ValueError("The programme, recording or approved copy changed")
        copy = json.loads(row["copy_json"])
        # The station can enable review while the presenter is recording.
        if self._needs_panel_feedback(copy, approval.feedback or row["feedback"]):
            raise PermanentRefusal(
                PermanentRefusalCode.REVIEW_POLICY_CHANGED,
                "Explain what the question opens, what the answer adds, or what needs rewriting.",
            )
        row["music_offer"] = (self._music_origin(row, copy, now) if status == RecordingStatus.PATCH
                              else self._reviewed_origin(row, copy, approval.reviewer, now))
        return row

    def commit(self, approval: Approval, voice: dict, track: dict | None, now: float):
        row = self.check_approval(approval, now, admitted_voice=voice["id"])
        copy = json.loads(row["copy_json"])
        # A newly declared recording link during synthesis belongs to the
        # approval, including both later cuts. Keep the spoken copy unchanged.
        if row["music_offer"] != copy.get("music_offer"):
            copy["music_offer"] = row["music_offer"]
            self.db.execute("UPDATE radio_script_versions SET copy_json=? WHERE script_id=? AND revision=?",
                            (json.dumps(copy, ensure_ascii=False), approval.script_id, approval.revision))
        if (voice["speaker"] != row["author"] or voice["channel"] != row["channel"]
                or voice["text"] != copy["text"] or _recording(track["track"] if track else None) != copy["recording"]
                or (track["text"] if track else None) != copy["listen_for"]):
            raise ValueError("The programme, recording or approved copy changed")
        if "newsroom" in copy and not self._news_item(copy["newsroom"], row["script_id"]):
            raise ValueError("This newsroom item is already closed")
        if "music_offer" in copy and not self._fits_offer(
                copy, self._next_start(row["channel"], now), voice["duration"]):
            raise NoAirtime("The introduction and offered recording cannot finish before handover",
                            too_long=not self._fits_offer(copy, now, voice["duration"]))
        handoff = bool(track or copy.get("ask_guest"))
        if not self._fits_voice(row, voice, now, handoff=handoff):
            raise NoAirtime("There is no room for the introduction and handoff in this programme." if handoff
                            else "The recording cannot finish before handover.", too_long=True)
        if copy["request_id"]:
            self._check_request(copy["request_id"])
        if not self._awaiting_recording(row):  # The station records a decision that is already stored.
            self._save_approval(approval, now)
        self.db.execute(
            "UPDATE radio_scripts SET state=?, voice_segment_id=?, track_segment_id=? WHERE script_id=?",
            (State.QUEUED, voice["id"], track["id"] if track else None, approval.script_id),
        )
        self._signal(row, SignalKind.SCRIPT_QUEUED, now)
        self._wake_next(row["programme"], now)
