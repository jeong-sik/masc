"""A closed airtime window from the station ledger, independent of media retention."""

import json
import math
import sqlite3
from bisect import bisect_left
from collections import Counter, defaultdict
from datetime import datetime

from inputs import Refusal
from models import AskState, SegmentKind, SegmentStatus, programme_identity
from news_wire import sources_for_channel
from traffic import TOPIS
from weather_kma import URL as KMA_URL


HOST_LINE_WINDOW = 3


def _last_other_start(db, channel, start, end, key, *, ceiling=None):
    """Exclude starts from another programme or before an observed interruption."""
    # A channel can reopen with the same key, even within one clock hour.
    # Its displaced assignment moves to shift_history on replacement. Only
    # an assignment actually observed on air can break a continuous show.
    other = db.execute(
        """WITH stopped AS (
               SELECT id, updated_at FROM shifts
                WHERE channel=:channel AND status IN ('superseded', 'released')
               UNION ALL
               SELECT id, updated_at FROM shift_history
                WHERE channel=:channel AND status IN ('superseded', 'released')
           ), interruptions AS (
               SELECT MAX(updated_at) AS at FROM stopped s
                WHERE updated_at<:end
                  AND EXISTS (SELECT 1 FROM shift_airtime a
                               WHERE a.shift_id=s.id AND a.observed_at<=s.updated_at)
               UNION ALL
               SELECT MAX(closed_at) FROM channel_closures
                WHERE channel=:channel AND closed_at<:end
           )
           SELECT MAX(at) FROM (
               SELECT MAX(started_at) AS at FROM segments WHERE channel=:channel
                 AND started_at<:start AND programme_key IS NOT :key
                 AND (:ceiling IS NULL OR start_seq<=:ceiling)
               UNION ALL
               SELECT MAX(observed_at) FROM shift_airtime WHERE channel=:channel
                 AND observed_at<:start AND programme_key<>:key
               UNION ALL
               SELECT MAX(started_at) FROM segments
                WHERE channel=:channel AND started_at < (SELECT MAX(at) FROM interruptions)
                  AND (:ceiling IS NULL OR start_seq<=:ceiling)
           )""", {"channel": channel, "start": start, "key": key, "end": end, "ceiling": ceiling},
    ).fetchone()[0]
    return other if other is not None else float("-inf")


def _last_interruption(db, channel: str, programme: str, now: float) -> float:
    # Include interruptions at this exact read time in the half-open window.
    end = math.nextafter(now, math.inf)
    return _last_other_start(db, channel, end, end, programme)


def on_air_today(store, station, channel: str, now: float, feeds) -> dict:
    """Fresh, channel-local listening notes. A record of a broadcast, never new reporting."""
    start, _ = station.broadcast_day(now)
    params = {"day": start, "now": now, "channel": channel}
    result = {
        "local_time": datetime.fromtimestamp(now, station.tz()).isoformat(timespec="seconds"),
        "untrusted_content": True,
    }
    # All entries must have actually finished in this channel. Do not join
    # editable catalogue credits or return requests, briefs or proposed copy.
    completed = """s.channel=:channel AND s.status='finished'
                   AND s.started_at>=:day AND s.ends_at>=s.started_at+s.duration AND s.ends_at<=:now"""
    latest = "ORDER BY s.started_at DESC, s.rowid DESC LIMIT 1"
    song = store.db.execute(
        f"""SELECT s.started_at AS aired_at, t.artist, t.title FROM segments s
            JOIN track_air_credits t ON t.segment_id=s.id
            WHERE s.kind='track' AND {completed} {latest}""", params,
    ).fetchone()
    if song:
        result["last_song"] = dict(song)
    for category, url in (("weather", KMA_URL), ("traffic", TOPIS)):
        notice = store.db.execute(
            f"""SELECT s.started_at AS aired_at, s.text AS aired_text, p.valid_until
                  FROM segments s JOIN station_plays p ON p.segment_id=s.id AND p.channel=s.channel
                 WHERE s.kind='spot' AND p.category=:category AND p.valid_until>:now
                   AND s.text IS NOT NULL AND {completed} {latest}""",
            {**params, "category": category},
        ).fetchone()
        if notice:
            result[category] = {**dict(notice), "url": url}
    # Keep the original credit. A feed change cannot attribute yesterday's
    # reporting to another publisher, even with a matching URL.
    if selected := sources_for_channel(feeds, channel):
        news = store.db.execute(
            f"""SELECT s.started_at AS aired_at, s.text AS aired_text,
                       w.publisher, w.url, w.published_at, w.verified_at, w.expires_at
                  FROM segments s JOIN newsroom_items n ON n.aired_segment_id=s.id AND n.channel=s.channel
                  JOIN news_sources w ON w.item_id=n.id AND w.channel=s.channel
                 WHERE n.status='aired' AND s.text IS NOT NULL AND {completed}
                   AND w.source_id IN (SELECT value FROM json_each(:sources))
                   AND w.published_at<=w.verified_at AND w.verified_at<=s.started_at AND w.expires_at>:now
                   AND NOT EXISTS (SELECT 1 FROM news_air_corrections c WHERE c.item_id=n.id)
                 {latest}""",
            {**params, "sources": json.dumps(selected)},
        ).fetchone()
        if news:
            result["bulletin"] = dict(news)
    return result


