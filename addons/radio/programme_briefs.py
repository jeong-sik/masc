"""Private, versioned working copy for one occurrence. No path to playout."""

from __future__ import annotations

from dataclasses import dataclass
from datetime import datetime
import json
import secrets
from typing import TYPE_CHECKING

import report_excerpt

from editorial import desk_binding
from inputs import Refusal, fields, require_int, require_str
from models import (ChannelConfig, PlaybackMode, SegmentKind, SignalKind, SlotFormat, StationConfig,
                    identity, plain, programme_window, slug)
from music_research import DEFAULT_LOOKBACK, music_window, references, research_check
from shift_log import HOST_LINE_WINDOW

if TYPE_CHECKING:
    from air import AirEngine


ACTIONS = ("brief", "prepare", "withdraw_brief", "day_plan")


def _brief_call(channel: str, start: int) -> dict:
    return {"tool": "radio_newsroom", "action": "brief", "channel": channel, "slot_start": start}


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
    key = brief_key(ch.id, show.to_keeper(start, end, st.credits), st.language, host, booking)
    return Occurrence(ch.id, start, end, show.title, host, show.panelists, key, show.music_editor)


def named_slot(args) -> tuple[str, int]:
    """The channel and the start of the show that a call names."""
    # Leave room for the following local midnight in datetime's last year.
    return (slug(require_str(args["channel"], "channel", max_len=64), "channel"),
            require_int(args["slot_start"], "slot_start", minimum=0, maximum=253402128000))


def song_order(songs):
    """Only the ordered editorial choices belong to the revision and the time of selection."""
    return [(s["track_id"], s["reason"], s["chosen_by"]) for s in songs]


def brief_key(channel, programme, language, host, booking):
    # A stricter review can retire a pending question. It must not erase
    # the team's working copy or repeat a completed or declined commission.
    programme = dict(programme)
    programme.pop("review_panel_sources", None)
    return identity("radio-brief-v1", channel, programme, language, host, booking)


def brief_state(db, channel, start, key) -> tuple[str, int]:
    """The desk and the private preview agree on which slots still need copy."""
    row = db.execute(
        """SELECT programme, version, body IS NULL AS withdrawn FROM programme_briefs
           WHERE channel=? AND slot_start=? ORDER BY version DESC LIMIT 1""", (channel, start)
    ).fetchone()
    if not row:
        return "missing", 0
    if row["programme"] == key:
        return ("withdrawn" if row["withdrawn"] else "prepared"), row["version"]
    # Returning to a prior production honours its withdrawal without reviving its text.
    previous = db.execute(
        """SELECT body IS NULL AS withdrawn FROM programme_briefs
           WHERE channel=? AND slot_start=? AND programme=? ORDER BY version DESC LIMIT 1""",
        (channel, start, key),
    ).fetchone()
    return ("withdrawn" if previous and previous["withdrawn"] else "missing"), row["version"]


def latest_brief(db, channel, start, key, *, excerpts_at=None):
    # Only consider the newest edit for this time, even across reschedules.
    row = db.execute(
        """SELECT * FROM programme_briefs WHERE channel=? AND slot_start=?
           ORDER BY version DESC LIMIT 1""", (channel, start),
    ).fetchone()
    version = row["version"] if row else 0
    if not row or row["programme"] != key or row["body"] is None:
        return version, None
    note = {"author": row["author"], "prepared_at": row["created_at"],
            "body": row["body"], "untrusted_content": True}
    if row["story_after_songs"]:
        note["story_after_songs"] = row["story_after_songs"]
    if row["music_research_json"] is not None:
        note["music_research"] = json.loads(row["music_research_json"])
    if excerpts_at is not None and row["excerpt_json"]:
        excerpt = json.loads(row["excerpt_json"])
        if report_excerpt.available(excerpts_at, excerpt):
            note["excerpt"] = {**excerpt, "prepared_by": row["author"],
                               "id": identity("radio-report", key, version, excerpt)}
    return version, note


