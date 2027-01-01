"""DJ shift commitments and standby relief failover persistence methods for RadioStore."""

from __future__ import annotations

import math
import os
import sqlite3
import time
from collections.abc import Callable

from models import (
    AskState,
    SegmentKind,
    SegmentStatus,
    ShiftStatus,
    SignalKind,
    StandbyState,
    handle,
    identity,
    plain,
    slug,
)
from reading_clock import ReadingRole
from store_session import StoreSession


class ShiftsStoreMixin(StoreSession):
    # ---- DJ Shift Commitments (2-Hour Booth Continuity) ----

    def _row_to_shift(self, row: sqlite3.Row | None) -> dict | None:
        return dict(row) if row is not None else None

    def find_shift_conflict(
        self,
        host: str,
        channel: str,
        slot_start: int,
        slot_end: int,
        *,
        exclude_id: str | None = None,
        current: Callable[[dict], bool] | None = None,
    ) -> dict | None:
        rows = self.db.execute(
            """
            SELECT id, channel, slot_start, slot_end, show_title, host, roster_managed FROM shifts
            WHERE host = ? AND channel != ? AND (? IS NULL OR id != ?)
              AND status IN (?, ?)
              AND slot_start < ? AND slot_end > ?
            """,
            (
                handle(host), slug(channel, "channel"), exclude_id, exclude_id,
                ShiftStatus.COMMITTED.value, ShiftStatus.ON_AIR.value, int(slot_end), int(slot_start),
            ),
        )
        # Several shorter shifts can overlap the same proposed programme.
        for row in rows:
            candidate = dict(row)
            if current is None or current(candidate):
                return candidate
        return None

    def upsert_shift(
        self,
        *,
        channel: str,
        slot_start: int,
        slot_end: int,
        show_title: str,
        host: str,
        status: ShiftStatus = ShiftStatus.COMMITTED,
        roster_managed: bool = False,
        continue_roster: bool = False,
        note: str = "",
        now: float | None = None,
    ) -> dict:
        cid = slug(channel, "channel")
        clean_host = handle(host)
        if not isinstance(slot_start, int) or not isinstance(slot_end, int) or slot_end <= slot_start:
            raise ValueError("Shift requires valid slot_start < slot_end")
        clean_title = plain(show_title, 120) if show_title else cid
        clean_note = plain(note, 200) if note else ""
        ts = time.time() if now is None else now
        with self.transaction():
            prior = self.get_shift(cid, slot_start)
            if prior and (prior["host"], prior["status"], prior["slot_end"], prior["show_title"],
                          prior["note"], prior["roster_managed"]) == (
                clean_host, status.value, slot_end, clean_title, clean_note, roster_managed,
            ):
                return prior
            if status in (ShiftStatus.COMMITTED, ShiftStatus.ON_AIR):
                conflict = self.db.execute(
                    """
                    SELECT id, channel, slot_start, slot_end FROM shifts
                    WHERE host = ? AND channel != ?
                      AND status IN (?, ?)
                      AND slot_start < ? AND slot_end > ?
                    LIMIT 1
                    """,
                    (clean_host, cid, ShiftStatus.COMMITTED.value, ShiftStatus.ON_AIR.value, slot_end, slot_start),
                ).fetchone()
                if conflict is not None:
                    raise ValueError(
                        f"Host '{clean_host}' already has an overlapping shift commitment on channel '{conflict['channel']}'"
                    )
                if (prior and prior["status"] in (ShiftStatus.COMMITTED, ShiftStatus.ON_AIR)
                        and (prior["host"], prior["slot_end"], prior["show_title"]) == (clean_host, slot_end, clean_title)):
                    # Confirmation and note edits are not handovers. Keep the
                    # original programme, decision handle and airtime counters.
                    self.db.execute(
                        """UPDATE shifts SET status = ?, note = ?, roster_managed = ?, updated_at = ?
                           WHERE id = ?""",
                        (status.value, clean_note, roster_managed, ts, prior["id"]),
                    )
                    self._observe_shift_change(prior, status, ts)
                    return self.get_shift_by_id(prior["id"])
            shift_id = identity("radio-shift-v2", cid, slot_start, clean_host, os.urandom(16).hex())
            self.db.execute(
                """
                INSERT INTO shifts(
                    id, channel, slot_start, slot_end, show_title, host, status,
                    note, roster_managed, programme_booking_id, breaks_delivered, missed_breaks,
                    last_checkin_at, created_at, updated_at
                ) VALUES(?, ?, ?, ?, ?, ?, ?, ?, ?, ?, 0, 0, NULL, ?, ?)
                ON CONFLICT(channel, slot_start) DO UPDATE SET
                    id = excluded.id, created_at = excluded.created_at,
                    roster_managed = excluded.roster_managed,
                    programme_booking_id = excluded.programme_booking_id,
                    breaks_delivered = 0, missed_breaks = 0, last_checkin_at = NULL,
                    slot_end = excluded.slot_end,
                    show_title = excluded.show_title,
                    host = excluded.host,
                    status = excluded.status,
                    note = excluded.note,
                    updated_at = excluded.updated_at
                """,
                (shift_id, cid, slot_start, slot_end, clean_title, clean_host, status.value, clean_note,
                 roster_managed, None if roster_managed or continue_roster else shift_id, ts, ts),
            )
            row = self.db.execute("SELECT * FROM shifts WHERE channel = ? AND slot_start = ?", (cid, slot_start)).fetchone()
        return dict(row)

    def on_air_channels(self) -> set[str]:
        """Include a slot that ended before the first tick after restart."""
        return {row[0] for row in self.db.execute("SELECT DISTINCT channel FROM shifts WHERE status='on_air'")}

    def _close_host_lines(self, channel: str, *, entering: str | None = None) -> None:
        # A closure can follow a clock reset. Remember the actual latest
        # start even if its wall timestamp is in the future. A first tick
        # observing a programme already on air keeps that programme's words.
        self.db.execute(
            """INSERT INTO meta(key, value)
               SELECT 'host_lines_through:' || channel, start_seq FROM segments
                WHERE channel=?1 AND start_seq>0 AND (?2 IS NULL OR programme_key IS NOT ?2)
                  AND id=(SELECT json_extract(value, '$[0]') FROM meta WHERE key='playout_tail:' || ?1)
               ON CONFLICT(key) DO UPDATE SET value=excluded.value""", (channel, entering),
        )

    def record_channel_closure(self, channel: str, now: float) -> None:
        """Keep the last starts, including ties with a same-clock restart."""
        with self.transaction():
            self._close_host_lines(channel)
            for row in self.db.execute("SELECT id FROM shifts WHERE channel=? AND status='on_air'", (channel,)):
                self._end_shift_lines(row["id"])
            self.db.execute(
                """INSERT INTO channel_closures(channel, closed_at, segment_id)
                   SELECT channel, :now, id FROM segments
                    WHERE channel=:channel AND started_at=(
                        SELECT MAX(started_at) FROM segments WHERE channel=:channel AND started_at<=:now
                    )
                    ON CONFLICT DO NOTHING""",
                {"channel": channel, "now": now},
            )

    def held_shift_at(self, row: dict, host: str, at: float, *, planned: bool = False) -> bool:
        """The recurring roster can predate its first tick. A cover cannot."""
        if row["status"] not in (ShiftStatus.COMMITTED, ShiftStatus.ON_AIR, ShiftStatus.COMPLETED):
            return False
        if row["host"] != host:
            return False
        if not row["programme_booking_id"]:
            return row["created_at"] <= at or (planned and row["roster_managed"])
        if row["created_at"] > at:
            return False
        # A recorded invitation is not a commitment until its acceptance.
        history = self.db.execute(
            """SELECT status, updated_at FROM shift_history
               WHERE channel=? AND slot_start=? AND id=?""",
            (row["channel"], row["slot_start"], row["id"]),
        ).fetchall()
        return (not any(s["status"] == ShiftStatus.INVITED for s in history)
                or any(s["status"] in (ShiftStatus.COMMITTED, ShiftStatus.ON_AIR)
                       and s["updated_at"] <= at for s in (*history, row))
                or self.db.execute(
                    "SELECT 1 FROM shift_airtime WHERE shift_id=? AND observed_at<=? LIMIT 1",
                    (row["id"], at),
                ).fetchone() is not None)

    def shift_programme(self, shift_id: str) -> str | None:
        row = self.db.execute(
            "SELECT programme_key FROM shift_airtime WHERE shift_id=? ORDER BY seq DESC LIMIT 1", (shift_id,),
        ).fetchone()
        return row[0] if row else None

    def _observe_shift_change(self, row, status: ShiftStatus, now: float) -> None:
        if status == ShiftStatus.COMPLETED:
            self._end_shift_lines(row["id"])
        elif status == ShiftStatus.ON_AIR and row["status"] != ShiftStatus.ON_AIR:
            # Both booking confirmation and direct acceptance can resume
            # an assignment whose ID and programme key remain cached.
            if key := self.shift_programme(row["id"]):
                self.record_shift_programme(row["id"], key, now)

    def _end_shift_lines(self, shift_id: str) -> None:
        # Both ends use the playout ledger. The timestamps on successive
        # assignments can overlap after a correction of the station clock.
        self.db.execute(
            """UPDATE shift_airtime SET through_start_seq=(
                   SELECT COALESCE(MAX(start_seq),0) FROM segments WHERE start_seq>0)
               WHERE shift_id=? AND through_start_seq IS NULL""", (shift_id,),
        )

    def record_shift_programme(self, shift_id: str, key: str, now: float) -> None:
        """Observe the clock's assignment, separately from invitations and actual speech."""
        with self.transaction():
            last = self.db.execute(
                """SELECT programme_key, through_start_seq FROM shift_airtime
                   WHERE shift_id=? ORDER BY seq DESC LIMIT 1""", (shift_id,),
            ).fetchone()
            if last and last["programme_key"] == key and last["through_start_seq"] is None:
                return
            observation = self.db.execute(
                """INSERT INTO shift_airtime(shift_id,channel,observed_at,programme_key,after_start_seq)
                   SELECT id,channel,?,?,(SELECT COALESCE(MAX(start_seq),0) FROM segments WHERE start_seq>0)
                   FROM shifts WHERE id=? AND status='on_air' AND slot_start<=? AND slot_end>?""",
                (now, key, shift_id, now, now),
            )
            if observation.rowcount:
                self._close_host_lines(self.get_shift_by_id(shift_id)["channel"], entering=key)

    def get_shift(self, channel: str, slot_start: int) -> dict | None:
        cid = slug(channel, "channel")
        row = self.db.execute(
            "SELECT * FROM shifts WHERE channel = ? AND slot_start = ?",
            (cid, int(slot_start)),
        ).fetchone()
        return self._row_to_shift(row)

    def get_shift_by_id(self, shift_id: str) -> dict | None:
        if not isinstance(shift_id, str):
            return None
        row = self.db.execute("SELECT * FROM shifts WHERE id = ?", (shift_id,)).fetchone()
        return self._row_to_shift(row)

    def shift_released(self, row: dict, host: str) -> bool:
        """A pending or declined replacement does not undo the original release."""
        if row["status"] == ShiftStatus.RELEASED and row["host"] == host:
            return True
        if row["status"] not in (ShiftStatus.INVITED, ShiftStatus.DECLINED, ShiftStatus.RELEASED):
            return False
        # A later assignment of this presenter or a replaced programme clears
        # the old release. Invitations alone do not change the assignment.
        prior = self.db.execute(
            """SELECT status FROM shift_history
               WHERE channel = ? AND slot_start = ?
                 AND (status = ? OR (slot_end = ? AND show_title = ? AND host = ?
                                      AND status IN (?, ?, ?)))
               ORDER BY seq DESC LIMIT 1""",
            (row["channel"], row["slot_start"], ShiftStatus.SUPERSEDED.value,
             row["slot_end"], row["show_title"], host, ShiftStatus.RELEASED.value,
             ShiftStatus.COMMITTED.value, ShiftStatus.ON_AIR.value),
        ).fetchone()
        return prior is not None and prior["status"] == ShiftStatus.RELEASED

    def outstanding_shifts(self, now: float) -> list[dict]:
        rows = self.db.execute(
            "SELECT * FROM shifts WHERE slot_end > ? AND status IN (?, ?, ?)",
            (now, ShiftStatus.COMMITTED.value, ShiftStatus.ON_AIR.value, ShiftStatus.INVITED.value),
        )
        return [dict(row) for row in rows]

    def active_shift_for_host(self, host: str, now: float) -> dict | None:
        clean_host = handle(host)
        row = self.db.execute(
            """
            SELECT * FROM shifts
            WHERE host = ? AND status IN (?, ?) AND slot_start <= ? AND slot_end > ?
            ORDER BY slot_start DESC LIMIT 1
            """,
            (clean_host, ShiftStatus.COMMITTED.value, ShiftStatus.ON_AIR.value, now, now),
        ).fetchone()
        return self._row_to_shift(row)

    def active_shift_hosts(self, now: float, *, exclude_channel: str | None = None) -> set[str]:
        if exclude_channel is not None:
            cid = slug(exclude_channel, "channel")
            rows = self.db.execute(
                """
                SELECT DISTINCT host FROM shifts
                WHERE channel != ? AND status IN (?, ?) AND slot_start <= ? AND slot_end > ?
                """,
                (cid, ShiftStatus.COMMITTED.value, ShiftStatus.ON_AIR.value, now, now),
            ).fetchall()
        else:
            rows = self.db.execute(
                """
                SELECT DISTINCT host FROM shifts
                WHERE status IN (?, ?) AND slot_start <= ? AND slot_end > ?
                """,
                (ShiftStatus.COMMITTED.value, ShiftStatus.ON_AIR.value, now, now),
            ).fetchall()
        return {str(r["host"]) for r in rows if r["host"]}

    def list_shifts(
        self,
        *,
        channel: str | None = None,
        host: str | None = None,
        since: float | None = None,
        until: float | None = None,
        limit: int = 40,
    ) -> list[dict]:
        clauses: list[str] = []
        params: list = []
        if channel is not None:
            clauses.append("channel = ?")
            params.append(slug(channel, "channel"))
        if host is not None:
            clauses.append("host = ?")
            params.append(handle(host))
        if since is not None:
            clauses.append("slot_end > ?")
            params.append(float(since))
        if until is not None:
            clauses.append("slot_start < ?")
            params.append(float(until))
        where = f"WHERE {' AND '.join(clauses)}" if clauses else ""
        lim = max(1, min(int(limit), 100))
        rows = self.db.execute(
            f"SELECT * FROM shifts {where} ORDER BY slot_start ASC LIMIT ?",
            (*params, lim),
        ).fetchall()
        return [dict(r) for r in rows]

    def transition_shift(
        self,
        shift_id: str,
        status: ShiftStatus,
        *,
        expected_host: str | None = None,
        note: str | None = None,
        now: float | None = None,
    ) -> dict:
        ts = time.time() if now is None else now
        clean_note = plain(note, 200) if note else None
        with self.transaction():
            row = self.db.execute("SELECT * FROM shifts WHERE id = ?", (shift_id,)).fetchone()
            if row is None:
                raise ValueError("Shift not found")
            if expected_host is not None and row["host"] != expected_host:
                raise ValueError(f"Shift is assigned to '{row['host']}', not '{expected_host}'")
            if status in (ShiftStatus.COMMITTED, ShiftStatus.ON_AIR):
                conflict = self.db.execute(
                    """
                    SELECT id, channel FROM shifts
                    WHERE host = ? AND channel != ? AND id != ?
                      AND status IN (?, ?)
                      AND slot_start < ? AND slot_end > ?
                    LIMIT 1
                    """,
                    (
                        row["host"], row["channel"], shift_id,
                        ShiftStatus.COMMITTED.value, ShiftStatus.ON_AIR.value,
                        row["slot_end"], row["slot_start"],
                    ),
                ).fetchone()
                if conflict is not None:
                    raise ValueError(
                        f"Host '{row['host']}' already has an overlapping shift commitment on channel '{conflict['channel']}'"
                    )
            if (row["status"] == ShiftStatus.ON_AIR and status in (ShiftStatus.RELEASED, ShiftStatus.SUPERSEDED)
                    and self.shift_programme(shift_id) is not None):
                self.record_channel_closure(row["channel"], ts)
            self.db.execute(
                """
                UPDATE shifts
                SET status = ?, note = COALESCE(?, note), updated_at = ?
                WHERE id = ?
                """,
                (status.value, clean_note, ts, shift_id),
            )
            self._observe_shift_change(row, status, ts)
            updated = self.db.execute("SELECT * FROM shifts WHERE id = ?", (shift_id,)).fetchone()
        return dict(updated)

    def complete_expired_shifts(self, channel: str, now: float) -> int:
        cid = slug(channel, "channel")
        with self.transaction():
            cur = self.db.execute(
                """
                UPDATE shifts SET status = ?, updated_at = ?
                WHERE channel = ? AND status IN (?, ?) AND slot_end <= ?
                """,
                (ShiftStatus.COMPLETED.value, now, cid, ShiftStatus.COMMITTED.value, ShiftStatus.ON_AIR.value, now),
            )
            if cur.rowcount:
                ended = self.db.execute(
                    """SELECT id FROM shifts WHERE channel=? AND status='completed'
                       AND slot_end<=? AND updated_at=?""", (cid, now, now),
                )
                for row in ended:
                    self._end_shift_lines(row["id"])
            return cur.rowcount

    def ended_programmes(self, channel: str, at: float) -> list[dict]:
        """The shifts completed at this instant that the clock had on the air."""
        rows = self.db.execute(
            """SELECT * FROM shifts WHERE channel=? AND status='completed' AND updated_at=?
                 AND EXISTS (SELECT 1 FROM shift_airtime a WHERE a.shift_id=shifts.id)
               ORDER BY slot_start""", (slug(channel, "channel"), at),
        )
        return [dict(row) for row in rows]

    def record_shift_break(self, channel: str, slot_start: int, now: float, *, segment_id: str) -> None:
        cid = slug(channel, "channel")
        with self.transaction():
            # The booking can be replaced later. Capture who actually read the bulletin now.
            self.db.execute(
                """INSERT INTO newsroom_host_reads(segment_id,shift_id)
                   SELECT s.id,h.id FROM segments s JOIN shifts h ON h.channel=s.channel AND h.host=s.speaker
                   WHERE s.id=? AND s.channel=? AND h.slot_start=? AND h.status IN ('committed','on_air')
                     AND s.started_at=? AND s.status='playing'
                     AND EXISTS (SELECT 1 FROM newsroom_items n WHERE n.aired_segment_id=s.id AND n.status='aired')""",
                (segment_id, cid, int(slot_start), now),
            )
            self.db.execute(
                """
                UPDATE shifts
                SET breaks_delivered = breaks_delivered + 1,
                    last_checkin_at = ?,
                    status = CASE WHEN status = ? THEN ? ELSE status END,
                    updated_at = ?
                WHERE channel = ? AND slot_start = ?
                """,
                (now, ShiftStatus.COMMITTED.value, ShiftStatus.ON_AIR.value, now, cid, int(slot_start)),
            )

    def finished_host_line(self, shift: dict, programme_key: str | None, *, since: float, now: float) -> bool:
        # The check-in records the first sample. A line that runs into the
        # closing window counts, but a song or an old submission does not.
        return self.db.execute(
            """SELECT 1 FROM segments s
                WHERE s.channel=? AND s.speaker=? AND s.programme_key=?
                  AND s.started_at=? AND s.started_at>=? AND s.status='finished'
                  AND s.ends_at>s.started_at AND s.ends_at>? AND s.ends_at<=?
                  AND s.kind='voice' AND s.is_panel=0 AND NULLIF(s.audio_file,'') IS NOT NULL
                  AND NOT EXISTS (SELECT 1 FROM panel_asks a WHERE a.ask_segment_id=s.id)
                  AND (NOT EXISTS (SELECT 1 FROM newsroom_items n WHERE n.aired_segment_id=s.id)
                       OR EXISTS (SELECT 1 FROM newsroom_host_reads r
                                  WHERE r.segment_id=s.id AND r.shift_id=?))
                LIMIT 1""",
            (shift["channel"], shift["host"], programme_key, shift["last_checkin_at"],
             max(shift["created_at"], shift["slot_start"]), since, now, shift["id"]),
        ).fetchone() is not None

    def record_shift_miss(self, channel: str, slot_start: int, now: float, *, after_notice: bool = False) -> None:
        cid = slug(channel, "channel")
        with self.transaction():
            # Restarting the clock cannot make a second gap after the same start.
            last = self._last_start(cid) if after_notice else None
            if last and self.get_meta(f"notice_miss:{cid}") == last["id"]:
                return
            changed = self.db.execute(
                """
                UPDATE shifts
                SET missed_breaks = missed_breaks + 1, updated_at = ?
                WHERE channel = ? AND slot_start = ? AND status IN (?, ?)
                """,
                (now, cid, int(slot_start), ShiftStatus.COMMITTED.value, ShiftStatus.ON_AIR.value),
            )
            if last and changed.rowcount:
                self.set_meta(f"notice_miss:{cid}", last["id"])

    def panel_turns(self, channel: str, start: int, end: int, *, airtime_key: str | None = None,
                    previous_line: tuple[float, str] | None = None, after_programme: float | None = None,
                    start_range: tuple[int, int] | None = None) -> sqlite3.Cursor:
        """Use the same question, consent and airtime checks in handovers and closed reports."""
        after, previous_id = previous_line if previous_line is not None else (start, None)
        params = {"channel": slug(channel, "channel"), "start": start, "end": end, "key": airtime_key,
                  "after": after, "previous_id": previous_id, "first": start, "last_other": after_programme}
        params["floor"], params["ceiling"] = start_range or (None, None)
        if airtime_key:
            # Bound the question scan by the earliest relevant response or
            # decision from a continuous programme straddling the cut.
            prior = self.db.execute(
                """SELECT min(q.started_at) FROM segments q
                   JOIN (
                       SELECT a.ask_segment_id FROM segments r
                         JOIN panel_asks a ON a.reply_segment_id=r.id
                         WHERE r.channel=:channel AND r.started_at>=:start AND r.started_at<:end
                           AND r.programme_key=:key
                       UNION ALL
                       SELECT ask_segment_id FROM panel_asks
                         WHERE channel=:channel AND updated_at>=:after AND updated_at<:end
                           AND state IN ('declined','expired')
                   ) earlier ON q.id=earlier.ask_segment_id
                   WHERE q.programme_key=:key AND q.started_at<:start
                     AND (:ceiling IS NULL OR q.start_seq<=:ceiling)
                     AND (:last_other IS NULL OR q.started_at>:last_other)""", params,
            ).fetchone()[0]
            if prior is not None:
                params["first"] = prior
        return self.db.execute(
            """
            SELECT a.id, a.ask_segment_id, a.thread_id, a.turn_index, a.host, a.guest, a.state, a.updated_at AS decision_at,
                   q.text AS question, q.status AS question_status, q.started_at AS asked_at, q.ends_at,
                   q.rowid AS question_order, q.start_seq AS question_seq, r.start_seq AS reply_seq,
                   r.text AS answer, r.status AS reply_status, r.started_at AS replied_at, r.ends_at AS reply_ended_at
            FROM panel_asks a
            JOIN segments q ON q.id = a.ask_segment_id AND q.channel = a.channel
                AND q.kind = 'voice' AND q.is_panel = 0 AND q.speaker = a.host AND q.thread_id = a.thread_id
                AND NULLIF(TRIM(q.audio_file), '') IS NOT NULL AND q.text IS NOT NULL
            LEFT JOIN segments r ON r.id = a.reply_segment_id AND a.state = 'answered'
                AND r.channel = a.channel AND r.thread_id = a.thread_id
                AND (:key IS NULL OR r.programme_key = :key)
                AND r.kind = 'voice' AND r.is_panel = 1 AND r.speaker = a.guest
                AND NULLIF(TRIM(r.audio_file), '') IS NOT NULL AND r.text IS NOT NULL
                AND (
                    (r.status = 'queued' AND r.started_at IS NULL
                        AND r.created_at >= :start AND r.created_at < :end)
                    OR (r.status IN ('playing', 'finished', 'skipped')
                        AND (r.start_seq,r.started_at) >= (q.start_seq,q.started_at) AND r.started_at < :end
                        AND (:ceiling IS NULL OR r.start_seq<=:ceiling)
                        AND (:floor IS NULL OR r.started_at<:start OR r.start_seq>:floor))
                )
            WHERE q.channel = :channel AND q.status IN ('playing', 'finished', 'skipped')
                AND (:ceiling IS NULL OR q.start_seq<=:ceiling)
                AND (:floor IS NULL OR q.started_at<:start OR q.start_seq>:floor)
                AND (:key IS NULL OR q.programme_key = :key)
                AND q.started_at >= :first AND q.started_at < :end
                AND (:last_other IS NULL OR q.started_at>:last_other)
                AND (:key IS NULL OR NOT EXISTS (SELECT 1 FROM channel_closures c
                     WHERE c.channel=q.channel AND c.closed_at=q.started_at AND c.segment_id=q.id))
                AND (q.started_at >= :start OR (:key IS NOT NULL AND (
                    r.started_at >= :start OR (a.state IN ('declined','expired') AND a.updated_at < :end
                      AND (a.updated_at >= :start OR a.updated_at > :after
                           OR (a.updated_at = :after AND a.ask_segment_id = :previous_id))))))
            ORDER BY r.start_seq DESC, r.started_at DESC, a.turn_index DESC
            """,
            params,
        )

    def panel_thread_since_close(self, channel: str, thread: str, now: float) -> bool:
        """Use the opening question so a later reply cannot revive a closed thread."""
        # The first invitation may still be in preparation. Do not require airtime.
        return self.db.execute(
            f"""SELECT 1 FROM panel_asks a {self._PANEL_QUESTION_JOIN}
                WHERE a.channel=? AND a.id=(SELECT id FROM panel_asks WHERE thread_id=? ORDER BY turn_index LIMIT 1)
                  AND q.rowid>?
                  AND NOT EXISTS (
                      SELECT 1 FROM channel_closures c JOIN segments last ON last.id=c.segment_id
                      WHERE c.channel=a.channel AND c.closed_at<=? AND last.rowid>=q.rowid)""",
            (channel, thread, int(self.get_meta(f"panel_closed_through:{channel}", "0")), now),
        ).fetchone() is not None

    def panel_recap(self, channel: str, start: int, end: int, *, airtime_key: str | None = None,
                    closed_through: int = 0) -> dict | None:
        """Summarize the channel's aired exchanges, even after many intervening spots."""
        rows = self.panel_turns(channel, start, end, airtime_key=airtime_key)
        questions = queued = started = expired = declined = 0
        interrupted_questions = interrupted_answers = 0
        exchange = None
        for row in rows:
            questions += 1
            interrupted_questions += row["question_status"] == SegmentStatus.SKIPPED
            queued += row["reply_status"] == SegmentStatus.QUEUED
            expired += row["state"] == AskState.EXPIRED
            declined += row["state"] == AskState.DECLINED
            if row["replied_at"] is None:
                continue
            started += 1
            if row["reply_status"] == SegmentStatus.SKIPPED:
                interrupted_answers += 1
                continue
            if row["question_status"] == SegmentStatus.SKIPPED:
                continue
            # Count all turns, but a clock correction must not let an older
            # thread hide a new exchange from the reopened programme.
            if exchange is None and row["question_order"] > closed_through:
                exchange = {
                    "ask_id": row["id"], "thread_id": row["thread_id"], "turn_index": row["turn_index"],
                    "host": row["host"], "guest": row["guest"],
                    "question": row["question"], "asked_at": row["asked_at"],
                    "answer": row["answer"], "replied_at": row["replied_at"],
                    "answer_playing": row["reply_status"] == SegmentStatus.PLAYING,
                    "gap_seconds": (
                        max(0.0, row["replied_at"] - row["ends_at"]) if row["ends_at"] is not None else None
                    ),
                }
        if not questions:
            return None
        return {
            "slot_start": start, "slot_end": end, "questions_started": questions,
            "questions_interrupted": interrupted_questions, "answers_interrupted": interrupted_answers,
            "answers_queued": queued, "answers_started": started, "expired": expired,
            "declined": declined, "last_exchange": exchange,
        }

    def previous_show_handover(self, channel: str, before_ts: float, *, since: float = -math.inf) -> dict | None:
        """Use the same airtime window for the voice, track and station excerpt."""
        cid = slug(channel, "channel")
        # A programme boundary can mark a partly played recording finished.
        # A skip or failure also keeps the last start. Filtering by outcome
        # would replace the interrupted speaker with an earlier goodbye.
        voice_row = self.db.execute(
            """
            SELECT speaker, speaker_name,
                   CASE WHEN status = ?3 AND duration > 0 AND ends_at >= started_at + duration
                             AND ends_at <= ?4 THEN substr(text, -240) END AS closing_words
            FROM segments
            WHERE channel = ?1 AND kind = ?2 AND started_at >= ?5 AND started_at < ?4
              AND is_panel = 0 AND audio_file IS NOT NULL AND speaker != 'station'
              AND (NOT EXISTS (SELECT 1 FROM newsroom_items n WHERE n.aired_segment_id=segments.id)
                   OR EXISTS (SELECT 1 FROM newsroom_host_reads r WHERE r.segment_id=segments.id))
            ORDER BY started_at DESC, status, created_at, id LIMIT 1
            """,
            (cid, SegmentKind.VOICE.value, SegmentStatus.FINISHED.value, before_ts, since),
        ).fetchone()
        last_track = self._last_song(cid, since, before_ts)
        if voice_row is None and last_track is None:
            return None
        return {
            "previous_host": voice_row["speaker"] if voice_row else None,
            "previous_host_name": voice_row["speaker_name"] if voice_row else None,
            "closing_words": voice_row["closing_words"] if voice_row else None,
            "last_track": last_track,
        }

    def _last_song(self, cid: str, since: float, before: float, *, reading: bool = False) -> str | None:
        """The title of the last song that started in [since, before): a track or a station excerpt."""
        # Station tracks and excerpts in a reading block are inserted as they
        # start. Their order survives clock corrections. A presenter may queue
        # a song early, so retain the historical order for hosted slots.
        order = "seq DESC" if reading else "aired DESC, status, created_at, id"
        row = self.db.execute(
            f"""
            WITH tracks AS (
                SELECT title, started_at AS aired, status, created_at, id, rowid AS seq FROM segments
                WHERE channel = ?1 AND kind = ?2 AND started_at >= ?6 AND started_at < ?5
                  AND ((?7 AND started_at < ends_at) OR (NOT ?7 AND status IN (?3, ?4)))
                ORDER BY {order} LIMIT 1
            ), originals AS (
                SELECT s.title, i.music_at AS aired, s.status, s.created_at, s.id, s.rowid AS seq
                FROM interludes AS i CROSS JOIN segments AS s ON s.id=i.segment_id
                WHERE s.channel=?1 AND i.music_at >= ?6 AND i.music_at < ?5
                  AND s.started_at IS NOT NULL AND i.music_at < s.ends_at
                ORDER BY {order} LIMIT 1
            )
            SELECT * FROM tracks UNION ALL SELECT * FROM originals
            ORDER BY {order} LIMIT 1
            """,
            (cid, SegmentKind.TRACK.value, SegmentStatus.FINISHED.value, SegmentStatus.PLAYING.value,
             before, since, reading),
        ).fetchone()
        return row["title"] if row else None

    def reading_handover(self, channel: str, since: float, before: float) -> dict | None:
        """The book and song a reading slot ended with, shaped like `previous_show_handover`.

        No presenter speaks in a reading slot, so the handover names none.
        """
        cid = slug(channel, "channel")
        # The slot's pieces are found by airtime; reading plays are numbered in
        # airing order, so the latest one is the book the slot ended on.
        book = self.db.execute(
            """
            SELECT s.title FROM segments AS s CROSS JOIN reading_plays AS r ON r.segment_id = s.id
            WHERE s.channel = ? AND s.kind = ? AND s.started_at >= ? AND s.started_at < ? AND r.role = ?
            ORDER BY r.rowid DESC LIMIT 1
            """,
            (cid, SegmentKind.SPOT.value, since, before, ReadingRole.BODY.value),
        ).fetchone()
        last_track = self._last_song(cid, since, before, reading=True)
        if book is None and last_track is None:
            return None
        return {
            "previous_host": None, "previous_host_name": None, "closing_words": None,
            "last_reading": book["title"] if book else None,
            "last_track": last_track,
        }

    # ---- Standby 1-Song Relief Failover ----

    def create_standby_offer(
        self,
        *,
        channel: str,
        slot_start: int,
        primary_host: str,
        relief_host: str,
        expires_at: float,
        programme_key: str | None = None,
        now: float | None = None,
    ) -> dict:
        cid = slug(channel, "channel")
        p_host = handle(primary_host)
        r_host = handle(relief_host)
        ts = time.time() if now is None else now
        offer_id = identity("radio-standby-v1", cid, int(slot_start), p_host, r_host, ts, os.urandom(8).hex())
        with self.transaction():
            self.db.execute(
                """
                INSERT INTO standby_offers(
                    id, channel, slot_start, primary_host, relief_host, state,
                    created_at, expires_at, updated_at, programme_key
                ) VALUES(?, ?, ?, ?, ?, ?, ?, ?, ?, ?)
                """,
                (offer_id, cid, int(slot_start), p_host, r_host, StandbyState.OPEN.value, ts, float(expires_at), ts,
                 programme_key),
            )
        return self.get_standby_offer(offer_id)

    def get_standby_offer(self, offer_id: str) -> dict | None:
        if not isinstance(offer_id, str):
            return None
        row = self.db.execute("SELECT * FROM standby_offers WHERE id = ?", (offer_id,)).fetchone()
        return dict(row) if row is not None else None

    def open_standby_offers(
        self,
        *,
        channel: str | None = None,
        relief_host: str | None = None,
        active_at: float | None = None,
        limit: int = 20,
    ) -> list[dict]:
        clauses = ["state = 'open'"]
        params: list = []
        if channel is not None:
            clauses.append("channel = ?")
            params.append(slug(channel, "channel"))
        if relief_host is not None:
            clauses.append("relief_host = ?")
            params.append(handle(relief_host))
        if active_at is not None:
            clauses.append("expires_at > ?")
            params.append(float(active_at))
        params.append(max(1, min(int(limit), 50)))
        rows = self.db.execute(
            "SELECT * FROM standby_offers INDEXED BY idx_standby_open "
            f"WHERE {' AND '.join(clauses)} ORDER BY created_at ASC LIMIT ?",
            params,
        ).fetchall()
        return [dict(r) for r in rows]

    def resolve_standby_offer(
        self,
        offer_id: str,
        state: StandbyState,
        *,
        accepted_segment_id: str | None = None,
        decline_reason: str | None = None,
        now: float | None = None,
    ) -> bool:
        ts = time.time() if now is None else now
        with self.transaction():
            cur = self.db.execute(
                """
                UPDATE standby_offers
                SET state = ?,
                    accepted_segment_id = COALESCE(?, accepted_segment_id),
                    decline_reason = COALESCE(?, decline_reason),
                    updated_at = ?
                WHERE id = ? AND state = ?
                """,
                (state.value, accepted_segment_id, decline_reason, ts, offer_id, StandbyState.OPEN.value),
            )
            return cur.rowcount == 1

    def expire_stale_standby_offers(self, channel_id: str, now: float) -> list[dict]:
        cid = slug(channel_id, "channel")
        with self.transaction():
            rows = self.db.execute(
                """
                SELECT * FROM standby_offers
                WHERE channel = ? AND state = ? AND expires_at <= ?
                ORDER BY created_at ASC
                """,
                (cid, StandbyState.OPEN.value, float(now)),
            ).fetchall()
            if not rows:
                return []
            ids = [r["id"] for r in rows]
            placeholders = ",".join("?" for _ in ids)
            self.db.execute(
                f"UPDATE standby_offers SET state = ?, decline_reason = ?, updated_at = ? "
                f"WHERE id IN ({placeholders}) AND state = ?",
                (StandbyState.EXPIRED.value, "timeout", now, *ids, StandbyState.OPEN.value),
            )
        return [{**dict(r), "state": StandbyState.EXPIRED.value, "decline_reason": "timeout", "updated_at": now} for r in rows]

    def retire_host_calls(self, channel: str, host: str, now: float) -> None:
        """A submitted script supersedes only this host's unsent calls for help."""
        with self.transaction():
            self.db.execute(
                """UPDATE standby_offers SET state = ?, decline_reason = 'primary_returned', updated_at = ?
                   WHERE channel = ? AND primary_host = ? AND state = ?""",
                (StandbyState.CANCELLED.value, now, channel, host, StandbyState.OPEN.value),
            )
            self.db.execute(
                """UPDATE signals SET terminal_error = 'primary_returned'
                   WHERE delivered_at IS NULL AND terminal_error IS NULL
                     AND kind IN (?, ?, ?) AND json_extract(payload_json, '$.channel') = ?
                     AND ((kind = ? AND json_extract(payload_json, '$.primary_host') = ?)
                          OR (json_extract(payload_json, '$.host') = ?
                              AND json_extract(payload_json, '$.reason')
                                  IN ('idle', 'station_fill', 'prepare_script', 'pre_break', 'pre_break_reminder')))""",
                (SignalKind.BREAK_DUE.value, SignalKind.BREAK_REMINDER.value, SignalKind.STANDBY_OFFER.value,
                 channel, SignalKind.STANDBY_OFFER.value, host, host),
            )

    def cancel_open_standby_offers(self, channel_id: str, *, reason: str = "primary_returned", now: float | None = None) -> int:
        cid = slug(channel_id, "channel")
        ts = time.time() if now is None else now
        with self.transaction():
            cur = self.db.execute(
                """
                UPDATE standby_offers SET state = ?, decline_reason = ?, updated_at = ?
                WHERE channel = ? AND state = ?
                """,
                (StandbyState.CANCELLED.value, reason[:160], ts, cid, StandbyState.OPEN.value),
            )
            return cur.rowcount

    def recent_standby_relief_hosts(self, channel_id: str, since: float) -> set[str]:
        cid = slug(channel_id, "channel")
        rows = self.db.execute(
            """
            SELECT DISTINCT relief_host FROM standby_offers
            WHERE channel = ? AND created_at >= ? AND state IN (?, ?, ?)
            """,
            (cid, float(since), StandbyState.OPEN.value, StandbyState.DECLINED.value, StandbyState.EXPIRED.value),
        ).fetchall()
        return {str(r["relief_host"]) for r in rows if r["relief_host"]}

    def standby_result_ready(self, channel: str, host: str, programme: str, *,
                             since: float, boundary: float, reminder_id: str, roster: set[str]) -> bool | None:
        """False once covered, None until the full roster has passed at a clip boundary."""
        rows = self.db.execute(
            """SELECT o.relief_host, o.state, o.updated_at, o.expires_at, reminder.delivered_at
               FROM signals AS reminder
               JOIN standby_offers AS o ON o.channel=? AND o.programme_key=? AND o.primary_host=?
                   AND o.created_at >= ?
               WHERE reminder.id=? AND reminder.delivered_at IS NOT NULL
                   AND reminder.terminal_error IS NULL AND o.state IN (?, ?, ?)""",
            (channel, programme, host, since, reminder_id,
             StandbyState.EXPIRED, StandbyState.DECLINED, StandbyState.ACCEPTED),
        )
        missing = roster.copy()
        changed = False
        for row in rows:
            if row["state"] == StandbyState.ACCEPTED:
                return False
            # Expiry can be recorded much later, including during a restart.
            ended = row["expires_at"] if row["state"] == StandbyState.EXPIRED else row["updated_at"]
            if row["relief_host"] in roster and ended <= boundary:
                missing.discard(row["relief_host"])
                changed |= ended > row["delivered_at"]
        return True if changed and not missing else None

    def expire_all_stale_standby_offers(self, now: float) -> int:
        with self.transaction():
            cur = self.db.execute(
                """
                UPDATE standby_offers INDEXED BY idx_standby_open SET state = ?, decline_reason = ?, updated_at = ?
                WHERE state = 'open' AND expires_at <= ?
                """,
                (StandbyState.EXPIRED.value, "timeout", float(now), float(now)),
            )
            return cur.rowcount

    def active_contributors_elsewhere(self, channel: str, now: float) -> list[dict]:
        """Guests, readers and relief commitments, including the song after its intro."""
        rows = self.db.execute(
            """SELECT s.channel, s.speaker, s.programme_key, s.is_panel,
                      (n.aired_segment_id IS NOT NULL OR v.script_id IS NOT NULL) AS is_news
               FROM segments s
               LEFT JOIN track_intros i ON i.track_segment_id=s.id
               LEFT JOIN standby_offers o ON o.accepted_segment_id=COALESCE(i.intro_segment_id, s.id)
                     AND o.state='accepted' AND o.channel=s.channel AND o.relief_host=s.speaker
               LEFT JOIN newsroom_items n ON n.aired_segment_id=s.id AND n.handled_by=s.speaker
               LEFT JOIN radio_scripts r ON r.voice_segment_id=s.id AND r.state='queued'
               LEFT JOIN radio_script_versions v ON v.script_id=r.script_id AND v.revision=r.revision
                     AND json_type(v.copy_json, '$.newsroom') IS NOT NULL
               WHERE (s.status='queued' OR s.status='playing') AND s.channel <> ?
                 AND (s.status='queued' OR s.ends_at > ?)
                 AND (s.is_panel OR n.aired_segment_id IS NOT NULL OR v.script_id IS NOT NULL
                      OR o.accepted_segment_id IS NOT NULL)""",
            (channel, float(now)),
        )
        return [dict(row) for row in rows]

    def open_standby_relief_hosts(self, now: float | None = None) -> set[str]:
        if now is not None:
            rows = self.db.execute(
                "SELECT DISTINCT relief_host FROM standby_offers INDEXED BY idx_standby_open "
                "WHERE state = 'open' AND expires_at > ?",
                (float(now),),
            ).fetchall()
        else:
            rows = self.db.execute(
                "SELECT DISTINCT relief_host FROM standby_offers INDEXED BY idx_standby_open WHERE state = 'open'",
            ).fetchall()
        return {str(r["relief_host"]) for r in rows if r["relief_host"]}