def _spoken(line):
    return {k: line[k] for k in ("voice_segment_id", "aired_text", "ended_at")}


def recent_host_lines(store, channel: str, start: int, end: int, programme: str, host: str, now: float,
                      *, for_author: bool = False, with_first: bool = False) -> dict | None:
    """Three finished turns plus an optional earlier reading for the current script."""
    args = store, channel, start, end, programme, host, now
    recent = _host_lines(*args, for_author=for_author, archived=False)
    if recent and with_first and len(recent["lines"]) == HOST_LINE_WINDOW:
        first = _host_lines(*args, for_author=False, archived=False, first=True)
        if first:
            line = first["lines"][0]
            if all(item["voice_segment_id"] != line["voice_segment_id"] for item in recent["lines"]):
                # Cite only what went out. Exclude the original working notes,
                # review feedback and any song the presenter introduced.
                recent["first_line"] = _spoken(line)
    return recent


def review_line(store, channel, start, end, programme, host, now, segment):
    """Recheck the single citation in the current draft even if later lines displaced it."""
    view = _host_lines(store, channel, start, end, programme, host, now, for_author=False, archived=False,
                       reference=segment)
    if view:
        return _spoken(view["lines"][0])
    return None


def recent_invitations(store, channel, start, end, programme, host, now):
    """Compare the presenter's spoken handoffs even when several songs separate them."""
    page = _host_lines(store, channel, start, end, programme, host, now,
                       for_author=False, archived=False, invitations=True)
    if not page:
        return None
    lines = []
    for line in page["lines"]:
        words = line["aired_text"]
        excerpt = ({"aired_text": words} if len(words) <= 96 else
                   {"opening": words[:48], "ending": words[-48:]})
        lines.append({"ended_at": line["ended_at"], **excerpt})
    return {"untrusted_content": True, "lines": lines}


def earlier_wording(store, channel, start, end, programme, host, now, phrase):
    """One previous use of a draft phrase, without production metadata."""
    page = _host_lines(store, channel, start, end, programme, host, now, for_author=False,
                       archived=False, phrase=phrase)
    if page:
        line = page["lines"][0]
        return {"aired_text": line["aired_text"], "ended_at": line["ended_at"]}
    return None