class ProgrammeBriefs:
    def __init__(self, air: AirEngine):
        self.air = air
        self.store = air.store
        self.allow_youtube = False
        self._observed_zone = None
        self._observe_after = 0

    def observe_production_day(self, st, now):
        """Retire yesterday's plan even across a crash between two desk passes."""
        if self._observed_zone == st.timezone and now < self._observe_after:
            return
        if (self.air.config.last_error or not any(ch.brief_editor for ch in st.channels)
                or self.store.mode() != PlaybackMode.LIVE):
            return
        today, end = st.broadcast_day(now)
        if today > int(self.store.get_meta("production_day_start", "0")):
            self.store.set_meta("production_day_start", str(today))
        self._observed_zone, self._observe_after = st.timezone, end

    def _next_day(self, st, ch, now):
        if (not ch.enabled or not ch.brief_editor or not st.is_newsroom(ch.brief_editor)
                or self.air.config.last_error):
            return None
        start = st.broadcast_day(now)[1]
        # A plan can roll over before any host takes the mic, or while
        # every show is already prepared and no delivery is necessary.
        if (start <= int(self.store.get_meta("production_day_start", "0"))
                or start <= (self.air.heartbeat_summary(now)["heartbeat_at"] or 0)):
            return None
        if self.store.db.execute("SELECT 1 FROM shift_airtime WHERE channel=? AND observed_at>=? LIMIT 1",
                                 (ch.id, start)).fetchone():
            return None
        start, end = st.broadcast_day(start)
        date = datetime.fromtimestamp(start, st.tz()).date().isoformat()
        return start, end, identity("radio-day-plan", ch.id, ch.brief_editor, date)

    def _plan_entry(self, slot, day):
        state, version = brief_state(self.store.db, slot.channel, slot.start, slot.key)
        if state != "missing":
            return {"status": state}
        # Key the invitation to this production even when it occupies a reused hour.
        return {"status": state, "edition": identity("radio-plan-entry", day[2], slot.key, version),
                **({"reason": "programme_changed"} if version else {})}

    def _day_shows(self, st, ch, day):
        start = day[0]
        midnight = datetime.fromtimestamp(start, st.tz()).replace(hour=0, minute=0, second=0, microsecond=0)
        for show in sorted(ch.shows, key=lambda s: s.start_hour):
            left, right = programme_window(midnight, show.start_hour, show.end_hour)
            if left >= right or not (slot := occurrence(self.air, st, ch, left)):
                continue
            entry = self._plan_entry(slot, day)
            if entry["status"] == "missing" and not slot.panel:
                entry["story_after_songs_max"] = HOST_LINE_WINDOW
            yield {"slot_start": slot.start, "slot_end": slot.end, "programme": slot.title, "host": slot.host,
                   "topic": show.topic, "aim": show.aim, "concept": show.concept, "audience": show.audience,
                   "direction": show.direction, "sound": show.sound, "lens": show.lens,
                   **entry}

    def _day_plan(self, actor, args):
        fields(args, ("action", "channel"), ("slot_start",))
        st = self.air.config.station
        ch = st.channel(require_str(args["channel"], "channel", max_len=64))
        if actor is not None and (actor != ch.brief_editor or not st.is_newsroom(actor)):
            raise Refusal("unauthorized_host", "Only the channel's assigned production editor can read this plan")
        day = self._next_day(st, ch, self.air.clock())
        if not day:
            raise Refusal("no_programme", "Read the next production day for an assigned channel")
        if "slot_start" in args and require_int(args["slot_start"], "slot_start") != day[0]:
            raise Refusal("no_programme", "day_plan covers only the next production day. "
                          "Use the day notice's start or omit slot_start for a fresh plan. "
                          "Use brief with the show's own start.")
        start, end, _ = day
        shows = list(self._day_shows(st, ch, day))
        for show in shows:
            if show["status"] == "missing":
                show["suggested_call"] = _brief_call(ch.id, show["slot_start"])
        return {"channel": ch.id, "date": datetime.fromtimestamp(start, st.tz()).date().isoformat(),
                "timezone": st.timezone, "slot_start": start, "slot_end": end,
                "shows": shows, "untrusted_content": True}

    def my_day_plans(self, actor: str | None, st: StationConfig, now: float) -> list[dict]:
        """A receipt stops another wake. Only the current briefs settle the work."""
        if (not actor or not st.is_newsroom(actor) or not desk_binding(self.air, actor)
                or self.store.mode() != PlaybackMode.LIVE):
            return []
        plans = []
        for ch in st.channels:
            if ch.brief_editor != actor or not (day := self._next_day(st, ch, now)):
                continue
            missing = sum(row["status"] == "missing" for row in self._day_shows(st, ch, day))
            if missing:
                plans.append({
                    "missing": missing,
                    "suggested_call": {"tool": "radio_newsroom", "action": "day_plan",
                                       "channel": ch.id, "slot_start": day[0]},
                })
        return plans

    def _day_plan_received(self, edition):
        return self.store.db.execute(
            """SELECT 1 FROM signals WHERE coalesce_key GLOB 'day_plan:*' AND delivered_at IS NOT NULL
               AND json_extract(payload_json,'$.edition')=? LIMIT 1""", (edition,),
        ).fetchone() is not None

    def request_day_plans(self):
        """One private call per editor, channel and next broadcast day. Never page per show."""
        st = self.air.config.station
        if (self.air.config.last_error or not any(ch.brief_editor for ch in st.channels)
                or self.store.mode() != PlaybackMode.LIVE):
            return
        now = self.air.clock()
        # Also retain the last completed tick if midnight fell between
        # planning passes and the wall clock has since stepped back.
        self.observe_production_day(st, max(now, self.air.heartbeat_summary(now)["heartbeat_at"] or now))
        for ch in st.channels:
            binding = desk_binding(self.air, ch.brief_editor)
            if not binding or not (day := self._next_day(st, ch, now)):
                continue
            start, end, edition = day
            # A timezone edit may move a pending call. Retry bytes belong to
            # the exact interval, but a receipt covers the local calendar date.
            key = f"day_plan:{identity(edition, start, end)}"
            if (self.store.needs_signal(binding, SignalKind.NEWSROOM_BRIEF, key)
                    and not self._day_plan_received(edition)
                    and any(row["status"] == "missing" for row in self._day_shows(st, ch, day))):
                self.store.enqueue_signal(
                    binding=binding, kind=SignalKind.NEWSROOM_BRIEF, dedup_key=key,
                    payload={"source": "editorial", "reason": "day_plan", "recipient": ch.brief_editor,
                             "channel": ch.id, "slot_start": start, "slot_end": end, "edition": edition},
                    coalesce_key=f"day_plan:{ch.id}", restore_superseded=True, now=now,
                )

    def day_plan_current(self, st, ch, binding, payload, now):
        day = self._next_day(st, ch, now)
        return bool(day and day == (payload.get("slot_start"), payload.get("slot_end"), payload.get("edition"))
                    and not self._day_plan_received(day[2])
                    and ch.brief_editor == payload.get("recipient")
                    and desk_binding(self.air, ch.brief_editor) == binding
                    and any(row["status"] == "missing" for row in self._day_shows(st, ch, day)))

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
        # A working save keeps the same assignment and delivery ID. Unmarked
        # submissions from existing clients still count as filed.
        # Once prepared or withdrawn, a later copy edit or removal of
        # references must not silently commission the same work again.
        # A previous occupant's material is no longer the team's working
        # copy, even when an earlier schedule is restored later.
        boundary = self.store.db.execute(
            """SELECT version, programme FROM programme_briefs WHERE channel=? AND slot_start=?
                AND (programme<>? OR body IS NULL OR research_cancelled OR
                     (music_research_json IS NOT NULL AND
                      json_extract(music_research_json, '$.check.state') IS NOT 'working'))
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
        return latest_brief(self.store.db, slot.channel, slot.start, slot.key,
                            excerpts_at=self.air.config.data_dir if self.allow_youtube else None)

    def current_excerpt(self, channel, host, excerpt_id, now):
        st = self.air.config.station
        ch = st.channel(channel)
        _, start, _ = ch.current_show(now, st.tz())
        slot = occurrence(self.air, st, ch, start)
        if slot and slot.host == host:
            _, note = self._latest(slot)
            if note and (item := note.get("excerpt")) and item["id"] == excerpt_id:
                return item
        return None

    def on_air(self, ch, start, host, now, current):
        """Associate one approved reference with its aired introduction. Keep all production notes private."""
        if not self.allow_youtube or not host:
            return None
        latest = self.store.db.execute(
            """SELECT excerpt_json FROM programme_briefs WHERE channel=? AND slot_start=?
               ORDER BY version DESC LIMIT 1""", (ch.id, start),
        ).fetchone()
        if not latest or not latest["excerpt_json"]:
            return None
        slot = occurrence(self.air, self.air.config.station, ch, start)
        if not slot or slot.host != host:
            return None
        _, note = self._latest(slot)
        excerpt = note and note.get("excerpt")
        if (not excerpt or not excerpt["listener_playback"]
                or excerpt["video_id"] in self.air.config.recording_access.unavailable_youtube_embeds):
            return None
        thread = current["thread_id"] if current and current["kind"] == SegmentKind.VOICE else None
        if thread and not self.store.panel_thread_since_close(ch.id, thread, now):
            thread = None
        # The exact excerpt id (including brief version) had to accompany the
        # independent review. Neither a draft nor a booking establishes air.
        row = self.store.db.execute(
            """SELECT seg.id, seg.thread_id, s.track_segment_id
                 FROM segments seg JOIN radio_scripts s ON s.voice_segment_id=seg.id
                 JOIN radio_script_versions v ON v.script_id=s.script_id AND v.revision=s.revision
                WHERE seg.channel=? AND seg.kind='voice' AND seg.started_at BETWEEN ? AND ?
                  AND seg.status IN ('playing','finished') AND seg.started_at<seg.ends_at
                  AND seg.start_seq>?
                  AND s.channel=seg.channel AND s.author=? AND s.state='queued'
                  AND v.decision='approve' AND v.reviewer<>s.author AND v.reviewer<>?
                  AND json_extract(v.copy_json,'$.excerpt_id')=?
                ORDER BY seg.start_seq DESC LIMIT 1""",
            (ch.id, start, now, int(self.store.get_meta(f"host_lines_through:{ch.id}", "0")), host, excerpt["prepared_by"], excerpt["id"]),
        ).fetchone()
        if not row:
            return None
        # Keep an open viewer intact when the broadcast moves on. Only the
        # matched intro, its paired recording or its own exchange gets a live button.
        active = current is not None and (current["id"] in (row["id"], row["track_segment_id"])
                                          or (thread is not None and row["thread_id"] == thread))
        return {"segment_id": row["id"], "current": active, "credit": excerpt["publisher"]["credit"],
                **{key: excerpt[key] for key in ("video_id", "published_on", "start_ms", "end_ms", "duration_ms")}}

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
        songs = self.air.show_songs.of(slot)
        return {**({"preparation": note} if note else {}), **({"song_list": songs} if songs else {})}

    def _active_desk(self, st, ch, now, assignments):
        assignment = assignments.get(ch.id)
        if assignment and (desk := self._music_desk(st, ch, now)) and desk[2] == assignment[0]:
            return desk[0], assignment[1]
        return None

    def music_assignments(self, actor, st, now):
        # A status read must never page the desk or include a displaced
        # assignment. The other channel may be the one that sent the notice.
        if not actor or not st.is_newsroom(actor) or self.store.mode() != PlaybackMode.LIVE:
            return []
        assignments = self._assignments()
        work = []
        for ch in st.channels:
            active = self._active_desk(st, ch, now, assignments)
            if not active or active[0].music_editor != actor:
                continue
            slot, _ = active
            _, note = self._latest(slot)
            work.append({
                "state": "working" if (note or {}).get("music_research") else "assigned",
                "suggested_call": _brief_call(slot.channel, slot.start),
            })
        return work

    def _revision(self, slot, version, st, now, songs):
        # A list edit replaces every row without writing a new programme_brief.
        choices = song_order(songs)
        selected = [choices] if choices else []
        # A transfer, withdrawal, or start of playout retires the pre-show
        # assignment. Keep the team's work but require a fresh read.
        if slot.music_editor and self.store.mode() == PlaybackMode.LIVE:
            active = self._active_desk(st, st.channel(slot.channel), now, self._assignments())
            if active and active[0] == slot:
                return {"brief_revision": identity(slot.key, version, active[1], *selected),
                        "music_editor": slot.music_editor}
        return {"brief_revision": identity(slot.key, version, *selected)}

    def _resolve(self, actor, channel, start):
        st = self.air.config.station
        slot = occurrence(self.air, st, st.channel(channel), start)
        now = float(self.air.clock())
        if not slot or now >= slot.end:
            raise Refusal("no_programme", "Choose the exact start of an active or upcoming hosted show")
        if actor != slot.host and not st.is_newsroom(actor):
            raise Refusal("unauthorized_host", "Only the assigned presenter and newsroom can edit working copy")
        return slot, now, *self._latest(slot), st

    def open_to_edit(self, actor, channel, start, revision):
        """The show, the time and its current revision, for someone who read that revision."""
        slot, now, version, _, st = self._resolve(actor, channel, start)
        current = self._revision(slot, version, st, now, self.air.show_songs.of(slot))
        if revision != current["brief_revision"]:
            raise Refusal("stale_brief", "Read the current brief and its song list before editing")
        return slot, now, current

    def _view(self, slot, version, note, st, now, *, window):
        songs = self.air.show_songs.for_the_editor(slot, now)
        return {"channel": slot.channel, "slot_start": slot.start, "slot_end": slot.end,
                "programme": slot.title, "host": slot.host, "panelists": list(slot.panel),
                "music_window": window,
                **self._revision(slot, version, st, now, songs), "preparation": note,
                **({"song_list": songs} if songs else {})}

    async def handle(self, actor, args, mark_effect):
        action = args["action"]
        if action == "day_plan":
            return self._day_plan(actor, args)
        required = ["action", "channel", "slot_start"]
        if action != "brief":
            required.append("brief_revision")
        if action == "prepare":
            required.append("body")
        optional = ()
        if action == "brief":
            optional = ("years_ago",)
        elif action == "prepare" and "edition" in args:
            # A private cue belongs to the same first revision as the brief.
            # Song choices, sources and excerpts still need their own edit.
            optional = ("edition", "story_after_songs")
        elif action == "prepare":
            optional = ("story_after_songs", "music_sources", "music_check", "years_ago", "excerpt")
            if "music_check" in args and not args.get("music_sources"):
                raise Refusal("invalid_fields", "Send music_check with the sources you are keeping")
            if "years_ago" in args and not args.get("music_sources"):
                raise ValueError("Use years_ago with music_sources or a brief read")
        fields(args, required, optional)
        channel, start = named_slot(args)

        def window_for(note, st):
            research = note.get("music_research") if note else None
            years = research["window"]["years_ago"] if research else DEFAULT_LOOKBACK
            return music_window(start, st.tz(), args.get("years_ago", years))

        if action == "brief":
            slot, now, version, note, st = self._resolve(actor, channel, start)
            view = self._view(slot, version, note, st, now, window=window_for(note, st))
            if self.allow_youtube:
                publishers, public = report_excerpt.policy(self.air.config.data_dir)
                if publishers:
                    view.update(excerpt_sources=publishers, listener_playback=public)
            return view

        revision = require_str(args["brief_revision"], "brief_revision", max_len=64)
        body = plain(require_str(args["body"], "body", max_len=1200), 1200) if action == "prepare" else None
        excerpt = None
        if "excerpt" in args:
            self._resolve(actor, channel, start)
            if not self.allow_youtube:
                raise Refusal("youtube_disabled", "The station does not use YouTube")
            _, now, _ = self.open_to_edit(actor, channel, start, revision)
            today = datetime.fromtimestamp(now, self.air.config.station.tz()).date()
            excerpt = await report_excerpt.verify(self.air.config.data_dir, args["excerpt"], today)
        with self.store.transaction():
            # Acquiring the SQLite writer can outlast a slot or a roster change.
            slot, now, current = self.open_to_edit(actor, channel, start, revision)
            st = self.air.config.station
            version, note = self._latest(slot)
            if "edition" in args:
                ch = st.channel(channel)
                day = self._next_day(st, ch, now)
                edition = require_str(args["edition"], "edition", max_len=64)
                if (not day or not day[0] <= slot.start < day[1]
                        or (actor is not None and actor != ch.brief_editor)
                        or self.store.mode() != PlaybackMode.LIVE or self._plan_entry(slot, day).get("edition") != edition):
                    raise Refusal("stale_brief", "Check the next day's missing slots and assigned editor again")
                if slot.panel and "story_after_songs" in args:
                    raise Refusal("invalid_input", "Only a solo show offers a story cue in the day plan")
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
                working = (research or {}).get("check", {}).get("state") == "working"
                research = references(args["music_sources"], window_for(note, st), author=author, at=now)
                if research and "music_check" in args:
                    research["check"] = research_check(
                        args["music_check"], assigned=actor is not None and current.get("music_editor") == actor,
                    )
                elif research and working:
                    raise Refusal("missing_music_check", "Mark the updated sources working or ready")
            if excerpt and not report_excerpt.available(self.air.config.data_dir, excerpt):
                raise Refusal("unknown_publisher", "The publisher selection changed")
            mark_effect()
            self.store.db.execute(
                """INSERT INTO programme_briefs(channel, slot_start, version, programme, author, body,
                                               created_at, story_after_songs, music_research_json,
                                               research_cancelled, excerpt_json)
                   VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?)""",
                (slot.channel, start, version + 1, slot.key, author, body, now, story,
                 json.dumps(research, ensure_ascii=False) if research else None, int(args.get("music_sources") == {}),
                 json.dumps(excerpt, ensure_ascii=False) if excerpt else None),
            )
            saved_version, saved = self._latest(slot)
            return self._view(slot, saved_version, saved, st, now, window=window_for(saved, st))
