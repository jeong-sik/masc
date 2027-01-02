"""Answer radio_inbox: the questions, invitations and standby offers of one guest."""
from __future__ import annotations

from air import AirEngine
from inputs import Refusal
from models import AskState, SegmentKind, identity, keeper_segment, slug
from news_wire import active_sources
from shift_log import on_air_today, standby_history


def first_reply_window(air: AirEngine, actor: str, channel: str, now: float, *,
                       for_ask: str | None = None) -> dict | None:
    """Show the invited guest the same private hold the presenter currently sees."""
    if air.config.last_error:
        return None
    head = air.store.next_queued(channel)
    if not head or not head["thread_id"] or head["is_panel"]:
        return None
    ask = air.store.question_for_segment(head["id"])
    if (not ask or ask["guest"] != actor or ask["channel"] != channel
            or (for_ask is not None and ask["id"] != for_ask)
            or not ask["reply_review_id"] or not air.question_preparing(ask, now)
            or air.scripts.reply_revision(ask, actor)):
        return None
    station = air.config.station
    ch = station.channel(channel)
    host, _, _, end = air.effective_host(ch, now, station.tz())
    if host != ask["host"]:
        return None
    hold = air.panel_preparation(ch, host, now, end)
    if not hold or hold["thread_id"] != ask["thread_id"]:
        return None
    limit = hold["hold_limit_at"]
    return {"hold_limit_at": limit, "remaining_seconds": int(limit - now)}