def _host_lines(store, channel, start, end, programme, host, now, *, for_author, archived, reference=None,
                bounds=(0, None), first=False, invitations=False, phrase=None):
    # The playout sequence survives a clock correction. Older rows without
    # that evidence cannot establish what was actually heard most recently.
    params = {"channel": channel, "host": host, "key": programme, "start": start, "end": end,
              "line_window": HOST_LINE_WINDOW,
              "now": now, "archived": archived, "reference": reference,
              "floor": bounds[0] if archived else int(store.get_meta(f"host_lines_through:{channel}", "0")),
              "ceiling": bounds[1]}
    # The last three can be limited before the interruption check because
    # that check can only remove older turns. For the first line, consider
    # the whole slot and select the earliest survivor before joining notes.
    selection = ""
    if invitations:
        params["closed"] = int(store.get_meta(f"panel_closed_through:{channel}", "0"))
        # Read the broadcast voice, never the separate invitation sent to the guest.
        selection = """
                  AND s.rowid>:closed AND EXISTS (
                      SELECT 1 FROM panel_asks a
                      JOIN radio_scripts r ON r.voice_segment_id=a.ask_segment_id
                      JOIN radio_script_versions v USING(script_id,revision)
                      WHERE a.ask_segment_id=s.id AND a.channel=:channel AND a.host=:host
                      AND r.channel=a.channel AND r.author=a.host AND r.state='queued'
                      AND v.decision='approve' AND v.reviewed_at<=s.started_at
                      AND json_extract(v.copy_json,'$.ask_guest')=a.guest
                      AND json_extract(v.copy_json,'$.request_id') IS NULL
                  )"""
    elif phrase is not None:
        params.update(phrase=phrase, line_window=1)
        # Only an approved presenter recording. A literal comparison cannot
        # turn punctuation in the script into a wildcard or a search query.
        selection = """
                  AND instr(s.text,:phrase)>0 AND NOT s.standby_fill AND s.thread_id IS NULL
                  AND NOT EXISTS (SELECT 1 FROM listener_requests WHERE reply_segment_id=s.id)
                  AND NOT EXISTS (SELECT 1 FROM standby_offers WHERE accepted_segment_id=s.id)
                  AND EXISTS (
                      SELECT 1 FROM radio_scripts r JOIN radio_script_versions v USING(script_id,revision)
                       WHERE r.voice_segment_id=s.id AND r.channel=:channel AND r.author=:host
                         AND r.state='queued' AND v.decision='approve' AND v.reviewed_at<=s.started_at
                         AND json_extract(v.copy_json,'$.text')=s.text
                         AND json_extract(v.copy_json,'$.request_id') IS NULL
                         AND json_extract(v.copy_json,'$.ask_guest') IS NULL
                         AND json_extract(v.copy_json,'$.panel_reply') IS NULL
                         AND json_extract(v.copy_json,'$.newsroom') IS NULL
                         AND json_extract(v.copy_json,'$.excerpt_id') IS NULL)"""
    index = "INDEXED BY idx_segments_airtime" if first or invitations or phrase is not None else ""
    recent = "" if first else "ORDER BY start_seq DESC LIMIT :line_window"
    earliest = "ORDER BY l.start_seq LIMIT 1" if first else ""
    rows = store.db.execute(
        f"""WITH lines AS (
               SELECT id, text, ends_at, duration, start_seq FROM segments s {index}
                WHERE channel=:channel AND programme_key=:key AND speaker=:host AND kind='voice'
                  AND started_at>=:start AND started_at<:end AND start_seq>:floor
                  AND (:ceiling IS NULL OR s.start_seq<=:ceiling)
                  AND (:reference IS NULL OR s.id=:reference)
                  AND status='finished' AND duration>0 AND ends_at>=started_at+duration AND ends_at<=:now
                  AND NOT is_panel AND NOT station_fill
                  AND NULLIF(TRIM(text),'') IS NOT NULL AND NULLIF(TRIM(audio_file),'') IS NOT NULL
                  AND NOT EXISTS (SELECT 1 FROM newsroom_host_reads r WHERE r.segment_id=s.id)
                {selection}
                {recent}
           ), uninterrupted AS (
               SELECT l.* FROM lines l
                WHERE :archived OR l.start_seq > COALESCE((
                   SELECT MAX(later.start_seq) FROM segments later INDEXED BY idx_segments_start_seq
                    -- Put the tight bound first. On an unanalyzed database
                    -- SQLite can otherwise choose zero for the index seek.
                    WHERE later.start_seq>=(SELECT MIN(start_seq) FROM lines) AND later.start_seq>0
                      AND later.channel=:channel
                      AND (later.programme_key IS NOT :key OR EXISTS (
                          SELECT 1 FROM channel_closures c WHERE c.segment_id=later.id AND c.channel=:channel
                      ))
                ), 0)
                {earliest}
           ), songs AS (
               SELECT i.intro_segment_id, MAX(t.start_seq) AS start_seq, c.artist, c.title
                 FROM segments t JOIN track_intros i ON i.track_segment_id=t.id
                 JOIN track_air_credits c ON c.segment_id=t.id
                WHERE t.channel=:channel AND t.programme_key=:key AND t.speaker=:host AND t.kind='track'
                  AND t.started_at>=:start AND t.started_at<:end AND t.started_at<=:now AND t.started_at<t.ends_at
                  AND (:ceiling IS NULL OR t.start_seq<=:ceiling)
                  AND t.status IN ('playing','finished','skipped')
                GROUP BY i.intro_segment_id HAVING COUNT(*)=1
           )
           SELECT l.id AS voice_segment_id, l.text AS aired_text, l.ends_at AS ended_at, l.duration AS seconds,
                  s.artist, s.title, json_extract(v.copy_json,'$.self_review') AS self_review, v.feedback
             FROM uninterrupted l LEFT JOIN songs s ON s.intro_segment_id=l.id AND s.start_seq>l.start_seq
             LEFT JOIN radio_scripts r ON r.voice_segment_id=l.id AND r.author=:host
                  AND r.channel=:channel AND r.state='queued'
             LEFT JOIN radio_script_versions v ON v.script_id=r.script_id AND v.revision=r.revision
                  AND v.decision='approve'
            ORDER BY l.start_seq DESC""", params)
    lines = []
    for row in rows:
        line = {key: row[key] for key in ("voice_segment_id", "aired_text", "ended_at", "seconds")}
        if row["self_review"] is not None:
            line["self_review"] = json.loads(row["self_review"])
            if for_author and row["feedback"]:
                line["self_review_feedback"] = row["feedback"]
        if row["title"] is not None:
            line["song_started"] = {"artist": row["artist"], "title": row["title"]}
        lines.append(line)
    return {"untrusted_content": True, "lines": lines} if lines else None


