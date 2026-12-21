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

from collections.abc import Callable, Iterable, Iterator, Sequence
from contextlib import closing, contextmanager
from dataclasses import dataclass, replace
from functools import lru_cache
import json
import logging
import math
import os
from itertools import islice
from pathlib import Path
from typing import overload
import sqlite3
import stat
import time

from chapter_break import AiredSegment
from listener_tally import ListenerTally
from protocol import webhook_event_id
from reading_clock import ReadingCue, ReadingEnd, ReadingPlay, ReadingRole
from song_rotation import rotation_title
from models import (
    APPLE_SONG_RE,
    KEY_RE,
    AskState,
    FillSource,
    NewsroomKind,
    NewsroomStatus,
    PlayPurpose,
    PlaybackMode,
    ReactionKind,
    Recording,
    RecordingAccess,
    RequestStatus,
    SegmentKind,
    SegmentStatus,
    ShiftStatus,
    SignalKind,
    SlotFormat,
    StandbyState,
    StationConfig,
    TrackSource,
    apple_song_id,
    binding_id,
    directory,
    handle,
    identity,
    normalize_isrc,
    normalize_text,
    plain,
    read_private_file,
    slug,
    soundcloud_track_url,
    spotify_track_uri,
    token,
    video_id,
)

LOG = logging.getLogger("radio.store")

MAX_SEED_BYTES = 4 * 1024 * 1024
MAX_SIGNAL_ATTEMPTS = 20
DEFAULT_MAX_PENDING_REQUESTS = 200
LIVE_CALLS = (
    SignalKind.BREAK_DUE, SignalKind.BREAK_REMINDER, SignalKind.STANDBY_OFFER,
    SignalKind.SHIFT_PREPARE, SignalKind.SHIFT_START, SignalKind.SHIFT_CLOSING,
    SignalKind.PANEL_ASK, SignalKind.PANEL_REPLY,
)
LIVE_ONLY_SIGNALS = (
    *LIVE_CALLS, SignalKind.SCRIPT_REVIEW, SignalKind.LISTENER_REQUEST, SignalKind.NEWSROOM_BRIEF,
)

SCHEMA = """
PRAGMA journal_mode = WAL;
PRAGMA synchronous = NORMAL;
PRAGMA foreign_keys = ON;
PRAGMA busy_timeout = 5000;

CREATE TABLE IF NOT EXISTS meta (
    key TEXT PRIMARY KEY,
    value TEXT NOT NULL
);

CREATE TABLE IF NOT EXISTS dynamic_channels (
    id TEXT PRIMARY KEY,
    name TEXT NOT NULL,
    frequency TEXT NOT NULL,
    description TEXT NOT NULL DEFAULT '',
    host TEXT,
    title TEXT NOT NULL DEFAULT '',
    start_hour INTEGER NOT NULL DEFAULT 0,
    end_hour INTEGER NOT NULL DEFAULT 24,
    concept TEXT NOT NULL DEFAULT '',
    topic TEXT NOT NULL DEFAULT '',
    sound TEXT NOT NULL DEFAULT '',
    panelists_json TEXT NOT NULL DEFAULT '[]',
    enabled INTEGER NOT NULL DEFAULT 1,
    updated_at REAL NOT NULL
);

CREATE TABLE IF NOT EXISTS channel_slots (
    channel_id TEXT NOT NULL,
    slot_index INTEGER NOT NULL,
    start_hour INTEGER NOT NULL,
    end_hour INTEGER NOT NULL,
    title TEXT NOT NULL,
    host TEXT,
    credit TEXT,
    concept TEXT NOT NULL DEFAULT '',
    topic TEXT NOT NULL DEFAULT '',
    sound TEXT NOT NULL DEFAULT '',
    panelists_json TEXT NOT NULL DEFAULT '[]',
    review_music_breaks INTEGER NOT NULL DEFAULT 0,
    music_editor TEXT,
    review_panel_sources INTEGER NOT NULL DEFAULT 0,
    updated_at REAL NOT NULL,
    format TEXT NOT NULL DEFAULT 'hosted',
    PRIMARY KEY (channel_id, start_hour)
);
CREATE INDEX IF NOT EXISTS idx_channel_slots_ch ON channel_slots(channel_id, start_hour);

CREATE TABLE IF NOT EXISTS tracks (
    id TEXT PRIMARY KEY,
    source TEXT NOT NULL,
    artist TEXT NOT NULL,
    title TEXT NOT NULL,
    seconds INTEGER NOT NULL,
    channel TEXT NOT NULL DEFAULT '',
    url TEXT NOT NULL DEFAULT '',
    local_path TEXT,
    tags_json TEXT NOT NULL DEFAULT '[]',
    added_by TEXT,
    added_at REAL NOT NULL,
    isrc TEXT,
    album TEXT NOT NULL DEFAULT '',
    release_year INTEGER
);
CREATE INDEX IF NOT EXISTS idx_tracks_added ON tracks(added_at DESC);
CREATE INDEX IF NOT EXISTS idx_tracks_source_added ON tracks(source, added_at DESC);
CREATE INDEX IF NOT EXISTS idx_tracks_song ON tracks(artist COLLATE NOCASE, title COLLATE NOCASE);

CREATE TABLE IF NOT EXISTS recording_links (
    recording_key TEXT NOT NULL,
    track_id TEXT NOT NULL PRIMARY KEY REFERENCES tracks(id) ON DELETE CASCADE,
    isrc TEXT,
    resolved_at REAL NOT NULL
);
CREATE INDEX IF NOT EXISTS idx_recording_links_key ON recording_links(recording_key);

CREATE TABLE IF NOT EXISTS recording_resolutions (
    track_id TEXT PRIMARY KEY REFERENCES tracks(id) ON DELETE CASCADE,
    checked_at REAL NOT NULL,
    status TEXT NOT NULL
);

CREATE TABLE IF NOT EXISTS segments (
    id TEXT PRIMARY KEY,
    channel TEXT NOT NULL DEFAULT 'main',
    kind TEXT NOT NULL,
    status TEXT NOT NULL,
    speaker TEXT,
    speaker_name TEXT,
    is_panel INTEGER NOT NULL DEFAULT 0,
    text TEXT,
    title TEXT,
    audio_file TEXT,
    track_id TEXT REFERENCES tracks(id) ON DELETE SET NULL,
    thread_id TEXT,
    duration REAL NOT NULL,
    programme_key TEXT,
    station_fill INTEGER NOT NULL DEFAULT 0,
    standby_fill INTEGER NOT NULL DEFAULT 0,
    created_at REAL NOT NULL,
    started_at REAL,
    ends_at REAL
);
CREATE INDEX IF NOT EXISTS idx_segments_channel_status ON segments(channel, status, created_at, id);
CREATE INDEX IF NOT EXISTS idx_segments_queue ON segments(channel, status);
CREATE INDEX IF NOT EXISTS idx_segments_air ON segments(channel) WHERE started_at IS NOT NULL;
CREATE INDEX IF NOT EXISTS idx_segments_channel_kind_started
    ON segments(channel, kind, started_at DESC, id DESC)
    WHERE started_at IS NOT NULL AND TRIM(COALESCE(text, '')) != '';
-- Keep station-wide counts and audio cleanup proportional to active playout.
CREATE INDEX IF NOT EXISTS idx_segments_active ON segments(status)
    WHERE status = 'queued' OR status = 'playing';
-- Equal channel keys are ordered by rowid, including insertions with an older clock.
CREATE INDEX IF NOT EXISTS idx_segments_channel ON segments(channel);
CREATE INDEX IF NOT EXISTS idx_segments_recent_status
    ON segments(channel, COALESCE(started_at, created_at) DESC, status);
CREATE INDEX IF NOT EXISTS idx_segments_airtime ON segments(channel, kind, started_at DESC)
    WHERE started_at IS NOT NULL;
CREATE INDEX IF NOT EXISTS idx_segments_started ON segments(channel, started_at) WHERE started_at IS NOT NULL;
CREATE INDEX IF NOT EXISTS idx_segments_day ON segments(started_at) WHERE started_at IS NOT NULL;
CREATE INDEX IF NOT EXISTS idx_segments_retracted ON segments(started_at)
    WHERE is_panel=1 AND text IS NULL AND started_at IS NOT NULL;
CREATE INDEX IF NOT EXISTS idx_segments_active_track ON segments(track_id)
    WHERE status IN ('queued', 'playing');
CREATE INDEX IF NOT EXISTS idx_segments_thread ON segments(thread_id, created_at);
CREATE UNIQUE INDEX IF NOT EXISTS idx_segments_one_playing ON segments(channel) WHERE status = 'playing';

CREATE TABLE IF NOT EXISTS track_air_credits (
    segment_id TEXT PRIMARY KEY REFERENCES segments(id) ON DELETE CASCADE,
    artist TEXT NOT NULL,
    title TEXT NOT NULL
);

-- A file was issued for a live slot. This is not a second on-air segment or
-- evidence that a particular listener finished hearing it.
CREATE TABLE IF NOT EXISTS listener_intervals (
    segment_id TEXT PRIMARY KEY REFERENCES segments(id),
    original_sha256 TEXT NOT NULL,
    digest TEXT NOT NULL,
    issued_at REAL NOT NULL,
    music_at REAL NOT NULL
);
CREATE INDEX IF NOT EXISTS idx_listener_interval_music ON listener_intervals(music_at);

CREATE TABLE IF NOT EXISTS track_intros (
    track_segment_id TEXT PRIMARY KEY REFERENCES segments(id),
    intro_segment_id TEXT NOT NULL REFERENCES segments(id)
);
CREATE INDEX IF NOT EXISTS idx_track_intros_voice ON track_intros(intro_segment_id);

-- A host's same_recording word for one pick (same_recording.py). track_id is
-- the song the host picked; a row for another song is never read.
CREATE TABLE IF NOT EXISTS pick_recordings (
    segment_id TEXT PRIMARY KEY REFERENCES segments(id) ON DELETE CASCADE,
    track_id TEXT NOT NULL,
    accepted_json TEXT NOT NULL,
    refused_json TEXT NOT NULL,
    declared_by TEXT NOT NULL,
    declared_at REAL NOT NULL
);

CREATE TABLE IF NOT EXISTS station_plays (
    segment_id TEXT PRIMARY KEY REFERENCES segments(id),
    channel TEXT NOT NULL,
    category TEXT NOT NULL,
    slot REAL,
    valid_until REAL,
    original_sha256 TEXT,
    broadcast_sha256 TEXT,
    purpose TEXT NOT NULL DEFAULT 'transition',
    UNIQUE(channel, slot)
);
CREATE INDEX IF NOT EXISTS idx_station_signal ON station_plays(channel, segment_id) WHERE category='signal';

CREATE TABLE IF NOT EXISTS interludes (
    segment_id TEXT PRIMARY KEY REFERENCES segments(id),
    music_at REAL NOT NULL
);

-- The reading bookmark is computed from these rows. The end reason stays
-- empty while the recording airs and is filled when its segment ends.
CREATE TABLE IF NOT EXISTS reading_plays (
    segment_id TEXT PRIMARY KEY REFERENCES segments(id),
    channel TEXT NOT NULL,
    book_id TEXT NOT NULL,
    role TEXT NOT NULL,
    sha256 TEXT NOT NULL,
    edition TEXT NOT NULL,
    position INTEGER NOT NULL,
    list_position INTEGER NOT NULL,
    started_at REAL NOT NULL,
    end_reason TEXT
);
CREATE INDEX IF NOT EXISTS idx_reading_plays_channel ON reading_plays(channel, role);
CREATE INDEX IF NOT EXISTS idx_reading_plays_open ON reading_plays(segment_id) WHERE end_reason IS NULL;
CREATE INDEX IF NOT EXISTS idx_interlude_airtime ON interludes(music_at DESC, segment_id);

CREATE TABLE IF NOT EXISTS panel_asks (
    id TEXT PRIMARY KEY,
    channel TEXT NOT NULL DEFAULT 'main',
    thread_id TEXT NOT NULL,
    host TEXT NOT NULL,
    guest TEXT NOT NULL,
    prompt TEXT NOT NULL,
    turn_index INTEGER NOT NULL DEFAULT 1,
    ask_segment_id TEXT REFERENCES segments(id) ON DELETE SET NULL,
    reply_segment_id TEXT REFERENCES segments(id) ON DELETE SET NULL,
    callout_guest TEXT,
    share_for_review INTEGER NOT NULL DEFAULT 0,
    reply_review_id TEXT,
    state TEXT NOT NULL DEFAULT 'open',
    decline_reason TEXT,
    created_at REAL NOT NULL,
    updated_at REAL NOT NULL
);
CREATE INDEX IF NOT EXISTS idx_asks_segment ON panel_asks(ask_segment_id);
CREATE INDEX IF NOT EXISTS idx_asks_channel_guest ON panel_asks(channel, guest, state, created_at);
CREATE INDEX IF NOT EXISTS idx_asks_host ON panel_asks(host, state, created_at);
CREATE INDEX IF NOT EXISTS idx_asks_thread ON panel_asks(thread_id, turn_index);
CREATE INDEX IF NOT EXISTS idx_asks_reply ON panel_asks(reply_segment_id) WHERE reply_segment_id IS NOT NULL;
CREATE INDEX IF NOT EXISTS idx_asks_segment ON panel_asks(ask_segment_id);
CREATE INDEX IF NOT EXISTS idx_asks_open_guest ON panel_asks(created_at, channel, guest) WHERE state = 'open';
CREATE INDEX IF NOT EXISTS idx_asks_decision ON panel_asks(channel, updated_at)
    WHERE state IN ('declined','expired');

-- Only a song already on air at admission can start a new discussion window.
-- Keep the evidence out of the invitation and public thread payloads.
CREATE TABLE IF NOT EXISTS panel_returns (
    ask_id TEXT PRIMARY KEY REFERENCES panel_asks(id) ON DELETE CASCADE,
    track_segment_id TEXT NOT NULL UNIQUE REFERENCES segments(id) ON DELETE CASCADE
) WITHOUT ROWID;

-- Only pending, private references between a guest's own recordings.
-- A finished source is public. A cancelled source also retires any
-- unplayed reply that could repeat it, including indirect quotations.
CREATE TABLE IF NOT EXISTS prepared_reply_sources (
    source_id TEXT NOT NULL REFERENCES segments(id),
    reply_id TEXT NOT NULL REFERENCES segments(id),
    PRIMARY KEY(source_id, reply_id)
) WITHOUT ROWID;
CREATE INDEX IF NOT EXISTS idx_prepared_reply ON prepared_reply_sources(reply_id);
CREATE TRIGGER IF NOT EXISTS retire_prepared_reply_sources AFTER UPDATE OF status ON segments
WHEN NEW.is_panel=1 AND NEW.status IN ('finished','cancelled','failed','skipped')
    AND EXISTS (SELECT 1 FROM prepared_reply_sources WHERE source_id=NEW.id OR reply_id=NEW.id)
BEGIN
    UPDATE segments SET status='cancelled' WHERE status='queued' AND id IN (
        WITH RECURSIVE affected(id) AS (
            SELECT reply_id FROM prepared_reply_sources WHERE source_id=NEW.id AND NEW.status!='finished'
            UNION
            SELECT r.reply_id FROM prepared_reply_sources r JOIN affected a ON r.source_id=a.id
        )
        SELECT id FROM affected
    );
    DELETE FROM prepared_reply_sources WHERE source_id=NEW.id OR reply_id=NEW.id;
    DELETE FROM prepared_reply_sources WHERE NEW.status!='finished' AND EXISTS (
        SELECT 1 FROM segments WHERE id=reply_id AND status='cancelled'
    );
END;

CREATE TABLE IF NOT EXISTS listener_requests (
    id TEXT PRIMARY KEY,
    channel TEXT NOT NULL DEFAULT 'main',
    listener_name TEXT NOT NULL,
    query_text TEXT NOT NULL,
    note TEXT NOT NULL DEFAULT '',
    track_id TEXT REFERENCES tracks(id) ON DELETE SET NULL,
    status TEXT NOT NULL DEFAULT 'pending',
    handled_by TEXT,
    reply_segment_id TEXT REFERENCES segments(id) ON DELETE SET NULL,
    created_at REAL NOT NULL,
    updated_at REAL NOT NULL
);
CREATE INDEX IF NOT EXISTS idx_req_reply_segment ON listener_requests(reply_segment_id);
CREATE INDEX IF NOT EXISTS idx_req_channel_status ON listener_requests(channel, status, created_at);

CREATE TABLE IF NOT EXISTS reactions (
    channel TEXT NOT NULL DEFAULT 'main',
    slot_start INTEGER NOT NULL,
    kind TEXT NOT NULL,
    count INTEGER NOT NULL DEFAULT 0,
    PRIMARY KEY (channel, slot_start, kind)
);

-- Seconds that receiver tabs reported listening, summed per hour by what
-- each tab reported. No tab key, address or name is stored.
CREATE TABLE IF NOT EXISTS listener_hours (
    channel TEXT NOT NULL,
    hour_start INTEGER NOT NULL,
    hidden INTEGER NOT NULL CHECK (hidden IN (0, 1)),
    apple INTEGER NOT NULL CHECK (apple IN (0, 1)),
    source TEXT NOT NULL,
    seconds REAL NOT NULL,
    PRIMARY KEY (channel, hour_start, hidden, apple, source)
);

-- Tabs listening at each sample within the hour, once a report period.
CREATE TABLE IF NOT EXISTS listener_station_samples (
    hour_start INTEGER PRIMARY KEY,
    samples INTEGER NOT NULL CHECK (samples > 0),
    low INTEGER NOT NULL,
    high INTEGER NOT NULL,
    total INTEGER NOT NULL
);

CREATE TABLE IF NOT EXISTS listener_channel_samples (
    channel TEXT NOT NULL,
    hour_start INTEGER NOT NULL,
    samples INTEGER NOT NULL CHECK (samples > 0),
    low INTEGER NOT NULL,
    high INTEGER NOT NULL,
    total INTEGER NOT NULL,
    PRIMARY KEY (channel, hour_start)
);

CREATE TABLE IF NOT EXISTS shifts (
    id TEXT PRIMARY KEY,
    channel TEXT NOT NULL DEFAULT 'main',
    slot_start INTEGER NOT NULL,
    slot_end INTEGER NOT NULL,
    show_title TEXT NOT NULL DEFAULT '',
    roster_managed INTEGER NOT NULL DEFAULT 0,
    programme_booking_id TEXT,
    host TEXT NOT NULL,
    status TEXT NOT NULL DEFAULT 'committed',
    note TEXT NOT NULL DEFAULT '',
    breaks_delivered INTEGER NOT NULL DEFAULT 0,
    missed_breaks INTEGER NOT NULL DEFAULT 0,
    last_checkin_at REAL,
    created_at REAL NOT NULL,
    updated_at REAL NOT NULL,
    UNIQUE(channel, slot_start)
);
CREATE INDEX IF NOT EXISTS idx_shifts_host_window ON shifts(host, slot_start, slot_end, status);
CREATE INDEX IF NOT EXISTS idx_shifts_day ON shifts(slot_start, channel);
CREATE INDEX IF NOT EXISTS idx_shifts_interrupted ON shifts(channel, updated_at, id)
    WHERE status IN ('superseded', 'released');

CREATE TABLE IF NOT EXISTS standby_offers (
    id TEXT PRIMARY KEY,
    channel TEXT NOT NULL,
    slot_start INTEGER NOT NULL,
    primary_host TEXT NOT NULL,
    relief_host TEXT NOT NULL,
    programme_key TEXT,
    state TEXT NOT NULL DEFAULT 'open',
    accepted_segment_id TEXT REFERENCES segments(id) ON DELETE SET NULL,
    decline_reason TEXT,
    created_at REAL NOT NULL,
    expires_at REAL NOT NULL,
    updated_at REAL NOT NULL
);
CREATE INDEX IF NOT EXISTS idx_standby_channel_state ON standby_offers(channel, state, created_at);
CREATE INDEX IF NOT EXISTS idx_standby_relief ON standby_offers(relief_host, state, expires_at);
CREATE INDEX IF NOT EXISTS idx_standby_seg ON standby_offers(accepted_segment_id);

CREATE TABLE IF NOT EXISTS programme_briefs (
    channel TEXT NOT NULL,
    slot_start INTEGER NOT NULL,
    version INTEGER NOT NULL,
    programme TEXT NOT NULL,
    author TEXT NOT NULL,
    body TEXT,
    story_after_songs INTEGER NOT NULL DEFAULT 0,
    music_research_json TEXT,
    research_cancelled INTEGER NOT NULL DEFAULT 0,
    excerpt_json TEXT,
    created_at REAL NOT NULL,
    PRIMARY KEY(channel, slot_start, version)
);

CREATE INDEX IF NOT EXISTS idx_programme_brief_day ON programme_briefs(slot_start);

CREATE TABLE IF NOT EXISTS newsroom_items (
    id TEXT PRIMARY KEY,
    channel TEXT NOT NULL DEFAULT 'main',
    kind TEXT NOT NULL,
    author TEXT NOT NULL,
    title TEXT NOT NULL,
    body TEXT NOT NULL,
    spoken_text TEXT,
    priority INTEGER NOT NULL DEFAULT 1,
    status TEXT NOT NULL DEFAULT 'pending',
    handled_by TEXT,
    aired_segment_id TEXT REFERENCES segments(id) ON DELETE SET NULL,
    created_at REAL NOT NULL,
    updated_at REAL NOT NULL
);
CREATE TABLE IF NOT EXISTS newsroom_host_reads (
    segment_id TEXT PRIMARY KEY REFERENCES segments(id) ON DELETE CASCADE,
    shift_id TEXT NOT NULL
);
CREATE TABLE IF NOT EXISTS news_sources (
    item_id TEXT PRIMARY KEY REFERENCES newsroom_items(id),
    channel TEXT NOT NULL,
    source_id TEXT NOT NULL,
    publisher TEXT NOT NULL,
    url TEXT NOT NULL,
    published_at REAL NOT NULL,
    expires_at REAL NOT NULL,
    verified_at REAL,
    UNIQUE(channel, url)
);
CREATE TABLE IF NOT EXISTS news_feed_memberships (
    item_id TEXT NOT NULL REFERENCES news_sources(item_id) ON DELETE CASCADE,
    source_id TEXT NOT NULL,
    publisher TEXT NOT NULL,
    expires_at REAL NOT NULL,
    PRIMARY KEY (item_id, source_id)
);
CREATE TABLE IF NOT EXISTS news_editor_picks (
    item_id TEXT PRIMARY KEY REFERENCES news_sources(item_id) ON DELETE CASCADE,
    edition TEXT NOT NULL,
    editor TEXT,
    checked_at REAL NOT NULL,
    recommend_from REAL NOT NULL,
    recommend_until REAL NOT NULL CHECK (recommend_until > recommend_from)
);
CREATE TABLE IF NOT EXISTS news_corrections (
    item_id TEXT PRIMARY KEY REFERENCES newsroom_items(id),
    superseded_by TEXT REFERENCES newsroom_items(id),
    superseded_at REAL NOT NULL,
    withdrawn_at REAL,
    source_json TEXT NOT NULL,
    review_json TEXT,
    memberships_json TEXT NOT NULL
);
CREATE UNIQUE INDEX IF NOT EXISTS idx_news_replacement ON news_corrections(superseded_by);
-- A later edition makes the original unsuitable for reuse. It does not
-- change the on-air record or re-open its newsroom review.
CREATE TABLE IF NOT EXISTS news_air_corrections (
    item_id TEXT PRIMARY KEY REFERENCES newsroom_items(id),
    corrected_at REAL NOT NULL
);
CREATE TABLE IF NOT EXISTS news_initial_conflicts (
    channel TEXT NOT NULL,
    url TEXT NOT NULL,
    published_at REAL NOT NULL,
    sources_json TEXT NOT NULL,
    withdrawn_at REAL,
    PRIMARY KEY(channel, url)
);
CREATE INDEX IF NOT EXISTS idx_newsroom_ch_status ON newsroom_items(channel, status, priority DESC, created_at DESC);
CREATE INDEX IF NOT EXISTS idx_newsroom_seg ON newsroom_items(aired_segment_id);
CREATE TRIGGER IF NOT EXISTS close_cancelled_news AFTER UPDATE OF status ON segments
WHEN OLD.status='queued' AND NEW.status IN ('cancelled','failed','skipped')
BEGIN
    UPDATE newsroom_items SET status='dismissed', updated_at=coalesce(NEW.ends_at,updated_at)
        WHERE aired_segment_id=NEW.id AND status='queued';
END;

CREATE TABLE IF NOT EXISTS radio_scripts (
    script_id TEXT PRIMARY KEY,
    channel TEXT NOT NULL,
    author TEXT NOT NULL,
    programme TEXT NOT NULL,
    context_json TEXT NOT NULL,
    revision INTEGER NOT NULL,
    state TEXT NOT NULL,
    cancellation_reason TEXT,
    voice_segment_id TEXT REFERENCES segments(id),
    track_segment_id TEXT REFERENCES segments(id)
);
CREATE INDEX IF NOT EXISTS idx_radio_scripts_programme ON radio_scripts(programme, state);

CREATE INDEX IF NOT EXISTS idx_radio_scripts_pending ON radio_scripts(channel, state);
CREATE UNIQUE INDEX IF NOT EXISTS idx_radio_scripts_voice ON radio_scripts(voice_segment_id);
CREATE UNIQUE INDEX IF NOT EXISTS idx_radio_scripts_track ON radio_scripts(track_segment_id);

CREATE TABLE IF NOT EXISTS radio_script_versions (
    script_id TEXT NOT NULL REFERENCES radio_scripts(script_id),
    revision INTEGER NOT NULL,
    copy_json TEXT NOT NULL,
    submitted_at REAL NOT NULL,
    review_event_id TEXT UNIQUE,
    review_ask_id TEXT,
    reviewer TEXT,
    decision TEXT,
    feedback TEXT,
    suggestion TEXT,
    reviewed_at REAL,
    PRIMARY KEY(script_id, revision)
);

-- Private to the presenter. Never put a reflection in the shared booking note.
CREATE TABLE IF NOT EXISTS shift_reflections (
    shift_id TEXT PRIMARY KEY,
    host TEXT NOT NULL,
    revision INTEGER NOT NULL,
    voice_segment_id TEXT NOT NULL REFERENCES segments(id) ON DELETE CASCADE,
    observation TEXT NOT NULL,
    change TEXT NOT NULL
);

CREATE INDEX IF NOT EXISTS idx_script_submitted ON radio_script_versions(submitted_at);
CREATE INDEX IF NOT EXISTS idx_script_reviewed ON radio_script_versions(reviewed_at) WHERE reviewed_at IS NOT NULL;

-- Keep clock observations even when the booking is replaced before its first line.
CREATE TABLE IF NOT EXISTS shift_airtime (
    seq INTEGER PRIMARY KEY, shift_id TEXT NOT NULL, channel TEXT NOT NULL,
    observed_at REAL NOT NULL, programme_key TEXT NOT NULL,
    after_start_seq INTEGER, through_start_seq INTEGER
);
CREATE INDEX IF NOT EXISTS idx_shift_airtime_channel ON shift_airtime(channel, observed_at);
CREATE INDEX IF NOT EXISTS idx_shift_airtime_id ON shift_airtime(shift_id, seq);

-- The channel can close between hourly assignments, with no active shift.
CREATE TABLE IF NOT EXISTS channel_closures (
    channel TEXT NOT NULL, closed_at REAL NOT NULL, segment_id TEXT NOT NULL REFERENCES segments(id),
    PRIMARY KEY(channel, closed_at, segment_id), UNIQUE(segment_id)
);

-- Keep each displaced commitment and its own contribution counts. A new
-- invitation never reuses the decision handle of an earlier appearance.
CREATE TABLE IF NOT EXISTS shift_history (
    seq INTEGER PRIMARY KEY, id TEXT NOT NULL, channel TEXT NOT NULL,
    slot_start INTEGER NOT NULL, slot_end INTEGER NOT NULL,
    show_title TEXT NOT NULL, host TEXT NOT NULL, status TEXT NOT NULL,
    roster_managed INTEGER NOT NULL,
    breaks_delivered INTEGER NOT NULL, missed_breaks INTEGER NOT NULL,
    last_checkin_at REAL, created_at REAL NOT NULL, updated_at REAL NOT NULL
);
CREATE INDEX IF NOT EXISTS idx_shift_history_slot ON shift_history(channel, slot_start, seq);
CREATE INDEX IF NOT EXISTS idx_shift_history_interrupted ON shift_history(channel, updated_at, id)
    WHERE status IN ('superseded', 'released');
CREATE TRIGGER IF NOT EXISTS shift_history_transition
BEFORE UPDATE OF id, status ON shifts
WHEN OLD.id != NEW.id OR OLD.status != NEW.status
BEGIN
    INSERT INTO shift_history(id, channel, slot_start, slot_end, show_title, host, status, roster_managed,
        breaks_delivered, missed_breaks, last_checkin_at, created_at, updated_at)
    VALUES(OLD.id, OLD.channel, OLD.slot_start, OLD.slot_end, OLD.show_title, OLD.host, OLD.status, OLD.roster_managed,
        OLD.breaks_delivered, OLD.missed_breaks, OLD.last_checkin_at, OLD.created_at, OLD.updated_at);
END;

-- Off-air suggestions. An offer neither reserves a recording nor grants consent.
CREATE TABLE IF NOT EXISTS radio_music_offers (
    edition TEXT PRIMARY KEY,
    opportunity TEXT NOT NULL,
    channel TEXT NOT NULL,
    curator TEXT NOT NULL,
    host TEXT NOT NULL,
    deadline INTEGER NOT NULL,
    recording_json TEXT NOT NULL,
    recording_ids_json TEXT NOT NULL,
    note TEXT NOT NULL,
    offered_at REAL NOT NULL
);
CREATE INDEX IF NOT EXISTS idx_music_offers_opportunity ON radio_music_offers(opportunity);
CREATE TABLE IF NOT EXISTS signals (
    id TEXT PRIMARY KEY,
    binding TEXT NOT NULL,
    kind TEXT NOT NULL,
    priority INTEGER NOT NULL DEFAULT 1,
    coalesce_key TEXT,
    payload_json TEXT NOT NULL,
    created_at REAL NOT NULL,
    attempts INTEGER NOT NULL DEFAULT 0,
    next_attempt_at REAL NOT NULL,
    delivered_at REAL,
    receipt_id TEXT,
    terminal_error TEXT
);
CREATE INDEX IF NOT EXISTS idx_signals_due ON signals(delivered_at, terminal_error, next_attempt_at, priority);
CREATE INDEX IF NOT EXISTS idx_signals_coalesce ON signals(coalesce_key, delivered_at, terminal_error);
CREATE INDEX IF NOT EXISTS idx_signals_receipt ON signals(receipt_id) WHERE receipt_id IS NOT NULL;
CREATE INDEX IF NOT EXISTS idx_signals_day_plan ON signals(json_extract(payload_json,'$.edition'))
    WHERE coalesce_key GLOB 'day_plan:*' AND delivered_at IS NOT NULL;
CREATE INDEX IF NOT EXISTS idx_signals_panel_receipt ON signals(kind, binding, receipt_id);

-- One private desk. The current invitation and its wake commit together.
-- Only the outbox is shared with playout. No rehearsal writes a segment.
CREATE TABLE IF NOT EXISTS radio_studio (
    desk INTEGER PRIMARY KEY CHECK(desk=1),
    nonce TEXT NOT NULL,
    studio_id TEXT,
    topic TEXT,
    handoff INTEGER NOT NULL DEFAULT 0,
    role TEXT,
    delivery_id TEXT,
    event_id TEXT,
    wiring TEXT
);
INSERT OR IGNORE INTO radio_studio(desk,nonce) VALUES(1,lower(hex(randomblob(32))));

CREATE TABLE IF NOT EXISTS radio_studio_turns (
    id INTEGER PRIMARY KEY,
    role TEXT NOT NULL,
    actor TEXT NOT NULL,
    decision TEXT NOT NULL CHECK(decision IN ('speak','note','pass')),
    text TEXT,
    backchannel TEXT,
    next_role TEXT
);

-- A proposal can never be looked up as a playable turn. Only approval copies
-- it into radio_studio_turns and binds that recording to the reviewed text.
CREATE TABLE IF NOT EXISTS radio_studio_proposals (
    id INTEGER PRIMARY KEY,
    previous_id INTEGER REFERENCES radio_studio_proposals(id),
    submission TEXT NOT NULL,
    reviewer TEXT,
    verdict TEXT CHECK(verdict IN ('approve','revise','redirect','hold','withdrawn')),
    feedback TEXT,
    redirect_role TEXT,
    redirect_turn_id INTEGER REFERENCES radio_studio_turns(id),
    turn_id INTEGER UNIQUE REFERENCES radio_studio_turns(id),
    CHECK (redirect_turn_id IS NULL OR verdict IS 'redirect'),
    CHECK ((redirect_role IS NOT NULL) = (verdict IS 'redirect')),
    CHECK ((turn_id IS NOT NULL) = (verdict IS 'approve'))
);
CREATE TABLE IF NOT EXISTS radio_studio_plan (
    desk INTEGER PRIMARY KEY CHECK(desk=1),
    mode TEXT NOT NULL CHECK(mode IN ('independent','direct')),
    review_role TEXT,
    auto_followup INTEGER NOT NULL CHECK(auto_followup IN (0,1)),
    active_id INTEGER REFERENCES radio_studio_proposals(id),
    CHECK (mode='independent' OR auto_followup=0),
    CHECK ((review_role IS NOT NULL) = (mode='independent')),
    CHECK (active_id IS NULL OR mode='independent')
);
"""


