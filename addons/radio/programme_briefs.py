"""Private, versioned working copy for one occurrence. No path to playout."""

from __future__ import annotations

from dataclasses import dataclass
import json
from typing import TYPE_CHECKING

from inputs import Refusal, fields, require_int, require_str
from models import ChannelConfig, SlotFormat, StationConfig, identity, plain, slug
from music_research import DEFAULT_LOOKBACK, music_window, references
from shift_log import HOST_LINE_WINDOW

if TYPE_CHECKING:
    from air import AirEngine


ACTIONS = ("brief", "prepare", "withdraw_brief")


@dataclass(frozen=True)
class Occurrence:
    channel: str
    start: int
    end: int
    title: str
    host: str
    panel: tuple[str, ...]
    key: str


def occurrence(air: AirEngine, st: StationConfig, ch: ChannelConfig, start: int) -> Occurrence | None:
    if not ch.enabled or air.config.last_error:
        return None
    show, left, end = ch.current_show(start, st.tz())
    if not show or show.format is SlotFormat.READING or left != start:
        return None
    host, shift, _, _ = air.effective_host(ch, start, st.tz())
    if not host:
        return None
    # Inviting or confirming the scheduled presenter doesn't change the team.
    # For a substitute, bind the copy to that specific accepted assignment.
    booking = shift["programme_booking_id"] if shift and host != ch.active_host(start, st.tz()) else None
    key = identity("radio-brief-v1", ch.id, show.to_keeper(start, end, st.credits), st.language, host, booking)
    return Occurrence(ch.id, start, end, show.title, host, show.panelists, key)


class ProgrammeBriefs:
    def __init__(self, air: AirEngine):
        self.air = air
        self.store = air.store

    def _latest(self, slot):
        # Only consider the newest edit for this time, even across reschedules.
        row = self.store.db.execute(
            """SELECT * FROM programme_briefs WHERE channel=? AND slot_start=?
               ORDER BY version DESC LIMIT 1""", (slot.channel, slot.start),
        ).fetchone()
        version = row["version"] if row else 0
        if not row or row["programme"] != slot.key or row["body"] is None:
            return version, None
        note = {"author": row["author"], "prepared_at": row["created_at"],
                "body": row["body"], "untrusted_content": True}
        if row["story_after_songs"]:
            note["story_after_songs"] = row["story_after_songs"]
        if row["music_research_json"] is not None:
            note["music_research"] = json.loads(row["music_research_json"])
        return version, note

    def story_after_songs(self, st, ch, start, host):
        slot = occurrence(self.air, st, ch, start)
        if not slot or slot.host != host or slot.panel:
            return 0
        _, note = self._latest(slot)
        return note.get("story_after_songs", 0) if note else 0

    def for_show(self, actor, st, ch, start, *, at):
        slot = occurrence(self.air, st, ch, start)
        if not slot:
            return {}
        if not st.is_newsroom(actor) and actor != slot.host:
            if actor not in slot.panel or actor in self.air.busy_hosts(st, at, ch.id):
                return {}
        _, note = self._latest(slot)
        return {"preparation": note} if note else {}

    def _view(self, slot, version, note, *, window):
        return {"channel": slot.channel, "slot_start": slot.start, "slot_end": slot.end,
                "programme": slot.title, "host": slot.host, "panelists": list(slot.panel),
                "music_window": window,
                "brief_revision": identity(slot.key, version), "preparation": note}

    def handle(self, actor, args, mark_effect):
        action = args["action"]
        required = ["action", "channel", "slot_start"]
        if action != "brief":
            required.append("brief_revision")
        if action == "prepare":
            required.append("body")
        optional = ()
        if action == "brief":
            optional = ("years_ago",)
        elif action == "prepare":
            optional = ("story_after_songs", "music_sources", "years_ago")
            if "years_ago" in args and not args.get("music_sources"):
                raise ValueError("Use years_ago with music_sources or a brief read")
        fields(args, required, optional)
        channel = slug(require_str(args["channel"], "channel", max_len=64), "channel")
        # Leave room for the following local midnight in datetime's last year.
        start = require_int(args["slot_start"], "slot_start", minimum=0, maximum=253402128000)

        def resolve():
            st = self.air.config.station
            slot = occurrence(self.air, st, st.channel(channel), start)
            now = float(self.air.clock())
            if not slot or now >= slot.end:
                raise Refusal("no_programme", "Choose the exact start of an active or upcoming hosted show")
            if actor != slot.host and not st.is_newsroom(actor):
                raise Refusal("unauthorized_host", "Only the assigned presenter and newsroom can edit working copy")
            return slot, now, *self._latest(slot), st.tz()

        def window_for(note, tz):
            research = note.get("music_research") if note else None
            years = research["window"]["years_ago"] if research else DEFAULT_LOOKBACK
            return music_window(start, tz, args.get("years_ago", years))

        if action == "brief":
            slot, _, version, note, tz = resolve()
            return self._view(slot, version, note, window=window_for(note, tz))

        revision = require_str(args["brief_revision"], "brief_revision", max_len=64)
        body = plain(require_str(args["body"], "body", max_len=1200), 1200) if action == "prepare" else None
        with self.store.transaction():
            # Acquiring the SQLite writer can outlast a slot or a roster change.
            slot, now, version, note, tz = resolve()
            if revision != identity(slot.key, version):
                raise Refusal("stale_brief", "Read the current programme and copy before editing")
            if body is None and note is None:
                raise Refusal("no_brief", "This programme has no copy to withdraw")
            # A copy edit keeps the running order. Withdrawal and a roster
            # change retire both the words and the editorial choice.
            previous = note.get("story_after_songs", 0) if body and note else 0
            story = require_int(args.get("story_after_songs", previous), "story_after_songs",
                                minimum=0, maximum=HOST_LINE_WINDOW)
            if story and slot.panel:
                raise Refusal("invalid_input", "Use story_after_songs only for a solo presenter")
            author = actor or "operator"
            research = note.get("music_research") if body and note else None
            if "music_sources" in args:
                research = references(args["music_sources"], window_for(note, tz), author=author, at=now)
            mark_effect()
            self.store.db.execute(
                """INSERT INTO programme_briefs(channel, slot_start, version, programme, author, body,
                                               created_at, story_after_songs, music_research_json)
                   VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?)""",
                (slot.channel, start, version + 1, slot.key, author, body, now, story,
                 json.dumps(research, ensure_ascii=False) if research else None),
            )
            saved_version, saved = self._latest(slot)
            return self._view(slot, saved_version, saved, window=window_for(saved, tz))