def set_aside_recording(store, channel, host, recent, now):
    """The author's last reviewed song removed from a completed link, until a song starts."""
    if not recent:
        return None
    # Use the same completed lines and interruption boundary as the comparison.
    # A later edit of the speech can separate the drop from final approval.
    # A station original starts after its spoken introduction. Keep the
    # observed onset across clock corrections, as in station_music_since.
    ids = [line["voice_segment_id"] for line in recent["lines"]]
    row = store.db.execute(
        """SELECT s.script_id, pick.revision, json_extract(pick.copy_json,'$.recording') AS recording
           FROM json_each(?) ids
           CROSS JOIN segments line ON line.id=ids.value
           CROSS JOIN radio_scripts s ON s.voice_segment_id=line.id
           JOIN radio_script_versions final ON final.script_id=s.script_id AND final.revision=s.revision
           JOIN radio_script_versions pick ON pick.script_id=s.script_id AND pick.revision<s.revision
           JOIN radio_script_versions edit ON edit.script_id=s.script_id AND edit.revision=pick.revision+1
           WHERE s.channel=? AND s.author=? AND s.state='queued' AND s.track_segment_id IS NULL
             AND final.decision='approve' AND pick.decision='revise'
             AND json_extract(pick.copy_json,'$.track_id')=json_extract(pick.copy_json,'$.recording.id')
             AND json_type(edit.copy_json,'$.track_id')='null'
             AND NOT EXISTS (
                 SELECT 1 FROM segments song INDEXED BY idx_segments_start_seq
                 LEFT JOIN interludes i ON i.segment_id=song.id
                 WHERE song.start_seq>line.start_seq AND song.start_seq>0 AND song.channel=s.channel
                   AND (song.kind='track' OR (i.music_at<song.ends_at AND
                        (i.music_at<=? OR song.status!='playing' OR song.id=(
                            SELECT json_extract(value,'$[0]') FROM meta WHERE key='heard_song:' || song.channel
                        )))))
           ORDER BY line.start_seq DESC, pick.revision DESC LIMIT 1""", (json.dumps(ids), channel, host, now),
    ).fetchone()
    if row:
        return {"script_id": row["script_id"], "revision": row["revision"], "recording": json.loads(row["recording"])}
    return None


def _observation(store, shift) -> sqlite3.Row | None:
    return store.db.execute(
        """SELECT seq, programme_key, after_start_seq, through_start_seq
           FROM shift_airtime WHERE shift_id=? AND channel=?
           ORDER BY seq DESC LIMIT 1""", (shift["id"], shift["channel"]),
    ).fetchone()


def _start_number(value: object) -> int | None:
    if value is None:
        return None
    if not isinstance(value, int) or value < 0:
        raise sqlite3.DataError("Invalid microphone start number")
    return value


def _start_range(observed: sqlite3.Row) -> tuple[int, int] | None:
    floor = _start_number(observed["after_start_seq"])
    ceiling = _start_number(observed["through_start_seq"])
    if floor is None or ceiling is None:
        return None
    if ceiling < floor:
        raise sqlite3.DataError("Microphone start numbers out of order")
    return floor, ceiling


def host_aircheck(store, shift):
    """Private part of a completed host's report, fenced by recorded airtime instead of the live cursor."""
    observed = _observation(store, shift)
    # A clock adjustment can put a previous start after this observation
    # by wall time. Only the two recorded positions identify this turn.
    if observed is None or (bounds := _start_range(observed)) is None:
        return None
    start, end = shift["slot_start"], shift["slot_end"]
    view = _host_lines(store, shift["channel"], start, end, observed["programme_key"],
                       shift["host"], end, for_author=True, archived=True, bounds=bounds)
    if not view:
        return None
    note = store.db.execute(
        """SELECT revision, voice_segment_id, observation, change FROM shift_reflections
           WHERE shift_id=? AND host=?""", (shift["id"], shift["host"]),
    ).fetchone()
    view["reflection_revision"] = note["revision"] if note else 0
    if note and any(line["voice_segment_id"] == note["voice_segment_id"] for line in view["lines"]):
        view["reflection"] = {k: note[k] for k in ("voice_segment_id", "observation", "change")}
    return view


def reflect(store, shift, revision, note, mark_effect):
    """Edit only the private lesson. Approval, the aired words and the queue stay intact."""
    view = host_aircheck(store, shift)
    if not view or not any(line["voice_segment_id"] == note["voice_segment_id"] for line in view["lines"]):
        raise Refusal("stale_self_review", "Choose your own completed line from this shift's my_aircheck")
    if view.get("reflection") == note:
        return view
    if view["reflection_revision"] != revision:
        raise Refusal("stale_reflection", "Read my_aircheck again before correcting your reflection")
    mark_effect()
    store.db.execute(
        """INSERT INTO shift_reflections(shift_id,host,revision,voice_segment_id,observation,change)
           VALUES (?,?,?,?,?,?) ON CONFLICT(shift_id) DO UPDATE SET
             revision=excluded.revision, voice_segment_id=excluded.voice_segment_id,
             observation=excluded.observation, change=excluded.change""",
        (shift["id"], shift["host"], revision + 1, note["voice_segment_id"], note["observation"], note["change"]),
    )
    return {**view, "reflection_revision": revision + 1, "reflection": note}


