CREATE TABLE IF NOT EXISTS media_assets (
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
CREATE INDEX IF NOT EXISTS assets_by_kind_time ON media_assets(kind, created_at DESC);