def inbox_payload(air: AirEngine, actor: str | None, channel_id: str | None, include_history: bool,
                  *, question_offset: int = 0, ask_id: str | None = None, references=None) -> dict:
    st = air.config.station
    tz = st.tz()
    now = float(air.clock())
    cid = slug(channel_id, "channel") if channel_id else None
    asks = air.store.inbox_panel_asks(
        channel=cid, guest=actor, cutoff_ts=now - st.panel_ask_timeout_seconds, ask_id=ask_id,
    )
    skip = question_offset
    next_offset = None
    items = []
    for ask in asks:
        preparing = actor == ask["guest"] and air.question_preparing(ask, now)
        if not preparing and not air.question_live(ask, now):
            continue
        if skip:
            skip -= 1
            continue
        if len(items) == 25:
            next_offset = question_offset + len(items)
            break
        try:
            ch = st.channel(ask["channel"])
            show, s_ts, e_ts = ch.current_show(now, tz)
            # A guest gets the programme brief available in radio_status,
            # while the host's private speech directions stay with the host.
            show_info = show.to_keeper(s_ts, e_ts, st.credits) if show else {"title": ch.name}
            if show:
                show_info.update(air.briefs.for_show(actor, st, ch, s_ts, at=now))
            if show and ask["host"] != show.host:
                show_info["host"] = ask["host"]
                show_info["credit"] = st.participant_credit(ask["host"])
            ch_name, ch_freq = ch.name, ch.frequency
        except ValueError:
            show_info = {"title": st.name}
            ch_name, ch_freq = ask["channel"], ""
        ask_extra_busy = air.busy_hosts(st, now, ask["channel"])
        co_panelists = [
            p for p in st.active_panelists(ask["channel"], now, exclude=ask["guest"], busy=ask_extra_busy)
            if p["handle"] != ask["host"]
        ] if ask["channel"] in {c.id for c in st.channels} else []
        participants = [
            {"handle": h, "credit": st.participant_credit(h)}
            for h in air.store.thread_participants(ask["thread_id"], invitation=ask["id"])
        ]
        # The invitation can contain a private production prompt. Answer
        # the exact recorded line even if the guest omitted the history.
        source = air.store.get_segment(ask["ask_segment_id"])
        if not source:
            continue
        entry = {
            "ask_id": ask["id"],
            "channel": ask["channel"],
            "channel_name": ch_name,
            "frequency": ch_freq,
            "thread_id": ask["thread_id"],
            "turn_index": ask["turn_index"],
            "host": ask["host"],
            "host_credit": st.participant_credit(ask["host"]),
            "guest": ask["guest"],
            "host_text": source["text"],
            "question": ask["prompt"],
            "phase": "preparing" if preparing else "live",
            "reply_review_required": ask["reply_review_id"] is not None,
            "my_speech": st.speech[actor].directions() if actor in st.speech else {},
            "show": show_info,
            "co_panelists": co_panelists,
            "thread_participants": participants,
            "created_at": ask["created_at"],
        }
        if report := air.scripts.thread_report(ask["channel"], ask["thread_id"]):
            entry["panel_report"] = {**report, "untrusted_content": True}
        if draft := air.scripts.reply_revision(ask, actor):
            entry["reply_script"] = draft
        elif preparing and ask_id is None:
            # A delivery-bound answer is signed against the recorded words.
            # Its revision must not depend on the time the guest takes.
            if window := first_reply_window(air, actor, ask["channel"], now, for_ask=ask["id"]):
                entry["first_reply_window"] = window
        if (air.panel_mix.available(ask) and actor == ask["guest"]
                and (preparing or (source["ends_at"] or 0) > now)):
            entry["backchannel"] = {
                "question_ms": int(source["duration"] * 1000),
                "elapsed_ms": 0 if preparing else int((now - source["started_at"]) * 1000),
            }
        if include_history:
            # A delivery-scoped fork can only accept or decline. A new
            # editorial note must not invalidate the same question at air cut.
            if ask_id is None and actor == ask["guest"]:
                if prior := air.scripts.last_reply_review(ask, actor, now):
                    entry["last_reply_review"] = prior
                if edit := air.scripts.last_script_edit(
                    ask["channel"], actor, source["programme_key"], now, guest_thread=ask["thread_id"],
                ):
                    entry["last_script_edit"] = edit
            history = air.inbox_history(ask, now, preparing=preparing, voices_only=ask_id is not None)
            entry["thread_history"] = [keeper_segment(s) for s in history]
            # A just-finished pair must not enter this invitation twice as
            # both recent speech and a new summary of the same segments.
            represented = tuple(s["id"] for s in history) if ask_id is not None else ()
            entry["panel_opening"] = air.store.panel_opening(
                ask["channel"], ask["thread_id"], represented=represented)
            entry["previous_exchange"] = air.store.previous_panel_answer(
                channel=ask["channel"], programme=source["programme_key"], thread_id=ask["thread_id"],
                host=ask["host"], guest=ask["guest"], before_turn=ask["turn_index"],
                prompt=None, words=source["text"], represented=represented,
            )
        items.append(entry)
    # What the guest can say about the songs they and the listeners just heard.
    heard = {}
    unavailable = []
    if references is not None:
        for channel in dict.fromkeys(one["channel"] for one in items):
            songs = references.recent(channel)
            if songs is None:
                unavailable.append(channel)
            elif songs:
                heard[channel] = songs
    if ask_id is not None:
        for one in items:
            if one["channel"] in unavailable:
                one["recent_songs_state"] = "unavailable"
            elif songs := heard.get(one["channel"]):
                one["recent_songs"] = songs
        # Do not expose unrelated invitations, standby shifts or other channels.
        return {"questions": items}
    my_shift = air.active_shift(actor, now)
    standby_list = []
    for offer in air.standby_offers(now, channel=cid, relief_host=actor, limit=10):
        ch = st.channel(offer["channel"])
        show, _, _ = ch.current_show(now, tz)
        entry = {
            **offer,
            "primary_host_name": st.participant_credit(offer["primary_host"]),
            "speech_only": air.standby_speech_only(ch, offer["programme_key"], now),
            "show_title": show.title if show else ch.name,
            "topic": show.topic if show else "",
            "remaining_seconds": int(offer["expires_at"] - now),
        }
        if include_history and actor is not None and actor == offer["relief_host"]:
            entry.update(standby_history(air.store, offer, now))
        standby_list.append(entry)
    feeds = active_sources(air.config.data_dir) if items else None
    return {
        "guest": actor,
        "outlet": st.outlet or st.name,
        "my_active_shift": my_shift,
        "disclosure": (
            "You may accept, decline, or withdraw. Aired words use your configured voice and enter the transcript. "
            "When reply_review_required, submit_for_review=true shares this draft with the assigned editor. "
            "If reply_script is present, check radio_scripts for feedback and revise only on request. "
            "Only opt in with share_for_review=true to share a queued answer with the assigned "
            "editor of a follow-up question to you in this thread before air."
        ),
        "questions": items,
        "next_question_offset": next_offset,
        "today_by_channel": {
            channel: on_air_today(air.store, st, channel, now, feeds)
            for channel in dict.fromkeys(item["channel"] for item in items)
        },
        **({"recent_songs_by_channel": heard} if heard else {}),
        **({"recent_songs_unavailable": unavailable} if unavailable else {}),
        "standby_offers": standby_list,
    }