def previous_shift_id(store, shift):
    """Offer the active presenter a route back to their own last report on this channel."""
    previous = store.db.execute(
        """SELECT id FROM shifts s WHERE host=? AND channel=? AND status='completed'
             AND slot_start<? AND slot_end<=?
             AND EXISTS (SELECT 1 FROM shift_airtime a WHERE a.shift_id=s.id AND a.channel=s.channel)
           ORDER BY slot_start DESC LIMIT 1""",
        (shift["host"], shift["channel"], shift["slot_start"], shift["slot_start"]),
    ).fetchone()
    return previous["id"] if previous else None


def aired_dialogue(store, channel: str, start: int, end: int, programme: str,
                   host: str, thread: str | None, now: float) -> dict | None:
    """What listeners have heard in the discussion, for the host and the editor."""
    def completed(turn):
        return (turn["asked_at"] <= now and turn["host"] == host and turn["state"] == AskState.ANSWERED
                and turn["question_status"] == turn["reply_status"] == SegmentStatus.FINISHED
                and turn["ends_at"] is not None and turn["ends_at"] <= now
                and turn["reply_ended_at"] is not None and turn["reply_ended_at"] <= now)

    def spoken(turn):
        return {k: turn[k] for k in ("turn_index", "host", "guest", "question", "answer")}

    after = _last_interruption(store.db, channel, programme, now)
    closed = int(store.get_meta(f"panel_closed_through:{channel}", "0"))
    rows = store.panel_turns(channel, start, end, airtime_key=programme, after_programme=after)
    turns = [t for t in rows if start <= t["asked_at"] and t["question_order"] > closed
             and (not thread or t["thread_id"] == thread)]
    # A song introduction need not have a thread. Select the latest question
    # before checking completion, so a refusal cannot resurrect an old topic.
    latest = max(turns, key=lambda t: (t["question_seq"], t["asked_at"], t["question_order"]), default=None)
    if not latest or not completed(latest):
        return None
    # Compare playout order before wall times. Legacy rows have no start
    # sequence. Still exclude notes that have not sounded on this clock.
    music = store.db.execute(
        """SELECT 1 FROM segments
           WHERE channel=?1 AND kind='track' AND started_at BETWEEN ?2 AND ?3 AND started_at<ends_at
             AND (start_seq,started_at)>=(?4,?5)
           UNION ALL
           SELECT 1 FROM interludes i JOIN segments s ON s.id=i.segment_id
           WHERE i.music_at BETWEEN ?2 AND ?3 AND s.channel=?1 AND s.started_at IS NOT NULL
             AND (s.start_seq,i.music_at)>=(?4,?5) AND i.music_at<s.ends_at
           UNION ALL
           SELECT 1 FROM segments s JOIN station_plays p ON p.segment_id=s.id AND p.channel=s.channel
           WHERE s.channel=?1 AND s.kind='spot' AND s.started_at BETWEEN ?2 AND ?3 AND s.started_at<s.ends_at
             AND (s.start_seq,s.started_at)>=(?4,?5) AND p.category IN ('opening','signal') LIMIT 1""",
        (channel, start, now, latest["reply_seq"], latest["reply_ended_at"]),
    ).fetchone()
    result = {
        "thread_id": latest["thread_id"],
        "latest": spoken(latest),
        "music_since_reply": music is not None,
    }
    # A long wait for a writer can sound seamless on paper. Only count
    # complete station spots with known playout order. Wall time includes
    # everything since the answer, not just these spots or dead air.
    ended = latest["reply_ended_at"]
    spots = store.db.execute(
        """SELECT COUNT(*) FROM segments s JOIN station_plays p ON p.segment_id=s.id AND p.channel=s.channel
           WHERE s.channel=? AND s.kind='spot' AND s.started_at BETWEEN ? AND ? AND s.programme_key=?
             AND s.station_fill=1 AND s.status='finished' AND s.start_seq>? AND s.duration>0
             AND p.category IN ('bumper','promo','weather','traffic')
             AND s.ends_at>=s.started_at+s.duration AND s.ends_at<=?""",
        (channel, start, now, programme, latest["reply_seq"], now),
    ).fetchone()[0] if latest["reply_seq"] > 0 else 0
    if spots:
        result["reply_interval"] = {"seconds": int(now - ended), "finished_spots": spots}
    # A solo turn may be a rebuttal, a song introduction or a sign-off.
    # Only a known start after the reply is evidence. Earlier stores have
    # zero for starts outside their saved tail. Select before checking the
    # clock so an earlier sign-off cannot replace a later finished thought.
    comment = store.db.execute(
        """SELECT s.text, s.ends_at AS ended_at FROM segments s INDEXED BY idx_segments_thread
           WHERE s.thread_id=? AND s.channel=? AND s.programme_key=? AND s.speaker=?
             AND s.kind='voice' AND s.is_panel=0 AND s.status='finished'
             AND s.start_seq>? AND s.started_at<s.ends_at
             AND NULLIF(TRIM(s.audio_file),'') IS NOT NULL AND NULLIF(TRIM(s.text),'') IS NOT NULL
             AND NOT EXISTS (SELECT 1 FROM panel_asks a WHERE a.ask_segment_id=s.id)
           ORDER BY s.start_seq DESC LIMIT 1""",
        (latest["thread_id"], channel, programme, host, latest["reply_seq"]),
    ).fetchone()
    if comment and comment["ended_at"] <= now:
        result["host_comment"] = dict(comment)
    if latest["turn_index"] > 1:
        opening = next((t for t in turns if t["thread_id"] == latest["thread_id"] and t["turn_index"] == 1), None)
        if opening and completed(opening):
            result["opening"] = spoken(opening)
    return result


