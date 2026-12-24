"""An optional Patchbay assignment for an empty music reserve.

The curator can offer a recording to a presenter. Only the ordinary script
desk can admit a new selection to playout. No speech is generated here.
"""
from __future__ import annotations

from dataclasses import dataclass
from enum import StrEnum
import json

from editorial import desk_binding
from inputs import Refusal, fields
from models import (AIR_TICK_SECONDS, PlaybackMode, SegmentKind, SignalKind, SlotFormat,
                    TrackSource, identity, plain, slug, token)


class Reason(StrEnum):
    NEEDED = "reserve_needed"
    OFFER = "reserve_offer"


@dataclass(frozen=True)
class Assignment:
    opportunity: str
    edition: str
    channel: str
    host: str
    curator: str
    desk: str
    mic: str
    start: float
    deadline: float
    minimum: int
    busy: bool
    panel_pickup: bool

    @property
    def mic_ready(self):
        return not self.busy and not self.panel_pickup

    def fits(self, seconds):
        return self.minimum <= seconds and self.start + seconds + AIR_TICK_SECONDS < self.deadline


def _opportunity(air, ch, host, now):
    # Only a real track start advances this marker, even across a clock correction.
    # Changing who may propose next must not erase who proposed a song already.
    return identity("radio-reserve", ch.id, air._programme_key(ch, now), host,
                    air.config.station.broadcast_day(now)[0], air.store.get_meta(f"last_track:{ch.id}"))


def _window(st, ch, now):
    show, _, end = ch.current_show(now, st.tz())
    day, midnight = st.broadcast_day(now)
    return show, day, min(end, midnight) if ch.shows else midnight


def _assignment(air, ch, now, plan, *, empty=False):
    st = air.config.station
    if (not plan or not plan.curator or ch.id not in plan.channels or not ch.enabled
            or air.config.last_error or not st.auto_dj_enabled or not st.is_newsroom(plan.curator)
            or not air.breaks or air.breaks.suspended or air.store.mode() != PlaybackMode.LIVE):
        return None
    desk = desk_binding(air, plan.curator)
    host, shift, _, _ = air.effective_host(ch, now, st.tz())
    show, day, deadline = _window(st, ch, now)
    if (not desk or not host or host == plan.curator or not air._presenter_on_air(ch, host, shift)
            or (ch.shows and (not show or show.format == SlotFormat.READING))
            or not air.scripts.has_review_outputs(host)):
        return None
    mic = air._host_binding(host)
    if mic == "cue" or mic not in air.wired_outputs:
        return None
    playing = air.current_air(ch, now)
    if (not playing or (air.stage_active_fn and air.stage_active_fn(ch.id, now))
            or air.listener_has_priority(ch, now, for_fill=True) or air.scripts.next_song_reserved(ch.id)):
        return None
    # A curator can listen and prepare in private while the presenter
    # interviews a guest. Only the handoff to the mic needs an open turn.
    turn = air._host_turns.get(ch.id)
    busy = bool(playing["kind"] == SegmentKind.VOICE or (turn and turn.lock.locked())
                or air.store.next_queued(ch.id) or air.scripts.pending_host_script(ch.id, host, now)
                or air.store.count_open_panel_asks(ch.id) or air.story_due(ch, host, now))
    pickup = air.store.panel_pickup_pending(ch.id, air._programme_key(ch, now))
    opportunity = _opportunity(air, ch, host, now)
    edition = identity(opportunity, plan.curator, plan.min_seconds)
    assignment = Assignment(opportunity, edition, ch.id, host, plan.curator, desk, mic,
                            playing["ends_at"], deadline, plan.min_seconds, busy=busy, panel_pickup=pickup)
    if not assignment.fits(plan.min_seconds):
        return None
    if not empty and air.reserve.inventory(air, ch.id, now, day, plan.min_seconds).available:
        return None
    return assignment


def _saved(air, edition):
    row = air.store.db.execute(
        "SELECT recording_json, note FROM radio_music_offers WHERE edition=?", (edition,),
    ).fetchone()
    return {"recording": json.loads(row["recording_json"]), "note": row["note"]} if row else None


def _recording(air, assignment, track_id, now):
    track = air.store.get_track(track_id)
    if (not track or track["source"] not in (TrackSource.YOUTUBE, TrackSource.APPLE_MUSIC, TrackSource.SPOTIFY)
            or not assignment.fits(track["seconds"])
            or track_id in air.reserve._held(air, assignment.channel, now)
            or not air.reserve._playable(air, [track_id])):
        return None
    return {k: track[k] for k in ("id", "source", "artist", "title", "seconds")}


