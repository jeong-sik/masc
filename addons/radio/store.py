"""SQLite state store for the unified multi-channel Radio Lane Add-on.

Shared station-wide state:
- `tracks`: verified catalog across YouTube, local files, and Spotify
- `dynamic_channels`: operator pop-up channels layered over `station.toml`
- `meta`: station playback mode and runtime preferences

Per-channel state (keyed by `channel`):
- `segments`: broadcast timeline (voice, track, spot) with at most one PLAYING per channel
- `panel_asks`: structured multi-turn Host <-> Panelist turns
- `listener_requests`: listener song requests & messages
- `reactions`: listener mood counters per channel & show slot
- `listener_hours`, `listener_station_samples`, `listener_channel_samples`: hourly listening totals
  and sampled counts, without any tab key

Patchbay outbox:
- `signals`: prioritized, coalesced webhook deliveries with terminal-failure handling
"""

from __future__ import annotations

import json
import logging
import os
import sqlite3
import time
from contextlib import contextmanager
from functools import lru_cache
from pathlib import Path

from listener_tally import ListenerTally
from models import (
    PlaybackMode,
    SegmentKind,
    SegmentStatus,
    SlotFormat,
    StationConfig,
    binding_id,
    directory,
    handle,
    plain,
    slug,
)
from song_rotation import rotation_title
from store_newsroom import (
    NewsroomSignalsStoreMixin,
    latest_by_feed,
)
from store_newsroom import (
    _active_leads as _active_leads,
)
from store_newsroom import (
    _observed_feed as _observed_feed,
)
from store_panel import PanelStoreMixin
from store_readings import ReadingsStoreMixin
from store_schema import (
    DEFAULT_MAX_PENDING_REQUESTS,
    LIVE_CALLS,
    LIVE_ONLY_SIGNALS,
    MAX_SEED_BYTES,
    MAX_SIGNAL_ATTEMPTS,
    SCHEMA,
    UnreadReview,
)
from store_schema import (
    _signal_priority as _signal_priority,
)
from store_segments import SegmentsStoreMixin
from store_shifts import ShiftsStoreMixin
from store_tracks import TracksStoreMixin

LOG = logging.getLogger("radio.store")

__all__ = [
    "DEFAULT_MAX_PENDING_REQUESTS",
    "LIVE_CALLS",
    "LIVE_ONLY_SIGNALS",
    "LOG",
    "MAX_SEED_BYTES",
    "MAX_SIGNAL_ATTEMPTS",
    "RadioStore",
    "SCHEMA",
    "UnreadReview",
    "latest_by_feed",
]