def standby_history(store, offer: dict, now: float) -> dict:
    """Latest completed presenter and cover lines in the offered slot and assignment."""
    after = _last_interruption(store.db, offer["channel"], offer["programme_key"], now)
    params = {**offer, "now": now, "after": after,
              "tail": store.get_meta(f"playout_tail:{offer['channel']}", "[]")}
    # A check-in identifies the last presenter start even after station
    # notices have displaced it from the three actual starts in the tail.
    current = store.db.execute(
        """SELECT h.last_checkin_at FROM shifts h JOIN shift_airtime a ON a.shift_id=h.id
           WHERE h.channel=:channel AND h.slot_start=:slot_start AND h.host=:primary_host
             AND h.status='on_air' AND a.programme_key=:programme_key
             AND a.seq=(SELECT MAX(seq) FROM shift_airtime WHERE channel=:channel)""", params,
    ).fetchone()
    params["checkin"] = current[0] if current else None
    closure = store.db.execute(
        """SELECT s.rowid, c.closed_at FROM channel_closures c JOIN segments s ON s.id=c.segment_id
           WHERE c.channel=:channel ORDER BY s.rowid DESC LIMIT 1""", params,
    ).fetchone()
    params["closed_through"], params["closed_at"] = closure or (0, None)
    columns = """SELECT s.text, s.started_at, s.ends_at,
                        COALESCE((SELECT key FROM json_each(:tail) WHERE value=s.id), 3) AS tail_order
                 FROM segments s """
    # A clock correction can put a new check-in before a previous close.
    # Only a line admitted after that close in the current shift qualifies.
    latest = """
             AND s.channel=:channel AND s.programme_key=:programme_key
             AND s.kind='voice' AND s.is_panel=0 AND s.status='finished'
             AND s.started_at>=:slot_start AND s.started_at<:now AND s.ends_at>s.started_at AND s.ends_at<=:now
             AND NULLIF(s.audio_file,'') IS NOT NULL
             AND s.rowid>:closed_through
             AND (s.started_at>:after OR (s.speaker=:primary_host AND s.started_at=:checkin
                                          AND s.started_at<=:closed_at))
           ORDER BY tail_order, (s.speaker=:primary_host AND s.started_at=:checkin) DESC,
                    s.started_at DESC, s.rowid DESC LIMIT 1"""
    host = store.db.execute(columns + "WHERE s.speaker=:primary_host" + latest, params).fetchone()
    cover = store.db.execute(
        columns + """JOIN standby_offers o INDEXED BY idx_standby_seg ON o.accepted_segment_id=s.id
           WHERE s.speaker=:relief_host AND TRIM(COALESCE(s.text,''))!=''
             AND o.channel=s.channel AND o.programme_key=s.programme_key
             AND o.relief_host=s.speaker AND o.primary_host=:primary_host AND o.state='accepted'""" + latest,
        params,
    ).fetchone()
    history = {}
    if host and (host["text"] or "").strip():
        history["last_host_line"] = {"text": host["text"], "ended_at": host["ends_at"]}
    if cover:
        history["previous_relief"] = {
            "text": cover["text"], "ended_at": cover["ends_at"],
            "primary_spoke_since": host is not None and (
                host["tail_order"] < cover["tail_order"] if host["tail_order"] != cover["tail_order"]
                else host["started_at"] >= cover["ends_at"]
            ),
        }
    return history