def _latest_request(air, assignment):
    # A previous curator's row can be newer than this edition's restored
    # invitation. A pending replacement must still cover its own predecessor.
    return air.store.db.execute(
        """SELECT id, delivered_at, receipt_id, terminal_error, json_extract(payload_json,'$.replaces') AS replaces
           FROM signals WHERE coalesce_key=? AND binding=? AND kind=?
             AND json_extract(payload_json,'$.edition')=? AND json_extract(payload_json,'$.recipient')=?
           ORDER BY rowid DESC LIMIT 1""",
        (f"{Reason.NEEDED}:{assignment.channel}", assignment.desk, SignalKind.NEWSROOM_BRIEF,
         assignment.edition, assignment.curator),
    ).fetchone()


def _retained_request(air, assignment):
    row = _latest_request(air, assignment)
    if (not row or not row["receipt_id"] or row["receipt_id"] == "superseded"
            or row["delivered_at"] is None or row["terminal_error"]):
        return None
    return {"delivery_id": row["id"], "retained_at": row["delivered_at"]}


def newsroom_request(air, actor, channel, now, *, slot_start=None):
    """Keep this curator's open assignment visible across other newsroom deliveries."""
    if not actor or not channel:
        return {}
    plan = air.reserve.current_policy()
    if not plan or actor != plan.curator:
        return {}
    station = air.config.station
    ch = station.channel(channel)
    if slot_start is not None and ch.current_show(now, station.tz())[1] != slot_start:
        return {}
    assignment = _assignment(air, ch, now, plan)
    if not assignment or _saved(air, assignment.edition) or not _retained_request(air, assignment):
        return {}
    # A later bulletin may use the same desk. Point back to the authoritative
    # read without copying the operator's delivery ID or issuing another signal.
    return {"my_reserve_request": {
        "reason": Reason.NEEDED, "host": assignment.host, "deadline": assignment.deadline,
        "suggested_call": {"tool": "radio_status", "channel": ch.id, "music_reserve_only": True},
    }}


def _valid(air, assignment, offer, now):
    song = offer["recording"]
    return song == _recording(air, assignment, song["id"], now)


def view(air, ch, now, plan, actor, *, panel_return=False):
    assignment = _assignment(air, ch, now, plan, empty=True)
    if not assignment or actor not in (None, assignment.host, assignment.curator):
        return None
    if actor == assignment.host and assignment.busy:
        return None
    offer = _saved(air, assignment.edition)
    # Only a status read at the completed answer may show an existing offer.
    # The pickup still owns the mic for both new and in-flight Patchbay cues.
    if actor == assignment.host and assignment.panel_pickup and not (panel_return and offer):
        return None
    if offer and not _valid(air, assignment, offer, now):
        return None
    result = {"edition": assignment.edition, "curator": assignment.curator, "host": assignment.host,
              "mic_ready": assignment.mic_ready, "deadline": assignment.deadline, "offer": offer}
    if actor is None and not offer and (request := _retained_request(air, assignment)):
        result["retained_request"] = request
    return result


def has_proposal(air, ch, host, now):
    """Avoid recounting the reserve on a comparison with no proposal to check."""
    return air.store.db.execute(
        "SELECT 1 FROM radio_music_offers WHERE opportunity=? LIMIT 1",
        (_opportunity(air, ch, host, now),),
    ).fetchone() is not None


def _notify(air, assignment, reason, now, *, replaces=None):
    desk = reason == Reason.NEEDED
    if not desk and not assignment.mic_ready:
        return
    key = f"{reason}:{assignment.channel}"
    delivery = f"{key}:{assignment.edition}"
    payload = {"source": "music", "reason": reason, "edition": assignment.edition,
               "channel": assignment.channel, "recipient": assignment.curator if desk else assignment.host,
               "tools": ["radio_status", "radio_search", "radio_newsroom" if desk else "radio_speak"]}
    if replaces:
        delivery += f":reissue:{replaces}"
        payload["replaces"] = replaces  # Outbox only. The public envelope stays the same.
    return air.store.enqueue_signal(
        binding=assignment.desk if desk else assignment.mic, kind=SignalKind.NEWSROOM_BRIEF, payload=payload,
        dedup_key=delivery, coalesce_key=key, restore_superseded=True, now=now,
    )


def redispatch_reserve(air, args, mark_effect):
    """Replace a retained desk invitation on explicit operator request."""
    fields(args, ("action", "channel_id", "delivery_id"))
    ch = air.config.station.channel(slug(args["channel_id"], "channel"))
    delivery = token(args["delivery_id"])
    with air.store.transaction():
        now = float(air.clock())
        assignment = _assignment(air, ch, now, air.reserve.current_policy())
        if not assignment or _saved(air, assignment.edition):
            raise Refusal("reserve_changed", "No open request for this channel")
        prior = _retained_request(air, assignment)
        if not prior or prior["delivery_id"] != delivery:
            raise Refusal("reserve_changed", "Read the current retained request in radio_status")
        mark_effect()
        replacement = _notify(air, assignment, Reason.NEEDED, now, replaces=delivery)
        return {"channel": ch.id, "edition": assignment.edition, "curator": assignment.curator,
                "delivery_id": replacement, "queued": True}