class RadioStore(
    TracksStoreMixin,
    SegmentsStoreMixin,
    ReadingsStoreMixin,
    PanelStoreMixin,
    ShiftsStoreMixin,
    NewsroomSignalsStoreMixin,
):
    def __init__(self, state_dir: Path):
        self.state_dir = directory(state_dir)
        self.audio_dir = directory(self.state_dir / "audio")
        self.db_path = self.state_dir / "radio.sqlite3"
        self._tx_depth = 0
        # Track each host or guest invitation independently, only for the
        # lifetime of the station that observed it.
        self.unread_reviews: dict[str, UnreadReview] = {}
        self.db = sqlite3.connect(str(self.db_path), timeout=10.0, isolation_level=None)
        self.db.row_factory = sqlite3.Row
        # A station checks the same credits on every tick. Keep the cache local to this catalog.
        self.db.create_function("radio_rotation_title", 1, lru_cache(maxsize=1024)(rotation_title), deterministic=True)
        try:
            os.chmod(self.db_path, 0o600)
        except OSError:
            pass
        self.db.executescript(SCHEMA)
        self._migrate_schema()
        self.listeners = ListenerTally(self.db, self.transaction)
        with self.transaction():
            briefs = {row["name"] for row in self.db.execute("PRAGMA table_info(programme_briefs)")}
            if "excerpt_json" not in briefs:
                self.db.execute("ALTER TABLE programme_briefs ADD COLUMN excerpt_json TEXT")
            if "story_after_songs" not in briefs:
                self.db.execute("ALTER TABLE programme_briefs ADD COLUMN story_after_songs INTEGER NOT NULL DEFAULT 0")
            if "music_research_json" not in briefs:
                self.db.execute("ALTER TABLE programme_briefs ADD COLUMN music_research_json TEXT")
            if "research_cancelled" not in briefs:
                self.db.execute("ALTER TABLE programme_briefs ADD COLUMN research_cancelled INTEGER NOT NULL DEFAULT 0")
            slots = {row["name"] for row in self.db.execute("PRAGMA table_info(channel_slots)")}
            if "review_music_breaks" not in slots:
                self.db.execute("ALTER TABLE channel_slots ADD COLUMN review_music_breaks INTEGER NOT NULL DEFAULT 0")
            if "music_editor" not in slots:
                self.db.execute("ALTER TABLE channel_slots ADD COLUMN music_editor TEXT")
            if "review_panel_sources" not in slots:
                self.db.execute("ALTER TABLE channel_slots ADD COLUMN review_panel_sources INTEGER NOT NULL DEFAULT 0")
            holds = {row["name"] for row in self.db.execute("PRAGMA table_info(news_initial_conflicts)")}
            if "sources_json" not in holds:
                self.db.execute("ALTER TABLE news_initial_conflicts ADD COLUMN sources_json TEXT")
            if "withdrawn_at" not in holds:
                self.db.execute("ALTER TABLE news_initial_conflicts ADD COLUMN withdrawn_at REAL")
            versions = {r["name"] for r in self.db.execute("PRAGMA table_info(radio_script_versions)")}
            if "review_ask_id" not in versions:
                self.db.execute("ALTER TABLE radio_script_versions ADD COLUMN review_ask_id TEXT")
            columns = {row["name"] for row in self.db.execute("PRAGMA table_info(panel_asks)")}
            if "callout_guest" not in columns:
                self.db.execute("ALTER TABLE panel_asks ADD COLUMN callout_guest TEXT")
            if "share_for_review" not in columns:
                self.db.execute("ALTER TABLE panel_asks ADD COLUMN share_for_review INTEGER NOT NULL DEFAULT 0")
            if "reply_review_id" not in columns:
                self.db.execute("ALTER TABLE panel_asks ADD COLUMN reply_review_id TEXT")
            # A withdrawn answer must also disappear from its unpublished revisions.
            # Cover every close path, including a clock recovery or a channel shutdown.
            self.db.execute("""
                CREATE TRIGGER IF NOT EXISTS close_reply_review AFTER UPDATE OF state ON panel_asks
                WHEN NEW.reply_review_id IS NOT NULL AND NEW.state IN ('withdrawn','declined','expired')
                BEGIN
                    UPDATE radio_scripts SET state='cancelled', cancellation_reason=NEW.state
                     WHERE script_id=NEW.reply_review_id;
                    UPDATE radio_script_versions SET feedback=NULL, suggestion=NULL,
                        copy_json=json_remove(copy_json,'$.text','$.panel_reply.backchannel')
                     WHERE script_id=NEW.reply_review_id;
                    UPDATE signals SET delivered_at=NEW.updated_at, receipt_id='superseded'
                     WHERE coalesce_key='script:'||NEW.reply_review_id
                       AND delivered_at IS NULL AND terminal_error IS NULL;
                END""")
            play_columns = {r["name"] for r in self.db.execute("PRAGMA table_info(station_plays)")}
            if "original_sha256" not in play_columns:
                self.db.execute("ALTER TABLE station_plays ADD COLUMN original_sha256 TEXT")
            if "broadcast_sha256" not in play_columns:
                self.db.execute("ALTER TABLE station_plays ADD COLUMN broadcast_sha256 TEXT")
            if "purpose" not in play_columns:
                self.db.execute("ALTER TABLE station_plays ADD COLUMN purpose TEXT NOT NULL DEFAULT 'transition'")
            segment_columns = {c["name"] for c in self.db.execute("PRAGMA table_info(segments)")}
            # Order actual starts. A reply can overtake a queued host line,
            # and the wall clock can go backwards. Zero keeps legacy clock order.
            if "start_seq" not in segment_columns:
                self.db.execute("ALTER TABLE segments ADD COLUMN start_seq INTEGER NOT NULL DEFAULT 0")
                # The prior release kept the last three starts, newest first.
                # Preserve only that evidence. Earlier rows keep clock order.
                tails = self.db.execute(
                    """SELECT m.key, j.value FROM meta m,
                           json_each(CASE WHEN json_valid(m.value) THEN m.value ELSE '[]' END) j
                       WHERE m.key GLOB 'playout_tail:*' AND j.type='text' AND j.key BETWEEN 0 AND 2
                       ORDER BY m.key, j.key DESC"""
                )
                self.db.executemany(
                    """UPDATE segments SET start_seq=? WHERE id=? AND ?='playout_tail:'||channel
                       AND started_at IS NOT NULL""",
                    ((seq, row["value"], row["key"]) for seq, row in enumerate(tails, 1)),
                )
            self.db.execute(
                "CREATE UNIQUE INDEX IF NOT EXISTS idx_segments_start_seq ON segments(start_seq) "
                "WHERE start_seq>0"
            )
            self.db.execute(
                """CREATE INDEX IF NOT EXISTS idx_segments_notice ON segments(channel, audio_file, start_seq, started_at)
                   WHERE kind='spot' AND started_at IS NOT NULL"""
            )
            if "standby_fill" not in segment_columns:
                # No evidence identifies Auto DJ on older rows. A station
                # credit alone can also belong to a deliberate insertion.
                self.db.execute("ALTER TABLE segments ADD COLUMN standby_fill INTEGER NOT NULL DEFAULT 0")
            if "station_fill" not in segment_columns:
                self.db.execute("ALTER TABLE segments ADD COLUMN station_fill INTEGER NOT NULL DEFAULT 0")
                # Older releases only recorded the reel. Do not infer automatic
                # playout from a station name, voice filename or spot title.
                self.db.execute(
                    """UPDATE segments SET station_fill = 1
                       WHERE kind = 'spot' AND speaker = 'station' AND started_at IS NOT NULL
                         AND id IN (SELECT segment_id FROM station_plays WHERE slot IS NULL)"""
                )
            self.db.execute(
                """CREATE INDEX IF NOT EXISTS idx_segments_decision ON segments(channel)
                   WHERE station_fill = 0 OR status NOT IN ('playing', 'finished')"""
            )
            if "programme_key" not in segment_columns:
                # Workers without programme ownership signed only the kind.
                # A crash after the receiver stored a webhook may leave zero
                # recorded attempts. Retry the identical body with the same ID.
                self.db.execute(
                    """UPDATE signals SET payload_json=json_set(payload_json, '$.kind_only', 1)
                       WHERE delivered_at IS NULL AND terminal_error IS NULL AND json_valid(payload_json)"""
                )
                self.db.execute("ALTER TABLE segments ADD COLUMN programme_key TEXT")
            if "programme_key" not in {c["name"] for c in self.db.execute("PRAGMA table_info(standby_offers)")}:
                self.db.execute("ALTER TABLE standby_offers ADD COLUMN programme_key TEXT")
                # Old open offers cannot prove which occurrence issued them.
                self.db.execute(
                    "UPDATE standby_offers SET state='cancelled', decline_reason='programme_unknown' "
                    "WHERE state='open'"
                )
                # Older workers recorded only the accepted voice. Restore the
                # immediately following song only for an unambiguous pair.
                self.db.execute(
                    """INSERT OR IGNORE INTO track_intros(track_segment_id,intro_segment_id)
                       SELECT t.id, v.id FROM standby_offers o
                       JOIN segments v ON v.id=o.accepted_segment_id AND v.channel=o.channel
                       JOIN segments t ON t.rowid=v.rowid+1 AND t.channel=v.channel
                       WHERE o.state='accepted' AND v.kind='voice' AND t.kind='track'
                         AND v.speaker=o.relief_host AND t.speaker=v.speaker
                         AND t.programme_key=v.programme_key AND t.created_at IN (v.created_at, v.created_at+0.001)
                         AND t.status IN ('playing','queued')"""
                )
            airtime = {c["name"] for c in self.db.execute("PRAGMA table_info(shift_airtime)")}
            if "after_start_seq" not in airtime:
                self.db.execute("ALTER TABLE shift_airtime ADD COLUMN after_start_seq INTEGER")
            if "through_start_seq" not in airtime:
                self.db.execute("ALTER TABLE shift_airtime ADD COLUMN through_start_seq INTEGER")
            shift_columns = {c["name"] for c in self.db.execute("PRAGMA table_info(shifts)")}
            if "roster_managed" not in shift_columns:
                # Legacy notes are free text. Preserve existing assignments as
                # explicit until they expire, even when their note says "scheduled".
                self.db.execute("ALTER TABLE shifts ADD COLUMN roster_managed INTEGER NOT NULL DEFAULT 0")
            if "programme_booking_id" not in shift_columns:
                # Keep the exact key used by existing broadcasts. A roster
                # programme starts without a booking, even if confirmed later.
                self.db.execute("ALTER TABLE shifts ADD COLUMN programme_booking_id TEXT")
                self.db.execute("UPDATE shifts SET programme_booking_id = id WHERE roster_managed = 0")
            self.db.execute(
                "INSERT OR IGNORE INTO meta(key, value) VALUES('mode', ?)",
                (PlaybackMode.LIVE.value,),
            )

        self._close_callbacks: list = []
        self._signal_listeners: list = []
        # Keep the observation across temporary reassignment. The value records
        # whether this worker has already warned about the original delivery.
        self._receipt_mismatches: dict[str, bool] = {}
        self.controller_generation = 0
        self._checked_controller = 0
        self._return_outputs: dict[str, str] = {}

    def _migrate_schema(self):
        slots = {r["name"] for r in self.db.execute("PRAGMA table_info(channel_slots)")}
        if "format" not in slots:
            # Every runtime timetable written before readings was a hosted one.
            self.db.execute("ALTER TABLE channel_slots ADD COLUMN format TEXT NOT NULL DEFAULT 'hosted'")
        signals = {r["name"] for r in self.db.execute("PRAGMA table_info(signals)")}
        if "return_binding" not in signals:
            self.db.execute("ALTER TABLE signals ADD COLUMN return_binding TEXT")
        if "live_retry_base" not in signals:
            self.db.execute("ALTER TABLE signals ADD COLUMN live_retry_base INTEGER")
        if "reserved" not in signals:
            # 1: a private panel invitation or story cue known to be unsent.
            # A row written before this column may have reached the transport.
            self.db.execute("ALTER TABLE signals ADD COLUMN reserved INTEGER NOT NULL DEFAULT 0")
        tracks = {r["name"] for r in self.db.execute("PRAGMA table_info(tracks)")}
        if "isrc" not in tracks:
            self.db.execute("ALTER TABLE tracks ADD COLUMN isrc TEXT")
        if "album" not in tracks:
            self.db.execute("ALTER TABLE tracks ADD COLUMN album TEXT NOT NULL DEFAULT ''")
        if "release_year" not in tracks:
            self.db.execute("ALTER TABLE tracks ADD COLUMN release_year INTEGER")
        self.db.execute(
            "CREATE INDEX IF NOT EXISTS idx_tracks_isrc ON tracks(isrc) WHERE isrc IS NOT NULL"
        )

    def configure_returns(self, station: StationConfig, outputs: set[str]):
        """A named return line may be shared by a host and panelist with the same handle."""
        self._return_outputs.clear()
        hosts, panelists = station.all_participants()
        for prefix, names in (("mic", [*hosts, *station.all_standby_hosts()]), ("panel", panelists)):
            for name in names:
                normal = binding_id(prefix, name)
                target = binding_id("return", name)
                if normal in outputs and target in outputs:
                    self._return_outputs[normal] = target

    def has_host_return(self, host: str) -> bool:
        return self._return_outputs.get(binding_id("mic", host)) == binding_id("return", host)

    def register_close(self, callback) -> None:
        self._close_callbacks.append(callback)

    def register_signal_listener(self, callback) -> None:
        if callback not in self._signal_listeners:
            self._signal_listeners.append(callback)

    def unregister_signal_listener(self, callback) -> None:
        try:
            self._signal_listeners.remove(callback)
        except ValueError:
            pass

    def _notify_signal_listeners(self) -> None:
        for cb in list(self._signal_listeners):
            try:
                cb()
            except Exception:
                LOG.warning("Signal listener callback failed", exc_info=True)

    def close(self):
        for cb in reversed(self._close_callbacks):
            try:
                cb()
            except Exception:
                LOG.warning("Store close callback failed", exc_info=True)
        self._close_callbacks.clear()
        self.db.close()

    @contextmanager
    def transaction(self):
        # A channel stop can roll back after a nested cancellation succeeds.
        # Keep observations in step with every savepoint and the outer COMMIT.
        before = self.unread_reviews.copy() if self.unread_reviews else None
        try:
            with self._transaction():
                yield
        except BaseException:
            self.unread_reviews = before or {}
            raise

    @contextmanager
    def _transaction(self):
        """Explicit atomic transaction supporting safe nesting via SAVEPOINT."""
        if self._tx_depth == 0:
            self.db.execute("BEGIN IMMEDIATE")
            self._tx_depth = 1
            try:
                yield
            except BaseException:
                self._tx_depth = 0
                if self.db.in_transaction:
                    self.db.execute("ROLLBACK")
                raise
            else:
                self._tx_depth = 0
                if self.db.in_transaction:
                    try:
                        self.db.execute("COMMIT")
                    except BaseException:
                        if self.db.in_transaction:
                            try:
                                self.db.execute("ROLLBACK")
                            except sqlite3.Error:
                                pass
                        raise
        else:
            sp = f"sp_{self._tx_depth}"
            self.db.execute(f"SAVEPOINT {sp}")
            self._tx_depth += 1
            try:
                yield
            except BaseException:
                self._tx_depth -= 1
                if self.db.in_transaction:
                    self.db.execute(f"ROLLBACK TO SAVEPOINT {sp}")
                    self.db.execute(f"RELEASE SAVEPOINT {sp}")
                raise
            else:
                self._tx_depth -= 1
                if self.db.in_transaction:
                    self.db.execute(f"RELEASE SAVEPOINT {sp}")

    # ---- Meta / Mode ----

    def get_meta(self, key: str, default: str | None = None) -> str | None:
        row = self.db.execute("SELECT value FROM meta WHERE key = ?", (key,)).fetchone()
        return row["value"] if row else default

    def set_meta(self, key: str, value: str):
        with self.transaction():
            self.db.execute(
                "INSERT INTO meta(key, value) VALUES(?, ?) "
                "ON CONFLICT(key) DO UPDATE SET value = excluded.value",
                (key, value),
            )

    def save_mic_wait(self, channel: str, scope: str, segment: str, since: float):
        self.set_meta(f"mic_wait:{channel}", json.dumps([scope, segment, since]))

    def clear_mic_wait(self, channel: str):
        self.db.execute("DELETE FROM meta WHERE key=?", (f"mic_wait:{channel}",))

    def mic_wait(self, channel: str, scope: str, programme: str, now: float) -> float | None:
        """Recover a presenter's clock, never a previous delivery receipt."""
        raw = self.get_meta(f"mic_wait:{channel}")
        if not raw:
            return None
        try:
            owner, segment, since = json.loads(raw)
        except (ValueError, TypeError):
            return None
        if (owner != scope or not isinstance(segment, str)
                or type(since) not in (float, int) or not 0 <= since <= now):
            return None
        # Boot may have completed the last item before the first clock tick.
        # A booked spot or bulletin can cover the same outstanding call.
        anchor = self.get_segment(segment)
        last = self._last_start(channel)
        if (not anchor or not last or anchor["channel"] != channel
                or any(row["programme_key"] != programme or row["started_at"] is None
                       or row["started_at"] > now or row["status"] not in (SegmentStatus.PLAYING, SegmentStatus.FINISHED)
                       for row in (anchor, last))):
            return None
        if last["id"] != segment and last["kind"] != SegmentKind.SPOT and self.segment_role(last["id"]) != "newsroom":
            return None
        return since

    def station_reel_required(self) -> bool:
        if self.get_meta("station_reel_required") == "yes":
            return True
        # Upgrade a station with playout history predating the durable flag.
        return bool(self.db.execute(
            "SELECT 1 FROM segments WHERE speaker='station' AND kind='spot' "
            "AND audio_file GLOB 'station-*.mp3' AND started_at IS NOT NULL LIMIT 1",
        ).fetchone())

    def stopped_at(self, channel: str) -> float | None:
        value = self.get_meta(f"stopped_at:{channel}")
        return None if value is None else float(value)

    def listener_music_choice(self, segment_id: str) -> bool | None:
        """True permits music. False is an explicit original. Missing approval yields None."""
        # A request is already marked played at track start. Its link still protects it.
        row = self.db.execute(
            """SELECT CASE WHEN EXISTS (
                        SELECT 1 FROM station_plays p WHERE p.segment_id=a.id AND p.category='reserve'
                      ) THEN 'true' ELSE (
                        SELECT json_type(v.copy_json,'$.allow_station_music')
                        FROM radio_scripts s JOIN radio_script_versions v USING(script_id, revision)
                        WHERE s.channel=t.channel AND s.track_segment_id=t.id AND s.voice_segment_id=a.id
                          AND s.author=t.speaker AND s.author=a.speaker
                          AND s.state='queued' AND v.decision='approve' AND v.reviewer<>s.author
                          AND json_extract(v.copy_json,'$.recording.id')=t.track_id
                          AND json_extract(v.copy_json,'$.request_id') IS NULL
                      ) END
               FROM segments t JOIN track_intros i ON i.track_segment_id=t.id
               JOIN segments a ON a.id=i.intro_segment_id AND a.channel=t.channel
               WHERE t.id=? AND t.kind='track' AND a.kind='voice'
                 AND NOT EXISTS (SELECT 1 FROM listener_requests WHERE reply_segment_id IN (t.id, a.id))""",
            (segment_id,),
        ).fetchone()
        return {"true": True, "false": False}.get(row[0]) if row else None

    def allows_listener_music(self, segment_id: str) -> bool:
        return self.listener_music_choice(segment_id) is True

    def listener_interval(self, segment_id: str) -> tuple[str, str] | None:
        row = self.db.execute(
            "SELECT original_sha256, digest FROM listener_intervals WHERE segment_id=?", (segment_id,),
        ).fetchone()
        return (row[0], row[1]) if row else None

    def listener_originals_since(self, channel: str, since: float, until: float) -> set[str]:
        # Reserve from delivery through the end of the announcement, including
        # both station days if the first music crosses local midnight.
        return {digest for row in self.db.execute(
            """SELECT l.original_sha256,l.digest FROM listener_intervals l CROSS JOIN segments s ON s.id=l.segment_id
               WHERE l.music_at>=? AND l.issued_at<? AND s.channel=?""", (since, until, channel),
        ) for digest in row}

    def issue_listener_interval(self, segment_id: str, original: str, digest: str,
                                now: float, music_after: float):
        self.db.execute(
            """INSERT INTO listener_intervals(segment_id, original_sha256, digest, issued_at, music_at)
               VALUES (?,?,?,?,?)
               ON CONFLICT(segment_id) DO UPDATE SET music_at=excluded.music_at
                 WHERE listener_intervals.original_sha256=excluded.original_sha256
                   AND listener_intervals.digest=excluded.digest
                   AND listener_intervals.music_at<excluded.music_at""",
            (segment_id, original, digest, now, now + music_after),
        )

    def interval_rotation(self, channel: str) -> int | None:
        """Number of track starts since this channel began rotating listener music."""
        value = self.get_meta(f"interval_rotation:{channel}")
        return int(value) if value is not None else None

    def mode(self) -> PlaybackMode:
        raw = self.get_meta("mode", PlaybackMode.LIVE.value)
        try:
            return PlaybackMode(raw)
        except ValueError:
            return PlaybackMode.LIVE

    def set_mode(self, mode: PlaybackMode, *, now: float | None = None):
        with self.transaction():
            self.set_meta("mode", mode.value)
            if mode != PlaybackMode.LIVE:
                self.unread_reviews.clear()
                self.db.execute("DELETE FROM meta WHERE key GLOB 'mic_wait:*'")
                # A presenter introduction, guest reply or ad cannot resume halfway through.
                ts = time.time() if now is None else now
                self.reconcile_orphaned_playing(ts)
                for item in self.playing_segments():
                    if item["kind"] in (SegmentKind.SPOT, SegmentKind.VOICE):
                        self.finish_segment(item["id"], SegmentStatus.SKIPPED, ts)

    # ---- Dynamic Pop-up Channels ----

    def list_dynamic_channels(self) -> list[dict]:
        rows = self.db.execute(
            "SELECT * FROM dynamic_channels ORDER BY updated_at ASC, id ASC"
        ).fetchall()
        out = []
        for row in rows:
            item = dict(row)
            item["enabled"] = bool(item["enabled"])
            try:
                item["panelists"] = json.loads(item.pop("panelists_json") or "[]")
            except json.JSONDecodeError:
                item["panelists"] = []
            out.append(item)
        return out

    def upsert_dynamic_channel(
        self,
        *,
        channel_id: str,
        name: str,
        frequency: str = "",
        description: str = "",
        host: str | None = None,
        title: str = "",
        start_hour: int = 0,
        end_hour: int = 24,
        concept: str = "",
        topic: str = "",
        sound: str = "",
        panelists: list[str] | None = None,
        enabled: bool = True,
        now: float | None = None,
    ) -> dict:
        cid = slug(channel_id, "channel")
        clean_name = plain(name, 80)
        clean_freq = plain(frequency, 24) if frequency else cid.upper()
        clean_desc = plain(description, 180) if description else ""
        clean_host = handle(host) if host else None
        clean_title = plain(title, 120) if title else ""
        if type(start_hour) is not int or type(end_hour) is not int or not (0 <= start_hour < end_hour <= 24):
            raise ValueError("start_hour and end_hour must satisfy 0 <= start_hour < end_hour <= 24")
        clean_concept = plain(concept, 160) if concept else ""
        clean_topic = plain(topic, 240) if topic else ""
        clean_sound = plain(sound, 120) if sound else ""
        clean_panels = [handle(p) for p in (panelists or [])]
        ts = time.time() if now is None else now
        with self.transaction():
            self.db.execute(
                """
                INSERT INTO dynamic_channels(
                    id, name, frequency, description, host, title, start_hour, end_hour,
                    concept, topic, sound, panelists_json, enabled, updated_at
                ) VALUES(?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?)
                ON CONFLICT(id) DO UPDATE SET
                    name = excluded.name,
                    frequency = excluded.frequency,
                    description = excluded.description,
                    host = excluded.host,
                    title = excluded.title,
                    start_hour = excluded.start_hour,
                    end_hour = excluded.end_hour,
                    concept = excluded.concept,
                    topic = excluded.topic,
                    sound = excluded.sound,
                    panelists_json = excluded.panelists_json,
                    enabled = excluded.enabled,
                    updated_at = excluded.updated_at
                """,
                (
                    cid, clean_name, clean_freq, clean_desc, clean_host, clean_title,
                    start_hour, end_hour, clean_concept, clean_topic, clean_sound,
                    json.dumps(clean_panels, ensure_ascii=False), 1 if enabled else 0, ts,
                ),
            )
        return {
            "id": cid, "name": clean_name, "frequency": clean_freq, "description": clean_desc,
            "host": clean_host, "title": clean_title, "start_hour": start_hour, "end_hour": end_hour,
            "concept": clean_concept, "topic": clean_topic, "sound": clean_sound,
            "panelists": clean_panels, "enabled": enabled, "updated_at": ts,
        }

    def delete_dynamic_channel(self, channel_id: str) -> bool:
        cid = slug(channel_id, "channel")
        with self.transaction():
            self.db.execute("DELETE FROM channel_slots WHERE channel_id = ?", (cid,))
            cur = self.db.execute("DELETE FROM dynamic_channels WHERE id = ?", (cid,))
            return cur.rowcount == 1

    # ---- Per-Channel Dynamic Timetables ----

    def list_channel_slots(self, channel_id: str | None = None) -> dict[str, list[dict]]:
        if channel_id is not None:
            cid = slug(channel_id, "channel")
            rows = self.db.execute(
                "SELECT * FROM channel_slots WHERE channel_id = ? ORDER BY start_hour ASC",
                (cid,),
            ).fetchall()
        else:
            rows = self.db.execute(
                "SELECT * FROM channel_slots ORDER BY channel_id ASC, start_hour ASC"
            ).fetchall()
        grouped: dict[str, list[dict]] = {}
        for row in rows:
            try:
                panels = json.loads(row["panelists_json"] or "[]")
            except json.JSONDecodeError:
                panels = []
            entry: dict = {
                "index": int(row["slot_index"]),
                "start_hour": int(row["start_hour"]),
                "end_hour": int(row["end_hour"]),
                "title": row["title"],
                "panelists": panels,
            }
            if row["host"]:
                entry["host"] = row["host"]
            if row["credit"]:
                entry["credit"] = row["credit"]
            if row["concept"]:
                entry["concept"] = row["concept"]
            if row["topic"]:
                entry["topic"] = row["topic"]
            if row["sound"]:
                entry["sound"] = row["sound"]
            if row["review_music_breaks"]:
                entry["review_music_breaks"] = True
            if row["music_editor"]:
                entry["music_editor"] = row["music_editor"]
            if row["review_panel_sources"]:
                entry["review_panel_sources"] = True
            if row["format"] != SlotFormat.HOSTED.value:
                entry["format"] = row["format"]
            grouped.setdefault(row["channel_id"], []).append(entry)
        return grouped

    def replace_channel_slots(self, channel_id: str, slots: list[dict], now: float | None = None) -> list[dict]:
        cid = slug(channel_id, "channel")
        ts = time.time() if now is None else now
        parsed = StationConfig.parse_show_slots(slots, default_host=None)
        with self.transaction():
            self.db.execute("DELETE FROM channel_slots WHERE channel_id = ?", (cid,))
            for s in parsed:
                self.db.execute(
                    """
                    INSERT INTO channel_slots(
                        channel_id, slot_index, start_hour, end_hour, title, host, credit,
                        concept, topic, sound, panelists_json, review_music_breaks, review_panel_sources, updated_at, format, music_editor
                    ) VALUES(?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?)
                    """,
                    (
                        cid, s.index, s.start_hour, s.end_hour, s.title, s.host, s.credit,
                        s.concept, s.topic, s.sound, json.dumps(list(s.panelists), ensure_ascii=False),
                        int(s.review_music_breaks), int(s.review_panel_sources), ts, s.format.value, s.music_editor,
                    ),
                )
        return self.list_channel_slots(cid).get(cid, [])

    def clear_channel_slots(self, channel_id: str) -> int:
        cid = slug(channel_id, "channel")
        with self.transaction():
            cur = self.db.execute("DELETE FROM channel_slots WHERE channel_id = ?", (cid,))
            return cur.rowcount
