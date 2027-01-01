"""SQLite DDL schema, constants, and shared value records for RadioStore."""

from __future__ import annotations

from dataclasses import dataclass

from models import SignalKind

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
    release_year INTEGER,
    youtube_credit_names TEXT NOT NULL DEFAULT ''
);
CREATE INDEX IF NOT EXISTS idx_tracks_added ON tracks(added_at DESC);
CREATE INDEX IF NOT EXISTS idx_tracks_source_added ON tracks(source, added_at DESC);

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
CREATE INDEX IF NOT EXISTS idx_standby_open ON standby_offers(created_at) WHERE state = 'open';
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

-- The songs a team wants for one show. A list books nothing.
CREATE TABLE IF NOT EXISTS show_songs (
    channel TEXT NOT NULL,
    slot_start INTEGER NOT NULL,
    position INTEGER NOT NULL,
    slot_end INTEGER NOT NULL,
    programme TEXT NOT NULL,
    track_id TEXT NOT NULL REFERENCES tracks(id) ON DELETE CASCADE,
    reason TEXT NOT NULL,
    chosen_by TEXT NOT NULL,
    chosen_at REAL NOT NULL,
    PRIMARY KEY(channel, slot_start, position)
);

CREATE INDEX IF NOT EXISTS idx_show_songs_end ON show_songs(slot_end);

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
-- An explicit handoff to the patch, committed with this version. Until
-- the station can fetch the sources there is no question to send yet.
CREATE TABLE IF NOT EXISTS radio_script_patch_requests (
    script_id TEXT NOT NULL,
    revision INTEGER NOT NULL,
    round INTEGER NOT NULL CHECK (round > 0),
    requested_at REAL NOT NULL,
    PRIMARY KEY(script_id, revision, round),
    FOREIGN KEY(script_id, revision) REFERENCES radio_script_versions(script_id, revision)
);
CREATE TABLE IF NOT EXISTS radio_script_verdicts (
    request_id TEXT PRIMARY KEY,
    script_id TEXT NOT NULL REFERENCES radio_scripts(script_id),
    revision INTEGER NOT NULL,
    round INTEGER NOT NULL,
    request_json TEXT,
    sources_json TEXT NOT NULL,
    asked_at REAL NOT NULL,
    outcome TEXT,
    result_json TEXT,
    settled_at REAL,
    UNIQUE(script_id, revision, round)
);
CREATE INDEX IF NOT EXISTS idx_script_verdicts_open ON radio_script_verdicts(asked_at) WHERE settled_at IS NULL;

-- This station can also open a file in which the native submission desk
-- asked directly. Such a round has an asked_at but no separate handoff.
CREATE VIEW IF NOT EXISTS radio_script_patch_rounds AS
SELECT p.script_id, p.revision, p.round, p.requested_at, q.request_id, q.asked_at, q.outcome, q.settled_at
  FROM radio_script_patch_requests p LEFT JOIN radio_script_verdicts q USING(script_id, revision, round)
UNION ALL
SELECT q.script_id, q.revision, q.round, NULL, q.request_id, q.asked_at, q.outcome, q.settled_at
  FROM radio_script_verdicts q WHERE NOT EXISTS (
    SELECT 1 FROM radio_script_patch_requests p
    WHERE p.script_id=q.script_id AND p.revision=q.revision AND p.round=q.round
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
"""


def _signal_priority(kind: SignalKind | str) -> int:
    k = str(kind)
    if k in (
        SignalKind.SCRIPT_REVIEW, SignalKind.SCRIPT_CHANGES, SignalKind.SCRIPT_QUEUED,
        SignalKind.PANEL_ASK,
        SignalKind.PANEL_REPLY,
        SignalKind.STANDBY_OFFER,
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
    if k == SignalKind.LISTENER_REQUEST:
        return 5
    return 1


@dataclass(frozen=True)
class UnreadReview:
    channel: str
    revision: int
    delivery: str
    retained_by: int | None = None
