"""Private, versioned working copy for one occurrence. No path to playout."""

from __future__ import annotations

from dataclasses import dataclass
from typing import TYPE_CHECKING

from inputs import Refusal, fields, require_int, require_str
from models import ChannelConfig, SlotFormat, identity, plain, slug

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


def occurrence(air: AirEngine, ch: ChannelConfig, start: int) -> Occurrence | None:
    st = air.config.station
    if not ch.enabled or air.config.last_error:
        return None
    show, left, end = ch.current_show(start, st.tz())
    if not show or show.format is SlotFormat.READING or left != start:
        return None
    host, shift, _, _ = air.effective_host(ch, start, st.tz())
    if not host:
        return None
    # A recurring presenter's on-air row is created only at the boundary.
    # A replacement's accepted booking is already stable before the shift.
    booking = shift["programme_booking_id"] if shift and shift["host"] == host else None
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
        return version, {"author": row["author"], "prepared_at": row["created_at"],
                         "body": row["body"], "untrusted_content": True}

    def for_show(self, actor, ch, start):
        slot = occurrence(self.air, ch, start)
        if not slot:
            return {}
        st = self.air.config.station
        if not st.is_newsroom(actor) and actor != slot.host:
            if actor not in slot.panel or actor in self.air.busy_hosts(st, start, ch.id):
                return {}
        _, note = self._latest(slot)
        return {"preparation": note} if note else {}

    def _view(self, slot, version, note):
        return {"channel": slot.channel, "slot_start": slot.start, "slot_end": slot.end,
                "programme": slot.title, "host": slot.host, "panelists": list(slot.panel),
                "brief_revision": identity(slot.key, version), "preparation": note}

    def handle(self, actor, args, mark_effect):
        action = args["action"]
        required = ["action", "channel", "slot_start"]
        if action != "brief":
            required.append("brief_revision")
        if action == "prepare":
            required.append("body")
        fields(args, required)
        st = self.air.config.station
        ch = st.channel(slug(require_str(args["channel"], "channel", max_len=64), "channel"))
        start = require_int(args["slot_start"], "slot_start", minimum=0, maximum=253402128000)
        slot = occurrence(self.air, ch, start)
        now = float(self.air.clock())
        if not slot or now >= slot.end:
            raise Refusal("no_programme", "Choose the exact start of an active or upcoming hosted show")
        if actor != slot.host and not st.is_newsroom(actor):
            raise Refusal("unauthorized_host", "Only the assigned presenter and newsroom can edit working copy")
        if action == "brief":
            return self._view(slot, *self._latest(slot))

        revision = require_str(args["brief_revision"], "brief_revision", max_len=64)
        body = plain(require_str(args["body"], "body", max_len=1200), 1200) if action == "prepare" else None
        with self.store.transaction():
            version, note = self._latest(slot)
            if revision != identity(slot.key, version):
                raise Refusal("stale_brief", "Read the current programme and copy before editing")
            if body is None and note is None:
                raise Refusal("no_brief", "This programme has no copy to withdraw")
            mark_effect()
            self.store.db.execute(
                """INSERT INTO programme_briefs(channel, slot_start, version, programme, author, body, created_at)
                   VALUES (?, ?, ?, ?, ?, ?, ?)""",
                (slot.channel, start, version + 1, slot.key, actor or "operator", body, now),
            )
            return self._view(slot, *self._latest(slot))