def request(air, ch, now, plan):
    assignment = _assignment(air, ch, now, plan)
    if assignment:
        offer = _saved(air, assignment.edition)
        if not offer:
            # A listener request may displace a reissue before delivery.
            # Resume that same delivery when the floor opens again.
            latest = _latest_request(air, assignment)
            if not latest or latest["terminal_error"] == "superseded":
                _notify(air, assignment, Reason.NEEDED, now, replaces=latest["replaces"] if latest else None)
        elif _valid(air, assignment, offer, now):
            _notify(air, assignment, Reason.OFFER, now)


def current(air, ch, binding, payload, now):
    assignment = _assignment(air, ch, now, air.reserve.current_policy())
    if not assignment or assignment.edition != payload.get("edition"):
        return False
    offer = _saved(air, assignment.edition)
    if not offer:
        return (payload.get("reason") == Reason.NEEDED and payload.get("recipient") == assignment.curator
                and binding == assignment.desk)
    return (assignment.mic_ready and payload.get("reason") == Reason.OFFER and payload.get("recipient") == assignment.host
            and binding == assignment.mic and _valid(air, assignment, offer, now))


def offer_music(air, actor, args, mark_effect):
    fields(args, ("action", "channel", "edition", "track_id", "body"))
    ch = air.config.station.channel(slug(args["channel"], "channel"))
    note = plain(args["body"], 1200)
    track_id = plain(args["track_id"], 128)
    with air.store.transaction():
        now = float(air.clock())
        plan = air.reserve.current_policy()
        if not actor or not plan or actor != plan.curator or not air.config.station.is_newsroom(actor):
            raise Refusal("unauthorized_host", "Only the assigned curator may offer a recording")
        assignment = _assignment(air, ch, now, plan)
        if not assignment or args["edition"] != assignment.edition:
            raise Refusal("reserve_changed", "Read the current music_reserve in radio_status")
        recording = _recording(air, assignment, track_id, now)
        if not recording:
            raise Refusal("unavailable_recording", "Check the length, source, rotation and time left in this show")
        prior = _saved(air, assignment.edition)
        if prior and prior != {"recording": recording, "note": note}:
            raise Refusal("offer_exists", "This edition already has a different offer")
        if not prior:
            ids = air.scripts.recording_ids({track_id})
            mark_effect()
            air.store.db.execute(
                """INSERT INTO radio_music_offers(edition, opportunity, channel, curator, host, deadline,
                                                  recording_json, recording_ids_json, note, offered_at)
                   VALUES(?,?,?,?,?,?,?,?,?,?)""",
                (assignment.edition, assignment.opportunity, ch.id, actor, assignment.host, assignment.deadline,
                 json.dumps(recording), json.dumps(sorted(ids)), note, now),
            )
            _notify(air, assignment, Reason.OFFER, now)
    return {"edition": assignment.edition, "host": assignment.host, "track_id": track_id, "offered": True}


def origin(air, ch, host, track, now, *, prior=None):
    """Keep the recommending desk separate from the author and the reviewer."""
    rows = air.store.db.execute(
        """SELECT edition, curator, deadline, recording_json, recording_ids_json
           FROM radio_music_offers WHERE opportunity=? ORDER BY rowid""",
        (_opportunity(air, ch, host, now),),
    ).fetchall()
    if not rows:
        return prior
    # Preserve explicit, duration-checked links at either end of the handoff.
    # A shared artist or title alone never confers editorial attribution.
    ids = air.scripts.recording_ids({track["id"]})
    matched = []
    for row in rows:
        song = json.loads(row["recording_json"])
        if song["id"] not in ids and track["id"] not in json.loads(row["recording_ids_json"]):
            continue
        if (song["seconds"] != track["seconds"] or
                (song["id"] == track["id"] and any(track[k] != value for k, value in song.items()))):
            raise ValueError("The offered recording has changed")
        matched.append(row)
    if not matched:
        return prior
    if not air.reserve._playable(air, [track["id"]]):
        raise ValueError("The offered recording has changed")
    proposals = {p["edition"]: p for p in prior["proposals"]} if prior else {}
    deadline = min(row["deadline"] for row in matched)
    for row in matched:
        proposals[row["edition"]] = {"edition": row["edition"], "curator": row["curator"]}
    return {"proposals": list(proposals.values()),
            "deadline": min(deadline, prior["deadline"]) if prior else deadline}