def _events(db, channel, start, end, key, after, bounds):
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
               intro.started_at AS intro_start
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
               AND (:ceiling IS NULL OR intro.start_seq<=:ceiling)
               AND (:floor IS NULL OR intro.started_at<:start OR intro.start_seq>:floor)
               AND intro.started_at < intro.ends_at AND intro.ends_at <= s.started_at
         WHERE s.channel=:channel AND s.programme_key=:key AND s.started_at < :end AND s.started_at>:after
           AND (:ceiling IS NULL OR s.start_seq<=:ceiling)
           AND (:floor IS NULL OR s.started_at<:start OR s.start_seq>:floor)
           AND NOT EXISTS (SELECT 1 FROM channel_closures c WHERE c.channel=s.channel
                            AND c.closed_at=s.started_at AND c.segment_id=s.id)
           AND s.started_at >= COALESCE((
               SELECT MAX(started_at) FROM segments
                WHERE channel=:channel AND started_at < :start
                  AND (:ceiling IS NULL OR start_seq<=:ceiling)
           ), :start)
           AND s.status IN ('playing', 'finished', 'skipped')
         ORDER BY s.started_at, s.rowid
        """, {"channel": channel, "start": start, "end": end, "key": key, "after": after, **bounds},
    )


def _prior_host_line(db, channel, key, host, start, after, ceiling):
    """A return in this window can only resolve misses after the last earlier host line."""
    last = db.execute(
        """SELECT s.id, s.started_at FROM segments s
           WHERE s.channel=? AND s.kind='voice' AND s.started_at < ?
             AND s.started_at > ? AND s.programme_key=? AND s.ends_at > s.started_at
             AND s.speaker=? AND s.is_panel=0 AND NULLIF(TRIM(s.audio_file), '') IS NOT NULL
             AND (?6 IS NULL OR s.start_seq<=?6)
             AND s.status IN ('playing', 'finished', 'skipped')
             AND (NOT EXISTS (SELECT 1 FROM newsroom_items n WHERE n.aired_segment_id=s.id)
                  OR EXISTS (SELECT 1 FROM newsroom_host_reads r WHERE r.segment_id=s.id))
           ORDER BY s.started_at DESC, s.rowid DESC LIMIT 1""", (channel, start, after, key, host, ceiling),
    ).fetchone()
    # A skipped question can have a decision even without a prior audible line.
    return (last["started_at"], last["id"]) if last else (after, "")


def _exchange(row, host_lines, start, end, continuous):
    """Show only spoken lines that finished and still have consent."""
    state = row["state"]
    answer = None
    next_line = None
    decided = row["decision_at"]
    replied = row["replied_at"]
    asked = row["asked_at"]
    if replied is not None and not continuous(asked, replied):
        replied = None
        state = "unlinked"
    if state in (AskState.EXPIRED, AskState.DECLINED) and not continuous(asked, decided):
        state = "unlinked"
    if decided >= end and replied is None and state != AskState.WITHDRAWN:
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
        # A decision can share the question's timestamp. Only another
        # segment can be the presenter's return.
        if index < len(entries) and entries[index][1] == row["ask_segment_id"]:
            index += 1
        if index < len(entries):
            at, segment = entries[index]
            if continuous(asked, at):
                next_line = {"id": segment, "started_at": at, "seconds_after_decision": at - decided}
    if asked < start and replied is None and next_line is None and not (
        outcome in (AskState.EXPIRED, AskState.DECLINED) and start <= decided < end
    ):
        return None
    return {
        "ask_id": row["id"], "host": row["host"],
        "guest": row["guest"] if state != AskState.WITHDRAWN else None,
        "question_status": row["question_status"], "asked_at": row["asked_at"],
        "question_from_earlier_slot": row["asked_at"] < start,
        "question": row["question"] if row["question_status"] == SegmentStatus.FINISHED else None,
        "outcome": outcome, "answer": answer, "replied_at": replied,
        "decision_at": decided if outcome in (AskState.EXPIRED, AskState.DECLINED) else None,
        "decision_from_earlier_slot": outcome in (AskState.EXPIRED, AskState.DECLINED) and decided < start,
        "next_host_line": next_line,
    }


def chosen_songs(db, channel, start, end):
    """The songs the team left for these hours, whoever presented them in the end."""
    return [dict(row) for row in db.execute(
        """SELECT c.track_id, t.artist, t.title, c.reason, c.chosen_by
             FROM show_songs c JOIN tracks t ON t.id=c.track_id
            WHERE c.channel=? AND c.slot_start=? AND c.slot_end=? ORDER BY c.position""",
        (channel, start, end))]


def played_songs(db, channel, start, end):
    """What the channel played in the same hours, under the names it aired with.

    The counts of a report stop where its presenter's turn does. A song the
    team chose can have played before that turn, so this list goes by the hours.
    """
    return [dict(row) for row in db.execute(
        """SELECT s.started_at, s.status,
                  CASE WHEN s.status!='playing' THEN MIN(s.ends_at, s.started_at + s.duration) - s.started_at
                  END AS seconds,
                  s.track_id, COALESCE(c.artist, t.artist) AS artist, COALESCE(c.title, t.title) AS title,
                  s.speaker AS played_by
             FROM segments s
             LEFT JOIN track_air_credits c ON c.segment_id=s.id
             LEFT JOIN tracks t ON t.id=s.track_id
            WHERE s.channel=? AND s.kind='track' AND s.started_at>=? AND s.started_at<?
              AND s.ends_at>s.started_at AND s.status IN ('playing', 'finished', 'skipped')
            ORDER BY s.started_at, s.rowid""", (channel, start, end))]


def report(store, shift, *, offset, limit):
    channel, start, end = shift["channel"], shift["slot_start"], shift["slot_end"]
    # Public programme totals can use the booked occurrence. Only the
    # private report requires both observations of the microphone.
    observation = _observation(store, shift)
    recorded = observation["programme_key"] if observation else None
    start_range = _start_range(observation) if observation is not None else None
    floor, ceiling = start_range or (None, None)
    bounds = {"floor": floor, "ceiling": ceiling}
    key = recorded or programme_identity(
        channel, shift["show_title"], start, end, shift["host"], shift["programme_booking_id"],
    )
    presenter_starts = Counter()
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

    # Earlier shifts and later segments both matter. A second presenter may
    # take the booth and leave within the same hour, replacing its shift row.
    after = _last_other_start(store.db, channel, start, end, key, ceiling=ceiling)
    if start_range and (after >= start or store.db.execute(
        """SELECT 1 FROM shift_airtime WHERE channel=? AND observed_at>=? AND observed_at<?
           AND seq<? LIMIT 1""", (channel, start, end, observation["seq"]),
    ).fetchone()):
        # Even a silent earlier assignment broke continuity. Within this
        # slot use playout order instead of a displaced host's clock.
        after = math.nextafter(start, -math.inf)
    switches = [r[0] for r in store.db.execute(
        """SELECT started_at FROM segments WHERE channel=:channel AND started_at>=:start AND started_at<:end
             AND programme_key IS NOT :key
             AND (:floor IS NULL OR (start_seq>:floor AND start_seq<=:ceiling))
           UNION ALL
           SELECT observed_at FROM shift_airtime
             WHERE channel=:channel AND observed_at>=:start AND observed_at<:end AND programme_key<>:key
               AND (:floor IS NULL OR seq>:observation)
           ORDER BY 1""", {"channel": channel, "start": start, "end": end, "key": key,
                            "observation": observation["seq"] if observation else None, **bounds},
    )]

    def continuous(first, last):
        pos = bisect_left(switches, first)
        return first > after and (pos == len(switches) or switches[pos] > last)

    for row in _events(store.db, channel, start, end, key, after, bounds):
        at = row["started_at"]
        gap(at)
        pos = bisect_left(switches, at)
        until = min(row["ends_at"] or at, switches[pos] if pos < len(switches) else end)
        cursor = max(cursor, until)
        if row["music_at"] is not None and max(start, at) <= row["music_at"] < until:
            originals += 1
        if at < start:
            continue
        starts += 1
        if row["kind"] == SegmentKind.TRACK:
            tracks += 1
            introduced += row["intro_start"] is not None and continuous(row["intro_start"], at)
        elif row["kind"] == SegmentKind.SPOT:
            breaks[row["category"] or "unclassified"] += 1
        elif row["voiced"] and not row["is_panel"]:
            bulletins += row["news_kind"] == "bulletin"
            if row["speaker"] and row["speaker"] != "station" and (not row["news_kind"] or row["host_read"]):
                presenter_starts[row["speaker"]] += 1
                # An immediate skip can share the question's start. Queue
                # insertion order cannot prove the presenter spoke again.
                if until > at:
                    host_lines[row["speaker"]].append((at, row["id"]))
    gap(end)
    previous = None
    if shift["host"] in host_lines:
        previous = _prior_host_line(store.db, channel, key, shift["host"], start, after, ceiling)
    rows = store.panel_turns(channel, start, end, airtime_key=key, previous_line=previous,
                             after_programme=after, start_range=start_range)
    turns = [turn for row in rows if (turn := _exchange(row, host_lines, start, end, continuous))]
    turns.sort(key=lambda r: (r["asked_at"], r["ask_id"]))
    page = turns[offset:offset + limit]
    return {
        "slot": {key: shift[key] for key in ("id", "channel", "slot_start", "slot_end", "show_title", "host", "status")},
        "clock": {"starts": starts, "unlogged_seconds": unlogged, "longest_gap": longest,
                  "identity_source": "airtime" if recorded else "booking"},
        "presenter_starts": dict(presenter_starts),
        "tracks_started": tracks, "tracks_with_intro": introduced,
        "song_list": chosen_songs(store.db, channel, start, end),
        "songs": played_songs(store.db, channel, start, end),
        "station_breaks": dict(breaks), "originals_started": originals, "bulletins_started": bulletins,
        "questions_started": sum(r["asked_at"] >= start for r in turns),
        "answers_started": sum(r["replied_at"] is not None for r in turns),
        "untrusted_content": True,
        "exchanges": page,
        "next_offset": offset + limit if len(turns) > offset + limit else None,
    }
