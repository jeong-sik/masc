"""A closed airtime window from the station ledger, independent of media retention."""

from bisect import bisect_left
from collections import Counter, defaultdict

from models import AskState, SegmentKind, SegmentStatus, programme_identity


def _last_other_start(db, channel, start, key):
    """A recurring continuous presenter may be back after a different show."""
    other = db.execute(
        """SELECT MAX(at) FROM (
               SELECT MAX(started_at) AS at FROM segments WHERE channel=:channel
                 AND started_at<:start AND programme_key IS NOT :key
               UNION ALL
               SELECT MAX(slot_start) FROM shifts WHERE channel=:channel
                 AND slot_start<:start AND airtime_key IS NOT NULL AND airtime_key<>:key
           )""", {"channel": channel, "start": start, "key": key},
    ).fetchone()[0]
    return other if other is not None else float("-inf")


def _events(db, channel, start, end, key, after):
    # The clock has a single playing item per channel. Only its last start
    # before the cut can contribute an interval carried into this slot.
    return db.execute(
        """
        SELECT s.id, s.kind, s.speaker, s.started_at, s.is_panel,
               MIN(s.ends_at, s.started_at + s.duration) AS ends_at,
               NULLIF(TRIM(s.audio_file), '') IS NOT NULL AS voiced,
               p.category, music.music_at, r.segment_id IS NOT NULL AS host_read,
               (SELECT n.kind FROM newsroom_items n
                 WHERE n.aired_segment_id=s.id AND n.channel=s.channel AND n.status='aired') AS news_kind,
               intro.id IS NOT NULL AS introduced
          FROM segments s
          LEFT JOIN station_plays p ON p.segment_id=s.id AND p.channel=s.channel
          LEFT JOIN interludes music ON music.segment_id=s.id
          LEFT JOIN newsroom_host_reads r ON r.segment_id=s.id
          LEFT JOIN track_intros pair ON pair.track_segment_id=s.id
          LEFT JOIN segments intro ON intro.id=pair.intro_segment_id
               AND intro.channel=s.channel AND intro.speaker=s.speaker AND intro.is_panel=0
               AND intro.kind='voice' AND intro.status='finished'
               AND NULLIF(TRIM(intro.audio_file), '') IS NOT NULL
               AND intro.programme_key=:key AND intro.started_at>:after
               AND intro.started_at < intro.ends_at AND intro.ends_at <= s.started_at
         WHERE s.channel=:channel AND s.programme_key=:key AND s.started_at < :end AND s.started_at>:after
           AND s.started_at >= COALESCE((
               SELECT MAX(started_at) FROM segments
                WHERE channel=:channel AND started_at < :start
           ), :start)
           AND s.status IN ('playing', 'finished', 'skipped')
         ORDER BY s.started_at, s.rowid
        """, {"channel": channel, "start": start, "end": end, "key": key, "after": after},
    )


def _prior_host_start(db, channel, key, host, start):
    """A return in this window can only resolve misses after the last earlier host line."""
    last = db.execute(
        """SELECT s.started_at, s.programme_key FROM segments s
           WHERE s.channel=? AND s.kind='voice' AND s.started_at < ?
             AND s.speaker=? AND s.is_panel=0 AND NULLIF(TRIM(s.audio_file), '') IS NOT NULL
             AND s.status IN ('playing', 'finished', 'skipped')
             AND (NOT EXISTS (SELECT 1 FROM newsroom_items n WHERE n.aired_segment_id=s.id)
                  OR EXISTS (SELECT 1 FROM newsroom_host_reads r WHERE r.segment_id=s.id))
           ORDER BY s.started_at DESC, s.rowid DESC LIMIT 1""", (channel, start, host),
    ).fetchone()
    return last["started_at"] if last and last["programme_key"] == key else None


