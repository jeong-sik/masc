-- The two tables of broadcast.sqlite3 used by the radio stage. Existing
-- stations can also hold request tables owned by other desks.
CREATE TABLE media_assets (
    asset_id TEXT PRIMARY KEY,
    kind TEXT NOT NULL,
    origin TEXT NOT NULL,
    title TEXT NOT NULL,
    artist TEXT,
    channel_id TEXT,
    creator TEXT NOT NULL,
    mime TEXT NOT NULL,
    filename TEXT,
    external_ref TEXT,
    bytes INTEGER NOT NULL DEFAULT 0,
    duration REAL,
    prompt TEXT,
    tags TEXT NOT NULL,
    created_at REAL NOT NULL
);
CREATE INDEX assets_by_kind_time ON media_assets(kind, created_at DESC);

CREATE TABLE stage_cues (
    cue_id TEXT PRIMARY KEY,
    channel_id TEXT NOT NULL,
    mode TEXT NOT NULL,
    title TEXT NOT NULL,
    subtitle TEXT,
    actor TEXT NOT NULL,
    audio_asset TEXT,
    visual_asset TEXT,
    video_url TEXT,
    apple_music TEXT,
    spotify_uri TEXT,
    show_video INTEGER NOT NULL DEFAULT 0,
    interrupt INTEGER NOT NULL DEFAULT 0,
    script TEXT,
    speakers TEXT NOT NULL,
    chyron TEXT NOT NULL,
    started REAL NOT NULL,
    until REAL NOT NULL,
    created_at REAL NOT NULL
);
CREATE INDEX stage_cues_channel_time ON stage_cues(channel_id, started DESC, created_at DESC);