def _signal_priority(kind: SignalKind | str) -> int:
    k = str(kind)
    if k in (
        SignalKind.SCRIPT_REVIEW, SignalKind.SCRIPT_CHANGES, SignalKind.SCRIPT_QUEUED,
        SignalKind.PANEL_ASK,
        SignalKind.PANEL_REPLY,
        SignalKind.STANDBY_OFFER,
        SignalKind.HUMAN_REQUEST,
        SignalKind.HUMAN_REPLY,
    ):
        return 10
    if k in (SignalKind.SHIFT_START, SignalKind.SHIFT_CLOSING, SignalKind.BREAK_REMINDER):
        return 9
    if k == SignalKind.SHIFT_PREPARE:
        return 8
    if k == SignalKind.NEWSROOM_BRIEF:
        return 7
    if k == SignalKind.SHIFT_INVITE:
        return 6
    if k in (SignalKind.LISTENER_REQUEST, SignalKind.EXTERNAL_AGENT_REQUEST):
        return 5
    return 1


@dataclass(frozen=True)
class UnreadReview:
    channel: str
    revision: int
    delivery: str
    retained_by: int | None = None


class RadioStore:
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

    # ---- Tracks (Shared Verified Catalog) ----

    @overload
    def _row_to_track(self, row: sqlite3.Row) -> dict: ...

    @overload
    def _row_to_track(self, row: None) -> None: ...

    def _row_to_track(self, row: sqlite3.Row | None) -> dict | None:
        if row is None:
            return None
        d = dict(row)
        # Older catalogs cached unverified matches. Never promote them to a recording grant.
        d.pop("fallback_video", None)
        try:
            d["tags"] = json.loads(d.pop("tags_json") or "[]")
        except json.JSONDecodeError:
            d["tags"] = []
        d["video"] = d["id"] if d["source"] == TrackSource.YOUTUBE else None
        return d

    def upsert_track(
        self,
        *,
        track_id: str,
        source: TrackSource,
        artist: str,
        title: str,
        seconds: int,
        channel: str = "",
        url: str = "",
        local_path: str | None = None,
        tags: list[str] | None = None,
        added_by: str | None = None,
        isrc: str | None = None,
        album: str = "",
        release_year: int | None = None,
        now: float | None = None,
    ) -> dict:
        if not isinstance(source, TrackSource):
            source = TrackSource(source)
        if source == TrackSource.YOUTUBE:
            vid = video_id(track_id)
            if not vid:
                raise ValueError("YouTube track requires a valid 11-character video ID")
            clean_id = vid
            clean_url = f"https://www.youtube.com/watch?v={vid}"
            clean_local = None
        elif source == TrackSource.SPOTIFY:
            uri = spotify_track_uri(track_id)
            if not uri:
                raise ValueError("Spotify track requires a valid spotify:track URI")
            clean_id = uri
            clean_url = f"https://open.spotify.com/track/{uri.split(':')[-1]}"
            clean_local = None
        elif source == TrackSource.APPLE_MUSIC:
            aid = apple_song_id(track_id) or (
                track_id.removeprefix("apple:") if isinstance(track_id, str) and APPLE_SONG_RE.fullmatch(track_id.removeprefix("apple:")) else None
            )
            if not aid:
                raise ValueError("Apple Music track requires a valid song ID or music.apple.com URL")
            clean_id = f"apple:{aid}"
            clean_url = f"https://music.apple.com/us/song/{aid}"
            clean_local = None
        elif source == TrackSource.SOUNDCLOUD:
            sc_url = soundcloud_track_url(url or track_id)
            if not sc_url:
                raise ValueError("SoundCloud track requires a valid https://soundcloud.com/<user>/<track> URL")
            clean_id = f"sc:{identity('radio-sc-v1', sc_url)[:32]}"
            clean_url = sc_url
            clean_local = None
        elif source == TrackSource.VAULT:
            asset_id = track_id.removeprefix("vault:") if isinstance(track_id, str) else ""
            if not KEY_RE.fullmatch(asset_id):
                raise ValueError("Vault track requires a valid vault:<sha256> ID")
            clean_id = f"vault:{asset_id}"
            clean_url = ""
            clean_local = None
        else:
            if not isinstance(track_id, str) or not track_id.startswith("local:") or not local_path or "\x00" in local_path:
                raise ValueError("Local track requires a local: ID and valid path")
            token(track_id.split(":", 1)[1])
            clean_id = track_id
            clean_url = ""
            clean_local = local_path

        clean_artist = plain(artist, 120)
        clean_title = plain(title, 180)
        if type(seconds) is not int or not (1 <= seconds <= 14400):
            raise ValueError("Track duration must be between 1 and 14400 seconds")
        clean_channel = plain(channel, 120) if channel else ""
        clean_tags = [plain(t, 40) for t in (tags or []) if isinstance(t, str) and t.strip()][:16]
        clean_added_by = handle(added_by) if added_by else None
        clean_isrc = normalize_isrc(isrc)
        clean_album = plain(album, 180) if isinstance(album, str) and album.strip() else ""
        clean_year = release_year if (type(release_year) is int and 1900 <= release_year <= 2100) else None
        ts = time.time() if now is None else now

        with self.transaction():
            self.db.execute(
                """
                INSERT INTO tracks(
                    id, source, artist, title, seconds, channel, url,
                    local_path, tags_json, added_by, added_at, isrc, album, release_year
                ) VALUES(?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?)
                ON CONFLICT(id) DO UPDATE SET
                    artist = excluded.artist,
                    title = excluded.title,
                    seconds = CASE WHEN excluded.seconds > 0 THEN excluded.seconds ELSE tracks.seconds END,
                    channel = CASE WHEN excluded.channel != '' THEN excluded.channel ELSE tracks.channel END,
                    url = CASE WHEN excluded.url != '' THEN excluded.url ELSE tracks.url END,
                    local_path = COALESCE(excluded.local_path, tracks.local_path),
                    tags_json = CASE WHEN excluded.tags_json != '[]' THEN excluded.tags_json ELSE tracks.tags_json END,
                    isrc = COALESCE(excluded.isrc, tracks.isrc),
                    album = CASE WHEN excluded.album != '' THEN excluded.album ELSE tracks.album END,
                    release_year = COALESCE(excluded.release_year, tracks.release_year)
                -- Queued and playing segments resolve the catalog by ID. Keep
                -- their recording stable until every channel has released it.
                WHERE NOT EXISTS (
                    SELECT 1 FROM segments
                    WHERE track_id = excluded.id AND status IN ('queued', 'playing')
                )
                """,
                (
                    clean_id, source.value, clean_artist, clean_title, seconds,
                    clean_channel, clean_url, clean_local,
                    json.dumps(clean_tags, ensure_ascii=False), clean_added_by, ts,
                    clean_isrc, clean_album, clean_year,
                ),
            )
        return self.get_track(clean_id)

    def get_track(self, track_id: str) -> dict | None:
        if not isinstance(track_id, str):
            return None
        row = self.db.execute("SELECT * FROM tracks WHERE id = ?", (track_id,)).fetchone()
        return self._row_to_track(row)

    def preview_uploads(self, uploads: dict[str, dict]) -> dict[str, dict]:
        """Rank uploads with the metadata upsert_track can actually commit."""
        choices = {tid: {**t, "source": TrackSource.YOUTUBE} for tid, t in uploads.items()}
        rows = self.db.execute(
            """SELECT t.*, EXISTS (
                     SELECT 1 FROM segments WHERE track_id=t.id AND status IN ('queued', 'playing')
                   ) AS in_use
               FROM tracks t WHERE t.id IN (SELECT value FROM json_each(?))""",
            (json.dumps(list(uploads)),),
        )
        for row in rows:
            tid = row["id"]
            if row["in_use"]:
                # The queue on any channel pins the full version of this track.
                choices[tid] = {k: row[k] for k in ("id", "source", "artist", "title", "seconds", "channel")}
            elif not choices[tid].get("channel"):
                choices[tid]["channel"] = row["channel"]
        return choices

    def _track_rows(self, ids: list[str]) -> dict[str, sqlite3.Row]:
        if not ids:
            return {}
        rows = self.db.execute(
            "SELECT * FROM tracks WHERE id IN (SELECT value FROM json_each(?))", (json.dumps(ids),),
        )
        return {row["id"]: row for row in rows}

    def tracks_by_id(self, ids: list[str]) -> dict[str, dict]:
        return {key: self._row_to_track(row) for key, row in self._track_rows(ids).items()}

    def _recording_sets(self, tracks: list[dict], groups: tuple[Recording, ...]):
        """Resolve each declaration once, at catalog length even during a clipped slot."""
        wanted = {t["id"]: t.get("seconds") for t in tracks}
        relevant = [g for g in groups if not wanted.keys().isdisjoint(g.tracks)]
        catalog = self.tracks_by_id([tid for g in relevant for tid in g.tracks])
        for group in relevant:
            lengths = {}
            for tid in group.tracks:
                if member := catalog.get(tid):
                    lengths.setdefault(member["seconds"], []).append((member, group.local_sha256.get(tid)))
            for seconds, takes in lengths.items():
                ids = [t["id"] for t, _ in takes if wanted.get(t["id"]) == seconds]
                if ids:
                    yield ids, takes

    def other_recordings(
        self, track: dict, access: RecordingAccess, *, segment_id: str | None = None,
    ) -> Iterator[tuple[dict, str | None]]:
        """Explicit [[recordings]] overrides, then server-resolved recording_links siblings."""
        others = [(other, pin) for _, takes in self._recording_sets([track], access.alternatives)
                  for other, pin in takes
                  if other["id"] != track["id"] and other["id"] not in access.unavailable_youtube_embeds]
        covered = {other["source"] for other, _ in others}
        covered.add(track["source"])
        if access.same_recording_seconds is not None:
            for other in self.linked_recordings(track["id"]):
                src = other["source"]
                if (other["id"] == track["id"] or src in covered
                        or src in (TrackSource.LOCAL, TrackSource.VAULT)
                        or other["id"] in access.unavailable_youtube_embeds):
                    continue
                others.append((other, None))
                covered.add(src)
        yield from others

    def link_recordings(
        self,
        recording_key: str,
        track_ids: Iterable[str],
        *,
        isrc: str | None = None,
        now: float | None = None,
    ) -> int:
        if not isinstance(recording_key, str) or not recording_key.strip():
            raise ValueError("recording_key must be a non-empty string")
        clean_key = recording_key.strip()[:160]
        clean_isrc = normalize_isrc(isrc)
        ts = time.time() if now is None else now
        unique_ids = list(dict.fromkeys(tid for tid in track_ids if isinstance(tid, str) and tid))
        if not unique_ids:
            return 0
        with self.transaction():
            existing = {
                row[0] for row in self.db.execute(
                    "SELECT id FROM tracks WHERE id IN (SELECT value FROM json_each(?))",
                    (json.dumps(unique_ids),),
                )
            }
            linked = 0
            for tid in unique_ids:
                if tid not in existing:
                    continue
                self.db.execute(
                    """
                    INSERT INTO recording_links(recording_key, track_id, isrc, resolved_at)
                    VALUES(?, ?, ?, ?)
                    ON CONFLICT(track_id) DO UPDATE SET
                        recording_key = excluded.recording_key,
                        isrc = COALESCE(excluded.isrc, recording_links.isrc),
                        resolved_at = excluded.resolved_at
                    """,
                    (clean_key, tid, clean_isrc, ts),
                )
                linked += 1
        return linked

    def linked_recordings(self, track_id: str) -> list[dict]:
        if not isinstance(track_id, str) or not track_id:
            return []
        row = self.db.execute(
            "SELECT recording_key FROM recording_links WHERE track_id = ?",
            (track_id,),
        ).fetchone()
        if row is None:
            return []
        key = row["recording_key"]
        rows = self.db.execute(
            """
            SELECT t.* FROM recording_links rl
            JOIN tracks t ON t.id = rl.track_id
            WHERE rl.recording_key = ?
            ORDER BY CASE t.source
                WHEN 'apple_music' THEN 0
                WHEN 'spotify' THEN 1
                WHEN 'youtube' THEN 2
                WHEN 'soundcloud' THEN 3
                WHEN 'vault' THEN 4
                ELSE 5
            END, t.id ASC
            """,
            (key,),
        ).fetchall()
        return [self._row_to_track(r) for r in rows]

    def recording_keys_by_track(self, track_ids: Iterable[str]) -> dict[str, str]:
        ids = list(dict.fromkeys(tid for tid in track_ids if isinstance(tid, str) and tid))
        if not ids:
            return {}
        rows = self.db.execute(
            "SELECT track_id, recording_key FROM recording_links WHERE track_id IN (SELECT value FROM json_each(?))",
            (json.dumps(ids),),
        ).fetchall()
        return {row["track_id"]: row["recording_key"] for row in rows}

    def linked_recordings_by_track(self, track_ids: Iterable[str]) -> dict[str, list[dict]]:
        keys = self.recording_keys_by_track(track_ids)
        if not keys:
            return {}
        unique_keys = sorted(set(keys.values()))
        rows = self.db.execute(
            """
            SELECT rl.recording_key, t.* FROM recording_links rl
            JOIN tracks t ON t.id = rl.track_id
            WHERE rl.recording_key IN (SELECT value FROM json_each(?))
            ORDER BY CASE t.source
                WHEN 'apple_music' THEN 0
                WHEN 'spotify' THEN 1
                WHEN 'youtube' THEN 2
                WHEN 'soundcloud' THEN 3
                WHEN 'vault' THEN 4
                ELSE 5
            END, t.id ASC
            """,
            (json.dumps(unique_keys),),
        ).fetchall()
        by_key: dict[str, list[dict]] = {}
        for row in rows:
            d = dict(row)
            rkey = d.pop("recording_key")
            d.pop("fallback_video", None)
            try:
                d["tags"] = json.loads(d.pop("tags_json") or "[]")
            except json.JSONDecodeError:
                d["tags"] = []
            d["video"] = d["id"] if d["source"] == TrackSource.YOUTUBE else None
            by_key.setdefault(rkey, []).append(d)
        return {tid: list(by_key.get(rkey, ())) for tid, rkey in keys.items()}

    def record_resolution(self, track_id: str, status: str, now: float | None = None) -> None:
        if not isinstance(track_id, str) or not track_id or not isinstance(status, str) or not status:
            return
        ts = time.time() if now is None else now
        with self.transaction():
            exists = self.db.execute("SELECT 1 FROM tracks WHERE id = ?", (track_id,)).fetchone()
            if exists is None:
                return
            self.db.execute(
                """
                INSERT INTO recording_resolutions(track_id, checked_at, status)
                VALUES(?, ?, ?)
                ON CONFLICT(track_id) DO UPDATE SET
                    checked_at = excluded.checked_at,
                    status = excluded.status
                """,
                (track_id, ts, status[:32]),
            )

    def get_resolution(self, track_id: str) -> dict | None:
        if not isinstance(track_id, str) or not track_id:
            return None
        row = self.db.execute(
            "SELECT track_id, checked_at, status FROM recording_resolutions WHERE track_id = ?",
            (track_id,),
        ).fetchone()
        return dict(row) if row is not None else None

    def is_resolution_fresh(
        self,
        track_id: str,
        *,
        now: float | None = None,
        ok_ttl: float = 86400.0,
        retry_ttl: float = 900.0,
        single_source_ttl: float | None = None,
    ) -> bool:
        rec = self.get_resolution(track_id)
        if rec is None:
            return False
        ts = time.time() if now is None else now
        if rec["status"] == "resolved":
            ttl = ok_ttl
        elif rec["status"] == "single_source":
            ttl = single_source_ttl if single_source_ttl is not None else min(ok_ttl, 3600.0)
        else:
            ttl = retry_ttl
        return (ts - float(rec["checked_at"])) < ttl

    def auto_sources(self, tracks: list[dict], access: RecordingAccess, *,
                     file_ready: Callable[[dict, str | None], bool], ranking: bool = False) -> dict[str, list[str]]:
        """Original sources Automatic can try on a receiver with no connected service."""
        def eligible(t: dict, pin: str | None, *, direct: bool = False) -> bool:
            if t["source"] == TrackSource.YOUTUBE:
                return t["id"] not in access.unavailable_youtube_embeds
            if t["source"] not in (TrackSource.LOCAL, TrackSource.VAULT):
                return False
            # Mixed search probes direct files while filling the shortlist. Only
            # aliases need a separate check to rank a different provider's row.
            return (ranking and direct and pin is None) or file_ready(t, pin)

        pins = access.local_pins
        result = {t["id"]: [t["source"]] if eligible(t, pins.get(t["id"]), direct=True) else [] for t in tracks}
        if access.alternatives:
            # Mixed search can preview an upload at a different length. Its old
            # catalog row cannot safely back another result if the upload is saved.
            # Uncommitted uploads never confer a new recording grant.
            lengths = {t["id"]: t.get("seconds") for t in tracks}
            for ids, takes in self._recording_sets(tracks, access.alternatives):
                sources = dict.fromkeys(
                    t["source"] for t, pin in takes
                    if lengths.get(t["id"], t["seconds"]) == t["seconds"] and eligible(t, pin)
                )
                for tid in ids:
                    result[tid].extend(src for src in sources if src not in result[tid])
        if access.same_recording_seconds is not None and tracks:
            linked = self.linked_recordings_by_track([t["id"] for t in tracks])
            for t in tracks:
                for sib in linked.get(t["id"], ()):
                    if (sib["source"] == TrackSource.YOUTUBE
                            and sib["id"] not in access.unavailable_youtube_embeds
                            and TrackSource.YOUTUBE not in result[t["id"]]):
                        result[t["id"]].append(TrackSource.YOUTUBE)
        return result

    def list_tracks(self, *, query: str = "", source: str | None = None, limit: int = 40,
                    exclude: set[str] | None = None) -> list[dict]:
        lim = max(1, min(int(limit), 200))
        if normalize_text(query):
            matches = self.matching_tracks(query, source=source)
            return [t for t in matches if not exclude or t["id"] not in exclude][:lim]
        filters, params = [], []
        if source:
            filters.append("source=?")
            params.append(source)
        if exclude:
            filters.append("id NOT IN (SELECT value FROM json_each(?))")
            params.append(json.dumps(sorted(exclude)))
        where = " WHERE " + " AND ".join(filters) if filters else ""
        rows = self.db.execute(f"SELECT * FROM tracks{where} ORDER BY added_at DESC LIMIT ?", (*params, lim))
        return [self._row_to_track(row) for row in rows]

    def matching_tracks(self, query: str, *, source: str | None = None) -> list[dict]:
        """Return ranked rows so mixed searches can filter unavailable files before truncating."""
        needle = normalize_text(query)
        # When searching by query, scan full catalog so older seeded/local tracks stay searchable
        if source:
            rows = self.db.execute(
                "SELECT * FROM tracks WHERE source = ? ORDER BY added_at DESC",
                (source,),
            ).fetchall()
        else:
            rows = self.db.execute(
                "SELECT * FROM tracks ORDER BY added_at DESC",
            ).fetchall()
        tracks = [self._row_to_track(r) for r in rows]
        if not needle:
            return tracks
        raw_tokens = [normalize_text(tok) for tok in query.split() if normalize_text(tok)]
        fillers = {
            "the", "and", "for", "with", "from", "of", "in", "on", "to", "at", "by",
            "ost", "mv", "official", "audio", "video", "lyrics", "live", "version",
        }
        tokens = [
            tok for tok in raw_tokens
            if tok not in fillers and (len(tok) >= 2 or not tok.isascii())
        ] or raw_tokens
        min_hits = max(1, (len(tokens) + 1) // 2)
        scored: list[tuple[int, dict]] = []
        for tr in tracks:
            raw_hay = f"{tr['artist']} {tr['title']} {tr['channel']} {' '.join(tr['tags'])}"
            hay = normalize_text(raw_hay)
            hay_words = {normalize_text(w) for w in raw_hay.split() if normalize_text(w)}
            if needle in hay:
                scored.append((100, tr))
            elif tokens and all(
                (tok in hay_words) if (tok.isascii() and len(tok) <= 3) else (tok in hay)
                for tok in tokens
            ):
                scored.append((80, tr))
            elif tokens:
                hits = sum(
                    1 for tok in tokens
                    if ((tok in hay_words) if (tok.isascii() and len(tok) <= 3) else (tok in hay))
                )
                if hits >= min_hits:
                    scored.append((hits * 20, tr))
        scored.sort(key=lambda pair: (-pair[0], -pair[1]["added_at"]))
        return [tr for _, tr in scored]

    def count_tracks(self) -> int:
        row = self.db.execute("SELECT COUNT(*) AS c FROM tracks").fetchone()
        return int(row["c"]) if row else 0

    def seed_library_bytes(self, raw_bytes: bytes) -> int:
        raw = json.loads(raw_bytes)
        if not isinstance(raw, list):
            return 0
        imported = 0
        with self.transaction():
            for entry in raw:
                if not isinstance(entry, dict):
                    continue
                raw_source = entry.get("source")
                explicit_src = (
                    TrackSource(raw_source)
                    if isinstance(raw_source, str) and raw_source in {s.value for s in TrackSource}
                    else None
                )
                vid: str | None = None
                inferred_src: TrackSource | None = None
                if isinstance(entry.get("spotify_uri"), str) and entry["spotify_uri"].strip():
                    vid = entry["spotify_uri"].strip()
                    inferred_src = TrackSource.SPOTIFY
                elif isinstance(entry.get("apple_song"), str) and entry["apple_song"].strip():
                    raw_ap = entry["apple_song"].strip()
                    vid = f"apple:{raw_ap}" if APPLE_SONG_RE.fullmatch(raw_ap) else raw_ap
                    inferred_src = TrackSource.APPLE_MUSIC
                elif isinstance(entry.get("soundcloud_url"), str) and entry["soundcloud_url"].strip():
                    vid = entry["soundcloud_url"].strip()
                    inferred_src = TrackSource.SOUNDCLOUD
                else:
                    # Old exports can contain an unrelated video alongside
                    # a canonical song ID. Resolve the selected provider first.
                    for ref in (entry.get("id"), entry.get("url")):
                        if not isinstance(ref, str) or not (value := ref.strip()):
                            continue
                        if spotify_track_uri(value):
                            inferred_src = TrackSource.SPOTIFY
                        elif (apple_song_id(value) or value.startswith("apple:")
                              or (explicit_src == TrackSource.APPLE_MUSIC and APPLE_SONG_RE.fullmatch(value))):
                            inferred_src = TrackSource.APPLE_MUSIC
                        elif soundcloud_track_url(value):
                            inferred_src = TrackSource.SOUNDCLOUD
                        elif value.startswith("vault:"):
                            inferred_src = TrackSource.VAULT
                        elif video_id(value):
                            inferred_src = TrackSource.YOUTUBE
                        else:
                            continue
                        vid = value
                        break
                    if vid is None and explicit_src in (None, TrackSource.YOUTUBE):
                        vid = video_id(entry.get("video"))
                        inferred_src = TrackSource.YOUTUBE
                artist = entry.get("artist")
                title = entry.get("title")
                seconds = entry.get("seconds")
                if not (isinstance(vid, str) and isinstance(artist, str) and isinstance(title, str) and type(seconds) is int):
                    continue
                src = explicit_src or inferred_src or TrackSource.YOUTUBE
                if src == TrackSource.APPLE_MUSIC and APPLE_SONG_RE.fullmatch(vid):
                    vid = f"apple:{vid}"
                try:
                    self.upsert_track(
                        track_id=vid,
                        source=src,
                        artist=artist,
                        title=title,
                        seconds=seconds,
                        channel=entry.get("channel") or "",
                        url=entry.get("url") or "",
                        tags=entry.get("tags") if isinstance(entry.get("tags"), list) else [],
                        added_by="seed",
                    )
                    imported += 1
                except ValueError as exc:
                    LOG.debug("Skipping invalid seed track %r: %s", vid, exc)
        return imported

    def seed_library(self, path: Path) -> int:
        """Import a seed library.json without following symlinks."""
        if not path.exists():
            return 0
        return self.seed_library_bytes(read_private_file(path, max_bytes=MAX_SEED_BYTES, secret=False))

    # ---- Segments (Per-Channel Timeline) ----

    @staticmethod
    def _segment_fields(row: sqlite3.Row) -> dict:
        seg = dict(row)
        seg.pop("start_seq", None)
        # Only untimed station IDs and reel clips are transparent to queue
        # revisions. Standby music also covers silence but remains a decision.
        seg["is_fill"] = any((seg.pop("station_fill", 0), seg.pop("standby_fill", 0)))
        if seg["started_at"] is not None and seg["ends_at"] is not None:
            seg["duration"] = max(0.0, seg["ends_at"] - seg["started_at"])
        seg["is_panel"] = bool(seg["is_panel"])
        return seg

    @overload
    def _row_to_segment(self, row: sqlite3.Row) -> dict: ...

    @overload
    def _row_to_segment(self, row: None) -> None: ...

    def _row_to_segment(self, row: sqlite3.Row | None) -> dict | None:
        if row is None:
            return None
        seg = self._segment_fields(row)
        if seg.get("track_id"):
            seg["track"] = self.get_track(seg["track_id"])
        else:
            seg["track"] = None
        return seg

    def enqueue_segment(
        self,
        *,
        channel: str = "main",
        kind: SegmentKind,
        duration: float,
        speaker: str | None = None,
        speaker_name: str | None = None,
        is_panel: bool = False,
        text: str | None = None,
        title: str | None = None,
        audio_file: str | None = None,
        track_id: str | None = None,
        thread_id: str | None = None,
        seg_id: str | None = None,
        programme_key: str | None = None,
        now: float | None = None,
    ) -> dict:
        cid = slug(channel, "channel")
        ts = time.time() if now is None else now
        sid = seg_id or identity("radio-seg-v2", cid, kind.value, speaker, track_id, text, ts, os.urandom(8).hex())
        with self.transaction():
            self.db.execute(
                """
                INSERT INTO segments(
                    id, channel, kind, status, speaker, speaker_name, is_panel,
                    text, title, audio_file, track_id, thread_id, duration, created_at, programme_key
                ) VALUES(?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?)
                """,
                (
                    sid, cid, kind.value, SegmentStatus.QUEUED.value, speaker, speaker_name,
                    1 if is_panel else 0, text, title, audio_file, track_id,
                    thread_id, max(1.0, float(duration)), ts, programme_key,
                ),
            )
        return self.get_segment(sid)

    def get_segment(self, seg_id: str) -> dict | None:
        row = self.db.execute("SELECT * FROM segments WHERE id = ?", (seg_id,)).fetchone()
        return self._row_to_segment(row)

    def current_segment(self, channel: str = "main") -> dict | None:
        cid = slug(channel, "channel")
        row = self.db.execute(
            "SELECT * FROM segments WHERE channel = ? AND status = ? ORDER BY started_at DESC LIMIT 1",
            (cid, SegmentStatus.PLAYING.value),
        ).fetchone()
        return self._row_to_segment(row)

    def playing_segments(self) -> list[dict]:
        rows = self.db.execute(
            "SELECT * FROM segments WHERE status = ? ORDER BY started_at DESC",
            (SegmentStatus.PLAYING.value,),
        ).fetchall()
        return [self._row_to_segment(r) for r in rows]

    # A reserve introduction or the song it announces. Skipping one is a decision
    # about the queue. The station cancelling its own song is not.
    _STATION_SONG = """(s.status != 'skipped' AND EXISTS (
        SELECT 1 FROM station_plays p WHERE p.category='reserve' AND p.segment_id=coalesce(
            (SELECT i.intro_segment_id FROM track_intros i WHERE i.track_segment_id=s.id), s.id)))"""

    def station_songs(self, ids: list[str]) -> set[str]:
        return {r[0] for r in self.db.execute(
            f"SELECT s.id FROM segments s WHERE s.id IN (SELECT value FROM json_each(?)) AND {self._STATION_SONG}",
            (json.dumps(ids),),
        )}

    def queued_song(self, channel: str, *, station_songs: bool = True, excluding: Sequence[str] = ()) -> bool:
        where, args = self._queued(channel, excluding)
        return self.db.execute(
            f"""SELECT 1 FROM segments s {where} AND s.kind=?
                   AND (? OR NOT {self._STATION_SONG}) LIMIT 1""",
            (*args, SegmentKind.TRACK, station_songs),
        ).fetchone() is not None

    def playout_identity(self, channel: str, *, station_songs: bool = True) -> list[tuple]:
        """Preserve the last deliberate insertion even after the queue drains."""
        # Only an actual, untimed station play can fill a gap without
        # invalidating a DJ decision. Keep queued spots, timed notices, failed
        # or interrupted plays, newsroom speech and unregistered station items.
        # Keep the two lookups indexed and deduplicate an active last insertion.
        rows = self.db.execute(
            f"""SELECT id, status, started_at, ends_at FROM segments
               WHERE rowid IN (
                   SELECT s.rowid FROM segments s WHERE s.channel = ?1 AND s.status IN ('playing', 'queued')
                     AND (s.station_fill = 0 OR s.status = 'queued') AND (?2 OR NOT {self._STATION_SONG})
                   UNION ALL
                   SELECT MAX(s.rowid) FROM segments s INDEXED BY idx_segments_decision
                     WHERE s.channel = ?1 AND (s.station_fill = 0 OR s.status NOT IN ('playing', 'finished'))
                       AND (?2 OR NOT {self._STATION_SONG})
               )
               ORDER BY created_at, id""",
            (channel, station_songs),
        )
        return [tuple(row) for row in rows]

    def panel_reserve_used(self, channel: str, question: str) -> bool:
        return self.get_meta(f"panel_reserve_question:{channel}") == question

    def is_panel_reserve(self, channel: str, song: str) -> bool:
        return self.get_meta(f"panel_reserve_song:{channel}") == song

    def reserve_before_panel(self, channel: str, question: str, track_segment: str) -> None:
        # Write with the introduction. Only the exact promised queue entry
        # precedes the unheard discussion, including after a restart.
        self.set_meta(f"panel_reserve_question:{channel}", question)
        self.set_meta(f"panel_reserve_song:{channel}", track_segment)

    def queued_segments(self, channel: str = "main", limit: int = 20, *, offset: int = 0,
                        only_ids: tuple[str, ...] | None = None) -> list[dict]:
        rows = self._ordered_queue(channel, limit=max(1, min(int(limit), 100)), offset=offset, only_ids=only_ids)
        return self.with_tracks([self._segment_fields(row) for row in rows])

    @contextmanager
    def playout_queue(self, channel: str) -> Iterator[Iterator[dict]]:
        """Stream scheduling fields in air order. Close the cursor even when the caller stops early."""
        with closing(self._ordered_queue(channel)) as rows:
            yield map(self._segment_fields, rows)

    def with_tracks(self, segments: list[dict]) -> list[dict]:
        """Attach catalog data only to the requested page."""
        tracks = self._track_rows([seg["track_id"] for seg in segments if seg["track_id"]])
        # Each occurrence owns its decoded track, even if a request repeats the same song.
        return [{**seg, "track": self._row_to_track(tracks.get(seg["track_id"]))} for seg in segments]

    @staticmethod
    def _queued(channel: str, excluding: Sequence[str] = ()) -> tuple[str, tuple[str, ...]]:
        """The same surviving queue for ownership and reserved airtime."""
        where = "WHERE channel=? AND status=?"
        args: tuple[str, ...] = (channel, SegmentStatus.QUEUED.value)
        if excluding:
            where += " AND id NOT IN (SELECT value FROM json_each(?))"
            args += (json.dumps(excluding),)
        return where, args

    @contextmanager
    def observe_queue(self, channel: str) -> Iterator[tuple[frozenset[str], Iterator[dict]]]:
        """Read membership and the inspected prefix in one SQLite snapshot, without catalog hydration."""
        cid = slug(channel, "channel")
        self.db.execute("SAVEPOINT clock_queue")
        try:
            where, args = self._queued(cid)
            ids = frozenset(row[0] for row in self.db.execute("SELECT id FROM segments " + where, args))
            if not ids:
                yield ids, iter(())
                return
            with self.playout_queue(cid) as segments:
                yield ids, segments
        finally:
            self.db.execute("RELEASE SAVEPOINT clock_queue")

    def _ordered_queue(self, channel: str, *, limit: int | None = None, offset: int = 0,
                       only_ids: tuple[str, ...] | None = None) -> sqlite3.Cursor:
        cid = slug(channel, "channel")
        subset = "AND s.id IN (SELECT value FROM json_each(?))" if only_ids is not None else ""
        params = (json.dumps(only_ids),) if only_ids is not None else ()
        # An accepted reply ready by the end of its question shares that
        # question's place, before the song. A later reply keeps its own
        # place, so it cannot split another DJ's introduction and track.
        # Use the exact ask, since a thread can have several pending turns.
        # After an upgrade an older player may already have moved past it.
        # Only insertion order distinguishes consecutive admissions with
        # identical timestamps. The question is always inserted before its reply.
        page = "" if limit is None else "LIMIT ? OFFSET ?"
        bounds = () if limit is None else (limit, offset)
        return self.db.execute(
            f"""
            SELECT s.* FROM segments s
            LEFT JOIN panel_asks a ON s.is_panel = 1 AND a.reply_segment_id = s.id
                AND a.channel = s.channel AND a.state = ?
            LEFT JOIN segments q ON q.id = a.ask_segment_id AND q.channel = s.channel
                AND (q.status IN (?, ?) OR (q.status = ? AND q.id = COALESCE(
                    (SELECT json_extract(value, '$[0]') FROM meta WHERE key='playout_tail:' || s.channel),
                    (SELECT id FROM segments WHERE channel = ? AND started_at IS NOT NULL
                     ORDER BY started_at DESC, rowid DESC LIMIT 1)
                )))
                AND (q.ends_at IS NULL OR s.created_at <= q.ends_at)
            WHERE s.channel = ? AND s.status = ? {subset}
            ORDER BY (s.id = (SELECT value FROM meta WHERE key=?)) DESC,
                     COALESCE(q.rowid, s.rowid), s.rowid
            {page}
            """,
            (AskState.ANSWERED.value, SegmentStatus.QUEUED.value, SegmentStatus.PLAYING.value,
             SegmentStatus.FINISHED.value, cid, cid, SegmentStatus.QUEUED.value, *params,
             f"panel_reserve_song:{cid}", *bounds),
        )

    def queued_ownership(self, channel: str, *, excluding: Sequence[str] = ()) -> list[dict]:
        """Read the queue in admission order without audio, text or track metadata."""
        where, args = self._queued(slug(channel, "channel"), excluding)
        rows = self.db.execute(
            f"""SELECT id, kind, programme_key, created_at, speaker, is_panel, thread_id, status
                FROM segments {where} ORDER BY rowid""", args,
        )
        return [dict(row) for row in rows]

    def next_queued(self, channel: str = "main") -> dict | None:
        return next(iter(self.queued_segments(channel, limit=1)), None)

    def start_segment(self, seg_id: str, now: float, *, until: float | None = None,
                      fill: FillSource | None = None) -> dict | None:
        with self.transaction():
            row = self.db.execute(
                "SELECT channel, duration, status, kind, speaker, is_panel, programme_key FROM segments WHERE id = ?",
                (seg_id,),
            ).fetchone()
            if row is None or row["status"] != SegmentStatus.QUEUED.value:
                return None
            if fill is not None and (row["speaker"] != "station" or not (
                    row["kind"] == SegmentKind.SPOT
                    or (fill == FillSource.STANDBY and row["kind"] == SegmentKind.TRACK))):
                raise ValueError("Only station spots or automatic songs can fill a gap")
            ends_at = now + max(1.0, float(row["duration"]))
            if until is not None:
                if until <= now:
                    return None
                ends_at = min(ends_at, until)
            # Read before advancing the clock, including the legacy lookup
            # for stations without a saved playout tail.
            previous = self._last_start(row["channel"])
            heard = self._theme_played(row["channel"], row["programme_key"], previous)
            try:
                cur = self.db.execute(
                    "UPDATE segments SET status = ?, started_at = ?, ends_at = ?, station_fill = ?, standby_fill = ?, "
                    "start_seq = (SELECT COALESCE(MAX(start_seq), 0) + 1 FROM segments WHERE start_seq>0) "
                    "WHERE id = ? AND status = ?",
                    (SegmentStatus.PLAYING.value, now, ends_at,
                     int(fill == FillSource.STATION), int(fill == FillSource.STANDBY), seg_id, SegmentStatus.QUEUED.value),
                )
            except sqlite3.IntegrityError:
                return None
            if cur.rowcount != 1:
                return None
            # The next presenter line returns the floor to the programme. Station IDs
            # may play meanwhile, including across a restart or a wall-clock change.
            if row["kind"] != SegmentKind.SPOT:
                pickup = f"panel_pickup:{row['channel']}"
                if row["is_panel"]:
                    self.set_meta(pickup, seg_id)
                elif row["kind"] == SegmentKind.TRACK:
                    # A song the station chose covers the wait. The presenter's
                    # next line still answers the same guest after it.
                    if row["speaker"] != "station":
                        self.db.execute("DELETE FROM meta WHERE key=?", (pickup,))
                else:
                    self.db.execute(
                        """DELETE FROM meta WHERE key=? AND EXISTS (
                               SELECT 1 FROM panel_asks WHERE reply_segment_id=meta.value AND host=?
                           )""", (pickup, row["speaker"]),
                    )
            # Advance once per aired track, even with no listeners. A rolled-back
            # start, a station break and a receiver poll must not consume a turn.
            if row["kind"] == SegmentKind.TRACK:
                self.set_meta(f"last_track:{row['channel']}", seg_id)
                self.db.execute(
                    """INSERT INTO track_air_credits(segment_id, artist, title)
                       SELECT s.id, t.artist, t.title FROM segments s JOIN tracks t ON t.id=s.track_id
                       WHERE s.id=?""", (seg_id,),
                )
                self.db.execute(
                    """INSERT INTO meta(key, value) VALUES(?, '1')
                       ON CONFLICT(key) DO UPDATE SET value = value + 1""",
                    (f"interval_rotation:{row['channel']}",),
                )
            # Any actual start consumes the previous clip's handoff.
            self.db.execute(
                "DELETE FROM meta WHERE key IN (?, ?)",
                (f"stopped_at:{row['channel']}", f"missed_answer:{row['channel']}"),
            )
            # Only the previous segment has a final cut. Append the announcement
            # time to the existing [start id, theme heard] pair in playout order.
            elapsed = self._announcement_seconds(previous, row["programme_key"], now)
            self.db.execute(
                """INSERT INTO meta(key,value) VALUES(?,json_array(?,?,?))
                   ON CONFLICT(key) DO UPDATE SET value=excluded.value""",
                (f"break_music:{row['channel']}", seg_id, int(heard), elapsed),
            )
            # A prepared answer can jump ahead of an earlier admission. A
            # wall-clock correction can also reverse started_at. Record the
            # actual start and its two possible handoffs in this transaction.
            self.db.execute(
                """INSERT INTO meta(key, value) VALUES (?1, json_array(?2))
                   ON CONFLICT(key) DO UPDATE SET value=json_array(
                       ?2, json_extract(value, '$[0]'), json_extract(value, '$[1]'))""",
                (f"playout_tail:{row['channel']}", seg_id),
            )
            self.db.execute(
                """UPDATE newsroom_items SET status='aired', updated_at=?
                     WHERE aired_segment_id=? AND status='queued'""", (now, seg_id),
            )
            self.db.execute(
                """UPDATE listener_requests SET status=?, handled_by=?, updated_at=?
                   WHERE reply_segment_id=? AND status=?""",
                (RequestStatus.PLAYED.value if row["kind"] == SegmentKind.TRACK else RequestStatus.REPLIED.value,
                 row["speaker"], now, seg_id, RequestStatus.PENDING.value),
            )
        return self.get_segment(seg_id)

    def heard_song(self, segment_id: str) -> float | None:
        """The first tick past this song's onset. Retain only one witness per channel."""
        row = self.db.execute(
            """SELECT json_extract(value,'$[1]') FROM segments s JOIN meta ON key='heard_song:' || s.channel
               WHERE s.id=? AND json_extract(value,'$[0]')=s.id""", (segment_id,),
        ).fetchone()
        return row[0] if row else None

    def observe_song(self, segment: dict, now: float) -> bool:
        if segment["kind"] == SegmentKind.TRACK:
            onset = segment["started_at"]
        else:
            if not (issued := self.issued_music(segment["id"])):
                return False
            onset, _ = issued
        if now <= onset:
            return False
        channel, sid = segment["channel"], segment["id"]
        if self.heard_song(sid) is None:
            self.set_meta(f"heard_song:{channel}", json.dumps([sid, now]))
        return True

    def finish_segment(self, seg_id: str, status: SegmentStatus = SegmentStatus.FINISHED, now: float | None = None,
                       *, reading_end: ReadingEnd | None = None):
        ts = time.time() if now is None else now
        with self.transaction():
            if reading_end is not None:
                self.db.execute("UPDATE reading_plays SET end_reason=? WHERE segment_id=? AND end_reason IS NULL",
                                (reading_end.value, seg_id))
            if status in (SegmentStatus.SKIPPED, SegmentStatus.CANCELLED, SegmentStatus.FAILED):
                if (heard := self.heard_song(seg_id)) is not None:
                    ts = max(ts, heard)
                self.db.execute(
                    # A delayed skip or stop cannot make a withdrawn song audible.
                    """UPDATE segments SET status = ?, ends_at = CASE
                           WHEN ends_at < ? AND EXISTS (
                               SELECT 1 FROM interludes i WHERE i.segment_id=segments.id AND i.music_at>=segments.ends_at
                           ) THEN ends_at ELSE ? END WHERE id = ?""",
                    (status.value, ts, ts, seg_id),
                )
                # A cancelled follow-up never gave its guest a chance to
                # answer. Close the invitation before the timeout sweep.
                if status == SegmentStatus.CANCELLED and (ask := self.question_for_segment(seg_id)):
                    self._withdraw_question(ask["id"], "question_cancelled", ts)
            else:
                self.db.execute(
                    "UPDATE segments SET status = ?, ends_at = COALESCE(ends_at, ?) WHERE id = ?",
                    (status.value, ts, seg_id),
                )
            self._settle_reading_plays()

    def reconcile_orphaned_playing(self, now: float) -> int:
        """Close out expired or corrupt PLAYING segments left behind by a previous crash."""
        with self.transaction():
            cur1 = self.db.execute(
                """UPDATE segments SET status = CASE WHEN EXISTS (
                       SELECT 1 FROM interludes i WHERE i.segment_id=segments.id AND i.music_at>=segments.ends_at
                   ) THEN ? ELSE ? END WHERE status=? AND started_at IS NOT NULL AND ends_at<=?""",
                (SegmentStatus.SKIPPED.value, SegmentStatus.FINISHED.value, SegmentStatus.PLAYING.value, now),
            )
            cur2 = self.db.execute(
                "UPDATE segments SET status = ?, ends_at = ? WHERE status = ? AND (started_at IS NULL OR ends_at IS NULL)",
                (SegmentStatus.FAILED.value, now, SegmentStatus.PLAYING.value),
            )
            self._settle_reading_plays()
            return cur1.rowcount + cur2.rowcount

    # ---- Readings ----

    def _settle_reading_plays(self):
        """Give every reading whose segment has ended the reason its status implies.

        Only an explicit reason passed to finish_segment can mark a skip as read.
        A pause, stop or programme cut also leaves `skipped`, so it reads again.
        """
        self.db.execute(
            """UPDATE reading_plays SET end_reason = (
                   SELECT CASE s.status WHEN ? THEN ? WHEN ? THEN ? ELSE ? END
                     FROM segments s WHERE s.id = reading_plays.segment_id)
               WHERE end_reason IS NULL
                 AND (SELECT status FROM segments WHERE id = reading_plays.segment_id) NOT IN (?, ?)""",
            (SegmentStatus.FINISHED.value, ReadingEnd.FINISHED.value,
             SegmentStatus.FAILED.value, ReadingEnd.FAILED.value, ReadingEnd.CUT.value,
             SegmentStatus.QUEUED.value, SegmentStatus.PLAYING.value),
        )

    def interrupt_open_readings(self, now: float) -> int:
        """At boot, before ordinary recovery: a reading cut off by the restart reads again."""
        with self.transaction():
            open_rows = [r["segment_id"] for r in self.db.execute(
                "SELECT segment_id FROM reading_plays WHERE end_reason IS NULL")]
            for seg_id in open_rows:
                self.db.execute("UPDATE reading_plays SET end_reason=? WHERE segment_id=?",
                                (ReadingEnd.INTERRUPTED.value, seg_id))
                self.db.execute("UPDATE segments SET status=?, ends_at=? WHERE id=? AND status=?",
                                (SegmentStatus.SKIPPED.value, now, seg_id, SegmentStatus.PLAYING.value))
            return len(open_rows)

    def record_reading_play(self, seg: dict, cue: ReadingCue):
        self.db.execute(
            """INSERT INTO reading_plays(segment_id, channel, book_id, role, sha256, edition, position,
                                          list_position, started_at)
               VALUES (?,?,?,?,?,?,?,?,?)""",
            (seg["id"], seg["channel"], cue.book.id, cue.role.value, cue.piece.sha256, cue.edition,
             cue.position, cue.list_position, seg["started_at"]),
        )

    @staticmethod
    def _reading_row(row: sqlite3.Row) -> ReadingPlay:
        return ReadingPlay(row["segment_id"], row["book_id"], ReadingRole(row["role"]), row["sha256"],
                           row["edition"], row["position"], row["list_position"],
                           ReadingEnd(row["end_reason"]) if row["end_reason"] is not None else None)

    def reading_play(self, seg_id: str) -> ReadingPlay | None:
        row = self.db.execute("SELECT * FROM reading_plays WHERE segment_id=?", (seg_id,)).fetchone()
        return self._reading_row(row) if row else None

    def recent_reading_bodies(self, channel: str) -> tuple[ReadingPlay, ...]:
        """The two latest body plays, newest first: enough to tell a repeated failure.

        A row is written in the transaction that starts its segment, so insertion
        order is airing order even if the wall clock steps back.
        """
        rows = self.db.execute(
            """SELECT * FROM reading_plays WHERE channel=? AND role=?
               ORDER BY rowid DESC LIMIT 2""",
            (slug(channel, "channel"), ReadingRole.BODY.value),
        ).fetchall()
        return tuple(self._reading_row(r) for r in rows)

    def last_presenter_output(self, channel: str, since: float) -> float | None:
        """When the last segment anyone but the station aired since `since` ended. None if there was none."""
        row = self.db.execute(
            """SELECT MAX(ends_at) FROM segments
                WHERE channel = ? AND started_at IS NOT NULL AND started_at >= ? AND speaker != 'station'""",
            (slug(channel, "channel"), since),
        ).fetchone()
        return row[0]

    def latest_reading_play(self, channel: str) -> ReadingPlay | None:
        """The last recording of any role a reading aired here. Insertion order is airing order."""
        row = self.db.execute("SELECT * FROM reading_plays WHERE +channel=? ORDER BY rowid DESC LIMIT 1",
                              (slug(channel, "channel"),)).fetchone()
        return self._reading_row(row) if row else None

    def aired_after(self, channel: str, segment_id: str) -> tuple[AiredSegment, ...]:
        """What started here after this segment, in playout order.

        A segment admitted earlier can start later, and the wall clock can step
        back. Only `start_seq` orders starts.
        """
        # Asked every tick while a break is open: read the starts since then, not the station's history.
        # SQLite seeks to the first lower bound it meets, so the one from the segment comes first;
        # `start_seq>0` only admits the partial index.
        rows = self.db.execute(
            """SELECT s.kind, s.speaker, s.ends_at, p.category, p.purpose
                 FROM segments s INDEXED BY idx_segments_start_seq LEFT JOIN station_plays p ON p.segment_id=s.id
                WHERE s.start_seq>(SELECT start_seq FROM segments WHERE id=?) AND s.start_seq>0 AND s.channel=?
                ORDER BY s.start_seq""", (segment_id, slug(channel, "channel")),
        ).fetchall()
        return tuple(AiredSegment(SegmentKind(r["kind"]), r["speaker"], r["ends_at"], r["category"], r["purpose"])
                     for r in rows)

    def hosted_tracks(self, channel: str, since: float, now: float) -> list[dict]:
        """Songs a presenter played to the end on this channel since `since`, least recently aired first.

        Every station fill and Auto DJ song speaks as the station, including old
        rows that carry no fill mark, so the speaker alone tells a presenter's song.
        """
        rows = self.db.execute(
            """SELECT t.*, MAX(s.started_at) AS last_aired,
                      MAX(s.status = ? AND COALESCE(s.speaker, 'station') != 'station'
                          AND s.ends_at >= s.started_at + s.duration) AS hosted
                 FROM segments s JOIN tracks t ON t.id = s.track_id
                WHERE s.channel = ? AND s.kind = ? AND s.started_at >= ? AND s.started_at <= ?
                GROUP BY t.id HAVING hosted = 1 AND t.seconds > 0
                ORDER BY last_aired, t.id""",
            (SegmentStatus.FINISHED.value, slug(channel, "channel"), SegmentKind.TRACK.value, since, now),
        ).fetchall()
        return [dict(r) for r in rows]

    def last_aired(self, channel: str, now: float) -> dict | None:
        """The segment that started last. One stamped after `now` is from before the clock stepped back."""
        row = self._last_start(slug(channel, "channel"))
        if row is None or row["started_at"] is None or row["started_at"] > now:
            return None
        return {key: row[key] for key in ("id", "programme_key", "status")}

    def reading_measurements(self) -> dict[str, float]:
        try:
            data = json.loads(self.get_meta("reading_durations_v1") or "{}")
        except (ValueError, RecursionError):
            return {}
        return data if isinstance(data, dict) else {}

    def save_reading_measurements(self, lengths: dict[str, float]):
        self.set_meta("reading_durations_v1", json.dumps(lengths, allow_nan=False, sort_keys=True))

    def pending_work_channels(self) -> set[str]:
        rows = self.db.execute(
            """SELECT channel FROM segments WHERE status = ?
               UNION SELECT channel FROM panel_asks WHERE state = ?
               UNION SELECT r.channel FROM meta m JOIN segments r ON r.id=m.value
                     WHERE m.key='panel_pickup:' || r.channel""",
            (SegmentStatus.QUEUED.value, AskState.OPEN.value),
        )
        return {row["channel"] for row in rows}

    def cancel_queued(self, channel: str | None = None) -> int:
        with self.transaction():
            if channel is not None:
                cid = slug(channel, "channel")
                cur = self.db.execute(
                    "UPDATE segments SET status = ? WHERE channel = ? AND status = ?",
                    (SegmentStatus.CANCELLED.value, cid, SegmentStatus.QUEUED.value),
                )
            else:
                cur = self.db.execute(
                    "UPDATE segments SET status = ? WHERE status = ?",
                    (SegmentStatus.CANCELLED.value, SegmentStatus.QUEUED.value),
                )
            return cur.rowcount

    def attach_intro(self, track_segment_id: str, intro_segment_id: str):
        self.db.execute("INSERT INTO track_intros VALUES (?,?)", (track_segment_id, intro_segment_id))

    def song_for_intro(self, channel: str, intro: str) -> tuple[str, str] | None:
        row = self.db.execute(
            """SELECT s.id, s.track_id FROM track_intros t JOIN segments s ON s.id=t.track_segment_id
               WHERE t.intro_segment_id=? AND s.channel=? AND s.status='queued'""", (intro, channel),
        ).fetchone()
        return (row["id"], row["track_id"]) if row else None

    def requested_song_after(self, channel: str, intro_id: str) -> tuple[str, float] | None:
        """Look only at queued songs paired with this introduction on this channel."""
        row = self.db.execute(
            """SELECT s.id, s.duration FROM segments s
               JOIN track_intros t ON t.track_segment_id=s.id
               JOIN listener_requests r ON r.reply_segment_id=s.id AND r.channel=s.channel
               WHERE s.channel=? AND s.status=? AND t.intro_segment_id=? AND r.status=?
               LIMIT 1""",
            (channel, SegmentStatus.QUEUED.value, intro_id, RequestStatus.PENDING.value),
        ).fetchone()
        return (row["id"], row["duration"]) if row else None

    def missing_intro(self, track_segment_id: str) -> bool:
        # Existing independent songs and the operator's direct cue have no pair.
        row = self.db.execute(
            """SELECT s.status, s.started_at FROM track_intros t
               JOIN segments s ON t.intro_segment_id=s.id WHERE t.track_segment_id=?""",
            (track_segment_id,),
        ).fetchone()
        return row is not None and (row["status"] != SegmentStatus.FINISHED or row["started_at"] is None)

    def station_measurements(self) -> dict[str, float]:
        try:
            data = json.loads(self.get_meta("station_durations_v1") or "{}")
        except (ValueError, RecursionError):
            return {}
        return data if isinstance(data, dict) else {}

    def save_station_measurements(self, lengths: dict[str, float]):
        self.set_meta("station_durations_v1", json.dumps(lengths, allow_nan=False, sort_keys=True))

    def opening_available(self, channel, start, end, now, previous_tick, duration):
        """The first clock turn of this slot, possibly behind its timed break."""
        stopped = self.stopped_at(channel)
        if stopped is not None and stopped >= start:
            return False
        row = self.db.execute(
            """SELECT max(CASE WHEN p.slot=?1 AND s.started_at<?5 THEN s.ends_at END) AS booked_end,
                      max(p.slot IS NULL OR s.status<>?2) AS occupied
               FROM segments s LEFT JOIN station_plays p ON p.segment_id=s.id
               WHERE s.channel=?3 AND s.started_at>=?1 AND s.started_at<?4""",
            (start, SegmentStatus.FINISHED, channel, end, start + duration),
        ).fetchone()
        # A delayed first tick can still catch the opening. Once the whole
        # recording would have ended, neither a clock gap nor a restart can
        # revive it. Only a spot begun at the transition moves that window.
        at = row["booked_end"]
        if at is None and (now == start or (previous_tick is not None and previous_tick < start)):
            at = start
        return not row["occupied"] and at is not None and at <= now < at + duration

    def end_music_at(self, segment_id: str, cut: float) -> bool:
        """Commit only an earlier end of the current instrumental, never a speech."""
        return self.db.execute(
            """UPDATE segments SET ends_at=?
                 WHERE id=? AND status='playing' AND started_at<=? AND ends_at>?
                   AND id IN (SELECT segment_id FROM station_plays WHERE segment_id=?
                               AND category IN ('opening','signal','gap'))""",
            (cut, segment_id, cut, cut, segment_id),
        ).rowcount == 1

    def notice_order(self, channel: str, files: list[str]) -> dict[str, None]:
        """Recover the last real start per ordinary notice in the loaded reel."""
        return self._start_order(channel, files, ("bumper", "promo"))

    def ad_order(self, channel: str, files: list[str]) -> dict[str, None]:
        """These ads that have aired here, on the hour or between chapters, longest ago first."""
        return self._start_order(channel, files, ("ad",))

    def _start_order(self, channel: str, files: list[str], categories: tuple[str, ...]) -> dict[str, None]:
        # Seek once per file on first use, even after years of promos.
        rows = self.db.execute(
            """SELECT last.audio_file FROM json_each(?) f
                 JOIN segments last ON last.rowid=(
                    SELECT s.rowid FROM segments s INDEXED BY idx_segments_notice
                    CROSS JOIN station_plays p ON p.segment_id=s.id
                     WHERE s.channel=? AND s.audio_file=f.value AND s.kind='spot' AND s.started_at IS NOT NULL
                       AND p.category IN (SELECT value FROM json_each(?))
                     ORDER BY s.start_seq DESC, s.started_at DESC, s.rowid DESC LIMIT 1)
                ORDER BY last.start_seq, last.started_at, last.rowid""",
            (json.dumps(files), channel, json.dumps(categories)),
        )
        return dict.fromkeys(row["audio_file"] for row in rows)

    def recent_station_starts(self, channel: str, *, music: bool) -> list[str]:
        rows = self.db.execute(
            """SELECT s.audio_file FROM station_plays p JOIN segments s ON s.id=p.segment_id
                LEFT JOIN interludes i ON i.segment_id=s.id
                WHERE p.channel=? AND (p.category IN ('original','gap'))=? AND s.started_at IS NOT NULL
                  AND p.category NOT IN ('handover','opening','signal')
                  -- An ad between chapters takes no turn from the hourly ads.
                  AND NOT (p.category='ad' AND p.slot IS NULL)
                  AND (i.music_at IS NULL OR i.music_at<s.ends_at)
                ORDER BY s.started_at DESC, s.rowid DESC LIMIT 8""", (channel, music),
        ).fetchall()
        return [row["audio_file"] for row in reversed(rows)]

    def interlude_cut_before_music(self, segment_id: str) -> bool:
        return self.db.execute(
            """SELECT 1 FROM interludes i JOIN segments s ON s.id=i.segment_id
                 WHERE i.segment_id=? AND i.music_at>=s.ends_at""", (segment_id,),
        ).fetchone() is not None

    def _last_start(self, channel: str) -> sqlite3.Row | None:
        # Playout order can differ from admission and wall-clock order.
        return self.db.execute(
            """WITH latest(id) AS (
                 SELECT json_extract(value,'$[0]') FROM meta WHERE key='playout_tail:' || ?1
               )
               SELECT s.id,s.programme_key,s.kind,s.started_at,s.ends_at,s.status,p.category,i.music_at,
                      json_extract(m.value,'$[1]') AS before_start,
                      CASE WHEN s.id=(SELECT id FROM latest)
                           THEN coalesce(json_extract(m.value,'$[2]'),0) END AS prior_seconds
               FROM segments s
               LEFT JOIN station_plays p ON p.segment_id=s.id
               LEFT JOIN interludes i ON i.segment_id=s.id
               LEFT JOIN meta m ON m.key='break_music:' || s.channel AND json_extract(m.value,'$[0]')=s.id
               WHERE s.channel=?1 AND s.id=coalesce(
                 (SELECT id FROM latest),
                 (SELECT id FROM segments WHERE channel=?1 AND started_at IS NOT NULL
                  ORDER BY started_at DESC,rowid DESC LIMIT 1))""", (channel,),
        ).fetchone()

    @staticmethod
    def _announcement_seconds(last: sqlite3.Row | None, programme_key: str | None, now: float) -> float:
        # The legacy wall-clock fallback cannot establish what aired last.
        # With a known start but no saved total, count only that one segment.
        if not last or last["programme_key"] != programme_key or last["prior_seconds"] is None:
            return 0.0
        start, end = last["started_at"], last["ends_at"]
        if (last["status"] not in (SegmentStatus.PLAYING, SegmentStatus.FINISHED)
                or start is None or end is None or end <= start):
            return 0.0
        if last["status"] == SegmentStatus.PLAYING:
            if now < start:
                return 0.0
            end = min(end, now)
        if last["category"] in ("ad", "campaign"):
            return last["prior_seconds"]
        if last["category"] in ("bumper", "promo", "traffic", "weather", "signal"):
            return last["prior_seconds"] + (end - start)
        return 0.0

    def announcement_seconds(self, channel: str, programme_key: str, now: float) -> float:
        """Consecutive station speech during this gap, excluding booked spots and silence."""
        return self._announcement_seconds(self._last_start(channel), programme_key, now)

    def break_music_due(self, channel: str, programme_key: str, *, repeat: bool,
                        playing_id: str | None = None, missed_answer: bool = False) -> bool:
        row = self._last_start(channel)
        if missed_answer:
            # A missing reply can skip the opening notice, but a theme
            # already heard in this gap still counts against rotation.
            return repeat or not self._theme_played(channel, programme_key, row)
        if not row or row["started_at"] is None or row["ends_at"] is None:
            return False
        if row["programme_key"] != programme_key or row["category"] not in ("bumper", "promo", "ad", "campaign", "signal"):
            return False
        # A preview may project the natural end of exactly the current notice.
        if playing_id is not None:
            if row["status"] != SegmentStatus.PLAYING or row["id"] != playing_id:
                return False
        elif row["status"] != SegmentStatus.FINISHED:
            return False
        return repeat or not self._theme_played(channel, programme_key, row)

    def _theme_played(self, channel: str, programme_key: str | None, row: sqlite3.Row | None) -> bool:
        if not row or row["programme_key"] != programme_key:
            return False
        # A failed item with no start time cannot establish playback or
        # erase the last audible theme that preceded it.
        if row["started_at"] is not None and row["ends_at"] is not None:
            if row["kind"] != SegmentKind.SPOT and row["ends_at"] > row["started_at"]:
                return False
            if row["music_at"] is not None and row["music_at"] < row["ends_at"]:
                return True
        if row["before_start"] is not None:
            return bool(row["before_start"])
        # A legacy clock kept three starts in actual order. Prefer a decisive
        # entry there before consulting older admissions.
        decisive = """ LEFT JOIN interludes i ON i.segment_id=s.id
                        WHERE s.channel=? AND s.started_at IS NOT NULL
                        AND (s.programme_key IS NOT ? OR (s.kind!='spot' AND s.ends_at>s.started_at)
                             OR i.music_at<s.ends_at) """
        marker = self.db.execute(
            """SELECT s.programme_key, i.music_at < s.ends_at AS heard
               FROM json_each((SELECT value FROM meta WHERE key=?)) tail
               CROSS JOIN segments s ON s.id=tail.value""" + decisive + "ORDER BY tail.key LIMIT 1",
            (f"playout_tail:{channel}", channel, programme_key),
        ).fetchone()
        if marker is None:
            # A theme is inserted at its actual start with an empty queue.
            # Reordering queued voices cannot move one across that boundary.
            marker = self.db.execute(
                "SELECT s.programme_key, i.music_at < s.ends_at AS heard FROM segments s"
                + decisive + "ORDER BY s.rowid DESC LIMIT 1",
                (channel, programme_key),
            ).fetchone()
        return bool(marker and marker["programme_key"] == programme_key and marker["heard"])

    def weather_aired(self, channel: str, expires: float) -> bool:
        # The source timestamp, not the rendered voice or process instance,
        # identifies the edition. Timed advertising slots stay independent.
        return self.db.execute(
            """SELECT 1 FROM station_plays
               WHERE channel=? AND category='weather' AND valid_until>=? LIMIT 1""",
            (channel, expires),
        ).fetchone() is not None

    def traffic_since(self, channel: str, since: float) -> bool:
        # Only a real start, even one followed by a restart, consumes the interval.
        return self.db.execute(
            """SELECT 1 FROM segments s JOIN station_plays p ON p.segment_id=s.id
               WHERE s.channel=? AND s.started_at>? AND p.category='traffic' LIMIT 1""",
            (channel, since),
        ).fetchone() is not None

    def station_play(self, segment_id: str) -> tuple[str, float | None, PlayPurpose] | None:
        """The category, hourly slot and purpose recorded when the station started this segment."""
        row = self.db.execute(
            "SELECT category, slot, purpose FROM station_plays WHERE segment_id=?", (segment_id,),
        ).fetchone()
        return (row["category"], row["slot"], PlayPurpose(row["purpose"])) if row else None

    def intro_of(self, track_segment_id: str) -> str | None:
        """The spoken introduction recorded for a song, if it had one."""
        row = self.db.execute(
            "SELECT intro_segment_id FROM track_intros WHERE track_segment_id=?", (track_segment_id,),
        ).fetchone()
        return row[0] if row else None

    def last_station_slot(self, channel: str) -> float | None:
        return self.db.execute(
            "SELECT max(slot) FROM station_plays WHERE channel=?", (channel,),
        ).fetchone()[0]

    def reserved_seconds(self, channel: str, *, excluding: Sequence[str] = ()) -> float:
        where, args = self._queued(channel, excluding)
        return self.db.execute("SELECT coalesce(sum(duration), 0) FROM segments " + where, args).fetchone()[0]

    def recent_notices(self, channel: str, since: float) -> set[str]:
        """Count starts on the station clock, even if a notice was skipped."""
        return {r[0] for r in self.db.execute(
            """SELECT s.audio_file FROM segments s JOIN station_plays p ON s.id=p.segment_id
                 WHERE s.channel=? AND s.started_at>? AND p.slot IS NULL
                   AND p.category IN ('bumper','promo')""", (channel, since),
        )}

    def recent_timed_starts(self, channel: str, since: float) -> dict[str, float]:
        return dict(self.db.execute(
            """SELECT s.audio_file, max(s.started_at) FROM station_plays p JOIN segments s ON s.id=p.segment_id
                 WHERE p.channel=? AND p.slot IS NOT NULL AND s.started_at>? GROUP BY s.audio_file""",
            (channel, since),
        ))

    def song_start_times(self, channel: str, since: float, until: float) -> list[float]:
        """Boundaries at which the rolling set may change during a spoken lead-in."""
        return [row[0] for row in self.db.execute(
            """SELECT started_at FROM segments
               WHERE channel=? AND kind='track' AND started_at>=? AND started_at<? AND started_at<ends_at
               UNION
               SELECT i.music_at FROM interludes i JOIN segments s ON s.id=i.segment_id
               WHERE s.channel=? AND i.music_at>=? AND i.music_at<? AND i.music_at<s.ends_at
               UNION
               SELECT l.music_at FROM listener_intervals l JOIN segments s ON s.id=l.segment_id
               WHERE s.channel=? AND l.music_at>=? AND l.music_at<?
               UNION
               SELECT s.started_at FROM station_plays p CROSS JOIN segments s ON s.id=p.segment_id
               WHERE p.channel=? AND s.channel=p.channel AND s.started_at>=? AND s.started_at<? AND s.started_at<s.ends_at
                 AND p.category='signal' AND p.purpose='transition'
               ORDER BY 1""", (channel, since, until) * 4,
        )]

    def station_music_since(self, channel: str, since: float, until: float, now: float, *,
                            excerpt_since: float | None = None) -> list[tuple[str, str | None]]:
        # Start from the music indexes. A long-running station has many more
        # notices and voice segments than excerpts in either rotation window.
        rows = self.db.execute(
            """SELECT s.audio_file, p.original_sha256, p.broadcast_sha256 FROM interludes i
               CROSS JOIN segments s ON s.id=i.segment_id JOIN station_plays p ON p.segment_id=i.segment_id
               WHERE i.music_at>=? AND i.music_at<? AND i.music_at<s.ends_at AND s.channel=?
                 AND (s.status!='playing' OR i.music_at<=? OR s.id=(
                     SELECT json_extract(value,'$[0]') FROM meta WHERE key=?))
                 AND (p.category='gap' OR (p.category='original' AND i.music_at>=?))
                 AND s.started_at IS NOT NULL
               UNION
               SELECT s.audio_file, p.original_sha256, NULL FROM station_plays p CROSS JOIN segments s ON s.id=p.segment_id
               WHERE p.channel=? AND s.channel=p.channel AND s.started_at>=? AND s.started_at<? AND s.started_at<s.ends_at
                 AND p.category='signal' AND p.purpose='transition'""",
            (since, until, channel, now, f"heard_song:{channel}",
             since if excerpt_since is None else excerpt_since, channel, since, until),
        )
        return self._rotation_masters(rows)

    @staticmethod
    def _rotation_masters(rows) -> list[tuple[str, str | None]]:
        # One airplay, two ways the same performance could return. Legacy
        # excerpts without a known master still resolve by their verified file.
        return [(name, master) for name, original, broadcast in rows
                for master in ((original, broadcast) if broadcast else (original,))]

    def announced_originals(self, channel: str, now: float) -> list[tuple[str, str | None]]:
        """An introduction holds its song until the music starts or the clip is cut."""
        rows = self.db.execute(
            """SELECT s.audio_file, p.original_sha256, p.broadcast_sha256 FROM segments s
               JOIN interludes i ON i.segment_id=s.id JOIN station_plays p ON p.segment_id=s.id
               WHERE s.channel=? AND s.status='playing' AND p.category IN ('original','gap')
                 AND i.music_at>? AND i.music_at<s.ends_at""", (channel, now),
        )
        return self._rotation_masters(rows)

    def credit_signal_masters(self, verified: dict[str, str]) -> None:
        """Recognise legacy plays by a verified cue filename, which includes its master hash."""
        if not verified:
            return
        rows = self.db.execute(
            """SELECT s.id, s.audio_file FROM station_plays p JOIN segments s ON s.id=p.segment_id
               WHERE p.category='signal' AND p.original_sha256 IS NULL AND s.channel=p.channel"""
        )
        credits = [(verified[name], segment) for segment, name in rows if name in verified]
        if credits:
            with self.transaction():
                self.db.executemany(
                    """UPDATE station_plays SET original_sha256=? WHERE segment_id=?
                       AND category='signal' AND original_sha256 IS NULL""", credits,
                )

    def record_station_play(self, seg: dict, category: str, slot: float | None, expires: float | None,
                            *, original_sha256: str | None = None, broadcast_sha256: str | None = None,
                            purpose: PlayPurpose = PlayPurpose.TRANSITION):
        self.db.execute(
            """INSERT INTO station_plays(segment_id, channel, category, slot, valid_until,
                                         original_sha256, broadcast_sha256, purpose)
               VALUES (?,?,?,?,?,?,?,?)""",
            (seg["id"], seg["channel"], category, slot, expires, original_sha256, broadcast_sha256, purpose.value),
        )

    def issued_music(self, segment_id: str) -> tuple[float, str | None] | None:
        """Issued onset and master. Signals have no spoken introduction."""
        row = self.db.execute(
            """SELECT CASE p.category WHEN 'signal' THEN s.started_at ELSE i.music_at END, p.original_sha256
               FROM station_plays p JOIN segments s ON s.id=p.segment_id
               LEFT JOIN interludes i ON i.segment_id=p.segment_id
               WHERE p.segment_id=? AND ((p.category IN ('original','gap') AND i.music_at IS NOT NULL)
                                     OR (p.category='signal' AND s.started_at IS NOT NULL))""", (segment_id,),
        ).fetchone()
        return (row[0], row[1]) if row else None

    def cut_before_music(self, segment_id: str, now: float) -> None:
        """Keep the first policy cut across polls and restarts. The clock still owns settlement."""
        self.db.execute(
            """UPDATE segments SET ends_at=? WHERE id=? AND status='playing' AND started_at<=? AND ends_at>?
               AND EXISTS (SELECT 1 FROM interludes i WHERE i.segment_id=segments.id AND i.music_at>?)""",
            (now, segment_id, now, now, now),
        )

    def music_offset(self, segment: dict) -> float | None:
        row = self.db.execute("SELECT music_at FROM interludes WHERE segment_id=?", (segment["id"],)).fetchone()
        return row["music_at"] - segment["started_at"] if row else None

    def record_interlude(self, seg_id: str, music_at: float):
        self.db.execute("INSERT INTO interludes(segment_id, music_at) VALUES (?,?)", (seg_id, music_at))

    def playlist(self, channel: str = "main", *, limit: int = 40, before: float | None = None,
                 now: float | None = None) -> list[dict]:
        cid = slug(channel, "channel")
        lim = max(1, min(int(limit), 100))
        ts = time.time() if now is None else now
        # Bound both indexed streams before combining them. Programme history
        # can outlive the audio by years and is read on every host handoff.
        rows = self.db.execute(
            """
            WITH tracks AS (
                SELECT *, NULL AS music_at, started_at AS song_start, rowid AS insertion
                FROM segments WHERE channel = ?1 AND kind = ?2 AND started_at < ?3
                ORDER BY started_at DESC, track_id, rowid LIMIT ?4
            ), originals AS (
                SELECT s.*, i.music_at, i.music_at AS song_start, s.rowid AS insertion
                FROM interludes AS i CROSS JOIN segments AS s ON s.id = i.segment_id
                WHERE i.music_at <= ?5 AND i.music_at < ?3 AND i.music_at < s.ends_at
                  AND s.channel = ?1 AND s.started_at IS NOT NULL
                ORDER BY i.music_at DESC, s.track_id, s.rowid LIMIT ?4
            )
            SELECT * FROM tracks UNION ALL SELECT * FROM originals
            ORDER BY song_start DESC, track_id, insertion LIMIT ?4
            """,
            (cid, SegmentKind.TRACK.value, before if before is not None else float("inf"), lim, ts),
        ).fetchall()
        songs = []
        for row in rows:
            item = self._row_to_segment(row)
            for field in ("song_start", "insertion"):
                item.pop(field)
            if row["music_at"] is not None:
                item["started_at"] = row["music_at"]
                item["duration"] = row["ends_at"] - row["music_at"]
            songs.append(item)
        return songs

    def script_history(
        self,
        channel: str = "main",
        *,
        limit: int = 30,
        before: float | None = None,
        before_id: str | None = None,
        kind: str | None = None,
    ) -> list[dict]:
        """Read newest scripts first. Use the segment ID to continue within ties."""
        cid = slug(channel, "channel")
        lim = max(1, min(int(limit), 100))
        kinds: tuple[str, ...] = (SegmentKind.VOICE.value, SegmentKind.SPOT.value)
        if kind not in (None, "all"):
            if kind not in kinds:
                raise ValueError("kind must be 'all', 'voice', or 'spot'")
            kinds = (kind,)
        query = (
            "SELECT * FROM segments WHERE channel = ? AND kind = ? "
            "AND started_at IS NOT NULL AND TRIM(COALESCE(text, '')) != ''"
        )
        cursor: list[object] = []
        if before_id is not None:
            if before is None or not before_id:
                raise ValueError("before_id requires a timestamp and a non-empty segment ID")
            query += " AND (started_at, id) < (?, ?)"
            cursor.extend((float(before), before_id))
        elif before is not None:
            query += " AND started_at < ?"
            cursor.append(float(before))
        # Merge ordered index ranges. IN across both kinds needs a temporary sort.
        sql = " UNION ALL ".join(query for _ in kinds)
        params = [value for k in kinds for value in (cid, k, *cursor)]
        rows = self.db.execute(
            f"{sql} ORDER BY started_at DESC, id DESC LIMIT ?",
            [*params, lim],
        ).fetchall()
        return [self._row_to_segment(r) for r in rows]

    def finished_voice_ids(self, channel: str) -> list[str]:
        """Certify only the current tail and one adjacent reply, newest first."""
        cid = slug(channel, "channel")
        rows = self.db.execute(
            """SELECT s.id, s.status, s.kind, s.audio_file
               FROM json_each((SELECT value FROM meta WHERE key=?)) AS tail
               CROSS JOIN segments s ON s.id=tail.value
               WHERE s.channel=? AND s.started_at IS NOT NULL AND s.status!=?
               ORDER BY tail.key LIMIT 2""",
            (f"playout_tail:{cid}", cid, SegmentStatus.PLAYING),
        )
        barrier = self.get_meta(f"stopped_voice:{cid}")
        allowed = []
        for row in rows:
            # Never bridge a song, skip, withdrawn reply or explicit stop.
            if (row["status"] != SegmentStatus.FINISHED or not row["audio_file"]
                    or row["kind"] not in (SegmentKind.VOICE, SegmentKind.SPOT)
                    or row["id"] == barrier):
                break
            name = row["audio_file"]
            try:
                if Path(name).name != name or not stat.S_ISREG((self.audio_dir / name).lstat().st_mode):
                    break
            except OSError:
                break
            allowed.append(row["id"])
        return allowed

    def stop_handoff(self, channel: str):
        if previous := self.finished_voice_ids(channel):
            self.set_meta(f"stopped_voice:{channel}", previous[0])

    def recent_segments(self, channel: str = "main", limit: int = 10) -> list[dict]:
        cid = slug(channel, "channel")
        # History and handover used to visit equal airtimes in channel/status
        # index order. Keep that order even when SQLite uses a time index.
        rows = self.db.execute(
            """
            SELECT * FROM segments
            WHERE channel = ? AND status IN (?, ?, ?)
            ORDER BY COALESCE(started_at, created_at) DESC, status, created_at, id LIMIT ?
            """,
            (
                cid,
                SegmentStatus.PLAYING.value,
                SegmentStatus.FINISHED.value,
                SegmentStatus.SKIPPED.value,
                max(1, min(int(limit), 50)),
            ),
        ).fetchall()
        return [self._row_to_segment(r) for r in rows]

    # Use the artist prefix of idx_tracks_song once per artist, then test
    # each candidate against the set of pairs, not once per prior start.
    _TRACKS_WITH_CREDITS = """
        SELECT t.id FROM tracks t
        WHERE t.artist COLLATE NOCASE IN (SELECT artist FROM credits)
          AND (t.artist COLLATE NOCASE, radio_rotation_title(t.title) COLLATE NOCASE)
               IN (SELECT artist, title FROM credits)
    """

    def same_song_ids(self, ids: set[str]) -> set[str]:
        """Group artist/title credits for rotation only, never for playback rights."""
        if not ids:
            return set()
        rows = self.db.execute(
            """WITH credits(artist,title) AS (
                 SELECT t.artist, radio_rotation_title(t.title)
                   FROM json_each(?) wanted JOIN tracks t ON t.id=wanted.value
                   WHERE t.artist<>'' AND t.title<>''
               )""" + self._TRACKS_WITH_CREDITS, (json.dumps(sorted(ids)),),
        )
        return ids.union(r[0] for r in rows)

    def used_uploads(self, channel: str, since: float, until: float, used: set[str],
                     uploads: dict[str, dict]) -> set[str]:
        """Check previews independently against today's credits without publishing any of them."""
        credits = {tid: [t["artist"], t["title"]] for tid, t in uploads.items()}
        matches = self.db.execute(
            """WITH taken(artist,title) AS (
                   SELECT t.artist, t.title FROM json_each(?) ids JOIN tracks t ON t.id=ids.value
                   UNION ALL
                   SELECT c.artist, c.title FROM segments s JOIN track_air_credits c ON c.segment_id=s.id
                   WHERE s.channel=? AND s.kind='track' AND s.started_at>=? AND s.started_at<?
                     AND s.started_at<s.ends_at
               )
               SELECT u.key FROM json_each(?) u
               WHERE (json_extract(u.value,'$[0]') COLLATE NOCASE,
                      radio_rotation_title(json_extract(u.value,'$[1]')) COLLATE NOCASE)
                 IN (SELECT artist, radio_rotation_title(title) FROM taken WHERE artist<>'' AND title<>'')""",
            (json.dumps(sorted(used)), channel, since, until, json.dumps(credits)),
        )
        return {r[0] for r in matches}

    def last_track_starts(self, channel: str, ids: Iterable[str] | None = None) -> dict[str, float]:
        """When each recording (or each one of `ids`) last started on this channel, whoever chose it."""
        only = "" if ids is None else "AND track_id IN (SELECT value FROM json_each(?))"
        args = (slug(channel, "channel"),) if ids is None else (slug(channel, "channel"), json.dumps(sorted(ids)))
        return dict(self.db.execute(
            f"""SELECT track_id, max(started_at) FROM segments
                WHERE channel=? AND kind='track' AND track_id IS NOT NULL {only} AND started_at IS NOT NULL
                GROUP BY track_id""", args,
        ).fetchall())

    def aired_tracks(self, channel: str, since: float, until: float, *, replacing: str | None = None) -> set[str]:
        """All aired IDs plus releases matching the credits at the actual start."""
        rows = self.db.execute(
            """WITH credits(track_id,artist,title) AS (
                   SELECT s.track_id, c.artist, radio_rotation_title(c.title)
                     FROM segments s LEFT JOIN track_air_credits c ON c.segment_id=s.id
                    WHERE s.channel=? AND s.kind='track' AND s.started_at>=? AND s.started_at<?
                      AND s.started_at<s.ends_at
               )
               SELECT track_id FROM credits UNION ALL """ + self._TRACKS_WITH_CREDITS + " AND t.id IS NOT ?",
            (channel, since, until, replacing),
        )
        return {row[0] for row in rows if row[0]}

    def scheduled_tracks(self, channel: str) -> set[str]:
        rows = self.db.execute(
            "SELECT track_id FROM segments WHERE channel=? AND kind='track' AND status IN ('queued','playing')",
            (channel,),
        )
        return {r[0] for r in rows if r[0]}

    def recently_played_track_ids(self, channel: str = "main", *, hours: float = 12.0, now: float | None = None) -> set[str]:
        cid = slug(channel, "channel")
        cutoff = (time.time() if now is None else now) - hours * 3600.0
        # The queue has no time limit. Read it independently of the recent
        # airtime range and let the result set deduplicate overlapping tracks.
        rows = self.db.execute(
            """
            SELECT track_id FROM segments
            WHERE channel = ?1 AND kind = ?2 AND status IN (?3, ?4)
            UNION ALL
            SELECT track_id FROM segments
            WHERE channel = ?1 AND kind = ?2 AND started_at >= ?5
            """,
            (cid, SegmentKind.TRACK.value, SegmentStatus.QUEUED.value, SegmentStatus.PLAYING.value, cutoff),
        )
        return {r["track_id"] for r in rows if r["track_id"]}

    def count_segments(self, status: SegmentStatus, channel: str | None = None) -> int:
        if channel is not None:
            cid = slug(channel, "channel")
            row = self.db.execute(
                "SELECT COUNT(*) AS c FROM segments WHERE channel = ? AND status = ?",
                (cid, status.value),
            ).fetchone()
        else:
            row = self.db.execute(
                "SELECT COUNT(*) AS c FROM segments WHERE status = ?",
                (status.value,),
            ).fetchone()
        return int(row["c"]) if row else 0

    def active_channels_count(self) -> int:
        row = self.db.execute(
            "SELECT COUNT(DISTINCT channel) AS c FROM segments WHERE status = ?",
            (SegmentStatus.PLAYING.value,),
        ).fetchone()
        return int(row["c"]) if row else 0

    # ---- Panel Dialogue Turns ----

    def create_panel_ask(
        self,
        *,
        ask_segment_id: str,
        guest: str,
        prompt: str,
        review_before_air: bool = False,
        now: float | None = None,
    ) -> dict:
        ts = time.time() if now is None else now
        with self.transaction():
            question = self.db.execute(
                """SELECT channel, speaker, thread_id FROM segments
                   WHERE id=? AND kind=? AND is_panel=0 AND speaker IS NOT NULL AND thread_id IS NOT NULL""",
                (ask_segment_id, SegmentKind.VOICE),
            ).fetchone()
            if question is None:
                raise ValueError("Panel invitations require a host voice segment in a conversation")
            cid, host, tid = question
            row = self.db.execute(
                "SELECT COALESCE(MAX(turn_index), 0) AS m FROM panel_asks WHERE thread_id = ?",
                (tid,),
            ).fetchone()
            turn_index = int(row["m"]) + 1 if row else 1
            ask_id = identity("radio-ask-v2", tid, turn_index, host, guest, ts, os.urandom(8).hex())
            self.db.execute(
                """
                INSERT INTO panel_asks(
                    id, channel, thread_id, host, guest, prompt, turn_index,
                    ask_segment_id, state, created_at, updated_at, reply_review_id
                ) VALUES(?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?)
                """,
                (
                    ask_id, cid, tid, host, guest, prompt, turn_index,
                    ask_segment_id, AskState.OPEN.value, ts, ts,
                    identity("panel-reply-review", ask_id) if review_before_air else None,
                ),
            )
            # An invitation takes priority over an unanswered relief offer,
            # even when another channel made the offer first.
            self.db.execute(
                "UPDATE standby_offers SET state=?, decline_reason='panel_duty', updated_at=? "
                "WHERE relief_host=? AND state=?",
                (StandbyState.CANCELLED.value, ts, guest, StandbyState.OPEN.value),
            )
        return self.get_panel_ask(ask_id)

    def question_for_segment(self, segment_id: str) -> dict | None:
        row = self.db.execute("SELECT * FROM panel_asks WHERE ask_segment_id=?", (segment_id,)).fetchone()
        return dict(row) if row else None

    # Compare admissions within this thread even when clocks tie. A pickup
    # can only refer to answers already submitted when the host queued it.
    # A later retraction of a completed broadcast does not undo its airtime.
    _PANEL_CONTEXT_CURRENT = """
        NOT EXISTS (
            SELECT 1 FROM panel_asks prior
            JOIN segments q ON q.id=prior.ask_segment_id AND q.rowid<line.rowid
                AND q.programme_key IS line.programme_key
            LEFT JOIN segments r ON r.id=prior.reply_segment_id
            WHERE prior.channel=line.channel AND prior.thread_id=line.thread_id
              AND (q.status IN ('cancelled','failed','skipped')
                OR (q.started_at IS NULL AND (prior.state NOT IN ('open','answered') OR q.created_at<:cutoff))
                OR (r.rowid<line.rowid AND (r.status IN ('cancelled','failed','skipped')
                    OR (r.status='queued' AND r.created_at<:cutoff))))
        )
    """

    def panel_context_current(self, segment_id: str, now: float) -> bool:
        # A guest reply belongs to its question, a song to its introduction.
        # Never treat either as a later host turn by its own insertion time.
        return self.db.execute(
            f"""SELECT 1 FROM segments line
                WHERE line.id=COALESCE(
                    (SELECT ask_segment_id FROM panel_asks WHERE reply_segment_id=:id),
                    (SELECT intro_segment_id FROM track_intros WHERE track_segment_id=:id), :id)
                  AND {self._PANEL_CONTEXT_CURRENT}""",
            {"id": segment_id, "cutoff": self.queue_cutoff(now)},
        ).fetchone() is not None

    _PANEL_QUESTION_JOIN = """
        JOIN segments q ON q.id=a.ask_segment_id AND q.channel=a.channel
          AND q.thread_id=a.thread_id AND q.speaker=a.host AND q.kind='voice' AND q.is_panel=0
    """

    def reply_origin_current(self, reply_id: str, now: float, *, starting: bool = False) -> bool:
        """A prepared answer can wait behind its question but cannot air alone."""
        row = self.db.execute(
            f"""SELECT a.state, q.status, q.started_at, q.created_at
               FROM panel_asks a {self._PANEL_QUESTION_JOIN}
               JOIN segments r ON r.id=a.reply_segment_id AND r.channel=a.channel
                 AND r.thread_id=a.thread_id AND r.speaker=a.guest AND r.is_panel=1
               WHERE a.reply_segment_id=?""", (reply_id,),
        ).fetchone()
        if not row or row["state"] != AskState.ANSWERED:
            return False
        if row["status"] == SegmentStatus.QUEUED:
            return not starting and row["created_at"] >= self.queue_cutoff(now)
        return row["started_at"] is not None and row["status"] in (SegmentStatus.PLAYING, SegmentStatus.FINISHED)

    def get_panel_ask(self, ask_id: str) -> dict | None:
        row = self.db.execute("SELECT * FROM panel_asks WHERE id = ?", (ask_id,)).fetchone()
        return dict(row) if row else None

    def panel_invitation(self, installation: str, event: str, guest: str) -> tuple[dict, str] | None:
        """Resolve a host-attested delivery against the original wire, including a receipt in flight."""
        binding = binding_id("panel", guest)
        rows = self.db.execute(
            """SELECT id, binding, return_binding, payload_json FROM signals
               WHERE kind=:kind AND binding=:binding AND reserved=0 AND receipt_id=:event
               UNION ALL
               SELECT id, binding, return_binding, payload_json FROM signals
               WHERE kind=:kind AND binding=:binding AND reserved=0 AND receipt_id IS NULL""",
            {"kind": SignalKind.PANEL_ASK, "binding": binding, "event": event},
        )
        for row in rows:
            wire = row["return_binding"] or row["binding"]
            if webhook_event_id(installation, wire, row["id"]) != event:
                continue
            if wire not in (binding, binding_id("return", guest)):
                return None
            payload = json.loads(row["payload_json"])
            ask = self.get_panel_ask(payload["ask_id"])
            if (not ask or ask["guest"] != guest
                    or row["id"] != self._signal_id(binding, SignalKind.PANEL_ASK, f"ask:{ask['id']}")
                    or any(payload.get(k) != ask[k] for k in ("channel", "thread_id", "guest", "host"))):
                return None
            return ask, wire
        return None

    def completed_panel_return(self, channel: str, ask_id: str, thread: str, now: float,
                               *, reply_id: str | None = None) -> bool:
        """Only the exact guest reply holding the floor can prompt an introduction."""
        ask = self.get_panel_ask(ask_id)
        if not ask or ask["channel"] != channel or ask["thread_id"] != thread:
            return False
        reply = self.get_meta(f"panel_pickup:{channel}")
        if not reply or reply != ask["reply_segment_id"] or (reply_id is not None and reply_id != reply):
            return False
        question = self.get_segment(ask["ask_segment_id"])
        if not question or question["ends_at"] is None or question["ends_at"] > now:
            return False
        segment = self.get_segment(reply)
        # Playout order can identify a new discussion while an earlier
        # answer is still ahead of the corrected wall clock. As before,
        # do not propose a song in that ambiguous interval.
        if segment and self.db.execute(
            """SELECT 1 FROM segments WHERE channel=? AND started_at>? AND programme_key=?
               AND kind='voice' AND is_panel=1 AND status='finished' LIMIT 1""",
            (channel, now, segment["programme_key"]),
        ).fetchone():
            return False
        return bool(segment and segment["status"] == SegmentStatus.FINISHED
                    and segment["ends_at"] is not None and segment["ends_at"] <= now)

    def pending_reply_for(self, channel: str, question_id: str, host: str) -> bool:
        return self.db.execute(
            "SELECT 1 FROM panel_asks WHERE channel = ? AND ask_segment_id = ? AND host = ? AND state = ? LIMIT 1",
            (channel, question_id, host, AskState.OPEN.value),
        ).fetchone() is not None

    def pending_question_ids(self, channel: str) -> list[str | None]:
        rows = self.db.execute(
            "SELECT ask_segment_id FROM panel_asks WHERE channel = ? AND state = ?",
            (channel, AskState.OPEN.value),
        )
        return [row["ask_segment_id"] for row in rows]

    def retire_stale_panel_pickup(self, channel: str, programme: str | None) -> None:
        """A continuous programme can reuse its key after another presenter takes over."""
        self.db.execute(
            """DELETE FROM meta WHERE key=? AND NOT EXISTS (
                   SELECT 1 FROM segments WHERE id=meta.value AND channel=? AND programme_key=?
               )""",
            (f"panel_pickup:{channel}", channel, programme),
        )

    def panel_pickup(self, channel: str, programme: str) -> sqlite3.Row | None:
        """The guest currently holding the mic or waiting for the presenter's return."""
        return self.db.execute(
            """SELECT r.status, r.ends_at, r.started_at, a.id AS ask_id
               FROM meta m JOIN segments r ON r.id=m.value
               JOIN panel_asks a ON a.reply_segment_id=r.id AND a.state='answered'
                 AND a.channel=r.channel AND a.thread_id=r.thread_id AND a.guest=r.speaker
               WHERE m.key=? AND r.channel=? AND r.programme_key=?
                 AND r.is_panel=1 AND r.status IN ('playing','finished')""",
            (f"panel_pickup:{channel}", channel, programme),
        ).fetchone()

    def panel_pickup_pending(self, channel: str, programme: str) -> bool:
        return self.panel_pickup(channel, programme) is not None

    def awaiting_panel_answer(
        self, channel: str, programme: str, cutoff: float, *, can_queue: Callable[[dict], bool],
    ) -> bool:
        """A standalone question reserves its guest's turn. A paired song was already announced."""
        rows = self.db.execute(
            "SELECT q.* " + self._OPEN_PANEL_SQL + """
              AND a.channel=:channel AND q.programme_key=:programme
              AND NOT EXISTS (SELECT 1 FROM track_intros WHERE intro_segment_id=q.id)""",
            {"channel": channel, "programme": programme, "cutoff": cutoff},
        )
        return any(row["status"] != SegmentStatus.QUEUED or can_queue(dict(row)) for row in rows)

    # A queued question has no deadline yet. Reads and writes can arrive
    # between ticks, before the clock records expiry and notifies the host.
    # Unfiltered maintenance reads must still see broken links so the clock
    # can withdraw them. Guest reads and decisions require a usable question.
    _OPEN_PANEL_SQL = f"""
        FROM panel_asks AS a LEFT {_PANEL_QUESTION_JOIN}
        WHERE a.state = 'open'
          AND (:cutoff IS NULL OR q.status = 'queued'
               OR (q.status IN ('playing','finished') AND q.started_at > :cutoff))
    """

    def inbox_panel_asks(
        self, *, channel: str | None, guest: str | None, cutoff_ts: float, ask_id: str | None = None,
    ) -> Iterator[dict]:
        """Offer live questions first. The guest can only page through eligible rows."""
        rows = self.db.execute(
            "SELECT a.* " + self._OPEN_PANEL_SQL + """
               AND (:channel IS NULL OR a.channel=:channel)
               AND (:guest IS NULL OR a.guest=:guest)
               AND (:ask_id IS NULL OR a.id=:ask_id)
               ORDER BY q.status='queued', a.created_at, a.rowid""",
            {"channel": channel, "guest": guest, "cutoff": cutoff_ts, "ask_id": ask_id},
        )
        for row in rows:
            yield dict(row)

    def open_panel_asks(
        self,
        *,
        channel: str | None = None,
        guest: str | None = None,
        host: str | None = None,
        limit: int = 50,
        cutoff_ts: float | None = None,
    ) -> list[dict]:
        query = "SELECT a.* " + self._OPEN_PANEL_SQL
        params: dict[str, object] = {"cutoff": cutoff_ts, "limit": max(1, min(int(limit), 100))}
        if channel is not None:
            query += " AND a.channel = :channel"
            params["channel"] = slug(channel, "channel")
        if guest is not None:
            query += " AND a.guest = :guest"
            params["guest"] = guest
        if host is not None:
            query += " AND a.host = :host"
            params["host"] = host
        rows = self.db.execute(query + " ORDER BY a.created_at ASC LIMIT :limit", params)
        return [dict(r) for r in rows]

    def panel_reply_allowed(self, ask_id: str, question_id: str, cutoff_ts: float) -> bool:
        return self.db.execute(
            "SELECT 1 " + self._OPEN_PANEL_SQL + " AND a.id = :id AND q.id = :question",
            {"cutoff": cutoff_ts, "id": ask_id, "question": question_id},
        ).fetchone() is not None

    def open_panel_guests(
        self, enabled_channels: set[str], cutoff_ts: float, *, current: Callable[[dict], bool] | None = None,
    ) -> set[str]:
        rows = self.db.execute("SELECT a.* " + self._OPEN_PANEL_SQL, {"cutoff": cutoff_ts})
        return {row["guest"] for row in rows if row["channel"] in enabled_channels
                and (current is None or current(dict(row)))}

    def count_open_panel_asks(self, channel: str | None = None) -> int:
        if channel is not None:
            cid = slug(channel, "channel")
            row = self.db.execute(
                "SELECT COUNT(*) AS c FROM panel_asks WHERE channel = ? AND state = ?",
                (cid, AskState.OPEN.value),
            ).fetchone()
        else:
            row = self.db.execute(
                "SELECT COUNT(*) AS c FROM panel_asks WHERE state = ?",
                (AskState.OPEN.value,),
            ).fetchone()
        return int(row["c"]) if row else 0

    def resolve_panel_ask(
        self,
        ask_id: str,
        state: AskState,
        *,
        reply_segment_id: str | None = None,
        decline_reason: str | None = None,
        callout_guest: str | None = None,
        share_for_review: bool = False,
        now: float | None = None,
    ) -> bool:
        """Atomically transition an OPEN panel ask to a terminal state. Returns True iff updated."""
        ts = time.time() if now is None else now
        with self.transaction():
            cur = self.db.execute(
                """
                UPDATE panel_asks
                SET state = ?, reply_segment_id = COALESCE(?, reply_segment_id),
                    decline_reason = COALESCE(?, decline_reason),
                    callout_guest = COALESCE(?, callout_guest),
                    share_for_review = ?, updated_at = ?
                WHERE id = ? AND state = ?
                """,
                (state.value, reply_segment_id, decline_reason, callout_guest, int(share_for_review), ts,
                 ask_id, AskState.OPEN.value),
            )
            return cur.rowcount == 1

    def close_channel_asks(self, channel_id: str, *, reason: str = "channel_closed", now: float | None = None) -> int:
        cid = slug(channel_id, "channel")
        ts = time.time() if now is None else now
        with self.transaction():
            self.db.execute("DELETE FROM meta WHERE key=?", (f"panel_pickup:{cid}",))
            # The idle-playback stop marker is cleared by the next song. Keep
            # the private decisions closed across playback, even on a tied clock.
            last = self.db.execute("SELECT MAX(rowid) FROM segments WHERE channel=?", (cid,)).fetchone()[0]
            if last is not None:
                self.set_meta(f"panel_closed_through:{cid}", str(last))
            cur = self.db.execute(
                "UPDATE panel_asks SET state = ?, decline_reason = ?, updated_at = ? "
                "WHERE channel = ? AND state = ?",
                (AskState.WITHDRAWN.value, reason, ts, cid, AskState.OPEN.value),
            )
            # A stopped conversation must not wake the guest or the presenter.
            # Leave existing delivery receipts intact.
            self.db.execute(
                """UPDATE signals SET terminal_error = 'panel_withdrawn'
                   WHERE delivered_at IS NULL AND terminal_error IS NULL AND kind IN (?, ?)
                     AND json_extract(payload_json, '$.channel') = ?""",
                (SignalKind.PANEL_ASK, SignalKind.PANEL_REPLY, cid),
            )
            return cur.rowcount

    def withdraw_previous_questions(self, channel: str, start: float, now: float) -> None:
        """Close the previous slot's invitations without paging through the inbox."""
        self.db.execute(
            """UPDATE panel_asks SET state=?, decline_reason='programme_changed',
                      share_for_review=0, updated_at=?
               WHERE channel=? AND state=? AND created_at<?""",
            (AskState.WITHDRAWN, now, channel, AskState.OPEN, start),
        )

    def expire_stale_panel_asks(
        self,
        channel_id: str,
        cutoff_ts: float,
        *,
        now: float | None = None,
    ) -> list[dict]:
        """Count the reply window from playout. An inaudible question is withdrawn by the booth."""
        cid = slug(channel_id, "channel")
        ts = time.time() if now is None else now
        with self.transaction():
            rows = self.db.execute(
                f"""
                SELECT a.* FROM panel_asks AS a {self._PANEL_QUESTION_JOIN}
                WHERE a.channel = ? AND a.state = ?
                  AND q.status IN (?, ?) AND q.started_at <= ?
                ORDER BY a.created_at ASC
                """,
                (cid, AskState.OPEN.value, SegmentStatus.PLAYING.value, SegmentStatus.FINISHED.value, float(cutoff_ts)),
            ).fetchall()
            if not rows:
                return []
            ids = [r["id"] for r in rows]
            placeholders = ",".join("?" for _ in ids)
            self.db.execute(
                f"UPDATE panel_asks SET state = ?, decline_reason = ?, updated_at = ? "
                f"WHERE id IN ({placeholders}) AND state = ?",
                (AskState.EXPIRED.value, "timeout", ts, *ids, AskState.OPEN.value),
            )
            self.db.execute(
                f"""UPDATE signals SET terminal_error = 'panel_expired'
                    WHERE delivered_at IS NULL AND terminal_error IS NULL AND kind = ?
                      AND json_extract(payload_json, '$.ask_id') IN ({placeholders})""",
                (SignalKind.PANEL_ASK.value, *ids),
            )
        expired: list[dict] = []
        for r in rows:
            item = dict(r)
            item["state"] = AskState.EXPIRED.value
            item["decline_reason"] = "timeout"
            item["updated_at"] = ts
            expired.append(item)
        return expired

    def previous_panel_answer(self, *, channel: str, thread_id: str, host: str, guest: str,
                              prompt: str | None, words: str, programme: str | None = None,
                              ask_id: str | None = None, before_turn: int | None = None,
                              answer: str | None = None, represented: tuple[str, ...] = ()) -> dict | None:
        """Find a completed exchange beyond the recent conversation window.

        An editor can use the private prompt or reopen a pinned question by ID.
        For the live conversation, compare only spoken lines and look strictly
        before the turn being discussed. Never return withdrawn or cut speech.
        """
        row = self.db.execute(
            """SELECT a.id AS ask_id, a.turn_index, q.text AS question, r.text AS answer,
                      q.started_at AS asked_at, r.started_at AS answered_at
               FROM panel_asks a
               JOIN segments q ON q.id=a.ask_segment_id AND q.channel=a.channel
                 AND q.thread_id=a.thread_id AND q.speaker=a.host AND q.is_panel=0
                 AND q.kind='voice' AND q.status='finished'
               JOIN segments r ON r.id=a.reply_segment_id AND r.channel=a.channel
                 AND r.thread_id=a.thread_id AND r.speaker=a.guest AND r.is_panel=1
                 AND r.kind='voice' AND r.status='finished' AND r.programme_key=q.programme_key
               WHERE a.channel=:channel AND a.thread_id=:thread AND a.host=:host AND a.guest=:guest
                 AND (:before_turn IS NULL OR a.turn_index<:before_turn)
                 AND (a.prompt=:prompt OR q.text=:words OR r.text=:answer)
                 AND (a.id=:ask OR (:ask IS NULL AND q.programme_key=:programme))
                 AND a.state='answered' AND q.started_at IS NOT NULL AND r.started_at IS NOT NULL
                 AND (r.start_seq,r.started_at)>=(q.start_seq,q.started_at)
                 AND NOT (q.id IN (SELECT value FROM json_each(:represented))
                      AND r.id IN (SELECT value FROM json_each(:represented)))
                 AND NULLIF(TRIM(q.audio_file),'') IS NOT NULL AND NULLIF(TRIM(r.audio_file),'') IS NOT NULL
                 AND q.text IS NOT NULL AND r.text IS NOT NULL
               ORDER BY a.turn_index DESC LIMIT 1""",
            dict(channel=channel, thread=thread_id, host=host, guest=guest, prompt=prompt,
                 words=words, programme=programme, ask=ask_id, before_turn=before_turn, answer=answer,
                 represented=json.dumps(represented)),
        ).fetchone()
        return dict(row) if row else None

    def thread_meta(self, thread_id: str) -> dict | None:
        # Keep the latest turn visible even if it lost its question. Falling
        # back to an earlier turn would authorize a different conversation.
        row = self.db.execute(
            f"""SELECT a.channel, a.host, a.guest, q.id AS ask_segment_id, a.reply_segment_id, a.state
                FROM panel_asks a LEFT {self._PANEL_QUESTION_JOIN}
                WHERE a.thread_id = ? ORDER BY a.turn_index DESC LIMIT 1""",
            (thread_id,),
        ).fetchone()
        return dict(row) if row else None

    def thread_participants(self, thread_id: str, *, invitation: str) -> list[str]:
        rows = self.db.execute(
            """SELECT a.host, a.guest FROM panel_asks a
               LEFT JOIN segments r ON r.id=a.reply_segment_id AND r.channel=a.channel
               WHERE a.thread_id=? AND (a.id=? OR (a.state='answered' AND r.started_at IS NOT NULL))
               ORDER BY a.turn_index ASC""", (thread_id, invitation),
        ).fetchall()
        seen: list[str] = []
        for r in rows:
            for participant in (r["host"], r["guest"]):
                if participant and participant not in seen:
                    seen.append(participant)
        return seen

    def prepared_panel_decisions(self, channel: str, host: str, programme: str, now: float,
                                 *, ask_id: str | None = None) -> list[dict]:
        """Recover decisions from the current booth even after Patchbay acknowledged the wake."""
        rows = self.db.execute(
            f"""SELECT a.id AS ask_id, a.thread_id, a.guest, a.updated_at AS decided_at,
                      CASE a.state WHEN 'answered' THEN 'accept' ELSE 'decline' END AS decision
               FROM panel_asks a
               JOIN segments line ON line.id=a.ask_segment_id AND line.channel=a.channel
                 AND line.speaker=a.host AND line.thread_id=a.thread_id
               LEFT JOIN segments r ON r.id=a.reply_segment_id AND r.channel=a.channel
                 AND r.speaker=a.guest AND r.thread_id=a.thread_id AND r.programme_key=line.programme_key
               WHERE a.host=:host AND a.channel=:channel AND line.programme_key=:programme
                 AND line.started_at IS NULL AND line.created_at>=:cutoff AND line.rowid>:closed
                 AND (:stopped IS NULL OR line.created_at>:stopped) AND (:id IS NULL OR a.id=:id)
                 AND ((a.state='declined' AND line.status IN ('queued','cancelled'))
                   OR (a.state='answered' AND line.status='queued' AND r.status='queued'))
                 AND {self._PANEL_CONTEXT_CURRENT}
               ORDER BY a.updated_at DESC, a.rowid DESC LIMIT 20""",
            {"host": host, "channel": channel, "programme": programme, "cutoff": self.queue_cutoff(now),
             "closed": int(self.get_meta(f"panel_closed_through:{channel}", "0")),
             "stopped": self.stopped_at(channel), "id": ask_id},
        )
        return [{**row, "prepared": True} for row in rows]

    def latest_panel_callout(
        self,
        channel: str,
        *,
        host: str | None = None,
        since: float | None = None,
    ) -> dict | None:
        """Return the latest unfulfilled typed panelist callout on this channel, if any."""
        cid = slug(channel, "channel")
        clauses = ["channel = ?", "state = ?", "callout_guest IS NOT NULL"]
        params: list = [cid, AskState.ANSWERED.value]
        if host is not None:
            clauses.append("host = ?")
            params.append(handle(host))
        if since is not None:
            clauses.append("updated_at >= ?")
            params.append(float(since))
        row = self.db.execute(
            f"""
            SELECT id, thread_id, host, guest, callout_guest, turn_index, updated_at,
                   (SELECT rowid FROM segments WHERE id = panel_asks.reply_segment_id) AS reply_order
            FROM panel_asks
            WHERE {' AND '.join(clauses)}
              AND NOT EXISTS (
                  SELECT 1 FROM panel_asks newer
                  WHERE newer.thread_id = panel_asks.thread_id
                    AND newer.channel = panel_asks.channel
                    AND newer.turn_index > panel_asks.turn_index
              )
            ORDER BY updated_at DESC, reply_order DESC, turn_index DESC LIMIT 1
            """,
            params,
        ).fetchone()
        if row is None:
            return None
        # Superseded if ANY later panel ask was created on this channel (same or different thread)
        later_ask = self.db.execute(
            """
            SELECT 1 FROM panel_asks
            WHERE channel = ? AND id != ? AND created_at > ?
            LIMIT 1
            """,
            (cid, row["id"], float(row["updated_at"])),
        ).fetchone()
        if later_ask is not None:
            return None
        # Follow queue admission order even for tied clocks and an intro's offset song.
        # Older replies without a linked segment still use the decision time.
        later_host_or_track = self.db.execute(
            """
            SELECT 1 FROM segments
            WHERE channel = ? AND COALESCE(rowid > ?, created_at > ?)
              AND (kind = ? OR (kind = ? AND is_panel = 0))
            LIMIT 1
            """,
            (cid, row["reply_order"], float(row["updated_at"]), SegmentKind.TRACK.value, SegmentKind.VOICE.value),
        ).fetchone()
        if later_host_or_track is not None:
            return None
        return {
            "ask_id": row["id"],
            "thread_id": row["thread_id"],
            "host": row["host"],
            "called_by": row["guest"],
            "callout_guest": row["callout_guest"],
            "turn_index": int(row["turn_index"]),
            "answered_at": float(row["updated_at"]),
        }

    def preceding_reply_end(self, ask: dict, programme: str, now: float) -> float | None:
        """Return the end of the immediately preceding pair in this broadcast, once aired."""
        row = self.db.execute(
            f"""SELECT r.ends_at FROM panel_asks a {self._PANEL_QUESTION_JOIN}
                JOIN segments r ON r.id=a.reply_segment_id AND r.channel=a.channel
                  AND r.thread_id=a.thread_id AND r.speaker=a.guest AND r.is_panel=1
                  AND r.kind='voice' AND r.programme_key=q.programme_key
                WHERE a.channel=? AND a.thread_id=? AND a.host=? AND a.turn_index=?
                  AND q.programme_key=? AND a.state='answered'
                  AND q.status='finished' AND r.status='finished'
                  AND q.started_at IS NOT NULL AND r.started_at IS NOT NULL
                  AND (r.start_seq,r.started_at)>=(q.start_seq,q.started_at) AND r.ends_at<=?""",
            (ask["channel"], ask["thread_id"], ask["host"], ask["turn_index"] - 1,
             programme, now),
        ).fetchone()
        return float(row["ends_at"]) if row else None

    def record_panel_return(self, ask: dict, programme: str) -> None:
        """Capture the song inside the question transaction, before the clock can start a queued track."""
        admitted = ask["created_at"]
        end = self.preceding_reply_end(ask, programme, admitted)
        if end is None:
            return
        # Only the last real start can qualify. A time correction must not
        # revive an older song, and an idle channel needs no history scan.
        track = self.get_meta(f"last_track:{ask['channel']}")
        if not track:
            return
        self.db.execute(
            """INSERT INTO panel_returns(ask_id, track_segment_id)
               SELECT ?, s.id FROM segments s
               JOIN track_intros t ON t.track_segment_id=s.id
               JOIN segments i ON i.id=t.intro_segment_id AND i.channel=s.channel
                 AND i.programme_key=s.programme_key AND i.speaker=s.speaker
               WHERE s.id=? AND s.channel=? AND s.kind='track'
                 AND s.programme_key=? AND s.speaker=? AND s.track_id IS NOT NULL
                 AND s.status IN ('playing','finished') AND s.started_at BETWEEN ? AND ?
                 AND i.thread_id IS s.thread_id AND COALESCE(i.thread_id, (
                     SELECT q.thread_id FROM segments q JOIN panel_asks a ON a.ask_segment_id=q.id
                     WHERE q.channel=i.channel AND q.kind='voice' AND q.programme_key=i.programme_key
                       AND q.started_at<=i.started_at
                     ORDER BY q.started_at DESC, q.rowid DESC LIMIT 1
                 ))=?
                 AND i.kind='voice' AND i.is_panel=0 AND i.status='finished'
                 AND i.started_at>=? AND i.ends_at<=s.started_at
                 AND NOT EXISTS (SELECT 1 FROM panel_returns p WHERE p.track_segment_id=s.id)""",
            (ask["id"], track, ask["channel"], programme, ask["host"], end, admitted, ask["thread_id"], end),
        )

    def panel_return_active(self, ask_id: str) -> bool:
        # A skip or cancellation after admission releases the normal follow-up.
        return self.db.execute(
            """SELECT 1 FROM panel_returns p JOIN segments s ON s.id=p.track_segment_id
               WHERE p.ask_id=? AND s.status IN ('playing','finished')""", (ask_id,),
        ).fetchone() is not None

    def panel_opening(self, channel: str, thread_id: str, *, represented: tuple[str, ...] = ()) -> dict | None:
        """Keep the original exchange available as the recent conversation moves on."""
        row = self.db.execute(
            f"""SELECT a.thread_id, a.host, a.guest, q.text AS question, r.text AS answer
                FROM panel_asks a {self._PANEL_QUESTION_JOIN}
                JOIN segments r ON r.id=a.reply_segment_id AND r.channel=a.channel
                  AND r.thread_id=a.thread_id AND r.speaker=a.guest AND r.is_panel=1
                  AND r.kind='voice' AND r.programme_key IS q.programme_key
                WHERE a.state='answered'
                  AND a.id=(SELECT id FROM panel_asks WHERE channel=? AND thread_id=?
                            ORDER BY turn_index LIMIT 1)
                  AND q.status='finished' AND r.status='finished'
                  AND (r.start_seq,r.started_at)>=(q.start_seq,q.started_at)
                  AND NOT (q.id IN (SELECT value FROM json_each(?3)) AND r.id IN (SELECT value FROM json_each(?3)))
                  AND q.text IS NOT NULL AND r.text IS NOT NULL
                  AND NULLIF(TRIM(q.audio_file),'') IS NOT NULL AND NULLIF(TRIM(r.audio_file),'') IS NOT NULL""",
            (channel, thread_id, json.dumps(represented)),
        ).fetchone()
        return dict(row) if row else None

    def aired_thread_history(self, channel: str, thread_id: str, limit: int, *, voices_only: bool = False) -> list[dict]:
        # A fresh conversation rarely fills the history window. Look up that
        # thread directly to avoid scanning every programme on this channel.
        # A turn cut off on air (skipped) or whose audio never played (failed)
        # may not have been heard, so only playing and finished turns count.
        # panel_recap counts the interrupted ones.
        rows = self.db.execute(
            """
            SELECT * FROM segments INDEXED BY idx_segments_thread
            WHERE thread_id = ? AND channel = ? AND started_at IS NOT NULL
              AND status IN (?, ?) AND (?=0 OR kind='voice')
            ORDER BY start_seq DESC, started_at DESC, rowid DESC LIMIT ?
            """,
            (thread_id, channel, SegmentStatus.PLAYING.value, SegmentStatus.FINISHED.value, voices_only, limit),
        ).fetchall()
        return [self._row_to_segment(r) for r in reversed(rows)]

    def earlier_panel_pairs(self, ask: dict, limit: int) -> list[tuple[dict | None, dict]]:
        """The addressed guest's own answers scheduled before this particular question."""
        rows = self.db.execute(
            """SELECT q.id, r.id FROM panel_asks a
               JOIN segments q ON q.id=a.ask_segment_id AND q.channel=a.channel
                 AND q.thread_id=a.thread_id AND q.speaker=a.host AND q.is_panel=0
               JOIN segments r ON r.id=a.reply_segment_id AND r.channel=a.channel
                 AND r.thread_id=a.thread_id AND r.speaker=a.guest AND r.is_panel=1
                 AND r.programme_key=q.programme_key
               WHERE a.channel=? AND a.thread_id=? AND a.host=? AND a.guest=?
                 AND a.turn_index<? AND a.state='answered' AND r.status='queued'
               ORDER BY a.turn_index DESC LIMIT ?""",
            (ask["channel"], ask["thread_id"], ask["host"], ask["guest"], ask["turn_index"], limit),
        ).fetchall()
        questions = {reply: question for question, reply in rows}
        if not questions:
            return []
        # A prompt reply moves next to its question. A late one can end up
        # behind the follow-up. Use the playout order for the candidate IDs.
        target = ask["ask_segment_id"]
        ids = (*questions, target)
        pairs = []
        for segment in self.queued_segments(ask["channel"], limit=len(ids), only_ids=ids):
            if segment["id"] == target:
                return pairs
            pairs.append((self.get_segment(questions[segment["id"]]), segment))
        return []  # The follow-up left the queue.

    def check_prepared_sources(self, sources: tuple[str, ...], now: float):
        if sources and self.db.execute(
            """SELECT 1 FROM json_each(?) ref LEFT JOIN segments s ON s.id=ref.value
               WHERE s.id IS NULL OR s.status IN ('cancelled','failed','skipped')
                  OR (s.status='queued' AND s.created_at<?) LIMIT 1""",
            (json.dumps(sources), self.queue_cutoff(now)),
        ).fetchone():
            raise ValueError("Earlier prepared reply retired. Read radio_inbox again before answering.")

    def attach_prepared_sources(self, reply_id: str, sources: tuple[str, ...]):
        if sources:
            self.db.execute(
                """INSERT INTO prepared_reply_sources(source_id,reply_id)
                   SELECT s.id, ? FROM json_each(?) ref JOIN segments s ON s.id=ref.value
                   WHERE s.status IN ('queued','playing')""", (reply_id, json.dumps(sources)),
            )

    # ---- Listener Requests & Reactions ----

    def pending_request_tracks(self, channel: str) -> set[str]:
        """Never spend a requested recording as unattended filler."""
        rows = self.db.execute(
            """SELECT DISTINCT track_id FROM listener_requests
               WHERE channel=? AND status=? AND track_id IS NOT NULL""",
            (channel, RequestStatus.PENDING.value),
        )
        return {row["track_id"] for row in rows}

    def has_pending_listener_request(self, channel: str, *, since: float | None = None,
                                     excluding: Sequence[str] = ()) -> bool:
        """Only a surviving queued answer extends an earlier request's priority."""
        where, args = self._queued(channel, excluding)
        return self.db.execute(
            f"""SELECT 1 FROM listener_requests r WHERE r.channel=? AND r.status=?
                 AND (? IS NULL OR r.created_at>=? OR EXISTS (
                     SELECT 1 FROM segments s {where} AND s.id=r.reply_segment_id))
                 LIMIT 1""",
            (channel, RequestStatus.PENDING.value, since, since, *args),
        ).fetchone() is not None

    # Older workers linked requests only at playout. Index the active
    # queue once per read, using the song for pairs and the voice otherwise.
    @staticmethod
    def _unlinked_replies_sql(channel: str | None) -> str:
        index = "idx_segments_queue" if channel is not None else "idx_segments_active"
        scope = "AND seg.channel=?1" if channel is not None else ""
        return f"""
            WITH unlinked AS (
                SELECT r.id AS request_id, seg.id AS segment_id
                  FROM segments seg INDEXED BY {index}
                  CROSS JOIN radio_scripts s ON s.rowid=CASE seg.kind
                      WHEN 'track' THEN (SELECT rowid FROM radio_scripts WHERE track_segment_id=seg.id)
                      WHEN 'voice' THEN (SELECT rowid FROM radio_scripts
                                         WHERE voice_segment_id=seg.id AND track_segment_id IS NULL)
                  END
                  CROSS JOIN radio_script_versions v USING(script_id,revision)
                  CROSS JOIN listener_requests r ON r.id=json_extract(v.copy_json,'$.request_id')
                 WHERE seg.status='queued' {scope}
                   AND s.state='queued' AND s.channel=seg.channel AND r.channel=seg.channel
                   AND r.status='pending' AND r.reply_segment_id IS NULL
                 GROUP BY r.id
                HAVING COUNT(*)=1
            )
        """

    def count_pending_requests(self, channel: str | None = None, *, since: float | None = None) -> int:
        """Count requests requiring attention. Reserved ones still count towards capacity."""
        cid = slug(channel, "channel") if channel is not None else None
        scope = "channel=?1 AND " if cid is not None else ""
        params = (cid,) if cid is not None else ()
        row = self.db.execute(
            self._unlinked_replies_sql(cid) + f"""
               SELECT COUNT(*) AS c FROM listener_requests
               WHERE {scope}status=?
               AND (? IS NULL OR created_at >= ?)
               AND NOT EXISTS (SELECT 1 FROM segments WHERE id=listener_requests.reply_segment_id
                               AND status=?)
               AND id NOT IN (SELECT request_id FROM unlinked)""",
            (*params, RequestStatus.PENDING.value, since, since, SegmentStatus.QUEUED.value),
        ).fetchone()
        return int(row["c"])

    def add_listener_request(
        self,
        *,
        channel: str = "main",
        listener_name: str,
        query_text: str,
        note: str = "",
        track_id: str | None = None,
        max_pending: int = DEFAULT_MAX_PENDING_REQUESTS,
        now: float | None = None,
    ) -> dict:
        cid = slug(channel, "channel")
        ts = time.time() if now is None else now
        req_id = identity("radio-req-v2", cid, listener_name, query_text, ts, os.urandom(8).hex())
        with self.transaction():
            pending = self.db.execute(
                "SELECT COUNT(*) AS c FROM listener_requests WHERE channel = ? AND status = ?",
                (cid, RequestStatus.PENDING.value),
            ).fetchone()["c"]
            if pending >= max_pending:
                raise ValueError("Listener request queue is full for this channel")
            self.db.execute(
                """
                INSERT INTO listener_requests(
                    id, channel, listener_name, query_text, note, track_id,
                    status, created_at, updated_at
                ) VALUES(?, ?, ?, ?, ?, ?, ?, ?, ?)
                """,
                (req_id, cid, listener_name, query_text, note, track_id, RequestStatus.PENDING.value, ts, ts),
            )
        return self.get_listener_request(req_id)

    def get_listener_request(self, req_id: str) -> dict | None:
        row = self.db.execute("SELECT * FROM listener_requests WHERE id = ?", (req_id,)).fetchone()
        if row is None:
            return None
        d = dict(row)
        d["track"] = self.get_track(d["track_id"]) if d.get("track_id") else None
        return d

    def list_listener_requests(
        self,
        *,
        channel: str | None = None,
        status: RequestStatus | None = None,
        limit: int = 40,
        priority_since: float | None = None,
        reserved: set[str] | None = None,
    ) -> list[dict]:
        clauses: list[str] = []
        params: list = []
        if channel is not None:
            clauses.append("channel = ?1")
            params.append(slug(channel, "channel"))
        if status is not None:
            clauses.append("status = ?")
            params.append(status.value)
        where = f"WHERE {' AND '.join(clauses)}" if clauses else ""
        params.extend((json.dumps(sorted(reserved)) if reserved else None, priority_since,
                       max(1, min(int(limit), 100))))
        rows = self.db.execute(
            self._unlinked_replies_sql(channel) + f"""
                SELECT listener_requests.*, COALESCE(
                    (SELECT id FROM segments WHERE id=listener_requests.reply_segment_id AND status='queued'),
                    unlinked.segment_id) AS queued_segment_id
                FROM listener_requests LEFT JOIN unlinked ON unlinked.request_id=listener_requests.id {where}
                ORDER BY CASE WHEN queued_segment_id IS NOT NULL OR id IN (SELECT value FROM json_each(?))
                              THEN 2 WHEN created_at >= ? THEN 0 ELSE 1 END,
                         created_at, listener_requests.rowid LIMIT ?""",
            params,
        ).fetchall()
        tracks = self.tracks_by_id([row["track_id"] for row in rows if row["track_id"]])
        return [{**row, "track": tracks.get(row["track_id"])} for row in rows]

    def has_pending_request(self, channel: str, segment_id: str, *, songs_only: bool = False) -> bool:
        return self.db.execute(
            """SELECT 1 FROM listener_requests WHERE reply_segment_id=? AND channel=? AND status=?
                 AND (NOT ? OR track_id IS NOT NULL) LIMIT 1""",
            (segment_id, channel, RequestStatus.PENDING.value, songs_only),
        ).fetchone() is not None

    def check_listener_request(self, req_id: str, channel: str, track_id: str | None) -> dict:
        req = self.get_listener_request(req_id)
        if not req or req["channel"] != channel:
            raise ValueError("Listener request not found on this channel")
        if track_id and req["track_id"] and track_id != req["track_id"]:
            raise ValueError("Selected track does not match this listener request")
        linked = req["reply_segment_id"]
        if (req["status"] != RequestStatus.PENDING or
                (linked and (self.get_segment(linked) or {}).get("status") == SegmentStatus.QUEUED)):
            raise ValueError("Listener request already queued or handled")
        return req

    def attach_listener_request(self, req_id: str, segment: dict) -> None:
        """Recheck the reservation after synthesis, under the writer lock."""
        with self.transaction():
            self.check_listener_request(req_id, segment["channel"], segment["track_id"])
            self.db.execute(
                "UPDATE listener_requests SET reply_segment_id=? WHERE id=?", (segment["id"], req_id),
            )

    def update_listener_request(
        self,
        req_id: str,
        *,
        status: RequestStatus,
        handled_by: str | None = None,
        reply_segment_id: str | None = None,
        now: float | None = None,
    ) -> bool:
        ts = time.time() if now is None else now
        with self.transaction():
            cur = self.db.execute(
                """
                UPDATE listener_requests
                SET status = ?, handled_by = COALESCE(?, handled_by),
                    reply_segment_id = COALESCE(?, reply_segment_id), updated_at = ?
                WHERE id = ?
                """,
                (status.value, handled_by, reply_segment_id, ts, req_id),
            )
            return cur.rowcount == 1

    def add_reaction(self, channel: str, slot_start: int, kind: ReactionKind) -> dict[str, int]:
        cid = slug(channel, "channel")
        with self.transaction():
            self.db.execute(
                """
                INSERT INTO reactions(channel, slot_start, kind, count) VALUES(?, ?, ?, 1)
                ON CONFLICT(channel, slot_start, kind) DO UPDATE SET count = count + 1
                """,
                (cid, int(slot_start), kind.value),
            )
        return self.reaction_counts(cid, slot_start)

    def reaction_counts(self, channel: str, slot_start: int) -> dict[str, int]:
        cid = slug(channel, "channel")
        counts = {k.value: 0 for k in ReactionKind}
        rows = self.db.execute(
            "SELECT kind, count FROM reactions WHERE channel = ? AND slot_start = ?",
            (cid, int(slot_start)),
        ).fetchall()
        for row in rows:
            if row["kind"] in counts:
                counts[row["kind"]] = int(row["count"])
        return counts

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

    def previous_show_handover(self, channel: str, before_ts: float) -> dict | None:
        """Return the last spoken segment and track before `before_ts` for smooth baton-pass continuity."""
        cid = slug(channel, "channel")
        voice_row = self.db.execute(
            """
            SELECT speaker, speaker_name, text, started_at FROM segments
            WHERE channel = ? AND kind = ? AND status IN (?, ?) AND started_at < ?
              AND is_panel = 0 AND audio_file IS NOT NULL AND speaker != 'station'
              AND (NOT EXISTS (SELECT 1 FROM newsroom_items n WHERE n.aired_segment_id=segments.id)
                   OR EXISTS (SELECT 1 FROM newsroom_host_reads r WHERE r.segment_id=segments.id))
            ORDER BY started_at DESC, status, created_at, id LIMIT 1
            """,
            (cid, SegmentKind.VOICE.value, SegmentStatus.FINISHED.value, SegmentStatus.PLAYING.value, before_ts),
        ).fetchone()
        last_track = self._last_song(cid, -math.inf, before_ts)
        if voice_row is None and last_track is None:
            return None
        return {
            "previous_host": voice_row["speaker"] if voice_row else None,
            "previous_host_name": voice_row["speaker_name"] if voice_row else None,
            "closing_words": (voice_row["text"] or "")[:240] if voice_row else None,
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
        clauses = ["state = ?"]
        params: list = [StandbyState.OPEN.value]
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
            f"SELECT * FROM standby_offers WHERE {' AND '.join(clauses)} ORDER BY created_at ASC LIMIT ?",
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
                UPDATE standby_offers SET state = ?, decline_reason = ?, updated_at = ?
                WHERE state = ? AND expires_at <= ?
                """,
                (StandbyState.EXPIRED.value, "timeout", float(now), StandbyState.OPEN.value, float(now)),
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
                "SELECT DISTINCT relief_host FROM standby_offers WHERE state = ? AND expires_at > ?",
                (StandbyState.OPEN.value, float(now)),
            ).fetchall()
        else:
            rows = self.db.execute(
                "SELECT DISTINCT relief_host FROM standby_offers WHERE state = ?",
                (StandbyState.OPEN.value,),
            ).fetchall()
        return {str(r["relief_host"]) for r in rows if r["relief_host"]}

    # ---- Newsroom Editorial Briefs & Live Spots ----

    def _archive_lead(self, old, now: float, withdraw) -> None:
        """Keep original copy and checks even when the URL gets another edition."""
        item_id = old["item_id"]
        item = self.get_newsroom_item(item_id)
        review = self.db.execute("SELECT * FROM news_editor_picks WHERE item_id=?", (item_id,)).fetchone()
        memberships = list(self.db.execute("SELECT * FROM news_feed_memberships WHERE item_id=?", (item_id,)))
        self.db.execute(
            """INSERT INTO news_corrections(item_id, superseded_at, source_json, review_json, memberships_json)
                   VALUES (?,?,?,?,?)""",
            (item_id, now, json.dumps(item["source"]), json.dumps(dict(review)) if review else None,
             json.dumps([dict(row) for row in memberships])),
        )
        self.db.execute("UPDATE newsroom_items SET status='dismissed', updated_at=? WHERE id=?", (now, item_id))
        if item["aired_segment_id"]:
            self.finish_segment(item["aired_segment_id"], SegmentStatus.CANCELLED, now)
        if withdraw:
            withdraw(item_id, now)

    def _replace_lead(self, old, copies: list[dict], now: float) -> str | None:
        """Only the feeds that actually reported this edition may credit it."""
        item_id = old["item_id"]
        bounds = dict(self.db.execute(
            "SELECT source_id, expires_at FROM news_feed_memberships WHERE item_id=?", (item_id,),
        ))
        bounds[old["source_id"]] = old["expires_at"]
        observed = [{**f, "expires_at": min(f["expires_at"], bounds.get(f["source_id"], f["expires_at"]))}
                    for f in copies]
        observed = [copy for copy in observed if copy["expires_at"] > now]
        if not observed:
            return None
        article = max(observed, key=lambda f: f["expires_at"])
        fresh = self._create_lead(old["channel"], article["title"], now)
        self.db.execute("UPDATE news_corrections SET superseded_by=? WHERE item_id=?", (fresh, item_id))
        self.db.execute("DELETE FROM news_editor_picks WHERE item_id=?", (item_id,))
        self.db.execute("DELETE FROM news_feed_memberships WHERE item_id=?", (item_id,))
        self.db.execute(
            """UPDATE news_sources SET item_id=?, source_id=?, publisher=?, expires_at=?, verified_at=NULL
               WHERE item_id=?""",
            (fresh, article["source_id"], article["publisher"], article["expires_at"], item_id),
        )
        self.db.executemany(
            """INSERT INTO news_feed_memberships(item_id, source_id, publisher, expires_at) VALUES (?,?,?,?)""",
            [(fresh, f["source_id"], f["publisher"], f["expires_at"]) for f in observed],
        )
        return fresh

    def _create_lead(self, channel, title, now):
        return self.create_newsroom_item(
            channel=channel, kind=NewsroomKind.BULLETIN, author="station-wire",
            title=title, body="Unverified headline. Read the source and write your own live update.", now=now,
        )["id"]

    def accept_lead(self, channel: str, article: dict, now: float) -> str | None:
        return self.accept_news_copies(channel, [article], now)[0]

    def accept_news_copies(self, channel: str, copies: list[dict], now: float, *,
                           withdraw=None, complete=True, on_air=True) -> tuple[str | None, bool]:
        """Reconcile one URL before waking anyone. Return new item ID and conflict flag."""
        url = copies[0]["url"]
        times = {copy["published_at"] for copy in copies}
        copies = [c for c in copies if c["published_at"] <= now < c["expires_at"]]
        titles = {" ".join(copy["title"].split()) for copy in copies}
        with self.transaction():
            current = self.db.execute(
                """SELECT s.*, n.status, n.title, c.item_id IS NOT NULL AND c.withdrawn_at IS NULL AS held
                     FROM news_sources s JOIN newsroom_items n ON n.id=s.item_id
                     LEFT JOIN news_corrections c ON c.item_id=s.item_id
                    WHERE s.channel=? AND s.url=?""", (channel, url),
            ).fetchone()
            if not current and (not on_air or not copies):
                return None, False
            if current:
                if not current["held"] and current["status"] not in ("pending", "approved", "queued", "aired"):
                    return None, False
                if current["expires_at"] <= now:
                    return None, False
                times.add(current["published_at"])
                if len(times) == 1 and not copies:
                    return None, False
                if len(times) == len(titles) == 1 and " ".join(current["title"].split()) not in titles:
                    retired = self.db.execute(
                        """SELECT n.title FROM news_corrections c JOIN newsroom_items n ON c.item_id=n.id
                            WHERE n.channel=? AND json_extract(c.source_json, '$.url')=?
                              AND c.superseded_by IS NOT NULL""", (channel, url),
                    )
                    if titles.issubset({" ".join(r[0].split()) for r in retired}):
                        return None, True
                if current["status"] == "aired":
                    # A conflict can arrive between shows or during playout.
                    # Remember it even if a lagging feed later returns old copy.
                    if len(times) != 1 or titles != {" ".join(current["title"].split())}:
                        self.db.execute(
                            "INSERT OR IGNORE INTO news_air_corrections(item_id, corrected_at) VALUES (?,?)",
                            (current["item_id"], now),
                        )
                    return None, False
            else:
                initial = self.db.execute(
                    "SELECT published_at,withdrawn_at,sources_json FROM news_initial_conflicts WHERE channel=? AND url=?",
                    (channel, url),
                ).fetchone()
                if initial:
                    if initial["withdrawn_at"] is not None:
                        return None, False
                    times.add(initial["published_at"])
                    if not complete or len(times) != 1 or len(titles) != 1:
                        known = set(json.loads(initial["sources_json"] or "[]"))
                        observed = {c["source_id"] for c in copies if c["published_at"] == initial["published_at"]}
                        if observed - known:
                            self.db.execute(
                                "UPDATE news_initial_conflicts SET sources_json=? WHERE channel=? AND url=?",
                                (json.dumps(sorted(known | observed)), channel, url),
                            )
                        return None, True
            if len(titles) != 1 or len(times) != 1:
                if not current:
                    self.db.execute(
                        """INSERT INTO news_initial_conflicts(channel,url,published_at,sources_json)
                           VALUES (?,?,?,?)""",
                        (channel, url, min(c["published_at"] for c in copies),
                         json.dumps(sorted({c["source_id"] for c in copies}))),
                    )
                else:
                    if not current["held"]:
                        self._archive_lead(current, now, withdraw)
                    self._remember_feeds(current, copies, now)
                return None, True
            article = copies[0]
            if current is None:
                if initial:
                    self.db.execute("DELETE FROM news_initial_conflicts WHERE channel=? AND url=?", (channel, url))
                fresh = self._create_lead(channel, article["title"], now)
                self.db.execute(
                    """INSERT INTO news_sources(item_id,channel,source_id,publisher,url,published_at,expires_at)
                       VALUES (?,?,?,?,?,?,?)""",
                    (fresh, channel, article["source_id"], article["publisher"], article["url"],
                     article["published_at"], article["expires_at"]),
                )
                current = {**article, "item_id": fresh}
            elif current["held"] or " ".join(current["title"].split()) not in titles:
                if not current["held"]:
                    self._archive_lead(current, now, withdraw)
                if not on_air or not complete:
                    self._remember_feeds(current, copies, now)
                    return None, True
                fresh = self._replace_lead(current, copies, now)
                return fresh, fresh is None
            elif not on_air:
                return None, False
            else:
                fresh = None
            self._remember_feeds(current, copies, now)
            return fresh, False

    def _remember_feeds(self, current, copies, now):
        """Keep the sources of a disputed URL without changing the archived credit.
        A replacement takes its own credit only from feeds carrying the new headline.
        """
        others = [copy for copy in copies if copy["source_id"] != current["source_id"]
                  and copy["published_at"] == current["published_at"]]
        if not others:
            return
        item_id = current["item_id"]
        feeds = [current, *others]
        self.db.executemany(
            """INSERT OR IGNORE INTO news_feed_memberships(item_id,source_id,publisher,expires_at)
                 VALUES (?,?,?,?)""",
            [(item_id, f["source_id"], f["publisher"], f["expires_at"]) for f in feeds],
        )
        self.selected_feed(item_id, current, [f["source_id"] for f in feeds], commit_at=now)

    @staticmethod
    def wire_edition(item: dict) -> str | None:
        wire = item.get("source")
        if not wire:
            return None
        return identity("reviewed-wire", item["channel"], item["title"], wire["url"], wire["published_at"])

    def _select_feed(self, item_id, feed):
        self.db.execute(
            "UPDATE news_sources SET source_id=?,publisher=?,expires_at=? WHERE item_id=?",
            (feed["source_id"], feed["publisher"], feed["expires_at"], item_id),
        )
        self.db.execute(
            """UPDATE segments SET title=? WHERE status='queued' AND id IN (
                 SELECT aired_segment_id FROM newsroom_items WHERE id=?
                 UNION ALL
                 SELECT r.voice_segment_id FROM radio_scripts r
                 JOIN radio_script_versions v USING(script_id,revision)
                 JOIN segments line ON line.id=r.voice_segment_id AND line.status='queued'
                 WHERE json_extract(v.copy_json,'$.newsroom.id')=?
               )""", (feed["publisher"], item_id, item_id),
        )

    def selected_feed(self, item_id, current, allowed, *, commit_at=None):
        source = _observed_feed(self.db, item_id, current, allowed)
        if (source is not None and source is not current
                and commit_at is not None and commit_at < source["expires_at"]):
            self._select_feed(item_id, source)
        return source

    def withdraw_feeds(self, sources: dict[str, tuple[str, ...]], now: float):
        """Retain evidence but withdraw pending or queued items from retired feeds."""
        rows = self.db.execute(
            """SELECT n.id,n.channel,n.aired_segment_id,s.source_id,s.expires_at,c.item_id AS held
                 FROM newsroom_items n JOIN news_sources s ON s.item_id=n.id
                 LEFT JOIN news_corrections c ON c.item_id=n.id AND c.withdrawn_at IS NULL
                WHERE n.status IN ('pending','approved','queued') OR c.item_id IS NOT NULL"""
        ).fetchall()
        with self.transaction():
            # A first disputed edition has no newsroom item to dismiss yet.
            for hold in self.db.execute(
                "SELECT channel,url,sources_json FROM news_initial_conflicts WHERE withdrawn_at IS NULL",
            ).fetchall():
                selected = sources.get(hold["channel"], ())
                # Early holds only recorded the URL and time. Keep those on hold
                # until a complete refresh or explicit removal of every feed.
                known = hold["sources_json"]
                if not selected or (known is not None and set(selected).isdisjoint(json.loads(known))):
                    self.db.execute(
                        "UPDATE news_initial_conflicts SET withdrawn_at=? WHERE channel=? AND url=?",
                        (now, hold["channel"], hold["url"]),
                    )
            for row in rows:
                allowed = sources.get(row["channel"], ())
                chosen = self.selected_feed(row["id"], row, allowed, commit_at=now)
                if chosen and (row["source_id"] in allowed or chosen["expires_at"] > now):
                    continue
                if row["held"]:
                    self.db.execute("UPDATE news_corrections SET withdrawn_at=? WHERE item_id=?", (now, row["id"]))
                    continue
                self.db.execute(
                    "UPDATE newsroom_items SET status='dismissed',updated_at=? WHERE id=?", (now, row["id"]),
                )
                if row["aired_segment_id"]:
                    self.finish_segment(row["aired_segment_id"], SegmentStatus.CANCELLED, now)

    def record_news_script(self, item_id: str, words: str, now: float):
        self.db.execute("UPDATE news_sources SET verified_at=? WHERE item_id=?", (now, item_id))
        self.db.execute("UPDATE newsroom_items SET spoken_text=? WHERE id=?", (words, item_id))

    def bulletin_source(self, seg_id: str) -> dict | None:
        row = self.db.execute(
            """SELECT s.publisher, s.url, s.published_at, s.expires_at, s.verified_at
                 FROM news_sources s JOIN newsroom_items n ON n.id=s.item_id
                WHERE n.aired_segment_id=? AND n.status='aired' AND s.verified_at IS NOT NULL""", (seg_id,),
        ).fetchone()
        return dict(row) if row else None

    def unreported_leads(self, channel: str, now: float, limit: int = 3, *, selected=None) -> list[dict]:
        rows = _active_leads(self.db, channel, now, selected)
        return [dict(id=r["id"], title=r["title"], publisher=r["publisher"], url=r["url"],
                     published_at=r["published_at"], expires_at=r["expires_at"], untrusted_content=True)
                for r in islice(rows, max(limit, 0))]

    def lead_deadlines(self, channel: str, status: str, now: float, selected) -> list[dict]:
        """Keep scripts and unbounded publisher URLs out of the deadline pages."""
        leads = [
            {"id": r["id"], "title": r["title"], "untrusted_content": True,
             "source": {k: r[k] for k in ("publisher", "published_at", "expires_at", "verified_at")}}
            for r in _active_leads(self.db, channel, now, selected) if r["status"] == status
        ]
        return sorted(leads, key=lambda lead: (lead["source"]["expires_at"], lead["id"]))

    def latest_by_feed(self, channel: str, now: float, selected) -> list[dict]:
        return latest_by_feed(self.db, channel, now, selected)

    def pending_lead_ids(self, channel: str, now: float) -> list[str]:
        """Assignment handoff covers the entire queue, independent of the status page limit."""
        return [row[0] for row in self.db.execute(
            """SELECT n.id FROM newsroom_items n JOIN news_sources s ON n.id=s.item_id
                WHERE n.channel=? AND n.status IN ('pending','approved')
                  AND s.published_at<=? AND ?<s.expires_at ORDER BY n.id""", (channel, now, now),
        )]

    def record_editor_pick(self, item: dict, editor: str | None, now: float, start: float, end: float):
        # An internal source check must never set the presenter's verified_at.
        self.db.execute(
            """INSERT OR REPLACE INTO news_editor_picks(
                 item_id, edition, editor, checked_at, recommend_from, recommend_until
               ) VALUES (?,?,?,?,?,?)""", (item["id"], self.wire_edition(item), editor, now, start, end),
        )

    def editor_picks(self, channel: str, editor: str | None, now: float) -> sqlite3.Cursor:
        return self.db.execute(
            """SELECT e.* FROM newsroom_items n
                 JOIN news_editor_picks e ON e.item_id=n.id
                WHERE n.channel=:channel AND n.status='approved' AND (e.editor=:editor OR e.editor IS NULL)
                  AND e.checked_at<=:now AND e.recommend_from<=:now AND :now<e.recommend_until
                ORDER BY e.checked_at DESC, e.rowid DESC""", {"channel": channel, "editor": editor, "now": now},
        )

    def edition_pending(self, channel: str, items: list[str] | None, now: float) -> bool:
        if items is None:
            # Earlier alerts are channel-wide.
            return bool(self.unreported_leads(channel, now, 1))
        return self.db.execute(
            """SELECT 1 FROM news_sources s JOIN newsroom_items n ON n.id=s.item_id
                WHERE s.channel=? AND s.published_at<=? AND ?<s.expires_at
                  AND n.status IN ('pending','approved') AND n.id IN (SELECT value FROM json_each(?))
                LIMIT 1""", (channel, now, now, json.dumps(items)),
        ).fetchone() is not None

    def retire_news(self, now: float, *, sources_for=None):
        # Keep expired leads and their provenance while closing the live queue.
        expired = self.db.execute(
            """SELECT n.id, n.channel, n.aired_segment_id, s.source_id, s.expires_at FROM newsroom_items n
                LEFT JOIN news_sources s ON n.id=s.item_id
                WHERE n.kind='bulletin' AND n.status IN ('pending','approved','queued')
                  AND coalesce(s.expires_at,n.created_at+7200)<=?""", (now,),
        ).fetchall()
        if not expired:
            return
        with self.transaction():
            for row in expired:
                if row["source_id"] and sources_for:
                    source = self.selected_feed(row["id"], row, sources_for(row["channel"]), commit_at=now)
                    if source and source["expires_at"] > now:
                        continue
                self.db.execute(
                    "UPDATE newsroom_items SET status='expired', updated_at=? WHERE id=?", (now, row["id"]),
                )
                if row["aired_segment_id"]:
                    self.db.execute(
                        """UPDATE segments SET status='cancelled' WHERE id=? AND status='queued'""",
                        (row["aired_segment_id"],),
                    )

    def expire_bulletin(self, segment_id: str, now: float):
        with self.transaction():
            self.db.execute(
                """UPDATE newsroom_items SET status='expired',updated_at=?
                   WHERE aired_segment_id=? AND status IN ('queued','aired')""", (now, segment_id),
            )
            self.finish_segment(segment_id, SegmentStatus.CANCELLED, now)

    def segment_news(self, seg_id: str) -> dict | None:
        row = self.db.execute(self._NEWS_QUERY + " WHERE n.aired_segment_id=?", (seg_id,)).fetchone()
        return self._news_detail(row) if row else None

    def only_queued_bulletins(self, channel: str, host: str | None = None) -> bool:
        """Exclude the named reader for delivery, allow any reader when recovering a clock."""
        return self.db.execute(
            """SELECT 1 FROM segments line WHERE line.channel=? AND line.status='queued'
               AND ((?2 IS NOT NULL AND line.speaker IS ?2) OR (
                   NOT EXISTS (SELECT 1 FROM newsroom_items n
                               WHERE n.aired_segment_id=line.id AND n.status='queued')
                   AND NOT EXISTS (SELECT 1 FROM radio_scripts s JOIN radio_script_versions v USING(script_id,revision)
                                   WHERE s.voice_segment_id=line.id AND s.state='queued'
                                     AND json_type(v.copy_json, '$.newsroom') IS NOT NULL)
               )) LIMIT 1""", (channel, host),
        ).fetchone() is None

    def has_queued_news(self, channel: str) -> bool:
        return self.db.execute(
            """SELECT 1 FROM newsroom_items WHERE channel=?1 AND status='queued'
               UNION ALL
               SELECT 1 FROM segments line
               JOIN radio_scripts s ON s.voice_segment_id=line.id
               JOIN radio_script_versions v USING(script_id,revision)
               WHERE line.channel=?1 AND line.status='queued' AND s.state='queued'
                 AND json_type(v.copy_json, '$.newsroom') IS NOT NULL LIMIT 1""", (channel,),
        ).fetchone() is not None

    @staticmethod
    def news_deadline(item: dict) -> float | None:
        if item["kind"] != NewsroomKind.BULLETIN:
            return None
        if source := item.get("source"):
            return source["expires_at"]
        return item["created_at"] + 7200

    def create_newsroom_item(
        self,
        *,
        channel: str = "main",
        kind: NewsroomKind,
        author: str,
        title: str,
        body: str,
        spoken_text: str | None = None,
        priority: int = 1,
        status: NewsroomStatus = NewsroomStatus.PENDING,
        handled_by: str | None = None,
        aired_segment_id: str | None = None,
        now: float | None = None,
    ) -> dict:
        cid = slug(channel, "channel")
        clean_author = handle(author)
        clean_title = plain(title, 140)
        clean_body = plain(body, 1200)
        clean_spoken = plain(spoken_text, 480) if spoken_text else None
        prio = max(1, min(int(priority), 5))
        ts = time.time() if now is None else now
        item_id = identity("radio-newsroom-v1", cid, kind.value, clean_author, clean_title, ts, os.urandom(8).hex())
        with self.transaction():
            self.db.execute(
                """
                INSERT INTO newsroom_items(
                    id, channel, kind, author, title, body, spoken_text, priority,
                    status, handled_by, aired_segment_id, created_at, updated_at
                ) VALUES(?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?)
                """,
                (
                    item_id, cid, kind.value, clean_author, clean_title, clean_body, clean_spoken, prio,
                    status.value, handled_by, aired_segment_id, ts, ts,
                ),
            )
        return self.get_newsroom_item(item_id)

    def get_newsroom_item(self, item_id: str) -> dict | None:
        if not isinstance(item_id, str):
            return None
        row = self.db.execute(self._NEWS_QUERY + " WHERE n.id = ?", (item_id,)).fetchone()
        return self._news_detail(row) if row else None

    _NEWS_QUERY = """SELECT n.*, s.source_id, s.publisher, s.url, s.published_at, s.expires_at, s.verified_at,
                             c.source_json, c.superseded_by, prior.item_id AS replaces
                      FROM newsroom_items n LEFT JOIN news_sources s ON n.id=s.item_id
                      LEFT JOIN news_corrections c ON c.item_id=n.id
                      LEFT JOIN news_corrections prior ON prior.superseded_by=n.id"""

    @staticmethod
    def _news_detail(row) -> dict:
        item = dict(row)
        source = {k: item.pop(k) for k in ("source_id", "publisher", "url", "published_at", "expires_at", "verified_at")}
        archived = item.pop("source_json")
        if archived:
            source = json.loads(archived)
        else:
            del item["superseded_by"]
        if item["replaces"] is None:
            del item["replaces"]
        if source["source_id"] is not None:
            item["source"] = source
            item["untrusted_content"] = True
        return item

    def _visible_news(self, channel, status, kind, now, sources):
        """Project cross-post credit and expiry before filtering and pagination."""
        clauses, values = [], []
        if channel is not None:
            clauses.append("n.channel = ?")
            values.append(slug(channel, "channel"))
        if kind is not None:
            clauses.append("n.kind = ?")
            values.append(kind.value)
        if status is not None:
            # Only open rows can change state in the read view.
            if status in (NewsroomStatus.EXPIRED, NewsroomStatus.DISMISSED):
                clauses.append("n.status IN (?, 'pending', 'approved', 'queued')")
            else:
                clauses.append("n.status = ?")
            values.append(status.value)
        where = f" WHERE {' AND '.join(clauses)}" if clauses else ""
        sql = self._NEWS_QUERY + where + " ORDER BY n.priority DESC, n.created_at DESC"
        for row in self.db.execute(sql, values):
            item = self._news_detail(row)
            if item["status"] in (NewsroomStatus.PENDING, NewsroomStatus.APPROVED, NewsroomStatus.QUEUED):
                if sources is not None and item.get("source"):
                    source = self.selected_feed(item["id"], item["source"], sources.get(item["channel"], ()))
                    if not source:
                        item["status"] = NewsroomStatus.DISMISSED.value
                    else:
                        item["source"] = source
                deadline = self.news_deadline(item)
                if (item["status"] != NewsroomStatus.DISMISSED and deadline is not None
                        and now is not None and now >= deadline):
                    item["status"] = NewsroomStatus.EXPIRED.value
            if status is None or item["status"] == status:
                yield item

    def list_newsroom_items(
        self,
        *,
        channel: str | None = None,
        status: NewsroomStatus | None = None,
        kind: NewsroomKind | None = None,
        limit: int = 30,
        now: float | None = None,
        sources: dict[str, tuple[str, ...]] | None = None,
    ) -> list[dict]:
        rows = self._visible_news(channel, status, kind, now, sources)
        return list(islice(rows, max(1, min(int(limit), 100))))

    def update_newsroom_item(
        self,
        item_id: str,
        *,
        status: NewsroomStatus,
        handled_by: str,
        aired_segment_id: str | None = None,
        spoken_text: str | None = None,
        now: float | None = None,
    ) -> dict | None:
        ts = time.time() if now is None else now
        with self.transaction():
            cur = self.db.execute(
                """
                UPDATE newsroom_items
                SET status = ?, handled_by = ?, aired_segment_id = COALESCE(?, aired_segment_id),
                    spoken_text = COALESCE(?, spoken_text), updated_at = ?
                WHERE id = ? AND status IN (?, ?)
                """,
                (
                    status.value,
                    handled_by,
                    aired_segment_id,
                    spoken_text,
                    ts,
                    item_id,
                    NewsroomStatus.PENDING.value,
                    NewsroomStatus.APPROVED.value,
                ),
            )
            if cur.rowcount != 1:
                return None
        return self.get_newsroom_item(item_id)

    def pending_newsroom_count(self, channel: str | None = None, *, now: float | None = None, sources=None) -> int:
        return sum(1 for _ in self._visible_news(channel, NewsroomStatus.PENDING, None, now, sources))

    def segment_roles(self, ids: list[str]) -> dict[str, str]:
        """Look up actual roles for a live segment or a whole page of aired scripts."""
        if not ids:
            return {}
        placeholders = ",".join("?" for _ in ids)
        rows = self.db.execute(
            f"""SELECT aired_segment_id, 'newsroom' FROM newsroom_items
                WHERE aired_segment_id IN ({placeholders})
                UNION ALL
                SELECT accepted_segment_id, 'standby' FROM standby_offers
                WHERE accepted_segment_id IN ({placeholders})
                UNION ALL
                SELECT t.track_segment_id, 'standby' FROM track_intros t
                JOIN standby_offers o ON o.accepted_segment_id=t.intro_segment_id
                WHERE t.track_segment_id IN ({placeholders})""",
            [*ids, *ids, *ids],
        )
        return dict(rows)


    def queued_song_after(self, channel: str, intro_id: str) -> str | None:
        row = self.db.execute(
            """SELECT s.id FROM segments s JOIN track_intros t ON t.track_segment_id=s.id
               WHERE s.channel=? AND s.status=? AND t.intro_segment_id=? LIMIT 1""",
            (channel, SegmentStatus.QUEUED.value, intro_id),
        ).fetchone()
        return row["id"] if row else None

    def is_relief_segment(self, segment_id: str) -> bool:
        return self.db.execute(
            """SELECT 1 FROM standby_offers WHERE accepted_segment_id IN
               (?1, (SELECT intro_segment_id FROM track_intros WHERE track_segment_id=?1))
               LIMIT 1""", (segment_id,),
        ).fetchone() is not None

    def standalone_voice(self, segment_id: str) -> bool:
        """Exclude paired introductions and replies even after their original duty ends."""
        return self.segment_role(segment_id) is None and self.db.execute(
            """SELECT 1 WHERE NOT EXISTS (SELECT 1 FROM track_intros WHERE intro_segment_id=?1)
               AND NOT EXISTS (SELECT 1 FROM listener_requests WHERE reply_segment_id=?1)
               AND NOT EXISTS (SELECT 1 FROM panel_asks WHERE ask_segment_id=?1)""", (segment_id,),
        ).fetchone() is not None

    def segment_role(self, segment_id: str) -> str | None:
        if not isinstance(segment_id, str) or not segment_id:
            return None
        return self.segment_roles([segment_id]).get(segment_id)

    # ---- Patchbay Signal Outbox ----

    def last_calendar_delivery(self, binding: str, channel: str) -> tuple[str, str] | None:
        row = self.db.execute(
            """SELECT id, json_extract(payload_json, '$.edition') FROM signals
                WHERE coalesce_key=? AND binding=? AND delivered_at IS NOT NULL
                ORDER BY delivered_at DESC, rowid DESC LIMIT 1""",
            (f"calendar_review:{channel}", binding),
        ).fetchone()
        return (row[0], row[1]) if row else None

    @staticmethod
    def _signal_id(binding: str, kind: SignalKind, dedup_key: str) -> str:
        return identity("radio-sig-v2", binding, kind.value, dedup_key)

    def prepare_during_voice(self, binding: str, payload: dict, key: str, now: float):
        """A reinstall may swap the shared cue and a dedicated microphone mid-sentence."""
        kind = SignalKind.BREAK_DUE
        other = binding_id("mic", payload["host"]) if binding == "cue" else "cue"
        with self.transaction():
            if self.db.execute("SELECT 1 FROM signals WHERE id=?",
                               (self._signal_id(other, kind, key),)).fetchone():
                # A cancelled review may still need to restore that same delivery.
                binding = other
            self.enqueue_signal(
                binding=binding, kind=kind, payload=payload, dedup_key=key,
                coalesce_key=f"break:{payload['channel']}:{payload['host']}", now=now,
            )

    def needs_signal(self, binding: str, kind: SignalKind, key: str) -> bool:
        """Plan a new or superseded delivery without resetting a receipt or retry."""
        row = self.db.execute(
            "SELECT delivered_at, terminal_error FROM signals WHERE id=?",
            (self._signal_id(binding, kind, key),),
        ).fetchone()
        return row is None or (row["delivered_at"] is None and row["terminal_error"] == "superseded")

    def prepare_incoming_shift(self, payload: dict, now: float):
        # A cover can release the slot between ticks. Consult the actual
        # receipt, including a cancellation since the previous tick.
        binding = binding_id("mic", payload["host"])
        kind = SignalKind.SHIFT_PREPARE
        key = identity("shift-prepare", payload["channel"], payload["slot_start"], payload["slot_end"])
        if not self.needs_signal(binding, kind, key):
            return
        self.enqueue_signal(
            binding=binding, kind=kind, payload=payload, dedup_key=key, now=now,
            coalesce_key=f"shift-prepare:{payload['channel']}", restore_superseded=True,
        )

    def preparation_cued(self, ask: dict, outputs: set[str], until: float) -> bool:
        """Only a delivered or still deliverable private cue justifies delaying a show."""
        if ask["state"] == AskState.OPEN:
            route = binding_id("panel", ask["guest"])
            signal = self._signal_id(route, SignalKind.PANEL_ASK, f"ask:{ask['id']}")
            flag = "$.prepare"
        else:
            route = binding_id("mic", ask["host"])
            signal = self._signal_id(route, SignalKind.PANEL_REPLY, f"reply:{ask['id']}:accept")
            flag = "$.prepared"
        row = self.db.execute(
            """SELECT delivered_at, next_attempt_at, return_binding FROM signals
               WHERE id=? AND terminal_error IS NULL AND json_type(payload_json, ?)='true'""",
            (signal, flag),
        ).fetchone()
        return bool(row and (row["delivered_at"] is not None or
                             (row["next_attempt_at"] < until and (row["return_binding"] or route) in outputs)))

    def activate_prepared_invitation(self, guest: str, dedup_key: str, now: float, *, outputs: set[str]) -> bool:
        """At playout, keep any delivery that could already have reached Patchbay."""
        panel = binding_id("panel", guest)
        sig_id = self._signal_id(panel, SignalKind.PANEL_ASK, dedup_key)
        with self.transaction():
            if not self.db.execute(
                "SELECT 1 FROM signals WHERE id=? AND json_type(payload_json,'$.prepare')='true'",
                (sig_id,),
            ).fetchone():
                return False
            # A long song may use up the entire preparation retry budget.
            # Start one live budget without replacing the wire, event or
            # cumulative attempt count, even for a send already in flight.
            cur = self.db.execute(
                """UPDATE signals SET next_attempt_at=?, terminal_error=NULL, live_retry_base=attempts
                   WHERE id=? AND delivered_at IS NULL AND live_retry_base IS NULL
                     AND (terminal_error IS NULL OR terminal_error IN ('superseded', 'max_attempts'))""",
                (now, sig_id),
            )
            if cur.rowcount and panel not in outputs and self._share_unsent_invitation(sig_id, now, outputs):
                return True
        if cur.rowcount:
            self._notify_signal_listeners()
        # A delivered or permanently rejected cue also owns the invitation.
        # Do not issue a second event through the shared channel.
        return True

    def recheck_unwired_invitations(self, now: float, outputs: set[str]):
        """Wake a newly connected output without shortening transport backoff."""
        if not outputs:
            return
        # A first send may be waiting on the one-second missing-output poll.
        # Retry a failed send early only when moving to the shared cue.
        self.db.execute(
            """WITH installed AS (SELECT value FROM json_each(?))
               UPDATE signals SET next_attempt_at=?
               WHERE delivered_at IS NULL AND terminal_error IS NULL AND next_attempt_at>?
                 AND kind=? AND reserved=1 AND live_retry_base IS NOT NULL
                 AND ((attempts=0 AND COALESCE(return_binding, binding) IN installed)
                      OR ('cue' IN installed AND NOT EXISTS (
                          SELECT 1 FROM installed WHERE value IN (signals.binding, signals.return_binding))))""",
            (json.dumps(sorted(outputs)), now, now, SignalKind.PANEL_ASK),
        )

    def _share_unsent_invitation(self, signal_id: str, now: float, outputs: set[str]) -> bool:
        """Replace a never-dispatched private wake after its question went live."""
        if "cue" not in outputs:
            return False
        with self.transaction():
            row = self.db.execute(
                """SELECT binding, return_binding, payload_json FROM signals
                   WHERE id=? AND kind=? AND reserved=1 AND terminal_error IS NULL
                     AND live_retry_base IS NOT NULL AND delivered_at IS NULL""",
                (signal_id, SignalKind.PANEL_ASK),
            ).fetchone()
            # If only the return cable disappeared, wait for it. If only
            # the panel output disappeared, the assigned return still works.
            if not row or row["binding"] in outputs or row["return_binding"] in outputs:
                return False
            self.db.execute(
                "UPDATE signals SET terminal_error='rerouted' WHERE id=?",
                (signal_id,),
            )
            payload = json.loads(row["payload_json"])
            payload.pop("prepare", None)
            self.enqueue_signal(binding="cue", kind=SignalKind.PANEL_ASK, payload=payload,
                                dedup_key=f"ask:{payload['ask_id']}", now=now)
        return True

    # These calls can resume after a script review. Match the original
    # payload both when accepting late results and when restoring a retry.
    _RESUMABLE_BREAK_SQL = f"""(
        json_extract(signals.payload_json,'$.reason')='station_fill'
        OR (signals.kind='{SignalKind.BREAK_DUE.value}'
            AND json_extract(signals.payload_json,'$.reason')='prepare_script'
            AND json_type(signals.payload_json,'$.voice_segment_id')='text')
    )"""

    def enqueue_signal(
        self,
        *,
        binding: str,
        kind: SignalKind,
        payload: dict,
        dedup_key: str,
        coalesce_key: str | None = None,
        restore_superseded: bool = False,
        now: float | None = None,
    ) -> str:
        ts = time.time() if now is None else now
        sig_id = self._signal_id(binding, kind, dedup_key)
        prio = _signal_priority(kind)
        # The same host call may become due again after review dispatch
        # fails. Preserve its wire and payload, including on a late receipt.
        restore_reason = "superseded" if restore_superseded else None
        if kind in (SignalKind.BREAK_DUE, SignalKind.BREAK_REMINDER):
            restore_reason = "primary_returned"
        inserted = False
        with self.transaction():
            existing = self.db.execute(
                "SELECT delivered_at, terminal_error FROM signals WHERE id = ?", (sig_id,)
            ).fetchone()
            if existing and (restore_reason is None or existing["delivered_at"] is not None
                             or existing["terminal_error"] != restore_reason):
                return sig_id
            if coalesce_key:
                self.db.execute(
                    """
                    UPDATE signals SET terminal_error = 'superseded'
                    WHERE coalesce_key = ? AND delivered_at IS NULL AND terminal_error IS NULL AND id != ?
                    """,
                    (coalesce_key, sig_id),
                )
            # A live private invitation can also lose its output before its
            # first send. Its live retry window has already started.
            private_ask = kind == SignalKind.PANEL_ASK and binding != "cue"
            story_cue = kind == SignalKind.BREAK_DUE and payload.get("prepare_story") is True
            live_base = 0 if private_ask and not payload.get("prepare") else None
            cur = self.db.execute(
                f"""
                INSERT INTO signals(
                    id, binding, kind, priority, coalesce_key, payload_json,
                    created_at, attempts, next_attempt_at, reserved, live_retry_base
                ) VALUES(?, ?, ?, ?, ?, ?, ?, 0, ?, ?, ?)
                ON CONFLICT(id) DO UPDATE SET terminal_error=NULL,
                    next_attempt_at=CASE WHEN {self._RESUMABLE_BREAK_SQL}
                        THEN max(signals.next_attempt_at,excluded.next_attempt_at)
                        ELSE excluded.next_attempt_at END
                WHERE delivered_at IS NULL AND terminal_error=?
                """,
                (sig_id, binding, kind.value, prio, coalesce_key, json.dumps(payload, ensure_ascii=False),
                 ts, ts, int(private_ask or story_cue), live_base, restore_reason),
            )
            inserted = cur.rowcount == 1
            # Signal identity always includes the original role. Save the wire
            # in this transaction once, even if a future installer toggles steer.
            target = self._return_outputs.get(binding)
            if inserted and not existing and kind == SignalKind.BREAK_REMINDER and payload.get("standby_unfilled"):
                # NULL means that the presenter received the reminder on the regular mic.
                prior = self.db.execute(
                    "SELECT return_binding FROM signals WHERE id=? AND binding=? AND kind=? AND delivered_at IS NOT NULL",
                    (payload["reminder_id"], binding, kind),
                ).fetchone()
                if prior is None:
                    raise ValueError("Standby outcome needs the delivered presenter reminder")
                target = prior["return_binding"]
            if inserted and not existing and target and (
                kind in (SignalKind.SHIFT_PREPARE, SignalKind.SHIFT_START, SignalKind.SHIFT_CLOSING, SignalKind.PANEL_ASK,
                         SignalKind.PANEL_REPLY, SignalKind.BREAK_REMINDER)
                or (kind == SignalKind.BREAK_DUE and payload.get("reason") in
                    ("prepare_script", "pre_break", "panel_timeout", "panel_unavailable"))
            ):
                self.db.execute("UPDATE signals SET return_binding=? WHERE id=?", (target, sig_id))
        if inserted:
            self._notify_signal_listeners()
        return sig_id

    def urgent_return_calls(self, destination: str, now: float) -> list[dict]:
        rows = self.db.execute(
            """SELECT * FROM signals WHERE return_binding=? AND priority>?
               AND delivered_at IS NULL AND terminal_error IS NULL AND next_attempt_at<=?""",
            (destination, _signal_priority(SignalKind.SHIFT_PREPARE), now),
        )
        return [dict(row) for row in rows]

    def pending_signals_count(self) -> int:
        row = self.db.execute(
            "SELECT COUNT(*) AS c FROM signals WHERE delivered_at IS NULL AND terminal_error IS NULL"
        ).fetchone()
        return int(row["c"]) if row else 0

    def _receipt_watch(self, ids: set[str], current: Callable[[dict], bool] | None = None) -> dict[str, bool]:
        """Map unconfirmed calls to pending (True) or resumable (False)."""
        if not ids:
            return {}
        # A prepared invitation can exhaust its first budget before going
        # live. Review, editorial or presenter changes can also pause a call.
        # A panel withdrawal takes effect even while the HTTP reply is in flight.
        rows = self.db.execute(
            """SELECT * FROM signals
               WHERE id IN (SELECT value FROM json_each(:ids)) AND delivered_at IS NULL
                 AND (kind NOT IN (:ask,:reply) OR EXISTS (
                     SELECT 1 FROM panel_asks a
                     WHERE a.id=json_extract(signals.payload_json,'$.ask_id')
                       AND ((signals.kind=:ask AND a.state='open')
                         OR (signals.kind=:reply AND a.state IN ('answered','declined')))))
                 AND (terminal_error IS NULL OR (kind IN (:due,:reminder) AND terminal_error='primary_returned')
                      OR (kind IN (:news,:incoming) AND terminal_error='superseded')
                      OR (kind=:ask AND live_retry_base IS NULL
                          AND terminal_error IN ('superseded','max_attempts')
                          AND json_type(payload_json,'$.prepare')='true'))""",
            {"ids": json.dumps(list(ids)), "ask": SignalKind.PANEL_ASK, "reply": SignalKind.PANEL_REPLY,
             "due": SignalKind.BREAK_DUE, "reminder": SignalKind.BREAK_REMINDER,
             "news": SignalKind.NEWSROOM_BRIEF, "incoming": SignalKind.SHIFT_PREPARE},
        )
        return {row["id"]: row["terminal_error"] is None and (current is None or current(dict(row)))
                for row in rows}

    def _report_mismatches(self, ids: set[str], current) -> int:
        watch = self._receipt_watch(ids, current)
        for signal_id, pending in watch.items():
            # A cover can be released before the handover. A conflicting
            # receipt received during the cover still belongs to this ID.
            if not self._receipt_mismatches.get(signal_id):
                self._receipt_mismatches[signal_id] = pending
                if pending:
                    LOG.warning("Patchbay retained a different event ID. Check the MASC and Radio "
                                "webhook versions before resending. The original delivery remains unconfirmed.")
        return sum(watch.values())

    def receipt_mismatches_pending(self, current=None) -> int:
        return self._report_mismatches(set(self._receipt_mismatches), current)

    def note_receipt_mismatch(self, signal_id: str, *, current=None) -> None:
        if self._receipt_mismatches.get(signal_id):
            return
        retained = self._receipt_watch(set(self._receipt_mismatches))
        self._receipt_mismatches = {sid: self._receipt_mismatches[sid] for sid in retained}
        self._report_mismatches({signal_id}, current)

    def controller_attached(self) -> None:
        # Let the normal outbox run the query off the handshake path.
        self.controller_generation += 1
        self._notify_signal_listeners()

    def recheck_live_calls(self, now: float) -> None:
        """After reconnect, re-evaluate failed time-sensitive calls on their original wire."""
        if self._checked_controller == self.controller_generation or self.mode() != PlaybackMode.LIVE:
            return
        self.db.execute(
            """UPDATE signals SET next_attempt_at=?
               WHERE delivered_at IS NULL AND terminal_error IS NULL AND next_attempt_at>?
                 AND attempts>0 AND created_at<=? AND kind IN (SELECT value FROM json_each(?))""",
            (now, now, now, json.dumps(LIVE_CALLS)),
        )
        self._checked_controller = self.controller_generation

    def due_signals(self, now: float, limit: int = 20, *, exclude: frozenset[SignalKind] = frozenset(),
                    busy: frozenset[str] = frozenset(), prepare_panel: bool = False) -> list[dict]:
        # Filter before LIMIT so paused cues cannot hide human requests.
        # Turning off preparation leaves queued invitations pending until playout.
        if self.mode() != PlaybackMode.LIVE:
            exclude = exclude.union(LIVE_ONLY_SIGNALS)
        rows = self.db.execute(
            """
            SELECT * FROM signals
            WHERE delivered_at IS NULL AND terminal_error IS NULL AND next_attempt_at <= ?
              AND kind NOT IN (SELECT value FROM json_each(?))
              AND COALESCE(NULLIF(return_binding, ''), binding) NOT IN (SELECT value FROM json_each(?))
              AND (kind != ? OR (? AND json_type(payload_json, '$.prepare')='true') OR NOT EXISTS (
                  SELECT 1 FROM panel_asks a JOIN segments s ON s.id=a.ask_segment_id
                  WHERE a.id=json_extract(signals.payload_json, '$.ask_id')
                    AND a.state='open' AND s.status='queued' AND s.started_at IS NULL
              ))
            ORDER BY priority DESC, created_at ASC LIMIT ?
            """,
            (now, json.dumps(sorted(exclude)), json.dumps(sorted(busy)), SignalKind.PANEL_ASK,
             prepare_panel, max(1, min(int(limit), 50))),
        ).fetchall()
        return [dict(r) for r in rows]

    def hold_signal(self, signal: dict, now: float, *, expired: bool, outputs: set[str]):
        """Waiting on playout or a missing output does not consume an attempt."""
        # Reinstallation can also occur after the question starts but before
        # the first send. Let the pump reserve the new destination separately.
        if (not expired and signal["reserved"] and self.mode() == PlaybackMode.LIVE
                and self._share_unsent_invitation(signal["id"], now, outputs)):
            return
        self.db.execute(
            """UPDATE signals SET terminal_error=?, next_attempt_at=?
               WHERE id=? AND delivered_at IS NULL AND terminal_error IS NULL""",
            ("superseded" if expired else None, now + 1.0, signal["id"]),
        )

    def begin_signal_delivery(self, signal: dict) -> bool:
        """Record that this row may reach the transport before the send starts."""
        if not signal["reserved"]:
            return self.db.execute(
                """UPDATE signals SET reserved=0
                   WHERE id=? AND delivered_at IS NULL AND terminal_error IS NULL""",
                (signal["id"],),
            ).rowcount == 1
        # Commit the first payload and claim together. A crash after the
        # claim can leave attempts at zero even if the receiver got the cue.
        return self.db.execute(
            """UPDATE signals SET reserved=0, payload_json=?
               WHERE id=? AND reserved=1 AND attempts=? AND delivered_at IS NULL AND terminal_error IS NULL""",
            (signal["payload_json"], signal["id"], signal["attempts"]),
        ).rowcount == 1

    def signal_pending(self, signal_id: str) -> bool:
        return self.db.execute(
            "SELECT 1 FROM signals WHERE id=? AND delivered_at IS NULL AND terminal_error IS NULL",
            (signal_id,),
        ).fetchone() is not None

    def current_fill_call(self, channel: str, programme: str, host: str,
                          call_key: Callable[[str], str]) -> tuple[str, str, float] | None:
        """Recover the original call even when several clips passed before a restart."""
        # Walk actual starts backwards only through this break. Scheduled
        # notices and standby music can intervene without a presenter return.
        rows = self.db.execute(
            """SELECT s.id, s.programme_key, s.status, s.station_fill, s.standby_fill, p.category, s.speaker,
                      s.started_at, s.ends_at
               FROM segments s LEFT JOIN station_plays p ON p.segment_id=s.id
               WHERE s.channel=? AND s.started_at IS NOT NULL ORDER BY s.started_at DESC, s.rowid DESC""",
            (channel,),
        )
        mic = binding_id("mic", host)
        current = None
        bulletin_start = None
        for row in rows:
            if row["programme_key"] != programme:
                break
            # A reviewed bulletin may reclaim an automatic fill during synthesis.
            # Other skips and operator stops must still end the break.
            reclaimed = (row["standby_fill"] and row["status"] == SegmentStatus.SKIPPED
                         and bulletin_start is not None and row["ends_at"] == bulletin_start)
            if not reclaimed and row["status"] not in (SegmentStatus.PLAYING, SegmentStatus.FINISHED):
                break
            bulletin_start = None
            if not (row["station_fill"] or row["standby_fill"]):
                if row["category"] is not None:
                    continue
                # A bulletin from the newsroom can cover a gap. Only the
                # presenter's own reading returns their microphone.
                if row["speaker"] != host and self.segment_role(row["id"]) == "newsroom":
                    bulletin_start = row["started_at"]
                    continue
                break
            # A reinstall can remove the dedicated mic or add it in place
            # of the shared cue. The original wire still owns its receipts.
            key = call_key(row["id"])
            call = self.db.execute(
                """SELECT id, terminal_error, CASE WHEN json_extract(payload_json, '$.waiting_since')
                       BETWEEN COALESCE(json_extract(payload_json, '$.slot_start'), 0) AND created_at
                       THEN json_extract(payload_json, '$.waiting_since') ELSE created_at END AS waiting_since
                   FROM signals WHERE id IN (?, ?) ORDER BY rowid DESC LIMIT 1""",
                (self._signal_id(mic, SignalKind.BREAK_DUE, key),
                 self._signal_id("cue", SignalKind.BREAK_DUE, key)),
            ).fetchone()
            if not call:
                # The clock can run through a clip before the outbox catches up.
                continue
            if current is None:
                current = row["id"], call["id"], call["waiting_since"]
            elif call["terminal_error"] == "superseded":
                # A clip ended before dispatch. Keep the replacement's
                # delivery ID but count silence from the first unanswered call.
                current = current[0], current[1], min(current[2], call["waiting_since"])
            else:
                break
        return current

    def uncovered_fill_call(self, signal_id: str, channel: str, host: str, programme: str) -> sqlite3.Row | None:
        """A later song cue that reached this presenter covers the break."""
        return self.db.execute(
            """SELECT notice.binding, notice.delivered_at, notice.terminal_error,
                      json_extract(notice.payload_json,'$.segment_id') AS segment_id FROM signals AS notice
               WHERE notice.id=? AND notice.kind=?
                 AND json_extract(notice.payload_json, '$.reason')='station_fill'
                 AND NOT EXISTS (
                     SELECT 1 FROM signals AS cue
                     WHERE cue.coalesce_key=? AND cue.rowid > notice.rowid
                       AND cue.delivered_at IS NOT NULL AND cue.terminal_error IS NULL
                       AND json_extract(cue.payload_json, '$.programme_key')=?
                       AND json_extract(cue.payload_json, '$.track_segment_id') IS NOT NULL
                 )""",
            (signal_id, SignalKind.BREAK_DUE.value, f"break:{channel}:{host}", programme),
        ).fetchone()

    def reconcile_fill_call(self, signal_id: str, channel: str, host: str, programme: str,
                            *, now: float, reminder_seconds: int) -> tuple[SignalKind, str] | None:
        """Resume a suspended call, replace a missed cue or remind the presenter after delivery."""
        notice = self.uncovered_fill_call(signal_id, channel, host, programme)
        if notice is None:
            return None
        received = notice["delivered_at"]
        if received is None:
            if notice["terminal_error"] == "primary_returned":
                # A review redispatch suspended this revision. A pending
                # receipt still belongs to the old clip's ID and retry time.
                self.db.execute(
                    """UPDATE signals SET terminal_error=NULL
                       WHERE id=? AND delivered_at IS NULL AND terminal_error='primary_returned'""",
                    (signal_id,),
                )
                self._notify_signal_listeners()
            elif notice["terminal_error"] == "superseded":
                return SignalKind.BREAK_DUE, notice["binding"]
            return None
        if reminder_seconds > 0 and now >= received + reminder_seconds:
            return SignalKind.BREAK_REMINDER, notice["binding"]
        return None

    # Suspending a fill or solo cue during review does not recall a request
    # already on the wire. Only that delivery can settle its own ID. A
    # withdrawn review invitation or guest request remains closed. Settle
    # a superseded preparation or music commission only if its original
    # outcome is definitive. A displaced commission keeps its delivery ID.
    _SETTLE_SIGNAL = f"""
        WHERE id=? AND delivered_at IS NULL AND (terminal_error IS NULL OR (
            terminal_error='primary_returned' AND kind IN (?, ?)
            AND {_RESUMABLE_BREAK_SQL})
            OR (terminal_error='superseded' AND (
                kind=? OR (kind=? AND json_extract(payload_json,'$.reason') IN ('music_research','day_plan','reserve_needed')))))
    """

    def mark_signal_delivered(self, signal_id: str, receipt_id: str, now: float, *, current=None):
        recovering = (self._receipt_mismatches.get(signal_id)
                      and self._receipt_watch({signal_id}, current).get(signal_id))
        with self.transaction():
            settled = self.db.execute(
                "UPDATE signals SET delivered_at=?, receipt_id=?, terminal_error=NULL " + self._SETTLE_SIGNAL,
                (now, receipt_id, signal_id, SignalKind.BREAK_DUE, SignalKind.BREAK_REMINDER,
                 SignalKind.SHIFT_PREPARE, SignalKind.NEWSROOM_BRIEF),
            ).rowcount
        if settled:
            for script_id, entry in self.unread_reviews.items():
                if entry.delivery == signal_id:
                    self.unread_reviews[script_id] = replace(entry, retained_by=self.controller_generation)
                    break
            self._receipt_mismatches.pop(signal_id, None)
            if recovering:
                LOG.info("Patchbay confirmed a previously mismatched delivery on the original route.")

    def defer_signal(self, signal_id: str, until: float):
        """Waiting for a receiver is not a failed delivery attempt."""
        self.db.execute(
            "UPDATE signals SET next_attempt_at=? WHERE id=? AND delivered_at IS NULL AND terminal_error IS NULL",
            (until, signal_id),
        )

    def fail_signal(self, signal_id: str, now: float, *, terminal: str | None = None,
                    reserved_attempt: int | None = None, controller: int | None = None):
        """reserved_attempt names a claimed attempt that failed before sending."""
        with self.transaction():
            row = self.db.execute(
                "SELECT kind, attempts, live_retry_base FROM signals " + self._SETTLE_SIGNAL,
                (signal_id, SignalKind.BREAK_DUE, SignalKind.BREAK_REMINDER,
                 SignalKind.SHIFT_PREPARE if terminal else None,
                 SignalKind.NEWSROOM_BRIEF if terminal else None),
            ).fetchone()
            if row is None:
                return
            if reserved_attempt == row["attempts"]:
                # Nothing reached the transport. The next attempt can still
                # recheck a story cue or move an invitation to the shared cue.
                self.db.execute("UPDATE signals SET reserved=1 WHERE id=?", (signal_id,))
            attempts = row["attempts"] + 1
            failures = attempts - (row["live_retry_base"] or 0)
            if terminal is not None:
                self.db.execute(
                    "UPDATE signals SET attempts = ?, terminal_error = ? WHERE id = ?",
                    (attempts, terminal[:120], signal_id),
                )
            elif failures >= MAX_SIGNAL_ATTEMPTS:
                self.db.execute(
                    "UPDATE signals SET attempts = ?, terminal_error = 'max_attempts' WHERE id = ?",
                    (attempts, signal_id),
                )
            else:
                # A send can still be waiting for its receipt when the
                # replacement controller attaches. Only retry after failure.
                crossed_reconnect = (controller is not None and controller != self.controller_generation
                                     and row["kind"] in LIVE_CALLS)
                backoff = 0.0 if crossed_reconnect else min(300.0, float(2 ** min(failures, 8)))
                self.db.execute(
                    "UPDATE signals SET attempts = ?, next_attempt_at = ? WHERE id = ?",
                    (attempts, now + backoff, signal_id),
                )

    AUDIO_RETENTION_SECONDS = 7 * 24 * 3600

    @classmethod
    def queue_cutoff(cls, now: float) -> float:
        return now - cls.AUDIO_RETENTION_SECONDS

    def has_expired_queue(self, now: float) -> bool:
        # The partial index on active segments keeps this read off the archive.
        return self.db.execute(
            "SELECT 1 FROM segments WHERE status='queued' AND created_at < ? LIMIT 1",
            (self.queue_cutoff(now),),
        ).fetchone() is not None

    def expire_old_queue(self, now: float) -> list[str]:
        # Called inside the same transaction as cancellation of script receipts.
        # Include a song attached to an expired introduction from an older booth.
        expired = self.db.execute(
            """SELECT s.id FROM segments s
               LEFT JOIN track_intros t ON t.track_segment_id=s.id
               LEFT JOIN segments i ON i.id=t.intro_segment_id AND i.status='queued'
               WHERE s.status='queued' AND (s.created_at < ?1 OR i.created_at < ?1)""",
            (self.queue_cutoff(now),),
        ).fetchall()
        ids = [row["id"] for row in expired]
        # No ends_at for unplayed audio. Cancelling it must not restart retention.
        self.db.executemany(
            "UPDATE segments SET status='cancelled' WHERE id=? AND status='queued'",
            ((sid,) for sid in ids),
        )
        for sid in ids:
            ask = self.question_for_segment(sid)
            if ask:
                self._withdraw_question(ask["id"], "queue_expired", now)
            # A guest did accept this turn. Keep their decision and only
            # retire the pending host notice for the unplayed recording.
            reply = self.db.execute(
                "SELECT id FROM panel_asks WHERE reply_segment_id=? AND state=?",
                (sid, AskState.ANSWERED.value),
            ).fetchone()
            if reply:
                self._withdraw_panel_notice(SignalKind.PANEL_REPLY, reply["id"])
        return ids

    def _withdraw_question(self, ask_id: str, reason: str, now: float):
        if self.resolve_panel_ask(ask_id, AskState.WITHDRAWN, decline_reason=reason, now=now):
            self._withdraw_panel_notice(SignalKind.PANEL_ASK, ask_id)

    def recover_expired_panel_asks(self, now: float):
        # Older workers retired the audio alone. Never charge a guest with
        # missing a question the station did not play.
        with self.transaction():
            rows = self.db.execute(
                """SELECT a.id FROM panel_asks a JOIN segments q ON q.id=a.ask_segment_id
                   WHERE a.state='open' AND q.status='cancelled'
                     AND q.started_at IS NULL AND q.created_at < ?""",
                (self.queue_cutoff(now),),
            ).fetchall()
            for row in rows:
                self._withdraw_question(row["id"], "queue_expired", now)

    def _withdraw_panel_notice(self, kind: SignalKind, ask_id: str):
        self.db.execute(
            """UPDATE signals SET terminal_error='panel_withdrawn'
               WHERE kind=? AND delivered_at IS NULL AND terminal_error IS NULL
                 AND json_extract(payload_json, '$.ask_id')=?""",
            (kind.value, ask_id),
        )

    def retire_expired_audio(self, max_age_seconds: int = AUDIO_RETENTION_SECONDS, now: float | None = None,
                             *, protected: set[str] | None = None, library: set[str] | None = None) -> int:
        ts = time.time() if now is None else now
        active_rows = self.db.execute(
            """SELECT DISTINCT audio_file FROM segments WHERE audio_file IS NOT NULL
                 AND (status IN (?, ?) OR COALESCE(ends_at, started_at, created_at) >= ?)""",
            (SegmentStatus.QUEUED.value, SegmentStatus.PLAYING.value, ts - max_age_seconds),
        ).fetchall()
        active_names = {r["audio_file"] for r in active_rows if r["audio_file"]} | (library or set()) | (protected or set())
        removed = 0
        dir_fd = os.open(self.audio_dir, os.O_RDONLY | os.O_DIRECTORY | os.O_NOFOLLOW)
        try:
            for entry in os.scandir(dir_fd):
                name = entry.name
                if not name.endswith(".mp3") or name in active_names:
                    continue
                try:
                    info = os.lstat(name, dir_fd=dir_fd)
                    if stat.S_ISREG(info.st_mode) and ts - info.st_mtime > max_age_seconds:
                        os.unlink(name, dir_fd=dir_fd)
                        removed += 1
                except OSError:
                    pass
        finally:
            os.close(dir_fd)
        return removed


# The live desk and the read-only daily edition must use the same feed and expiry rules.
def _observed_feed(db, item_id, current, allowed):
    """Use the longest original deadline among the configured, observed feeds."""
    if allowed is None:
        return current
    if not allowed:
        return None
    keep = current["source_id"] in allowed
    if keep and len(allowed) == 1:
        return current
    alternative = db.execute(
        """SELECT source_id, publisher, expires_at FROM news_feed_memberships
             WHERE item_id=? AND source_id IN (SELECT value FROM json_each(?))
             ORDER BY expires_at DESC, source_id LIMIT 1""", (item_id, json.dumps(allowed)),
    ).fetchone()
    if keep and (not alternative or current["expires_at"] >= alternative["expires_at"]):
        return current
    if not alternative:
        return None
    return {**current, **alternative}


def latest_by_feed(db, channel: str, now: float, selected) -> list[dict]:
    """One current lead per selected feed, newest first. A cross-post has one credit."""
    # Resolve each older cross-post against feeds that still need a
    # headline. Its usual feed may already have a newer story.
    remaining = list(selected)
    leads = []
    for row in _active_leads(db, channel, now, remaining):
        if len(row["url"]) > 240:
            continue
        remaining.remove(row["source_id"])
        leads.append({
            "id": row["id"], "title": row["title"], "status": row["status"], "untrusted_content": True,
            "source": {k: row[k] for k in ("source_id", "publisher", "url", "published_at", "expires_at")},
        })
        if not remaining:
            break
    return leads


def _active_leads(db, channel, now, selected):
    if selected is not None and not selected:
        return
    rows = db.execute(
        """SELECT n.id, n.title, n.status, s.publisher, s.url, s.published_at,
                  s.expires_at, s.source_id, s.verified_at
             FROM newsroom_items n JOIN news_sources s ON n.id=s.item_id
            WHERE n.channel=? AND n.status IN ('pending','approved')
              AND s.published_at<=?
            ORDER BY s.published_at DESC, n.id DESC""", (channel, now),
    )
    for row in rows:
        source = _observed_feed(db, row["id"], row, selected)
        if source and now < source["expires_at"]:
            yield source