def panel_delivery(air: AirEngine, actor: str, event: str, *, references=None) -> dict:
    resolved = air.store.panel_invitation(air.installation, event, actor)
    if not resolved:
        raise Refusal("unknown_invitation", "No matching invitation to this guest")
    ask, output = resolved
    state = AskState(ask["state"])
    result = {
        "webhook_event_id": event, "installation": air.installation, "output": output,
        "ask_id": ask["id"], "guest": actor, "channel": ask["channel"], "thread_id": ask["thread_id"],
        "turn_index": ask["turn_index"], "state": state.value,
    }
    if state == AskState.ANSWERED:
        reply = air.store.get_segment(ask["reply_segment_id"])
        if (not reply or not reply["is_panel"] or reply["speaker"] != actor
                or reply["channel"] != ask["channel"] or reply["thread_id"] != ask["thread_id"]
                or (ask["reply_review_id"] and not air.scripts.approved_reply(ask, reply))):
            raise Refusal("unconfirmed_reply", "The recorded answer cannot be confirmed")
        return {**result, "reply_segment_id": reply["id"], "started_at": reply["started_at"]}
    if state != AskState.OPEN:
        return result
    if draft := air.scripts.reply_revision(ask, actor):
        return {**result, "reply_script": draft}
    if (output not in air.wired_outputs or not air.store.panel_context_current(
            ask["ask_segment_id"], air.clock())):
        return result
    items = inbox_payload(air, actor, ask["channel"], True, ask_id=ask["id"], references=references)["questions"]
    if not items:
        return result
    question, = items
    # A fork proposes only the guest's answer. Elapsed audio time and
    # changing availability of other guests are not part of that decision.
    question.pop("backchannel", None)
    question.pop("co_panelists", None)
    # Normal playout can end while the guest is speaking. Only aired or
    # still eligible private lines reach inbox_history. A skipped line
    # disappears, a new voice changes the sequence, and a private line
    # going on air gains its own start. The song the host just announced
    # can begin without changing what anyone said.
    evidence = [{k: row[k] for k in ("id", "speaker", "text", "started_at")}
                for row in question["thread_history"] if row["kind"] == SegmentKind.VOICE]
    basis = {**question, "thread_history": evidence}
    # A song can end, or its notes can arrive, without changing what anyone said.
    basis.pop("recent_songs", None)
    basis.pop("recent_songs_state", None)
    # The same recorded question can start playing while the guest is
    # answering it. Only an unreviewed answer remains eligible across
    # that boundary. Keep the start of every earlier private source.
    if not question["reply_review_required"]:
        basis.pop("phase")
        for row in evidence:
            if row["id"] == ask["ask_segment_id"]:
                row.pop("started_at")
    revision = identity("panel-invitation-v1", event, ask["ask_segment_id"], basis)
    return {**result, "question_revision": revision, "question": question}
