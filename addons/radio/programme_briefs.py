"""Private, versioned working copy for one occurrence. No path to playout."""

from __future__ import annotations

from dataclasses import dataclass
import json
import secrets
from typing import TYPE_CHECKING

from editorial import desk_binding
from inputs import Refusal, fields, require_int, require_str
from models import ChannelConfig, PlaybackMode, SignalKind, SlotFormat, StationConfig, identity, plain, slug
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
    music_editor: str | None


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
    return Occurrence(ch.id, start, end, show.title, host, show.panelists, key, show.music_editor)


class ProgrammeBriefs:
    def __init__(self, air: AirEngine):
        self.air = air
        self.store = air.store

    def _music_desk(self, st, ch, now):
        return next(self._music_desks(st, ch, now), None)

    def _music_desks(self, st, ch, now):
        if not ch.enabled or not any(show.music_editor for show in ch.shows):
            return
        # A clock correction does not rewind an observed handover. Keep
        # looking at the next real slot, including on the first read after restart.
        observed = self.store.db.execute(
            "SELECT MAX(observed_at) FROM shift_airtime WHERE channel=? AND observed_at>?", (ch.id, now),
        ).fetchone()[0]
        at = observed if observed is not None else now
        for show in ch.day_schedule(at, st.tz(), st.credits, future_only=True):
            # Keep the position even when the earlier show has no desk.
            yield self._desk_for_slot(st, ch, show["start"])

    def _desk_for_slot(self, st, ch, start):
        if not (slot := occurrence(self.air, st, ch, start)):
            return None
        editor = slot.music_editor
        # A dynamic schedule may outlive a roster change. Never redirect
        # a private desk assignment to the general station output.
        if not editor or not st.is_newsroom(editor) or not (binding := desk_binding(self.air, editor)):
            return None
        # Once prepared or withdrawn, a later copy edit or removal of
        # references must not silently commission the same work again.
        # A previous occupant's material is no longer the team's working
        # copy, even when an earlier schedule is restored later.
        boundary = self.store.db.execute(
            """SELECT version, programme FROM programme_briefs WHERE channel=? AND slot_start=?
                AND (programme<>? OR body IS NULL OR music_research_json IS NOT NULL OR research_cancelled)
                ORDER BY version DESC LIMIT 1""", (slot.channel, slot.start, slot.key),
        ).fetchone()
        if boundary and boundary["programme"] == slot.key:
            return None
        return slot, binding, identity(slot.key, editor, boundary["version"] if boundary else 0)

    def _assignments(self):
        return json.loads(self.store.get_meta("music_assignments", "{}"))

    def request_music(self):
        """Use the station's existing planning pass and durable Patchbay outbox."""
        st = self.air.config.station
        if self.air.config.last_error or self.store.mode() != PlaybackMode.LIVE:
            return
        now = float(self.air.clock())
        # Only the next show can page a desk. An earlier insertion may
        # temporarily move an unchanged commission further down the schedule.
        prior = self._assignments()
        # A bare channel key is the active assignment used by _revision.
        # Channel ids cannot contain a colon, so displaced slots can share
        # the same durable map without becoming eligible for delivery.
        by_channel = {}
        for name, (key, edition) in prior.items():
            by_channel.setdefault(name.partition(":")[0], {})[key] = edition
        active = {}
        requests = []
        for ch in st.channels:
            pending = by_channel.get(ch.id, {})
            desks = self._music_desks(st, ch, now)
            if desk := next(desks, None):
                slot, binding, key = desk
                edition = pending.pop(key, None) or secrets.token_hex(32)
                active[ch.id] = [key, edition]
                # The delivery loop can observe a passing roster change
                # between planning passes. Recover only an unsent notice.
                if self.store.needs_signal(binding, SignalKind.NEWSROOM_BRIEF, f"music_research:{edition}"):
                    requests.append((slot, binding, edition))
            if not pending:
                continue
            # Keep existing receipts only while the same occurrence
            # and editor are still eligible. Never page a later desk.
            for later in desks:
                if not later:
                    continue
                slot, _, key = later
                if edition := pending.pop(key, None):
                    active[f"{ch.id}:{slot.start}"] = [key, edition]
                    if not pending:
                        break
        if active == prior and not requests:
            return
        with self.store.transaction():
            if active != prior:
                self.store.set_meta("music_assignments", json.dumps(active))
            for slot, binding, edition in requests:
                self.store.enqueue_signal(
                    binding=binding, kind=SignalKind.NEWSROOM_BRIEF,
                    payload={"source": "editorial", "reason": "music_research", "recipient": slot.music_editor,
                             "channel": slot.channel, "slot_start": slot.start, "slot_end": slot.end,
                             "edition": edition},
                    dedup_key=f"music_research:{edition}", coalesce_key=f"music_research:{slot.channel}",
                    restore_superseded=True, now=now,
                )

    def music_current(self, st, ch, binding, payload, now):
        if not (desk := self._music_desk(st, ch, now)):
            return False
        slot, route, key = desk
        return (binding == route and slot.music_editor == payload.get("recipient")
                and self._assignments().get(ch.id) == [key, payload.get("edition")]
                and slot.start == payload.get("slot_start")
                and slot.end == payload.get("slot_end"))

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

    def _revision(self, slot, version, st, now):
        # A transfer, withdrawal, or start of playout retires the pre-show
        # assignment. Keep the team's work but require a fresh read.
        if slot.music_editor and self.store.mode() == PlaybackMode.LIVE:
            desk = self._music_desk(st, st.channel(slot.channel), now)
            assignment = self._assignments().get(slot.channel)
            if desk and desk[0] == slot and assignment and assignment[0] == desk[2]:
                return {"brief_revision": identity(slot.key, version, assignment[1]),
                        "music_editor": slot.music_editor}
        return {"brief_revision": identity(slot.key, version)}

    def _view(self, slot, version, note, st, now, *, window):
        return {"channel": slot.channel, "slot_start": slot.start, "slot_end": slot.end,
                "programme": slot.title, "host": slot.host, "panelists": list(slot.panel),
                "music_window": window,
                **self._revision(slot, version, st, now), "preparation": note}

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
            return slot, now, *self._latest(slot), st

        def window_for(note, st):
            research = note.get("music_research") if note else None
            years = research["window"]["years_ago"] if research else DEFAULT_LOOKBACK
            return music_window(start, st.tz(), args.get("years_ago", years))

        if action == "brief":
            slot, now, version, note, st = resolve()
            return self._view(slot, version, note, st, now, window=window_for(note, st))

        revision = require_str(args["brief_revision"], "brief_revision", max_len=64)
        body = plain(require_str(args["body"], "body", max_len=1200), 1200) if action == "prepare" else None
        with self.store.transaction():
            # Acquiring the SQLite writer can outlast a slot or a roster change.
            slot, now, version, note, st = resolve()
            current = self._revision(slot, version, st, now)
            if revision != current["brief_revision"]:
                raise Refusal("stale_brief", "Read the current programme and copy before editing")
            if body is None and note is None and "music_editor" not in current:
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
                research = references(args["music_sources"], window_for(note, st), author=author, at=now)
            mark_effect()
            self.store.db.execute(
                """INSERT INTO programme_briefs(channel, slot_start, version, programme, author, body,
                                               created_at, story_after_songs, music_research_json, research_cancelled)
                   VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?, ?)""",
                (slot.channel, start, version + 1, slot.key, author, body, now, story,
                 json.dumps(research, ensure_ascii=False) if research else None, int(args.get("music_sources") == {})),
            )
            saved_version, saved = self._latest(slot)
            return self._view(slot, saved_version, saved, st, now, window=window_for(saved, st))