def _exchange(row, host_lines, start, end):
    """Show only spoken lines that finished and still have consent."""
    state = row["state"]
    answer = None
    next_line = None
    decided = row["decision_at"]
    if decided >= end and row["replied_at"] is None and state != AskState.WITHDRAWN:
        outcome = "open_at_cut"
    elif state == AskState.ANSWERED:
        if row["reply_status"] == SegmentStatus.FINISHED:
            outcome, answer = "answered", row["answer"]
        elif row["reply_status"] == SegmentStatus.SKIPPED:
            outcome = "interrupted"
        elif row["reply_status"] == SegmentStatus.PLAYING:
            outcome = "playing"
        else:
            outcome = "not_aired"
    else:
        outcome = state
    if state in (AskState.EXPIRED, AskState.DECLINED) and row["asked_at"] <= decided < end:
        entries = host_lines.get(row["host"], ())
        index = bisect_left(entries, (decided,))
        if index < len(entries):
            at, segment = entries[index]
            next_line = {"id": segment, "started_at": at, "seconds_after_decision": at - decided}
    return {
        "ask_id": row["id"], "host": row["host"],
        "guest": row["guest"] if state != AskState.WITHDRAWN else None,
        "question_status": row["question_status"], "asked_at": row["asked_at"],
        "question_from_earlier_slot": row["asked_at"] < start,
        "question": row["question"] if row["question_status"] == SegmentStatus.FINISHED else None,
        "outcome": outcome, "answer": answer, "replied_at": row["replied_at"],
        "decision_at": decided if outcome in (AskState.EXPIRED, AskState.DECLINED) else None,
        "decision_from_earlier_slot": outcome in (AskState.EXPIRED, AskState.DECLINED) and decided < start,
        "next_host_line": next_line,
    }


def report(store, shift, *, offset, limit):
    channel, start, end = shift["channel"], shift["slot_start"], shift["slot_end"]
    # Before airtime keys were saved, only a scheduled occurrence can
    # be reconstructed from the booking itself. Never match by hour alone.
    key = shift["airtime_key"] or programme_identity(
        channel, shift["show_title"], start, end, shift["host"], shift["programme_booking_id"],
    )
    host_lines = defaultdict(list)
    breaks = Counter()
    tracks = introduced = originals = bulletins = starts = 0
    cursor = start
    unlogged = 0.0
    longest = None

    def gap(until):
        nonlocal unlogged, longest
        if until > cursor:
            length = until - cursor
            unlogged += length
            if longest is None or length > longest["seconds"]:
                longest = {"start": cursor, "end": until, "seconds": length}

    after = _last_other_start(store.db, channel, start, key)
    for row in _events(store.db, channel, start, end, key, after):
        at = row["started_at"]
        gap(at)
        cursor = max(cursor, min(end, row["ends_at"] or at))
        if row["music_at"] is not None and max(start, at) <= row["music_at"] < min(row["ends_at"] or at, end):
            originals += 1
        if at < start:
            continue
        starts += 1
        if row["kind"] == SegmentKind.TRACK:
            tracks += 1
            introduced += row["introduced"]
        elif row["kind"] == SegmentKind.SPOT:
            breaks[row["category"] or "unclassified"] += 1
        elif row["voiced"] and not row["is_panel"]:
            bulletins += row["news_kind"] == "bulletin"
            if row["speaker"] and row["speaker"] != "station" and (not row["news_kind"] or row["host_read"]):
                host_lines[row["speaker"]].append((at, row["id"]))
    gap(end)
    previous = None
    if shift["host"] in host_lines:
        previous = _prior_host_start(store.db, channel, key, shift["host"], start)
    turns = sorted(
        store.panel_turns(channel, start, end, airtime_key=key, previous_line=previous, after_programme=after),
        key=lambda r: (r["asked_at"], r["id"]),
    )
    page = turns[offset:offset + limit]
    return {
        "slot": {key: shift[key] for key in ("id", "channel", "slot_start", "slot_end", "show_title", "host", "status")},
        "clock": {"starts": starts, "unlogged_seconds": unlogged, "longest_gap": longest,
                  "identity_source": "airtime" if shift["airtime_key"] else "booking"},
        "presenter_starts": {host: len(lines) for host, lines in host_lines.items()},
        "tracks_started": tracks, "tracks_with_intro": introduced,
        "station_breaks": dict(breaks), "originals_started": originals, "bulletins_started": bulletins,
        "questions_started": sum(r["asked_at"] >= start for r in turns),
        "answers_started": sum(r["replied_at"] is not None for r in turns),
        "untrusted_content": True,
        "exchanges": [_exchange(row, host_lines, start, end) for row in page],
        "next_offset": offset + limit if len(turns) > offset + limit else None,
    }
